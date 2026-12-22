"""Puts all the study output into one Excel file: reports/study-report.xlsx.

Nothing is measured or calculated differently here. The numbers are the ones report.py already
made for the CSV files, so the workbook and the CSV files always agree. Cells hold plain values
(not Excel formulas), so the file also shows correctly in previews and on phones.
"""
from __future__ import annotations

import os
import time
from pathlib import Path

from .common import Config, log

FILE_NAME = "study-report.xlsx"
FONT = "Arial"
BLUE, INK2, HEAD, WARN = "1F5FA8", "666666", "E8F0FA", "FFE699"
FAILS, HUMAN = "FCE4D6", "E2EFDA"       # cell colours on the two gas sheets
TITLES = {"chatgpt_app": "ChatGPT", "chatgpt": "ChatGPT", "gptoss": "GPT-OSS (Groq)", "claude_sonnet": "Claude Sonnet",
          "claude_haiku": "Claude Haiku", "gemini_lite": "Gemini Flash-Lite", "gemini": "Gemini Flash", "grok_app": "Grok (xAI)"}
GAS_PCT = '+0.0"%";-0.0"%";0.0"%"'      # the CSV files store 12.5 for 12.5%
RATE = "0.0%"                            # the CSV files store 0.125 for 12.5%

FORMATS = {
    "compile_rate": RATE, "fully_correct_rate": RATE, "mean_pass_rate": RATE, "pass_rate": RATE,
    **{c: "#,##0" for c in ("deploy_gas", "deploy_size", "exec_gas", "exec_gas_human", "stars", "lines")},
}
WIDTHS = {"cid": 44, "repo_id": 32, "full_name": 32, "contract": 26, "url": 44, "commit": 14, "commit_date": 14,
          "variant": 32, "group": 24, "path": 40, "test_contracts": 40, "reason": 40, "error": 60, "queue_note": 40,
          "answer_from": 16, "answer_model": 26, "waiting_for": 40, "no_answer_because": 60,
          "source_model": 24, "optimizer_model": 24, "base_variant": 22}

CHARTS = [
    ("1_correctness_by_model.png", "How often each model's rewrite compiles and passes all tests",
     "Longer bars are better. n is the number of contracts the model was asked to rewrite."),
    ("2_ai_vs_human_gas.png", "Gas of correct AI rewrites compared with the human original",
     "Left of the 0 line means the AI version uses less gas. The orange line is the median, the box holds the "
     "middle half of the contracts."),
    ("3_optimization_effect.png", "What AI optimization changes, on human code and on AI code",
     "Negative means the optimized version uses less gas than the version it started from."),
]

COLUMNS = [
    ("variant", "Which version of the contract: human, gen-MODEL (rewritten by a model), or either one followed by "
                "+opt-MODEL (then optimized by a model)."),
    ("source / optimizer", "Who wrote the version, and which model optimized it (none = not optimized)."),
    ("status", "ok, compile_error, or no_code (the model gave no usable code)."),
    ("tests_total / tests_passed", "Tests the human version passes, and how many of those this version passes."),
    ("fully_correct", "TRUE when the version compiles and passes all of those tests."),
    ("error", "The compiler's first error message, for versions that do not compile."),
    ("deploy_gas / deploy_size", "Gas to deploy the contract, and its size in bytes. The gas is empty if Foundry does not "
                                 "report it, for example when another contract creates this one in the tests."),
    ("exec_gas / exec_gas_human", "Execution gas of this version and of the human version, over the same tests."),
    ("exec_tests_compared", "How many tests that execution gas covers."),
    ("..._vs_human_pct", "Change compared with the human original, in %. Filled in for incorrect versions too, "
                         "but those are not used in the medians or the gas charts."),
    ("..._vs_base_pct", "Change compared with the version before optimization, in %."),
    ("func_vs_human_pct", "Change in the summed median gas of the contract's functions, from the gas report. "
                          "Extra detail, not used in the summary."),
    ("on_list", "yes if the contract is on the study's verified list. Rows with no are left out of the summary."),
    ("compared", "yes if the models behind this version are the ones in config.toml. Rows with no are from an earlier "
                 "choice of models and are left out of the gas sheets, the summary and the charts."),
    ("answer_from", "API, the maker's own app (Claude Code, Codex, Grok Build), or pasted by hand from the model's website. For an "
                    "optimized version this is about the optimizing model."),
    ("answer_model", "The model that answered. For pasted answers, the name the person read on the website."),
    ("worker", "Who processed the repo."),
]


# ------------------------------------------------------------------ cells
def _clean(v):
    """A value Excel can store: no NaN, no numpy types, no control characters, not too long."""
    from openpyxl.cell.cell import ILLEGAL_CHARACTERS_RE
    if hasattr(v, "item"):
        v = v.item()
    if v is None or v != v:
        return None
    if isinstance(v, (bool, int, float)):
        return v
    return ILLEGAL_CHARACTERS_RE.sub("", str(v))[:32000]


def _put(ws, row, col, value, bold=False, color="191919", size=10, fill=None, fmt=None, wrap=False, align=None):
    from openpyxl.styles import Alignment, Font, PatternFill
    c = ws.cell(row, col)
    value = _clean(value)
    c.value = value
    if isinstance(value, str):
        c.data_type = "s"  # text from GitHub that starts with "=" must not become a formula
    c.font = Font(name=FONT, bold=bold, color=color, size=size)
    c.alignment = Alignment(wrap_text=wrap, vertical="top" if wrap else "center", horizontal=align)
    if fill:
        c.fill = PatternFill("solid", fgColor=fill)
    if fmt:
        c.number_format = fmt
    return c


def _sheet(wb, name, title, subtitle, note):
    """A new sheet with a title, one line of explanation and, for test data, a warning. Returns (ws, next row)."""
    ws = wb.create_sheet(name)
    ws.sheet_view.showGridLines = False
    ws.page_setup.orientation = "landscape"
    ws.page_setup.paperSize = ws.PAPERSIZE_A4
    ws.page_setup.fitToHeight = 0
    ws.sheet_properties.pageSetUpPr.fitToPage = True
    _put(ws, 1, 1, title, bold=True, size=14, color=BLUE)
    _put(ws, 2, 1, subtitle, color=INK2)
    row = 3
    if note:
        for col in range(1, 3 if name == "README" else 10):
            _put(ws, row, col, note if col == 1 else None, bold=True, fill=WARN)
        ws.sheet_properties.tabColor = "FFC000"
        row += 1
    return ws, row + 1


def _header(ws, row, names, wrap=False, right_from=999):
    for i, n in enumerate(names, 1):
        _put(ws, row, i, n, bold=True, fill=HEAD, wrap=wrap, align="right" if i >= right_from else "left")


def _table_sheet(wb, name, title, subtitle, note, columns, rows):
    """One CSV file as a sheet, with filter buttons and a header that stays visible."""
    from openpyxl.utils import get_column_letter
    ws, top = _sheet(wb, name, title, subtitle, note)
    if not rows:
        _put(ws, top, 1, "Nothing here yet.", color=INK2)
        return ws
    _header(ws, top, columns)
    for r, row in enumerate(rows, top + 1):
        for c, col in enumerate(columns, 1):
            _put(ws, r, c, row.get(col), fmt=GAS_PCT if col.endswith("_pct") else FORMATS.get(col))
    for c, col in enumerate(columns, 1):
        ws.column_dimensions[get_column_letter(c)].width = WIDTHS.get(col, max(12, len(col) + 5))
    ws.freeze_panes = ws.cell(top + 1, 2)
    ws.auto_filter.ref = f"A{top}:{get_column_letter(len(columns))}{top + len(rows)}"
    ws.print_title_rows = f"{top}:{top}"
    return ws


def _numbers(rows: list[dict]) -> list[dict]:
    """The list files are read as text; turn their number columns back into numbers."""
    out = []
    for r in rows:
        r = dict(r)
        for k in ("stars", "lines"):
            if str(r.get(k, "")).isdigit():
                r[k] = int(r[k])
        out.append(r)
    return out


# ------------------------------------------------------------------ sheets
def _progress(cfg: Config, df) -> list[tuple[str, int, str]]:
    from .common import LIST_VERSION
    from .filter_repos import queue_list
    from .queue import all_claims, download_failed
    ids = {r["repo_id"] for r in queue_list(cfg)}
    claims = [c for k, c in all_claims(cfg).items() if k in ids]
    count = {s: sum(c.get("status") == s for c in claims) for s in ("done", "claimed")}
    # skipped by an older version of the agent = not started (same rule as `team`)
    count["skipped"] = sum(c.get("status") == "skipped" and not download_failed(c)
                           and not (cfg.use_list and c.get("list") != LIST_VERSION)
                           for c in claims)
    n = cfg.list_contracts()
    of_repos = f"of {len(ids)} on the list"
    return [
        ("Repos finished", count["done"], of_repos),
        ("Repos in progress", count["claimed"], of_repos),
        ("Repos skipped", count["skipped"], of_repos),
        ("Contracts measured so far", df["cid"].nunique() if len(df) else 0,
         f"of {len(n)} on the list" if n else ""),
        ("Contract versions measured", len(df), "human, AI-written and AI-optimized versions together"),
    ]


def _summary_sheet(wb, cfg: Config, df, s, models, note):
    ws, r = _sheet(wb, "Summary", "Gas use of human-written and AI-written Solidity contracts",
                   f"Made on {time.strftime('%d %b %Y, %H:%M')} from the results collected so far. "
                   "How each number is measured is on the README sheet.", note)
    for col, w in zip("ABCDEFGHI", (30, 25, 15, 15, 15, 17, 19, 19, 19)):
        ws.column_dimensions[col].width = w

    _put(ws, r, 1, "Progress", bold=True, size=12, color=BLUE)
    for label, n, of in _progress(cfg, df):
        r += 1
        _put(ws, r, 1, label)
        _put(ws, r, 2, n, bold=True, fmt="#,##0", align="left")
        _put(ws, r, 3, of, color=INK2)
    r += 2
    if s is None or not len(s):
        _put(ws, r, 1, "No measurements yet, so there are no gas numbers to show.", bold=True)
        return

    ok = df[df["fully_correct"] == True]  # noqa: E712

    def block(r, title, group, who, last_cols):
        _put(ws, r, 1, title, bold=True, size=12, color=BLUE)
        rows = s[s["group"] == group]
        if not len(rows):
            _put(ws, r + 1, 1, "No results yet.", color=INK2)
            return r + 3
        heads = ["Model", "Model version", "Versions measured", "Compiles", "Passes all tests",
                 "Correct versions (used for gas)", "...of which have deployment gas"]
        _header(ws, r + 1, heads + [h for h, _ in last_cols], wrap=True, right_from=3)
        ws.row_dimensions[r + 1].height = 30
        r += 2
        for x in rows.to_dict("records"):
            mine = ok[(ok["group"] == group) & (ok["source"] == x["source"]) & (ok["optimizer"] == x["optimizer"])]
            cells = [(x[who], None), (models.get(x[who], ""), None), (x["versions"], "#,##0"),
                     (x["compile_rate"], RATE), (x["fully_correct_rate"], RATE),
                     (x["correct_versions_used_for_gas"], "#,##0"),
                     (int(mine["deploy_vs_human_pct"].notna().sum()), "#,##0")]
            cells += [(x[c], GAS_PCT) for _, c in last_cols]
            for i, (v, fmt) in enumerate(cells, 1):
                v = _clean(v)
                _put(ws, r, i, "n/a" if v is None else v, fmt=fmt, align="right" if i > 2 else None,
                     bold=i == 1)
            r += 1
        return r + 1

    _put(ws, r, 1, "Gas columns show the median change. Negative = less gas, positive = more gas. "
                   "Only versions that pass all tests count.", color=INK2)
    r += 2
    r = block(r, "1. AI rewrites compared with the human original", "AI-generated", "source",
              [("Deployment gas vs human", "median_deploy_vs_human_pct"),
               ("Execution gas vs human", "median_exec_vs_human_pct")])
    r = block(r, "2. Human code optimized by AI, compared with the human original", "human optimized by AI",
              "optimizer", [("Deployment gas vs human", "median_deploy_vs_human_pct"),
                            ("Execution gas vs human", "median_exec_vs_human_pct")])
    r = block(r, "3. AI code optimized by AI, compared with the same code before optimization",
              "AI optimized by AI", "optimizer",
              [("Deployment gas vs before", "median_deploy_vs_base_pct"),
               ("Execution gas vs before", "median_exec_vs_base_pct")])
    _put(ws, r, 1, "Each model's medians cover the contracts that model got right, so the models are not "
                   "judged on exactly the same contracts.", color=INK2)
    _put(ws, r + 1, 1, "A median over only a few correct versions says little. Check the count before quoting it.",
         color=INK2)


def _gas_sheet(wb, cfg: Config, name: str, title: str, subtitle: str, column: str, res, note) -> None:
    """One row per contract, one column per version: the gas itself, or why there is none."""
    from openpyxl.utils import get_column_letter
    ws, top = _sheet(wb, name, title, subtitle, note)
    top += 1
    written, optimizing = cfg["llm"]["generators"], cfg["llm"]["optimizers"]
    label = lambda m: TITLES.get(m, m)  # noqa: E731
    itself = [m for m in written if m in optimizing]
    blocks = [("Human code", [("human", "Original")]),
              ("Written by AI", [(f"gen-{m}", label(m)) for m in written]),
              ("Human code, optimized by", [(f"human+opt-{m}", label(m)) for m in optimizing]),
              ("AI code, optimized by the same AI", [(f"gen-{m}+opt-{m}", label(m)) for m in itself])]
    main = 1 + len(written) + len(optimizing)
    first = ["Repo", "Contract", "Filled in"]
    versions = [v for _, vs in blocks for v, _ in vs]

    got: dict[str, dict] = {}
    for x in res.to_dict("records") if len(res) else []:
        got.setdefault(x["cid"], {})[x["variant"]] = x
    from .common import LIST_VERSION
    from .queue import all_claims, download_failed
    repos = {r["repo_id"]: r["full_name"] for r in cfg.list_repos()}
    names = {c["cid"]: (repos.get(c["repo_id"], c["repo_id"]), c["contract"]) for c in cfg.list_contracts()}
    repo_of = {c["cid"]: c["repo_id"] for c in cfg.list_contracts()}
    empty = {}  # what an empty cell says, per repo
    for rid, claim in all_claims(cfg).items():
        if claim.get("status") == "claimed":
            empty[rid] = "in progress"
        elif claim.get("status") == "skipped" and not download_failed(claim) and claim.get("list") == LIST_VERSION:
            empty[rid] = "skipped"
    for cid, vs in got.items():
        if not cfg.use_list:
            x = next(iter(vs.values()))
            names[cid] = (x["repo_id"].replace("__", "/", 1), x["contract"])
    done = lambda cid: sum(v in got.get(cid, {}) for v in versions[:main])  # noqa: E731
    order = sorted(names, key=lambda c: (-done(c), names[c]))

    _put(ws, 3 + bool(note), 1, f"Interim results: {sum(done(c) > 0 for c in names)} of {len(names)} contracts started, "
                                f"{sum(done(c) == main for c in names)} with all {main} versions tried.", bold=True)

    def cell(cid, v):
        """(the gas or the reason there is none, colour)"""
        x = got.get(cid, {}).get(v)
        if x is None:
            base = got.get(cid, {}).get(v.partition("+opt-")[0]) if v.startswith("gen-") and "+opt-" in v else None
            if base is not None and not base["fully_correct"]:
                return "not optimized", None  # its own code fails tests, so it is not optimized
            return empty.get(repo_of.get(cid), "not run"), None
        if x["status"] == "no_code":
            return "no code", FAILS
        if not x["compiled"]:
            return "doesn't compile", FAILS
        if not x["fully_correct"]:
            return f"fails tests ({x['tests_passed']}/{x['tests_total']})", FAILS
        gas = _clean(x[column])
        return ("no deploy gas" if gas is None else gas), HUMAN if v == "human" else None

    c = len(first) + 1
    for head, vs in blocks:
        for i in range(len(vs)):
            _put(ws, top, c + i, head if i == 0 else None, bold=True, color=BLUE, fill=HEAD)
        c += len(vs)
    for c, head in enumerate(first + [h for _, vs in blocks for _, h in vs], 1):
        _put(ws, top + 1, c, head, bold=True, fill=HEAD, align="left" if c <= len(first) else "right")
        ws.column_dimensions[get_column_letter(c)].width = {1: 34, 2: 30, 3: 11}.get(c, 19)
    for r, cid in enumerate(order, top + 2):
        link = _put(ws, r, 1, names[cid][0], color="0563C1")
        link.hyperlink = f"https://github.com/{names[cid][0]}"
        link.font = link.font.copy(underline="single")
        _put(ws, r, 2, names[cid][1])
        _put(ws, r, 3, f"{done(cid)} of {main}")
        for c, v in enumerate(versions, len(first) + 1):
            value, fill = cell(cid, v)
            number = not isinstance(value, str)
            _put(ws, r, c, value, fmt="#,##0" if number else None, fill=fill, align="right",
                 color="191919" if number or fill else INK2)
    ws.freeze_panes = ws.cell(top + 2, len(first) + 2)
    ws.auto_filter.ref = f"A{top + 1}:{get_column_letter(len(first) + len(versions))}{top + 1 + len(order)}"
    ws.print_title_rows = f"{top}:{top + 1}"


def _charts_sheet(wb, made: list[Path], note):
    from openpyxl.drawing.image import Image
    from openpyxl.worksheet.pagebreak import Break
    ws, r = _sheet(wb, "Charts", "Charts", "Drawn from the same numbers as the Groups and Results sheets.", note)
    ws.sheet_format.defaultRowHeight = 15
    files = {p.name: p for p in made}
    for i, (name, title, text) in enumerate(CHARTS):
        if i:
            ws.row_breaks.append(Break(id=r - 1))  # each chart prints on its own page
        _put(ws, r, 1, title, bold=True, size=12, color=BLUE)
        _put(ws, r + 1, 1, text, color=INK2)
        if name not in files:
            _put(ws, r + 2, 1, "Not available yet: there are no results for this chart.")
            r += 5
            continue
        img = Image(str(files[name]))
        scale = min(1, 960 / img.width)
        img.width, img.height = round(img.width * scale), round(img.height * scale)
        ws.add_image(img, f"A{r + 2}")
        r += 2 + img.height // 20 + 3  # one row is 20 pixels high


def _readme_sheet(wb, cfg: Config, note):
    f = cfg["foundry"]
    ws, r = _sheet(wb, "README", "How each number is measured", "Plain-English notes for reading this file.", note)
    ws.column_dimensions["A"].width = 32
    ws.column_dimensions["B"].width = 110

    def part(r, title, rows):
        _put(ws, r, 1, title, bold=True, size=12, color=BLUE)
        for a, b in rows:
            r += 1
            _put(ws, r, 1, a, bold=True, wrap=True)
            _put(ws, r, 2, b, wrap=True)
            ws.row_dimensions[r].height = 14 * max(1, -(-len(b) // 105), -(-len(a) // 30)) + 3
        return r + 2

    r = part(r, "The sheets", [
        ("Summary", "Progress and the headline numbers."),
        ("Deployment gas", "One row per contract and one column per version: the human code, the code written by each "
                           "model, the human code optimized by each model, and each model's code optimized by itself."),
        ("Execution gas", "The same table for the gas of the tests. In both, 'Filled in' counts the human code plus the "
                          "two columns of every model. 'not run' = not started. 'in progress' = someone is "
                          "working on the repo. 'not optimized' = the model's own "
                          "code fails tests, so it is not optimized. 'no deploy gas' = Foundry reports none, for "
                          "example for a library or an abstract contract."),
        ("Charts", "The three charts of the study."),
        ("Groups", "Same as summary.csv: one row per group of versions."),
        ("Results", "Same as results.csv: one row per version of each contract."),
        ("Repos", "Same as repos.csv, followed by the repos on the list that have no results yet "
                  "(queue_status = not started)."),
        ("Contracts", "Same as contracts.csv, followed by the contracts on the list that have not been picked up yet. "
                      "The first column says whether each one is measured. waiting_for lists what is still missing, and "
                      "no_answer_because says why a model has not answered yet. That is not counted as a failure "
                      "of the model."),
    ])
    r = part(r, "The numbers", [
        ("Correct (passes all tests)", "The version compiles and passes every test that the human version passes. "
                                       "These are the repo's own tests that use the contract."),
        ("Deployment gas", "The gas to put the contract on the chain, from forge test --gas-report. Libraries and "
                           "abstract contracts cannot be deployed on their own, so they have none. Foundry also "
                           "reports none for a few normal contracts."),
        ("Execution gas", "The gas of each test, added up over the tests that pass in both versions, so a broken "
                          "function never looks cheaper. It includes the gas used by the test code itself, which is "
                          "the same for every version."),
        ("Change in %", "(new gas - old gas) / old gas. Negative means the new version uses less gas."),
        ("Median", "The middle value when all contracts are put in order. Half are lower, half are higher."),
        ("Which versions count", "The gas medians and gas charts only use correct versions. The compile and pass "
                                 "rates use all versions."),
        ("Fuzz tests", f"Tests with random inputs use a fixed seed ({f['fuzz_seed']}) and {f['fuzz_runs']} runs, so "
                       "runs are repeatable. Their gas is the median over those runs."),
        ("AI code optimized by AI", "By default, AI code is only optimized if it passed the tests first."),
        ("Tool version", f"Everything is measured with Foundry {f.get('version', '')}. Versions measured with a "
                         "different Foundry than the human version are left out."),
    ])
    part(r, "Columns on the Results sheet", COLUMNS)


def write_workbook(cfg: Config, res, df, s, made: list[Path], models: dict) -> Path | None:
    """res = everything in results.csv, df = the rows the summary uses, s = summary.csv (None if empty)."""
    try:
        from openpyxl import Workbook
        import PIL  # noqa: F401  (needed for the chart images)
    except ImportError:
        log(f"{FILE_NAME} was NOT made: a Python package is missing. "
            "Run 'pip install -r requirements.txt' and then 'python agent.py report' again.")
        return None
    note = getattr(cfg, "test_note", "")
    wb = Workbook()
    wb.remove(wb.active)
    how = ("Gas is shown for versions that pass all tests; other cells say why there is none (see README). "
           "Contracts with the most results come first.")
    _gas_sheet(wb, cfg, "Deployment gas", "Deployment gas of every version", how, "deploy_gas", res, note)
    _gas_sheet(wb, cfg, "Execution gas", "Execution gas of every version (all tests of the contract added up)", how,
               "exec_gas", res, note)
    _summary_sheet(wb, cfg, df, s, models, note)
    _charts_sheet(wb, made, note)
    _readme_sheet(wb, cfg, note)

    has = s is not None and len(s)
    _table_sheet(wb, "Groups", "Results per group", "Same as summary.csv. Rates are shares of all versions; "
                 "medians use correct versions only.", note, list(s.columns) if has else [],
                 s.to_dict("records") if has else [])
    first = ["repo_id", "contract", "group", "variant", "source", "optimizer"]
    cols = first + [c for c in res.columns if c not in first and c != "cid"] + ["cid"] if len(res) else []
    _table_sheet(wb, "Results", "Every version of every contract", "Same as results.csv. The columns are "
                 "explained on the README sheet.", note, cols, res.to_dict("records") if len(res) else [])

    from .report import overview_rows
    repos, contracts = overview_rows(cfg)
    seen = {r["repo_id"] for r in repos}
    repos += [{**r, "queue_status": "not started"} for r in _numbers(cfg.list_repos()) if r["repo_id"] not in seen]
    # a claimed repo can be missing from data/repos while someone is still building it
    from .queue import all_claims
    claims = all_claims(cfg)
    for r in repos:
        c = claims.get(r["repo_id"], {})
        if r["repo_id"] not in seen and c.get("status") == "claimed":
            r.update(queue_status="claimed", worker=c.get("worker", ""))
    _table_sheet(wb, "Repos", "Repos in the study", "Same as repos.csv, plus the listed repos that have no results "
                 "yet.", note, _columns(repos, ["full_name", "queue_status", "worker"]), repos)

    measured = set(res["cid"]) if len(res) else set()
    seen = {c["cid"] for c in contracts}
    contracts += [c for c in _numbers(cfg.list_contracts()) if c["cid"] not in seen]
    contracts = [{**c, "measured": "yes" if c["cid"] in measured else "not yet"} for c in contracts]
    _table_sheet(wb, "Contracts", "Contracts in the study", "Same as contracts.csv, plus the listed contracts that "
                 "have not been picked up yet.", note, _columns(contracts, ["measured", "repo_id", "contract"]),
                 contracts)

    out = cfg.reports / FILE_NAME
    tmp = out.with_suffix(".tmp")
    wb.save(tmp)
    try:
        os.replace(tmp, out)
    except PermissionError:  # Windows locks a file that is open in Excel
        tmp.unlink(missing_ok=True)
        log(f"{out} was NOT updated because it is open in another program. Close it in Excel and run this again.")
        return None
    return out


def _columns(rows: list[dict], first: list[str]) -> list[str]:
    cols = list(dict.fromkeys(k for r in rows for k in r))
    return [c for c in first if c in cols] + [c for c in cols if c not in first]
