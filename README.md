# NSDI Artifact

## Contents

- `host/` — CXL FPGA KV-store host code, kernel drivers (`dma/`, `cust_log/`), Figure 8 & 9 sweep/plotting scripts, `paper_reference/` data, and `reproduce.sh`
- `hw/` — Accelerator RTL (`memcache/accel.sv`, `cam/`, `request_gen/`, `common/`), clean-room `mock/` stubs, and Verilator `Makefile`/tests
- `nsdi27fall-paper604.pdf` — Paper (Figures 8 and 9)

## Run Experiments

```bash
# Host experiments (Figures 8 & 9)
cd host
./setup.sh              # once per boot (requires sudo)
./reproduce.sh          # full run (~85 min); or --quick (~10 min) / --plot-only

# RTL lint & Verilator unit tests
make -C hw lint test
```

## Compare to Paper Results

`host/reproduce.sh` automatically:
1. Prints a numeric comparison of reproduced CSVs/logs against `host/paper_reference/`.
2. Saves the reproduced plots in `host/reproduced_figures/` (`fig8a`–`fig8f`, `fig9`) for visual comparison against Figures 8 and 9 in `nsdi27fall-paper604.pdf`.
