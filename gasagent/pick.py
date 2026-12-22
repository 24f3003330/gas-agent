"""Stage 2: pick 1-2 core contracts per repo, the ones the repo's tests exercise most."""
from __future__ import annotations

import re
from pathlib import Path

from .common import LIST_VERSION, Config, log, read_json, run, write_json
from .filter_repos import clone
from .solidity import (declarations, count_lines, forge_paths, test_contracts_in, interface_skeleton,
                       is_inherited)

FIELDS = ["cid", "repo_id", "full_name", "commit", "contract", "path", "lines",
          "test_files", "test_contracts", "baseline_tests", "include"]
SKIP_DIRS = ("interface", "interfaces", "mock", "mocks", "test", "tests", "script", "scripts",
             "lib", "node_modules", "examples", "example")


def pick_for_repo(cfg: Config, repo: dict) -> list[dict]:
    dest = cfg.repo_dir(repo["repo_id"])
    ok, reason = clone(cfg, repo["url"] + ".git", dest, repo["commit"])
    if not ok:
        log(f"  cannot clone: {reason}")
        return []
    src_dir, test_dir = forge_paths(cfg, dest)
    src_root, test_root = dest / src_dir, dest / test_dir
    if not src_root.exists() or not test_root.exists():
        return []
    test_files = [p for p in test_root.rglob("*.sol")]
    test_text = {p: p.read_text(encoding="utf-8", errors="replace") for p in test_files}
    baseline = read_json(cfg.data / "baseline" / f"{repo['repo_id']}.json", {"tests": {}})
    passing_suites = {}
    for tid, v in baseline["tests"].items():
        if v["ok"]:
            suite = tid.split("::")[0].rpartition(":")[2]
            passing_suites[suite] = passing_suites.get(suite, 0) + 1

    cands = []
    for f in src_root.rglob("*.sol"):
        rel_parts = [p.lower() for p in f.relative_to(src_root).parts[:-1]]
        if any(p in SKIP_DIRS for p in rel_parts) or re.match(r"^(I[A-Z]|Mock)", f.name):
            continue
        src = f.read_text(encoding="utf-8", errors="replace")
        decls = declarations(src)
        main = [n for k, n in decls if k == "contract"]
        if len(main) != 1:
            continue  # need exactly one concrete contract per file, so the file can be swapped
        name = main[0]
        lines = count_lines(src)
        if not (cfg["pick"]["min_lines"] <= lines <= cfg["pick"]["max_lines"]):
            continue
        pat = re.compile(rf"\b{re.escape(name)}\b")
        using = [p for p, t in test_text.items() if pat.search(t)]
        if not using:
            continue
        suites = [s for s in test_contracts_in(using) if s in passing_suites]
        n_tests = sum(passing_suites[s] for s in suites)
        if n_tests == 0:
            continue
        cands.append({
            "cid": f"{repo['repo_id']}__{name}",
            "repo_id": repo["repo_id"], "full_name": repo["full_name"], "commit": repo["commit"],
            "contract": name, "path": f.relative_to(dest).as_posix(), "lines": lines,
            "test_files": ";".join(p.relative_to(dest).as_posix() for p in using),
            "test_contracts": ";".join(sorted(set(suites))),
            "baseline_tests": n_tests, "include": "yes",
            "_score": n_tests * 10 + lines / 20,
        })
    cands.sort(key=lambda c: -c["_score"])
    chosen = cands[: cfg["pick"]["per_repo"]]
    for c in chosen:
        d = cfg.contract_dir(c["cid"])
        src = (dest / c["path"]).read_text(encoding="utf-8")
        (d / "original.sol").write_text(src, encoding="utf-8")
        (d / "interface.txt").write_text(interface_skeleton(src, c["contract"]), encoding="utf-8")
    return chosen


def pick_from_list(cfg: Config, repo: dict, listed: list[dict]) -> list[dict]:
    """The contracts the verified list names for this repo. Contracts picked by an older version of
    the agent stay too if a model has already answered for them, so no finished work is lost."""
    dest = cfg.repo_dir(repo["repo_id"])
    ok, reason = clone(cfg, repo["url"] + ".git", dest, repo["commit"])
    if not ok:
        log(f"  cannot clone: {reason}")
        return []
    dest = cfg.project_dir(repo["repo_id"])
    baseline = read_json(cfg.data / "baseline" / f"{repo['repo_id']}.json", {"tests": {}})
    passing: dict[str, int] = {}
    for tid, v in baseline["tests"].items():
        if v["ok"]:
            suite = tid.split("::")[0].rpartition(":")[2]
            passing[suite] = passing.get(suite, 0) + 1
    names = run(["git", "ls-files", "*.sol"], cwd=dest)[1].splitlines()
    files = [dest / n for n in names if (dest / n).is_file()]
    before = {r["cid"]: r for r in read_json(cfg.picked_json(repo["repo_id"]), [])}
    rows = []
    for c in listed:
        d = cfg.contract_dir(c["cid"])
        answered = any((d / "gen").glob("*")) if (d / "gen").exists() else False
        old = before.pop(c["cid"], None)
        internals = c["kind"] != "contract" or is_inherited(c["contract"], [f for f in files if f != dest / c["path"]])
        if answered:  # keep the prompts these answers came from
            internals = bool(old) and old.get("internals") == "yes"
        else:
            src = (dest / c["path"]).read_text(encoding="utf-8")
            (d / "original.sol").write_text(src, encoding="utf-8")
            skeleton, f = interface_skeleton(src, c["contract"], internals), d / "interface.txt"
            asked_before = bool(old) and old.get("internals", "no") == ("yes" if internals else "no")
            if not asked_before or not f.exists() or f.read_text(encoding="utf-8") != skeleton:
                f.write_text(skeleton, encoding="utf-8")
                (d / "spec.md").unlink(missing_ok=True)  # written for a different prompt
        rows.append({
            "cid": c["cid"], "repo_id": repo["repo_id"], "full_name": repo["full_name"], "commit": repo["commit"],
            "contract": c["contract"], "path": c["path"], "lines": int(c["lines"]), "kind": c["kind"],
            "internals": "yes" if internals else "no", "test_contracts": c["test_contracts"],
            "baseline_tests": sum(passing.get(s, 0) for s in c["test_contracts"].split(";")),
            "include": "yes", "list": LIST_VERSION})
    for r in before.values():
        gen = cfg.contract_dir(r["cid"]) / "gen"
        if gen.exists() and any(gen.glob("*")):
            rows.append({**r, "list": LIST_VERSION})
    return rows


def pick(cfg: Config, only: set[str] | None = None) -> None:
    repos = [r for r in cfg.all_repos() if r["status"] == "ok" and r.get("include", "yes") == "yes"
             and (only is None or r["repo_id"] in only)]
    for r in repos:
        listed = cfg.list_contracts(r["repo_id"])
        old = read_json(cfg.picked_json(r["repo_id"]))
        if old is not None and (not listed or (old and all(c.get("list") == LIST_VERSION for c in old))):
            continue
        log(f"picking from {r['full_name']} ...")
        chosen = pick_from_list(cfg, r, listed) if listed else pick_for_repo(cfg, r)
        for c in chosen:
            c.pop("_score", None)
            log(f"  -> {c['contract']} ({c['lines']} lines, {c['baseline_tests']} tests)")
        if not chosen:
            log("  no suitable contract (needs one concrete contract per file, tested, right size)")
        write_json(cfg.picked_json(r["repo_id"]), chosen)
