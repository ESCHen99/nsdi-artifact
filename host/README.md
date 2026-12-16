# NSDI Artifact — CXL FPGA Key-Value Store (Figures 8 & 9)

Self-contained host-side source, kernel drivers, experiment runners, plotting scripts, and raw data for reproducing **Figure 8** and **Figure 9** of the paper.

## Quick Start (`reproduce.sh`)

```bash
# 1. One-time per-boot host setup (requires sudo)
./setup.sh

# 2. Full hardware reproduction of Figures 8 & 9 (~85 min) + plots
./reproduce.sh

# Other modes:
./reproduce.sh --quick       # Fast validation: Fig 9 + Fig 8(d,e) + 5M (~10 min)
./reproduce.sh --plot-only   # Re-plot all figures from existing CSVs/logs (no FPGA)
./reproduce.sh --fig9        # Only Figure 9 (~1 min)
./reproduce.sh --fig8-5050   # Only Figure 8(d,e) (~6 min)
./reproduce.sh --fig8-alpha  # Only Figure 8(a,b,c,f): 5M + 1M + 25M (~75 min)
./reproduce.sh --setup       # Run ./setup.sh automatically before hardware checks
```

Final paper PDFs are copied into `reproduced_figures/`:
- `fig8a_95_5_bypass_vs_tcc.pdf`
- `fig8b_95_5_cache_vs_tcc.pdf`
- `fig8c_iso_slo_vs_alpha.pdf`
- `fig8d_50_50_bypass_vs_tcc.pdf`
- `fig8e_50_50_cache_vs_tcc.pdf`
- `fig8f_ctlb_k_scaling.pdf`
- `fig9_key_drift_timeline.pdf`

## Directory Layout

- `reproduce.sh` — End-to-end build, bitstream check, sweep runner, plotter, and `paper_reference/` comparator.
- `setup.sh` — Enables PCIe `2a:00.1`, reserves 1 GiB hugepages, fixes CPU frequency, and creates `/dev/shm/.agilex_kv_setup`.
- `udev/99-fpga-bar.rules` — Udev rule granting `fpga` group read/write on PCIe `8086:0ddb` `resource2` BAR (copy to `/etc/udev/rules.d/`).
- `dma/` — `fpga_buf` Linux kernel module (`/dev/fpga_buf`).
- `cust_log/` — `cust_log` Linux kernel module (`/dev/cust_log`).
- `cli.hpp`, `utils/error.h`, `hash/{kv-e2e.hpp,big_zipf.hpp,e2e.hpp,cust_log_entry.hpp}` — Shared C++ headers.
- `hash/cam_config/top_1.5_1M.yaml` — Default static CAM config used by `get-set-sweep.py --cam`.
- `hash/nsdi/`
  - `e2e_policy.cpp`, `Makefile` — Main FPGA KV-store runner (`e2e_policy`, with dynamic per-epoch CAM programming restored).
  - `cam/` — Static CAM generator/programmer (`cam`, `cam_gen`, `cam_bench`).
  - `alpha-sweep/` — Figure 8(a, b, c, f) sweep (`alpha-sweep.py`, supports `--key-range` and `--alphas`), plotter (`alpha-plot.py`), and data.
  - `get-set-sweep/` — Figure 8(d, e) sweep (`get-set-sweep.py`), plotter (`get-set-plot.py`), and data.
  - `timeline-sweep/` — Figure 9 key-drift runner (`timeline.sh`), plotter (`timeline.py`), and data.
- `paper_reference/` — Original paper CSVs and timeline logs preserved for side-by-side comparison.

## FPGA Bitstream & Kernel Modules

- **Required FPGA bitstream:** `sof_db/latest_Sep_16_2.sof` (`EP1 = 0xb16a51a5` `big_zipf_alias_single`, `EP5 = 0xd150a7ca` `zipf_requests`, 64-entry range CAMs). `reproduce.sh` verifies both magic registers before running any sweep.
- **Building kernel modules (if not already installed/loaded):**
  ```bash
  make -C dma && sudo insmod dma/fpga_buf.ko
  make -C cust_log && sudo insmod cust_log/cust_log.ko
  ```
