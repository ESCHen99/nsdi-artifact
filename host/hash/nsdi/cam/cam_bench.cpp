#include "kv-e2e.hpp"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

// Small host-side benchmark for the CAM programming path.  The measured
// interval includes the four reg_write() calls used for one CAM entry and
// their underlying BAR writes/fences, but not PCIe protocol overhead that is
// outside this process.

static constexpr uint32_t DEFAULT_REPS = 100;

static void usage(const char *prog) {
    fprintf(stderr, "usage: %s [-endpoint aw|ar] [-reps N]\n", prog);
}

static bool parse_args(int argc, char **argv, uint64_t &endpoint,
                       uint32_t &reps) {
    endpoint = kv_e2e_endpoint::CAM_AW_RANGE;
    reps = DEFAULT_REPS;

    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "-endpoint") == 0) {
            if (++i >= argc) return false;
            if (strcmp(argv[i], "aw") == 0) {
                endpoint = kv_e2e_endpoint::CAM_AW_RANGE;
            } else if (strcmp(argv[i], "ar") == 0) {
                endpoint = kv_e2e_endpoint::CAM_AR_RANGE;
            } else {
                return false;
            }
        } else if (strcmp(argv[i], "-reps") == 0) {
            if (++i >= argc) return false;
            char *end = nullptr;
            unsigned long value = strtoul(argv[i], &end, 0);
            if (*argv[i] == '\0' || *end != '\0' || value == 0 ||
                value > UINT32_MAX) {
                return false;
            }
            reps = static_cast<uint32_t>(value);
        } else {
            return false;
        }
    }
    return true;
}

static void program_entry(Accel &accel, uint64_t endpoint, uint32_t idx) {
    const uint32_t user_width = endpoint == kv_e2e_endpoint::CAM_AW_RANGE
                              ? cam_range::AW_USER_WIDTH
                              : cam_range::AR_USER_WIDTH;
    const uint64_t valid_user = (1ULL << user_width) | 1;

    accel.reg_write(endpoint, cam_range::IDX_SELECT, idx);
    accel.reg_write(endpoint, cam_range::TBL_TAG, 0x100000000ULL + idx * 0x1000ULL);
    accel.reg_write(endpoint, cam_range::TBL_LEN, 0x1000);
    accel.reg_write(endpoint, cam_range::TBL_USER, valid_user);
}

static uint64_t elapsed_ns(Accel &accel, uint64_t endpoint, uint32_t entries,
                           uint32_t reps) {
    auto start = std::chrono::steady_clock::now();
    for (uint32_t rep = 0; rep < reps; ++rep) {
        for (uint32_t idx = 0; idx < entries; ++idx)
            program_entry(accel, endpoint, idx);
    }
    auto stop = std::chrono::steady_clock::now();
    return static_cast<uint64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(stop - start).count());
}

int main(int argc, char **argv) {
    uint64_t endpoint;
    uint32_t reps;
    if (!parse_args(argc, argv, endpoint, reps)) {
        usage(argv[0]);
        return 1;
    }

    Accel accel;

    const uint64_t one_ns = elapsed_ns(accel, endpoint, 1, reps);
    const uint64_t many_ns = elapsed_ns(accel, endpoint, cam_range::NUM_ENTRIES, reps);

    const double one_avg_ns = static_cast<double>(one_ns) / reps;
    const double many_avg_ns = static_cast<double>(many_ns) / reps;

    printf("endpoint=%s reps=%u\n",
           endpoint == kv_e2e_endpoint::CAM_AW_RANGE ? "AW" : "AR", reps);
    printf("1 entry : total=%lu ns, avg=%0.2f ns (%0.3f us)\n",
           one_ns, one_avg_ns, one_avg_ns / 1000.0);
    printf("64 entries: total=%lu ns, avg=%0.2f ns (%0.3f us), per-entry=%0.2f ns\n",
           many_ns, many_avg_ns, many_avg_ns / 1000.0,
           many_avg_ns / cam_range::NUM_ENTRIES);
    return 0;
}
