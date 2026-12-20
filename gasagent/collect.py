"""Stage 1a: find Solidity repos whose code from before the AI cutoff uses Foundry and has tests."""
from __future__ import annotations

import datetime as dt
import os
import random
import time

import requests

from .common import Config, log, read_csv, repo_id_of, write_csv

API = "https://api.github.com"
FIELDS = ["repo_id", "full_name", "url", "stars", "size_kb", "created_at", "commit", "commit_date",
          "description", "has_foundry", "has_test_dir", "has_hardhat", "uses_soldeer", "checked"]


def _session() -> requests.Session:
    s = requests.Session()
    s.headers["Accept"] = "application/vnd.github+json"
    s.headers["X-GitHub-Api-Version"] = "2022-11-28"
    tok = os.environ.get("GITHUB_TOKEN")
    if tok:
        s.headers["Authorization"] = f"Bearer {tok}"
    else:
        log("WARNING: no GITHUB_TOKEN in .env, GitHub limits will be very low (10 searches/min).")
    return s


def _get(s: requests.Session, url: str, params=None):
    for attempt in range(6):
        r = s.get(url, params=params, timeout=30)
        if r.status_code in (403, 429) and ("rate limit" in r.text.lower() or r.status_code == 429):
            reset = int(r.headers.get("X-RateLimit-Reset", time.time() + 60))
            wait = max(5, min(reset - time.time() + 2, 900))
            log(f"GitHub rate limit, waiting {int(wait)}s ...")
            time.sleep(wait)
            continue
        if r.status_code >= 500:
            time.sleep(5 * (attempt + 1))
            continue
        return r
    return r


def _windows(start: str, end: str):
    """Monthly date windows, so no single search hits GitHub's 1,000-result cap."""
    d = dt.date.fromisoformat(start)
    stop = dt.date.fromisoformat(end)
    while d < stop:
        nxt = (d.replace(day=1) + dt.timedelta(days=32)).replace(day=1)
        yield d.isoformat(), (min(nxt, stop) - dt.timedelta(days=1)).isoformat()
        d = nxt


def search(cfg: Config, s: requests.Session) -> list[dict]:
    g = cfg["github"]
    found: dict[str, dict] = {}
    for a, b in _windows(g["created_from"], g["ai_cutoff"]):
        q = f"language:Solidity created:{a}..{b} stars:>={g['min_stars']} fork:false"
        for page in range(1, 11):
            r = _get(s, f"{API}/search/repositories", {"q": q, "per_page": 100, "page": page})
            if r.status_code != 200:
                log(f"search failed ({r.status_code}): {r.text[:200]}")
                break
            items = r.json().get("items", [])
            for it in items:
                found[it["full_name"]] = it
            time.sleep(2.2)  # stay under 30 searches/minute
            if len(items) < 100:
                break
        log(f"search created {a[:7]}: total {len(found)} repos")
    return list(found.values())


def last_commit_before(s: requests.Session, full_name: str, cutoff: str):
    """(sha, date) of the newest commit on the default branch before the cutoff."""
    r = _get(s, f"{API}/repos/{full_name}/commits", {"until": f"{cutoff}T00:00:00Z", "per_page": 1})
    if r.status_code != 200 or not r.json():
        return None, None
    c = r.json()[0]
    return c["sha"], c["commit"]["committer"]["date"]


def collect(cfg: Config) -> None:
    g = cfg["github"]
    s = _session()
    existing = {r["full_name"]: r for r in read_csv(cfg.candidates_csv)}
    if existing:
        log(f"resuming: {len(existing)} repos already checked in {cfg.candidates_csv.name}")
    have = sum(1 for r in existing.values() if r["has_foundry"] == "yes" and r["has_test_dir"] == "yes")
    if have >= g["target_candidates"]:
        log(f"already have {have} candidates (target {g['target_candidates']}), nothing to do")
        return
    pool = search(cfg, s)
    words = [w.lower() for w in g["exclude_name_words"]]
    pool = [it for it in pool
            if it["size"] <= g["max_repo_size_kb"]
            and not any(w in it["full_name"].lower() for w in words)]
    pool.sort(key=lambda it: it["full_name"])
    random.Random(g["sample_seed"]).shuffle(pool)
    log(f"{len(pool)} repos after size/name filters; checking for foundry.toml + test/ ...")

    rows = list(existing.values())
    good = sum(1 for r in rows if r["has_foundry"] == "yes" and r["has_test_dir"] == "yes")
    for it in pool:
        if good >= g["target_candidates"]:
            break
        if it["full_name"] in existing:
            continue
        sha, date = last_commit_before(s, it["full_name"], g["ai_cutoff"])
        names = {}
        status = "no commit before cutoff"
        if sha:
            r = _get(s, f"{API}/repos/{it['full_name']}/contents/", {"ref": sha})
            status = "yes" if r.status_code == 200 else f"http {r.status_code}"
            if r.status_code == 200 and isinstance(r.json(), list):
                names = {e["name"]: e["type"] for e in r.json()}
        row = {
            "repo_id": repo_id_of(it["full_name"]),
            "full_name": it["full_name"],
            "url": it["html_url"],
            "stars": it["stargazers_count"],
            "size_kb": it["size"],
            "created_at": it["created_at"],
            "commit": sha or "",
            "commit_date": date or "",
            "description": (it.get("description") or "")[:150],
            "has_foundry": "yes" if "foundry.toml" in names else "no",
            "has_test_dir": "yes" if names.get("test") == "dir" else "no",
            "has_hardhat": "yes" if any(n.startswith("hardhat.config") for n in names) else "no",
            "uses_soldeer": "yes" if "soldeer.lock" in names else "no",
            "checked": status,
        }
        rows.append(row)
        if row["has_foundry"] == "yes" and row["has_test_dir"] == "yes":
            good += 1
            log(f"  + {it['full_name']} ({good}/{g['target_candidates']})")
        if len(rows) % 20 == 0:
            write_csv(cfg.candidates_csv, rows, FIELDS)
    write_csv(cfg.candidates_csv, rows, FIELDS)
    log(f"done: {good} Foundry repos with tests -> {cfg.candidates_csv}")
    if good < g["target_candidates"]:
        log("Tip: lower min_stars or move created_from earlier in config.toml to find more.")
