#include "kv-e2e.hpp"
#include "big_zipf.hpp"
#include "e2e.hpp"
#include "cli.hpp"
#include "error.h"
#include "cust_log_entry.hpp"
#include "dma/fpga_buf.h"

#include <cassert>
#include <csignal>
#include <cerrno>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <ctime>
#include <cstring>
#include <emmintrin.h>
#include <fcntl.h>
#include <immintrin.h>
#include <algorithm>
#include <chrono>
#include <pthread.h>
#include <sched.h>
#include <sys/types.h>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

static constexpr uint64_t HASH_NUM_BUCKETS_POWER = NUM_BUCKETS_POWER;
static constexpr uint64_t HASH_SLOTS_PER_BUCKET_POW = SLOTS_PER_BUCKET_POW;
static constexpr uint64_t HASH_SLOT_KEY_LINES = SLOT_KEY_LINES;
static constexpr uint64_t HASH_SLOT_DATA_LINES = SLOT_DATA_LINES;

#undef NUM_BUCKETS_POWER
#undef SLOTS_PER_BUCKET_POW
#undef SLOT_KEY_LINES
#undef SLOT_DATA_LINES

static constexpr uint64_t PUT_RING_LOG2_DEPTH = 3;
static constexpr uint64_t PUT_RING_ENTRIES = 1ULL << PUT_RING_LOG2_DEPTH;
static constexpr uint64_t PUT_RING_BYTES = PUT_RING_ENTRIES * sizeof(cache_line_t);

// Size of the cust_log HDM write window. Used in lockstep by:
//   1. init_cust_log() to program CTRL_HIGH_H0 (FPGA stops writing here)
//   2. the host-side mmap of /dev/mem for the snoop-analyzer
// Bigger windows cost get_avg_lat: mapping a wider CXL HDM range into
// userspace registers a memory type for that PA range and perturbs the
// FPGA's coherence/GET path on the same fabric. 64 MiB (~1M entries)
// fits a 200 ms run at peak load and stays small enough to stay quiet.
static constexpr uint64_t CUST_LOG_WINDOW_BYTES = 1ULL << 30;  // 1 GiB (16M entries)
// Host consumer drains up to this many requests before flushing the
// req_head / resp_tail pointer writes, amortizing coherence traffic.
// Must be < PUT_RING_ENTRIES so a full batch can land in the resp ring
// without forcing a mid-batch flush in the steady state.
static constexpr uint64_t HOST_BATCH_MAX = 1;
// new_put req_ring marks each pushed entry with a valid bit at bit 511 of
// the cache line (high bit of byte 63). The host polls that bit instead of
// the legacy req_tail pointer, and clears byte[63] on consume so the FPGA
// can re-mark the slot on the next wrap.
static constexpr uint8_t  REQ_ENTRY_VALID_BYTE   = 63;
static constexpr uint8_t  REQ_ENTRY_VALID_MASK   = 0x80;
// Keep each ring pointer in its own cache line to match the module's
// cache-line-granular addressing assumptions and avoid false sharing.
static constexpr uint64_t PUT_PTR_SLOT_BYTES = sizeof(cache_line_t);
static constexpr uint64_t DEFAULT_PUT_AWUSER = 0;
static constexpr uint64_t DEFAULT_PUT_ARUSER = 0;

static constexpr uint64_t DEFAULT_GET_AWUSER = 0;
static constexpr uint64_t DEFAULT_GET_ARUSER = 0;
static constexpr uint64_t GET_SWAP_VALUE = 0xbeef;
static constexpr uint64_t GET_COMP_VALUE = 0;
static constexpr uint64_t GET_AWSIZE = 4;
static constexpr uint64_t GET_AWBURST = 1;
static constexpr uint64_t GET_AWATOP = 0x31;
static constexpr uint64_t GET_WSTRB = 0x000000000000FFFFULL;
static constexpr uint64_t GET_RELEASE_VALUE = 0;
static constexpr uint64_t HIST_NUM_EXACT_BINS = 512;
static constexpr uint64_t HIST_ADDR_OVERFLOW = HIST_NUM_EXACT_BINS;
static constexpr uint64_t HIST_ADDR_TOTAL = HIST_NUM_EXACT_BINS + 1;
static constexpr uint64_t HIST_POLL_LIMIT = 100000;
static constexpr uint64_t DEFAULT_GET_HIST_BIN_SHIFT_CFG = 8;
static constexpr double FPGA_TICK_NS = 2.5;
static constexpr uint64_t HIST_PLOT_WIDTH = 48;
static constexpr uint64_t HIST_PLOT_HEIGHT = 12;
static constexpr const char *HISTOGRAM_JSON_PATH = "e2e_histograms.json";
static constexpr uint64_t SHUTDOWN_POLL_LIMIT = 100000;
static constexpr useconds_t SHUTDOWN_POLL_SLEEP_US = 10;

static volatile sig_atomic_t stop_requested = 0;

struct RunConfig {
    double   alpha = 0.99;
    uint64_t key_range = 1024;
    // Single shared zipf generator: one delay for the whole stream,
    // one wr_ratio that selects what fraction of keys become PUTs.
    uint64_t delay = (1 << 12);
    uint64_t wr_ratio = 128;  // 0 = all GETs, 255 = all PUTs, 128 = 50/50
    // big_zipf_alias TS_MODE register (offset 7, bit[0]). 0 = legacy (sample
    // glob_timestamp at emit), 1 = alternate sampling mode. See
    // hw/request_gen/big_zipf_alias.sv for the precise semantics.
    uint64_t zipf_ts_mode = 0;
    // zipf_requests CTRL bit[0]=open_loop. 1 (default) = never stall the
    // inner alias; beats the wrapper's output skid can't accept are dropped
    // and counted by type into STAT_DROPPED_PUT/GET. 0 = closed-loop
    // back-pressure (skid back-pressures alias_ready). Pass `-open-loop 0`
    // on the command line to switch to closed-loop.
    uint64_t open_loop = 1;
    uint64_t put_pointer_user = DEFAULT_PUT_AWUSER;
    uint64_t put_buffer_user = DEFAULT_PUT_AWUSER;
    // Lock-txn user, split per direction. get.sv drives reg_awuser[0] onto
    // awuser for every AW txn (CAS + release) and reg_aruser[0] onto aruser
    // only for the lock-test AR. The two registers are independent; both used
    // to be fed one shared -get-lock-user value.
    uint64_t get_lock_user_aw = DEFAULT_GET_AWUSER;  // awuser[6:0], 7 bits
    uint64_t get_lock_user_ar = DEFAULT_GET_ARUSER;  // aruser[5:0], 6 bits
    uint64_t get_data_user = DEFAULT_GET_AWUSER;
    uint64_t get_hist_bin_shift_cfg = DEFAULT_GET_HIST_BIN_SHIFT_CFG;
    uint64_t put_key_offset = 0;
    // Static hot-set offset (ZIPF_ALIAS reg 15). The alias emits
    // (sampled_key + KEY_OFFSET) % KEY_LIMIT and the address pipeline hashes
    // *that* key, so this shifts the whole hot region. Programmed at bringup;
    // -num-offset-steps overrides it from t=0 when the stepper is enabled.
    uint64_t key_offset = 0;
    // axi mux bias: 0 = priority (not biased, default), 1 = force slv0,
    // 2 = force cust_log.  See axi_mux::MODE_* in kv-e2e.hpp.
    uint64_t mux_bias_axi0 = axi_mux::MODE_PRIORITY;
    uint64_t mux_bias_axi1 = axi_mux::MODE_PRIORITY;
    // cust_log sampling enable. Defaults to off; addresses are still
    // programmed to the placeholder values when disabled.
    bool     cust_log_axi0 = false;
    bool     cust_log_axi1 = false;
    uint64_t policy_period_ms = 0;   // period in ms for online policy optimization loop (0 = disabled)
    uint64_t policy_period_us = 0;   // period in us (0 = use policy_period_ms * 1000)
    // Stop the policy thread this many ms into the run (0 = run until stop_requested).
    // The workload keeps running; the CAM keeps whatever the last epoch programmed.
    uint64_t policy_exit_ms = 0;
    // Throughput timeline sampler: read GET completion counts every N us and
    // append per-interval deltas to log.txt. 0 = disabled (thread not spawned,
    // log.txt not touched).
    uint64_t timeline_period_us = 0;
    // Timeline sampler output path (see -timeline-period-us).
    const char *timeline_out = "log.txt";
    uint64_t run_ms = 100;      // how long to run before stopping (ms)
    bool     random_seed = false;
    // Debug knob: when true the host consumer thread skips the bucket
    // lock acquire/release around the data write. Functionally incorrect
    // (concurrent writers can race) but useful for isolating lock cost.
    bool     disable_lock = false;
    uint64_t num_offset_steps = 0;   // 0 = disabled (fixed offset), 4 = 4 runtime quarters
    uint64_t offset_step = 256;      // offset increment per step
    const char *timeline_csv = "";   // path to write interval performance timeline CSV
    bool     static_cam = false;     // program CAM once at start, disable online updates
    bool     no_cam_prog = false;    // run policy analysis loop but do NOT program hardware CAM
    bool     preserve_cam = false;   // keep CAM entries programmed before process startup
    const char *snap_path = "";      // per-epoch line_stats snapshot; empty = no snap dump
};

static const Param params[] = {
    PARAM(RunConfig, "-alpha", alpha, P_F64, false),
    PARAM(RunConfig, "-key-range", key_range, P_U64, false),
    PARAM(RunConfig, "-delay", delay, P_U64, false),
    PARAM(RunConfig, "-wr-ratio", wr_ratio, P_U64, false),
    PARAM(RunConfig, "-zipf-ts-mode", zipf_ts_mode, P_U64, false),
    PARAM(RunConfig, "-open-loop", open_loop, P_U64, false),
    PARAM(RunConfig, "-put-pointer-user", put_pointer_user, P_U64, false),
    PARAM(RunConfig, "-put-buffer-user", put_buffer_user, P_U64, false),
    PARAM(RunConfig, "-get-lock-user-aw", get_lock_user_aw, P_U64, false),
    PARAM(RunConfig, "-get-lock-user-ar", get_lock_user_ar, P_U64, false),
    PARAM(RunConfig, "-get-data-user", get_data_user, P_U64, false),
    PARAM(RunConfig, "-get-hist-bin-shift", get_hist_bin_shift_cfg, P_U64, false),
    PARAM(RunConfig, "-put-key-offset", put_key_offset, P_U64, false),
    PARAM(RunConfig, "-key-offset", key_offset, P_U64, false),
    PARAM(RunConfig, "-mux-bias-axi0", mux_bias_axi0, P_U64, false),
    PARAM(RunConfig, "-mux-bias-axi1", mux_bias_axi1, P_U64, false),
    PARAM(RunConfig, "-cust-log-axi0", cust_log_axi0, P_BOOL, false),
    PARAM(RunConfig, "-cust-log-axi1", cust_log_axi1, P_BOOL, false),
    PARAM(RunConfig, "-policy-period", policy_period_ms, P_U64, false),
    PARAM(RunConfig, "-policy-period-us", policy_period_us, P_U64, false),
    PARAM(RunConfig, "-policy-exit", policy_exit_ms, P_U64, false),
    PARAM(RunConfig, "-timeline-period-us", timeline_period_us, P_U64, false),
    PARAM(RunConfig, "-timeline-out", timeline_out, P_STR, false),
    PARAM(RunConfig, "-run-ms", run_ms, P_U64, false),
    PARAM(RunConfig, "-seed", random_seed, P_BOOL, false),
    PARAM(RunConfig, "-disable-lock", disable_lock, P_BOOL, false),
    PARAM(RunConfig, "-num-offset-steps", num_offset_steps, P_U64, false),
    PARAM(RunConfig, "-offset-step", offset_step, P_U64, false),
    PARAM(RunConfig, "-timeline-csv", timeline_csv, P_STR, false),
    PARAM(RunConfig, "-static-cam", static_cam, P_BOOL, false),
    PARAM(RunConfig, "-no-cam-prog", no_cam_prog, P_BOOL, false),
    PARAM(RunConfig, "-preserve-cam", preserve_cam, P_BOOL, false),
    PARAM(RunConfig, "--snap", snap_path, P_STR, false),
};
static constexpr int N_PARAMS = sizeof(params) / sizeof(params[0]);

struct HistogramRegs {
    uint64_t clear;
    uint64_t init_done;
    uint64_t bin_shift_cfg;
    uint64_t rd_addr;
    uint64_t rd_trigger;
    uint64_t rd_data_valid;
    uint64_t rd_data;
};

struct HistogramDump {
    uint64_t init_done;
    uint64_t bin_shift;
    uint64_t total;
    uint64_t overflow;
    uint64_t exact_sum;
    uint64_t bins[HIST_NUM_EXACT_BINS];
};

static void print_magic(Accel &accel, uint64_t endpoint, uint64_t reg, const char *name) {
    printf("%s: 0x%016lx\n", name, accel.reg_read(endpoint, reg));
}

static uint64_t align_up(uint64_t value, uint64_t align) {
    return (value + align - 1) & ~(align - 1);
}

static void handle_signal(int) {
    stop_requested = 1;
}

static uint64_t hist_read_word(Accel &accel, uint64_t endpoint, const HistogramRegs &regs, uint64_t addr) {
    accel.reg_write(endpoint, regs.rd_addr, addr);
    accel.reg_write(endpoint, regs.rd_trigger, 1);
    for (uint64_t poll = 0; poll < HIST_POLL_LIMIT; ++poll) {
        if ((accel.reg_read(endpoint, regs.rd_data_valid) & 0x1) != 0) {
            return accel.reg_read(endpoint, regs.rd_data);
        }
    }
    printf("histogram read timeout: endpoint=%lu addr=%lu\n", endpoint, addr);
    return 0;
}

static void wait_hist_init_done(Accel &accel, uint64_t endpoint, const HistogramRegs &regs, const char *name) {
    for (uint64_t poll = 0; poll < HIST_POLL_LIMIT; ++poll) {
        if ((accel.reg_read(endpoint, regs.init_done) & 0x1) != 0) {
            return;
        }
    }
    printf("%s histogram init timeout: endpoint=%lu\n", name, endpoint);
}

static void clear_histogram(Accel &accel, uint64_t endpoint, const HistogramRegs &regs, const char *name) {
    accel.reg_write(endpoint, regs.clear, 1);
    wait_hist_init_done(accel, endpoint, regs, name);
}

static uint64_t find_histogram_max_bin(const uint64_t *hist_bins, uint64_t num_bins) {
    uint64_t hist_max_bin = 0;
    for (uint64_t i = 0; i < num_bins; ++i) {
        if (hist_bins[i] > hist_max_bin) {
            hist_max_bin = hist_bins[i];
        }
    }
    return hist_max_bin;
}

// Linear-interpolate a percentile value (in ticks) from a HistogramDump.
// Returns NaN when there are no samples. If the percentile lies in the
// overflow bucket the lower bound of the overflow region is returned —
// the histogram only knows the count, not the actual values.
static double percentile_from_hist(const HistogramDump &hist, double pct) {
    const uint64_t total = hist.exact_sum + hist.overflow;
    if (total == 0) return std::nan("");

    // ceil so that pct=1.0 lands on the last sample, not just past it.
    const uint64_t target_rank = static_cast<uint64_t>(
        std::ceil(pct * static_cast<double>(total)));
    uint64_t cum = 0;
    for (uint64_t i = 0; i < HIST_NUM_EXACT_BINS; ++i) {
        const uint64_t cnt = hist.bins[i];
        if (cnt == 0) continue;
        if (target_rank <= cum + cnt) {
            // Linear interpolation within the bin assuming uniform fill.
            const double frac = static_cast<double>(target_rank - cum) /
                                static_cast<double>(cnt);
            const double low_ticks  = static_cast<double>(static_cast<uint64_t>(i)     << hist.bin_shift);
            const double high_ticks = static_cast<double>(static_cast<uint64_t>(i + 1) << hist.bin_shift);
            return low_ticks + frac * (high_ticks - low_ticks);
        }
        cum += cnt;
    }
    // Falls in the overflow region — only a lower bound is recoverable.
    return static_cast<double>(static_cast<uint64_t>(HIST_NUM_EXACT_BINS) << hist.bin_shift);
}

static void plot_histogram_horizontal(const char *name, const uint64_t *hist_bins, uint64_t num_bins,
                                      uint64_t hist_shift) {
    uint64_t hist_max_bin = find_histogram_max_bin(hist_bins, num_bins);
    if (hist_max_bin == 0) {
        printf("%s histogram horizontal plot: empty\n", name);
        return;
    }

    printf("%s histogram horizontal plot:\n", name);
    for (uint64_t i = 0; i < num_bins; ++i) {
        uint64_t count = hist_bins[i];
        if (count == 0) {
            continue;
        }

        uint64_t low = i << hist_shift;
        uint64_t high = ((i + 1) << hist_shift) - 1;
        double low_ns = static_cast<double>(low) * FPGA_TICK_NS;
        double high_ns = static_cast<double>(high) * FPGA_TICK_NS;
        uint64_t bar_len = (count * HIST_PLOT_WIDTH + hist_max_bin - 1) / hist_max_bin;
        if (bar_len == 0) {
            bar_len = 1;
        }

        printf("  [%3lu] %10.1f .. %10.1f ns |", i, low_ns, high_ns);
        for (uint64_t j = 0; j < bar_len; ++j) {
            putchar('#');
        }
        printf(" %lu\n", count);
    }
}

static void plot_histogram_vertical(const char *name, const uint64_t *hist_bins, uint64_t num_bins,
                                    uint64_t hist_shift) {
    uint64_t active_bins[HIST_NUM_EXACT_BINS];
    uint64_t active_count = 0;
    for (uint64_t i = 0; i < num_bins; ++i) {
        if (hist_bins[i] != 0) {
            active_bins[active_count++] = i;
        }
    }

    if (active_count == 0) {
        printf("%s histogram vertical plot: empty\n", name);
        return;
    }

    uint64_t hist_max_bin = find_histogram_max_bin(hist_bins, num_bins);
    printf("%s histogram vertical plot:\n", name);

    for (uint64_t row = HIST_PLOT_HEIGHT; row > 0; --row) {
        printf("%8.2f | ", (static_cast<double>(hist_max_bin) * row) / HIST_PLOT_HEIGHT);
        for (uint64_t col = 0; col < active_count; ++col) {
            uint64_t idx = active_bins[col];
            uint64_t level = (hist_bins[idx] * HIST_PLOT_HEIGHT + hist_max_bin - 1) / hist_max_bin;
            putchar(level >= row ? '#' : ' ');
        }
        putchar('\n');
    }

    printf("         +");
    for (uint64_t col = 0; col < active_count + 2; ++col) {
        putchar('-');
    }
    putchar('\n');

    printf("           ");
    for (uint64_t col = 0; col < active_count; ++col) {
        putchar('0' + (active_bins[col] % 10));
    }
    putchar('\n');

    printf("         bins:");
    for (uint64_t col = 0; col < active_count; ++col) {
        uint64_t idx = active_bins[col];
        uint64_t low = idx << hist_shift;
        double low_ns = static_cast<double>(low) * FPGA_TICK_NS;
        printf(" [%lu:%.1fns]", idx, low_ns);
    }
    putchar('\n');
}

static HistogramDump read_histogram(Accel &accel, uint64_t endpoint, const HistogramRegs &regs) {
    HistogramDump hist = {};
    hist.init_done = accel.reg_read(endpoint, regs.init_done);
    hist.bin_shift = accel.reg_read(endpoint, regs.bin_shift_cfg);
    hist.total = hist_read_word(accel, endpoint, regs, HIST_ADDR_TOTAL);
    hist.overflow = hist_read_word(accel, endpoint, regs, HIST_ADDR_OVERFLOW);

    for (uint64_t i = 0; i < HIST_NUM_EXACT_BINS; ++i) {
        hist.bins[i] = hist_read_word(accel, endpoint, regs, i);
        hist.exact_sum += hist.bins[i];
    }

    return hist;
}

static void print_histogram(const char *name, const HistogramDump &hist) {
    printf("%s histogram: init_done=%lu bin_shift=%lu total=%lu overflow=%lu tick_ns=%.2f\n",
           name, hist.init_done & 0x1, hist.bin_shift, hist.total, hist.overflow, FPGA_TICK_NS);

    for (uint64_t i = 0; i < HIST_NUM_EXACT_BINS; ++i) {
        uint64_t count = hist.bins[i];
        if (count != 0) {
            uint64_t low = i << hist.bin_shift;
            uint64_t high = ((i + 1) << hist.bin_shift) - 1;
            double low_ns = static_cast<double>(low) * FPGA_TICK_NS;
            double high_ns = static_cast<double>(high) * FPGA_TICK_NS;
            // printf("%s hist_bin[%3lu]: low_ticks=%lu high_ticks=%lu low_ns=%.1f high_ns=%.1f count=%lu\n",
            //        name, i, low, high, low_ns, high_ns, count);
        }
    }

    double overflow_low_ns = static_cast<double>(HIST_ADDR_OVERFLOW << hist.bin_shift) * FPGA_TICK_NS;
    printf("%s histogram summary: exact_sum=%lu overflow=%lu total=%lu overflow_ns>=%0.1f\n",
           name, hist.exact_sum, hist.overflow, hist.total, overflow_low_ns);

    // plot_histogram_horizontal(name, hist.bins, HIST_NUM_EXACT_BINS, hist.bin_shift);
    // plot_histogram_vertical(name, hist.bins, HIST_NUM_EXACT_BINS, hist.bin_shift);
}

static void write_histogram_json(FILE *file, const char *name, const HistogramDump &hist) {
    fprintf(file, "  \"%s\": {\n", name);
    fprintf(file, "    \"init_done\": %lu,\n", hist.init_done & 0x1);
    fprintf(file, "    \"bin_shift\": %lu,\n", hist.bin_shift);
    fprintf(file, "    \"tick_ns\": %.2f,\n", FPGA_TICK_NS);
    fprintf(file, "    \"total\": %lu,\n", hist.total);
    fprintf(file, "    \"overflow\": %lu,\n", hist.overflow);
    fprintf(file, "    \"exact_sum\": %lu,\n", hist.exact_sum);
    fprintf(file, "    \"bins\": [");
    for (uint64_t i = 0; i < HIST_NUM_EXACT_BINS; ++i) {
        fprintf(file, "%s%lu", i == 0 ? "" : ", ", hist.bins[i]);
    }
    fprintf(file, "]\n");
    fprintf(file, "  }");
}

static bool write_histograms_json(const char *path, const HistogramDump &put_hist, const HistogramDump &get_hist) {
    FILE *file = fopen(path, "w");
    if (file == nullptr) {
        fprintf(stderr, "failed to open histogram output %s: %s\n", path, strerror(errno));
        return false;
    }

    fprintf(file, "{\n");
    write_histogram_json(file, "put", put_hist);
    fprintf(file, ",\n");
    write_histogram_json(file, "get", get_hist);
    fprintf(file, "\n}\n");

    if (fclose(file) != 0) {
        fprintf(stderr, "failed to close histogram output %s: %s\n", path, strerror(errno));
        return false;
    }
    return true;
}

static constexpr uint64_t HOST_SWAP_VALUE = 0x1000;
static constexpr uint64_t HOST_COMP_VALUE = 0;

struct HostConsumerStats {
    // Timestamped at boundaries (t0..t3, t3a, t4) so the region deltas sum
    // exactly to e2e — no unaccounted rdtsc / gap overhead in the residual.
    // pop           = t1  - t0  : read req entry + advance req_head
    // lock_acq      = t2  - t1  : bucket/slot compute + TTS+CAS to acquire lock
    // data_write    = t3  - t2  : write HASH_SLOT_DATA_LINES into the slot
    // lock_release  = t3a - t3  : atomic store releasing the bucket lock
    // resp_buf_push = t4  - t3a : enqueue response (incl. ring-full slow path)
    // resp_push     = t4  - t3  : lock_release + resp_buf_push (kept for compat)
    // e2e           = t4  - t0  : whole iteration (== sum of the four parts)
    uint64_t pop_tsc_sum = 0;
    uint64_t pop_count = 0;
    uint64_t lock_acq_tsc_sum = 0;
    uint64_t lock_acq_count = 0;
    // Number of CAS attempts that failed (lock was taken between the
    // load and the CAS — typically the FPGA GET path racing us). The
    // outer for(;;) re-spins on each failure, so this also equals
    // (CAS attempts - successful acquires).
    uint64_t lock_cas_fail_count = 0;
    uint64_t data_write_tsc_sum = 0;
    uint64_t data_write_count = 0;
    uint64_t lock_release_tsc_sum = 0;
    uint64_t lock_release_count = 0;
    uint64_t resp_buf_push_tsc_sum = 0;
    uint64_t resp_buf_push_count = 0;
    uint64_t resp_push_tsc_sum = 0;
    uint64_t resp_push_count = 0;
    uint64_t e2e_tsc_sum = 0;
    uint64_t e2e_count = 0;

    static constexpr uint32_t PUT_SAMPLE_STRIDE_MASK = 0x3F; // 1-in-64 stride
    static constexpr uint32_t PUT_SAMPLE_RING_SIZE   = 4096; // 16 KB fixed buffer
    uint32_t sampled_put_keys[PUT_SAMPLE_RING_SIZE] = {};
    uint64_t sampled_put_count = 0;
};

// Pin the calling thread to a single CPU. Requires that CPU to already
// be in the inherited affinity mask (sweep.py launches e2e with
// `taskset -c 1,2`, so cores 1 and 2 are valid pin targets here).
static void pin_thread_to_core(int cpu, const char *label) {
    cpu_set_t cpus;
    CPU_ZERO(&cpus);
    CPU_SET(cpu, &cpus);
    if (pthread_setaffinity_np(pthread_self(), sizeof(cpus), &cpus) != 0) {
        printf("%s: pthread_setaffinity_np to core %d failed: %s\n",
               label, cpu, strerror(errno));
    }
}

static void run_host_consumer(HashT *hash_va,
                              cache_line_t *req_buf_va,
                              cache_line_t *resp_buf_va,
                              volatile uint64_t *req_head_va,
                              volatile uint64_t *resp_head_va,
                              volatile uint64_t *resp_tail_va,
                              uint64_t key_range,
                              uint64_t put_key_offset,
                              bool disable_lock,
                              HostConsumerStats *stats) {
    pin_thread_to_core(1, "host-consumer");
    const uint64_t req_mask = PUT_RING_ENTRIES - 1;
    const uint64_t resp_mask = PUT_RING_ENTRIES - 1;
    uint64_t req_head = *req_head_va & req_mask;
    uint64_t resp_tail = *resp_tail_va & resp_mask;
    const uint64_t key_offset = key_range ? (put_key_offset % key_range) : 0;

    while (!stop_requested) {
        // Spin until the entry at the current req_head slot has its
        // valid bit set (FPGA-side new_put req_ring sets bit 511 / byte 63
        // alongside the key+timestamp write). Polling outside the timed
        // region keeps idle cycles out of the per-iteration stats.
        volatile uint8_t *valid_byte =
            &((volatile cache_line_t *)&req_buf_va[req_head])->byte[REQ_ENTRY_VALID_BYTE];
        while (!stop_requested && (*valid_byte & REQ_ENTRY_VALID_MASK) == 0) {
            // busy wait — coherence delivers the FPGA's write
        }
        if (stop_requested) goto done;

        uint64_t batch_n = 0;
        while (!stop_requested && batch_n < HOST_BATCH_MAX) {
            volatile cache_line_t *entry =
                (volatile cache_line_t *)&req_buf_va[req_head];
            if ((entry->byte[REQ_ENTRY_VALID_BYTE] & REQ_ENTRY_VALID_MASK) == 0) {
                break;
            }
            // Boundary timestamps: t0..t4. Each region delta is t_{i+1}-t_i,
            // and e2e = t4 - t0 == sum of the four deltas by construction.
            // Any rdtsc latency or work that happened in a "gap" under the
            // old paired-rdtsc scheme is now folded into the adjacent region.
            _mm_mfence();
            uint64_t t0 = __rdtsc();

            // ── pop ─────────────────────────────────────────────────────
            cache_line_t req_entry = req_buf_va[req_head];
            uint32_t key = req_entry.word[0];
            if (key_range) {
                key = static_cast<uint32_t>((static_cast<uint64_t>(key) + key_offset) % key_range);
            }
            uint64_t timestamp = 0;
            memcpy(&timestamp, req_entry.byte + sizeof(uint32_t), sizeof(timestamp));

            if ((stats->pop_count & HostConsumerStats::PUT_SAMPLE_STRIDE_MASK) == 0) {
                stats->sampled_put_keys[stats->sampled_put_count++ & (HostConsumerStats::PUT_SAMPLE_RING_SIZE - 1)] = key;
            }

            // Clear the valid bit so the next FPGA push to this slot is
            // distinguishable from the stale valid=1 we just consumed.
            // FPGA's wstrb only touches bytes 0-15 + 63, so leaving the
            // rest of the line at zero is fine.
            req_buf_va[req_head].byte[REQ_ENTRY_VALID_BYTE] = 0;

            req_head = (req_head + 1) & req_mask;
            *req_head_va = req_head;

            // *req_head_va write deferred to end of batch to amortize coherence traffic.
            _mm_mfence();
            uint64_t t1 = __rdtsc();

            // ── lock_acq (incl. bucket/slot compute) ────────────────────
            // disable_lock=true skips the TTS+CAS (debug only — concurrent
            // GETs can race the data write).
            uint32_t b = hash_to_bucket(key);
            uint32_t s = hash_to_slot(key);
            volatile uint64_t *lock_va = &hash_va->bucket[b].lock.dword[0];
            if (!disable_lock) {
                for (;;) {
                    while (*lock_va != HOST_COMP_VALUE) {
                        if (stop_requested) goto done;
                    }
                    uint64_t expected = HOST_COMP_VALUE;
                    if (__atomic_compare_exchange_n(
                            (uint64_t *)lock_va, &expected, HOST_SWAP_VALUE,
                            false, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
                        break;
                    stats->lock_cas_fail_count++;
                }
            }
            _mm_mfence();
            uint64_t t2 = __rdtsc();

            // ── data_write ──────────────────────────────────────────────
            for(int idata = 0; idata < HASH_SLOT_DATA_LINES; idata++){
                hash_va->bucket[b].slot[s].data[idata].dword[0] = key;
                hash_va->bucket[b].slot[s].data[idata].dword[1] = timestamp;
            }

            // usleep(100);
            
            _mm_mfence();
            uint64_t t3 = __rdtsc();

            // ── lock_release ────────────────────────────────────────────
            if (!disable_lock) {
                __atomic_store_n((uint64_t *)lock_va, HOST_COMP_VALUE, __ATOMIC_RELEASE);
            }
            _mm_mfence();
            uint64_t t3a = __rdtsc();

            // ── resp_buf_push (enqueue response, incl. ring-full slow path) ──
            while (!stop_requested) {
                // uint64_t resp_head = 999999; //*resp_head_va & resp_mask;
                uint64_t resp_head = *resp_head_va & resp_mask;
                uint64_t resp_tail_next = (resp_tail + 1) & resp_mask;
                if (resp_tail_next != resp_head) {
                    resp_buf_va[resp_tail] = req_entry;
                    // === FLUSH (resp data) === comment out to disable ===
                    // _mm_clflush((const void *)&resp_buf_va[resp_tail]);
                    // === END FLUSH ===
                    resp_tail = resp_tail_next;
                    // *resp_tail_va write deferred to end of batch.
                    break;
                }
                // Resp ring full: flush deferred pointer updates so the
                // FPGA can see new responses and drain, otherwise we
                // deadlock waiting for resp_head to advance.
                // *resp_tail_va = resp_tail;
                // === FLUSH (resp tail) === comment out to disable ===
                // _mm_clflush((const void *)resp_tail_va);
                // === END FLUSH ===
            }
            _mm_mfence();
            uint64_t t4 = __rdtsc();

            stats->pop_tsc_sum         += t1  - t0;
            stats->pop_count++;
            stats->lock_acq_tsc_sum    += t2  - t1;
            stats->lock_acq_count++;
            stats->data_write_tsc_sum  += t3  - t2;
            stats->data_write_count++;
            stats->lock_release_tsc_sum  += t3a - t3;
            stats->lock_release_count++;
            stats->resp_buf_push_tsc_sum += t4  - t3a;
            stats->resp_buf_push_count++;
            stats->resp_push_tsc_sum   += t4  - t3;
            stats->resp_push_count++;
            stats->e2e_tsc_sum         += t4  - t0;
            stats->e2e_count++;
            batch_n++;
        }
        if (batch_n) {
            *req_head_va = req_head;
            *resp_tail_va = resp_tail;
            // === FLUSH (resp tail) === comment out to disable ===
            // _mm_clflush((const void *)resp_tail_va);
            // === END FLUSH ===
        }
    }
done:
    // Final flush: a goto-done from the lock spin or the resp-full spin
    // may have left local req_head/resp_tail ahead of the FPGA-visible
    // pointers. Publish them so the FPGA sees a consistent state on
    // shutdown.
    *req_head_va = req_head;
    *resp_tail_va = resp_tail;
    // === FLUSH (resp tail) === comment out to disable ===
    _mm_clflush((const void *)resp_tail_va);
    // === END FLUSH ===
}

// Initialize cust_log: disable, strobe the counter clear, and program the
// base/high address window for the logger write sequencer. Does NOT enable
// sampling — the caller turns it on separately if wanted, and the shutdown
// path is responsible for disabling it again.
//
// Uses the low 4 GiB of the HDM range as the write window. The RTL's
// addr sequencer only uses base_h0/high_h0; the offset-2/4 "h1" address
// regs exist but are dead, so we don't touch them.
static void init_cust_log(Accel &accel, uint64_t endpoint, const char *label) {
    constexpr uint64_t CUST_LOG_BASE_H0 = HDM_BASE;
    constexpr uint64_t CUST_LOG_HIGH_H0 = HDM_BASE + CUST_LOG_WINDOW_BYTES;

    // Disable + clear counters before reprogramming.
    accel.reg_write(endpoint, cust_log::CTRL,
                    cust_log::CTRL_CLEAR_COUNTER);

    accel.reg_write(endpoint, cust_log::BASE_H0, CUST_LOG_BASE_H0);
    accel.reg_write(endpoint, cust_log::HIGH_H0, CUST_LOG_HIGH_H0);

    printf("%s init: base_h0=0x%016lx high_h0=0x%016lx (sampling left disabled)\n",
           label, CUST_LOG_BASE_H0, CUST_LOG_HIGH_H0);
}

struct CustLogCounters {
    uint64_t h0_counter;
    uint64_t h1_counter;
    uint64_t b_accept_counter;
};

// Clear all cam_range::NUM_ENTRIES entries of Hardware CAM range rewriters (both AW and AR)
static void clear_cam_range(Accel &accel) {
    for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
        accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::IDX_SELECT, i);
        accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_TAG, 0);
        accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_LEN, 0);
        accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_USER, 0);

        accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::IDX_SELECT, i);
        accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_TAG, 0);
        accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_LEN, 0);
        accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_USER, 0);
    }
}

struct TimelineSample {
    uint64_t epoch;
    uint64_t timestamp_ms;
    double   interval_lat_ns;
    double   interval_kops;
    double   cam_coverage_pct;
    size_t   cam_ranges;
    uint64_t key_offset;
    uint64_t interval_samples;
};

struct PolicyStepperStats {
    uint64_t epochs          = 0;
    uint64_t entries_seen    = 0;
    uint64_t nonzero_entries = 0;
    uint64_t rd_events       = 0;
    uint64_t wr_events       = 0;
    uint64_t h0_events       = 0;
    uint64_t h1_events       = 0;
    uint64_t flush_ns_sum    = 0;
    uint64_t decode_ns_sum   = 0;
    uint64_t sort_ns_sum     = 0;
    uint64_t epoch_ns_sum    = 0;
    std::vector<TimelineSample> timeline;
};

// DCOH (Device Coherence) Cache Hint constants (Intel CAFU AXI user signals):
//   4'b0000 (0x0): Non-cacheable (Do not allocate DCOH cache, bypass)
//   4'b0001 (0x1): Cacheable Shared (Desired DCOH cache state = Shared)
//   4'b0010 (0x2): Cacheable Owned (Desired DCOH cache state = Exclusive/Modified)
static constexpr uint64_t DCOH_NON_CACHEABLE    = 0x0;
static constexpr uint64_t DCOH_CACHEABLE_SHARED = 0x1;
static constexpr uint64_t DCOH_CACHEABLE_OWNED  = 0x2;
// DEBUG: force GET AR/AW to non-cacheable and pin the first 32 hot
// Data[0..7] lines (512 B each) into CAM_AR_RANGE as cacheable-shared.
// Params: accel_ (Accel &), cfg_ (RunConfig & with get_lock_user_aw/ar), hash_pa_ (uint64_t).
#define DEBUG_PROGRAM_CAM_AR(accel_, cfg_, hash_pa_) do { \
    for (int _dbg_cam_iii = 0; _dbg_cam_iii < 64; ++_dbg_cam_iii) { \
        (accel_).reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::IDX_SELECT, _dbg_cam_iii); \
        (accel_).reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_TAG, (hash_pa_) + slot_data_offset(hash_to_bucket(_dbg_cam_iii), hash_to_slot(_dbg_cam_iii), 0)); \
        (accel_).reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_LEN, 512); \
        (accel_).reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_USER, (1ULL << cam_range::AR_USER_WIDTH) | DCOH_CACHEABLE_SHARED); \
    } \
} while (0)

#define DEBUG_PROGRAM_CAM_AW(accel_, cfg_, hash_pa_) do { \
    for (int _dbg_cam_iii = 0; _dbg_cam_iii < 64; ++_dbg_cam_iii) { \
        (accel_).reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::IDX_SELECT, _dbg_cam_iii); \
        (accel_).reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_TAG, (hash_pa_) + slot_key_offset(hash_to_bucket(_dbg_cam_iii), hash_to_slot(_dbg_cam_iii), 0)); \
        (accel_).reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_LEN, 64); \
        (accel_).reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_USER, (1ULL << cam_range::AW_USER_WIDTH) | DCOH_CACHEABLE_SHARED); \
    } \
} while (0)


// Global policy filter thresholds (manually adjustable):
static constexpr uint32_t POLICY_MIN_COUNT_AR = 10;     // Minimum access count to qualify as hot
static constexpr uint32_t POLICY_MIN_COUNT_AW = 10;     // Minimum access count to qualify as hot
static constexpr double   POLICY_MAX_RATIO = 0.30;  // Maximum snoop conflict ratio (events / count < RATIO)

struct PolicyRange {
    uint64_t base_addr;
    uint64_t len_bytes;
    uint32_t total_hits;
};

// Reverse maps a physical address within HashT to its Bucket, Slot, Sub-region (Key/Data), and matching Key(s)
static std::string format_reverse_mapped_addr(
    uint64_t addr, uint64_t len_bytes, uint64_t hash_pa,
    const std::unordered_map<uint64_t, std::vector<uint32_t>> &slot_to_keys,
    const std::unordered_map<uint32_t, std::vector<uint32_t>> &bucket_to_keys)
{
    if (addr < hash_pa || addr >= hash_pa + sizeof(HashT)) {
        char buf[128];
        snprintf(buf, sizeof(buf), "[Outside HashT: PA=0x%012lx, len=%lu]", addr, len_bytes);
        return std::string(buf);
    }

    uint64_t rel_addr = addr - hash_pa;
    uint32_t b = rel_addr / sizeof(Bucket);
    uint64_t rem_b = rel_addr % sizeof(Bucket);

    char buf[512];
    if (rem_b < sizeof(cache_line_t)) {
        // Lock line
        auto it = bucket_to_keys.find(b);
        std::string keys_str = "None";
        if (it != bucket_to_keys.end() && !it->second.empty()) {
            keys_str = "";
            size_t max_print = std::min<size_t>(5, it->second.size());
            for (size_t i = 0; i < max_print; ++i) {
                if (i > 0) keys_str += ",";
                keys_str += std::to_string(it->second[i]);
            }
            if (it->second.size() > max_print) {
                keys_str += "...(+" + std::to_string(it->second.size() - max_print) + ")";
            }
        }
        snprintf(buf, sizeof(buf), "Bucket %5u Lock | Keys=[%s]", b, keys_str.c_str());
        return std::string(buf);
    }

    uint64_t slot_rel = rem_b - sizeof(cache_line_t);
    uint32_t s = slot_rel / sizeof(Slot);
    uint64_t rem_s = slot_rel % sizeof(Slot);

    std::string region_type;
    if (rem_s < sizeof(cache_line_t) * HASH_SLOT_KEY_LINES) {
        uint64_t num_lines = len_bytes / sizeof(cache_line_t);
        if (num_lines > 1) {
            uint64_t d_end = std::min<uint64_t>(7, num_lines - 2);
            region_type = "Key+Data[0.." + std::to_string(d_end) + "]";
        } else {
            region_type = "Key";
        }
    } else {
        uint64_t d_start = (rem_s - sizeof(cache_line_t) * HASH_SLOT_KEY_LINES) / sizeof(cache_line_t);
        uint64_t num_data_lines = len_bytes / sizeof(cache_line_t);
        if (num_data_lines <= 1) {
            region_type = "Data[" + std::to_string(d_start) + "]";
        } else {
            uint64_t d_end = std::min<uint64_t>(7, d_start + num_data_lines - 1);
            region_type = "Data[" + std::to_string(d_start) + ".." + std::to_string(d_end) + "]";
        }
    }

    uint64_t bs_key = (static_cast<uint64_t>(b) << 32) | s;
    auto it = slot_to_keys.find(bs_key);
    std::string keys_str = "unknown";
    if (it != slot_to_keys.end() && !it->second.empty()) {
        keys_str = "";
        for (size_t i = 0; i < it->second.size(); ++i) {
            if (i > 0) keys_str += ",";
            keys_str += std::to_string(it->second[i]);
        }
    }

    snprintf(buf, sizeof(buf), "Bucket %5u, Slot %2u (%-14s) => Key: %s",
             b, s, region_type.c_str(), keys_str.c_str());
    return std::string(buf);
}
// Hybrid deadline sleep: coarse usleep() far from the deadline, _mm_pause()
// spin for the last ~500 us for wakeup precision. Advances deadline by
// interval_us. Returns false when stop_requested fired while waiting.
static bool sleep_until_next_epoch(std::chrono::steady_clock::time_point &deadline,
                                   uint64_t interval_us) {
    deadline += std::chrono::microseconds(interval_us);
    while (!stop_requested) {
        auto now = std::chrono::steady_clock::now();
        if (now >= deadline) break;
        auto remaining_us = std::chrono::duration_cast<std::chrono::microseconds>(deadline - now).count();
        if (remaining_us > 500) {
            usleep(remaining_us / 2);
        } else {
            _mm_pause();
        }
    }
    return !stop_requested;
}

// Pure spin wait: burns CPU until interval_us elapses. No syscalls,
// ~sub-us precision, but blocks the core the whole time.
static void pure_wait_us(uint64_t interval_us) {
    auto deadline = std::chrono::steady_clock::now()
                  + std::chrono::microseconds(interval_us);
    while (std::chrono::steady_clock::now() < deadline) {
        _mm_pause();
    }
}

// Counter reads can legitimately move backwards after a hardware clear. Treat
// the current value as the post-clear interval rather than unsigned-underflowing.
static uint64_t counter_delta(uint64_t current, uint64_t previous) {
    return current >= previous ? current - previous : current;
}

// Periodic online policy optimization and performance monitoring thread:
// Runs every cfg.policy_period_us (or 50ms interval in baseline monitoring mode)
static void run_policy_stepper(Accel &accel, const RunConfig &cfg,
                               uint64_t hash_pa,
                               const std::unordered_map<uint64_t, std::vector<uint32_t>> &slot_to_keys,
                               const std::unordered_map<uint32_t, std::vector<uint32_t>> &bucket_to_keys,
                               const CustLogEntry *log_va, uint64_t window_entries,
                               PolicyStepperStats *stats) {
    pin_thread_to_core(2, "policy-thread");
    fflush(stdout);
    const uint64_t interval_us = cfg.policy_period_us > 0 ? cfg.policy_period_us : 50000;
    const uint64_t exit_ms = cfg.policy_exit_ms; // 0 = no early exit

    auto t_start = std::chrono::steady_clock::now();
    auto next_epoch_time = t_start;
    uint64_t last_lat_sum = 0;
    uint64_t last_lat_count = 0;
    FILE *snap_file = cfg.snap_path[0] ? fopen(cfg.snap_path, "w+") : nullptr;
    FILE *cam_ar_file = fopen("cam_ar_file.txt", "w+");
    FILE *cam_aw_file = fopen("cam_aw_file.txt", "w+");

    while (!stop_requested) {
        if (!sleep_until_next_epoch(next_epoch_time, interval_us)) break;
        auto t_now = std::chrono::steady_clock::now();
        uint64_t elapsed_ms = std::chrono::duration_cast<std::chrono::milliseconds>(t_now - t_start).count();

        // Kill switch: stop steering after -policy-exit ms and let the frozen
        // CAM ride for the rest of the run. Epoch-boundary granularity, so we
        // overshoot by at most one policy period.
        if (exit_ms && elapsed_ms >= exit_ms) {
            fprintf(stderr, "policy: exit at %lu ms (-policy-exit %lu), CAM holds last programming\n",
                    elapsed_ms, exit_ms);
            break;
        }

        // 1. Sample GET latency counters
        uint64_t cur_lat_sum   = accel.reg_read(kv_e2e_endpoint::GET, get::AVG_LAT_SUM);
        uint64_t cur_lat_count = accel.reg_read(kv_e2e_endpoint::GET, get::AVG_LAT_COUNT);
        uint64_t d_count = counter_delta(cur_lat_count, last_lat_count);
        uint64_t d_sum   = counter_delta(cur_lat_sum, last_lat_sum);
        double interval_lat_ns = d_count ? (double)d_sum / d_count * FPGA_TICK_NS : 0.0;
        double interval_kops   = (double)d_count / (interval_us / 1000.0);
        last_lat_sum   = cur_lat_sum;
        last_lat_count = cur_lat_count;
        uint64_t cur_key_offset = accel.reg_read(kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::KEY_OFFSET);


        auto t_ep_start = std::chrono::steady_clock::now();

        // CORE OF POLICY
        if (cfg.policy_period_us > 0 && log_va) {
            // Stop cust_log
            accel.reg_write(kv_e2e_endpoint::CUST_LOG, cust_log::CTRL, 0);

            // Read samples (capped to MAX_EPOCH_SAMPLES to keep epoch duration < 30us)
            constexpr uint64_t MAX_EPOCH_SAMPLES = (1<<20);
            const uint64_t b_cnt = accel.reg_read(kv_e2e_endpoint::CUST_LOG, cust_log::B_ACCEPT_COUNTER);
            stats->entries_seen += b_cnt;

            struct LineMetrics {
                uint32_t count    = 0; // direct accesses (rd_val + wr_val)
                uint32_t aw_count = 0;
                uint32_t ar_count = 0;
                uint32_t n_events = 0; // snoop events (h0_val + h1_val)
            };
            std::unordered_map<uint64_t, LineMetrics> line_stats;

            // Snapshot newest entries into a reusable local buffer, then decode
            // from L1: keeps the CXL stream sequential (no hash-insert stalls
            // interleaved) and flushes each line after use — one fence per epoch
            // suffices for next epoch to observe fresh data.
            auto t_dec_start = std::chrono::steady_clock::now();
            static CustLogEntry snap[10000];
            constexpr uint64_t SNAP_MAX = sizeof(snap) / sizeof(snap[0]);
            const uint64_t n_snap = std::min(b_cnt, SNAP_MAX);
            const uint64_t snap_start = b_cnt - n_snap;
            memcpy(snap, &log_va[snap_start], n_snap * sizeof(snap[0]));

            uint64_t epoch_nonzero = 0;
            for (uint64_t k = n_snap; k-- > 0;) {
                const CustLogEntry &e = snap[k];
                bool is_nonzero = false;
                if (e.rd_val) {
                    auto *line_stat_ref = &line_stats[e.rd_addr & ~uint64_t{0x3F}];
                    line_stat_ref->count++;
                    line_stat_ref->ar_count++;
                    stats->rd_events++;
                    is_nonzero = true;
                }
                if (e.wr_val) {
                    auto *line_stat_ref = &line_stats[e.wr_addr & ~uint64_t{0x3F}];
                    line_stat_ref->count++;
                    line_stat_ref->aw_count++;
                    stats->wr_events++;
                    is_nonzero = true;
                }
                if (e.h0_val) { line_stats[e.h0_addr & ~uint64_t{0x3F}].n_events++; stats->h0_events++; is_nonzero = true; }
                if (e.h1_val) { line_stats[e.h1_addr & ~uint64_t{0x3F}].n_events++; stats->h1_events++; is_nonzero = true; }
                if (is_nonzero) epoch_nonzero++;
            }
            stats->nonzero_entries += epoch_nonzero;
            auto t_dec_end = std::chrono::steady_clock::now();
            auto t_dec_elapsed = t_dec_end - t_dec_start;
            stats->decode_ns_sum += std::chrono::duration_cast<std::chrono::nanoseconds>(t_dec_elapsed).count();
            // fprintf(stderr, "t_dec_elapsed (us) %ld b_cnt: %ld ratio %.04f\n", std::chrono::duration_cast<std::chrono::nanoseconds>(t_dec_elapsed).count()/1000, b_cnt, std::chrono::duration_cast<std::chrono::nanoseconds>(t_dec_elapsed).count()/1000 / (float) b_cnt);
            
            
            // Check correctness
            for (uint64_t k = 0; k < n_snap; ++k) {
                _mm_clflush((const void *)&log_va[snap_start + k]);
            }

            std::chrono::time_point t_sort_start = std::chrono::steady_clock::now();
            // In dynamic mode, or on the first epoch of static-cam mode: [recompute CAM
            if (!cfg.static_cam || stats->epochs == 0) {
                // Filter by count >= POLICY_MIN_COUNT && events / count < RATIO
                const uint32_t min_count_aw = POLICY_MIN_COUNT_AW;
                const uint32_t min_count_ar = POLICY_MIN_COUNT_AR;
                std::vector<uint64_t> filtered_addrs_ar, filtered_addrs_aw;
                for (const auto &[addr, m] : line_stats) {
                    if (((double) m.n_events / m.count) < POLICY_MAX_RATIO) {
                        if (m.aw_count >= min_count_aw){
                            filtered_addrs_aw.push_back(addr);
                            // filtered_addrs.push_back(addr);
                    } else if (m.ar_count >= min_count_ar){
                            filtered_addrs_ar.push_back(addr);
                            // filtered_addrs.push_back(addr);
                        }
                    }
                }

                // Sort by address
                // TODO: vector is not the datastructure for this job...
                std::sort(filtered_addrs_aw.begin(), filtered_addrs_aw.end());
                std::sort(filtered_addrs_ar.begin(), filtered_addrs_ar.end());


                // Find contiguous ranges
                std::vector<PolicyRange> ranges_ar, ranges_aw;
                if (!filtered_addrs_aw.empty()) {
                    uint64_t cur_base = filtered_addrs_aw[0];
                    uint64_t cur_len  = 64;
                    uint32_t cur_hits = line_stats[filtered_addrs_aw[0]].count;

                    for (size_t i = 1; i < filtered_addrs_aw.size(); ++i) {
                        if (filtered_addrs_aw[i] == cur_base + cur_len) {
                            cur_len += 64;
                            cur_hits += line_stats[filtered_addrs_aw[i]].count;
                        } else {
                            ranges_aw.push_back({cur_base, cur_len, cur_hits});
                            cur_base = filtered_addrs_aw[i];
                            cur_len  = 64;
                            cur_hits = line_stats[filtered_addrs_aw[i]].count;
                        }
                    }
                    ranges_aw.push_back({cur_base, cur_len, cur_hits});
                }


                if (!filtered_addrs_ar.empty()) {
                    uint64_t cur_base = filtered_addrs_ar[0];
                    uint64_t cur_len  = 64;
                    uint32_t cur_hits = line_stats[filtered_addrs_ar[0]].count;

                    for (size_t i = 1; i < filtered_addrs_ar.size(); ++i) {
                        if (filtered_addrs_ar[i] == cur_base + cur_len) {
                            cur_len += 64;
                            cur_hits += line_stats[filtered_addrs_ar[i]].count;
                        } else {
                            ranges_ar.push_back({cur_base, cur_len, cur_hits});
                            cur_base = filtered_addrs_ar[i];
                            cur_len  = 64;
                            cur_hits = line_stats[filtered_addrs_ar[i]].count;
                        }
                    }
                    ranges_ar.push_back({cur_base, cur_len, cur_hits});
                }

                
                // Program the first 32 regions to Hardware CAMs as Cacheable and switch system AR/AW user to 0
                if (!cfg.no_cam_prog) {
                    const auto prog_cam = [&](kv_e2e_endpoint::ID ep, const std::vector<PolicyRange> &ranges,
                                              uint64_t user_val, FILE *f) {
                        const size_t num_cam_prog = std::min<size_t>(cam_range::NUM_ENTRIES, ranges.size());
                        if(f) fprintf(f, "=================================== [Epoch] %ld ===================================\n", stats->epochs);
                        for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
                            if (i < num_cam_prog) {
                                accel.reg_write(ep, cam_range::IDX_SELECT, i);
                                accel.reg_write(ep, cam_range::TBL_TAG, ranges[i].base_addr);
                                accel.reg_write(ep, cam_range::TBL_LEN, ranges[i].len_bytes);
                                accel.reg_write(ep, cam_range::TBL_USER, user_val);
                                if (f) fprintf(f, "idx=%2d tag=0x%012lx len=%lu user=0x%02llx\n", i,
                                                ranges[i].base_addr, ranges[i].len_bytes, (unsigned long long)user_val);
                            } else {
                                accel.reg_write(ep, cam_range::IDX_SELECT, i);
                                accel.reg_write(ep, cam_range::TBL_TAG, 0);
                                accel.reg_write(ep, cam_range::TBL_LEN, 0);
                                accel.reg_write(ep, cam_range::TBL_USER, 0);
                            }
                        }
                    };

                    // AW
                    prog_cam(kv_e2e_endpoint::CAM_AW_RANGE, ranges_aw,
                             (1ULL << cam_range::AW_USER_WIDTH) | DCOH_CACHEABLE_SHARED, cam_aw_file);
                    accel.reg_write(kv_e2e_endpoint::GET, get::AW_USER, (DCOH_NON_CACHEABLE << 7) | 1);

                    // AR
                    prog_cam(kv_e2e_endpoint::CAM_AR_RANGE, ranges_ar,
                             (1ULL << cam_range::AR_USER_WIDTH) | DCOH_CACHEABLE_SHARED, cam_ar_file);
                    accel.reg_write(kv_e2e_endpoint::GET, get::AR_USER, (DCOH_NON_CACHEABLE << 6) | 0);
                }
            }
            
            auto t_sort_end = std::chrono::steady_clock::now();
            stats->sort_ns_sum += std::chrono::duration_cast<std::chrono::nanoseconds>(t_sort_end - t_sort_start).count();

            // Clear & restart cust_log
            accel.reg_write(kv_e2e_endpoint::CUST_LOG, cust_log::CTRL, cust_log::CTRL_CLEAR_COUNTER);
            accel.reg_write(kv_e2e_endpoint::CUST_LOG, cust_log::CTRL, cust_log::CTRL_ENABLE);


            if(snap_file) fprintf(snap_file, "=================================== [Epoch] %ld ===================================\n", stats->epochs);
            if(snap_file){
                for(auto &data: line_stats){
                    fprintf(snap_file, "%0lx %5d %5d %5d\n", data.first, data.second.ar_count, data.second.aw_count, data.second.n_events);
                }
            }
        }

        auto t_ep_end = std::chrono::steady_clock::now();
        auto t_elapsed = std::chrono::duration_cast<std::chrono::nanoseconds>(t_ep_end - t_ep_start).count();
        stats->epoch_ns_sum += t_elapsed;
        _mm_mfence();

        stats->epochs++;
        if(stats->epochs % 64 == 0){
            fprintf(stderr, "heartbeat\n");
        }
    }
    if(snap_file) fclose(snap_file);
    if(cam_ar_file) fclose(cam_ar_file);
    if(cam_aw_file) fclose(cam_aw_file);
}

// GET-throughput timeline sampler for the A/B throughput plots: appends
// per-interval completion counts to log.txt. Spawned only when
// cfg.timeline_period_us > 0 (see main).
static void run_thput_timeline_stepper(Accel &accel, const RunConfig &cfg) {
    pin_thread_to_core(3, "timeline-thread");
    const uint64_t interval_us = cfg.timeline_period_us;
    auto t_start = std::chrono::steady_clock::now();
    auto next_epoch_time = t_start;
    uint64_t count = 0;
    uint64_t epoch = 0;
    FILE* f = fopen(cfg.timeline_out, "w+");
    LOG_ERR(f==NULL, "Failed to open %s", cfg.timeline_out);
    // Self-describing header: row cadence, run identity and the KEY_OFFSET
    // schedule, so a timeline can be re-plotted later without the command line
    // that produced it (timeline.py draws the offset steps from these fields).
    fprintf(f, "# timeline interval_us=%lu pid=%d alpha=%.2f key_range=%lu wr_ratio=%lu"
               " delay=%lu run_ms=%lu policy_period_us=%lu policy_exit_ms=%lu"
               " num_offset_steps=%lu offset_step=%lu"
               " columns=epoch,count,ts_ms\n",
            interval_us, (int)getpid(), cfg.alpha, cfg.key_range, cfg.wr_ratio, cfg.delay,
            cfg.run_ms, cfg.policy_period_us, cfg.policy_exit_ms,
            cfg.num_offset_steps, cfg.offset_step);
    while(!stop_requested){
        if (!sleep_until_next_epoch(next_epoch_time, interval_us)) break;
        auto curr_count = accel.reg_read(kv_e2e_endpoint::GET, get::AVG_LAT_COUNT);
        // ts_ms is the instant the counter was actually sampled, not the nominal
        // deadline: a late wakeup is visible here instead of silently shifting
        // counts into the following bucket.
        auto ts_ms = std::chrono::duration<double, std::milli>(
                         std::chrono::steady_clock::now() - t_start).count();
        auto period_count = counter_delta(curr_count, count);
        fprintf(f, "epoch: %lu count: %lu ts_ms: %.3f\n", epoch++, period_count, ts_ms);
        count = curr_count;
    }
    // Fresh read after the loop, so total_count also covers the tail traffic
    // between the last sample and stop: sum(buckets) + tail == total_count.
    fprintf(f, "total_count: %lu\n", accel.reg_read(kv_e2e_endpoint::GET, get::AVG_LAT_COUNT));
    fclose(f);
}

// Dynamic offset stepper: periodically writes to big_zipf_alias::KEY_OFFSET (reg 15)
// on-the-fly to evaluate real-time access locality shifts across runtime quarters.
static void run_offset_stepper(Accel &accel, const RunConfig &cfg) {
    if (cfg.num_offset_steps == 0) return;
    const uint64_t step_interval_ms = cfg.run_ms / cfg.num_offset_steps;
    for (uint64_t step = 0; step < cfg.num_offset_steps && !stop_requested; ++step) {
        uint64_t current_offset = step * cfg.offset_step;
        accel.reg_write(kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::KEY_OFFSET, current_offset);
        printf("DYNAMIC_OFFSET: step %lu/%lu -> KEY_OFFSET=%lu (interval=%lu ms, t=%lu ms)\n",
               step + 1, cfg.num_offset_steps, current_offset, step_interval_ms, step * step_interval_ms);
        for (uint64_t slept = 0; slept < step_interval_ms && !stop_requested; slept += 5) {
            usleep(5000);
        }
    }
}

static CustLogCounters dump_cust_log_regs(Accel &accel, uint64_t endpoint, const char *tag) {
    const uint64_t ctrl    = accel.reg_read(endpoint, cust_log::CTRL);
    const uint64_t base_h0 = accel.reg_read(endpoint, cust_log::BASE_H0);
    const uint64_t high_h0 = accel.reg_read(endpoint, cust_log::HIGH_H0);
    const uint64_t h0_cnt  = accel.reg_read(endpoint, cust_log::H0_COUNTER);
    const uint64_t h1_cnt  = accel.reg_read(endpoint, cust_log::H1_COUNTER);
    const uint64_t status  = accel.reg_read(endpoint, cust_log::STATUS);
    const uint64_t debug   = accel.reg_read(endpoint, cust_log::DEBUG);
    const uint64_t b_cnt   = accel.reg_read(endpoint, cust_log::B_ACCEPT_COUNTER);

    // ctrl reg: bit[0] = enable. (clear is an auto-clear strobe so reads back as 0.)
    const unsigned ctrl_enable = static_cast<unsigned>(ctrl & 0x1);

    // status reg packing (cust_log.sv): {dbg_axi_rdy, dbg_h1_rdy, dbg_h0_rdy, ctrl_ready}
    const unsigned ctrl_ready  = static_cast<unsigned>((status >> 0) & 0x1);
    const unsigned dbg_h0_rdy  = static_cast<unsigned>((status >> 1) & 0x1);
    const unsigned dbg_h1_rdy  = static_cast<unsigned>((status >> 2) & 0x1);
    const unsigned dbg_axi_rdy = static_cast<unsigned>((status >> 3) & 0x1);

    // debug reg packing (cust_log.sv): {axi_state[3:0], 32'(state)} where
    // axi_state = {fifo_full, fifo_empty, aw_ack, w_ack}
    const uint32_t stats_state = static_cast<uint32_t>(debug & 0xffffffffull);
    const unsigned w_ack       = static_cast<unsigned>((debug >> 32) & 0x1);
    const unsigned aw_ack      = static_cast<unsigned>((debug >> 33) & 0x1);
    const unsigned fifo_empty  = static_cast<unsigned>((debug >> 34) & 0x1);
    const unsigned fifo_full   = static_cast<unsigned>((debug >> 35) & 0x1);

    printf("cust_log[%s]:\n"
           "  ctrl    = 0x%lx (enable=%u)\n"
           "  base_h0 = 0x%016lx\n"
           "  high_h0 = 0x%016lx\n"
           "  h0_counter = %lu\n"
           "  h1_counter = %lu\n"
           "  status  = 0x%lx (ctrl_ready=%u dbg_h0_rdy=%u dbg_h1_rdy=%u dbg_axi_rdy=%u)\n"
           "  debug   = 0x%016lx (stats_state=%u fifo_full=%u fifo_empty=%u aw_ack=%u w_ack=%u)\n"
           "  b_accept_counter = %lu (%lu bytes, %.2f KiB, %.2f MiB, %.2f GiB)\n",
           tag, ctrl, ctrl_enable, base_h0, high_h0, h0_cnt, h1_cnt,
           status, ctrl_ready, dbg_h0_rdy, dbg_h1_rdy, dbg_axi_rdy,
           debug, stats_state, fifo_full, fifo_empty, aw_ack, w_ack,
           b_cnt, b_cnt * 64,
           (double)(b_cnt * 64) / 1024.0,
           (double)(b_cnt * 64) / (1024.0 * 1024.0),
           (double)(b_cnt * 64) / (1024.0 * 1024.0 * 1024.0));
    return {h0_cnt, h1_cnt, b_cnt};
}

// Build the segmented Zipf table for `alpha` over [0, key_range) and load it
// into BOTH banks of the double-buffered table, so the run is robust against
// whatever BANK value the previous run left behind.
//
// Table writes target ~active_bank, so: BANK=0 (writes -> bank 1), fill,
// BANK=1 (writes -> bank 0), fill. That leaves bank 1 active and both banks
// holding the same distribution.
//
// Each fill is two passes over the shared TABLE_ADDR write pointer -- the
// alias/prob pass and the base/mask pass. Missing the second pass leaves
// base_ram/mask_ram uninitialized and the generator emits garbage keys, so
// program_zipf_table() always does both.
static big_zipf::ZipfSeeds program_zipf(Accel &accel, uint64_t endpoint, double alpha,
                                        uint32_t key_range, uint32_t key_offset,
                                        bool random_seed) {
    // A stale bitstream (one still carrying the per-key zipf_alias) does not
    // fail gracefully here: TABLE_ADDR is narrower, SEG_DATA does not exist,
    // and the result is arbitrary keys rather than an error. Check first.
    LOG_ERR(!big_zipf::check_bitstream(accel, endpoint),
            "ZIPF_ALIAS endpoint does not look like big_zipf_alias");

    big_zipf::ZipfTable table = big_zipf::build_zipf_table(alpha, key_range);
    LOG_ERR(table.n_used == 0, "zipf: key_range=%u has no valid segmentation", key_range);

    accel.reg_write(endpoint, big_zipf_alias::CTRL, 0);
    big_zipf::program_zipf_table(accel, endpoint, table);

    // Informational only: KEY_LIMIT never clamps a key, it just arms STAT_OOR,
    // which is the cheapest way to notice a mis-built segment table.
    big_zipf::set_key_limit(accel, endpoint, key_range);

    // KEY_OFFSET is sticky: big_zipf_alias.sv clears it on FPGA reset only, and
    // run_offset_stepper is its only other writer (and that only when
    // -num-offset-steps > 0). A run that skips the stepper would otherwise
    // inherit the previous run's offset and emit rank+offset as its keys -- the
    // reason a "fresh" run can come up with a hot key of 2048 instead of 0.
    // Program it unconditionally, like the table double-buffering above.
    const uint32_t offset = key_range ? (key_offset % key_range) : 0;
    big_zipf::set_key_offset(accel, endpoint, offset);

    big_zipf::ZipfSeeds seeds = big_zipf::seed_zipf(accel, endpoint, random_seed);
    printf("zipf seeds: A=0x%08x B=0x%08x C=0x%08x%s\n",
           seeds.a, seeds.b, seeds.c, random_seed ? " (random)" : " (fixed)");

    printf("zipf programmed (single bank): endpoint=%lu key_range=%u alpha=%.2f "
           "segments=%u subs=%u TV_model=%.4f%% table_addr=%lu key_offset=%u\n",
           endpoint, key_range, alpha, table.n_used, table.subs,
           table.tv_model * 100.0,
           accel.reg_read(endpoint, big_zipf_alias::TABLE_ADDR),
           (uint32_t)accel.reg_read(endpoint, big_zipf_alias::KEY_OFFSET));
    return seeds;
}

int main(int argc, char **argv) {
    RunConfig cfg;
    if (!parse_args(argc, argv, params, N_PARAMS, &cfg)) {
        return 1;
    }
    auto ph_t0 = std::chrono::steady_clock::now();
    auto ph_last = ph_t0;
    auto PHASE = [&](const char *name) {
        auto now = std::chrono::steady_clock::now();
        printf("PHASE %s: +%.3fs (total %.3fs)\n", name,
               std::chrono::duration<double>(now - ph_last).count(),
               std::chrono::duration<double>(now - ph_t0).count());
        fflush(stdout);
        ph_last = now;
    };
    assert(cfg.put_pointer_user < 64 && "put_pointer_user must fit in 6 bits");
    assert(cfg.put_buffer_user < 64 && "put_buffer_user must fit in 6 bits");
    assert(cfg.get_lock_user_aw < 128 && "get_lock_user_aw must fit in 7 bits");
    assert(cfg.get_lock_user_ar < 64 && "get_lock_user_ar must fit in 6 bits");
    assert(cfg.get_data_user < 64 && "get_data_user must fit in 6 bits");
    assert(cfg.mux_bias_axi0 <= axi_mux::MODE_FORCE_CUST_LOG &&
           "mux_bias must be 0 (priority), 1 (force slv0), or 2 (force cust_log)");
    assert(cfg.mux_bias_axi1 <= axi_mux::MODE_FORCE_CUST_LOG &&
           "mux_bias_axi1 must be 0 (priority), 1 (force slv0), or 2 (force cust_log)");
    assert(!(cfg.cust_log_axi0 && cfg.cust_log_axi1) &&
           "only one cust_log path may be active at a time");

    int buf_fd = open("/dev/fpga_buf", O_RDWR);
    LOG_ERR(buf_fd < 0, "open /dev/fpga_buf: %s", strerror(errno));

    struct fpga_buf_info buf_info;
    LOG_ERR(ioctl(buf_fd, FPGA_BUF_GET_INFO, &buf_info) < 0,
            "ioctl FPGA_BUF_GET_INFO: %s", strerror(errno));

    void *buf = mmap(NULL, buf_info.size, PROT_READ | PROT_WRITE, MAP_SHARED, buf_fd, 0);
    LOG_ERR(buf == MAP_FAILED, "mmap fpga_buf: %s", strerror(errno));

    LOG_ERR(buf_info.size < sizeof(HashT),
            "fpga_buf too small: need %lu, have %lu",
            (uint64_t)sizeof(HashT), (uint64_t)buf_info.size);

    HashT *hash_va = (HashT *)buf;
    uint64_t hash_pa = buf_info.phys_addr;
    const uint64_t num_buckets = 1ULL << HASH_NUM_BUCKETS_POWER;
    for (uint64_t b = 0; b < num_buckets; b++) {
        memset(&hash_va->bucket[b].lock, 0, sizeof(cache_line_t));
    }

    uint64_t put_alloc_off = align_up(sizeof(HashT), sizeof(cache_line_t));
    uint64_t req_buf_off = put_alloc_off;
    uint64_t resp_buf_off = req_buf_off + PUT_RING_BYTES;
    uint64_t put_ptr_base_off = align_up(resp_buf_off + PUT_RING_BYTES, sizeof(cache_line_t));
    uint64_t req_head_off = put_ptr_base_off;
    // new_put req_ring no longer maintains a tail pointer — the entry's
    // valid bit (bit 511) replaces the tail handshake — so only the three
    // pointers below remain in the shared layout.
    uint64_t resp_head_off = req_head_off + PUT_PTR_SLOT_BYTES;
    uint64_t resp_tail_off = resp_head_off + PUT_PTR_SLOT_BYTES;
    uint64_t put_region_end_off = resp_tail_off + PUT_PTR_SLOT_BYTES;

    LOG_ERR(buf_info.size < put_region_end_off,
            "fpga_buf too small for put buffers: need %lu, have %lu",
            put_region_end_off, (uint64_t)buf_info.size);

    cache_line_t *req_buf_va = (cache_line_t *)((uint8_t *)buf + req_buf_off);
    cache_line_t *resp_buf_va = (cache_line_t *)((uint8_t *)buf + resp_buf_off);
    volatile uint64_t *req_head_va = &((cache_line_t *)((uint8_t *)buf + req_head_off))->dword[0];
    volatile uint64_t *resp_head_va = &((cache_line_t *)((uint8_t *)buf + resp_head_off))->dword[0];
    volatile uint64_t *resp_tail_va = &((cache_line_t *)((uint8_t *)buf + resp_tail_off))->dword[0];

    uint64_t req_buf_pa = hash_pa + req_buf_off;
    uint64_t resp_buf_pa = hash_pa + resp_buf_off;
    uint64_t req_head_pa = hash_pa + req_head_off;
    uint64_t resp_head_pa = hash_pa + resp_head_off;
    uint64_t resp_tail_pa = hash_pa + resp_tail_off;
    fprintf(stderr, "%s:%d DEBUG: memset\n", __FILE__, __LINE__);
    fprintf(stderr, "%s:%d DEBUG: req_buf_va %16lx memset size %09ld\n", __FILE__, __LINE__, (uint64_t) req_buf_va, put_region_end_off - req_buf_off);
    fprintf(stderr, "%s:%d DEBUG: req_buf_pa %16lx req_buf_off %09ld\n", __FILE__, __LINE__, (uint64_t) req_buf_pa, req_buf_off);
    memset(req_buf_va, 0, put_region_end_off - req_buf_off); // This is being problematic...
    // memset(req_buf_va, 0, (1<<16)); // This is being problematic...
    fprintf(stderr, "%s:%d DEBUG: req_head_va\n", __FILE__, __LINE__);
    *req_head_va = 0;
    fprintf(stderr, "%s:%d DEBUG: resp_head_va\n", __FILE__, __LINE__);
    *resp_head_va = 0;
    fprintf(stderr, "%s:%d DEBUG: resp_tail_va\n", __FILE__, __LINE__);
    *resp_tail_va = 0;
    PHASE("buf_memset");
    Accel accel;
    if (!cfg.preserve_cam) {
        clear_cam_range(accel);
        PHASE("cam_clear");
    } else {
        PHASE("cam_preserved");
    }

    if (cfg.policy_period_us == 0)
    for(int iii=0; iii<32; iii++){
        // Entry 2: Key 1 Lock (Bucket 324027 Lock, 64 bytes, PA = hash_pa + 0x1653906C0)
        // accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::IDX_SELECT, 2*iii);
        // accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_TAG, hash_pa + bucket_lock_offset(hash_to_bucket(iii))); // 0x11653906C0
        // accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_LEN, 64);
        // accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_USER, (1ULL << cam_range::AW_USER_WIDTH) | DCOH_CACHEABLE_SHARED);

        // accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::IDX_SELECT, 2*iii);
        // accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_TAG, hash_pa + bucket_lock_offset(hash_to_bucket(iii))); // 0x11653906C0
        // accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_LEN, 64);
        // accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_USER, (1ULL << cam_range::AR_USER_WIDTH) | DCOH_CACHEABLE_SHARED);

        // Entry 3: Key 1 Data[0..7] (Bucket 324027, Slot 16 Data, 512 bytes, PA = hash_pa + 0x165392B40)
        // accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::IDX_SELECT, iii);
        // accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_TAG, hash_pa + slot_data_offset(hash_to_bucket(iii), hash_to_slot(iii), 0)); // 0x1165392B40
        // accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_LEN, 512);
        // accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_USER, (1ULL << cam_range::AW_USER_WIDTH) | DCOH_CACHEABLE_SHARED);

        // accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::IDX_SELECT, iii);
        // accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_TAG, hash_pa + slot_data_offset(hash_to_bucket(iii), hash_to_slot(iii), 0)); // 0x1165392B40
        // accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_LEN, 512);
        // accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_USER, (1ULL << cam_range::AR_USER_WIDTH) | DCOH_CACHEABLE_SHARED);
        // if (debug_file) { fprintf(debug_file, "CAM_AR: idx=%d tag=0x%012lx user=0x%llx\n", iii, hash_pa + slot_data_offset(hash_to_bucket(iii), hash_to_slot(iii), 0), (unsigned long long)((1ULL << cam_range::AR_USER_WIDTH) | DCOH_CACHEABLE_SHARED)); fflush(debug_file); }
    }
    // if (cfg.policy_period_us == 0) clear_cam_range(accel);




        // // AGY: read cam
        // {
        //     FILE *cam_log = fopen("debug_cam.log", "a");
        //     if (cam_log) {
        //         fprintf(cam_log, "================================================================================\n");
        //         fprintf(cam_log, "RUN: alpha=%.2f user=%d period_us=%lu delay=%lu run_ms=%lu\n",
        //                 cfg.alpha, (int)cfg.get_data_user, cfg.policy_period_us, cfg.delay, cfg.run_ms);
        //         fprintf(cam_log, "================================================================================\n");
        //         for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
        //             accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::IDX_SELECT, i);
        //             uint64_t tag  = accel.reg_read(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_TAG);
        //             uint64_t len  = accel.reg_read(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_LEN);
        //             uint64_t user = accel.reg_read(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_USER);
        //             fprintf(cam_log, "CAM_AW: idx=%u tag=0x%012lx len=%lu user=0x%lx\n", i, tag, len, user);
        //         }
        //         for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
        //             accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::IDX_SELECT, i);
        //             uint64_t tag  = accel.reg_read(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_TAG);
        //             uint64_t len  = accel.reg_read(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_LEN);
        //             uint64_t user = accel.reg_read(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_USER);
        //             fprintf(cam_log, "CAM_AR: idx=%u tag=0x%012lx len=%lu user=0x%lx\n", i, tag, len, user);
        //         }
        //         fclose(cam_log);
        //     }
        // }



    // Program zipf_requests open-loop mode FIRST, before any other FPGA
    // bring-up. The wrapper is still gated by ZIPF_ALIAS::CTRL (enabled
    // later), so this only sets the back-pressure policy that will take
    // effect once the alias starts producing keys.
    assert(cfg.open_loop <= 1 && "open_loop is a 1-bit register (0 or 1)");
    accel.reg_write(kv_e2e_endpoint::ZIPF_REQUESTS, zipf_requests::CTRL,
                    cfg.open_loop ? zipf_requests::CTRL_OPEN_LOOP : 0);
    // Read back so we know the FPGA latched what we asked for (and it
    // gives us a sanity-check value in the log).
    uint64_t zipf_ctrl_readback =
        accel.reg_read(kv_e2e_endpoint::ZIPF_REQUESTS, zipf_requests::CTRL);
    printf("zipf_requests: open_loop=%lu (CTRL readback=0x%lx)\n",
           cfg.open_loop, zipf_ctrl_readback);

    // STAT_DROPPED_{PUT,GET} are lifetime counters in the RTL — they only
    // reset on !rstn, not between e2e invocations. Snapshot here so the
    // RESULT line can report the per-run delta instead of the cumulative
    // total since the bitstream was loaded.
    uint64_t zipf_dropped_put_start =
        accel.reg_read(kv_e2e_endpoint::ZIPF_REQUESTS, zipf_requests::STAT_DROPPED_PUT);
    uint64_t zipf_dropped_get_start =
        accel.reg_read(kv_e2e_endpoint::ZIPF_REQUESTS, zipf_requests::STAT_DROPPED_GET);
    // SnTAT_OOR is a lifetime counter too. It counts emitted keys >= KEY_LIMIT,
    // which with a segmeted table is the cheapest canary for a mis-built
    // segmentation: a correct table can never produce one.
    uint64_t zipf_oor_start =
        accel.reg_read(kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::STAT_OOR);
    printf("zipf_requests drop baseline: put=%lu get=%lu (zipf oor baseline=%lu)\n",
           zipf_dropped_put_start, zipf_dropped_get_start, zipf_oor_start);

    // Single Zipf key generator now feeds both PUT and GET via an internal
    // demux. Program the alias table once on ZIPF_ALIAS; the wrapper's
    // WR_RATIO selects the put/get mix.
    big_zipf::ZipfSeeds zipf_seeds = program_zipf(
        accel, kv_e2e_endpoint::ZIPF_ALIAS, cfg.alpha,
        static_cast<uint32_t>(cfg.key_range), static_cast<uint32_t>(cfg.key_offset),
        cfg.random_seed);
    accel.reg_write(kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::DELAY, cfg.delay);
    assert(cfg.zipf_ts_mode <= 1 && "zipf_ts_mode is a 1-bit register (0 or 1)");
    accel.reg_write(kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::TS_MODE, cfg.zipf_ts_mode);

    assert(cfg.wr_ratio <= 255 && "wr_ratio must fit in 8 bits (0..255)");
    accel.reg_write(kv_e2e_endpoint::ZIPF_REQUESTS, zipf_requests::WR_RATIO, cfg.wr_ratio);
    printf("zipf_requests: wr_ratio=%lu\n", cfg.wr_ratio);
    PHASE("zipf_prog");

    const bool puts_enabled = cfg.wr_ratio > 0;
    const bool gets_enabled = cfg.wr_ratio < 255;

    accel.reg_write(kv_e2e_endpoint::PUT, put::CTRL, 0);
    accel.reg_write(kv_e2e_endpoint::PUT, put::REQ_BASE_ADDR, req_buf_pa);
    accel.reg_write(kv_e2e_endpoint::PUT, put::REQ_LOG2_DEPTH, PUT_RING_LOG2_DEPTH);
    // REQ_TAIL_ADDR is unused by new_put (the valid bit on each entry
    // replaces the tail-pointer handshake) — leave it at reset 0.
    accel.reg_write(kv_e2e_endpoint::PUT, put::REQ_HEAD_ADDR, req_head_pa);
    accel.reg_write(kv_e2e_endpoint::PUT, put::RESP_BASE_ADDR, resp_buf_pa);
    accel.reg_write(kv_e2e_endpoint::PUT, put::RESP_LOG2_DEPTH, PUT_RING_LOG2_DEPTH);
    accel.reg_write(kv_e2e_endpoint::PUT, put::RESP_TAIL_ADDR, resp_tail_pa);
    accel.reg_write(kv_e2e_endpoint::PUT, put::RESP_HEAD_ADDR, resp_head_pa);
    accel.reg_write(kv_e2e_endpoint::PUT, put::AW_USER, (cfg.put_buffer_user << 7) | cfg.put_pointer_user);
    accel.reg_write(kv_e2e_endpoint::PUT, put::AR_USER, (cfg.put_buffer_user << 6) | cfg.put_pointer_user);
    // new_put now exposes a real latency histogram (15..21) — same shape as
    // the get histogram. Reuse get_hist_bin_shift_cfg for the bin width so
    // p95/p99 of put / get are directly comparable.
    accel.reg_write(kv_e2e_endpoint::PUT, put::HIST_BIN_SHIFT_CFG, cfg.get_hist_bin_shift_cfg);
    clear_histogram(accel, kv_e2e_endpoint::PUT,
                    {put::HIST_CLEAR, put::HIST_INIT_DONE, put::HIST_BIN_SHIFT_CFG, put::HIST_RD_ADDR,
                     put::HIST_RD_TRIGGER, put::HIST_RD_DATA_VALID, put::HIST_RD_DATA},
                    "put");

    accel.reg_write(kv_e2e_endpoint::GET, get::CTRL, 0);
    accel.reg_write(kv_e2e_endpoint::GET, get::TABLE_BASE_ADDR, hash_pa);
    accel.reg_write(kv_e2e_endpoint::GET, get::NUM_BUCKETS_POWER, HASH_NUM_BUCKETS_POWER);
    accel.reg_write(kv_e2e_endpoint::GET, get::SLOTS_PER_BUCKET_POW, HASH_SLOTS_PER_BUCKET_POW);
    accel.reg_write(kv_e2e_endpoint::GET, get::SLOT_KEY_LINES, HASH_SLOT_KEY_LINES);
    accel.reg_write(kv_e2e_endpoint::GET, get::SLOT_DATA_LINES, HASH_SLOT_DATA_LINES);
    accel.reg_write(kv_e2e_endpoint::GET, get::AW_USER, (cfg.get_data_user << 7) | cfg.get_lock_user_aw);
    accel.reg_write(kv_e2e_endpoint::GET, get::AR_USER, (cfg.get_data_user << 6) | cfg.get_lock_user_ar);
    accel.reg_write(kv_e2e_endpoint::GET, get::SWAP_VALUE, GET_SWAP_VALUE);
    accel.reg_write(kv_e2e_endpoint::GET, get::COMP_VALUE, GET_COMP_VALUE);
    accel.reg_write(kv_e2e_endpoint::GET, get::AWSIZE, GET_AWSIZE);
    accel.reg_write(kv_e2e_endpoint::GET, get::AWBURST, GET_AWBURST);
    accel.reg_write(kv_e2e_endpoint::GET, get::AWATOP, GET_AWATOP);
    accel.reg_write(kv_e2e_endpoint::GET, get::WSTRB, GET_WSTRB);
    accel.reg_write(kv_e2e_endpoint::GET, get::RELEASE_VALUE, GET_RELEASE_VALUE);
    accel.reg_write(kv_e2e_endpoint::GET, get::HIST_BIN_SHIFT_CFG, cfg.get_hist_bin_shift_cfg);
    clear_histogram(accel, kv_e2e_endpoint::GET,
                    {get::HIST_CLEAR, get::HIST_INIT_DONE, get::HIST_BIN_SHIFT_CFG, get::HIST_RD_ADDR,
                     get::HIST_RD_TRIGGER, get::HIST_RD_DATA_VALID, get::HIST_RD_DATA},
                    "get");
    PHASE("hist_clear");

    // Program the axi0 priority mux bias (put vs cust_log share axi0).
    accel.reg_write(kv_e2e_endpoint::AXI0_MUX, axi_mux::MUX_MODE, cfg.mux_bias_axi0);
    printf("axi0 mux bias: %lu (%s)\n", cfg.mux_bias_axi0,
           cfg.mux_bias_axi0 == axi_mux::MODE_PRIORITY       ? "priority" :
           cfg.mux_bias_axi0 == axi_mux::MODE_FORCE_SLV0     ? "force slv0 (put)" :
           cfg.mux_bias_axi0 == axi_mux::MODE_FORCE_CUST_LOG ? "force cust_log" :
                                                           "unknown");

    // Program the axi1 priority mux bias (get vs cust_log share axi1).
    accel.reg_write(kv_e2e_endpoint::AXI1_MUX, axi_mux::MUX_MODE, cfg.mux_bias_axi1);
    printf("axi1 mux bias: %lu (%s)\n", cfg.mux_bias_axi1,
           cfg.mux_bias_axi1 == axi_mux::MODE_PRIORITY       ? "priority" :
           cfg.mux_bias_axi1 == axi_mux::MODE_FORCE_SLV0     ? "force slv0 (get)" :
           cfg.mux_bias_axi1 == axi_mux::MODE_FORCE_CUST_LOG ? "force cust_log" :
                                                                 "unknown");

    // Initialize both cust_log instances: program addresses + leave disabled.
    // The optional -cust-log flag turns sampling on after the rest of the bringup.
    init_cust_log(accel, kv_e2e_endpoint::CUST_LOG,   "cust_log(axi0)");
    init_cust_log(accel, kv_e2e_endpoint::CUST_LOG_G, "cust_log(axi1)");

    // Open + mmap the cust_log HDM window BEFORE we turn on any FPGA
    // endpoints, so that a permission failure on /dev/mem aborts the
    // process while the FPGA is still quiescent. Otherwise a half-
    // brought-up FPGA would corrupt the next sweep run.
    constexpr uint64_t SNOOP_WINDOW_BYTES = CUST_LOG_WINDOW_BYTES;
    constexpr uint64_t SNOOP_WINDOW_ENTRIES = SNOOP_WINDOW_BYTES / 64;
    int snoop_memdev_fd = -1;
    CustLogEntry *snoop_log_va = nullptr;

    if (cfg.policy_period_us == 0 && cfg.policy_period_ms > 0) {
        const_cast<RunConfig&>(cfg).policy_period_us = cfg.policy_period_ms * 1000;
    }
    if (cfg.policy_period_us > 0) {
        const_cast<RunConfig&>(cfg).policy_period_ms = (cfg.policy_period_us + 999) / 1000;
    }

    if (cfg.policy_period_us > 0) {
        if (!cfg.cust_log_axi0 && !cfg.cust_log_axi1) {
            const_cast<RunConfig&>(cfg).cust_log_axi0 = true; // Auto-enable cust_log on axi0 for policy loop
        }
        snoop_memdev_fd = open("/dev/cust_log", O_RDWR);
        LOG_ERR(snoop_memdev_fd < 0, "open /dev/cust_log: %s",
                strerror(errno));

        void *mapping = mmap(nullptr, SNOOP_WINDOW_BYTES,
                             PROT_READ, MAP_SHARED,
                             snoop_memdev_fd, 0);

        LOG_ERR(mapping == MAP_FAILED,
                "mmap /dev/cust_log: %s",
                strerror(errno));
        snoop_log_va = static_cast<CustLogEntry *>(mapping);
        printf("policy_thread: mapped %lu GiB from /dev/cust_log, period=%lu us (%lu ms)\n",
               SNOOP_WINDOW_BYTES >> 30, cfg.policy_period_us, cfg.policy_period_ms);
    }
    _mm_mfence();
    PHASE("bringup");



    // Precompute reverse index: (bucket, slot) -> keys and bucket -> keys for the configured key_range
    std::unordered_map<uint64_t, std::vector<uint32_t>> slot_to_keys;
    std::unordered_map<uint32_t, std::vector<uint32_t>> bucket_to_keys;
    if (cfg.policy_period_us > 0 || (cfg.timeline_csv && cfg.timeline_csv[0] != '\0')) {
        // const uint64_t max_keys_to_index = std::min<uint64_t>(cfg.key_range, 2000000ULL);
        // slot_to_keys.reserve(max_keys_to_index);
        // for (uint32_t k = 0; k < max_keys_to_index; ++k) {
        //     uint32_t b = hash_to_bucket(k);
        //     uint32_t s = hash_to_slot(k);
        //     slot_to_keys[(static_cast<uint64_t>(b) << 32) | s].push_back(k);
        //     bucket_to_keys[b].push_back(k);
        // }
    }



    signal(SIGINT, handle_signal);
    signal(SIGTERM, handle_signal);

    // Enable the shared Zipf generator once if either side is active. The
    // WR_RATIO setting programmed above controls whether the demux routes
    // emitted keys to PUT, GET, or both.
    accel.reg_write(kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::CTRL, big_zipf_alias::CTRL_ENABLE);
    print_magic(accel, kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::MAGIC, "big_zipf_alias");
    print_magic(accel, kv_e2e_endpoint::ZIPF_REQUESTS, zipf_requests::MAGIC, "zipf_requests");
    if (puts_enabled) {
        accel.reg_write(kv_e2e_endpoint::PUT, put::CTRL, 1);
        print_magic(accel, kv_e2e_endpoint::PUT, put::CTRL, "put");
    }
    if (gets_enabled) {
        accel.reg_write(kv_e2e_endpoint::GET, get::CTRL, 1);
        print_magic(accel, kv_e2e_endpoint::GET, get::CTRL, "get");
    }
    if (cfg.cust_log_axi0) {
        accel.reg_write(kv_e2e_endpoint::CUST_LOG, cust_log::CTRL,
                        cust_log::CTRL_CLEAR_COUNTER);
        accel.reg_write(kv_e2e_endpoint::CUST_LOG, cust_log::CTRL,
                        cust_log::CTRL_ENABLE);
        printf("cust_log(axi0): sampling enabled\n");
    }
    if (cfg.cust_log_axi1) {
        accel.reg_write(kv_e2e_endpoint::CUST_LOG_G, cust_log::CTRL,
                        cust_log::CTRL_CLEAR_COUNTER);
        accel.reg_write(kv_e2e_endpoint::CUST_LOG_G, cust_log::CTRL,
                        cust_log::CTRL_ENABLE);
        printf("cust_log(axi1): sampling enabled\n");
    }


    std::thread thput_timeline_thread;
    if (cfg.timeline_period_us > 0) {
        printf("timeline_thread: sampling GET completions every %lu us -> %s\n",
               cfg.timeline_period_us, cfg.timeline_out);
        fflush(stdout);
        thput_timeline_thread = std::thread(run_thput_timeline_stepper,
                                            std::ref(accel), std::cref(cfg));
    }

    HostConsumerStats host_stats;
    std::thread host_consumer_thread;
    if (puts_enabled) {
        host_consumer_thread = std::thread(
            run_host_consumer, hash_va, req_buf_va, resp_buf_va,
            req_head_va, resp_head_va, resp_tail_va,
            cfg.key_range, cfg.put_key_offset, cfg.disable_lock, &host_stats);
    }

    // Spawn the online policy thread.
    PolicyStepperStats policy_stats;
    std::thread policy_thread;
    if (cfg.policy_period_us > 0 || (cfg.timeline_csv && cfg.timeline_csv[0] != '\0')) {
        policy_thread = std::thread(run_policy_stepper, std::ref(accel), std::cref(cfg),
                                    hash_pa, std::cref(slot_to_keys), std::cref(bucket_to_keys),
                                    snoop_log_va, SNOOP_WINDOW_ENTRIES,
                                    &policy_stats);
    }

    std::thread offset_stepper_thread;
    if (cfg.num_offset_steps > 0) {
        offset_stepper_thread = std::thread(run_offset_stepper, std::ref(accel), std::cref(cfg));
    }

    // Bracket the run with paired TSC + CLOCK_MONOTONIC samples so we can
    // convert the host_consumer's per-acquire TSC deltas into nanoseconds.
    struct timespec ts_run_start, ts_run_end;
    clock_gettime(CLOCK_MONOTONIC, &ts_run_start);
    uint64_t tsc_run_start = __rdtsc();
    usleep(cfg.run_ms * 1000);
    stop_requested = 1;
    uint64_t tsc_run_end = __rdtsc();
    clock_gettime(CLOCK_MONOTONIC, &ts_run_end);
    if (thput_timeline_thread.joinable())
        thput_timeline_thread.join();
    if (host_consumer_thread.joinable())
        host_consumer_thread.join();
    if (policy_thread.joinable())
        policy_thread.join();
    if (offset_stepper_thread.joinable())
        offset_stepper_thread.join();
    PHASE("run_joins_done");

    if (cfg.timeline_csv && cfg.timeline_csv[0] != '\0') {
        FILE *tf = fopen(cfg.timeline_csv, "w");
        if (tf) {
            fprintf(tf, "epoch,timestamp_ms,lat_ns,kops,cam_coverage_pct,cam_ranges,key_offset,samples\n");
            for (const auto &s : policy_stats.timeline) {
                fprintf(tf, "%lu,%lu,%.2f,%.2f,%.2f,%zu,%lu,%lu\n",
                        s.epoch, s.timestamp_ms, s.interval_lat_ns, s.interval_kops,
                        s.cam_coverage_pct, s.cam_ranges, s.key_offset, s.interval_samples);
            }
            fclose(tf);
            printf("wrote timeline CSV to %s (%zu samples)\n", cfg.timeline_csv, policy_stats.timeline.size());
        } else {
            fprintf(stderr, "WARNING: could not open %s for writing timeline CSV: %s\n",
                    cfg.timeline_csv, strerror(errno));
        }
    }

    if (snoop_log_va) {
        munmap(snoop_log_va, SNOOP_WINDOW_BYTES);
        close(snoop_memdev_fd);
        if (cfg.policy_period_us > 0) {
            printf("policy_thread: completed %lu epochs, %lu total samples observed (%lu nonzero, rd=%lu wr=%lu h0=%lu h1=%lu) (period=%lu us)\n",
                   policy_stats.epochs, policy_stats.entries_seen, policy_stats.nonzero_entries,
                   policy_stats.rd_events, policy_stats.wr_events, policy_stats.h0_events, policy_stats.h1_events,
                   cfg.policy_period_us);
            if (policy_stats.epochs > 0) {
                printf("policy_thread timing: avg_epoch=%.2f us (flush=%.2f us, decode=%.2f us, sort=%.2f us)\n",
                       (double)policy_stats.epoch_ns_sum / policy_stats.epochs / 1000.0,
                       (double)policy_stats.flush_ns_sum / policy_stats.epochs / 1000.0,
                       (double)policy_stats.decode_ns_sum / policy_stats.epochs / 1000.0,
                       (double)policy_stats.sort_ns_sum / policy_stats.epochs / 1000.0);
            }
        }
    }

    double lock_acq_avg_ns = 0.0;
    double pop_avg_ns = 0.0;
    double data_write_avg_ns = 0.0;
    double lock_release_avg_ns = 0.0;
    double resp_buf_push_avg_ns = 0.0;
    double resp_push_avg_ns = 0.0;
    double e2e_avg_ns = 0.0;
    if (host_stats.pop_count > 0 || host_stats.lock_acq_count > 0) {
        uint64_t calib_tsc = tsc_run_end - tsc_run_start;
        uint64_t calib_ns =
            (ts_run_end.tv_sec - ts_run_start.tv_sec) * 1000000000ULL +
            (ts_run_end.tv_nsec - ts_run_start.tv_nsec);
        double ns_per_tsc = calib_tsc ? double(calib_ns) / double(calib_tsc) : 0.0;
        if (host_stats.lock_acq_count > 0) {
            lock_acq_avg_ns = double(host_stats.lock_acq_tsc_sum) /
                              host_stats.lock_acq_count * ns_per_tsc;
        }
        if (host_stats.pop_count > 0) {
            pop_avg_ns = double(host_stats.pop_tsc_sum) /
                         host_stats.pop_count * ns_per_tsc;
        }
        if (host_stats.data_write_count > 0) {
            data_write_avg_ns = double(host_stats.data_write_tsc_sum) /
                                host_stats.data_write_count * ns_per_tsc;
        }
        if (host_stats.lock_release_count > 0) {
            lock_release_avg_ns = double(host_stats.lock_release_tsc_sum) /
                                  host_stats.lock_release_count * ns_per_tsc;
        }
        if (host_stats.resp_buf_push_count > 0) {
            resp_buf_push_avg_ns = double(host_stats.resp_buf_push_tsc_sum) /
                                   host_stats.resp_buf_push_count * ns_per_tsc;
        }
        if (host_stats.resp_push_count > 0) {
            resp_push_avg_ns = double(host_stats.resp_push_tsc_sum) /
                               host_stats.resp_push_count * ns_per_tsc;
        }
        if (host_stats.e2e_count > 0) {
            e2e_avg_ns = double(host_stats.e2e_tsc_sum) /
                         host_stats.e2e_count * ns_per_tsc;
        }
        printf("host stats: lock_acq=%.1f ns (count=%lu cas_fail=%lu)"
               "  pop=%.1f ns (count=%lu)"
               "  data_write=%.1f ns (count=%lu)"
               "  lock_release=%.1f ns (count=%lu)"
               "  resp_buf_push=%.1f ns (count=%lu)"
               "  resp_push=%.1f ns (count=%lu)"
               "  e2e=%.1f ns (count=%lu)  ns/tsc=%.4f\n",
               lock_acq_avg_ns, host_stats.lock_acq_count,
               host_stats.lock_cas_fail_count,
               pop_avg_ns, host_stats.pop_count,
               data_write_avg_ns, host_stats.data_write_count,
               lock_release_avg_ns, host_stats.lock_release_count,
               resp_buf_push_avg_ns, host_stats.resp_buf_push_count,
               resp_push_avg_ns, host_stats.resp_push_count,
               e2e_avg_ns, host_stats.e2e_count,
               ns_per_tsc);

        if (host_stats.sampled_put_count > 0) {
            uint64_t valid_samples = std::min<uint64_t>(host_stats.sampled_put_count,
                                                        HostConsumerStats::PUT_SAMPLE_RING_SIZE);
            std::vector<uint32_t> s_keys(host_stats.sampled_put_keys,
                                         host_stats.sampled_put_keys + valid_samples);
            std::sort(s_keys.begin(), s_keys.end());
            uint32_t p50 = s_keys[valid_samples * 50 / 100];
            uint32_t p90 = s_keys[valid_samples * 90 / 100];
            uint32_t p99 = s_keys[valid_samples * 99 / 100];
            uint32_t min_k = s_keys.front();
            uint32_t max_k = s_keys.back();

            std::unordered_map<uint32_t, uint32_t> freq;
            for (uint32_t k : s_keys) freq[k]++;
            std::vector<std::pair<uint32_t, uint32_t>> freq_vec(freq.begin(), freq.end());
            std::sort(freq_vec.begin(), freq_vec.end(),
                      [](const auto &a, const auto &b) { return a.second > b.second; });

            printf("host put key samples (%lu captured, 1-in-%u stride): min=%u p50=%u p90=%u p99=%u max=%u unique=%zu\n",
                   host_stats.sampled_put_count, HostConsumerStats::PUT_SAMPLE_STRIDE_MASK + 1,
                   min_k, p50, p90, p99, max_k, freq.size());
            printf("  top-5 hot put keys: ");
            for (size_t i = 0; i < std::min<size_t>(5, freq_vec.size()); ++i) {
                printf("#%zu: key=%u (cnt=%u, %.1f%%)  ",
                       i + 1, freq_vec[i].first, freq_vec[i].second,
                       100.0 * freq_vec[i].second / valid_samples);
            }
            printf("\n");
        }
    }

    printf("shutdown: stopping request sources\n");
    // Read drop counters and subtract the baseline snapshotted at start
    // of run, so the value we report is per-run and not the cumulative
    // lifetime total since the bitstream was loaded.
    uint64_t zipf_dropped_put_end =
        accel.reg_read(kv_e2e_endpoint::ZIPF_REQUESTS, zipf_requests::STAT_DROPPED_PUT);
    uint64_t zipf_dropped_get_end =
        accel.reg_read(kv_e2e_endpoint::ZIPF_REQUESTS, zipf_requests::STAT_DROPPED_GET);
    uint64_t zipf_dropped_put = zipf_dropped_put_end - zipf_dropped_put_start;
    uint64_t zipf_dropped_get = zipf_dropped_get_end - zipf_dropped_get_start;
    printf("zipf_requests drops: put=%lu get=%lu (open_loop=%lu, "
           "lifetime put=%lu get=%lu)\n",
           zipf_dropped_put, zipf_dropped_get, cfg.open_loop,
           zipf_dropped_put_end, zipf_dropped_get_end);
    uint64_t zipf_oor =
        accel.reg_read(kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::STAT_OOR) - zipf_oor_start;
    if (zipf_oor)
        printf("WARNING: zipf emitted %lu keys >= key_range (%lu) — segment table is wrong\n",
               zipf_oor, cfg.key_range);
    accel.reg_write(kv_e2e_endpoint::ZIPF_ALIAS, big_zipf_alias::CTRL, 0);
    if (puts_enabled) {
        accel.reg_write(kv_e2e_endpoint::PUT, put::CTRL, 0);
    }
    if (gets_enabled) {
        accel.reg_write(kv_e2e_endpoint::GET, get::CTRL, 0);
    }
    // Dump cust_log state regardless of whether sampling was on, then
    // always disable both instances on the way out.
    CustLogCounters cust_log_axi0_cnts =
        dump_cust_log_regs(accel, kv_e2e_endpoint::CUST_LOG,   "axi0 shutdown");
    CustLogCounters cust_log_axi1_cnts =
        dump_cust_log_regs(accel, kv_e2e_endpoint::CUST_LOG_G, "axi1 shutdown");
    accel.reg_write(kv_e2e_endpoint::CUST_LOG,   cust_log::CTRL, 0);
    accel.reg_write(kv_e2e_endpoint::CUST_LOG_G, cust_log::CTRL, 0);
    
    
            // AGY: read cam
        {
            FILE *cam_log = fopen("debug_cam_after.log", "a");
            if (cam_log) {
                fprintf(cam_log, "================================================================================\n");
                fprintf(cam_log, "RUN: alpha=%.2f user=%d period_us=%lu delay=%lu run_ms=%lu\n",
                        cfg.alpha, (int)cfg.get_data_user, cfg.policy_period_us, cfg.delay, cfg.run_ms);
                fprintf(cam_log, "================================================================================\n");
                for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
                    accel.reg_write(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::IDX_SELECT, i);
                    uint64_t tag  = accel.reg_read(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_TAG);
                    uint64_t len  = accel.reg_read(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_LEN);
                    uint64_t user = accel.reg_read(kv_e2e_endpoint::CAM_AW_RANGE, cam_range::TBL_USER);
                    fprintf(cam_log, "CAM_AW: idx=%u tag=0x%012lx len=%lu user=0x%lx\n", i, tag, len, user);
                }
                for (uint32_t i = 0; i < cam_range::NUM_ENTRIES; ++i) {
                    accel.reg_write(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::IDX_SELECT, i);
                    uint64_t tag  = accel.reg_read(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_TAG);
                    uint64_t len  = accel.reg_read(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_LEN);
                    uint64_t user = accel.reg_read(kv_e2e_endpoint::CAM_AR_RANGE, cam_range::TBL_USER);
                    fprintf(cam_log, "CAM_AR: idx=%u tag=0x%012lx len=%lu user=0x%lx\n", i, tag, len, user);
                }
                fclose(cam_log);
            }
        }

    // clear_cam_range(accel);

    // return 0;
    HistogramDump put_hist = {};
    double put_avg_ticks = 0;
    uint64_t put_lat_count = 0;
    uint64_t put_state_sum[put::NUM_STATES] = {};
    uint64_t put_state_count[put::NUM_STATES] = {};
    double put_p95_ns = 0.0;
    double put_p99_ns = 0.0;
    if (puts_enabled) {
        uint64_t put_lat_sum = accel.reg_read(kv_e2e_endpoint::PUT, put::AVG_LAT_SUM);
        put_lat_count = accel.reg_read(kv_e2e_endpoint::PUT, put::AVG_LAT_COUNT);
        put_avg_ticks = put_lat_count ? static_cast<double>(put_lat_sum) / put_lat_count : 0;
        printf("put avg_latency: %.1f ticks (%.1f ns)  count=%lu\n",
               put_avg_ticks, put_avg_ticks * FPGA_TICK_NS, put_lat_count);

        put_hist = read_histogram(
            accel, kv_e2e_endpoint::PUT,
            {put::HIST_CLEAR, put::HIST_INIT_DONE, put::HIST_BIN_SHIFT_CFG, put::HIST_RD_ADDR,
             put::HIST_RD_TRIGGER, put::HIST_RD_DATA_VALID, put::HIST_RD_DATA});
        print_histogram("put", put_hist);
        put_p95_ns = percentile_from_hist(put_hist, 0.95) * FPGA_TICK_NS;
        put_p99_ns = percentile_from_hist(put_hist, 0.99) * FPGA_TICK_NS;
        printf("put latency: p95=%.1f ns p99=%.1f ns\n", put_p95_ns, put_p99_ns);

        // Per-state {sum, count} pairs from new_put.sv (offsets 32..57).
        // Three FSMs are folded into one flat array; see put::STATE_NAME for
        // the labelled order.
        uint64_t put_state_sum_total = 0;
        for (uint64_t i = 0; i < put::NUM_STATES; ++i) {
            put_state_sum[i]   = accel.reg_read(kv_e2e_endpoint::PUT, put::state_sum_offset(i));
            put_state_count[i] = accel.reg_read(kv_e2e_endpoint::PUT, put::state_count_offset(i));
            put_state_sum_total += put_state_sum[i];
        }
        printf("put state_cycles (sum_total=%lu cycles, %.1f ns):\n",
               put_state_sum_total, put_state_sum_total * FPGA_TICK_NS);
        for (uint64_t i = 0; i < put::NUM_STATES; ++i) {
            double frac = put_state_sum_total
                ? static_cast<double>(put_state_sum[i]) / put_state_sum_total
                : 0.0;
            double avg_cycles = put_state_count[i]
                ? static_cast<double>(put_state_sum[i]) / put_state_count[i]
                : 0.0;
            printf("  [%2lu] %-22s sum=%12lu count=%10lu  %5.1f%%  avg=%.1f cyc (%.1f ns)\n",
                   i, put::STATE_NAME[i].c_str(),
                   put_state_sum[i], put_state_count[i],
                   frac * 100.0,
                   avg_cycles, avg_cycles * FPGA_TICK_NS);
        }
    }

    HistogramDump get_hist = {};
    double get_avg_ticks = 0;
    uint64_t get_lat_count = 0;
    double get_p95_ns = 0.0;
    double get_p99_ns = 0.0;
    if (gets_enabled) {
        get_hist = read_histogram(
            accel, kv_e2e_endpoint::GET,
            {get::HIST_CLEAR, get::HIST_INIT_DONE, get::HIST_BIN_SHIFT_CFG, get::HIST_RD_ADDR,
             get::HIST_RD_TRIGGER, get::HIST_RD_DATA_VALID, get::HIST_RD_DATA});
        print_histogram("get", get_hist);
        get_p95_ns = percentile_from_hist(get_hist, 0.95) * FPGA_TICK_NS;
        get_p99_ns = percentile_from_hist(get_hist, 0.99) * FPGA_TICK_NS;

        uint64_t get_lat_sum = accel.reg_read(kv_e2e_endpoint::GET, get::AVG_LAT_SUM);
        get_lat_count = accel.reg_read(kv_e2e_endpoint::GET, get::AVG_LAT_COUNT);
        get_avg_ticks = get_lat_count ? static_cast<double>(get_lat_sum) / get_lat_count : 0;
        printf("get avg_latency: %.1f ticks (%.1f ns)  count=%lu  p95=%.1f ns  p99=%.1f ns\n",
               get_avg_ticks, get_avg_ticks * FPGA_TICK_NS, get_lat_count,
               get_p95_ns, get_p99_ns);
    }

    if (write_histograms_json(HISTOGRAM_JSON_PATH, put_hist, get_hist)) {
        printf("wrote histograms to %s\n", HISTOGRAM_JSON_PATH);
    }

    // Physical address map of data structures
    printf("addr_map:\n");
    printf("  hash_table    : 0x%012lx - 0x%012lx  (%lu bytes)\n",
           hash_pa, hash_pa + sizeof(HashT), (uint64_t)sizeof(HashT));
    printf("  req_buf       : 0x%012lx - 0x%012lx  (%lu bytes)\n",
           req_buf_pa, req_buf_pa + PUT_RING_BYTES, (uint64_t)PUT_RING_BYTES);
    printf("  resp_buf      : 0x%012lx - 0x%012lx  (%lu bytes)\n",
           resp_buf_pa, resp_buf_pa + PUT_RING_BYTES, (uint64_t)PUT_RING_BYTES);
    printf("  req_head      : 0x%012lx\n", req_head_pa);
    printf("  resp_head     : 0x%012lx\n", resp_head_pa);
    printf("  resp_tail     : 0x%012lx\n", resp_tail_pa);
    printf("  buf_end       : 0x%012lx  (total %lu bytes)\n",
           hash_pa + put_region_end_off, put_region_end_off);

    // Write machine-readable address map for downstream tools (coh_stat.py).
    // Format: name start_hex end_hex  (one region per line)
    {
        FILE *mapf = fopen("addr_map.txt", "w");
        if (mapf) {
            fprintf(mapf, "hash_table 0x%lx 0x%lx\n", hash_pa, hash_pa + sizeof(HashT));
            fprintf(mapf, "req_buf 0x%lx 0x%lx\n", req_buf_pa, req_buf_pa + PUT_RING_BYTES);
            fprintf(mapf, "resp_buf 0x%lx 0x%lx\n", resp_buf_pa, resp_buf_pa + PUT_RING_BYTES);
            fprintf(mapf, "req_head 0x%lx 0x%lx\n", req_head_pa, req_head_pa + PUT_PTR_SLOT_BYTES);
            fprintf(mapf, "resp_head 0x%lx 0x%lx\n", resp_head_pa, resp_head_pa + PUT_PTR_SLOT_BYTES);
            fprintf(mapf, "resp_tail 0x%lx 0x%lx\n", resp_tail_pa, resp_tail_pa + PUT_PTR_SLOT_BYTES);
            fclose(mapf);
            printf("wrote addr_map.txt\n");
        }
    }

    PHASE("teardown_hist_done");
    // Machine-parseable summary line
    printf("RESULT alpha=%.4f key_range=%lu"
           " delay=%lu wr_ratio=%lu zipf_ts_mode=%lu open_loop=%lu"
           " zipf_dropped_put=%lu zipf_dropped_get=%lu"
           " seed_a=0x%08x seed_b=0x%08x seed_c=0x%08x zipf_oor=%lu"
           " hash_num_buckets_pow=%lu hash_slots_per_bucket_pow=%lu"
           " hash_slot_key_lines=%lu hash_slot_data_lines=%lu"
           " hash_bytes=%lu"
           " put_avg_lat_ns=%.1f put_p95_ns=%.1f put_p99_ns=%.1f put_count=%lu"
           " get_avg_lat_ns=%.1f get_p95_ns=%.1f get_p99_ns=%.1f get_count=%lu"
           " lock_acq_avg_ns=%.1f lock_acq_count=%lu lock_cas_fail_count=%lu"
           " pop_avg_ns=%.1f pop_count=%lu"
           " data_write_avg_ns=%.1f data_write_count=%lu"
           " lock_release_avg_ns=%.1f lock_release_count=%lu"
           " resp_buf_push_avg_ns=%.1f resp_buf_push_count=%lu"
           " resp_push_avg_ns=%.1f resp_push_count=%lu"
           " e2e_avg_ns=%.1f e2e_count=%lu"
           " cust_log_axi0_h0_count=%lu cust_log_axi0_h1_count=%lu cust_log_axi0_b_accept_count=%lu"
           " cust_log_axi1_h0_count=%lu cust_log_axi1_h1_count=%lu cust_log_axi1_b_accept_count=%lu"
           " policy_epochs=%lu policy_entries=%lu policy_nonzero=%lu policy_rd=%lu policy_wr=%lu policy_h0=%lu policy_h1=%lu policy_period_us=%lu policy_epoch_avg_us=%.2f policy_period_ms=%lu",
           cfg.alpha, cfg.key_range,
           cfg.delay, cfg.wr_ratio, cfg.zipf_ts_mode, cfg.open_loop,
           zipf_dropped_put, zipf_dropped_get,
           zipf_seeds.a, zipf_seeds.b, zipf_seeds.c, zipf_oor,
           HASH_NUM_BUCKETS_POWER, HASH_SLOTS_PER_BUCKET_POW,
           HASH_SLOT_KEY_LINES, HASH_SLOT_DATA_LINES,
           (uint64_t)sizeof(HashT),
           put_avg_ticks * FPGA_TICK_NS, put_p95_ns, put_p99_ns, put_lat_count,
           get_avg_ticks * FPGA_TICK_NS, get_p95_ns, get_p99_ns, get_lat_count,
           lock_acq_avg_ns, host_stats.lock_acq_count,
           host_stats.lock_cas_fail_count,
           pop_avg_ns, host_stats.pop_count,
           data_write_avg_ns, host_stats.data_write_count,
           lock_release_avg_ns, host_stats.lock_release_count,
           resp_buf_push_avg_ns, host_stats.resp_buf_push_count,
           resp_push_avg_ns, host_stats.resp_push_count,
           e2e_avg_ns, host_stats.e2e_count,
           cust_log_axi0_cnts.h0_counter, cust_log_axi0_cnts.h1_counter,
           cust_log_axi0_cnts.b_accept_counter,
           cust_log_axi1_cnts.h0_counter, cust_log_axi1_cnts.h1_counter,
           cust_log_axi1_cnts.b_accept_counter,
           policy_stats.epochs, policy_stats.entries_seen, policy_stats.nonzero_entries,
           policy_stats.rd_events, policy_stats.wr_events, policy_stats.h0_events, policy_stats.h1_events,
           cfg.policy_period_us,
           policy_stats.epochs ? (double)policy_stats.epoch_ns_sum / policy_stats.epochs / 1000.0 : 0.0,
           cfg.policy_period_ms);
    for (uint64_t i = 0; i < put::NUM_STATES; ++i) {
        printf(" put_state_sum_%s=%lu put_state_count_%s=%lu",
               put::STATE_NAME[i].c_str(), put_state_sum[i],
               put::STATE_NAME[i].c_str(), put_state_count[i]);
    }
    printf("\n");

    LOG_ERR(munmap(buf, buf_info.size) != 0, "munmap fpga_buf: %s", strerror(errno));
    LOG_ERR(close(buf_fd) != 0, "close /dev/fpga_buf: %s", strerror(errno));
}
