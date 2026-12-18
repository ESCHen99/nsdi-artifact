# NSDI '27 Artifact — CXL FPGA Key-Value Store (TCC)

This repository contains the artifact for our accepted NSDI '27 paper ([`nsdi27fall-paper604.pdf`](nsdi27fall-paper604.pdf)), including the host-side software, Linux kernel modules, experiment/plotting scripts, reference paper data, and accelerator SystemVerilog RTL with Verilator tests.

## Repository Layout

- [`nsdi27fall-paper604.pdf`](nsdi27fall-paper604.pdf) — Accepted NSDI '27 paper.
- [`host/`](host/README.md) — CXL FPGA KV-store host code (`hash/nsdi/e2e_policy.cpp`), kernel drivers (`dma/`, `cust_log/`), udev rule (`udev/`), Figure 8 & 9 sweep/plotting scripts, reference CSVs/logs (`paper_reference/`), and end-to-end runner (`reproduce.sh`).
- [`hw/`](hw/README.md) — Accelerator RTL (`memcache/accel.sv`, `cam/`, `request_gen/`, `common/`), clean-room stubs (`mock/`), and Verilator lint/unit-test `Makefile`.

## Artifact Claims & Scope

- **Covered & reproducible on hardware:**
  - **Figure 8(a–f):** KV-store 95/5 and 50/50 GET/PUT tail-latency (`p99`), iso-SLO throughput vs. Zipf skew ($\alpha$), and CTLB entry-count ($K$) scaling across 1M, 5M, and 25M key ranges.
  - **Figure 9:** Dynamic key-drift timeline (TCC dynamic policy vs. static CAM vs. full bypass).
  - **RTL verification (`hw/`):** Standalone Verilator lint of the full accelerator hierarchy (`memcache/accel.sv`) and unit testbenches for the register tree, AXI priority mux, latency histogram, and segmented Zipf generator.
- **Not included & why:**
  - **Intel/Altera R-Tile CXL IP & Quartus synthesis projects (Tables 2–3):** Proprietary Intel/Altera IP files cannot be redistributed publicly. Instead, `hw/mock/` provides clean-room stubs (`ddr_mc_top_common_pkg.sv`, `afu_top.sv`) so the entire user-authored RTL compiles and passes lint/simulation under Verilator without Quartus.
  - **Figures 6, 10, and 11:** The NIC/middlebox and SoC experiments run on separate platforms/simulators and are outside the scope of this CXL FPGA KV-store hardware artifact.

## Hardware & Software Requirements

- **FPGA testbed (for hardware experiments):** Host with an Intel Agilex R-Tile CXL Type-2 FPGA pre-flashed with the paper bitstream (`sof_db/latest_Sep_16_2.sof`, verified automatically by `reproduce.sh`), `fpga_buf` and `cust_log` kernel modules loaded, and `host/setup.sh` applied after boot. All dependencies are pre-installed on our hosted testbed.
- **Software environment (tested on Ubuntu 24.04):** `g++` (13.x), `make`, `python3` (3.12+) with `numpy`, `pandas`, `matplotlib`, `pyyaml`, and `verilator` (5.x, for `hw/`).
- **Client tool for remote access:** [`cloudflared`](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/) CLI (for SSH via Cloudflare Tunnel).

## Remote Hardware Access (Single-Blind)

Hardware experiments require access to our Intel Agilex CXL FPGA server:

1. Post your **SSH public key** in the HotCRP artifact discussion (no personal email or identifying info needed).
2. We will add your key to an unprivileged evaluator account (in the `fpga` group—no `sudo` required) and reply on HotCRP with the username and Cloudflare Tunnel hostname.
3. Add the following to your local `~/.ssh/config` and connect via `ssh <user>@<hostname>`:
   ```sshconfig
   Host <hostname>
     ProxyCommand cloudflared access ssh --hostname %h
   ```
4. **Shared hardware note:** This is a single shared FPGA host. Please ensure no other `e2e_policy` / `reproduce.sh` job is running (`pgrep -a e2e_policy`) before starting a hardware sweep.

*(No FPGA hardware is needed to run `make -C hw lint test` or `cd host && ./reproduce.sh --plot-only`.)*

---

## Getting Started Instructions

These kick-the-tires checks take **~10–15 minutes** and verify both the RTL toolchain and the live FPGA testbed end-to-end.

### 1. RTL Lint & Verilator Unit Tests (~10 s, works anywhere with Verilator)

```bash
make -C hw lint test
```

Expected output: all 6 lint targets (including full `accel` hierarchy) and all 4 Verilator simulation tests (`run_reg_tree`, `run_axi_prio_mux`, `run_histogram`, `run_single_zipf`) exit `0` with `PASS`.

### 2. Quick Hardware Validation (~10 min, on the FPGA testbed)

```bash
cd host
./reproduce.sh --quick
```

*(If running on your own freshly booted host rather than our pre-configured testbed, run `./setup.sh` once per boot first—requires `sudo`.)*

What `--quick` checks:
1. Verifies `/dev/fpga_buf`, `/dev/cust_log`, PCIe BAR `0000:2a:00.1/resource2`, and `/dev/shm/.agilex_kv_setup`.
2. Builds `e2e_policy`, `cam`, and `cam_gen` from source.
3. Runs a 100 ms smoke test and checks FPGA magic registers (`EP1=0xb16a51a5`, `EP5=0xd150a7ca`).
4. Runs **Figure 9** (~1 min), **Figure 8(d,e)** 50/50 sweep (~6 min), and the **5M** subset of Figure 8(f) (~3 min).
5. Regenerates all plots into `host/reproduced_figures/` and prints a numeric diff against `host/paper_reference/`.

### 3. Offline Plot Verification (no FPGA required)

```bash
cd host
./reproduce.sh --plot-only
```

Regenerates all Figure 8 and Figure 9 PDFs from the bundled data into `host/reproduced_figures/`.

---

## Detailed Instructions

### Full Hardware Reproduction (~85 min)

On the FPGA testbed, run the complete suite:

```bash
cd host
./reproduce.sh
```

You can also run individual stages independently:

| Command | Paper Figure(s) | Approx. Time |
| --- | --- | --- |
| `./reproduce.sh --fig9` | Figure 9 (key-drift timeline, 3 × 20 s) | ~1 min |
| `./reproduce.sh --fig8-5050` | Figure 8(d, e) (50/50 GET/PUT, 120 pts) | ~6 min |
| `./reproduce.sh --fig8-alpha` | Figure 8(a, b, c, f) (5M + 1M + 25M sweeps) | ~75 min |
| `./reproduce.sh` | All of the above + plots + reference diff | ~85 min |

### Comparing Against Paper Results

At the end of every run, `host/reproduce.sh` automatically:

1. **Prints a quantitative summary** comparing freshly collected CSVs/logs against the original paper data in `host/paper_reference/`:
   - Figure 8 (`alpha-sweep` 1M/5M/25M and `get-set-sweep` 50/50): reports matched point count and median/mean `|Δget_p99|` (typically **< 1%** median difference).
   - Figure 9 (`timeline-sweep`): reports mean throughput (kOPS) for `Dyn`, `Static`, and `Bypass` vs. paper reference (typically **< 1%** difference).
2. **Copies the generated PDF plots** to `host/reproduced_figures/` for visual comparison against Figures 8 and 9 in [`nsdi27fall-paper604.pdf`](nsdi27fall-paper604.pdf):

| Generated File (`host/reproduced_figures/`) | Paper Figure |
| --- | --- |
| `fig8a_95_5_bypass_vs_tcc.pdf` | Figure 8(a) |
| `fig8b_95_5_cache_vs_tcc.pdf` | Figure 8(b) |
| `fig8c_iso_slo_vs_alpha.pdf` | Figure 8(c) |
| `fig8d_50_50_bypass_vs_tcc.pdf` | Figure 8(d) |
| `fig8e_50_50_cache_vs_tcc.pdf` | Figure 8(e) |
| `fig8f_ctlb_k_scaling.pdf` | Figure 8(f) |
| `fig9_key_drift_timeline.pdf` | Figure 9 |

For additional module, driver, and script details, see [`host/README.md`](host/README.md) and [`hw/README.md`](hw/README.md).
