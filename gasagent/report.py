"""Stage 6: collect every measurement into CSV tables, charts and one Excel workbook."""
from __future__ import annotations

from pathlib import Path

from .common import Config, log, read_json
from .workbook import write_workbook

GROUPS = {
    (True, False): "human",
    (False, False): "AI-generated",
    (True, True): "human optimized by AI",
    (False, True): "AI optimized by AI",
}
BLUE, ORANGE, INK, INK2, GRID = "#257de0", "#f47230", "#191919", "#666666", "#e6e6e6"


def _pct(new, old):
    if new is None or old in (None, 0):
        return None
    return round((new - old) / old * 100, 2)


def _exec_gas(rec, ref):
    """Sum of per-test gas over tests that pass in both versions."""
    a, b = rec.get("test_gas") or {}, ref.get("test_gas") or {}
    common = set(a) & set(b)
    if not common:
        return None, None, 0
    return sum(a[t] for t in common), sum(b[t] for t in common), len(common)


def _func_gas(rec, ref):
    a, b = rec.get("functions") or {}, ref.get("functions") or {}
    common = [f for f in a if f in b and a[f] is not None and b[f] is not None]
    if not common:
        return None, None
    return sum(a[f] for f in common), sum(b[f] for f in common)


def build_table(cfg: Config):
    import pandas as pd
    rows = []
    listed = {c["cid"] for c in cfg.list_contracts()}
    for d in sorted((cfg.data / "contracts").glob("*")):
        mdir = d / "measure"
        if not mdir.exists():
            continue
        recs = {f.stem: read_json(f) for f in mdir.glob("*.json")}
        human = recs.get("human")
        if not human or not human.get("tests_total"):
            continue
        # never compare gas measured with two different Foundry versions
        recs = {v: r for v, r in recs.items() if r.get("forge") == human.get("forge")}
        for v, rec in recs.items():
            base_name = v.partition("+opt-")[0]
            base = recs.get(base_name) if "+opt-" in v else None
            row = {k: rec.get(k) for k in ("cid", "repo_id", "contract", "variant", "source", "optimizer",
                                           "status", "compiled", "tests_total", "tests_passed",
                                           "fully_correct", "lines", "deploy_gas", "deploy_size", "forge")}
            row["on_list"] = "yes" if row["cid"] in listed else "no"
            row["group"] = GROUPS[(rec["source"] == "human", rec["optimizer"] != "none")]
            row["pass_rate"] = round(rec["tests_passed"] / rec["tests_total"], 3) if rec.get("tests_total") else 0
            new, old, n = _exec_gas(rec, human)
            row.update(exec_gas=new, exec_gas_human=old, exec_tests_compared=n,
                       deploy_vs_human_pct=_pct(rec.get("deploy_gas"), human.get("deploy_gas")),
                       exec_vs_human_pct=_pct(new, old))
            fa, fb = _func_gas(rec, human)
            row["func_vs_human_pct"] = _pct(fa, fb)
            if base:
                bn, bo, _ = _exec_gas(rec, base)
                row["base_variant"] = base_name
                row["deploy_vs_base_pct"] = _pct(rec.get("deploy_gas"), base.get("deploy_gas"))
                row["exec_vs_base_pct"] = _pct(bn, bo)
            rows.append(row)
    return pd.DataFrame(rows)


def summarize(df):
    import pandas as pd
    out = []
    for (group, source, opt), g in df.groupby(["group", "source", "optimizer"]):
        ok = g[g["fully_correct"] == True]  # noqa: E712
        out.append({
            "group": group, "source": source, "optimizer": opt, "versions": len(g),
            "compile_rate": round(g["compiled"].astype(bool).mean(), 3),
            "fully_correct_rate": round(g["fully_correct"].astype(bool).mean(), 3),
            "mean_pass_rate": round(g["pass_rate"].mean(), 3),
            "median_deploy_vs_human_pct": ok["deploy_vs_human_pct"].median(),
            "median_exec_vs_human_pct": ok["exec_vs_human_pct"].median(),
            "median_deploy_vs_base_pct": ok["deploy_vs_base_pct"].median() if "deploy_vs_base_pct" in ok else None,
            "median_exec_vs_base_pct": ok["exec_vs_base_pct"].median() if "exec_vs_base_pct" in ok else None,
            "correct_versions_used_for_gas": len(ok),
        })
    order = {"human": 0, "AI-generated": 1, "human optimized by AI": 2, "AI optimized by AI": 3}
    s = pd.DataFrame(out)
    if len(s):
        s = s.sort_values(by=["group", "source", "optimizer"], key=lambda c: c.map(order) if c.name == "group" else c)
    return s


# ------------------------------------------------------------------ charts
def _style(ax, title, xlabel):
    ax.set_title(title, loc="left", fontsize=11, color=INK, pad=10)
    ax.set_xlabel(xlabel, color=INK2, fontsize=9)
    for s in ("top", "right", "left"):
        ax.spines[s].set_visible(False)
    ax.spines["bottom"].set_color(GRID)
    ax.tick_params(colors=INK2, labelsize=9, length=0)
    ax.grid(axis="x", color=GRID, linewidth=0.8)
    ax.set_axisbelow(True)


def _paired_bars(ax, labels, a, b, a_name, b_name, fmt):
    import numpy as np
    y = np.arange(len(labels))
    h = 0.36
    ax.barh(y - h / 2 - 0.01, a, height=h, color=BLUE, label=a_name)
    ax.barh(y + h / 2 + 0.01, b, height=h, color=ORANGE, label=b_name)
    ax.set_yticks(y, labels)
    ax.invert_yaxis()
    for yy, va, vb in zip(y, a, b):
        for off, v in ((-h / 2, va), (h / 2, vb)):
            if v == v:  # not NaN
                ax.text(v, yy + off, " " + fmt(v), va="center", ha="left" if v >= 0 else "right",
                        fontsize=8, color=INK2)


def _legend(fig, ax):
    fig.legend(*ax.get_legend_handles_labels(), loc="upper right", ncol=2, frameon=False, fontsize=9)


def charts(cfg: Config, df) -> list[Path]:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    out_dir = cfg.reports / "charts"
    out_dir.mkdir(exist_ok=True)
    made = []
    gen = df[df["group"] == "AI-generated"]
    if len(gen):
        g = gen.groupby("source").agg(compile=("compiled", "mean"), correct=("fully_correct", "mean"),
                                      n=("variant", "size")).sort_values("correct", ascending=False)
        fig, ax = plt.subplots(figsize=(7, 0.6 * len(g) + 1.6))
        _paired_bars(ax, [f"{s} (n={n})" for s, n in zip(g.index, g["n"])], g["compile"] * 100,
                     g["correct"] * 100, "compiles", "passes all tests", lambda v: f"{v:.0f}%")
        ax.set_xlim(0, 115)
        _style(ax, "How often each model's regenerated contract works", "% of contracts")
        _legend(fig, ax)
        fig.tight_layout(rect=(0, 0, 1, 0.9)); p = out_dir / "1_correctness_by_model.png"; fig.savefig(p, dpi=160); plt.close(fig)
        made.append(p)

        ok = gen[gen["fully_correct"] == True]  # noqa: E712
        if len(ok):
            fig, axes = plt.subplots(1, 2, figsize=(10, 0.55 * ok["source"].nunique() + 1.8), sharey=True)
            models = sorted(ok["source"].unique())
            for ax, col, title in ((axes[0], "deploy_vs_human_pct", "Deployment gas"),
                                   (axes[1], "exec_vs_human_pct", "Execution gas (test calls)")):
                data = [ok[ok["source"] == m][col].dropna().values for m in models]
                ax.boxplot(data, vert=False, widths=0.5, showfliers=True,
                           medianprops=dict(color=ORANGE, linewidth=2),
                           boxprops=dict(color=BLUE), whiskerprops=dict(color=BLUE), capprops=dict(color=BLUE),
                           flierprops=dict(marker="o", markersize=4, markerfacecolor=BLUE, markeredgecolor="white"))
                ax.set_yticks(range(1, len(models) + 1), models)
                ax.axvline(0, color=INK2, linewidth=1)
                _style(ax, title, "% change vs human code (left = AI uses less gas)")
            axes[0].invert_yaxis()
            fig.suptitle("AI-regenerated contracts vs human originals (only versions that pass all tests)",
                         x=0.01, ha="left", fontsize=11, color=INK)
            fig.tight_layout(); p = out_dir / "2_ai_vs_human_gas.png"; fig.savefig(p, dpi=160); plt.close(fig)
            made.append(p)

    opt = df[df["optimizer"] != "none"]
    if len(opt):
        okopt = opt[opt["fully_correct"] == True]  # noqa: E712
        models = sorted(opt["optimizer"].unique())
        fig, axes = plt.subplots(1, 3, figsize=(13, 0.6 * len(models) + 1.8), sharey=True)
        hum = opt[opt["source"] == "human"].groupby("optimizer")
        ai = opt[opt["source"] != "human"].groupby("optimizer")
        def rate(gb, m):
            return gb.get_group(m)["fully_correct"].mean() * 100 if m in gb.groups else float("nan")
        def med(df_, src_human, m, col):
            s = df_[(df_["optimizer"] == m) & ((df_["source"] == "human") == src_human)][col].dropna()
            return s.median() if len(s) else float("nan")
        _paired_bars(axes[0], models, [rate(hum, m) for m in models], [rate(ai, m) for m in models],
                     "human code", "AI code", lambda v: f"{v:.0f}%")
        axes[0].set_xlim(0, 115)
        _style(axes[0], "Still passes all tests", "% of optimized versions")
        for ax, col, title in ((axes[1], "deploy_vs_base_pct", "Deployment gas saved"),
                               (axes[2], "exec_vs_base_pct", "Execution gas saved")):
            _paired_bars(ax, models, [med(okopt, True, m, col) for m in models],
                         [med(okopt, False, m, col) for m in models], "human code", "AI code",
                         lambda v: f"{v:+.1f}%")
            ax.axvline(0, color=INK2, linewidth=1)
            _style(ax, title, "median % change after optimization")
        fig.suptitle("AI optimization of human code vs AI code (by optimizing model)", x=0.01, ha="left",
                     fontsize=11, color=INK)
        _legend(fig, axes[0])
        fig.tight_layout(rect=(0, 0, 1, 0.9)); p = out_dir / "3_optimization_effect.png"; fig.savefig(p, dpi=160); plt.close(fig)
        made.append(p)
    return made


def report(cfg: Config) -> None:
    _write_overview(cfg)
    df = build_table(cfg)
    models = {n: p.get("model", p.get("kind", "")) for n, p in cfg["providers"].items()}
    if df.empty:
        log("No measurements yet. Run: python agent.py measure")
        _workbook(cfg, df, df, None, [], models)
        return
    models["human"] = "human"
    models["none"] = ""
    df["source_model"] = df["source"].map(lambda x: models.get(x, x))
    df["optimizer_model"] = df["optimizer"].map(lambda x: models.get(x, x))
    claims = {f.stem: read_json(f, {}) for f in (cfg.data / "queue" / "claims").glob("*.json")}
    df["worker"] = df["repo_id"].map(lambda r: claims.get(r, {}).get("worker", ""))
    res = cfg.reports / "results.csv"
    df.to_csv(res, index=False)
    if cfg.use_list and (df["on_list"] == "no").any():
        n = df[df["on_list"] == "no"]["cid"].nunique()
        log(f"{n} contracts are not on the verified list: they stay in results.csv (on_list = no) "
            "but are left out of the summary and charts")
        everything = df
        df = df[df["on_list"] == "yes"]
        if df.empty:
            log("No measurements of listed contracts yet.")
            _workbook(cfg, everything, df, None, [], models)
            return
    else:
        everything = df
    s = summarize(df)
    s.to_csv(cfg.reports / "summary.csv", index=False)
    made = charts(cfg, df)
    log(f"{len(df)} versions of {df['cid'].nunique()} contracts from {df['repo_id'].nunique()} repos")
    log(f"wrote {res}")
    log(f"wrote {cfg.reports / 'summary.csv'}, repos.csv, contracts.csv")
    for p in made:
        log(f"wrote {p}")
    _workbook(cfg, everything, df, s, made, models)
    import pandas as pd
    with pd.option_context("display.width", 200, "display.max_columns", 20):
        print(s[["group", "source", "optimizer", "versions", "fully_correct_rate",
                 "median_deploy_vs_human_pct", "median_exec_vs_human_pct"]].to_string(index=False))


def _workbook(cfg: Config, everything, df, s, made, models) -> None:
    out = write_workbook(cfg, everything, df, s, made, models)
    if out:
        log(f"wrote {out}  <- everything in one file, to present or share")


def overview_rows(cfg: Config) -> tuple[list[dict], list[dict]]:
    """The rows of repos.csv and contracts.csv."""
    claims = {f.stem: read_json(f, {}) for f in (cfg.data / "queue" / "claims").glob("*.json")}
    repos = cfg.all_repos()
    for r in repos:
        c = claims.get(r["repo_id"], {})
        r["worker"], r["queue_status"], r["queue_note"] = c.get("worker", ""), c.get("status", ""), c.get("note", "")
    return repos, cfg.all_contracts()


def _write_overview(cfg: Config) -> None:
    """repos.csv and contracts.csv: one row per repo / picked contract, for review in Excel."""
    from .common import write_csv
    repos, contracts = overview_rows(cfg)
    write_csv(cfg.reports / "repos.csv", repos)
    write_csv(cfg.reports / "contracts.csv", contracts)
