#!/usr/bin/env python3
"""Alpha/CAM sweep benchmark runner.

Easily editable configuration at the top:
  - Users: 0 (Bypass) vs 1 (Cache)
  - Dynamic policy disabled (period 0)
  - Baselines: cleared CAM across every user and alpha
  - CAM sweep: selected user across every alpha and K in [1, 2, 4, 8, 16, 32, 64]

Usage:
  python3 alpha-sweep/alpha-sweep.py           # run the complete sweep
  python3 alpha-sweep/alpha-sweep.py --key-range 8192
  python3 alpha-sweep/alpha-sweep.py --dry-run # print commands without running
"""
import time
import subprocess
import os
import sys
import pandas as pd

# ==============================================================================
# 1. USER CONFIGURATION (Edit directly here)
# ==============================================================================
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR = os.path.dirname(SCRIPT_DIR)

BINARY = os.path.join(ROOT_DIR, "e2e_policy")
ALPHAS = [0.0, 0.5, 0.99, 1.5, 1.75, 2.0, 2.25, 2.5]
KEY_RANGE = 1048576       # 1M keys (override with --key-range)
WR_RATIO = 13             # 13 = 95/5 GET/PUT, 128 = 50/50
RUN_MS = 250               # Duration in ms per point
REPEATS = 1               # Number of runs per point
ENABLE_CAM = True         # Controls dynamic CAM updates inside e2e_policy
PROGRAM_CAM = True        # Include the static CAM phase; --no-cam-program skips it
CAM_MAX_ENTRIES = 64      # Hardware supports at most 64 entries
CAM_ENTRIES = [1, 2, 4, 8, 16, 32, 64]
CAM_VALUE = 0x01          # ARUSER value assigned to matching hot-key reads
CAM_BIN = os.path.join(ROOT_DIR, "cam", "cam")
CAM_GEN_BIN = os.path.join(ROOT_DIR, "cam", "cam_gen")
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

CAM_SWEEP_USER = {'get-lock-aw': 1, 'get-lock-ar': 1,
'get-data': 0,
'put-pointer': 0,
'put-buffer': 0,
}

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

PERIODS_US = [0]  # Dynamic policy disabled; preserve the programmed static CAM.

# Check CLI flags
if "--dry-run" in sys.argv or "-n" in sys.argv:
    DRY_RUN = True

for arg_index, arg in enumerate(sys.argv):
    if arg == "--key-range":
        if arg_index + 1 >= len(sys.argv):
            raise ValueError("--key-range requires a positive integer")
        KEY_RANGE = int(sys.argv[arg_index + 1])
        if KEY_RANGE <= 0:
            raise ValueError(f"--key-range must be positive, got {KEY_RANGE}")
    elif arg == "--alphas":
        if arg_index + 1 >= len(sys.argv):
            raise ValueError("--alphas requires a comma-separated list of floats")
        ALPHAS = [float(x.strip()) for x in sys.argv[arg_index + 1].split(",") if x.strip()]
        if not ALPHAS:
            raise ValueError("--alphas list cannot be empty")


def key_range_label(key_range: int) -> str:
    """Return a compact directory label without changing the actual key range."""
    if key_range % (1024 * 1024) == 0:
        return f"{key_range // (1024 * 1024)}M"
    if key_range % 1024 == 0:
        return f"{key_range // 1024}K"
    return str(key_range)

for arg in sys.argv:
    if arg == "--cam":
        PROGRAM_CAM = True
    elif arg == "--no-cam-program":
        PROGRAM_CAM = False

# Offered load model: one request per (delay+1) FPGA ticks @ 400 MHz (2.5 ns tick),
# so offered_kops = 400000 / (delay + 1). Inverse: delay = 400000/kops - 1.
MAX_OFFERED_KOPS = 400000.0

def get_delay(kops: float) -> int:
    """Closest integer delay for a target offered load in kOPS."""
    return max(0, round(MAX_OFFERED_KOPS / kops - 1.0))

# Uniform KOPS targets: uniform_kops(lo, hi, n) gives n integer points lo..hi inclusive.
def uniform_kops(lo: float, hi: float, n: int) -> list[int]:
    """N evenly spaced integer KOPS targets from lo to hi inclusive (0 excluded by caller)."""
    if n <= 1:
        return [round(lo)]
    return [round(lo + i * (hi - lo) / (n - 1)) for i in range(n)]

# Target offered load in kOPS, keyed by alpha. The middle interval is denser
# around the observed latency knee for each workload skew.
TARGET_KOPS = {
    "0": list(dict.fromkeys([
        *uniform_kops(16, 100, 5),
        *uniform_kops(100, 600, 16)
    ])),
    "0.5": list(dict.fromkeys([
        *uniform_kops(16, 100, 5),
        *uniform_kops(100, 600, 16)
    ])),
    "0.99": list(dict.fromkeys([
        *uniform_kops(16, 200, 5),
        *uniform_kops(200, 700, 16)
    ])),
    "1.5": list(dict.fromkeys([
        *uniform_kops(16, 600, 5),
        *uniform_kops(600, 1050, 11),
        *uniform_kops(1050, 1200, 5),
    ])),
     "1.75": list(dict.fromkeys([
        *uniform_kops(16, 600, 5),
        *uniform_kops(600, 1050, 11),
        *uniform_kops(1050, 1200, 5),
    ])),
    "2": list(dict.fromkeys([
        *uniform_kops(16, 700, 5),
        *uniform_kops(700, 1100, 11),
        *uniform_kops(1100, 1400, 5),
    ])),
    "2.25": list(dict.fromkeys([
        *uniform_kops(16, 700, 5),
        *uniform_kops(700, 1100, 11),
        *uniform_kops(1100, 1400, 5),
    ])),
    "2.5": list(dict.fromkeys([
        *uniform_kops(16, 700, 5),
        *uniform_kops(700, 1100, 11),
        *uniform_kops(1100, 1400, 5),
    ])),
}
DELAYS = {
    alpha_key: list(dict.fromkeys(
        get_delay(kops) for kops in reversed(target_kops)
    ))
    for alpha_key, target_kops in TARGET_KOPS.items()
}

missing_alpha_grids = [f"{alpha:g}" for alpha in ALPHAS if f"{alpha:g}" not in DELAYS]
if missing_alpha_grids:
    raise ValueError(f"Missing TARGET_KOPS entries for alpha values: {missing_alpha_grids}")

OUT_DIR = os.path.join(SCRIPT_DIR, key_range_label(KEY_RANGE), "data")
OUT_CSV = os.path.join(OUT_DIR, "alpha_sweep_results.csv")
OUT_SUMMARY_CSV = os.path.join(OUT_DIR, "alpha_sweep_summary.csv")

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

def cam_config_path(alpha: float, cam_entries: int) -> str:
    """Return the generated YAML path for one CAM entry count."""
    return os.path.join(
        OUT_DIR,
        f"cam_top_a{alpha:.2f}_kr{KEY_RANGE}_k{cam_entries}_v{CAM_VALUE}.yaml",
    )


def generate_cam_config(alpha: float, cam_entries: int) -> str:
    """Generate the YAML for a nonzero CAM entry count."""
    if not 1 <= cam_entries <= CAM_MAX_ENTRIES:
        raise ValueError(
            f"CAM entry count must be between 1 and {CAM_MAX_ENTRIES}, got {cam_entries}"
        )

    yaml_path = cam_config_path(alpha, cam_entries)
    gen_cmd = [
        CAM_GEN_BIN,
        "-alpha", str(alpha),
        "-key-range", str(KEY_RANGE),
        "-top-n", str(cam_entries),
        "-offset", "0",
        "-value", hex(CAM_VALUE),
    ]

    if DRY_RUN:
        print(f"[DRY RUN] {' '.join(gen_cmd)} > {yaml_path}")
        return yaml_path

    os.makedirs(OUT_DIR, exist_ok=True)
    proc = subprocess.run(gen_cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(
            f"CAM config generation failed ({' '.join(gen_cmd)}):\n{proc.stderr.strip()}"
        )
    with open(yaml_path, "w", encoding="utf-8") as yaml_file:
        yaml_file.write(proc.stdout)
    print(f"Generated CAM config: {yaml_path}")
    return yaml_path


def run_cam_command(cmd: list[str]) -> None:
    """Run one CAM command and report its full command on failure."""
    if DRY_RUN:
        print(f"[DRY RUN] {' '.join(cmd)}")
        return

    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(f"CAM command failed ({' '.join(cmd)}):\n{proc.stderr.strip()}")


def program_cam(cam_entries: int, yaml_path: str | None) -> None:
    """Start clean, then optionally program a generated CAM configuration."""
    run_cam_command([CAM_BIN, "-clear", "-no-show"])
    if cam_entries == 0:
        return
    if yaml_path is None:
        raise ValueError("A generated YAML path is required for a nonzero CAM size")
    run_cam_command([CAM_BIN, "-config", yaml_path, "-no-show"])


def run_single(sweep_phase: str, alpha: float, user: dict, period_us: int,
               delay: int, rep: int, cam_entries: int,
               yaml_path: str | None) -> dict:
    """Execute a single run of the binary and return parsed results."""
    cmd = [
        "taskset", "-c", "1,2",
        BINARY,
        "-alpha", str(alpha),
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

    if cam_entries > 0:
        cmd.append("-preserve-cam")

    offered_kops = (MAX_OFFERED_KOPS / (float(delay) + 1.0))

    program_cam(cam_entries, yaml_path)

    if DRY_RUN:
        # Print the exact command that would have been executed. The real path below
        # prints it too, but the dry-run return happens first.
        print(f"[DRY RUN | rep {rep}] {' '.join(cmd)}")
        return {
            "sweep_phase": sweep_phase, "alpha": alpha, "user": user_tag(user),
            "period_us": period_us, "delay": delay, "rep": rep,
            "enable_cam": ENABLE_CAM, "cam_entries": cam_entries,
            "cam_config": yaml_path or "", "offered_kops": offered_kops,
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
    res["sweep_phase"] = sweep_phase
    res["alpha"] = alpha
    res["period_us"] = period_us
    res["delay"] = delay
    res["rep"] = rep
    res["enable_cam"] = ENABLE_CAM
    res["cam_entries"] = cam_entries
    res["cam_config"] = yaml_path or ""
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
    if not DRY_RUN and not os.path.exists(BINARY):
        print(f"Error: {BINARY} not found. Run 'make e2e_policy' first.")
        sys.exit(1)
    if not DRY_RUN:
        cam_tools = [CAM_BIN]
        if PROGRAM_CAM:
            cam_tools.append(CAM_GEN_BIN)
        for cam_tool in cam_tools:
            if not os.path.isfile(cam_tool) or not os.access(cam_tool, os.X_OK):
                print(f"Error: required CAM tool is not executable: {cam_tool}")
                sys.exit(1)

    configurations = [
        ("baseline", alpha, user, 0)
        for alpha in ALPHAS
        for user in USERS
    ]
    if PROGRAM_CAM:
        configurations.extend(
            ("cam", alpha, CAM_SWEEP_USER, cam_entries)
            for alpha in ALPHAS
            for cam_entries in CAM_ENTRIES
        )

    configs_per_alpha = len(USERS) + (len(CAM_ENTRIES) if PROGRAM_CAM else 0)
    total_runs = sum(
        configs_per_alpha * len(DELAYS[f"{alpha:g}"]) * len(PERIODS_US) * REPEATS
        for alpha in ALPHAS
    )
    print(f"=== Starting benchmark: {total_runs} total runs ===")
    print(f"  Alphas     : {ALPHAS}")
    print(f"  Key range  : {KEY_RANGE}")
    print(f"  Baselines  : {len(USERS)} users, CAM cleared")
    if PROGRAM_CAM:
        print(f"  CAM sweep  : user={user_tag(CAM_SWEEP_USER)}, entries={CAM_ENTRIES}")
    print(f"  Periods    : {PERIODS_US} us")
    delay_counts = {
        f"{alpha:g}": len(DELAYS[f"{alpha:g}"])
        for alpha in ALPHAS
    }
    print(f"  Delay points by alpha: {delay_counts}")
    print(f"  Duration   : {RUN_MS} ms/run, {REPEATS} repeats\n")

    results = []
    run_count = 0

    for sweep_phase, alpha, user, cam_entries in configurations:
        yaml_path = generate_cam_config(alpha, cam_entries) if cam_entries > 0 else None
        alpha_delays = DELAYS[f"{alpha:g}"]
        print(f"\n=== {sweep_phase.upper()}: alpha={alpha:.2f}, "
              f"user={user_tag(user)}, cam-k={cam_entries}, "
              f"loads={len(alpha_delays)} ===")
        for period_us in PERIODS_US:
            for delay in alpha_delays:
                for rep in range(1, REPEATS + 1):
                    run_count += 1
                    t_start = time.time()
                    res = run_single(
                        sweep_phase, alpha, user, period_us, delay, rep,
                        cam_entries, yaml_path,
                    )
                    t_end = time.time()
                    if res:
                        results.append(res)
                        p_label = "Base" if period_us == 0 else f"{period_us}us"
                        epochs = int(res.get("policy_epochs", 0))
                        print(f"[{run_count:4d}/{total_runs}] phase={sweep_phase:8s} "
                              f"a={alpha:.2f} cam-k={cam_entries:2d} u={user_tag(user)} "
                              f"p={p_label:>6s} d={delay:4d} "
                              f"(~{res['offered_kops']:5.0f} kOPS) | epochs={epochs:3d} | "
                              f"get_p99={res['get_p99_us']:6.2f} us | "
                              f"samples={int(res.get('policy_entries', 0)):7d} "
                              f"(nonzero={int(res.get('policy_nonzero', 0)):7d}) "
                              f"time: {t_end - t_start}")

    if not results:
        print("No results collected.")
        sys.exit(1)

    df = pd.DataFrame(results)

    if DRY_RUN:
        # Nothing was measured: never overwrite the existing result CSVs with
        # synthetic rows. Existing files are re-plotted by main() instead.
        print(f"\n[DRY RUN] Discarded {len(df)} synthetic rows; {OUT_CSV} and {OUT_SUMMARY_CSV} untouched.")
        return df

    # Save to CSV
    os.makedirs(OUT_DIR, exist_ok=True)
    df.to_csv(OUT_CSV, index=False)
    print(f"\nSaved raw data to: {OUT_CSV}")

    # Summary table
    agg_cols = {col: "median" for col in ["offered_kops", "get_p99_us", "put_p99_us", "get_avg_us", "put_avg_us", "get_p99_ns", "put_p99_ns",
                                          "policy_epochs", "policy_entries", "policy_nonzero", "policy_epoch_avg_us"] if col in df.columns}
    df_summary = df.groupby(
        ["sweep_phase", "alpha", "cam_entries", "user", "period_us", "delay"]
    ).agg(agg_cols).reset_index()
    df_summary.to_csv(OUT_SUMMARY_CSV, index=False)
    print(f"Saved summary data to: {OUT_SUMMARY_CSV}")
    return df


def main() -> None:
    run_sweep()


if __name__ == "__main__":
    main()
