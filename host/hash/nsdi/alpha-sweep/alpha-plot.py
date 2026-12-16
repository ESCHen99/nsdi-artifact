#!/usr/bin/env python3
"""Plot alpha/CTLB sweep results.

Usage:
  python3 alpha-sweep/alpha-plot.py
  python3 alpha-sweep/alpha-plot.py --key-range 8192
  python3 alpha-sweep/alpha-plot.py --csv PATH
"""
import argparse
import os
import sys
from collections.abc import Iterator

import matplotlib
import pandas as pd

matplotlib.use("Agg")
import matplotlib.pyplot as plt

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
# The current alpha sweep lives in the literal ``25000000`` experiment
# directory (it is not a power-of-two key-range label such as ``1M``).
DEFAULT_KEY_RANGE = 25000000
# Multi-key experiments use workload-specific directory names.  Keep the
# directory name separate from the short label shown in the plot.
MULTI_EXPERIMENTS = [
    # ("16K", "16K-95-5"),
    # ("128K", "128K-95-5"),
    (" 1M (500MiB)", "1M-95-5"),
    ("25M (10GiB)", "25000000"),
    (" 5M (2.5GiB)", "5000000"),
]


def key_range_label(key_range: int) -> str:
    """Return the sweep directory label for a key range."""
    if key_range % (1024 * 1024) == 0:
        return f"{key_range // (1024 * 1024)}M"
    if key_range % 1024 == 0:
        return f"{key_range // 1024}K"
    return str(key_range)


PALETTE = list(plt.get_cmap("tab20").colors) + list(plt.get_cmap("tab20b").colors)
USER_PALETTE = list(plt.get_cmap("tab10").colors)

USER_ZERO = "gd0_glar0_glaw0_pb0_pp0"
USER_PARTIAL = "gd0_glar1_glaw1_pb0_pp0"
USER_ALL = "gd1_glar1_glaw1_pb1_pp1"
USER_LABELS = {
    USER_ZERO: "0,0,0,0,0",
    USER_PARTIAL: "1,1,0,0,0",
    USER_ALL: "1,1,1,1,1",
}
PAPER_FIGSIZE = (3.3, 1.65)
PAPER_DPI = 300


def series_color(idx: int):
    return PALETTE[idx % len(PALETTE)]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Plot alpha/CTLB sweep results.")
    parser.add_argument("--csv", help="Raw results CSV to plot.")
    parser.add_argument(
        "--key-range", type=int, default=DEFAULT_KEY_RANGE,
        help="Key range whose data/plot directories should be used.",
    )
    parser.add_argument(
        "--alpha", type=float, default=1.5,
        help="Alpha value for the focused KOPS-vs-p99 plot (default: 1.5).",
    )
    parser.add_argument(
        "--slo-p99-us", type=float, default=15.0,
        help="GET p99 SLO for the alpha-vs-throughput plot (default: 15).",
    )
    parser.add_argument(
        "--output-dir",
        help="Directory for generated plots (default: the selected experiment's plot directory).",
    )
    return parser.parse_args()


def load_results(csv_file: str) -> pd.DataFrame:
    """Load and normalize one raw alpha-sweep results file."""
    if not os.path.exists(csv_file):
        raise FileNotFoundError(csv_file)

    df = pd.read_csv(csv_file)
    if "cam_entries" not in df.columns:
        df["cam_entries"] = 0
    if "alpha" not in df.columns:
        df["alpha"] = 1.5
    if "sweep_phase" not in df.columns:
        df["sweep_phase"] = df["cam_entries"].map(
            lambda k: "baseline" if k == 0 else "cam"
        )
    if df.empty or not len(df["user"].unique()):
        raise ValueError("No rows to plot.")
    return df


def wr_ratio_label(df: pd.DataFrame) -> str:
    values = sorted(df["wr_ratio"].unique()) if "wr_ratio" in df.columns else []
    return ",".join(f"{value:g}" for value in values) or "unknown"


def ensure_output_directory(save_file: str) -> None:
    os.makedirs(os.path.dirname(os.path.abspath(save_file)), exist_ok=True)


def save_paper_figure(fig, save_file: str) -> str:
    """Save a paper figure with tight cropping around the rendered content."""
    pdf_file = os.path.splitext(save_file)[0] + ".pdf"
    fig.savefig(save_file, dpi=PAPER_DPI, bbox_inches="tight", pad_inches=0.02)
    fig.savefig(pdf_file, dpi=PAPER_DPI, bbox_inches="tight", pad_inches=0.02)
    return pdf_file


def iter_series(
    df: pd.DataFrame, metric: str, max_kops: float
) -> Iterator[tuple[int, str, int, float, int, pd.DataFrame, int]]:
    """Yield each user/period/alpha/CTLB series and its color index."""
    users = sorted(df["user"].unique())
    periods = sorted(df["period_us"].unique())
    alphas = sorted(df["alpha"].unique())
    cam_values = sorted(df["cam_entries"].unique())

    for user_idx, user in enumerate(users):
        user_df = df[df["user"] == user]
        for period_idx, period_us in enumerate(periods):
            for alpha_idx, alpha in enumerate(alphas):
                for cam_idx, cam_entries in enumerate(cam_values):
                    subset = user_df[
                        (user_df["period_us"] == period_us)
                        & (user_df["alpha"] == alpha)
                        & (user_df["cam_entries"] == cam_entries)
                    ]
                    if subset.empty:
                        continue
                    summary = subset.groupby("offered_kops", as_index=False)[metric].median()
                    summary = summary[summary["offered_kops"] <= max_kops]
                    summary = summary.sort_values("offered_kops")
                    color_idx = (
                        ((user_idx * len(periods) + period_idx) * len(alphas) + alpha_idx)
                        * len(cam_values)
                        + cam_idx
                    )
                    yield user_idx, user, period_us, alpha, cam_entries, summary, color_idx


def style_user_axes(axes, users: list[str], ylabel: str) -> None:
    for user, axis in zip(users, axes):
        # axis.set_title(f"User {user}", fontsize=11, fontweight="bold")
        axis.set_xlabel("Offered Load (kOPS)", fontsize=10)
        axis.set_ylabel(ylabel, fontsize=10)
        axis.grid(True, linestyle="dotted", alpha=0.5)
        axis.legend(loc="upper left", fontsize=9)


def plot_split_p99(df: pd.DataFrame, save_file: str) -> None:
    """Produce the per-user GET p99 plot and save it to save_file."""
    ensure_output_directory(save_file)
    users = sorted(df["user"].unique())
    fig, axes = plt.subplots(1, len(users), figsize=(16, 5), sharey=False)
    axes = [axes] if len(users) == 1 else axes
    y_values = []

    for user_idx, _user, period, alpha, cam_k, summary, color_idx in iter_series(
        df, "get_p99_us", 3000.0
    ):
        period_label = "Base" if period == 0 else f"{period} us"
        axes[user_idx].plot(
            summary["offered_kops"], summary["get_p99_us"],
            linestyle="dotted" if cam_k == 0 else "-",
            label=f"a={alpha:g}, {period_label}, CTLB k={cam_k}",
            color=series_color(color_idx), marker="o", linewidth=1.8,
        )
        y_values.extend(summary["get_p99_us"].tolist())

    if y_values:
        for axis in axes:
            axis.set_ylim(0.0, max(y_values) * 1.05)
    style_user_axes(axes, users, "GET p99 Latency (us)")
    # fig.suptitle(
    #     f"Alpha/CTLB Sweep: WrRatio={wr_ratio_label(df)}, Dynamic Policy Disabled",
    #     fontsize=12, fontweight="bold",
    # )
    fig.tight_layout()
    fig.savefig(save_file, dpi=200)
    plt.close(fig)
    print(f"Saved split p99 plot to: {save_file}")


def plot_combined_p99(df: pd.DataFrame, save_file: str) -> None:
    """Produce the combined GET p99 plot and save it to save_file."""
    ensure_output_directory(save_file)
    fig, axis = plt.subplots(figsize=(16, 6))

    for _user_idx, user, _period, alpha, cam_k, summary, color_idx in iter_series(
        df, "get_p99_us", 1200.0
    ):
        axis.plot(
            summary["offered_kops"], summary["get_p99_us"],
            label=f"{user} (a={alpha:g}, CTLB k={cam_k})",
            color=series_color(color_idx), marker="o",
            linestyle="dotted" if cam_k == 0 else "-",
            markersize=5.5, linewidth=1.9,
        )

    # axis.set_title(
    #     "GET p99 Latency across Alpha, User, and CTLB Entries "
    #     f"(WrRatio={wr_ratio_label(df)})",
    #     fontsize=11, fontweight="bold", pad=10,
    # )
    axis.set_xlabel("Offered Load (kOPS)", fontsize=10, fontweight="bold")
    axis.set_ylabel("GET p99 Latency (us)", fontsize=10, fontweight="bold")
    axis.grid(True, linestyle="dotted", alpha=0.45)
    axis.legend(loc="upper left", framealpha=0.92, fontsize=9)
    fig.tight_layout()
    fig.savefig(save_file, dpi=200)
    plt.close(fig)
    print(f"Saved combined p99 plot to: {save_file}")

def plot_alpha_p99(df: pd.DataFrame, alpha: float, save_file: str) -> None:
    """Plot all CTLB K curves and cleared-CTLB baselines for one alpha."""
    ensure_output_directory(save_file)
    alpha_df = df[df["alpha"] == alpha]
    if alpha_df.empty:
        raise ValueError(f"No rows found for alpha={alpha:g}.")

    fig, axis = plt.subplots(figsize=(12, 7))

    cam_df = alpha_df[alpha_df["cam_entries"] > 0]
    for cam_idx, cam_k in enumerate(sorted(cam_df["cam_entries"].unique())):
        subset = cam_df[cam_df["cam_entries"] == cam_k]
        summary = subset.groupby("offered_kops", as_index=False)["get_p99_us"].median()
        summary = summary.sort_values("offered_kops")
        axis.plot(
            summary["offered_kops"], summary["get_p99_us"],
            color=series_color(cam_idx), linestyle="-", marker="o",
            markersize=5, linewidth=2.0, label=f"CTLB k={cam_k}",
        )

    baseline_df = alpha_df[alpha_df["cam_entries"] == 0]
    baseline_styles = ["--", ":", "-."]
    for baseline_idx, user in enumerate(sorted(baseline_df["user"].unique())):
        subset = baseline_df[baseline_df["user"] == user]
        summary = subset.groupby("offered_kops", as_index=False)["get_p99_us"].median()
        summary = summary.sort_values("offered_kops")
        axis.plot(
            summary["offered_kops"], summary["get_p99_us"],
            color=USER_PALETTE[baseline_idx % len(USER_PALETTE)],
            linestyle=baseline_styles[baseline_idx % len(baseline_styles)],
            marker="o", markersize=5, linewidth=2.0,
            label=f"Baseline: {user}",
        )

    # axis.set_title(
    #     f"GET p99 Latency at Alpha={alpha:g} (WrRatio={wr_ratio_label(alpha_df)})",
    #     fontsize=12, fontweight="bold",
    # )
    axis.set_xlabel("Offered Load (kOPS)", fontsize=10, fontweight="bold")
    axis.set_ylabel("GET p99 Latency (us)", fontsize=10, fontweight="bold")
    axis.grid(True, linestyle="dotted", alpha=0.45)
    axis.legend(loc="upper left", framealpha=0.92, fontsize=9)
    fig.tight_layout()
    fig.savefig(save_file, dpi=200)
    plt.close(fig)
    print(f"Saved alpha-specific p99 plot to: {save_file}")


def slo_throughput(curve: pd.DataFrame, slo_p99_us: float) -> float:
    """Return the highest offered load meeting the p99 SLO, with interpolation."""
    points = (
        curve[["offered_kops", "get_p99_us"]]
        .dropna()
        .sort_values("offered_kops")
        .drop_duplicates("offered_kops")
    )
    if points.empty:
        return float("nan")

    loads = points["offered_kops"].tolist()
    p99_values = points["get_p99_us"].tolist()
    candidates = [
        load for load, p99 in zip(loads, p99_values)
        if p99 <= slo_p99_us
    ]

    for load_a, p99_a, load_b, p99_b in zip(
        loads, p99_values, loads[1:], p99_values[1:]
    ):
        if (p99_a - slo_p99_us) * (p99_b - slo_p99_us) < 0:
            crossing = load_a + (
                (slo_p99_us - p99_a) * (load_b - load_a) / (p99_b - p99_a)
            )
            candidates.append(crossing)

    return max(candidates) if candidates else float("nan")


def plot_user_p99_comparison(
    df: pd.DataFrame,
    alpha: float,
    baseline_users: list[str],
    save_file: str,
    baseline_labels: list[str] | None = None,
) -> None:
    """Plot selected baselines and the programmed K=64 curve at one alpha."""
    ensure_output_directory(save_file)
    alpha_df = df[df["alpha"] == alpha]
    if alpha_df.empty:
        raise ValueError(f"No rows found for alpha={alpha:g}.")

    paper_rc = {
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
        "savefig.dpi": 300,
        "savefig.bbox": None,
        "savefig.pad_inches": 0.02,
    }

    baseline_colors = {
        USER_ZERO: series_color(6),
        USER_PARTIAL: series_color(2),
        USER_ALL: series_color(4),
    }
    with plt.rc_context(paper_rc):
        fig, axis = plt.subplots(figsize=PAPER_FIGSIZE)

        for user in baseline_users:
            subset = alpha_df[
                (alpha_df["user"] == user) & (alpha_df["cam_entries"] == 0)
            ]
            if subset.empty:
                raise ValueError(f"Missing baseline data for user {USER_LABELS[user]}.")
            summary = subset.groupby("offered_kops", as_index=False)["get_p99_us"].median()
            summary = summary.sort_values("offered_kops")
            axis.plot(
                summary["offered_kops"], summary["get_p99_us"],
                color=baseline_colors[user], linestyle=":", marker="o",
                markersize=3.5, linewidth=1.4,
                label=(
                    baseline_labels[baseline_users.index(user)]
                    if baseline_labels is not None
                    else f"Baseline {baseline_users.index(user)}"
                ),
            )

        cam_subset = alpha_df[
            (alpha_df["user"] == USER_PARTIAL) & (alpha_df["cam_entries"] == 64)
        ]
        if cam_subset.empty:
            raise ValueError("Missing K=64 data for user 1,1,0,0,0.")
        cam_summary = cam_subset.groupby(
            "offered_kops", as_index=False
        )["get_p99_us"].median().sort_values("offered_kops")
        axis.plot(
            cam_summary["offered_kops"], cam_summary["get_p99_us"],
            color=series_color(0), linestyle="-", marker="o",
            markersize=3.5, linewidth=1.4,
            label="TCC",
        )

        # Paper figures omit titles; alpha is encoded in the filename.
        axis.set_xlabel("Offered load (kOPS)")
        axis.set_ylabel(r"Latency ($\mu$s)")
        axis.set_ylim(0, 64)
        axis.grid(True)
        axis.legend(frameon=False, handlelength=1.6, borderpad=0.2, labelspacing=0.25)
        fig.subplots_adjust(left=0.25, right=0.98, bottom=0.24, top=0.98)
        pdf_file = save_paper_figure(fig, save_file)
        plt.close(fig)
    print(f"Saved user p99 comparison plot to: {save_file}")
    print(f"Saved user p99 comparison plot to: {pdf_file}")


def plot_all_users_vs_partial_k64(
    df: pd.DataFrame, alpha: float, save_file: str
) -> None:
    """Plot all-ones and partial-user baselines with partial-user K=64."""
    plot_user_p99_comparison(
        df,
        alpha,
        [USER_ALL, USER_PARTIAL],
        save_file,
        baseline_labels=["full-cache", "cache-lock"],
    )


def plot_zero_vs_partial_k64(
    df: pd.DataFrame, alpha: float, save_file: str
) -> None:
    """Plot all-zeros and all-cached baselines with partial-user K=64."""
    plot_user_p99_comparison(
        df,
        alpha,
        [USER_ZERO, USER_ALL],
        save_file,
        baseline_labels=["full-bypass", "full-cache"],
    )


def plot_alpha_vs_slo_throughput(
    df: pd.DataFrame, slo_p99_us: float, save_file: str
) -> None:
    """Plot CTLB alpha sweeps and cleared-CTLB baselines at a GET p99 SLO."""
    ensure_output_directory(save_file)
    alphas = sorted(df["alpha"].unique())
    if not alphas:
        raise ValueError("No alpha values found.")

    cam_df = df[df["cam_entries"] > 0]
    if cam_df.empty:
        raise ValueError("No programmed CTLB rows found.")

    paper_rc = {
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
        "savefig.dpi": 300,
        "savefig.bbox": None,
        "savefig.pad_inches": 0.02,
    }

    with plt.rc_context(paper_rc):
        fig, axis = plt.subplots(figsize=PAPER_FIGSIZE)
        for cam_idx, cam_k in enumerate(sorted(cam_df["cam_entries"].unique())):
            throughputs = []
            for alpha in alphas:
                curve = cam_df[
                    (cam_df["alpha"] == alpha) & (cam_df["cam_entries"] == cam_k)
                ]
                throughputs.append(slo_throughput(curve, slo_p99_us))
            axis.plot(
                alphas, throughputs,
                color=series_color(cam_idx), linestyle="-", marker="o",
                markersize=3.5, linewidth=1.4,
                label="CTLB" if cam_k == 64 else f"K={cam_k}",
            )

        baseline_df = df[df["cam_entries"] == 0]
        baseline_colors = ["red", *USER_PALETTE[1:]]
        for baseline_idx, user in enumerate(sorted(baseline_df["user"].unique())):
            throughputs = []
            for alpha in alphas:
                curve = baseline_df[
                    (baseline_df["alpha"] == alpha) & (baseline_df["user"] == user)
                ]
                throughputs.append(slo_throughput(curve, slo_p99_us))
            axis.plot(
                alphas, throughputs,
                color=baseline_colors[baseline_idx % len(baseline_colors)],
                linestyle=":", marker="o", markersize=3.5, linewidth=1.4,
                label="_nolegend_",
            )

        # Paper figures omit titles; alpha and SLO are encoded in the filename.
        axis.set_xlabel("alpha")
        axis.set_ylabel("Throughput (kOPS)")
        axis.set_xticks([0.0, 0.5, 0.99, 1.5, 2.0, 2.5])
        axis.grid(True)
        axis.legend(
            frameon=False, handlelength=1.6, borderpad=0.2,
            labelspacing=0.25, ncol=2,
        )
        fig.subplots_adjust(left=0.25, right=0.98, bottom=0.24, top=0.98)
        pdf_file = save_paper_figure(fig, save_file)
        plt.close(fig)
    print(f"Saved alpha-vs-SLO-throughput plot to: {save_file}")
    print(f"Saved alpha-vs-SLO-throughput plot to: {pdf_file}")


def plot_max_k_vs_baselines(
    df: pd.DataFrame, slo_p99_us: float, save_file: str
) -> None:
    """Plot the largest available CTLB K against cleared-CTLB baselines."""
    ensure_output_directory(save_file)
    alphas = sorted(df["alpha"].unique())
    cam_df = df[df["cam_entries"] > 0]
    if cam_df.empty:
        raise ValueError("No programmed CTLB rows found.")
    max_k = int(cam_df["cam_entries"].max())

    paper_rc = {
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
        "savefig.dpi": 300,
        "savefig.bbox": None,
        "savefig.pad_inches": 0.02,
    }

    with plt.rc_context(paper_rc):
        fig, axis = plt.subplots(figsize=PAPER_FIGSIZE)
        max_k_throughputs = []
        for alpha in alphas:
            curve = cam_df[
                (cam_df["alpha"] == alpha) & (cam_df["cam_entries"] == max_k)
            ]
            max_k_throughputs.append(slo_throughput(curve, slo_p99_us))
        axis.plot(
            alphas, max_k_throughputs,
            color=series_color(0), linestyle="-", marker="o",
            markersize=3.5, linewidth=1.4,
            label="TCC",
        )

        baseline_df = df[df["cam_entries"] == 0]
        baseline_colors = ["red", *USER_PALETTE[1:]]
        baseline_labels = {
            USER_ZERO: "full-bypass",
            USER_PARTIAL: "cache-lock",
            USER_ALL: "full-cache",
        }
        for baseline_idx, user in enumerate(sorted(baseline_df["user"].unique())):
            throughputs = []
            for alpha in alphas:
                curve = baseline_df[
                    (baseline_df["alpha"] == alpha) & (baseline_df["user"] == user)
                ]
                throughputs.append(slo_throughput(curve, slo_p99_us))
            axis.plot(
                alphas, throughputs,
                color=baseline_colors[baseline_idx % len(baseline_colors)],
                linestyle=":",
                marker="o", markersize=3.5, linewidth=1.4,
                label=baseline_labels.get(user, f"Baseline {baseline_idx}"),
            )

        # Paper figures omit titles; alpha and SLO are encoded in the filename.
        axis.set_xlabel("alpha")
        axis.set_ylabel("Throughput (kOPS)")
        axis.set_xticks([0.0, 0.5, 0.99, 1.5, 2.0, 2.5])
        axis.grid(True)
        axis.legend(frameon=False, handlelength=1.6, borderpad=0.2, labelspacing=0.25)
        fig.subplots_adjust(left=0.25, right=0.98, bottom=0.24, top=0.98)
        pdf_file = save_paper_figure(fig, save_file)
        plt.close(fig)
    print(f"Saved max-K-vs-baselines plot to: {save_file}")
    print(f"Saved max-K-vs-baselines plot to: {pdf_file}")


def plot_k_vs_slo_throughput(
    df: pd.DataFrame, alpha: float, slo_p99_us: float, save_file: str
) -> None:
    """Plot CTLB K versus throughput at one alpha and p99 SLO."""
    ensure_output_directory(save_file)
    alpha_df = df[(df["alpha"] == alpha) & (df["cam_entries"] > 0)]
    if alpha_df.empty:
        raise ValueError(f"No programmed CTLB rows found for alpha={alpha:g}.")

    cam_ks = sorted(alpha_df["cam_entries"].unique())
    throughputs = []
    for cam_k in cam_ks:
        curve = alpha_df[alpha_df["cam_entries"] == cam_k]
        throughputs.append(slo_throughput(curve, slo_p99_us))

    fig, axis = plt.subplots(figsize=PAPER_FIGSIZE)
    axis.plot(
        cam_ks, throughputs,
        color=series_color(0), linestyle="-", marker="o",
        markersize=6, linewidth=2.2,
        label="CTLB K sweep",
    )

    baseline_df = df[(df["alpha"] == alpha) & (df["cam_entries"] == 0)]
    baseline_styles = ["--", ":", "-."]
    for baseline_idx, user in enumerate(sorted(baseline_df["user"].unique())):
        throughput = slo_throughput(
            baseline_df[baseline_df["user"] == user], slo_p99_us
        )
        if pd.isna(throughput):
            continue
        axis.axhline(
            throughput,
            color=USER_PALETTE[baseline_idx % len(USER_PALETTE)],
            linestyle=baseline_styles[baseline_idx % len(baseline_styles)],
            linewidth=2.0, label=f"Baseline: {user}",
        )

    # axis.set_title(
    #     f"CTLB K vs Throughput at Alpha={alpha:g}, "
    #     f"GET p99 SLO={slo_p99_us:g} us",
    #     fontsize=12, fontweight="bold",
    # )
    axis.set_xlabel("CTLB Entries (K)", fontsize=10, fontweight="bold")
    axis.set_ylabel("Throughput at SLO (kOPS)", fontsize=10, fontweight="bold")
    axis.set_xticks(cam_ks)
    axis.grid(True, linestyle="dotted", alpha=0.45)
    axis.legend(loc="best", framealpha=0.92, fontsize=9)
    fig.tight_layout()
    pdf_file = save_paper_figure(fig, save_file)
    plt.close(fig)
    print(f"Saved K-vs-SLO-throughput plot to: {save_file}")
    print(f"Saved K-vs-SLO-throughput plot to: {pdf_file}")


def plot_multi_key_k_vs_slo_throughput(
    experiments: list[tuple[str, pd.DataFrame]],
    alpha: float,
    slo_p99_us: float,
    save_file: str,
) -> None:
    """Compare CTLB K sweeps across key ranges at one alpha and p99 SLO."""
    ensure_output_directory(save_file)
    paper_rc = {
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
        "savefig.dpi": 300,
        "savefig.bbox": None,
        "savefig.pad_inches": 0.02,
    }

    with plt.rc_context(paper_rc):
        fig, axis = plt.subplots(figsize=PAPER_FIGSIZE)
        plotted = False

        for experiment_idx, (key_label, df) in enumerate(experiments):
            alpha_df = df[(df["alpha"] == alpha) & (df["cam_entries"] > 0)]
            if alpha_df.empty:
                continue

            cam_ks = sorted(alpha_df["cam_entries"].unique())
            throughputs = [
                slo_throughput(
                    alpha_df[alpha_df["cam_entries"] == cam_k], slo_p99_us
                )
                for cam_k in cam_ks
            ]
            if 1 not in cam_ks:
                raise ValueError(f"{key_label} experiment has no CTLB k=1 data.")
            k1_throughput = throughputs[cam_ks.index(1)]
            if pd.isna(k1_throughput) or k1_throughput == 0:
                raise ValueError(f"{key_label} experiment has invalid CTLB k=1 throughput.")
            normalized_throughputs = [
                throughput / k1_throughput for throughput in throughputs
            ]
            axis.plot(
                cam_ks, normalized_throughputs,
                color=USER_PALETTE[experiment_idx % len(USER_PALETTE)],
                linestyle="-", marker="o", markersize=3.5, linewidth=1.4,
                label=f"{key_label} keys",
            )
            plotted = True

        if not plotted:
            raise ValueError(f"No programmed CTLB rows found for alpha={alpha:g}.")

        # Paper figures omit titles; alpha and SLO are encoded in the filename.
        axis.set_xlabel("CTLB entries (K)")
        axis.set_ylabel("Norm. throughput", labelpad=1)
        axis.axvline(32, color="red", linestyle="--", linewidth=1.0, zorder=0)
        axis.grid(True)
        axis.legend(frameon=False, handlelength=1.6, borderpad=0.2, labelspacing=0.25)
        fig.subplots_adjust(left=0.25, right=0.98, bottom=0.24, top=0.98)
        pdf_file = save_paper_figure(fig, save_file)
        plt.close(fig)
    print(f"Saved multi-key K-vs-SLO-throughput plot to: {save_file}")
    print(f"Saved multi-key K-vs-SLO-throughput plot to: {pdf_file}")


def plot_split_average(df: pd.DataFrame, save_file: str) -> None:
    """Produce the per-user GET average plot and save it to save_file."""
    if "get_avg_us" not in df.columns:
        print("Skipping average plot: no get_avg_us column.")
        return

    ensure_output_directory(save_file)
    users = sorted(df["user"].unique())
    fig, axes = plt.subplots(1, len(users), figsize=(16, 5), sharey=False)
    axes = [axes] if len(users) == 1 else axes

    for user_idx, _user, period, alpha, cam_k, summary, color_idx in iter_series(
        df, "get_avg_us", 3000.0
    ):
        period_label = "Base" if period == 0 else f"{period} us"
        axes[user_idx].plot(
            summary["offered_kops"], summary["get_avg_us"],
            linestyle="dotted" if cam_k == 0 else "-",
            label=f"a={alpha:g}, {period_label}, CTLB k={cam_k}",
            color=series_color(color_idx), marker="o", linewidth=1.8,
        )

    style_user_axes(axes, users, "GET avg Latency (us)")
    # fig.suptitle(
    #     f"Alpha/CTLB Sweep AVG: WrRatio={wr_ratio_label(df)}, Dynamic Policy Disabled",
    #     fontsize=12, fontweight="bold",
    # )
    fig.tight_layout()
    fig.savefig(save_file, dpi=200)
    plt.close(fig)
    print(f"Saved split average plot to: {save_file}")


def plot_alpha_grid_p99(df: pd.DataFrame, save_file: str) -> None:
    """Compare each programmed K with its matching clear-CTLB baseline."""
    ensure_output_directory(save_file)
    alphas = sorted(df["alpha"].unique())
    users = sorted(df["user"].unique())
    cam_values = sorted(df["cam_entries"].unique())
    fig, axes_grid = plt.subplots(
        len(cam_values), len(alphas),
        figsize=(4.2 * len(alphas), 3.5 * len(cam_values)),
        sharex=True, sharey=True, squeeze=False,
    )

    legend_items = {}
    for cam_idx, cam_k in enumerate(cam_values):
        for alpha_idx, alpha in enumerate(alphas):
            axis = axes_grid[cam_idx][alpha_idx]
            cell_df = df[(df["alpha"] == alpha) & (df["cam_entries"] == cam_k)]
            for user_idx, user in enumerate(users):
                programmed = cell_df[cell_df["user"] == user]
                if programmed.empty:
                    continue

                if cam_k == 0:
                    series = [(programmed, user, "CTLB clear", ":")]
                else:
                    series = []
                    for baseline_user in users:
                        baseline = df[
                            (df["alpha"] == alpha)
                            & (df["cam_entries"] == 0)
                            & (df["user"] == baseline_user)
                        ]
                        series.append((baseline, baseline_user, "CTLB clear", ":"))
                    series.append((programmed, user, f"CTLB k={cam_k}", "-"))

                for series_df, series_user, cam_label, line_style in series:
                    if series_df.empty:
                        continue
                    summary = series_df.groupby("offered_kops", as_index=False)["get_p99_us"].median()
                    summary = summary.sort_values("offered_kops")
                    series_user_idx = users.index(series_user)
                    label = f"{series_user}, {cam_label}"
                    line, = axis.plot(
                        summary["offered_kops"], summary["get_p99_us"],
                        color=USER_PALETTE[series_user_idx % len(USER_PALETTE)],
                        linestyle=line_style,
                        marker="o", markersize=4.5, linewidth=1.8,
                        label=label,
                    )
                    legend_items.setdefault(label, line)

            # axis.set_title(f"Alpha = {alpha:g}", fontsize=10, fontweight="bold")
            axis.grid(True, linestyle="dotted", alpha=0.45)
            if alpha_idx == 0:
                axis.set_ylabel(f"CTLB k={cam_k}\nGET p99 Latency (us)", fontsize=9)

    fig.supxlabel("Offered Load (kOPS)", fontsize=11, fontweight="bold")
    # fig.suptitle(
    #     f"GET p99 by CTLB Entries, Alpha, and User (WrRatio={wr_ratio_label(df)})",
    #     fontsize=13, fontweight="bold",
    # )
    fig.legend(
        legend_items.values(), legend_items.keys(),
        loc="upper center", bbox_to_anchor=(0.5, 0.95),
        ncol=max(1, len(legend_items)), fontsize=8,
    )
    fig.tight_layout(rect=(0.02, 0.02, 1.0, 0.88))
    fig.savefig(save_file, dpi=200)
    plt.close(fig)
    print(f"Saved alpha grid p99 plot to: {save_file}")


def main() -> None:
    args = parse_args()
    if args.key_range <= 0:
        print(f"Error: --key-range must be positive, got {args.key_range}", file=sys.stderr)
        sys.exit(1)

    experiment_dir = os.path.join(SCRIPT_DIR, key_range_label(args.key_range))
    csv_file = args.csv or os.path.join(experiment_dir, "data", "alpha_sweep_results.csv")
    plot_dir = (
        os.path.abspath(args.output_dir)
        if args.output_dir
        else os.path.join(experiment_dir, "plot")
    )
    output_files = {
        "split_p99": os.path.join(plot_dir, "alpha_sweep_plot.png"),
        "combined_p99": os.path.join(plot_dir, "alpha_sweep_combined_plot.png"),
        "alpha_p99": os.path.join(plot_dir, f"alpha_sweep_alpha_{args.alpha:g}_p99.png"),
        "all_vs_partial_k64": os.path.join(
            plot_dir,
            f"alpha_sweep_all_vs_partial_k64_alpha_{args.alpha:g}_p99.png",
        ),
        "zero_vs_partial_k64": os.path.join(
            plot_dir,
            f"alpha_sweep_zero_vs_partial_k64_alpha_{args.alpha:g}_p99.png",
        ),
        "slo": os.path.join(
            plot_dir, f"alpha_sweep_alpha_vs_throughput_slo_{args.slo_p99_us:g}us.png"
        ),
        "max_k": os.path.join(
            plot_dir, f"alpha_sweep_max_k_vs_baselines_slo_{args.slo_p99_us:g}us.png"
        ),
        "k": os.path.join(
            plot_dir,
            f"alpha_sweep_k_vs_throughput_alpha_{args.alpha:g}_slo_{args.slo_p99_us:g}us.png",
        ),
        "average": os.path.join(plot_dir, "alpha_sweep_avg_plot.png"),
        "grid": os.path.join(plot_dir, "alpha_sweep_grid_p99.png"),
    }
    try:
        df = load_results(csv_file)
    except (FileNotFoundError, ValueError) as error:
        print(f"Error: {error}", file=sys.stderr)
        sys.exit(1)

    print(f"Loaded {len(df)} rows from {csv_file}")
    plot_split_p99(df, output_files["split_p99"])
    plot_combined_p99(df, output_files["combined_p99"])
    plot_alpha_p99(df, args.alpha, output_files["alpha_p99"])
    plot_all_users_vs_partial_k64(
        df, args.alpha, output_files["all_vs_partial_k64"]
    )
    plot_zero_vs_partial_k64(
        df, args.alpha, output_files["zero_vs_partial_k64"]
    )
    plot_alpha_vs_slo_throughput(df, args.slo_p99_us, output_files["slo"])
    plot_max_k_vs_baselines(df, args.slo_p99_us, output_files["max_k"])
    plot_k_vs_slo_throughput(df, args.alpha, args.slo_p99_us, output_files["k"])
    plot_split_average(df, output_files["average"])
    plot_alpha_grid_p99(df, output_files["grid"])

    multi_experiments = []
    for key_label, experiment_name in MULTI_EXPERIMENTS:
        multi_csv = os.path.join(
            SCRIPT_DIR, experiment_name, "data", "alpha_sweep_results.csv"
        )
        try:
            multi_experiments.append((key_label, load_results(multi_csv)))
        except (FileNotFoundError, ValueError) as error:
            print(f"Skipping multi-key experiment {key_label}: {error}")

    multi_plot_file = os.path.join(
        SCRIPT_DIR, "multi", "plot",
        f"alpha_sweep_k_vs_throughput_alpha_{args.alpha:g}_slo_{args.slo_p99_us:g}us.png",
    )
    if multi_experiments:
        plot_multi_key_k_vs_slo_throughput(
            multi_experiments, args.alpha, args.slo_p99_us, multi_plot_file
        )


if __name__ == "__main__":
    main()
