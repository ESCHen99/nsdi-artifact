#!/usr/bin/env python3
"""Plot get/set sweep results.

Usage:
  python3 get-set-sweep/get-set-plot.py
  python3 get-set-sweep/get-set-plot.py --csv PATH
  python3 get-set-sweep/get-set-plot.py --csv PATH --output-dir PATH
"""
import argparse
import os
import sys

import matplotlib
import pandas as pd

matplotlib.use("Agg")
import matplotlib.pyplot as plt


SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_OUTPUT_DIR = os.path.join(SCRIPT_DIR, "data")
DEFAULT_CSV = os.path.join(DEFAULT_OUTPUT_DIR, "manual_results.csv")
PLOT_MAX_KOPS = 1400.0
USER_ZERO = "gd0_glar0_glaw0_pb0_pp0"
USER_PARTIAL = "gd0_glar1_glaw1_pb0_pp0"
USER_ALL = "gd1_glar1_glaw1_pb1_pp1"
PAPER_FIGSIZE = (3.3, 1.65)

# Every plotted series gets its own color; colors encode neither user nor period.
PALETTE = list(plt.get_cmap("tab20").colors) + list(plt.get_cmap("tab20b").colors)


def series_color(idx: int):
    """Distinct color for the idx-th plotted series (cycles if exhausted)."""
    return PALETTE[idx % len(PALETTE)]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Plot get/set sweep results.")
    parser.add_argument("--csv", default=DEFAULT_CSV, help="Raw results CSV to plot.")
    parser.add_argument(
        "--output-dir",
        default=DEFAULT_OUTPUT_DIR,
        help="Directory for generated plots (default: get-set-sweep/data).",
    )
    return parser.parse_args()


def load_results(csv_path: str) -> pd.DataFrame:
    """Load and validate one raw get/set sweep results file."""
    if not os.path.exists(csv_path):
        raise FileNotFoundError(csv_path)

    df = pd.read_csv(csv_path)
    required = {"user", "period_us", "offered_kops"}
    missing = sorted(required - set(df.columns))
    if missing:
        raise ValueError(f"Missing required columns: {', '.join(missing)}")
    if df.empty or not df["user"].nunique():
        raise ValueError("No rows to plot.")
    return df


def value_label(df: pd.DataFrame, column: str, default: str = "unknown") -> str:
    """Format a metadata column for a plot title."""
    if column not in df.columns:
        return default
    values = df[column].dropna().unique()
    if len(values) != 1:
        return "mixed"
    value = values[0]
    if isinstance(value, bool):
        return str(value)
    if isinstance(value, float):
        return f"{value:g}"
    return str(value)


def plot_context(df: pd.DataFrame) -> str:
    return (
        f"Alpha={value_label(df, 'alpha')}, "
        f"WrRatio={value_label(df, 'wr_ratio')}, "
        f"CTLB={value_label(df, 'enable_cam')}"
    )


def p99_summary(sub: pd.DataFrame, metric: str) -> pd.DataFrame:
    """Compute median latency per offered load, through the plotted range."""
    if metric not in sub.columns:
        return pd.DataFrame(columns=["offered_kops", metric])
    summary = sub.groupby("offered_kops", as_index=False)[metric].median()
    return summary[summary["offered_kops"] <= PLOT_MAX_KOPS].sort_values("offered_kops")


def plot_p99_split(
    df: pd.DataFrame,
    users: list[str],
    periods: list[int],
    metric: str,
    output_path: str,
    ylabel: str,
    context: str,
) -> None:
    """Plot one p99 metric in one panel per user."""
    fig, axes = plt.subplots(1, len(users), figsize=(16, 5), sharey=False)
    if len(users) == 1:
        axes = [axes]

    y_vals = []
    for u_idx, u_tag in enumerate(users):
        ax = axes[u_idx]
        u_df = df[df["user"] == u_tag]
        for p_idx, period_us in enumerate(periods):
            summary = p99_summary(u_df[u_df["period_us"] == period_us], metric)
            label = "Base (No Sampling)" if period_us == 0 else f"Period = {period_us} us"
            ax.plot(
                summary["offered_kops"],
                summary[metric],
                linestyle="dotted" if period_us == 0 else "-",
                label=label,
                color=series_color(u_idx * len(periods) + p_idx),
                marker="o",
                linewidth=1.8,
            )
            y_vals.extend(summary[metric].tolist())

        ax.set_title(f"User {u_tag}", fontsize=11, fontweight="bold")
        ax.set_xlabel("Offered Load (kOPS)", fontsize=10)
        ax.set_ylabel(ylabel, fontsize=10)
        ax.grid(True, linestyle="dotted", alpha=0.5)
        ax.legend(loc="upper left", fontsize=9)

    if y_vals:
        y_hi = max(y_vals) * 1.05
        for ax in axes:
            ax.set_ylim(0.0, y_hi)

    plt.suptitle(f"Manual Sweep: {ylabel}, {context}", fontsize=12, fontweight="bold")
    plt.tight_layout()
    plt.savefig(output_path, dpi=200)
    plt.close(fig)
    print(f"Saved split plot to: {output_path}")


def plot_p99_combined(
    df: pd.DataFrame,
    users: list[str],
    periods: list[int],
    metric: str,
    output_path: str,
    ylabel: str,
    context: str,
) -> None:
    """Plot one p99 metric for all users and periods on one axes."""
    fig, ax = plt.subplots(figsize=(16, 6))
    for u_idx, u_tag in enumerate(users):
        u_df = df[df["user"] == u_tag]
        for p_idx, period_us in enumerate(periods):
            sub = u_df[u_df["period_us"] == period_us]
            if sub.empty:
                continue
            summary = p99_summary(sub, metric)
            ax.plot(
                summary["offered_kops"],
                summary[metric],
                label=f"{u_tag} (Period = {'Base' if period_us == 0 else f'{period_us} us'})",
                color=series_color(u_idx * len(periods) + p_idx),
                marker="o",
                linestyle="dotted" if period_us == 0 else "-",
                markersize=5.5,
                linewidth=1.9,
            )

    ax.set_title(
        f"Per-op User Flags: {ylabel} across Sampling Periods ({context})",
        fontsize=11,
        fontweight="bold",
        pad=10,
    )
    ax.set_xlabel("Offered Load (kOPS)", fontsize=10, fontweight="bold")
    ax.set_ylabel(ylabel, fontsize=10, fontweight="bold")
    ax.grid(True, linestyle="dotted", alpha=0.45)
    ax.legend(loc="upper left", framealpha=0.92, fontsize=9)
    plt.tight_layout()
    plt.savefig(output_path, dpi=200)
    plt.close(fig)
    print(f"Saved combined plot to: {output_path}")


def plot_both_p99_split(
    df: pd.DataFrame,
    users: list[str],
    periods: list[int],
    output_path: str,
    context: str,
) -> None:
    """Plot GET and PUT p99 together in one panel per user."""
    metrics = [("get_p99_us", "GET", "o"), ("put_p99_us", "PUT", "s")]
    fig, axes = plt.subplots(1, len(users), figsize=(16, 5), sharey=False)
    if len(users) == 1:
        axes = [axes]

    for u_idx, u_tag in enumerate(users):
        ax = axes[u_idx]
        u_df = df[df["user"] == u_tag]
        for p_idx, period_us in enumerate(periods):
            sub = u_df[u_df["period_us"] == period_us]
            for metric, metric_label, marker in metrics:
                if metric not in sub.columns:
                    continue
                summary = p99_summary(sub, metric)
                period_label = "Base" if period_us == 0 else f"{period_us} us"
                ax.plot(
                    summary["offered_kops"],
                    summary[metric],
                    label=f"{metric_label} ({period_label})",
                    color=series_color(u_idx * len(periods) + p_idx),
                    marker=marker,
                    linestyle="dotted" if period_us == 0 else "-",
                    linewidth=1.8,
                )
        ax.set_title(f"User {u_tag}", fontsize=11, fontweight="bold")
        ax.set_xlabel("Offered Load (kOPS)", fontsize=10)
        ax.set_ylabel("p99 Latency (us)", fontsize=10)
        ax.grid(True, linestyle="dotted", alpha=0.5)
        ax.legend(loc="upper left", fontsize=8)

    plt.suptitle(
        f"Manual Sweep: GET and PUT p99, {context}",
        fontsize=12,
        fontweight="bold",
    )
    plt.tight_layout()
    plt.savefig(output_path, dpi=200)
    plt.close(fig)
    print(f"Saved split plot to: {output_path}")


def plot_both_p99_combined(
    df: pd.DataFrame,
    users: list[str],
    periods: list[int],
    output_path: str,
    context: str,
) -> None:
    """Plot GET and PUT p99 for all users and periods on one axes."""
    metrics = [("get_p99_us", "GET", "o"), ("put_p99_us", "PUT", "s")]
    fig, ax = plt.subplots(figsize=(16, 6))
    for u_idx, u_tag in enumerate(users):
        u_df = df[df["user"] == u_tag]
        for p_idx, period_us in enumerate(periods):
            sub = u_df[u_df["period_us"] == period_us]
            if sub.empty:
                continue
            for metric, metric_label, marker in metrics:
                if metric not in sub.columns:
                    continue
                summary = p99_summary(sub, metric)
                period_label = "Base" if period_us == 0 else f"{period_us} us"
                ax.plot(
                    summary["offered_kops"],
                    summary[metric],
                    label=f"{u_tag} {metric_label} ({period_label})",
                    color=series_color(u_idx * len(periods) + p_idx),
                    marker=marker,
                    linestyle="dotted" if period_us == 0 else "-",
                    markersize=5.5,
                    linewidth=1.9,
                )

    ax.set_title(
        f"Per-op User Flags: GET and PUT p99 ({context})",
        fontsize=11,
        fontweight="bold",
        pad=10,
    )
    ax.set_xlabel("Offered Load (kOPS)", fontsize=10, fontweight="bold")
    ax.set_ylabel("p99 Latency (us)", fontsize=10, fontweight="bold")
    ax.grid(True, linestyle="dotted", alpha=0.45)
    ax.legend(loc="upper left", framealpha=0.92, fontsize=8)
    plt.tight_layout()
    plt.savefig(output_path, dpi=200)
    plt.close(fig)
    print(f"Saved combined plot to: {output_path}")


def plot_average(
    df: pd.DataFrame,
    users: list[str],
    periods: list[int],
    output_path: str,
    context: str,
) -> None:
    """Plot GET average latency in the same per-user layout as the split plots."""
    if "get_avg_us" not in df.columns:
        print("Skipping avg plot: no get_avg_us column.")
        return

    fig, axes = plt.subplots(1, len(users), figsize=(16, 5), sharey=False)
    if len(users) == 1:
        axes = [axes]

    for u_idx, u_tag in enumerate(users):
        ax = axes[u_idx]
        u_df = df[df["user"] == u_tag]
        for p_idx, period_us in enumerate(periods):
            sub = u_df[u_df["period_us"] == period_us]
            summary = sub.groupby("offered_kops", as_index=False)["get_avg_us"].median()
            summary = summary[summary["offered_kops"] <= PLOT_MAX_KOPS].sort_values("offered_kops")

            label = "Base (No Sampling)" if period_us == 0 else f"Period = {period_us} us"
            ax.plot(
                summary["offered_kops"],
                summary["get_avg_us"],
                linestyle="dotted" if period_us == 0 else "-",
                label=label,
                color=series_color(u_idx * len(periods) + p_idx),
                marker="o",
                linewidth=1.8,
            )

        ax.set_title(f"User {u_tag}", fontsize=11, fontweight="bold")
        ax.set_xlabel("Offered Load (kOPS)", fontsize=10)
        ax.set_ylabel("GET avg Latency (μs)", fontsize=10)
        ax.grid(True, linestyle="dotted", alpha=0.5)
        ax.legend(loc="upper left", fontsize=9)

    plt.suptitle(f"Manual Sweep AVG: {context}", fontsize=12, fontweight="bold")
    plt.tight_layout()
    plt.savefig(output_path, dpi=200)
    plt.close(fig)
    print(f"Saved avg plot to: {output_path}")


def plot_user_comparison(
    series: list[tuple[str, pd.DataFrame, str, int, str, object]],
    output_base: str,
) -> None:
    """Plot selected GET p99 series and save matching PNG/PDF paper figures."""
    paper_rc = {
        "font.family": "serif",
        "font.serif": ["Times New Roman", "Times", "DejaVu Serif"],
        "font.size": 9,
        "legend.fontsize": 7,
        "axes.labelsize": 9,
        "xtick.labelsize": 8,
        "ytick.labelsize": 8,
        "axes.linewidth": 0.8,
        "grid.alpha": 0.3,
        "grid.linewidth": 0.4,
        "pdf.fonttype": 42,
        "ps.fonttype": 42,
        "savefig.dpi": 300,
        "savefig.bbox": None,
        "savefig.pad_inches": 0.02,
    }

    with plt.rc_context(paper_rc):
        fig, axis = plt.subplots(figsize=PAPER_FIGSIZE)
        for label, df, user, period_us, linestyle, color in series:
            subset = df[(df["user"] == user) & (df["period_us"] == period_us)]
            summary = p99_summary(subset, "get_p99_us")
            if summary.empty:
                period_label = "Base" if period_us == 0 else f"Period={period_us}us"
                raise ValueError(f"Missing {user}:{period_label} data")
            axis.plot(
                summary["offered_kops"],
                summary["get_p99_us"],
                color=color,
                linestyle=linestyle,
                marker="o",
                markersize=3.5,
                linewidth=1.4,
                label=label,
            )

        axis.set_xlabel("Offered load (kOPS)")
        axis.set_ylabel(r"Latency ($\mu$s)")
        axis.set_ylim(0, 64)
        axis.grid(True)
        axis.legend(
            frameon=False,
            handlelength=1.6,
            borderpad=0.2,
            labelspacing=0.25,
            fontsize=7,
        )
        fig.subplots_adjust(left=0.25, right=0.98, bottom=0.24, top=0.98)
        png_path = f"{output_base}.png"
        pdf_path = f"{output_base}.pdf"
        fig.savefig(png_path, dpi=300, bbox_inches="tight", pad_inches=0.02)
        fig.savefig(pdf_path, dpi=300, bbox_inches="tight", pad_inches=0.02)
        plt.close(fig)

    print(f"Saved user comparison plot to: {png_path}")
    print(f"Saved user comparison plot to: {pdf_path}")


def plot_requested_comparisons(
    primary_df: pd.DataFrame,
    data_50_50_df: pd.DataFrame,
    output_dir: str,
) -> None:
    """Write the two focused comparisons requested for the get/set sweep."""
    primary_series = [
        ("full-bypass", primary_df, USER_ZERO, 0, ":", series_color(6)),
        (
            "full-cache",
            primary_df,
            USER_ALL,
            0,
            ":",
            series_color(4),
        ),
        (
            "TCC",
            primary_df,
            USER_PARTIAL,
            5000,
            "-",
            series_color(0),
        ),
    ]
    plot_user_comparison(
        primary_series,
        os.path.join(output_dir, "manual_user_comparison_p99"),
    )

    replacement_series = [
        (
            "cache-lock",
            data_50_50_df,
            USER_PARTIAL,
            0,
            ":",
            series_color(2),
        ),
        (
            "full-cache",
            primary_df,
            USER_ALL,
            0,
            ":",
            series_color(4),
        ),
        (
            "TCC",
            primary_df,
            USER_PARTIAL,
            5000,
            "-",
            series_color(0),
        ),
    ]
    plot_user_comparison(
        replacement_series,
        os.path.join(output_dir, "manual_user_comparison_p99_50_50_replaced"),
    )


def main() -> None:
    args = parse_args()
    try:
        df = load_results(args.csv)
    except (FileNotFoundError, ValueError) as error:
        print(f"Error: {error}", file=sys.stderr)
        sys.exit(1)

    output_dir = os.path.abspath(args.output_dir)
    os.makedirs(output_dir, exist_ok=True)
    data_50_50_csv = os.path.join(SCRIPT_DIR, "data_50_50", "manual_results.csv")
    try:
        data_50_50_df = load_results(data_50_50_csv)
    except (FileNotFoundError, ValueError) as error:
        print(f"Error loading 50/50 comparison data: {error}", file=sys.stderr)
        sys.exit(1)

    users = sorted(df["user"].unique())
    periods = sorted(df["period_us"].unique())
    context = plot_context(df)
    print(f"Loaded {len(df)} rows from {args.csv}")

    plot_p99_split(
        df,
        users,
        periods,
        "get_p99_us",
        os.path.join(output_dir, "manual_plot.png"),
        "GET p99 Latency (us)",
        context,
    )
    plot_p99_combined(
        df,
        users,
        periods,
        "get_p99_us",
        os.path.join(output_dir, "manual_combined_plot.png"),
        "GET p99 Latency (us)",
        context,
    )
    plot_p99_split(
        df,
        users,
        periods,
        "put_p99_us",
        os.path.join(output_dir, "manual_put_plot.png"),
        "PUT p99 Latency (us)",
        context,
    )
    plot_p99_combined(
        df,
        users,
        periods,
        "put_p99_us",
        os.path.join(output_dir, "manual_put_combined_plot.png"),
        "PUT p99 Latency (us)",
        context,
    )
    plot_both_p99_split(
        df,
        users,
        periods,
        os.path.join(output_dir, "manual_get_put_p99_plot.png"),
        context,
    )
    plot_both_p99_combined(
        df,
        users,
        periods,
        os.path.join(output_dir, "manual_get_put_p99_combined_plot.png"),
        context,
    )
    plot_average(
        df,
        users,
        periods,
        os.path.join(output_dir, "manual_avg_plot.png"),
        context,
    )
    plot_requested_comparisons(df, data_50_50_df, output_dir)


if __name__ == "__main__":
    main()
