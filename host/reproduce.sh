#!/usr/bin/env bash
# Reproduce Figures 8 and 9 for the CXL FPGA Key-Value Store (NSDI artifact).
#
# Usage:
#   ./reproduce.sh                 # Full hardware reproduction (~85 min) + plots
#   ./reproduce.sh --quick         # Fast subset: Fig 9 + Fig 8(d,e) + 5M (~10 min)
#   ./reproduce.sh --plot-only     # Re-plot from existing CSVs/logs (no FPGA needed)
#   ./reproduce.sh --fig9          # Run only Figure 9 (~1 min)
#   ./reproduce.sh --fig8-5050     # Run only Figure 8(d,e) (~6 min)
#   ./reproduce.sh --fig8-alpha    # Run only Figure 8(a,b,c,f) 5M+1M+25M (~75 min)
#   ./reproduce.sh --setup         # Also run ./setup.sh before hardware checks
#   ./reproduce.sh -h | --help
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NSDI_DIR="${ROOT_DIR}/hash/nsdi"
ALPHA_DIR="${NSDI_DIR}/alpha-sweep"
GETSET_DIR="${NSDI_DIR}/get-set-sweep"
TIMELINE_DIR="${NSDI_DIR}/timeline-sweep"
OUT_FIGS="${ROOT_DIR}/reproduced_figures"
REF_DIR="${ROOT_DIR}/paper_reference"

DO_SETUP=0
PLOT_ONLY=0
RUN_FIG9=0
RUN_FIG8_5050=0
RUN_FIG8_5M=0
RUN_FIG8_1M=0
RUN_FIG8_25M=0
EXPLICIT_SELECTION=0

usage() {
    sed -n '2,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --setup)
            DO_SETUP=1
            ;;
        --plot-only)
            PLOT_ONLY=1
            EXPLICIT_SELECTION=1
            ;;
        --quick)
            RUN_FIG9=1
            RUN_FIG8_5050=1
            RUN_FIG8_5M=1
            EXPLICIT_SELECTION=1
            ;;
        --fig9)
            RUN_FIG9=1
            EXPLICIT_SELECTION=1
            ;;
        --fig8-5050)
            RUN_FIG8_5050=1
            EXPLICIT_SELECTION=1
            ;;
        --fig8-alpha)
            RUN_FIG8_5M=1
            RUN_FIG8_1M=1
            RUN_FIG8_25M=1
            EXPLICIT_SELECTION=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
    shift
done

if [[ "${EXPLICIT_SELECTION}" -eq 0 ]]; then
    RUN_FIG9=1
    RUN_FIG8_5050=1
    RUN_FIG8_5M=1
    RUN_FIG8_1M=1
    RUN_FIG8_25M=1
fi

log() {
    printf '\n=== [%s] %s ===\n' "$(date '+%H:%M:%S')" "$*"
}

check_host_prereqs() {
    log "Checking host & FPGA prerequisites"
    if [[ "${DO_SETUP}" -eq 1 ]]; then
        (cd "${ROOT_DIR}" && bash ./setup.sh)
    fi

    local missing=0
    for dev in /dev/fpga_buf /dev/cust_log /sys/bus/pci/devices/0000:2a:00.1/resource2; do
        if [[ ! -e "$dev" ]]; then
            echo "ERROR: missing $dev" >&2
            missing=1
        fi
    done
    if [[ ! -e /dev/shm/.agilex_kv_setup ]]; then
        echo "ERROR: /dev/shm/.agilex_kv_setup not found — run './setup.sh' (or pass --setup) first." >&2
        missing=1
    fi
    if [[ "$missing" -ne 0 ]]; then
        exit 1
    fi
}

build_binaries() {
    log "Building C++ binaries (e2e_policy, cam, cam_gen)"
    make -C "${NSDI_DIR}" e2e_policy
    make -C "${NSDI_DIR}/cam" all
}

verify_bitstream() {
    log "Verifying flashed bitstream (magic registers + 100ms smoke test)"
    local tmpdir
    tmpdir="$(mktemp -d)"
    trap 'rm -rf "${tmpdir}"' RETURN

    local out
    out="$(cd "${tmpdir}" && taskset -c 1,2 "${NSDI_DIR}/e2e_policy" \
        -alpha 1.5 -key-range 1048576 -wr-ratio 13 -run-ms 100 -delay 600 -open-loop 1 \
        -get-lock-user-aw 1 -get-lock-user-ar 1 -get-data-user 0 \
        -put-pointer-user 0 -put-buffer-user 0 \
        -policy-period-us 0 -policy-period 0 2>&1)"

    if ! grep -q "big_zipf_alias: 0x00000000b16a51a5" <<<"${out}"; then
        echo "ERROR: EP 1 magic mismatch (expected 0x00000000b16a51a5 / big_zipf_alias_single)." >&2
        echo "${out}" | grep -E '(big_zipf_alias|zipf_requests|put:|get:)' >&2 || true
        exit 1
    fi
    if ! grep -q "zipf_requests: 0x00000000d150a7ca" <<<"${out}"; then
        echo "ERROR: EP 5 magic mismatch (expected 0x00000000d150a7ca / zipf_requests)." >&2
        echo "Make sure sof_db/latest_Sep_16_2.sof (not the dual-Zipf bitstream) is flashed." >&2
        echo "${out}" | grep -E '(big_zipf_alias|zipf_requests|put:|get:)' >&2 || true
        exit 1
    fi
    echo "Bitstream verified: EP1=0xb16a51a5 (big_zipf_alias_single), EP5=0xd150a7ca (zipf_requests)"
    grep "^RESULT " <<<"${out}" | sed 's/.*\(put_count=[0-9]*\).*\(get_count=[0-9]*\).*/Smoke run OK: \1 \2/'
}

run_hardware_experiments() {
    if [[ "${RUN_FIG9}" -eq 1 ]]; then
        log "Running Figure 9: key-drift timeline (3 x 20s, ~1 min)"
        (cd "${TIMELINE_DIR}" && bash ./timeline.sh)
    fi

    if [[ "${RUN_FIG8_5050}" -eq 1 ]]; then
        log "Running Figure 8(d,e): 50/50 GET/PUT sweep (120 pts, ~6 min)"
        (cd "${GETSET_DIR}" && python3 ./get-set-sweep.py)
    fi

    if [[ "${RUN_FIG8_5M}" -eq 1 ]]; then
        log "Running Figure 8(f): 5M alpha=1.5 K-sweep (190 pts, ~3 min)"
        (cd "${ALPHA_DIR}" && python3 ./alpha-sweep.py --key-range 5000000 --alphas 1.5)
    fi

    if [[ "${RUN_FIG8_1M}" -eq 1 ]]; then
        log "Running Figure 8(f): 1M full 8-alpha sweep (1550 pts, ~22 min)"
        (cd "${ALPHA_DIR}" && python3 ./alpha-sweep.py --key-range 1048576)
        mkdir -p "${ALPHA_DIR}/1M-95-5/data"
        cp -p "${ALPHA_DIR}/1M/data/alpha_sweep_results.csv" "${ALPHA_DIR}/1M-95-5/data/alpha_sweep_results.csv"
        cp -p "${ALPHA_DIR}/1M/data/alpha_sweep_summary.csv" "${ALPHA_DIR}/1M-95-5/data/alpha_sweep_summary.csv"
    fi

    if [[ "${RUN_FIG8_25M}" -eq 1 ]]; then
        log "Running Figure 8(a,b,c,f): 25M full 8-alpha sweep (1550 pts, ~51 min)"
        (cd "${ALPHA_DIR}" && python3 ./alpha-sweep.py --key-range 25000000)
    fi
}

generate_plots() {
    log "Generating Figure 8 and Figure 9 plots"
    (cd "${ALPHA_DIR}" && python3 ./alpha-plot.py)
    (cd "${GETSET_DIR}" && python3 ./get-set-plot.py)
    (cd "${TIMELINE_DIR}" && python3 ./timeline.py "${TIMELINE_DIR}/data" "${TIMELINE_DIR}/data/timeline.png" \
        --zoom-start-ms 15000 --zoom-end-ms 18000)

    mkdir -p "${OUT_FIGS}"
    cp -p "${ALPHA_DIR}/25000000/plot/alpha_sweep_zero_vs_partial_k64_alpha_1.5_p99.pdf" \
          "${OUT_FIGS}/fig8a_95_5_bypass_vs_tcc.pdf"
    cp -p "${ALPHA_DIR}/25000000/plot/alpha_sweep_all_vs_partial_k64_alpha_1.5_p99.pdf" \
          "${OUT_FIGS}/fig8b_95_5_cache_vs_tcc.pdf"
    cp -p "${ALPHA_DIR}/25000000/plot/alpha_sweep_max_k_vs_baselines_slo_15us.pdf" \
          "${OUT_FIGS}/fig8c_iso_slo_vs_alpha.pdf"
    cp -p "${GETSET_DIR}/data/manual_user_comparison_p99.pdf" \
          "${OUT_FIGS}/fig8d_50_50_bypass_vs_tcc.pdf"
    cp -p "${GETSET_DIR}/data/manual_user_comparison_p99_50_50_replaced.pdf" \
          "${OUT_FIGS}/fig8e_50_50_cache_vs_tcc.pdf"
    cp -p "${ALPHA_DIR}/multi/plot/alpha_sweep_k_vs_throughput_alpha_1.5_slo_15us.pdf" \
          "${OUT_FIGS}/fig8f_ctlb_k_scaling.pdf"
    cp -p "${TIMELINE_DIR}/data/timeline.pdf" \
          "${OUT_FIGS}/fig9_key_drift_timeline.pdf"

    echo "Collected reproduced figures in: ${OUT_FIGS}"
    ls -lh "${OUT_FIGS}"
}

compare_against_reference() {
    if [[ ! -d "${REF_DIR}" ]]; then
        return 0
    fi
    log "Comparing reproduced data against paper_reference/"
    python3 - "${ROOT_DIR}" <<'PYEOF'
import os, re, sys
import numpy as np
import pandas as pd

root = sys.argv[1]
ref_root = os.path.join(root, "paper_reference")
nsdi_root = os.path.join(root, "hash", "nsdi")

def check_alpha(label, rel_path):
    p_ref = os.path.join(ref_root, "alpha-sweep", rel_path)
    p_new = os.path.join(nsdi_root, "alpha-sweep", rel_path)
    if not (os.path.exists(p_ref) and os.path.exists(p_new)):
        return
    ref, new = pd.read_csv(p_ref), pd.read_csv(p_new)
    m = ref.merge(new, on=["alpha", "user", "cam_entries", "delay"], suffixes=("_ref", "_new"))
    rel = (m["get_p99_us_new"] - m["get_p99_us_ref"]).abs() / m["get_p99_us_ref"] * 100.0
    print(f"  alpha-sweep {label:4s}: {len(m):4d}/{len(ref):4d} pts | median |Δget_p99| = {rel.median():.2f}% (mean {rel.mean():.2f}%)")

check_alpha("1M",  "1M-95-5/data/alpha_sweep_results.csv")
check_alpha("5M",  "5000000/data/alpha_sweep_results.csv")
check_alpha("25M", "25000000/data/alpha_sweep_results.csv")

p_ref_gs = os.path.join(ref_root, "get-set-sweep", "data_50_50", "manual_results.csv")
p_new_gs = os.path.join(nsdi_root, "get-set-sweep", "data", "manual_results.csv")
if os.path.exists(p_ref_gs) and os.path.exists(p_new_gs):
    ref, new = pd.read_csv(p_ref_gs), pd.read_csv(p_new_gs)
    m = ref.merge(new, on=["user", "period_us", "delay"], suffixes=("_ref", "_new"))
    rel = (m["get_p99_us_new"] - m["get_p99_us_ref"]).abs() / m["get_p99_us_ref"] * 100.0
    print(f"  get-set 50/50  : {len(m):4d}/{len(ref):4d} pts | median |Δget_p99| = {rel.median():.2f}% (mean {rel.mean():.2f}%)")

def parse_tl(p):
    xs = []
    with open(p) as f:
        for line in f:
            m = re.match(r"epoch:\s*(\d+)\s+count:\s*(\d+)", line)
            if m:
                xs.append(int(m.group(2)) / 5.0)
    return float(np.mean(xs))

tl_parts = []
for fname, tag in [("log_pol.txt", "Dyn"), ("log.txt", "Static"), ("log_base.txt", "Bypass")]:
    pr = os.path.join(ref_root, "timeline-sweep", "data", fname)
    pn = os.path.join(nsdi_root, "timeline-sweep", "data", fname)
    if os.path.exists(pr) and os.path.exists(pn):
        rv, nv = parse_tl(pr), parse_tl(pn)
        tl_parts.append(f"{tag} {nv:.1f} vs {rv:.1f} kOPS ({(nv-rv)/rv*100:+.2f}%)")
if tl_parts:
    print("  timeline Fig 9 : " + " | ".join(tl_parts))
PYEOF
}

if [[ "${PLOT_ONLY}" -eq 0 ]]; then
    check_host_prereqs
    build_binaries
    verify_bitstream
    run_hardware_experiments
fi

generate_plots
compare_against_reference
log "Done"
