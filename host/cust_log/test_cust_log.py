#!/usr/bin/env python3
"""Read, parse, and display the first 64 cust_log entries from /dev/cust_log."""

import mmap
import os
import sys
import numpy as np

DEVICE_PATH = "/dev/cust_log"
ENTRY_SIZE = 64
NUM_ENTRIES_TO_PRINT = 64

COH_NAMES = {
    0: "INV",
    1: "SHA",
    2: "EXC",
    3: "MOD",
    4: "I/S",
    5: "I/M",
    6: "E/M",
    7: "UNK",
}


def decode_coh(val: int) -> str:
    return COH_NAMES.get(val, "RES")


def main():
    if not os.path.exists(DEVICE_PATH):
        print(f"Error: {DEVICE_PATH} not found. Please load the module: 'sudo insmod cust_log.ko'")
        sys.exit(1)

    print(f"Opening {DEVICE_PATH} ...")
    fd = os.open(DEVICE_PATH, os.O_RDWR)

    # Map first 1 MiB
    map_sz = 1024 * 1024
    mm = mmap.mmap(fd, map_sz, mmap.MAP_SHARED, mmap.PROT_READ)
    raw_bytes = mm.read(NUM_ENTRIES_TO_PRINT * ENTRY_SIZE)
    mm.close()
    os.close(fd)

    arr = np.frombuffer(raw_bytes, dtype=np.uint64).reshape((NUM_ENTRIES_TO_PRINT, 8))

    print("=" * 100)
    print(f" FIRST {NUM_ENTRIES_TO_PRINT} CUST_LOG HARDWARE FLIGHT RECORDS (/dev/cust_log)")
    print("=" * 100)

    for i in range(NUM_ENTRIES_TO_PRINT):
        w0 = int(arr[i, 0])  # wr_addr
        w1 = int(arr[i, 1])  # rd_addr
        w2 = int(arr[i, 2])
        w3 = int(arr[i, 3])
        w4 = int(arr[i, 4])
        w5 = int(arr[i, 5])
        # Timestamp occupies 64 bits across bit 276..339 (bit 20 of w4 to bit 19 of w5)
        ts = int(((w4 >> 20) & ((1 << 44) - 1)) | ((w5 & ((1 << 20) - 1)) << 44))

        # Decode bitfields
        h0_addr = w2 & ((1 << 52) - 1)
        h0_ip_orig = (w2 >> 52) & 0xF
        h0_ip_final = (w2 >> 56) & 0xF
        h0_host_orig = (w2 >> 60) & 0xF

        h0_host_final = w3 & 0xF
        h0_src = (w3 >> 4) & 0x1
        h1_addr = (w3 >> 8) & ((1 << 52) - 1)
        h1_ip_orig = (w3 >> 60) & 0xF

        h1_ip_final = w4 & 0xF
        h1_host_orig = (w4 >> 4) & 0xF
        h1_host_final = (w4 >> 8) & 0xF
        h1_src = (w4 >> 12) & 0x1

        wr_val = bool((w4 >> 16) & 0x1)
        rd_val = bool((w4 >> 17) & 0x1)
        h0_val = bool((w4 >> 18) & 0x1)
        h1_val = bool((w4 >> 19) & 0x1)

        events = []
        if rd_val:
            events.append(f"GET (rd_addr=0x{w1:012x})")
        if wr_val:
            events.append(f"PUT (wr_addr=0x{w0:012x})")
        if h0_val:
            events.append(
                f"H0[src={h0_src} ip:{decode_coh(h0_ip_orig)}->{decode_coh(h0_ip_final)} host:{decode_coh(h0_host_orig)}->{decode_coh(h0_host_final)} addr=0x{h0_addr:012x}]"
            )
        if h1_val:
            events.append(
                f"H1[src={h1_src} ip:{decode_coh(h1_ip_orig)}->{decode_coh(h1_ip_final)} host:{decode_coh(h1_host_orig)}->{decode_coh(h1_host_final)} addr=0x{h1_addr:012x}]"
            )

        if not events and ts == 0:
            status_str = "<empty / unwritten>"
        else:
            status_str = " | ".join(events) if events else "<no val flags set>"

        print(f"[{i:03d}] ts={ts:14d} (0x{ts:012x}) | {status_str}")

    print("=" * 100)


if __name__ == "__main__":
    main()
