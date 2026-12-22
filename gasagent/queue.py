"""Shared work queue for a team, kept in a git repository (e.g. a private GitHub repo).

- list/repos.csv, contracts.csv   the verified list of repos and contracts, in processing order
- data/queue/claims/<repo>.json   who is working on a repo, and its state
- data/repos, data/picked, data/baseline, data/contracts
                                  results, one file or folder per repo/contract

Everyone only writes files for the repos they claimed, so git never has to merge the same
file from two people. Claiming is safe: a claim is a git push, and if two people push at the
same moment, git rejects the second push and that person simply claims different repos.
"""
from __future__ import annotations

import os
import time
from datetime import datetime, timezone

from .common import LIST_VERSION, Config, log, read_json, run, write_json

STATES = ("claimed", "done", "skipped", "released")


class GitError(Exception):
    pass


# ------------------------------------------------------------------ git helpers
def _git(cfg: Config, *args: str, timeout: int = 300):
    return run(["git", *args], cwd=cfg.path.parent, timeout=timeout)


def ensure_repo(cfg: Config) -> None:
    code, out, _ = _git(cfg, "rev-parse", "--show-toplevel")
    if code != 0:
        raise SystemExit("This folder is not a git clone of your team repository. See GUIDE.md, 'Team setup'.")
    code, out, _ = _git(cfg, "remote")
    if not out.strip():
        raise SystemExit("This git repository has no remote. See GUIDE.md, 'Team setup'.")


def worker_name(cfg: Config) -> str:
    name = os.environ.get("WORKER_NAME", "").strip()
    if not name:
        name = _git(cfg, "config", "user.name")[1].strip()
    if not name:
        raise SystemExit("Set WORKER_NAME=YourName in .env (or run: git config --global user.name \"Your Name\")")
    return name


def sync(cfg: Config) -> None:
    code, out, err = _git(cfg, "pull", "--rebase", "--autostash", timeout=600)
    if code != 0:
        _git(cfg, "rebase", "--abort")
        raise GitError("git pull failed: " + (err or out).strip()[:300])


def _rel(cfg: Config, p) -> str:
    return os.path.relpath(p, cfg.path.parent).replace("\\", "/")


def commit_and_push(cfg: Config, paths: list, message: str) -> bool:
    """Commit the given files/folders and push. Retries after pulling others' work."""
    rels = [_rel(cfg, p) for p in paths if os.path.exists(p)]
    if not rels:
        return True
    _git(cfg, "add", "--all", "--", *rels)
    code, _, _ = _git(cfg, "diff", "--cached", "--quiet")
    if code == 0:
        return True  # nothing changed
    code, out, err = _git(cfg, "commit", "-q", "-m", message, "--", *rels)
    if code != 0:
        raise GitError("git commit failed: " + (err or out).strip()[:300])
    for attempt in range(6):
        code, _, err = _git(cfg, "push", "-q", timeout=600)
        if code == 0:
            return True
        time.sleep(2 + attempt * 3)
        sync(cfg)
    raise GitError("git push kept failing: " + err.strip()[:300])


# ------------------------------------------------------------------ claims
def _now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _age_hours(stamp: str) -> float:
    try:
        t = datetime.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    except (TypeError, ValueError):
        return 1e9
    return (datetime.now(timezone.utc) - t).total_seconds() / 3600


def claim_file(cfg: Config, repo_id: str):
    return cfg.claims_dir / f"{repo_id}.json"


def all_claims(cfg: Config) -> dict[str, dict]:
    return {f.stem: read_json(f) for f in cfg.claims_dir.glob("*.json")}


def is_free(cfg: Config, claim: dict | None, me: str) -> bool:
    if claim is None or claim.get("status") == "released":
        return True
    if claim.get("status") == "skipped" and cfg.use_list and claim.get("list") != LIST_VERSION:
        return True  # an older version of the agent could not use this repo, but it is on the list
    if claim.get("status") == "claimed" and claim.get("worker") != me:
        return _age_hours(claim.get("updated_at", "")) > cfg["queue"]["stale_hours"]
    return False


def claim(cfg: Config, n: int, me: str) -> list[dict]:
    """Claim the next n free repos of the master list for `me`."""
    from .filter_repos import has_npm, queue_list
    skip_node = not has_npm()
    for attempt in range(6):
        sync(cfg)
        claims = all_claims(cfg)
        pick = [c for c in queue_list(cfg) if is_free(cfg, claims.get(c["repo_id"]), me)
                and not (skip_node and c.get("packages") == "yes")][:n]
        if not pick:
            return []
        written = []
        for c in pick:
            f = claim_file(cfg, c["repo_id"])
            old = claims.get(c["repo_id"])
            note = f"taken over from {old['worker']} (stale)" if old and old.get("worker") not in (None, me) else ""
            write_json(f, {"repo_id": c["repo_id"], "full_name": c["full_name"], "worker": me,
                           "status": "claimed", "claimed_at": _now(), "updated_at": _now(), "note": note, "list": LIST_VERSION})
            written.append((f, old is not None))
        rels = [_rel(cfg, f) for f, _ in written]
        _git(cfg, "add", "--", *rels)
        _git(cfg, "commit", "-q", "-m", f"claim: {me} takes {len(pick)} repos", "--", *rels)
        code, _, err = _git(cfg, "push", "-q", timeout=600)
        if code == 0:
            return pick
        # someone else pushed first: undo our claim commit and try again with fresh data
        log("someone else claimed at the same moment, retrying ...")
        _git(cfg, "reset", "-q", "--mixed", "HEAD~1")
        for f, existed in written:
            if existed:
                _git(cfg, "checkout", "--", _rel(cfg, f))
            else:
                f.unlink(missing_ok=True)
        time.sleep(2 + attempt * 2)
    raise GitError("could not claim repos after several tries; run again in a minute")


def set_claim(cfg: Config, repo_id: str, status: str, note: str = "") -> None:
    f = claim_file(cfg, repo_id)
    c = read_json(f, {})
    c.update(status=status, updated_at=_now(), note=note, list=LIST_VERSION)
    write_json(f, c)


# ------------------------------------------------------------------ what is still missing
def missing_work(cfg: Config, row: dict) -> list[str]:
    """Steps still open for one contract (empty list = finished)."""
    from .measure import variants
    d = cfg.contract_dir(row["cid"])
    out = []
    if not (d / "spec.md").exists():
        return ["spec"]
    l = cfg["llm"]
    for g in l["generators"]:
        if not ((d / "gen" / f"{g}.sol").exists() or (d / "gen" / f"{g}.failed.txt").exists()):
            out.append(f"generate:{g}")
    for v, _ in variants(d):
        if not (d / "measure" / f"{v}.json").exists():
            out.append(f"measure:{v}")
    human = read_json(d / "measure" / "human.json")
    if human is not None and not human.get("tests_total"):
        return []  # human version has no passing tests here: nothing more to do
    for o in l["optimizers"]:
        bases = ["human"] + [f"gen-{g}" for g in l["generators"] if l["optimize_ai"] == "all" or g == o]
        for b in bases:
            if b != "human":
                m = read_json(d / "measure" / f"{b}.json")
                if m is None:
                    out.append(f"measure:{b}")
                    continue
                if not m.get("fully_correct"):
                    continue
            f = d / "opt" / f"{b}__by__{o}.sol"
            if not (f.exists() or f.with_suffix(".failed.txt").exists()):
                out.append(f"optimize:{b} by {o}")
    return list(dict.fromkeys(out))


def _summarize(missing: list[str]) -> str:
    kinds: dict[str, int] = {}
    for m in missing:
        who = m.split(" by ")[-1] if " by " in m else m.split(":")[-1]
        key = f"{m.split(':')[0]} ({who})"
        kinds[key] = kinds.get(key, 0) + 1
    return ", ".join(f"{k} x{v}" for k, v in kinds.items())


# ------------------------------------------------------------------ one repo, start to finish
def process_repo(cfg: Config, cand: dict) -> tuple[str, str, list]:
    """Run every stage for one repo. Returns (status, note, paths to commit)."""
    from . import generate, measure, pick
    from .filter_repos import filter_one
    rid = cand["repo_id"]
    only = {rid}
    paths = [cfg.repo_json(rid), cfg.picked_json(rid), cfg.data / "baseline" / f"{rid}.json"]
    row = filter_one(cfg, cand)
    if row["status"] != "ok":
        return "skipped", row["reason"][:200], paths
    pick.pick(cfg, only)
    rows = generate.contracts(cfg, only)
    paths += [cfg.contract_dir(r["cid"]) for r in rows]
    if not rows:
        return "skipped", "no suitable contract", paths
    generate.make_specs(cfg, only)
    generate.generate(cfg, only=only)
    measure.measure(cfg, only=only)
    generate.optimize(cfg, only=only)
    measure.measure(cfg, only=only)
    missing = [m for r in rows for m in missing_work(cfg, r)]
    if not missing:
        return "done", f"{len(rows)} contracts", paths
    return "claimed", "waiting for: " + _summarize(missing), paths


def run_queue(cfg: Config, n: int) -> None:
    ensure_repo(cfg)
    cfg.require_forge()
    me = worker_name(cfg)
    sync(cfg)
    from .filter_repos import has_npm, queue_list
    by_id = {c["repo_id"]: c for c in queue_list(cfg)}
    mine = [rid for rid, c in all_claims(cfg).items()
            if c.get("worker") == me and rid in by_id and (
                c.get("status") == "claimed"
                # finished with an older version: measure again with the right Foundry, add listed contracts
                or (cfg.use_list and c.get("status") == "done" and c.get("list") != LIST_VERSION))]
    if mine:
        log(f"{me}: continuing {len(mine)} unfinished repos first")
    new = claim(cfg, max(0, n - len(mine)), me) if n > len(mine) else []
    if new:
        log(f"{me}: claimed {len(new)} new repos: " + ", ".join(c["full_name"] for c in new))
    todo = [by_id[r] for r in mine] + new
    if not has_npm() and any(c.get("packages") == "yes" for c in by_id.values()):
        log("Node.js is not installed here, so repos that need it are left for teammates who have it.")
    if not todo:
        log("Nothing left to claim. Everything in the list is done or being worked on.")
        return
    waiting = 0
    for i, cand in enumerate(todo, 1):
        log(f"===== [{i}/{len(todo)}] {cand['full_name']} =====")
        status, note, paths = process_repo(cfg, cand)
        set_claim(cfg, cand["repo_id"], status, note)
        commit_and_push(cfg, paths + [claim_file(cfg, cand["repo_id"])],
                        f"{me}: {cand['full_name']} {status}")
        log(f"  -> {status}: {note}")
        waiting += status == "claimed"
    if waiting:
        log(f"{waiting} repos are waiting (for copy-paste answers or a daily quota). "
            "Paste the answers (python agent.py paste chatgpt_web / claude_web), then run again.")


def release(cfg: Config) -> None:
    ensure_repo(cfg)
    me = worker_name(cfg)
    sync(cfg)
    files = []
    for rid, c in all_claims(cfg).items():
        if c.get("worker") == me and c.get("status") == "claimed":
            set_claim(cfg, rid, "released", f"released by {me}")
            files.append(claim_file(cfg, rid))
    commit_and_push(cfg, files, f"{me}: release {len(files)} repos")
    log(f"released {len(files)} repos; others can take them now")


def queue_status(cfg: Config) -> None:
    from .filter_repos import queue_list
    from .generate import contracts
    try:
        ensure_repo(cfg)
        sync(cfg)
    except (SystemExit, GitError) as e:
        log(f"(not synced with the team repo: {e})")
    total = len(queue_list(cfg))
    on_list = {c["repo_id"] for c in queue_list(cfg)}
    claims = {k: c for k, c in all_claims(cfg).items() if k in on_list
              # skipped by an older version of the agent = not started (see is_free)
              and not (cfg.use_list and c.get("status") == "skipped" and c.get("list") != LIST_VERSION)}
    counts = {s: 0 for s in STATES}
    people: dict[str, dict[str, int]] = {}
    for c in claims.values():
        st = c.get("status", "?")
        counts[st] = counts.get(st, 0) + 1
        who = people.setdefault(c.get("worker", "?"), {})
        who[st] = who.get(st, 0) + 1
    started = sum(v for k, v in counts.items() if k != "released")
    print(f"repos in the list: {total}")
    print(f"  done: {counts['done']}   skipped (don't build or no usable contract): {counts['skipped']}   "
          f"in progress: {counts['claimed']}   not started: {total - started}")
    print(f"contracts picked so far: {len(contracts(cfg))}")
    for who, st in sorted(people.items()):
        print(f"  {who:<16} " + "  ".join(f"{k}: {v}" for k, v in st.items()))
    stale = [c for c in claims.values() if c.get("status") == "claimed"
             and _age_hours(c.get("updated_at", "")) > cfg["queue"]["stale_hours"]]
    if stale:
        print(f"{len(stale)} claims had no progress for {cfg['queue']['stale_hours']}h; "
              "the next 'run' by anyone will take them over.")
