"""Gas comparison agent: human vs LLM-written vs LLM-optimized Solidity.

TEAM USE (the normal way, see GUIDE.md):
    python agent.py check                 check tools and API keys
    python agent.py run --n 10            claim the next 10 free repos, process them, push the results
    python agent.py paste chatgpt_web     paste prompts/answers for the free chat websites
    python agent.py paste claude_web
    python agent.py paste gemini          run Gemini prompts in Google AI Studio when the API gives no answer
    python agent.py run                   continue your unfinished repos (after pasting)
    python agent.py team                  who is doing what, how far the list is
    python agent.py report                combine everyone's results -> reports/study-report.xlsx (+ CSV, charts)
    python agent.py release               give your unfinished repos back to the team

TESTING:
    python agent.py dryrun                whole pipeline on 3 repos with a fake model (no API use)
    python agent.py ping                  send one tiny request to each API model
    python agent.py models [gemini]       list the model names your key can use

SINGLE STAGES on all repos (mostly for debugging):
    collect, filter, pick, spec, generate, measure, optimize, all

Every step skips work that is already done, so after a crash, a closed laptop or a
rate limit, just run the same command again.
"""
from __future__ import annotations

import argparse
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

from gasagent.common import Config, load_env, log, read_csv, run, write_csv  # noqa: E402
from gasagent.queue import GitError  # noqa: E402


def cmd_check(cfg: Config) -> None:
    import os
    from gasagent.llm import LLM
    ok = True
    for tool, args in (("git", ["--version"]), (cfg["foundry"]["forge"], ["--version"])):
        exe = shutil.which(tool)
        if tool != "git":
            try:
                exe = cfg.forge()
            except SystemExit as e:
                print(e); exe = None
        if exe:
            code, out, _ = run([exe] + args, timeout=60)
            print(f"[ok]   {tool}: {out.strip().splitlines()[0] if out.strip() else exe}")
            if tool != "git":
                try:
                    cfg.require_forge()
                except SystemExit as e:
                    print(f"[FAIL] {e}"); ok = False
        else:
            print(f"[FAIL] {tool} not found"); ok = False
    if not cfg.use_list:
        print(f"[{'ok' if os.environ.get('GITHUB_TOKEN') else 'WARN'}]   GITHUB_TOKEN "
              f"{'set' if os.environ.get('GITHUB_TOKEN') else 'missing (needed for collect)'}")
    if cfg.use_list:
        print(f"[ok]   verified list: {len(cfg.list_repos())} repos, {len(cfg.list_contracts())} contracts")
    llm = LLM(cfg)
    names = sorted(set(cfg["llm"]["generators"]) | set(cfg["llm"]["optimizers"]) | {cfg["llm"]["spec_writer"]})
    for n in names:
        p = llm.get(n)
        good, why = p.available()
        used = llm.used_today(p)
        print(f"[{'ok' if good else 'WARN'}]   provider {n:<11} {p.model:<32} "
              f"{'ready' if good else why}   (used today: {used}{'/' + str(p.rpd) if p.rpd else ''})")
    print("\nTip: 'python agent.py ping' sends one tiny request to every provider to test the keys.")
    if not ok:
        sys.exit(1)


def cmd_ping(cfg: Config) -> None:
    from gasagent.llm import LLM, QuotaExhausted, ProviderError
    llm = LLM(cfg)
    names = sorted(set(cfg["llm"]["generators"]) | set(cfg["llm"]["optimizers"]) | {cfg["llm"]["spec_writer"]})
    for p in llm.usable(names):
        if p.kind == "manual":
            print(f"[--]   {p.name:<11} copy-paste provider, nothing to test")
            continue
        try:
            ans = llm.chat(p, [{"role": "user", "content": "Reply with the single word: pong"}], echo="pong",
                           by_hand=False)
            print(f"[ok]   {p.name:<11} {ans.strip()[:40]!r}")
        except (QuotaExhausted, ProviderError) as e:
            print(f"[FAIL] {p.name:<11} {str(e)[:200]}")


def cmd_models(cfg: Config, name: str | None) -> None:
    """List the model IDs your key can use, straight from each provider."""
    import requests
    from gasagent.llm import LLM
    llm = LLM(cfg)
    names = [name] if name else sorted({cfg["llm"]["spec_writer"], *cfg["llm"]["generators"], *cfg["llm"]["optimizers"]})
    for n in names:
        p = llm.get(n)
        if p.kind != "openai":
            print(f"{n}: {p.kind} provider, nothing to list")
            continue
        ok, why = p.available()
        if not ok:
            print(f"{n}: {why}")
            continue
        try:
            r = requests.get(f"{p.base_url}/models", headers={"Authorization": f"Bearer {p.api_key()}"}, timeout=30)
            ids = sorted(m.get("id", "").replace("models/", "") for m in r.json().get("data", []))
        except Exception as e:  # noqa: BLE001
            print(f"{n}: could not list models ({e})")
            continue
        print(f"{n} (configured: {p.model}) {'OK' if p.model in ids else 'NOT AVAILABLE to your key'}")
        for i in ids:
            print(f"    {i}")


def dry_run_config(cfg: Config, n: int) -> tuple[Config, set[str]]:
    """Separate data folder, fake 'echo' model for every LLM step, first n repos that build."""
    from gasagent.filter_repos import filter_one, queue_list
    cfg.require_forge()
    main_list = cfg.candidates_csv
    if not cfg.use_list and not main_list.exists():
        sys.exit("dryrun needs the master list first: python agent.py build-list (or git pull)")
    cfg.data = cfg.data.parent / (cfg.data.name + "_dryrun")
    cfg.data.mkdir(exist_ok=True)
    cfg.reports_dir = cfg.path.parent / "reports_dryrun"
    cfg.test_note = "TEST RUN (dry run with a fake model that copies the human code). These are not study results."
    if not cfg.use_list:
        shutil.copy(main_list, cfg.candidates_csv)
    cfg.raw["llm"].update(spec_writer="echo", generators=["echo"], optimizers=["echo"])
    ok = set()
    for c in queue_list(cfg):
        if len(ok) >= n:
            break
        if filter_one(cfg, c)["status"] == "ok":
            ok.add(c["repo_id"])
    return cfg, ok


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["check", "ping", "models", "build-list", "run", "team", "release", "paste",
                                        "report", "dryrun", "collect", "filter", "pick", "spec", "generate",
                                        "measure", "optimize", "all", "status"])
    ap.add_argument("target", nargs="?", help="paste: which copy-paste provider (e.g. chatgpt_web)")
    ap.add_argument("--config", default=str(HERE / "config.toml"))
    ap.add_argument("--models", help="comma-separated providers for generate/optimize (default: config)")
    ap.add_argument("--force", action="store_true", help="measure: re-measure versions already measured")
    ap.add_argument("--include-incorrect", action="store_true",
                    help="optimize: also optimize AI versions that fail tests")
    ap.add_argument("--repos", type=int, default=3, help="dryrun: how many repos to use")
    ap.add_argument("--n", type=int, default=5, help="run: how many repos to work on this time")
    a = ap.parse_args()

    load_env(HERE / ".env")
    cfg = Config(Path(a.config))
    models = a.models.split(",") if a.models else None

    from gasagent import collect, filter_repos, generate, measure, pick, report
    c = a.command
    if c == "check":
        return cmd_check(cfg)
    if c == "ping":
        return cmd_ping(cfg)
    if c == "models":
        return cmd_models(cfg, a.target)
    if c in ("team", "status"):
        from gasagent.queue import queue_status
        return queue_status(cfg)
    if c == "run":
        from gasagent.queue import run_queue
        run_queue(cfg, a.n)
        return
    if c == "release":
        from gasagent.queue import release
        return release(cfg)
    if c in ("build-list", "collect") and cfg.use_list:
        return log("Not needed: the agent already comes with a verified list of repos (list/repos.csv).")
    if c in ("filter", "measure", "all"):
        cfg.require_forge()
    if c == "build-list":
        from gasagent.queue import commit_and_push, ensure_repo, sync
        ensure_repo(cfg)
        sync(cfg)
        collect.collect(cfg)
        commit_and_push(cfg, [cfg.candidates_csv], "master repo list")
        log("master list pushed; everyone can now 'git pull' and use 'python agent.py run --n 10'")
        return
    if c == "report":
        from gasagent.queue import GitError, ensure_repo, sync
        try:
            ensure_repo(cfg)
            sync(cfg)
        except (SystemExit, GitError) as e:
            log(f"(using local data only: {e})")
    if c == "paste":
        from gasagent.paste import paste
        if not a.target:
            sys.exit("usage: python agent.py paste chatgpt_web   (or claude_web, gemini)")
        return paste(cfg, a.target)
    if c == "dryrun":
        cfg, only = dry_run_config(cfg, a.repos)
        log(f"DRY RUN in {cfg.data} with the fake 'echo' model (AI versions = copies of the human code,"
            " so every gas difference should be 0)")
        pick.pick(cfg, only); generate.make_specs(cfg, only); generate.generate(cfg, only=only)
        measure.measure(cfg, only=only); generate.optimize(cfg, only=only); measure.measure(cfg, only=only)
        report.show_results(cfg, sorted(only))
        report.report(cfg)
        return
    if c == "collect" or (c == "all" and not cfg.use_list and not cfg.candidates_csv.exists()):
        collect.collect(cfg)
    elif c == "all" and not cfg.use_list:
        log("candidates.csv exists, skipping the GitHub search (run 'python agent.py collect' to search more)")
    if c in ("filter", "all"):
        filter_repos.filter_repos(cfg)
    if c in ("pick", "all"):
        pick.pick(cfg)
    if c in ("spec", "all"):
        generate.make_specs(cfg)
    if c in ("generate", "all"):
        generate.generate(cfg, models=models)
    if c in ("measure", "all"):
        measure.measure(cfg, a.force)
    if c in ("optimize", "all"):
        generate.optimize(cfg, models=models, include_incorrect=a.include_incorrect)
    if c == "all":
        measure.measure(cfg)
    if c in ("report", "all"):
        report.report(cfg)


if __name__ == "__main__":
    try:
        main()
    except GitError as e:
        sys.exit(f"\nERROR: {e}\nFinished work is saved.")
    except KeyboardInterrupt:
        print("\nStopped. Finished work is saved; run the same command again to continue.")
