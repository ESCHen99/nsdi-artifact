#!/usr/bin/env python3
import argparse
import os
import re
import sys

import matplotlib

matplotlib.use("Agg")
from matplotlib import pyplot as plt
import numpy as np

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
HEADER = re.compile(r"# timeline (.+)")
ROW = re.compile(r"epoch: (\d+) count: (\d+)(?: ts_ms: ([\d.]+))?")
PAPER_FIGSIZE = (3.3, 1.65)
PAPER_DPI = 300
DEFAULT_ZOOM_START_MS = 15000.0
DEFAULT_ZOOM_END_MS = 18000.0


PAPER_RC = {
    "font.family": "serif",
    "font.serif": ["Times New Roman", "Times", "DejaVu Serif"],
    "font.size": 9,
    "axes.labelsize": 9,
    "axes.titlesize": 9,
    "xtick.labelsize": 8,
    "ytick.labelsize": 8,
    "legend.fontsize": 7,
    "axes.linewidth": 0.8,
    "grid.alpha": 0.3,
    "grid.linewidth": 0.4,
    "pdf.fonttype": 42,
    "ps.fonttype": 42,
    "savefig.dpi": PAPER_DPI,
    "savefig.bbox": None,
    "savefig.pad_inches": 0.02,
}


def load_timeline(path):
    """Return completion counts, timestamps in ms, and timeline metadata."""
    meta = {}
    interval_ms = 5.0
    counts, times = [], []
    with open(path) as timeline_file:
        for line in timeline_file:
            header = HEADER.match(line)
            if header:
                for field in header[1].split():
                    key, separator, value = field.partition("=")
                    if separator:
                        meta[key] = value
                interval_ms = int(meta.get("interval_us", 5000)) / 1000.0
                continue
            row = ROW.match(line)
            if row:
                counts.append(int(row[2]))
                times.append(
                    float(row[3])
                    if row[3]
                    else (int(row[1]) + 1) * interval_ms
                )
    return np.array(counts), np.array(times), meta


def offset_changes(meta):
    """Return timeline locations and offsets for each runtime key shift."""
    run_ms, steps = meta.get("run_ms"), int(meta.get("num_offset_steps", 0))
    if not run_ms or steps < 2:
        return []
    interval_ms = float(run_ms) / steps
    offset_step = int(meta.get("offset_step", 0))
    return [(k * interval_ms, k * offset_step) for k in range(1, steps)]


def throughput_kops(counts, times):
    """Convert interval counts into throughput using the actual sample gaps."""
    previous_times = np.concatenate(([0.0], times[:-1]))
    interval_ms = times - previous_times
    return np.divide(
        counts,
        interval_ms,
        out=np.full(counts.shape, np.nan, dtype=float),
        where=interval_ms > 0,
    )


def save_paper_figure(fig, save_file):
    """Save matching PNG and PDF canvases for paper figures."""
    pdf_file = os.path.splitext(save_file)[0] + ".pdf"
    fig.savefig(save_file, dpi=PAPER_DPI, bbox_inches=None)
    fig.savefig(pdf_file, dpi=PAPER_DPI, bbox_inches=None)
    return pdf_file


def load_series(csv_dir):
    """Load all available timeline series and convert counts to KOPS."""
    csv_dir = csv_dir or os.path.join(SCRIPT_DIR, "data")
    series = [
        ("log_pol.txt", "Dyn. CTLB", {"linestyle": "-"}),
        ("log.txt", "Static CTLB", {"linestyle": "-"}),
        ("log_base.txt", "full-bypass", {}),
    ]

    data = []
    for filename, label, style in series:
        path = os.path.join(csv_dir, filename)
        if not os.path.exists(path):
            print(f"Warning: {path} not found")
            continue
        counts, times, meta = load_timeline(path)
        rates = throughput_kops(counts, times)
        if counts.size:
            print(
                f"{path}: {counts.size} samples, "
                f"t=[{times[0]:.1f}..{times[-1]:.1f}] ms, "
                f"mean {np.nanmean(rates):.1f} KOPS"
            )
        else:
            print(f"{path}: empty")
        data.append((label, style, rates, times, meta))
    return data


def plot_series(data, output_png, xlim=None, xticks=None):
    """Render timeline series using the shared paper figure style."""
    if not data:
        print("No timeline data found to plot.")
        return

    with plt.rc_context(PAPER_RC):
        fig, ax = plt.subplots(figsize=PAPER_FIGSIZE)
        drew_steps = False
        drift_label_added = False
        for label, style, rates, times, meta in data:
            plot_times = times / 1000.0
            if xlim is not None:
                visible = (plot_times >= xlim[0]) & (plot_times <= xlim[1])
                plot_times = plot_times[visible]
                plot_rates = rates[visible]
            else:
                plot_rates = rates
            if plot_times.size:
                ax.plot(plot_times, plot_rates, label=label, linewidth=1.0, **style)

            # The offset schedule is shared across runs, so draw it once.
            if not drew_steps and "num_offset_steps" in meta:
                drew_steps = True
                for index, (time_ms, key_offset) in enumerate(offset_changes(meta)):
                    time_s = time_ms / 1000.0
                    if xlim is not None and not xlim[0] <= time_s <= xlim[1]:
                        continue
                    ax.axvline(
                        time_s,
                        color="0.55",
                        linestyle="--",
                        linewidth=0.8,
                        label="Hot set drift" if not drift_label_added else None,
                    )
                    drift_label_added = True
                    ax.text(
                        time_s + 0.003,
                        0.99,
                        f"{key_offset}",
                        transform=ax.get_xaxis_transform(),
                        rotation=90,
                        ha="left",
                        va="top",
                        fontsize=7,
                        color="0.4",
                    )

        ax.set_xlabel("Time (s)")
        ax.set_ylabel("Throughput (KOPS)", fontsize=8)
        if xlim is not None:
            ax.set_xlim(*xlim)
        if xticks is not None:
            ax.set_xticks(xticks)
        ax.grid(True, linestyle=":")
        handles, labels = ax.get_legend_handles_labels()
        fig.legend(
            handles,
            labels,
            frameon=False,
            handlelength=1.2,
            borderpad=0.2,
            labelspacing=0.25,
            ncol=4,
            columnspacing=0.5,
            loc="upper center",
            bbox_to_anchor=(0.5, 0.99),
        )
        fig.subplots_adjust(left=0.21, right=0.98, bottom=0.27, top=0.78)
        os.makedirs(os.path.dirname(os.path.abspath(output_png)), exist_ok=True)
        pdf_file = save_paper_figure(fig, output_png)
        plt.close(fig)
    print(f"Saved timeline plot to: {output_png}")
    print(f"Saved timeline plot to: {pdf_file}")


def plot_timeline(csv_dir=None, output_png=None):
    """Plot the complete baseline, policy, and policy-exit timelines."""
    csv_dir = csv_dir or os.path.join(SCRIPT_DIR, "data")
    output_png = output_png or os.path.join(csv_dir, "timeline.png")
    plot_series(load_series(csv_dir), output_png)


def plot_timeline_zoom(
    csv_dir=None,
    output_png=None,
    start_ms=DEFAULT_ZOOM_START_MS,
    end_ms=DEFAULT_ZOOM_END_MS,
):
    """Plot a focused paper-style view of a configurable millisecond window."""
    if end_ms <= start_ms:
        raise ValueError("Zoom end time must be greater than zoom start time.")
    csv_dir = csv_dir or os.path.join(SCRIPT_DIR, "data")
    output_png = output_png or os.path.join(
        csv_dir, f"timeline_zoom_{start_ms:g}_{end_ms:g}ms.png"
    )
    start_s = start_ms / 1000.0
    end_s = end_ms / 1000.0
    plot_series(
        load_series(csv_dir),
        output_png,
        xlim=(start_s, end_s),
        xticks=np.linspace(start_s, end_s, 4),
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Plot timeline throughput data.")
    parser.add_argument("csv_dir", nargs="?", help="Directory containing timeline logs.")
    parser.add_argument("output_png", nargs="?", help="Output path for the full timeline plot.")
    parser.add_argument("--zoom-start-ms", type=float, default=DEFAULT_ZOOM_START_MS)
    parser.add_argument("--zoom-end-ms", type=float, default=DEFAULT_ZOOM_END_MS)
    args = parser.parse_args()

    csv_dir = args.csv_dir
    output_png = args.output_png
    plot_timeline(csv_dir, output_png)
    output_dir = os.path.dirname(output_png) if output_png else os.path.join(SCRIPT_DIR, "data")
    zoom_name = f"timeline_zoom_{args.zoom_start_ms:g}_{args.zoom_end_ms:g}ms.png"
    plot_timeline_zoom(
        csv_dir,
        os.path.join(output_dir, zoom_name),
        args.zoom_start_ms,
        args.zoom_end_ms,
    )
