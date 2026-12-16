#!/usr/bin/env python3
"""get-set-sweep.py — Benchmark runner for the get/set sweep.

Easily editable configuration at the top:
  - Users: 0 (Bypass) vs 1 (Cache)
  - Sampling Periods: [0 (Baseline), 1000 (1ms), 100 (100us)]
  - Workload: alpha=1.5, wr_ratio=13 (95/5), 1M keys, 500ms duration

Usage:
  python3 get-set-sweep/get-set-sweep.py
  python3 get-set-sweep/get-set-sweep.py --dry-run
"""
import time
import subprocess
import os
import sys
import pandas as pd

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR = os.path.dirname(SCRIPT_DIR)

# ==============================================================================
# 1. USER CONFIGURATION (Edit directly here)
# ==============================================================================
BINARY = os.path.join(ROOT_DIR, "e2e_policy")
ALPHA = 1.5
KEY_RANGE = 1048576       # 1M keys
WR_RATIO = 128             # 13 = 95/5 GET/PUT, 128 = 50/50
RUN_MS = 2500              # Duration in ms per point
REPEATS = 1               # Number of runs per point
ENABLE_CAM = True        # False: pass -no-cam-prog (pure overhead test); True: program CAM
PROGRAM_CAM = False       # Pass --cam to program CAM before each run
CAM_CONFIG = os.path.join(ROOT_DIR, "..", "cam_config", "top_1.5_1M.yaml")
DRY_RUN = False           # Set True (or pass --dry-run) to print commands without running

USERS = [
{'get-lock-aw': 0, 'get-lock-ar': 0,
'get-data': 0,
'put-pointer': 0,
'put-buffer': 0,
},
{'get-lock-aw': 1, 'get-lock-ar': 1,
'get-data': 0,
'put-pointer': 0,
'put-buffer': 0,
},
{'get-lock-aw': 1, 'get-lock-ar': 1,
'get-data': 1,
'put-pointer': 1,
'put-buffer': 1,
}]            # per-op user flags: 0 = Bypass baseline, 1 = Cache baseline

# Explicit tag codes for the per-op USER keys. The old first-letter scheme maps
# both 'get-lock-aw' and 'get-lock-ar' to 'gla', which would collapse two
# distinct configs into a single plotted series.
USER_ABBREV = {
    "get-lock-aw": "glaw",
    "get-lock-ar": "glar",
    "get-data":    "gd",
    "put-pointer": "pp",
    "put-buffer":  "pb",
}

def user_tag(user: dict) -> str:
    """Stable, hashable identity for a per-op USER config (e.g. 'gd0_glaw1_glar0_pb0_pp0')."""
    return "_".join(f"{USER_ABBREV[k]}{int(v)}" for k, v in sorted(user.items()))

PERIODS_US = [5000, 0]  # 0 = Baseline (no sampling), 1000 = 1ms, 100 = 100us
# PERIODS_US = [0, 1000, 100]  # 0 = Baseline (no sampling), 1000 = 1ms, 100 = 100us

# Check CLI flags
if "--dry-run" in sys.argv or "-n" in sys.argv:
    DRY_RUN = True

for i, arg in enumerate(sys.argv):
    if arg == "--cam":
        PROGRAM_CAM = True
        if i + 1 < len(sys.argv) and not sys.argv[i + 1].startswith("-"):
            CAM_CONFIG = sys.argv[i + 1]

# Offered load model: one request per (delay+1) FPGA ticks @ 400 MHz (2.5 ns tick),
# so offered_kops = 400000 / (delay + 1). Inverse: delay = 400000/kops - 1.
MAX_OFFERED_KOPS = 400000.0

def get_delay(kops: float) -> int:
    """Closest integer delay for a target offered load in kOPS."""
    return max(0, round(MAX_OFFERED_KOPS / kops - 1.0))

# Uniform KOPS targets: uniform_kops(lo, hi, n) gives n integer points lo..hi inclusive.
# Your range split is 10 + 32 = 42 points; the equivalent is below (41 after joint dedupe).
def uniform_kops(lo: float, hi: float, n: int) -> list[int]:
    """N evenly spaced integer KOPS targets from lo to hi inclusive (0 excluded by caller)."""
    if n <= 1:
        return [round(lo)]
    return [round(lo + i * (hi - lo) / (n - 1)) for i in range(n)]

# Target offered load in kOPS (0 excluded: division by zero). Example: dense high end.
TARGET_KOPS = list(dict.fromkeys([*uniform_kops(16, 600, 5), *uniform_kops(600, 1400, 16)]))
DELAYS = list(dict.fromkeys(get_delay(k) for k in reversed(TARGET_KOPS)))

OUT_DIR = os.path.join(SCRIPT_DIR, "data")
OUT_CSV = os.path.join(OUT_DIR, "manual_results.csv")
OUT_SUMMARY_CSV = os.path.join(OUT_DIR, "manual_summary.csv")
# ==============================================================================
# 2. RUNNER & PARSER
# ==============================================================================
def parse_result_line(stdout: str) -> dict:
    """Extract key=value pairs from the 'RESULT ...' line."""
    for line in stdout.splitlines():
        if line.startswith("RESULT "):
            res = {}
            for token in line[len("RESULT "):].split():
                if "=" in token:
                    k, v = token.split("=", 1)
                    try:
                        res[k] = float(v) if ("." in v or "e" in v or "nan" in v.lower()) else int(v)
                    except ValueError:
                        res[k] = v
            return res
    return {}

def run_single(user: int, period_us: int, delay: int, rep: int) -> dict:
    """Execute a single run of the binary and return parsed results."""
    cmd = [
        "taskset", "-c", "1,2",
        BINARY,
        "-alpha", str(ALPHA),
        "-key-range", str(KEY_RANGE),
        "-wr-ratio", str(WR_RATIO),
        "-run-ms", str(RUN_MS),
        "-delay", str(delay),
        "-open-loop", "1",
        # "-get-lock-user-aw", "1",
        # "-get-lock-user-ar", "1",
        # "-put-pointer-user", "1",
        # "-put-buffer-user", "0",

        # "-open-loop", str(user),
        "-get-lock-user-aw", str(user['get-lock-aw']),
        "-get-lock-user-ar", str(user['get-lock-ar']),
        "-put-pointer-user", str(user['put-pointer']),
        "-put-buffer-user", str(user['put-buffer']),
        "-get-data-user", str(user['get-data']),
    ]

    if period_us > 0:
        cmd.extend([
            "-policy-period-us", str(period_us),
            "-cust-log-axi0",
        ])
        if not ENABLE_CAM:
            cmd.append("-no-cam-prog")
    else:
        cmd.extend([
            "-policy-period-us", "0",
            "-policy-period", "0",
        ])

    offered_kops = (MAX_OFFERED_KOPS / (float(delay) + 1.0))

    if PROGRAM_CAM:
        cam_bin = os.path.join(ROOT_DIR, "cam", "cam")
        cfg_path = CAM_CONFIG
        if os.path.exists(cam_bin) and os.path.exists(cfg_path):
            # e2e_policy clears CAM at startup unless explicitly told to keep
            # entries programmed before the process starts.
            cmd.append("-preserve-cam")
            if not DRY_RUN:
                subprocess.run([cam_bin, "-config", cfg_path, "-no-show"], check=True, capture_output=True)
            else:
                print(f"[DRY RUN] {cam_bin} -config {cfg_path} -no-show")

    if DRY_RUN:
        # Print the exact command that would have been executed. The real path below
        # prints it too, but the dry-run return happens first.
        print(f"[DRY RUN | rep {rep}] {' '.join(cmd)}")
        return {
            "user": user_tag(user), "period_us": period_us, "delay": delay, "rep": rep,
            "enable_cam": ENABLE_CAM, "offered_kops": offered_kops,
            "get_p99_us": 3.0, "put_p99_us": 4.0, "get_p99_ns": 3000.0, "put_p99_ns": 4000.0,
            "get_avg_us": 2.0, "put_avg_us": 3.0,
            "policy_entries": 1000 if period_us > 0 else 0,
            "policy_nonzero": 1000 if period_us > 0 else 0,
            "policy_epochs": 10 if period_us > 0 else 0,
            "policy_epoch_avg_us": 50.0 if period_us > 0 else 0.0,
        }
    print(f"{' '.join(cmd)}")

    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.stderr:
        print(proc.stderr, file=sys.stderr)
    if proc.returncode != 0:
        print(f"Error running cmd: {' '.join(cmd)}", file=sys.stderr)
        return {}

    res = parse_result_line(proc.stdout)
    if not res:
        print(f"Warning: No RESULT line found for delay={delay}, user={user}, period_us={period_us}")
        return {}

    # Add run metadata
    res["user"] = user_tag(user)
    res["period_us"] = period_us
    res["delay"] = delay
    res["rep"] = rep
    res["enable_cam"] = ENABLE_CAM
    res["offered_kops"] = (MAX_OFFERED_KOPS / (float(delay) + 1.0))
    res["get_p99_us"] = res.get("get_p99_ns", 0.0) / 1000.0
    res["put_p99_us"] = res.get("put_p99_ns", 0.0) / 1000.0
    res["get_avg_us"] = res.get("get_avg_lat_ns", 0.0) / 1000.0
    res["put_avg_us"] = res.get("put_avg_lat_ns", 0.0) / 1000.0
    return res

# ==============================================================================
# 3. MAIN BENCHMARK LOOP
# ==============================================================================
def run_sweep() -> pd.DataFrame:
    """Run the full sweep, persist raw + summary CSVs, and return the raw dataframe."""
    if not os.path.exists(BINARY):
        print(f"Error: {BINARY} not found. Run 'make e2e_policy' first.")
        sys.exit(1)

    total_runs = len(USERS) * len(PERIODS_US) * len(DELAYS) * REPEATS
    print(f"=== Starting benchmark: {total_runs} total runs ===")
    print(f"  Users      : {USERS}")
    print(f"  Periods    : {PERIODS_US} us")
    print(f"  Delays     : {len(DELAYS)} points")
    print(f"  Enable CAM : {ENABLE_CAM}")
    print(f"  Duration   : {RUN_MS} ms/run, {REPEATS} repeats\n")

    results = []
    run_count = 0

    for user in USERS:
        for period_us in PERIODS_US:
            for delay in DELAYS:
                for rep in range(1, REPEATS + 1):
                    run_count += 1
                    t_start = time.time()
                    res = run_single(user, period_us, delay, rep)
                    t_end = time.time()
                    if res:
                        results.append(res)
                        p_label = "Base" if period_us == 0 else f"{period_us}us"
                        epochs = int(res.get("policy_epochs", 0))
                        print(f"[{run_count:3d}/{total_runs}] u={user} p={p_label:>6s} d={delay:4d} (~{res['offered_kops']:5.0f} kOPS) | "
                              f"epochs={epochs:3d} | get_p99={res['get_p99_us']:6.2f} us | "
                              f"samples={int(res.get('policy_entries', 0)):7d} (nonzero={int(res.get('policy_nonzero', 0)):7d}) time: {t_end - t_start}")

    if not results:
        print("No results collected.")
        sys.exit(1)

    df = pd.DataFrame(results)

    if DRY_RUN:
        # Nothing was measured: never overwrite the existing result CSVs with
        # synthetic rows. Use get-set-plot.py to plot the existing CSVs instead.
        print(f"\n[DRY RUN] Discarded {len(df)} synthetic rows; {OUT_CSV} and {OUT_SUMMARY_CSV} untouched.")
        return df

    # Save to CSV
    os.makedirs(OUT_DIR, exist_ok=True)
    df.to_csv(OUT_CSV, index=False)
    print(f"\nSaved raw data to: {OUT_CSV}")

    # Summary table
    agg_cols = {col: "median" for col in ["offered_kops", "get_p99_us", "put_p99_us", "get_avg_us", "put_avg_us", "get_p99_ns", "put_p99_ns",
                                          "policy_epochs", "policy_entries", "policy_nonzero", "policy_epoch_avg_us"] if col in df.columns}
    df_summary = df.groupby(["user", "period_us", "delay"]).agg(agg_cols).reset_index()
    df_summary.to_csv(OUT_SUMMARY_CSV, index=False)
    print(f"Saved summary data to: {OUT_SUMMARY_CSV}")
    return df


def main():
    run_sweep()

if __name__ == "__main__":
    main()
