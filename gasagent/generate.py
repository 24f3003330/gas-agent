"""Stages 3 and 5: write specs, regenerate contracts with LLMs, and optimize contracts."""
from __future__ import annotations

import time
from pathlib import Path

from . import prompts
from .apps import only_announced
from .common import Config, log, read_json, write_json
from .llm import LLM, ManualPending, Provider, ProviderBusy, ProviderError, QuotaExhausted, paste_site
from .solidity import extract_code, imports, pragma_line


def contracts(cfg: Config, only: set[str] | None = None) -> list[dict]:
    """Picked contracts, optionally only those of some repos."""
    return [r for r in cfg.all_contracts() if r.get("include") == "yes" and r.get("cid")
            and (only is None or r["repo_id"] in only)]


KINDS = {"contract": "contract", "abstract": "abstract contract", "library": "library"}


def _internals(row: dict) -> bool:
    return row.get("internals") == "yes"


def _msgs(user: str) -> list[dict]:
    return [{"role": "system", "content": prompts.SYSTEM}, {"role": "user", "content": user}]


class _Runner:
    """Calls one provider, keeps going past errors, stops a provider when its quota is gone.

    A prompt without an answer is only skipped: nothing is saved for it, so the next `run` asks again and
    the model is not marked as having failed the contract. The reason is kept in unanswered.json.
    """

    def __init__(self, llm: LLM):
        self.llm = llm
        self.errors: dict[str, int] = {}
        self.stopped: set[str] = set()
        self.calls = 0
        self.pending: dict[str, int] = {}
        self.by_hand: dict[str, int] = {}   # prompts of an API that gave no answer, saved for `paste`

    def ask(self, p: Provider, user: str, echo: str = "", job: tuple[Path, str] | None = None) -> str | None:
        """job = (contract folder, name of the version), to remember why it is missing."""
        if p.name in self.stopped:
            return None
        problem = ""
        self.llm.job = f"{job[0].name} {job[1]}" if job else ""
        try:
            fresh = self.llm.cached(p, _msgs(user)) is None
            text = self.llm.chat(p, _msgs(user), echo=echo)
            self.calls += fresh and p.kind != "echo"
            self.errors[p.name] = 0
            if job:
                _remember(*job, "")
                if p.kind != "echo":
                    origin = self.llm.origin(p, _msgs(user))
                    if origin:
                        f = job[0] / "answers.json"
                        write_json(f, {**read_json(f, {}), job[1]: origin})
            return text
        except ManualPending:
            self.pending[p.name] = self.pending.get(p.name, 0) + 1
        except QuotaExhausted as e:
            if paste_site(p):  # keep going, so that every open prompt is saved for `paste`
                if not self.by_hand.get(p.name):
                    log(f"  STOP {p.name} for this run: {e}")
                self.by_hand[p.name] = self.by_hand.get(p.name, 0) + 1
            else:
                log(f"  STOP {p.name} for this run: {e}")
                self.stopped.add(p.name)
            problem = str(e)
        except ProviderBusy as e:
            log(f"  SKIPPED for now{': ' + job[0].name + ' ' + job[1] if job else ''} ({e}). The prompt is kept.")
            if paste_site(p):
                self.by_hand[p.name] = self.by_hand.get(p.name, 0) + 1
            problem = str(e)
        except ProviderError as e:
            log(f"  error: {e}")
            problem = str(e)
            self.errors[p.name] = self.errors.get(p.name, 0) + 1
            if paste_site(p):
                self.by_hand[p.name] = self.by_hand.get(p.name, 0) + 1
            elif self.errors[p.name] >= 3:
                log(f"  STOP {p.name}: 3 errors in a row (check the model name in config.toml)")
                self.stopped.add(p.name)
        if job and problem:
            _remember(*job, problem)
        return None


def _remember(d: Path, what: str, problem: str) -> None:
    """Keep the reason why a version is still missing in unanswered.json; problem "" = answered now."""
    f = d / "unanswered.json"
    notes = read_json(f, {})
    if problem:
        notes[what] = {"problem": problem[:300], "time": time.strftime("%Y-%m-%d %H:%M")}
    elif notes.pop(what, None) is None:
        return
    if notes:
        write_json(f, notes)
    else:
        f.unlink(missing_ok=True)


def _save_code(path: Path, answer: str) -> bool:
    code = extract_code(answer)
    path.parent.mkdir(parents=True, exist_ok=True)
    if code:
        path.write_text(code, encoding="utf-8")
        return True
    path.with_suffix(".failed.txt").write_text(answer or "(empty answer)", encoding="utf-8")
    return False


def has_output(path: Path) -> bool:
    """True if a model's answer for this version is saved, with or without usable code."""
    if path.exists():
        return True
    failed = path.with_suffix(".failed.txt")
    if not failed.exists():
        return False
    if not only_announced(failed.read_text(encoding="utf-8")):
        return True
    # saved by an older version of the agent: the model only said what it was going to do, so ask it again
    base, _, optimizer = path.stem.partition("__by__")
    variant = f"{base}+opt-{optimizer}" if optimizer else f"gen-{base}"
    failed.unlink()
    (path.parent.parent / "measure" / f"{variant}.json").unlink(missing_ok=True)
    return False


# ------------------------------------------------------------------ specs
def make_specs(cfg: Config, only: set[str] | None = None) -> None:
    llm = LLM(cfg)
    writer = llm.get(cfg["llm"]["spec_writer"])
    ok, why = writer.available()
    if not ok and not paste_site(writer):
        raise SystemExit(f"spec_writer '{writer.name}' unusable: {why}")
    run = _Runner(llm)
    rows = contracts(cfg, only)
    todo = [r for r in rows if not (cfg.contract_dir(r["cid"]) / "spec.md").exists()]
    log(f"specs: {len(rows) - len(todo)} done, {len(todo)} to write with {writer.name}")
    for r in todo:
        d = cfg.contract_dir(r["cid"])
        code = (d / "original.sol").read_text(encoding="utf-8")
        echo = f"(dry run spec for {r['contract']})"
        text = run.ask(writer, prompts.SPEC.format(
            name=r["contract"], code=code, extra=prompts.SPEC_INTERNALS if _internals(r) else ""), echo=echo,
            job=(d, "spec"))
        if text is None:
            if writer.name in run.stopped:
                break
            continue
        (d / "spec.md").write_text(text, encoding="utf-8")
        log(f"  spec written: {r['cid']}")
    _report_manual(run)
    left = sum(1 for r in rows if not (cfg.contract_dir(r["cid"]) / "spec.md").exists())
    log(f"specs left: {left}" + ("  (run again later to continue)" if left else ""))


# ------------------------------------------------------------------ regeneration
def generate(cfg: Config, models: list[str] | None = None, only: set[str] | None = None) -> None:
    llm = LLM(cfg)
    provs = llm.usable(models or cfg["llm"]["generators"])
    run = _Runner(llm)
    rows = contracts(cfg, only)
    missing_spec = 0
    log("generating with " + ", ".join(f"{p.name} ({p.model})" for p in provs))
    for r in rows:
        for p in provs:
            if p.name in run.stopped:
                continue
            d = cfg.contract_dir(r["cid"])
            out = d / "gen" / f"{p.name}.sol"
            if has_output(out):
                continue
            if not (d / "spec.md").exists():
                missing_spec += 1
                continue
            orig = (d / "original.sol").read_text(encoding="utf-8")
            imp = imports(orig)
            user = prompts.GENERATE.format(
                name=r["contract"], pragma=pragma_line(orig) or "pragma solidity ^0.8.0;",
                imports="\n".join(f"  {i}" for i in imp) or "  (none)",
                skeleton=(d / "interface.txt").read_text(encoding="utf-8"),
                spec=(d / "spec.md").read_text(encoding="utf-8"),
                extra=prompts.GENERATE_INTERNALS.format(kind=KINDS[r["kind"]]) if _internals(r) else "")
            ans = run.ask(p, user, echo=f"```solidity\n{orig}```", job=(d, f"gen-{p.name}"))
            if ans is None:
                continue
            ok = _save_code(out, ans)
            log(f"  {r['cid']} by {p.name}: {'ok' if ok else 'NO CODE in answer'}")
    if missing_spec:
        log(f"{missing_spec} contract/model pairs waited for a spec. Run: python agent.py spec")
    _report_manual(run)
    _report_left(cfg, rows, provs, "gen")


# ------------------------------------------------------------------ optimization
def optimize_jobs(cfg: Config, llm: LLM, provs: list[Provider], rows: list[dict]):
    """Yield (row, base_variant, base_code_path, optimizer)."""
    mode = cfg["llm"]["optimize_ai"]
    gens = cfg["llm"]["generators"]
    for r in rows:
        d = cfg.contract_dir(r["cid"])
        for p in provs:
            yield r, "human", d / "original.sol", p
            for g in gens:
                if mode == "self" and g != p.name:
                    continue
                yield r, f"gen-{g}", d / "gen" / f"{g}.sol", p


def optimize(cfg: Config, models: list[str] | None = None, include_incorrect: bool = False,
             only: set[str] | None = None) -> None:
    llm = LLM(cfg)
    provs = llm.usable(models or cfg["llm"]["optimizers"])
    run = _Runner(llm)
    rows = contracts(cfg, only)
    skipped_unmeasured = skipped_incorrect = 0
    for r, base, path, p in optimize_jobs(cfg, llm, provs, rows):
        if p.name in run.stopped:
            continue
        d = cfg.contract_dir(r["cid"])
        out = d / "opt" / f"{base}__by__{p.name}.sol"
        if has_output(out) or not path.exists():
            continue
        if base != "human" and not include_incorrect:
            m = read_json(d / "measure" / f"{base}.json")
            if m is None:
                skipped_unmeasured += 1
                continue
            if not m.get("fully_correct"):
                skipped_incorrect += 1
                continue
        code = path.read_text(encoding="utf-8")
        ans = run.ask(p, prompts.OPTIMIZE.format(
            name=r["contract"], code=code, extra=prompts.OPTIMIZE_INTERNALS if _internals(r) else ""), echo=f"```solidity\n{code}```",
            job=(d, f"{base}+opt-{p.name}"))
        if ans is None:
            continue
        ok = _save_code(out, ans)
        log(f"  {r['cid']} {base} by {p.name}: {'ok' if ok else 'NO CODE in answer'}")
    if skipped_unmeasured:
        log(f"{skipped_unmeasured} AI versions are not measured yet; run 'python agent.py measure' "
            "then 'optimize' again to optimize them.")
    if skipped_incorrect:
        log(f"{skipped_incorrect} AI versions failed tests, so they were not optimized "
            "(use --include-incorrect to optimize them anyway).")
    _report_manual(run)
    stopped = ", ".join(sorted(run.stopped))
    if stopped:
        log(f"stopped early for: {stopped}. Run 'python agent.py optimize' again later to continue.")


def _report_left(cfg, rows, provs, sub):
    for p in provs:
        left = sum(1 for r in rows if not has_output(cfg.contract_dir(r["cid"]) / sub / f"{p.name}.sol"))
        if left:
            log(f"{p.name}: {left} contracts left (run again later, finished work is kept)")
        else:
            log(f"{p.name}: all done")


def _report_manual(run: "_Runner") -> None:
    for name, n in run.pending.items():
        log(f"{name}: {n} prompts are waiting for you to paste answers")
    for name, n in run.by_hand.items():
        log(f"{name}: {n} prompts got no answer. You can run them in {paste_site(run.llm.get(name))[0]}")
