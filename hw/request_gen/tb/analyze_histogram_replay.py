#!/usr/bin/env python3
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path


BIN_RE = re.compile(r"^HIST_BIN (\d+) (\d+)$")
OVERFLOW_RE = re.compile(r"^HIST_OVERFLOW (\d+)$")
TOTAL_RE = re.compile(r"^HIST_TOTAL (\d+)$")
SHIFT_RE = re.compile(r"^HIST_SHIFT (\d+)$")


def parse_output(stdout: str, num_exact_bins: int) -> dict:
    observed = {
        "bin_shift": None,
        "exact_bins": [0] * num_exact_bins,
        "overflow_count": None,
        "total_seen": None,
    }

    for line in stdout.splitlines():
        line = line.strip()
        if not line:
            continue

        match = SHIFT_RE.match(line)
        if match:
            observed["bin_shift"] = int(match.group(1))
            continue

        match = BIN_RE.match(line)
        if match:
            idx = int(match.group(1))
            val = int(match.group(2))
            if idx < num_exact_bins:
                observed["exact_bins"][idx] = val
            continue

        match = OVERFLOW_RE.match(line)
        if match:
            observed["overflow_count"] = int(match.group(1))
            continue

        match = TOTAL_RE.match(line)
        if match:
            observed["total_seen"] = int(match.group(1))
            continue

    return observed


def top_bins(bins: list[int], limit: int = 8) -> list[tuple[int, int]]:
    pairs = [(idx, val) for idx, val in enumerate(bins) if val]
    pairs.sort(key=lambda item: (-item[1], item[0]))
    return pairs[:limit]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--trace", required=True)
    parser.add_argument("--meta", required=True)
    parser.add_argument(
        "--sim-binary",
        default="request_gen/tb/obj_dir/Vtb_histogram_replay",
    )
    args = parser.parse_args()

    meta = json.loads(Path(args.meta).read_text(encoding="ascii"))
    num_exact_bins = int(meta["num_exact_bins"])
    bin_shift = int(meta["bin_shift"])
    sim_binary = Path(args.sim_binary)

    if not sim_binary.exists():
        subprocess.run(
            ["make", "-C", "request_gen/tb", "obj_dir/Vtb_histogram_replay"],
            check=True,
        )

    sim_cmd = [
        str(sim_binary),
        f"+TRACE_FILE={Path(args.trace).resolve()}",
        f"+BIN_SHIFT={bin_shift}",
    ]
    proc = subprocess.run(sim_cmd, check=True, capture_output=True, text=True)
    observed = parse_output(proc.stdout, num_exact_bins=num_exact_bins)

    expected_bins = list(meta["exact_bins"])
    expected_overflow = int(meta["overflow_count"])
    expected_total = int(meta["total_seen"])

    mismatches: list[str] = []
    if observed["bin_shift"] != bin_shift:
        mismatches.append(f"bin_shift got={observed['bin_shift']} exp={bin_shift}")

    for idx, (obs, exp) in enumerate(zip(observed["exact_bins"], expected_bins)):
        if obs != exp:
            mismatches.append(f"bin[{idx}] got={obs} exp={exp}")

    if observed["overflow_count"] != expected_overflow:
        mismatches.append(
            f"overflow_count got={observed['overflow_count']} exp={expected_overflow}"
        )

    if observed["total_seen"] != expected_total:
        mismatches.append(
            f"total_seen got={observed['total_seen']} exp={expected_total}"
        )

    print(f"bin_shift={bin_shift}")
    print(f"total_seen={observed['total_seen']} expected={expected_total}")
    print(f"overflow_count={observed['overflow_count']} expected={expected_overflow}")
    print(f"top_observed_bins={top_bins(observed['exact_bins'])}")
    print(f"top_expected_bins={top_bins(expected_bins)}")

    if mismatches:
        print("mismatches:")
        for mismatch in mismatches[:20]:
            print(f"  {mismatch}")
        print(proc.stdout)
        sys.exit(1)

    print("histogram replay matches expected output")


if __name__ == "__main__":
    main()
