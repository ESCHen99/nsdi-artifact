#ifndef KV_E2E_HPP_
#define KV_E2E_HPP_

#include <cstdint>
#include <fcntl.h>
#include <mutex>
#include <string>
#include <sys/mman.h>
#include <vector>
#include <x86intrin.h>

#include "error.h"

#define BAR_PATH "/sys/bus/pci/devices/0000:2a:00.1/resource2"

// 4080000000-447fffffff
#define HDM_BASE 0x4080000000l
#define HDM_LAST 0x4480000000l
#define HDM_SIZE (HDM_LAST - HDM_BASE)
#define BAR_SIZE (1 << 21)

#define REG_ADDR 0x00
#define REG_DATA 0x10
#define REG_RDWR 0x20
#define REG_ACT 0x30

extern void *hdm;

// Endpoint map from hw/memcache/accel.sv.
//
// Current bitstream: a single zipf_requests wrapper owns the combined Zipf
// key generator for both PUT and GET paths.  The wrapper exposes two register
// endpoints — the inner big_zipf_alias (ZIPF_ALIAS) and the wrapper itself
// (ZIPF_REQUESTS, which owns the put/get WR_RATIO selector).
//
// Endpoint 0 is wired to afu_top, but afu_top's register interface is still
// commented out in RTL (tree_resp is never driven), so ANY access to endpoint
// 0 will hang the AXI-Lite root state machine. Do not touch it from host
// code.
// Endpoints 11..15 are tied off in accel.sv (ack never asserted) and must not
// be accessed either.
namespace kv_e2e_endpoint {
    enum ID : uint64_t {
        AFU_TOP       = 0,  // wired in accel.sv but RTL reg iface commented out — DO NOT ACCESS
        ZIPF_ALIAS    = 1,  // big_zipf_alias segment table/enable/delay/seeds
        PUT           = 2,  // new_put wrapper (req/resp ring control)
        CUST_LOG      = 3,  // axi0 (put-side) custom logger
        GET           = 4,
        ZIPF_REQUESTS = 5,  // WR_RATIO (put/get mix) + MAGIC
        CAM_AW_RANGE  = 6,  // cam_top get-path AW range CAM (USER_WIDTH=7)
        CAM_AR_RANGE  = 7,  // cam_top get-path AR range CAM (USER_WIDTH=6)
        AXI0_MUX      = 8,  // axi0 priority mux (put + cust_log)
        CUST_LOG_G    = 9,  // axi1 (get-side) custom logger
        AXI1_MUX      = 10, // axi1 priority mux (get + cust_log)
        NUM_ENDPOINTS = 16,
    };

    inline std::vector<std::string> NAME = {
        "",              // 0 AFU_TOP — RTL reg iface commented out, DO NOT ACCESS
        "ZIPF_ALIAS",
        "PUT",
        "CUST_LOG",
        "GET",
        "ZIPF_REQUESTS",
        "CAM_AW_RANGE",
        "CAM_AR_RANGE",
        "AXI0_MUX",
        "CUST_LOG_G",
        "AXI1_MUX",
        "",              // 11..15 tied off in accel.sv
        "",
        "",
        "",
        "",
    };
}

// big_zipf_alias register endpoint (ep 1).
// See hw/request_gen/big_zipf_alias.sv:91-145.
//
// Replaces the old zipf_alias, which stored one Vose alias entry per key and
// so needed a table as large as the key space. big_zipf_alias stores one entry
// per *segment*: software partitions [0, key_range) into power-of-two-width
// segments and the hardware draws key = base[s] + (uniform & mask[s]). A fixed
// NUM_SEGS-entry table therefore covers any key space up to 2^32.
//
// Table construction and the programming sequence live in big_zipf.hpp; this
// namespace is just the register map.
namespace big_zipf_alias {
    enum REG {
        CTRL,           // 0  RW  W: bit[0]=enable, bit[1]=open_loop
                        //        R: MAGIC (0xB16A11A5)
        STATUS,         // 1  RO  keys generated count
        DELAY,          // 2  RW  [31:0] cycles between keys (0 = max rate)
        TABLE_ADDR,     // 3  RW  [SEG_W-1:0] write pointer, SHARED by 4 and 10
        ALIAS_DATA,     // 4  WO  [PROB_W-1:0]=prob [16 +: SEG_W]=alias segment
                        //        auto-increments TABLE_ADDR
        SEED_A,         // 5  RW  LFSR A (segment index)
        SEED_B,         // 6  RW  LFSR B (alias threshold)
        TS_MODE,        // 7  RW  bit[0]: 0=legacy, 1=accumulator (t0 + n*delay)
        BANK,           // 8  RW  bit[0]=active_bank. Reads come from this bank;
                        //        table writes target ~active_bank. Toggle to
                        //        commit a preloaded distribution.
        STAT_DROPPED,   // 9  RO  open-loop beats the consumer rejected
        SEG_DATA,       // 10 WO  [31:0]=segment base [63:32]=segment mask
                        //        auto-increments TABLE_ADDR
        SEED_C,         // 11 RW  LFSR C (within-segment uniform draw)
        KEY_LIMIT,      // 12 RW  [31:0] declared key-space bound. Informational:
                        //        keys are NOT clamped, but any key >= KEY_LIMIT
                        //        bumps STAT_OOR. Reset = all ones.
        STAT_OOR,       // 13 RO  count of emitted keys >= KEY_LIMIT
        CFG_NUM_SEGS,   // 14 RO  NUM_SEGS -- synthesized table capacity
        KEY_OFFSET,     // 15 RW  [31:0] hot-set offset added to composed key
        MAGIC = CTRL,
        END = 16,
    };

    inline std::vector<std::string> REG_NAME = {
        "CTRL/MAGIC",
        "STATUS",
        "DELAY",
        "TABLE_ADDR",
        "ALIAS_DATA(WO)",
        "SEED_A",
        "SEED_B",
        "TS_MODE",
        "BANK",
        "STAT_DROPPED",
        "SEG_DATA(WO)",
        "SEED_C",
        "KEY_LIMIT",
        "STAT_OOR",
        "CFG_NUM_SEGS",
        "KEY_OFFSET",
    };

    // Must match the synthesized parameters. zipf_requests.sv:17-20 passes
    // NUM_SEGS=1024, PROB_W=16 and leaves KEY_W at its default; accel.sv:305
    // overrides nothing. CFG_NUM_SEGS lets us verify this at runtime.
    static constexpr uint32_t NUM_SEGS = 1024;
    static constexpr uint32_t SEG_W    = 10;
    static constexpr uint32_t PROB_W   = 16;
    static constexpr uint32_t KEY_W    = 32;
    static constexpr uint32_t MAXP     = (1u << PROB_W) - 1;

    static constexpr uint64_t MAGIC_SINGLE_VALUE = 0xB16A51A5ull;  // big_zipf_alias_single ("BIGA_S1A5")
    static constexpr uint64_t MAGIC_DUAL_VALUE   = 0xB16A11A5ull;  // big_zipf_alias double-buffered ("BIGA_11A5")
    static constexpr uint64_t MAGIC_VALUE        = MAGIC_SINGLE_VALUE;
    // The module big_zipf_alias replaced. Recognised only so a stale bitstream
    // produces a clear diagnostic instead of silent garbage keys.
    static constexpr uint64_t LEGACY_MAGIC_VALUE = 0xA11ACAFEull;

    static constexpr uint64_t CTRL_ENABLE    = 1ull << 0;
    static constexpr uint64_t CTRL_OPEN_LOOP = 1ull << 1;

    // Sub-bands per dyadic band. 2^(alpha/32) <= 1.045 at alpha<=2, i.e. ~1%
    // total variation -- see big_zipf_alias.sv:36-43.
    static constexpr uint32_t DEFAULT_SUBS = 32;
}

// zipf_requests wrapper register endpoint (ep 5).
// See hw/request_gen/zipf_requests.sv.
//
// Adds an open-loop mode that forces alias_ready high regardless of
// downstream back-pressure. In open-loop, beats the output skid can't
// accept are dropped and counted by type (PUT vs GET) into
// STAT_DROPPED_PUT / STAT_DROPPED_GET.
namespace zipf_requests {
    enum REG {
        MAGIC            = 0,   // RO: 64'hD150_A7CA
        CTRL             = 1,   // RW: bit[0]=open_loop (1=never stall the alias,
                                //     drop output beats; 0=closed-loop back-pressure)
        STAT_DROPPED_PUT = 2,   // RO: dropped beats with is_put=1 (open-loop only)
        STAT_DROPPED_GET = 3,   // RO: dropped beats with is_put=0 (open-loop only)
        WR_RATIO         = 4,   // RW: [7:0] put fraction out of 256 (0 = all GETs, 255 = all PUTs)
        END              = 5,
    };

    inline std::vector<std::string> REG_NAME = {
        "MAGIC",             // 0
        "CTRL",              // 1
        "STAT_DROPPED_PUT",  // 2
        "STAT_DROPPED_GET",  // 3
        "WR_RATIO",          // 4
    };

    static constexpr uint64_t CTRL_OPEN_LOOP = 1ULL << 0;

    static constexpr uint8_t WR_RATIO_ALL_GETS = 0;
    static constexpr uint8_t WR_RATIO_ALL_PUTS = 255;
    static constexpr uint8_t WR_RATIO_HALF     = 128;
}

// new_put register endpoint (ep 2). See hw/request_gen/new_put/new_put.sv.
//
// Histogram region (15..21) is now real — same layout/semantics as get.sv,
// fed by resp_ring's per-request latency samples. SW reads bins via
// HIST_RD_ADDR/TRIGGER and computes p95/p99 by cumulative scan.
//
// AVG_LAT_SUM/COUNT (28..29) are unchanged from older put.sv.
//
// Stat region (32..57): 13 {sum, count} pairs covering the three internal
// FSMs of new_put — req_ring (5 states), resp main (5), resp pub (3).
namespace put {
    enum REG {
        CTRL,                    // 0  RW  write bit[0]=enable, read returns MAGIC (0xFEED_FACE)
        REQ_BASE_ADDR,           // 1  RW
        REQ_LOG2_DEPTH,          // 2  RW
        REQ_TAIL_ADDR,           // 3  RW  stored but unused — req_ring uses on-line valid bit
        REQ_HEAD_ADDR,           // 4  RW
        RESP_BASE_ADDR,          // 5  RW
        RESP_LOG2_DEPTH,         // 6  RW
        RESP_TAIL_ADDR,          // 7  RW
        RESP_HEAD_ADDR,          // 8  RW
        AW_USER,                 // 9  RW  [6:0]=ptr [13:7]=buf
        AR_USER,                 // 10 RW  [5:0]=ptr [11:6]=buf
        HIST_CLEAR         = 15, // 15 WO  bit[0] strobe: clears bins + counters, re-arms init
        HIST_INIT_DONE     = 16, // 16 RO  bit[0]=1 once histogram BRAM init has completed
        HIST_BIN_SHIFT_CFG = 17, // 17 RW  log2(ticks per bin) — same semantics as get histogram
        HIST_RD_ADDR       = 18, // 18 RW  bin index (0..511 exact, 512=overflow, 513=total)
        HIST_RD_TRIGGER    = 19, // 19 WO  bit[0] strobe: pulse to start the read at HIST_RD_ADDR
        HIST_RD_DATA_VALID = 20, // 20 RO  bit[0]=1 when HIST_RD_DATA holds the requested bin
        HIST_RD_DATA       = 21, // 21 RO  64-bit count for the bin selected by HIST_RD_ADDR
        AVG_LAT_SUM        = 28, // 28 RO  resp_ring per-request latency sum (FPGA ticks)
        AVG_LAT_COUNT      = 29, // 29 RO  resp_ring per-request latency count
        // Per-state {sum, count} pairs. 13 states total.
        //   req_ring  states 0..4  -> offsets 32..41
        //   resp main states 0..4  -> offsets 42..51
        //   resp pub  states 0..2  -> offsets 52..57
        STAT_BASE      = 32,
        STAT_COUNT     = 26,     // 13 (sum, count) pairs
        STAT_END       = STAT_BASE + STAT_COUNT,
        END            = STAT_END,
    };

    // 13 named states, matching the {sum, count} layout above.
    static constexpr uint64_t NUM_STATES = 13;
    inline std::vector<std::string> STATE_NAME = {
        // req_ring (offsets 32..41, 5 states)
        "req_idle",
        "req_push",
        "req_wait_b",
        "req_poll",
        "req_wait_r",
        // resp main (offsets 42..51, 5 states)
        "main_idle",
        "main_poll_tail",
        "main_wait_tail_r",
        "main_drain",
        "main_wait_drain_r",
        // resp pub (offsets 52..57, 3 states)
        "pub_idle",
        "pub_push",
        "pub_wait_b",
    };

    // Helpers for per-state sum/count addressing.
    static constexpr uint64_t state_sum_offset(uint64_t i)   { return STAT_BASE + 2 * i;     }
    static constexpr uint64_t state_count_offset(uint64_t i) { return STAT_BASE + 2 * i + 1; }

    inline std::vector<std::string> REG_NAME = {
        "CTRL/MAGIC",            // 0
        "REQ_BASE_ADDR",         // 1
        "REQ_LOG2_DEPTH",        // 2
        "REQ_TAIL_ADDR",         // 3
        "REQ_HEAD_ADDR",         // 4
        "RESP_BASE_ADDR",        // 5
        "RESP_LOG2_DEPTH",       // 6
        "RESP_TAIL_ADDR",        // 7
        "RESP_HEAD_ADDR",        // 8
        "AW_USER",               // 9
        "AR_USER",               // 10
        "",                      // 11 reserved (was REQ_HEAD_POLL_LIMIT)
        "",                      // 12 reserved
        "",                      // 13 reserved (legacy HIST_INIT_DONE stub — now reads 0)
        "",                      // 14 reserved
        "HIST_CLEAR(WO)",        // 15
        "HIST_INIT_DONE",        // 16
        "HIST_BIN_SHIFT_CFG",    // 17
        "HIST_RD_ADDR",          // 18
        "HIST_RD_TRIGGER(WO)",   // 19
        "HIST_RD_DATA_VALID",    // 20
        "HIST_RD_DATA",          // 21
        "",                      // 22 reserved
        "",                      // 23 reserved
        "",                      // 24 reserved
        "",                      // 25 reserved
        "",                      // 26 reserved
        "",                      // 27 reserved
        "AVG_LAT_SUM",           // 28
        "AVG_LAT_COUNT",         // 29
        "",                      // 30 reserved
        "",                      // 31 reserved
        // 32..57: per-state {sum, count} pairs, expanded below
        "req_idle.sum",         "req_idle.count",
        "req_push.sum",         "req_push.count",
        "req_wait_b.sum",       "req_wait_b.count",
        "req_poll.sum",         "req_poll.count",
        "req_wait_r.sum",       "req_wait_r.count",
        "main_idle.sum",        "main_idle.count",
        "main_poll_tail.sum",   "main_poll_tail.count",
        "main_wait_tail_r.sum", "main_wait_tail_r.count",
        "main_drain.sum",       "main_drain.count",
        "main_wait_drain_r.sum","main_wait_drain_r.count",
        "pub_idle.sum",         "pub_idle.count",
        "pub_push.sum",         "pub_push.count",
        "pub_wait_b.sum",       "pub_wait_b.count",
    };
}

namespace get {
    enum REG {
        CTRL,                  // 0  RW  write bit[0]=enable, read returns magic
        TABLE_BASE_ADDR,       // 1  RW
        NUM_BUCKETS_POWER,     // 2  RW
        SLOTS_PER_BUCKET_POW,  // 3  RW
        SLOT_KEY_LINES,        // 4  RW
        SLOT_DATA_LINES,       // 5  RW
        AW_USER,               // 6  RW
        AR_USER,               // 7  RW
        SWAP_VALUE,            // 8  RW
        COMP_VALUE,            // 9  RW
        AWSIZE,                // 10 RW
        AWBURST,               // 11 RW
        AWATOP,                // 12 RW
        WSTRB,                 // 13 RW
        RELEASE_VALUE,         // 14 RW
        HIST_CLEAR,            // 15 WO
        HIST_INIT_DONE,        // 16 RO
        HIST_BIN_SHIFT_CFG,    // 17 RW
        HIST_RD_ADDR,          // 18 RW
        HIST_RD_TRIGGER,       // 19 WO
        HIST_RD_DATA_VALID,    // 20 RO
        HIST_RD_DATA,          // 21 RO
        DEBUG_STATUS,          // 22 RO
        DEBUG_LOCK_ADDR,       // 23 RO
        DEBUG_KEY_ADDR,        // 24 RO
        DEBUG_DATA_ADDR,       // 25 RO
        DEBUG_REQ_META,        // 26 RO
        AVG_LAT_SUM,          // 27 RO
        AVG_LAT_COUNT,        // 28 RO
        END,
    };

    inline std::vector<std::string> REG_NAME = {
        "CTRL/MAGIC",
        "TABLE_BASE_ADDR",
        "NUM_BUCKETS_POWER",
        "SLOTS_PER_BUCKET_POW",
        "SLOT_KEY_LINES",
        "SLOT_DATA_LINES",
        "AW_USER",
        "AR_USER",
        "SWAP_VALUE",
        "COMP_VALUE",
        "AWSIZE",
        "AWBURST",
        "AWATOP",
        "WSTRB",
        "RELEASE_VALUE",
        "HIST_CLEAR(WO)",
        "HIST_INIT_DONE",
        "HIST_BIN_SHIFT_CFG",
        "HIST_RD_ADDR",
        "HIST_RD_TRIGGER(WO)",
        "HIST_RD_DATA_VALID",
        "HIST_RD_DATA",
        "DEBUG_STATUS",
        "DEBUG_LOCK_ADDR",
        "DEBUG_KEY_ADDR",
        "DEBUG_DATA_ADDR",
        "DEBUG_REQ_META",
        "AVG_LAT_SUM",
        "AVG_LAT_COUNT",
    };
}

// cust_log register endpoint (ep 3 = axi0/put path, ep 9 = axi1/get path).
// See hw/cam/cust_log.sv. Note: offsets 2 (ctrl_base_h1) and 4 (ctrl_high_h1)
// exist in the reg interface but are not referenced by the cust_log datapath
// — the address sequencer only uses base_h0/high_h0 — so they are not
// exposed here. h1_counter (offset 6) still counts axisth1 events.
namespace cust_log {
    enum REG {
        CTRL             = 0,  // RW  bit[0]=enable, bit[1]=clear_counter (auto-clear strobe)
        BASE_H0          = 1,  // RW  base address for the logger write sequencer
        HIGH_H0          = 3,  // RW  high/end address for the logger write sequencer (stop bound)
        H0_COUNTER       = 5,  // RO  stream 0 sampled count
        H1_COUNTER       = 6,  // RO  stream 1 sampled count
        STATUS           = 7,  // RO  [0]=ctrl_ready [1]=dbg_h0_rdy [2]=dbg_h1_rdy [3]=dbg_axi_rdy
        DEBUG            = 8,  // RO  [31:0]=stats_state [35:32]=axi_state
        B_ACCEPT_COUNTER = 9,  // RO  # of B-channel handshakes accepted (cleared by clear_counter)
        END,
    };

    inline std::vector<std::string> REG_NAME = {
        "CTRL",
        "BASE_H0",
        "",           // 2 BASE_H1 — dead in RTL
        "HIGH_H0",
        "",           // 4 HIGH_H1 — dead in RTL
        "H0_COUNTER",
        "H1_COUNTER",
        "STATUS",
        "DEBUG",
        "B_ACCEPT_COUNTER",
    };

    static constexpr uint64_t CTRL_ENABLE        = 1ULL << 0;
    static constexpr uint64_t CTRL_CLEAR_COUNTER = 1ULL << 1;
}

// axi_mux register endpoint (ep 8 = axi0, ep 10 = axi1).
// See hw/request_gen/axi_priority_mux_2_1.sv. Both instances:
//   slv 0 = priority path (put on axi0, get on axi1)
//   slv 1 = cust_log
namespace axi_mux {
    enum REG {
        MUX_MODE             = 0,  // RW  0=priority, 1=force slv0, 2=force cust_log
        SLV0_B_ACCEPT_COUNTER = 1, // RO  # of B handshakes accepted on slv 0 (cleared by rstn only)
        SLV1_B_ACCEPT_COUNTER = 2, // RO  # of B handshakes accepted on slv 1 (cleared by rstn only)
        END,
    };

    inline std::vector<std::string> REG_NAME = {
        "MUX_MODE",
        "SLV0_B_ACCEPT_COUNTER",
        "SLV1_B_ACCEPT_COUNTER",
    };

    static constexpr uint64_t MODE_PRIORITY       = 0;
    static constexpr uint64_t MODE_FORCE_SLV0     = 1;
    static constexpr uint64_t MODE_FORCE_CUST_LOG = 2;
}

// cam_range register endpoint (ep 6 = AW range CAM, ep 7 = AR range CAM).
// Both endpoints are cam_comp_pipelines instances inside hw/cam/cam_top.sv.
// They rewrite awuser/aruser on the get-path AXI based on the request
// address. Layout is the same on both, but USER_WIDTH differs:
//   ep 6 (AW): USER_WIDTH = 7
//   ep 7 (AR): USER_WIDTH = 6
// NUM_ENTRIES = 64 on both. Match semantics:
//   tbl_valid[i] && ((addr - TBL_TAG[i]) < TBL_LEN[i])    // unsigned
// On match the entry's user replaces the original awuser/aruser.
namespace cam_range {
    enum REG : uint64_t {
        IDX_SELECT = 0,  // RW  cfg_idx — selects the entry the other regs operate on
        TBL_LEN    = 1,  // RW  byte length of the range (exclusive end)
        TBL_TAG    = 2,  // RW  inclusive base address of the range
        TBL_USER   = 3,  // RW  {valid, user}: bit[USER_WIDTH]=valid, bits[USER_WIDTH-1:0]=user
        END,
    };

    inline std::vector<std::string> REG_NAME = {
        "IDX_SELECT",
        "TBL_LEN",
        "TBL_TAG",
        "TBL_USER",
    };

    static constexpr uint32_t NUM_ENTRIES   = 64;
    static constexpr uint32_t AW_USER_WIDTH = 7;  // ep 6
    static constexpr uint32_t AR_USER_WIDTH = 6;  // ep 7
}

class Accel {
    uint64_t bar;
    std::mutex reg_mutex;

private:
    uint64_t _reg_read(uint64_t offset, bool print = false) {
        uint64_t *reg = (uint64_t *)(bar + offset);
        uint64_t res = *reg;
        _mm_mfence();
        if (print) {
            printf("reg[0x%16lx] = 0x%16lx\n", offset, res);
        }
        return res;
    }

    void _reg_write(uint64_t offset, uint64_t data) {
        uint64_t *reg = (uint64_t *)(bar + offset);
        *reg = data;
        _mm_mfence();
    }

public:
    uint64_t reg_read(uint64_t endpoint, uint64_t offset) {
        std::lock_guard<std::mutex> lock(reg_mutex);
        endpoint = endpoint & ((1 << 8) - 1);
        offset = offset & ((1 << 8) - 1);
        uint64_t addr = (endpoint << 8) | offset;
        _reg_write(REG_ADDR, addr);
        _reg_write(REG_RDWR, 1);
        _reg_write(REG_ACT, 1);
        return _reg_read(REG_ACT);
    }

    void reg_write(uint64_t endpoint, uint64_t offset, uint64_t data) {
        std::lock_guard<std::mutex> lock(reg_mutex);
        endpoint = endpoint & ((1 << 8) - 1);
        offset = offset & ((1 << 8) - 1);
        uint64_t addr = (endpoint << 8) | offset;
        _reg_write(REG_ADDR, addr);
        _reg_write(REG_DATA, data);
        _reg_write(REG_RDWR, 0);
        _reg_write(REG_ACT, 1);
    }

    Accel() {
        int fd = open(BAR_PATH, O_RDWR | O_SYNC);
        LOG_ERR(fd == -1, "Failed to open %s", BAR_PATH);
        void *bar_va = mmap(NULL, BAR_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        LOG_ERR(bar_va == MAP_FAILED, "Failed to mmap bar%s", "");
        this->bar = (uint64_t)bar_va;
    }

    ~Accel() {
        munmap((void *)bar, BAR_SIZE);
    }
};

#endif
