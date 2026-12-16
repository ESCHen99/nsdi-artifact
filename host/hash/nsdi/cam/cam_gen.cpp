// Generate a CAM YAML config that maps the top-N hottest data_addrs for a
// given Zipf alpha. The output is in the format consumed by `cam -config`.
//
// Pipeline:
//   1. Open /dev/fpga_buf to learn the table base address (stable across
//      runs because the kernel hands back the same DMA buffer each time).
//   2. Run a Zipf(alpha) sampler over the requested key range for NUM_SAMPLES draws.
//   3. Slice the count-sorted hot list to ranks [offset, offset + top_n).
//   4. Run each through the get.sv address frontend (mirrors
//      hw/request_gen/addr_pipeline.sv) to compute its data_addr.
//   5. Emit a {tag, len, value, valid} entry per hot key under `ar:`.
//
// tag/len semantics — from hw/cam/cam_comp_pipelines.sv:
//
//     match[i] = tbl_valid[i] && ((addr - tbl_tag[i]) < tbl_len[i])  // unsigned
//
// `tag` is the inclusive base of the matching range; `len` is its length
// in bytes. So an entry covers exactly [tag, tag + len). For each hot
// slot we set tag = data_addr (first byte of slot data[0]) and
// len = SLOT_DATA_LINES * 64. That covers exactly the 8 data cache lines
// of the slot — the bucket lock and slot key lines are excluded by
// construction, with no spillover into adjacent slots.
//
// Build:  make cam_gen
// Run:    ./cam_gen -alpha 1.0 -top-n 32 -offset 0 -value 0x01 \
//             > cam_config/top_1.0_k32_o0_v1.yaml
//         ./cam -config cam_config/top_1.0_k32_o0_v1.yaml
//
// -top-n   N : number of entries in the emitted CAM (default 64, cap 64).
// -offset  O : skip the top-O hottest before slicing the window; the
//              emitted YAML covers ranks [O, O+N) of the count-sorted list.
//              offset=0 reproduces the legacy top-N behavior.

#include "e2e.hpp"
#include "cli.hpp"
#include "dma/fpga_buf.h"

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

#include <fcntl.h>
#include <sys/ioctl.h>
#include <unistd.h>

// =========================================================================
// Knobs
// =========================================================================

static constexpr uint32_t NUM_SAMPLES           = 1'000'000;
static constexpr uint64_t RNG_SEED              = 0xDEADBEEFCAFEBABEull;
static constexpr uint32_t HASH_NUM_BUCKETS_POW  = NUM_BUCKETS_POWER;
static constexpr uint32_t HASH_SLOTS_PER_BKT_POW = SLOTS_PER_BUCKET_POW;
static constexpr uint32_t HASH_SLOT_KEY_LINES   = SLOT_KEY_LINES;
static constexpr uint32_t HASH_SLOT_DATA_LINES  = SLOT_DATA_LINES;

#undef NUM_BUCKETS_POWER
#undef SLOTS_PER_BUCKET_POW
#undef SLOT_KEY_LINES
#undef SLOT_DATA_LINES

// Hardware cap on CAM entries (the AR-side range CAM has 64 slots). The
// run-time -top-n flag is silently capped at this value.
static constexpr uint32_t CAM_MAX_ENTRIES       = 64;

// Length of the contiguous slot-data window covered by each CAM entry.
// HASH_SLOT_DATA_LINES cache lines = the full data region of one slot.
// Combined with tag = data_addr (first byte of data[0]), this covers
// exactly [data[0], data[HASH_SLOT_DATA_LINES-1] + 1) — no lock, no key, no
// spillover into adjacent slots.
static constexpr uint64_t DATA_REGION_LEN       = uint64_t(HASH_SLOT_DATA_LINES) * 64;

// =========================================================================
// Address pipeline — mirrors hw/request_gen/addr_pipeline.sv (data_addr only).
// =========================================================================
static constexpr uint32_t BUCKET_MULT = 0x9E3779B1u;  // golden ratio * 2^32
static constexpr uint32_t SLOT_MULT   = 0x85EBCA6Bu;  // MurmurHash3 finalizer

static uint64_t key_to_data_addr(uint32_t key, uint64_t base) {
    const uint32_t bucket_hash   = key * BUCKET_MULT;
    const uint32_t slot_hash     = key * SLOT_MULT;
    const uint32_t bucket_idx    = bucket_hash >> (32u - HASH_NUM_BUCKETS_POW);
    const uint32_t slot_idx      = slot_hash   >> (32u - HASH_SLOTS_PER_BKT_POW);
    const uint32_t slot_lines    = HASH_SLOT_KEY_LINES + HASH_SLOT_DATA_LINES;
    const uint32_t bucket_offset = bucket_idx * (1u + (slot_lines << HASH_SLOTS_PER_BKT_POW));
    const uint32_t data_intra    = 1u + slot_idx * slot_lines + HASH_SLOT_KEY_LINES;
    return base + (static_cast<uint64_t>(bucket_offset + data_intra) << 6);
}

// =========================================================================
// CLI args
// =========================================================================
struct Args {
    double   alpha     = 1.0;  // Zipf shape (matches sweep.py PARAMS["alpha"]).
    uint64_t key_range = 16384;
    uint8_t  value     = 0x1;  // aruser replacement written into each entry.
    // Sliding-window selection over the count-sorted hot list:
    //   top_n  = window size (number of entries emitted, ≤ CAM_MAX_ENTRIES)
    //   offset = number of hottest keys to skip before the window starts
    // The emitted entries cover ranks [offset, offset + top_n) of the
    // sorted-by-count list. offset=0 reproduces the legacy top-N behavior.
    uint64_t top_n     = CAM_MAX_ENTRIES;
    uint64_t offset    = 0;
};

static const Param params[] = {
    PARAM(Args, "-alpha",     alpha,     P_F64, false),
    PARAM(Args, "-key-range", key_range, P_U64, false),
    PARAM(Args, "-value",     value,     P_U8,  false),
    PARAM(Args, "-top-n",     top_n,     P_U64, false),
    PARAM(Args, "-offset",    offset,    P_U64, false),
};
static constexpr int N_PARAMS = sizeof(params) / sizeof(params[0]);

// =========================================================================
// main
// =========================================================================
int main(int argc, char **argv) {
    Args args;
    if (!parse_args(argc, argv, params, N_PARAMS, &args))
        return 1;

    // Discover the table base address from /dev/fpga_buf.
    uint64_t table_base = 0;
    {
        int buf_fd = open("/dev/fpga_buf", O_RDWR);
        if (buf_fd < 0) {
            fprintf(stderr, "error: open /dev/fpga_buf: %s\n", strerror(errno));
            return 1;
        }
        struct fpga_buf_info buf_info;
        if (ioctl(buf_fd, FPGA_BUF_GET_INFO, &buf_info) < 0) {
            fprintf(stderr, "error: ioctl FPGA_BUF_GET_INFO: %s\n", strerror(errno));
            close(buf_fd);
            return 1;
        }
        table_base = buf_info.phys_addr;
        close(buf_fd);
    }

    const uint32_t key_range = static_cast<uint32_t>(args.key_range);

    // Sample and count.
    ZipfSampler           zipf(key_range, args.alpha, RNG_SEED);
    std::vector<uint64_t> counts(key_range, 0);
    for (uint32_t i = 0; i < NUM_SAMPLES; ++i)
        counts[zipf.sample()]++;

    // Build the count-sorted hot list, then slice [offset, offset + top_n).
    uint32_t top_n = static_cast<uint32_t>(
        args.top_n < CAM_MAX_ENTRIES ? args.top_n : CAM_MAX_ENTRIES);
    uint32_t offset = static_cast<uint32_t>(args.offset);

    std::vector<uint32_t> full;
    full.reserve(key_range);
    for (uint32_t k = 0; k < key_range; ++k)
        if (counts[k] > 0) full.push_back(k);
    std::sort(full.begin(), full.end(),
              [&](uint32_t a, uint32_t b) { return counts[a] > counts[b]; });

    std::vector<uint32_t> order;
    if (offset < full.size()) {
        const uint32_t end = std::min<uint32_t>(offset + top_n,
                                                static_cast<uint32_t>(full.size()));
        order.assign(full.begin() + offset, full.begin() + end);
    }

    // Emit YAML on stdout. Comments (`#`) are stripped by cam.cpp's parser.
    printf("# cam_gen -alpha %.4f -value 0x%02x -top-n %u -offset %u\n",
           args.alpha, args.value, top_n, offset);
    printf("# table_base=0x%016lx key_range=%u num_samples=%u top_n=%u offset=%u entries=%zu\n",
           (unsigned long)table_base, key_range, NUM_SAMPLES,
           top_n, offset, order.size());
    printf("# each entry covers %u cache lines (%lu B) of slot data exactly\n",
           HASH_SLOT_DATA_LINES, (unsigned long)DATA_REGION_LEN);
    printf("#\n");
    printf("# rank   count       key         data_addr\n");
    for (size_t i = 0; i < order.size(); ++i) {
        const uint32_t k = order[i];
        const uint64_t d = key_to_data_addr(k, table_base);
        printf("# %2zu  %10lu  0x%08x  0x%016lx\n",
               offset + i, (unsigned long)counts[k], k, (unsigned long)d);
    }

    printf("\nar:\n");
    for (uint32_t k : order) {
        const uint64_t data_addr = key_to_data_addr(k, table_base);
        printf("  - tag:   0x%016lx\n", (unsigned long)data_addr);
        printf("    len:   0x%016lx\n", (unsigned long)DATA_REGION_LEN);
        printf("    value: 0x%02x\n",   (unsigned)args.value);
        printf("    valid: true\n");
    }
    return 0;
}
