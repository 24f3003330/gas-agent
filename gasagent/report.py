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


def build_table(cfg: Config, only: set[str] | None = None):
    """One row per version. only = contract ids to include (default: all)."""
    import pandas as pd
    rows = []
    listed = {c["cid"] for c in cfg.list_contracts()}
    compared = {"human", "none", *cfg["llm"]["generators"], *cfg["llm"]["optimizers"]}
    known = {"human", "none", *cfg["providers"]}
    for d in sorted((cfg.data / "contracts").glob("*")):
        mdir = d / "measure"
        if not mdir.exists() or (only is not None and d.name not in only):
            continue
        recs = {f.stem: read_json(f) for f in mdir.glob("*.json")}
        human = recs.get("human")
        if not human or not human.get("tests_total"):
            continue
        # never compare gas measured with two different Foundry versions
        recs = {v: r for v, r in recs.items() if r.get("forge") == human.get("forge")}
        for r in recs.values():  # 0 = not measured (saved by an older version of the agent)
            r["deploy_gas"] = r.get("deploy_gas") or None
        answers = read_json(d / "answers.json", {})
        for v, rec in recs.items():
            if not {rec["source"], rec["optimizer"]} <= known:
                continue  # by a model that was removed from config.toml; its files stay in the repository
            base_name = v.partition("+opt-")[0]
            base = recs.get(base_name) if "+opt-" in v else None
            row = {k: rec.get(k) for k in ("cid", "repo_id", "contract", "variant", "source", "optimizer",
                                           "status", "compiled", "tests_total", "tests_passed",
                                           "fully_correct", "lines", "deploy_gas", "deploy_size", "forge")}
            row["error"] = rec.get("error") or ""
            row["on_list"] = "yes" if row["cid"] in listed else "no"
            # no = by a model that is not in config.toml (any more): kept in the tables, not in the summary
            row["compared"] = "yes" if {rec["source"], rec["optimizer"]} <= compared else "no"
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
            row.update(_origin(cfg, rec, answers.get(v)))
            rows.append(row)
    return pd.DataFrame(rows)


def _origin(cfg: Config, rec: dict, saved: dict | None) -> dict:
    """How the model's answer behind a version was collected (for an optimized version: the optimizing model)."""
    who = rec["optimizer"] if rec["optimizer"] != "none" else rec["source"]
    if who == "human":
        return {"answer_from": "", "answer_model": ""}
    if saved:
        return {"answer_from": saved["answer_from"], "answer_model": saved["model"]}
    # collected before this was written down: only the chat websites were pasted then
    kind = cfg["providers"].get(who, {}).get("kind", "openai" if who in cfg["providers"] else "")
    return {"answer_from": {"manual": "pasted by hand", "openai": "API", "anthropic": "API"}.get(kind, ""),
            "answer_model": ""}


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
    everything = df
    if cfg.use_list and (df["on_list"] == "no").any():
        n = df[df["on_list"] == "no"]["cid"].nunique()
        log(f"{n} contracts are not on the verified list: they stay in results.csv (on_list = no) "
            "but are left out of the summary and charts")
        df = df[df["on_list"] == "yes"]
    if (df["compared"] == "no").any():
        n = (df["compared"] == "no").sum()
        log(f"{n} versions are by models that are not in config.toml: they stay in results.csv (compared = no) "
            "but are left out of the summary and charts")
        df = df[df["compared"] == "yes"]
    if df.empty:
        log("No measurements of listed contracts yet.")
        _workbook(cfg, everything, df, None, [], models)
        return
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


def _plain_name(variant: str) -> str:
    base, _, opt = variant.partition("+opt-")
    name = "human original" if base == "human" else f"{base.removeprefix('gen-')} rewrite"
    return f"{'human code' if base == 'human' else name}, optimized by {opt}" if opt else name


def _versus(pct) -> str:
    return "" if pct is None or pct != pct else f" ({pct:+.1f}% vs human)"


def show_results(cfg: Config, repo_ids: list[str]) -> None:
    """Print the measured values of some repos in plain words (at the end of every run)."""
    rows = [c for r in repo_ids for c in read_json(cfg.picked_json(r), [])
            if not cfg.use_list or cfg.list_contracts_has(c["cid"])]
    df = build_table(cfg, {c["cid"] for c in rows})
    if len(df):
        df = df[df["compared"] == "yes"]
    print("\n" + "=" * 78 + "\nThese are the values I got:")
    for c in rows:
        print(f"\n{c['full_name']}, contract {c['contract']}")
        mine = df[df["cid"] == c["cid"]] if len(df) else df
        order = lambda v: (v != "human", "+opt-" in v, v)  # noqa: E731
        for v in sorted(mine.to_dict("records"), key=lambda v: order(v["variant"])):
            name = f"  {_plain_name(v['variant']):<48} "
            if v["status"] == "no_code":
                print(name + "the answer had no usable code")
            elif not v["compiled"]:
                print(name + "does not compile")
            else:
                line = f"{v['tests_passed']} of {v['tests_total']} tests passed"
                if v["fully_correct"]:
                    human = v["variant"] == "human"
                    for label, key, pct in (("deploy gas", "deploy_gas", "deploy_vs_human_pct"),
                                            ("test gas", "exec_gas", "exec_vs_human_pct")):
                        g = v[key]
                        if g is not None and g == g:
                            line += f", {label} {int(g):,}" + ("" if human else _versus(v[pct]))
                else:
                    line += ", so its gas is not compared"
                print(name + line)
        w = _waiting(cfg, c)
        if w["waiting_for"]:
            print(f"  still missing: {w['waiting_for']}")
        if w["no_answer_because"]:
            print(f"  no answer: {w['no_answer_because']}")
    if not rows:
        print("  nothing yet")
    counts: dict[str, dict[str, int]] = {}
    for c in rows:
        for what, a in read_json(cfg.data / "contracts" / c["cid"] / "answers.json", {}).items():
            who = cfg["llm"]["spec_writer"] + " (specs)" if what == "spec" else what.split("+opt-")[-1].removeprefix("gen-")
            n = counts.setdefault(who, {})
            n[a["answer_from"]] = n.get(a["answer_from"], 0) + 1
    if counts:
        print("\nWhere the answers came from:")
        for who, n in sorted(counts.items()):
            print(f"  {who:<20} " + ", ".join(f"{k} {'pasted by hand' if how == 'pasted by hand' else 'automatically'}"
                                             for how, k in sorted(n.items())))
    print("\nTest gas is the gas of the tests that pass in both versions, added up. All results: python agent.py report")
    print("=" * 78)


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
    return repos, [{**c, **_waiting(cfg, c)} for c in cfg.all_contracts()]


def _waiting(cfg: Config, c: dict) -> dict:
    """What is still missing for one contract, and what the model said when it did not answer."""
    from .queue import missing_work
    if cfg.use_list and not cfg.list_contracts_has(c["cid"]):
        return {"waiting_for": "", "no_answer_because": ""}  # no longer worked on
    notes = read_json(cfg.data / "contracts" / c["cid"] / "unanswered.json", {})
    asked = {"spec", *cfg["llm"]["generators"], *cfg["llm"]["optimizers"]}  # not the models we no longer compare
    return {"waiting_for": ", ".join(missing_work(cfg, c)),
            "no_answer_because": "; ".join(f"{k}: {v['problem']} ({v['time']})" for k, v in notes.items()
                                           if k.split("+opt-")[-1].removeprefix("gen-") in asked)}


def _write_overview(cfg: Config) -> None:
    """repos.csv and contracts.csv: one row per repo / picked contract, for review in Excel."""
    from .common import write_csv
    repos, contracts = overview_rows(cfg)
    write_csv(cfg.reports / "repos.csv", repos)
    write_csv(cfg.reports / "contracts.csv", contracts)
