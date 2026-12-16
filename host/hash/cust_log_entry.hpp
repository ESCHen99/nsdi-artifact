// One 64-byte record written by hw/cam/cust_log.sv into HDM. Both the
// offline decoder (read_sample.cpp) and the online analyzer thread in
// e2e.cpp consume this layout, so the canonical definition lives here.
//
// FIFO packing in cust_log.sv (LSB-first within a 512-bit cache line):
//   { timestamp,        // 64
//     h1_tvalid,        //  1
//     h0_tvalid,        //  1
//     read_valid,       //  1
//     write_valid,      //  1
//     h1_tdata,         // 72
//     h0_tdata,         // 72
//     read_addr,        // 64
//     write_addr };     // 64  (LSB)
// 340 bits total, zero-padded into a 512-bit wdata.
#ifndef CUST_LOG_ENTRY_HPP
#define CUST_LOG_ENTRY_HPP

#include <cstdint>

// cust_log writes start at HDM_BASE in the current bitstream (see
// e2e.cpp::init_cust_log). The window is the low 4 GiB of HDM.
static constexpr uint64_t CUST_LOG_BASE_PA   = 0x4080000000ull;
static constexpr uint64_t CUST_LOG_WINDOW_SZ = 1ull << 32;  // 4 GiB

#pragma pack(push, 1)
struct CustLogEntry {
    uint64_t wr_addr      : 64;
    uint64_t rd_addr      : 64;

    uint64_t h0_addr      : 52;
    uint64_t h0_ip_orig   : 4;
    uint64_t h0_ip_final  : 4;
    uint64_t h0_host_orig : 4;
    uint64_t h0_host_final: 4;
    uint64_t h0_src       : 1;
    uint64_t h0_reserved  : 3;

    uint64_t h1_addr      : 52;
    uint64_t h1_ip_orig   : 4;
    uint64_t h1_ip_final  : 4;
    uint64_t h1_host_orig : 4;
    uint64_t h1_host_final: 4;
    uint64_t h1_src       : 1;
    uint64_t h1_reserved  : 3;

    uint64_t wr_val       : 1;
    uint64_t rd_val       : 1;
    uint64_t h0_val       : 1;
    uint64_t h1_val       : 1;

    uint64_t timestamp    : 64;

    uint64_t pad_a        : 64;
    uint64_t pad_b        : 64;
    uint64_t pad_c        : 44;
};
#pragma pack(pop)
static_assert(sizeof(CustLogEntry) == 64,
              "CustLogEntry must be exactly one cache line");

#endif
