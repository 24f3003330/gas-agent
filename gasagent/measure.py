"""Stages 4 and 5b: swap each version of a contract into its repo, run the repo's tests, record gas."""
from __future__ import annotations

import hashlib
import time
from pathlib import Path

from .common import Config, log, read_json, write_json
from .filter_repos import clone, install_deps
from .generate import contracts
from .solidity import count_lines, forge_gas_report, forge_test


def variants(d: Path) -> list[tuple[str, Path]]:
    """All versions of one contract: human, gen-<model>, <base>+opt-<model>."""
    out = [("human", d / "original.sol")]
    for f in sorted((d / "gen").glob("*")) if (d / "gen").exists() else []:
        if f.name.endswith(".sol"):
            out.append((f"gen-{f.stem}", f))
        elif f.name.endswith(".failed.txt"):
            out.append((f"gen-{f.name[:-len('.failed.txt')]}", f))
    for f in sorted((d / "opt").glob("*")) if (d / "opt").exists() else []:
        stem = f.name[:-len(".failed.txt")] if f.name.endswith(".failed.txt") else f.stem
        if not (f.name.endswith(".sol") or f.name.endswith(".failed.txt")):
            continue
        base, _, by = stem.partition("__by__")
        out.append((f"{base}+opt-{by}", f))
    return out


def split_variant(v: str) -> tuple[str, str]:
    """'gen-groq+opt-gemini' -> ('groq', 'gemini'); 'human' -> ('human', 'none')."""
    base, _, opt = v.partition("+opt-")
    source = "human" if base == "human" else base[len("gen-"):]
    return source, (opt or "none")


def _sha(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()[:16]


def measure_contract(cfg: Config, row: dict, force: bool = False) -> int:
    d = cfg.contract_dir(row["cid"])
    repo = cfg.repo_dir(row["repo_id"])
    url = (read_json(cfg.repo_json(row["repo_id"]), {}).get("url") or f"https://github.com/{row['full_name']}") + ".git"
    ok, reason = clone(cfg, url, repo, row["commit"])
    if not ok:
        log(f"  cannot clone {row['full_name']}: {reason}")
        return 0
    listed = cfg.list_repo(row["repo_id"])
    if listed:  # the work folder may have been deleted since the packages were installed
        reason = install_deps(cfg, repo, listed)
        if reason:
            log(f"  {row['full_name']}: {reason}")
            return 0
        repo = cfg.project_dir(row["repo_id"])
    target = repo / row["path"]
    original = (d / "original.sol").read_text(encoding="utf-8")
    suites = [s for s in row["test_contracts"].split(";") if s]
    target.write_text(original, encoding="utf-8")  # undo any half-finished earlier run

    done = 0
    human_scope: set[str] | None = None
    for variant, path in variants(d):
        mfile = d / "measure" / f"{variant}.json"
        source, optimizer = split_variant(variant)
        code = path.read_text(encoding="utf-8") if path.suffix == ".sol" else ""
        old = read_json(mfile)
        if old and not force and old.get("code_sha") == _sha(code) \
                and (old.get("forge") == cfg.forge_version() or not row.get("list")):
            if variant == "human":
                human_scope = set(old.get("scope", []))
            continue
        if variant != "human" and human_scope is None:
            log("  human version has no measurement; skipping this contract")
            return done
        rec = {"cid": row["cid"], "repo_id": row["repo_id"], "contract": row["contract"],
               "variant": variant, "source": source, "optimizer": optimizer,
               "forge": cfg.forge_version(), "code_sha": _sha(code), "lines": count_lines(code) if code else 0,
               "measured_at": time.strftime("%Y-%m-%d %H:%M:%S")}
        if not code:
            rec.update(status="no_code", compiled=False, tests_total=len(human_scope or []),
                       tests_passed=0, fully_correct=False)
            write_json(mfile, rec)
            continue
        t0 = time.time()
        try:
            target.write_text(code, encoding="utf-8")
            res = forge_test(cfg, repo, suites)
            gas = None
            if res["compiled"] and cfg["foundry"]["gas_report"]:
                gas = forge_gas_report(cfg, repo, row["contract"], row["path"], suites)
        finally:
            target.write_text(original, encoding="utf-8")
        tests = res["tests"]
        if variant == "human":
            human_scope = {t for t, v in tests.items() if v["ok"]}
            rec["scope"] = sorted(human_scope)
        passed = {t for t in human_scope if tests.get(t, {}).get("ok")}
        rec.update(
            status="ok" if res["compiled"] else "compile_error",
            compiled=res["compiled"], error=res["error"],
            tests_total=len(human_scope), tests_passed=len(passed),
            fully_correct=bool(res["compiled"] and human_scope and passed == human_scope),
            test_gas={t: tests[t]["gas"] for t in passed if tests[t]["gas"] is not None},
            deploy_gas=(gas or {}).get("deploy_gas"), deploy_size=(gas or {}).get("deploy_size"),
            functions=(gas or {}).get("functions", {}),
            seconds=round(time.time() - t0, 1))
        write_json(mfile, rec)
        done += 1
        msg = "compile error" if not res["compiled"] else f"{len(passed)}/{len(human_scope)} tests"
        gas_text = f"deploy gas {rec['deploy_gas']:,}" if rec["deploy_gas"] else "no deploy gas reported"
        log(f"  {variant:<34} {msg:<16} {gas_text if res['compiled'] else ''}".rstrip())
        if variant == "human" and not human_scope:
            log("  no passing tests for the human version here; skipping this contract")
            return done
    return done


def measure(cfg: Config, force: bool = False, only: set[str] | None = None) -> None:
    rows = contracts(cfg, only)
    total = 0
    for i, r in enumerate(rows, 1):
        log(f"[{i}/{len(rows)}] {r['cid']}")
        total += measure_contract(cfg, r, force)
    log(f"done: {total} new measurements. Next: python agent.py report")
