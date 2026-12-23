"""Shared work queue for a team, kept in a git repository (e.g. a private GitHub repo).

- list/repos.csv, contracts.csv   the verified list of repos and contracts, in processing order
- data/queue/claims/<repo>.json   who is working on a repo, and its state
- data/queue/next.txt             pointer to the next repo nobody has claimed (only a hint, see read_pointer)
- data/repos, data/picked, data/baseline, data/contracts
                                  results, one file or folder per repo/contract

Everyone only writes files for the repos they claimed, so git never has to merge the same
file from two people. Claiming is safe: a claim is a git push, and if two people push at the
same moment, git rejects the second push and that person simply claims different repos.
"""
from __future__ import annotations

import contextlib
import io
import os
import shutil
import time
from datetime import datetime, timezone

from .common import FROM_ENV_FILE, LIST_VERSION, Config, log, read_json, run, write_json

SHARED_REPORT = "results/study-report.xlsx"   # the team's copy of the Excel report, in the repository
STATES = ("claimed", "done", "skipped", "released")
# A repo that was too slow here is put back with this note. It is not a failure: it comes up again, but only
# after every other free repo (see choose).
DEFERRED = "too slow, put back for later: "


class GitError(Exception):
    pass


# ------------------------------------------------------------------ git helpers
def _git(cfg: Config, *args: str, timeout: int = 300):
    # The GITHUB_TOKEN in .env is only for searching GitHub. Git must not sign in with it: the GitHub CLI
    # would use it instead of the person's own login, and it usually may not push to the team repo.
    drop = FROM_ENV_FILE & {"GITHUB_TOKEN", "GH_TOKEN"}
    env = {k: v for k, v in os.environ.items() if k not in drop}
    return run(["git", *args], cwd=cfg.path.parent, timeout=timeout, env=env)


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
        hint = f" (Is {SHARED_REPORT} open in Excel? Close it and try again.)" if SHARED_REPORT in err else ""
        raise GitError("git pull failed: " + (err or out).strip()[:300] + hint)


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


def publish_report(cfg: Config, quiet: bool = False) -> None:
    """Build the reports from everyone's results and push the Excel file, so the team sees it on GitHub.

    Git cannot merge two Excel files. So if a teammate pushed first, the commit is taken back and the file is
    made again from the newest results. A problem here never stops a run: the results themselves are pushed already.
    """
    from .report import report
    shared = cfg.path.parent / SHARED_REPORT
    made = cfg.reports / "study-report.xlsx"
    try:
        for attempt in range(3):
            sync(cfg)
            before = made.stat().st_mtime_ns if made.exists() else 0
            with contextlib.redirect_stdout(io.StringIO()) if quiet else contextlib.nullcontext():
                report(cfg)
            if not made.exists() or made.stat().st_mtime_ns == before:
                return  # not made (a package is missing, or it is open in Excel); report() has said why
            shared.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(made, shared)
            _git(cfg, "add", "--", SHARED_REPORT)
            code, out, err = _git(cfg, "commit", "-q", "-m", "report: update study-report.xlsx", "--", SHARED_REPORT)
            if code != 0:
                raise GitError((err or out).strip()[:300])
            code, _, err = _git(cfg, "push", "-q", timeout=600)
            if code == 0:
                log(f"pushed {SHARED_REPORT}: the whole team can open it from GitHub")
                return
            _git(cfg, "reset", "-q", "--soft", "HEAD~1")
            if _git(cfg, "cat-file", "-e", f"HEAD:{SHARED_REPORT}")[0] == 0:
                _git(cfg, "checkout", "-q", "HEAD", "--", SHARED_REPORT)
            else:
                _git(cfg, "rm", "-q", "-f", "--", SHARED_REPORT)
            time.sleep(2 + attempt * 3)
        raise GitError(err.strip()[:300])
    except (GitError, OSError) as e:
        log(f"The Excel report was not pushed: {e}. Try again later with: python agent.py report")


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


def download_failed(claim: dict) -> bool:
    """The repo could not be downloaded on that computer. This says nothing about the repo, so it stays free."""
    from .filter_repos import DOWNLOAD_FAILED
    return claim.get("status") == "skipped" and str(claim.get("note", "")).startswith(DOWNLOAD_FAILED)


def is_free(cfg: Config, claim: dict | None, me: str) -> bool:
    if claim is None or claim.get("status") == "released" or download_failed(claim):
        return True
    if claim.get("status") == "skipped" and cfg.use_list and claim.get("list") != LIST_VERSION:
        return True  # an older version of the agent could not use this repo, but it is on the list
    if claim.get("status") == "claimed" and claim.get("worker") != me:
        return _age_hours(claim.get("updated_at", "")) > cfg["queue"]["stale_hours"]
    return False


def pointer_file(cfg: Config):
    return cfg.data / "queue" / "next.txt"


def read_pointer(cfg: Config, repos: list[dict]) -> int:
    """Position in the list of the next repo nobody has claimed yet.

    This is only a hint for where to start looking. The claim files decide who owns a repo, so a wrong,
    old or missing pointer can never give a repo to two people. If git had to merge two pointers, the file
    has two lines (see .gitattributes) and the earlier one counts.
    """
    f = pointer_file(cfg)
    at = {c["repo_id"]: i for i, c in enumerate(repos)}
    at["END"] = len(repos)
    found = []
    for line in f.read_text(encoding="utf-8", errors="replace").splitlines() if f.exists() else []:
        version, _, rid = line.strip().partition(" ")
        if version == str(LIST_VERSION) and rid in at:
            found.append(at[rid])
    return min(found, default=0)


def next_unclaimed(repos: list[dict], claimed, start: int = 0) -> int:
    """First position from `start` on whose repo has no claim file (len(repos) if there is none)."""
    return next((i for i in range(start, len(repos)) if repos[i]["repo_id"] not in claimed), len(repos))


def write_pointer(cfg: Config, repos: list[dict], pos: int) -> None:
    rid = repos[pos]["repo_id"] if pos < len(repos) else "END"
    pointer_file(cfg).write_text(f"{LIST_VERSION} {rid}\n", encoding="utf-8")


def choose(cfg: Config, repos: list[dict], claims: dict, start: int, n: int, me: str, skip_node: bool) -> list[dict]:
    """The next n repos `me` can take."""
    def usable(c: dict) -> bool:
        return is_free(cfg, claims.get(c["repo_id"]), me) and not (skip_node and c.get("packages") == "yes")
    def put_back(c: dict) -> bool:
        return str(claims.get(c["repo_id"], {}).get("note", "")).startswith(DEFERRED)
    # 1. repos that were claimed before and are free again (given back, or no progress for days)
    pick = [c for c in repos if c["repo_id"] in claims and usable(c) and not put_back(c)][:n]
    # 2. repos nobody has had, from the pointer on; then from the top, in case the pointer was too far ahead
    for i in [*range(start, len(repos)), *range(start)]:
        if len(pick) >= n:
            break
        if repos[i]["repo_id"] not in claims and usable(repos[i]):
            pick.append(repos[i])
    # 3. the repos that were too slow come last, only when nothing else is left
    if len(pick) < n:
        pick += [c for c in repos if c["repo_id"] in claims and usable(c) and put_back(c)][:n - len(pick)]
    return pick


def _lost_race(err: str) -> bool:
    """True if a push failed only because somebody else pushed first."""
    return any(s in err for s in ("fetch first", "non-fast-forward", "cannot lock ref", "stale info"))


def _push_help(err: str) -> str:
    if any(s in err for s in ("403", "Permission", "denied", "Authentication failed", "could not read Username")):
        return ("\nGitHub did not accept your login for this repository. Check that you accepted the invite to the "
                "team repo and that you are signed in to the right GitHub account.")
    return ""


def claim(cfg: Config, n: int, me: str) -> list[dict]:
    """Claim the next n free repos of the master list for `me`."""
    from .filter_repos import has_npm, queue_list
    skip_node = not has_npm()
    problem = ""
    for attempt in range(6):
        sync(cfg)
        claims = all_claims(cfg)
        repos = queue_list(cfg)
        start = read_pointer(cfg, repos)
        pick = choose(cfg, repos, claims, start, n, me, skip_node)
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
        # move the pointer to the next repo without a claim
        written.append((pointer_file(cfg), pointer_file(cfg).exists()))
        write_pointer(cfg, repos, next_unclaimed(repos, set(claims) | {c["repo_id"] for c in pick}, start))
        rels = [_rel(cfg, f) for f, _ in written]
        _git(cfg, "add", "--", *rels)
        code, out, err = _git(cfg, "commit", "-q", "-m", f"claim: {me} takes {len(pick)} repos", "--", *rels)
        committed = code == 0
        if committed:
            code, out, err = _git(cfg, "push", "-q", timeout=600)
            if code == 0:
                return pick
        # nothing was claimed: undo our files and our commit, so the next try starts with fresh data
        problem = (err or out).strip()[:600]
        _git(cfg, "reset", "-q", "--mixed", "HEAD~1" if committed else "HEAD")
        for f, existed in written:
            if existed:
                _git(cfg, "checkout", "--", _rel(cfg, f))
            else:
                f.unlink(missing_ok=True)
        if not committed:
            raise GitError(f"could not claim repos, git commit failed:\n{problem}")
        if _push_help(problem):  # trying again won't help
            raise GitError(f"could not claim repos, git push failed:\n{problem}{_push_help(problem)}")
        log("someone else pushed at the same moment, retrying ..." if _lost_race(problem)
            else f"git push failed, retrying ...\n{problem}")
        time.sleep(2 + attempt * 2)
    raise GitError(f"could not claim repos after several tries. Git's last message:\n{problem}")


def set_claim(cfg: Config, repo_id: str, status: str, note: str = "") -> None:
    f = claim_file(cfg, repo_id)
    c = read_json(f, {})
    c.update(status=status, updated_at=_now(), note=note, list=LIST_VERSION)
    write_json(f, c)


# ------------------------------------------------------------------ what is still missing
def missing_work(cfg: Config, row: dict) -> list[str]:
    """Steps still open for one contract (empty list = finished)."""
    from .generate import has_output
    from .measure import variants
    d = cfg.contract_dir(row["cid"])
    out = []
    if not (d / "spec.md").exists():
        return ["spec"]
    l = cfg["llm"]
    for g in l["generators"]:
        if not has_output(d / "gen" / f"{g}.sol"):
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
            if not has_output(d / "opt" / f"{b}__by__{o}.sol"):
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
    from .filter_repos import DOWNLOAD_FAILED, TOO_SLOW, filter_one
    rid = cand["repo_id"]
    only = {rid}
    paths = [cfg.repo_json(rid), cfg.picked_json(rid), cfg.data / "baseline" / f"{rid}.json"]
    row = filter_one(cfg, cand)
    if row["status"] != "ok":
        if row["reason"].startswith(DOWNLOAD_FAILED):
            return "released", "could not be downloaded, given back: " + row["reason"][:160], paths
        if row["reason"].startswith(TOO_SLOW):
            return "released", DEFERRED + row["reason"][:160], paths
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


def model_added(cfg: Config, repo_id: str) -> bool:
    """True if a finished repo has no version yet by a model that was added to config.toml later."""
    return any(m.startswith(("generate:", "optimize:"))
               for c in read_json(cfg.picked_json(repo_id), []) if cfg.list_contracts_has(c["cid"])
               for m in missing_work(cfg, c))


def api_skipped(cfg: Config, repo_id: str) -> bool:
    """True if a model that did not answer a prompt of this repo may be asked again now."""
    from .llm import LLM
    llm = LLM(cfg)
    for c in read_json(cfg.picked_json(repo_id), []):
        for what in read_json(cfg.data / "contracts" / c["cid"] / "unanswered.json", {}):
            who = cfg["llm"]["spec_writer"] if what == "spec" else what.split("+opt-")[-1].removeprefix("gen-")
            if who in cfg["providers"] and llm.may_ask(llm.get(who)):
                return True
    return False


def parked_prompts(cfg: Config, cands: list[dict]) -> list[list[tuple[str, int]]]:
    """Prompts of these repos that wait for a pasted answer, as [(provider, how many)] in pasting order."""
    from .llm import LLM
    from .paste import paste_order
    llm = LLM(cfg)
    cids = cids_of(cfg, cands)
    groups = [[(n, len(llm.parked(n, cids))) for n in group] for group in paste_order(cfg)]
    return [g for g in ([x for x in group if x[1]] for group in groups) if g]


def cids_of(cfg: Config, cands: list[dict]) -> set[str]:
    return {c["cid"] for r in cands for c in read_json(cfg.picked_json(r["repo_id"]), [])}


def list_parked(cfg: Config, cands: list[dict]) -> None:
    from .llm import LLM
    llm = LLM(cfg)
    cids = cids_of(cfg, cands)
    for group in parked_prompts(cfg, cands):
        for name, n in group:
            log(f"{n} {name} prompts are waiting for paste:")
            for _, what in llm.parked(name, cids)[:12]:
                print(f"             {what}")
            if n > 12:
                print(f"             ... and {n - 12} more")


def work_on(cfg: Config, me: str, todo: list[dict]) -> list[dict]:
    """Finish these repos: do everything that works by itself, then wait for pasted answers, and repeat.

    Returns the repos that are still not finished (the person stopped, or a model gave no answer).
    """
    from .paste import can_ask, paste_prompts

    def one_pass(cands: list[dict]) -> list[dict]:
        unfinished = []
        for i, cand in enumerate(cands, 1):
            log(f"===== [{i}/{len(cands)}] {cand['full_name']} =====")
            status, note, paths = process_repo(cfg, cand)
            set_claim(cfg, cand["repo_id"], status, note)
            commit_and_push(cfg, paths + [claim_file(cfg, cand["repo_id"])],
                            f"{me}: {cand['full_name']} {status}")
            log(f"  -> {status}: {note}")
            if status == "claimed":
                unfinished.append(cand)
            if i < len(cands):  # after the last one, run_queue does it
                publish_report(cfg, quiet=True)
        return unfinished

    left = one_pass(todo)
    if left and not can_ask(cfg):  # nobody at the keyboard: ask a model that failed once more, then stop
        again = [c for c in left if api_skipped(cfg, c["repo_id"])]
        if again:
            log(f"going back once to {len(again)} repos where a model did not answer")
            done = {c["repo_id"] for c in again} - {c["repo_id"] for c in one_pass(again)}
            left = [c for c in left if c["repo_id"] not in done]
        return left
    while left:
        list_parked(cfg, left)
        saved, stop = 0, False
        for group in parked_prompts(cfg, left):  # missing specs first, then all compared models together
            saved, stop = paste_prompts(cfg, [name for name, _ in group], cids_of(cfg, left))
            if saved or stop:
                break
        if not saved:
            break
        log("using the pasted answers ...")
        left = one_pass(left)
        if stop:
            break
    return left


def run_queue(cfg: Config, n: int) -> None:
    ensure_repo(cfg)
    cfg.require_forge()
    me = worker_name(cfg)
    sync(cfg)
    from .filter_repos import has_npm, queue_list
    from .report import show_results
    by_id = {c["repo_id"]: c for c in queue_list(cfg)}
    mine = [rid for rid, c in all_claims(cfg).items()
            if c.get("worker") == me and rid in by_id and (
                c.get("status") == "claimed"
                # finished with an older version: measure again with the right Foundry, add listed contracts
                or (cfg.use_list and c.get("status") == "done" and (
                    c.get("list") != LIST_VERSION or model_added(cfg, rid))))]
    if not has_npm() and any(c.get("packages") == "yes" for c in by_id.values()):
        log("Node.js is not installed here, so repos that need it are left for teammates who have it.")
    seen: list[dict] = []
    left: list[dict] = []
    # n counts all repos of this run. The unfinished ones come first, starting with the one not worked on for longest,
    # so a repo that a model can't finish does not keep the others waiting.
    waiting = len(mine)
    mine = sorted(mine, key=lambda r: str(all_claims(cfg)[r].get("updated_at", "")))[:n]
    if mine:
        log(f"{me}: {waiting} of your repos are unfinished; they come before new ones. Working on {len(mine)} of them now")
        seen = [by_id[r] for r in mine]
        list_parked(cfg, seen)
        left = work_on(cfg, me, seen)
    if not left and n > len(mine):  # new repos only when the earlier ones are finished
        new = claim(cfg, n - len(mine), me)
        if new:
            log(f"{me}: claimed {len(new)} new repos: " + ", ".join(c["full_name"] for c in new))
            seen = seen + new
            left = work_on(cfg, me, new)
    if not seen:
        log("Nothing left to claim. Everything in the list is done or being worked on.")
        return
    publish_report(cfg)
    show_results(cfg, [c["repo_id"] for c in seen])
    if left:
        list_parked(cfg, left)
        log(f"{len(left)} repos are not finished yet. Run 'python agent.py run' again to continue with them; "
            "new repos come after that. (To give them back to the team: python agent.py release)")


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
              # skipped by an older version of the agent or not downloaded = not started (see is_free)
              and not download_failed(c) and not (cfg.use_list and c.get("status") == "skipped" and c.get("list") != LIST_VERSION)}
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
    repos = queue_list(cfg)
    pos = next_unclaimed(repos, all_claims(cfg), read_pointer(cfg, repos))
    print(f"next unclaimed repo: {repos[pos]['full_name'] if pos < len(repos) else 'none left'}")
    print(f"contracts picked so far: {len(contracts(cfg))}")
    for who, st in sorted(people.items()):
        print(f"  {who:<16} " + "  ".join(f"{k}: {v}" for k, v in st.items()))
    stale = [c for c in claims.values() if c.get("status") == "claimed"
             and _age_hours(c.get("updated_at", "")) > cfg["queue"]["stale_hours"]]
    if stale:
        print(f"{len(stale)} claims had no progress for {cfg['queue']['stale_hours']}h; "
              "the next 'run' by anyone will take them over.")
