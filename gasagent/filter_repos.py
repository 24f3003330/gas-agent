"""Stage 1b: clone candidates, check they build and their tests pass, pin the commit."""
from __future__ import annotations

import shutil
import time
from pathlib import Path

from .common import Config, log, read_csv, read_json, run, write_json, first_error, remove_tree
from .solidity import forge_test

FIELDS = ["repo_id", "full_name", "url", "stars", "commit", "commit_date", "status", "reason",
          "tests_passed", "tests_failed", "minutes", "include"]


def clone(cfg: Config, url: str, dest: Path, commit: str = "") -> tuple[bool, str]:
    """Clone `url` into `dest` and check out `commit` (with submodules at that commit)."""
    fresh = not (dest / ".git").exists()
    if fresh:
        dest.parent.mkdir(parents=True, exist_ok=True)
        code, _, err = run(["git", "clone", "--depth", "1", url, str(dest)], timeout=600)
        if code != 0:
            remove_tree(dest)
            return False, "clone failed: " + first_error(err)
    head = run(["git", "rev-parse", "HEAD"], cwd=dest)[1].strip()
    if commit and head != commit:
        run(["git", "fetch", "--depth", "1", "origin", commit], cwd=dest, timeout=600)
        code, _, err = run(["git", "checkout", "-q", "--force", commit], cwd=dest)
        if code != 0:
            return False, "pinned commit not found: " + first_error(err)
    elif not fresh:
        return True, ""
    code, _, err = run(["git", "submodule", "update", "--init", "--recursive", "--depth", "1"],
                       cwd=dest, timeout=1200)
    if code != 0:
        # some repos pin submodule commits that a shallow fetch cannot reach
        code, _, err = run(["git", "submodule", "update", "--init", "--recursive"], cwd=dest, timeout=1800)
        if code != 0:
            return False, "submodules failed: " + first_error(err)
    return True, ""


def install_deps(cfg: Config, repo: Path) -> str:
    """Return '' if OK, else a reason the repo cannot be built."""
    toml = (repo / "foundry.toml").read_text(encoding="utf-8", errors="replace")
    if (repo / "soldeer.lock").exists() or "[dependencies]" in toml:
        code, _, err = run([cfg.forge(), "soldeer", "install"], cwd=repo, timeout=900, env=cfg.forge_env())
        if code != 0:
            return "soldeer install failed: " + first_error(err)
    remap = toml
    if (repo / "remappings.txt").exists():
        remap += (repo / "remappings.txt").read_text(encoding="utf-8", errors="replace")
    if "node_modules" in remap and not (repo / "node_modules").exists():
        if not cfg["filter"]["run_npm_install"]:
            return "needs npm packages (set run_npm_install = true to try)"
        npm = shutil.which("npm")
        if not npm:
            return "needs npm packages but npm is not installed"
        code, _, err = run([npm, "install", "--ignore-scripts", "--no-audit", "--no-fund"], cwd=repo, timeout=1200)
        if code != 0:
            return "npm install failed: " + first_error(err)
    return ""


def check_repo(cfg: Config, cand: dict) -> dict:
    t0 = time.time()
    row = {k: cand.get(k, "") for k in ("repo_id", "full_name", "url", "stars", "commit", "commit_date")}
    row.update(status="fail", reason="", tests_passed=0, tests_failed=0, include="no")
    if not cand.get("commit"):
        row["reason"] = "no commit before the AI cutoff"
        return row
    dest = cfg.repo_dir(cand["repo_id"])
    ok, reason = clone(cfg, cand["url"] + ".git", dest, cand["commit"])
    if not ok:
        row["reason"] = reason
        return row
    row["commit"] = run(["git", "rev-parse", "HEAD"], cwd=dest)[1].strip()
    reason = install_deps(cfg, dest)
    if reason:
        row["reason"] = reason
        return row
    code, out, err = run([cfg.forge(), "build"], cwd=dest, timeout=cfg["filter"]["build_timeout"],
                         env=cfg.forge_env())
    if code != 0:
        row["reason"] = "build failed: " + first_error(out + "\n" + err)
        return row
    res = forge_test(cfg, dest)
    if not res["compiled"]:
        row["reason"] = "tests failed to compile: " + res["error"]
        return row
    passed = [t for t, v in res["tests"].items() if v["ok"]]
    row["tests_passed"] = len(passed)
    row["tests_failed"] = len(res["tests"]) - len(passed)
    write_json(cfg.data / "baseline" / f"{cand['repo_id']}.json", res)
    if len(passed) < cfg["filter"]["min_passing_tests"]:
        row["reason"] = f"only {len(passed)} passing tests"
        return row
    row["status"] = "ok"
    row["include"] = "yes"
    row["minutes"] = round((time.time() - t0) / 60, 1)
    return row


def queue_list(cfg: Config) -> list[dict]:
    return [c for c in read_csv(cfg.candidates_csv) if c["has_foundry"] == "yes" and c["has_test_dir"] == "yes"]


def filter_one(cfg: Config, c: dict, delete_failed: bool = True) -> dict:
    """Build + test one candidate (skipped if already done). Saves data/repos/<id>.json."""
    old = read_json(cfg.repo_json(c["repo_id"]))
    if old:
        return old
    log(f"checking {c['full_name']} @ {c.get('commit', '')[:8]} ...")
    row = check_repo(cfg, c)
    write_json(cfg.repo_json(c["repo_id"]), row)
    if row["status"] == "ok":
        log(f"  OK  {row['tests_passed']} tests pass")
    else:
        log(f"  skip: {row['reason'][:150]}")
        if delete_failed:
            remove_tree(cfg.repo_dir(c["repo_id"]))
    return row


def filter_repos(cfg: Config, only: set[str] | None = None) -> None:
    cands = queue_list(cfg)
    if not cands:
        log("No candidates yet. Run: python agent.py build-list")
        return
    target = cfg["filter"]["target_repos"]
    good = sum(1 for r in cfg.all_repos() if r["status"] == "ok")
    for c in cands:
        if only is not None and c["repo_id"] not in only:
            continue
        if only is None and good >= target:
            break
        if cfg.repo_json(c["repo_id"]).exists():
            continue
        if filter_one(cfg, c)["status"] == "ok":
            good += 1
    log(f"{good} usable repos so far")
