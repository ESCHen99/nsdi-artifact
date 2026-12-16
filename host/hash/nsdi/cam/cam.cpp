#include "kv-e2e.hpp"
#include "cli.hpp"

#include <cctype>
#include <cerrno>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <string>
#include <vector>

// =========================================================================
// CAM endpoint configuration tool.
//
// hw/memcache/accel.sv instantiates a `cam_top` between get_instance and
// axi1. cam_top wraps two `cam_comp_pipelines` instances that rewrite
// awuser/aruser based on AXI address ranges. Each pipelined CAM owns one
// reg-tree endpoint:
//
//   kv_e2e_endpoint::CAM_AW_RANGE (6) -> AW range CAM (USER_WIDTH = 7)
//   kv_e2e_endpoint::CAM_AR_RANGE (7) -> AR range CAM (USER_WIDTH = 6)
//
// Register layout (cam_range::REG, see kv-e2e.hpp / hw/cam/cam_comp_pipelines.sv):
//   IDX_SELECT  RW  cfg_idx ($clog2(cam_range::NUM_ENTRIES) bits)
//   TBL_LEN     RW  tbl_len[cfg_idx]             (64-bit, byte length)
//   TBL_TAG     RW  tbl_tag[cfg_idx]             (64-bit, inclusive base)
//   TBL_USER    RW  {tbl_valid[cfg_idx], tbl_user[cfg_idx]}
//                    bit[USER_WIDTH]     = valid
//                    bits[USER_WIDTH-1:0] = user
//
// Match semantics: an AXI address `a` matches entry i when
//   tbl_valid[i] && ((a - tbl_tag[i]) < tbl_len[i])    // unsigned
// The matching entry's `user` value replaces the original awuser/aruser
// on the downstream AXI port. At most one entry may match (the RTL has a
// $onehot0 assertion); software is responsible for guaranteeing this
// (i.e. the [tag, tag+len) intervals must be pairwise disjoint).
//
// IMPORTANT: cam_comp_pipelines reads its tables directly each cycle —
// there is no snapshotting. The RTL header tells software to reconfigure
// only during quiescent periods. This tool DOES NOT touch GET/PUT/CTRL,
// so the caller must make sure the get pipeline is idle (or has not been
// started yet) before calling cam to reprogram entries.
// =========================================================================

struct Entry {
    uint64_t tag;
    uint64_t len;
    uint64_t user;
    bool     valid;
};

static const char *endpoint_name(uint64_t ep) {
    return ep == kv_e2e_endpoint::CAM_AW_RANGE ? "AW" : "AR";
}

static uint32_t endpoint_user_width(uint64_t ep) {
    return ep == kv_e2e_endpoint::CAM_AW_RANGE
        ? cam_range::AW_USER_WIDTH
        : cam_range::AR_USER_WIDTH;
}

static void program_entry(Accel &accel, uint64_t endpoint, uint32_t idx, const Entry &e) {
    const uint32_t user_width = endpoint_user_width(endpoint);
    const uint64_t user_mask  = (1ULL << user_width) - 1;
    const uint64_t valid_bit  = e.valid ? (1ULL << user_width) : 0;

    accel.reg_write(endpoint, cam_range::IDX_SELECT, idx);
    accel.reg_write(endpoint, cam_range::TBL_LEN,    e.len);
    accel.reg_write(endpoint, cam_range::TBL_TAG,    e.tag);
    accel.reg_write(endpoint, cam_range::TBL_USER,   valid_bit | (e.user & user_mask));
}

static Entry read_entry(Accel &accel, uint64_t endpoint, uint32_t idx) {
    const uint32_t user_width = endpoint_user_width(endpoint);
    const uint64_t user_mask  = (1ULL << user_width) - 1;

    accel.reg_write(endpoint, cam_range::IDX_SELECT, idx);
    Entry e = {};
    e.len  = accel.reg_read(endpoint, cam_range::TBL_LEN);
    e.tag  = accel.reg_read(endpoint, cam_range::TBL_TAG);
    const uint64_t reg = accel.reg_read(endpoint, cam_range::TBL_USER);
    e.user  = reg & user_mask;
    e.valid = ((reg >> user_width) & 0x1) != 0;
    return e;
}

static void print_cam(Accel &accel, uint64_t endpoint) {
    printf("%s CAM (endpoint %lu, user_width=%u):\n",
           endpoint_name(endpoint), endpoint, endpoint_user_width(endpoint));
    printf("  idx valid  user        tag                  len\n");
    for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
        const Entry e = read_entry(accel, endpoint, i);
        printf("  %3u  %u    0x%-8lx  0x%016lx  0x%016lx\n",
               i, (unsigned)e.valid, e.user, e.tag, e.len);
    }
}

// =========================================================================
// YAML config file parser.
//
// Format (a tiny subset of YAML):
//
//   aw:
//     - tag:   0x0100000000000000
//       len:   0x0000000000000200
//       value: 0x1
//       valid: true
//     - tag:   0x0200000000000000
//       len:   0x0000000000000200
//       value: 0x2
//       valid: true
//   ar:
//     - tag:   0x0100000000000000
//       len:   0x0000000000000200
//       value: 0x1
//       valid: true
//
// Each list entry occupies the next CAM index in order; entries past the
// listed count are programmed as invalid. A section may be omitted to
// leave that CAM untouched. Comments start with '#'. Numeric values use
// decimal or 0x-prefixed hex. `valid` accepts true|false|1|0 and defaults
// to true when omitted (so an entry is enabled simply by listing it).
// =========================================================================

struct ConfigEntry {
    uint64_t tag;
    uint64_t len;
    uint64_t value;
    bool     valid = true;
};

struct CamConfig {
    bool                     has_aw = false;
    bool                     has_ar = false;
    std::vector<ConfigEntry> aw;
    std::vector<ConfigEntry> ar;
};

static bool parse_u64(const char *s, uint64_t &out) {
    if (s == nullptr || *s == '\0') return false;
    char *end = nullptr;
    errno = 0;
    out = strtoull(s, &end, 0);
    return errno == 0 && end != s && *end == '\0';
}

static void trim(std::string &s) {
    while (!s.empty() && isspace((unsigned char)s.front())) s.erase(s.begin());
    while (!s.empty() && isspace((unsigned char)s.back()))  s.pop_back();
}

static CamConfig parse_config(const char *path) {
    FILE *f = fopen(path, "r");
    if (f == nullptr) {
        fprintf(stderr, "error: cannot open config '%s': %s\n", path, strerror(errno));
        exit(1);
    }

    CamConfig                 cfg;
    std::vector<ConfigEntry> *section = nullptr;
    ConfigEntry              *entry   = nullptr;

    char buf[1024];
    int  line_no = 0;
    while (fgets(buf, sizeof(buf), f) != nullptr) {
        ++line_no;
        std::string line(buf);
        if (size_t hash = line.find('#'); hash != std::string::npos) line.erase(hash);

        size_t indent = 0;
        while (indent < line.size() && line[indent] == ' ') ++indent;
        while (!line.empty() && isspace((unsigned char)line.back())) line.pop_back();
        if (indent == line.size()) continue;  // blank or comment-only

        std::string content = line.substr(indent);

        // Top-level section header: "aw:" or "ar:"
        if (indent == 0 && content.back() == ':') {
            std::string name = content.substr(0, content.size() - 1);
            trim(name);
            if (name == "aw") {
                section    = &cfg.aw;
                cfg.has_aw = true;
            } else if (name == "ar") {
                section    = &cfg.ar;
                cfg.has_ar = true;
            } else {
                fprintf(stderr, "%s:%d: unknown section '%s' (expected 'aw' or 'ar')\n",
                        path, line_no, name.c_str());
                exit(1);
            }
            entry = nullptr;
            continue;
        }

        if (section == nullptr) {
            fprintf(stderr, "%s:%d: stray content outside of any section\n", path, line_no);
            exit(1);
        }

        // List item start: "- key: value"
        if (content.size() >= 2 && content[0] == '-' && content[1] == ' ') {
            section->push_back(ConfigEntry{0, 0, 0});
            entry   = &section->back();
            content = content.substr(2);
        } else if (entry == nullptr) {
            fprintf(stderr,
                "%s:%d: expected list item ('- mask: ...') before continuation\n",
                path, line_no);
            exit(1);
        }

        size_t colon = content.find(':');
        if (colon == std::string::npos) {
            fprintf(stderr, "%s:%d: expected 'key: value'\n", path, line_no);
            exit(1);
        }
        std::string key = content.substr(0, colon);
        std::string val = content.substr(colon + 1);
        trim(key);
        trim(val);

        if (key == "valid") {
            if      (val == "true"  || val == "1") entry->valid = true;
            else if (val == "false" || val == "0") entry->valid = false;
            else {
                fprintf(stderr, "%s:%d: cannot parse '%s' as bool (expected true|false|0|1)\n",
                        path, line_no, val.c_str());
                exit(1);
            }
            continue;
        }

        uint64_t v = 0;
        if (!parse_u64(val.c_str(), v)) {
            fprintf(stderr, "%s:%d: cannot parse '%s' as integer\n",
                    path, line_no, val.c_str());
            exit(1);
        }
        if      (key == "tag")                     entry->tag   = v;
        else if (key == "len")                     entry->len   = v;
        else if (key == "value" || key == "user")  entry->value = v;
        else {
            fprintf(stderr, "%s:%d: unknown field '%s' (expected tag|len|value|valid)\n",
                    path, line_no, key.c_str());
            exit(1);
        }
    }
    fclose(f);
    return cfg;
}

static void apply_config(Accel                          &accel,
                         uint64_t                        endpoint,
                         const std::vector<ConfigEntry> &entries) {
    if (entries.size() > cam_range::NUM_ENTRIES) {
        fprintf(stderr, "error: %s section has %zu entries (max %u)\n",
                endpoint_name(endpoint), entries.size(), cam_range::NUM_ENTRIES);
        exit(1);
    }
    const uint32_t user_width = endpoint_user_width(endpoint);
    const uint64_t user_max   = (1ULL << user_width) - 1;

    // Prep every Entry first so the hardware-write loop below is a tight
    // program_entry-only measurement (no validation, no printf).
    Entry prepped[cam_range::NUM_ENTRIES];
    for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
        if (i < entries.size()) {
            const ConfigEntry &c = entries[i];
            if (c.value > user_max) {
                fprintf(stderr,
                    "error: %s[%u] value=0x%lx exceeds user_width=%u (max 0x%lx)\n",
                    endpoint_name(endpoint), i, c.value, user_width, user_max);
                exit(1);
            }
            if (c.valid && c.len == 0) {
                fprintf(stderr,
                    "warning: %s[%u] len=0 — entry can never match\n"
                    "         tag=0x%016lx\n",
                    endpoint_name(endpoint), i, c.tag);
            }
            if (c.valid && c.len != 0 && c.tag + c.len < c.tag) {
                fprintf(stderr,
                    "warning: %s[%u] tag+len wraps past 2^64 — upper portion will not match\n"
                    "         tag=0x%016lx len=0x%016lx\n",
                    endpoint_name(endpoint), i, c.tag, c.len);
            }
            prepped[i] = Entry{c.tag, c.len, c.value, c.valid};
        } else {
            prepped[i] = Entry{0, 0, 0, false};
        }
    }

    auto t0 = std::chrono::steady_clock::now();
    for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
        program_entry(accel, endpoint, i, prepped[i]);
    }
    auto t1 = std::chrono::steady_clock::now();
    auto us = std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count();
    fprintf(stderr, "TIMING program %s: %u entries in %ld us (%.2f us/entry)\n",
            endpoint_name(endpoint), cam_range::NUM_ENTRIES,
            (long)us, (double)us / cam_range::NUM_ENTRIES);

    for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
        const Entry &e = prepped[i];
        printf("%s[%u] <- tag=0x%016lx len=0x%016lx value=0x%lx valid=%u\n",
               endpoint_name(endpoint), i, e.tag, e.len, e.user, (unsigned)e.valid);
    }
}

// -------------------------------------------------------------------------
// CLI args (parsed via cli.hpp's Param framework — same style as e2e.cpp).
// The YAML body is still parsed by parse_config above; cli.hpp only handles
// the top-level command-line flags.
// -------------------------------------------------------------------------

struct CamArgs {
    const char *config  = nullptr;
    bool        show    = false;
    bool        clear   = false;
    bool        no_show = false;
};

static const Param params[] = {
    PARAM(CamArgs, "-config",  config,  P_STR,  false),
    PARAM(CamArgs, "-show",    show,    P_BOOL, false),
    PARAM(CamArgs, "-clear",   clear,   P_BOOL, false),
    PARAM(CamArgs, "-no-show", no_show, P_BOOL, false),
};
static constexpr int N_PARAMS = sizeof(params) / sizeof(params[0]);

int main(int argc, char **argv) {
    CamArgs args;
    if (!parse_args(argc, argv, params, N_PARAMS, &args)) {
        return 1;
    }

    Accel accel;

    if (args.show) {
        print_cam(accel, kv_e2e_endpoint::CAM_AW_RANGE);
        print_cam(accel, kv_e2e_endpoint::CAM_AR_RANGE);
        return 0;
    }

    if (args.clear) {
        const uint64_t both[] = {kv_e2e_endpoint::CAM_AW_RANGE, kv_e2e_endpoint::CAM_AR_RANGE};
        for (uint64_t ep : both) {
            Entry zero = {0, 0, 0, false};
            auto t0 = std::chrono::steady_clock::now();
            for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
                program_entry(accel, ep, i, zero);
            }
            auto t1 = std::chrono::steady_clock::now();
            auto us = std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count();
            fprintf(stderr, "TIMING clear   %s: %u entries in %ld us (%.2f us/entry)\n",
                    endpoint_name(ep), cam_range::NUM_ENTRIES,
                    (long)us, (double)us / cam_range::NUM_ENTRIES);
            printf("cleared %s CAM (endpoint %lu)\n", endpoint_name(ep), ep);
        }
    }

    if (args.config != nullptr) {
        CamConfig cfg = parse_config(args.config);
        if (cfg.has_aw) apply_config(accel, kv_e2e_endpoint::CAM_AW_RANGE, cfg.aw);
        if (cfg.has_ar) apply_config(accel, kv_e2e_endpoint::CAM_AR_RANGE, cfg.ar);
    }

    if (!args.no_show) {
        print_cam(accel, kv_e2e_endpoint::CAM_AW_RANGE);
        print_cam(accel, kv_e2e_endpoint::CAM_AR_RANGE);
    }
    return 0;
}
