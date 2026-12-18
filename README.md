# NSDI '27 Artifact: CXL FPGA Key-Value Store (TCC)

- [`nsdi27fall-paper604.pdf`](nsdi27fall-paper604.pdf): Accepted paper.
- [`host/`](host/README.md): Host code, kernel drivers (`dma/`, `cust_log/`), Figure 8 & 9 sweep/plotting scripts, `paper_reference/` data, and `reproduce.sh`.
- [`hw/`](hw/README.md): Accelerator RTL (`memcache/accel.sv`, `cam/`, `request_gen/`, `common/`), clean-room `mock/` stubs, and Verilator `Makefile`/tests.

## Scope

- Reproduces **Figures 8(a-f)** and **Figure 9** on our Intel Agilex CXL FPGA testbed, plus standalone RTL lint and Verilator unit tests (`hw/`).
- Proprietary Intel/Altera R-Tile CXL IP and Quartus projects (Tables 2-3) are excluded due to licensing (replaced by `hw/mock/` for Verilator). Separate-platform experiments (Figures 6, 10, 11) are out of scope.

## Hardware Access

Post your SSH public key in the HotCRP discussion to receive a username and Cloudflare Tunnel hostname (`cloudflared` CLI required on your client). This is a single shared FPGA host; please run one hardware experiment at a time.

## Getting Started Instructions

```bash
# 1. RTL lint & Verilator unit tests (~10 s, no FPGA needed)
make -C hw lint test

# 2. Quick hardware check: Fig 9 + Fig 8(d,e) + 5M (~10 min, on FPGA testbed)
cd host
./reproduce.sh --quick

# 3. Offline plot check (no FPGA needed)
./reproduce.sh --plot-only
```

*(On a freshly booted host where `setup.sh` has not been run yet, run `./setup.sh` once with `sudo` before `./reproduce.sh`.)*

## Detailed Instructions

Run the full hardware reproduction (~85 min) on the FPGA testbed:

```bash
cd host
./reproduce.sh
```

`reproduce.sh` builds the binaries, verifies the flashed bitstream, runs all Figure 8 and Figure 9 sweeps, prints a numeric comparison against `host/paper_reference/`, and saves plots (`fig8a`-`fig8f`, `fig9`) to `host/reproduced_figures/` for comparison against [`nsdi27fall-paper604.pdf`](nsdi27fall-paper604.pdf). See [`host/README.md`](host/README.md) and [`hw/README.md`](hw/README.md) for details.
