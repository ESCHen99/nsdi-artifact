#!/usr/bin/env python3
import argparse
import json
import random
from pathlib import Path


def build_trace(seed: int) -> list[int]:
    rng = random.Random(seed)
    trace: list[int] = []

    def add_cluster(center: int, spread: int, count: int) -> None:
        for _ in range(count):
            trace.append(max(0, center + rng.randint(-spread, spread)))

    add_cluster(center=41, spread=4, count=180)
    add_cluster(center=100, spread=8, count=140)
    add_cluster(center=400, spread=24, count=120)
    add_cluster(center=1200, spread=80, count=32)
    return trace


def expected_histogram(trace: list[int], num_exact_bins: int, bin_shift: int) -> tuple[list[int], int, int]:
    exact_bins = [0] * num_exact_bins
    overflow_count = 0

    for latency in trace:
        scaled = latency >> bin_shift
        if scaled < num_exact_bins:
            exact_bins[scaled] += 1
        else:
            overflow_count += 1

    return exact_bins, overflow_count, len(trace)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--trace-out", default="histogram_trace.txt")
    parser.add_argument("--meta-out", default="histogram_trace_meta.json")
    parser.add_argument("--seed", type=int, default=7)
    parser.add_argument("--bin-shift", type=int, default=3)
    parser.add_argument("--num-exact-bins", type=int, default=64)
    args = parser.parse_args()

    trace = build_trace(args.seed)
    exact_bins, overflow_count, total_seen = expected_histogram(
        trace=trace,
        num_exact_bins=args.num_exact_bins,
        bin_shift=args.bin_shift,
    )

    trace_path = Path(args.trace_out)
    meta_path = Path(args.meta_out)
    trace_path.parent.mkdir(parents=True, exist_ok=True)
    meta_path.parent.mkdir(parents=True, exist_ok=True)

    with trace_path.open("w", encoding="ascii") as fh:
        for latency in trace:
            fh.write(f"{latency:016x}\n")

    meta = {
        "seed": args.seed,
        "bin_shift": args.bin_shift,
        "num_exact_bins": args.num_exact_bins,
        "total_seen": total_seen,
        "overflow_count": overflow_count,
        "exact_bins": exact_bins,
    }
    meta_path.write_text(json.dumps(meta, indent=2), encoding="ascii")

    print(f"wrote trace: {trace_path}")
    print(f"wrote meta : {meta_path}")
    print(f"total_seen={total_seen} overflow_count={overflow_count}")


if __name__ == "__main__":
    main()
