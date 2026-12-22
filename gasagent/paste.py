"""Copy-paste helper for models used through their free chat website (chatgpt.com, grok.com, claude.ai),
and for Gemini prompts that the API did not answer (Google AI Studio).

For each waiting prompt it puts the prompt on your clipboard. You paste it into a NEW chat on every
website that needs it, then copy the answers one by one; the helper reads them from the clipboard.
"""
from __future__ import annotations

import subprocess
import sys
import time

from .common import Config, log, write_json
from .llm import LLM, paste_site


class _Clipboard:
    """pbcopy/pbpaste on Mac, tkinter elsewhere (Windows has it built in)."""

    def __init__(self):
        self.mode, self.root = None, None
        if sys.platform == "darwin":
            self.mode = "mac"
            return
        try:
            import tkinter
            self.root = tkinter.Tk()
            self.root.withdraw()
            self.mode = "tk"
        except Exception:
            self.mode = None

    def set(self, text: str) -> None:
        if self.mode == "mac":
            subprocess.run(["pbcopy"], input=text, text=True, encoding="utf-8", check=False)
        else:
            self.root.clipboard_clear()
            self.root.clipboard_append(text)
            self.root.update()

    def get(self) -> str:
        try:
            if self.mode == "mac":
                return subprocess.run(["pbpaste"], capture_output=True, text=True, encoding="utf-8").stdout
            return self.root.clipboard_get()
        except Exception:
            return ""

    def close(self) -> None:
        if self.root is not None:
            self.root.destroy()


def can_ask(cfg: Config) -> bool:
    """True if `run` may stop and ask for pasted answers: switched on in config.toml, and a person is there."""
    return bool(cfg["llm"].get("ask_to_paste", False) and sys.stdin and sys.stdin.isatty())


def paste(cfg: Config, provider: str | None) -> None:
    """The `paste` command: everything that waits for one provider, or for all of them."""
    llm = LLM(cfg)
    names = [provider] if provider else [n for group in paste_order(cfg) for n in group]
    for n in names:
        p = llm.get(n)
        if p.kind != "manual" and not paste_site(p) and provider:
            raise SystemExit(f"'{n}' has no website to paste from (kind = \"manual\" in config.toml)")
    if not any(llm.parked(n) for n in names):
        log(f"No prompts waiting{' for ' + provider if provider else ''}. Run 'python agent.py run' first.")
        return
    saved, _ = paste_prompts(cfg, names)
    log(f"saved {saved} answers. Now run 'python agent.py run' again to use them.")


def paste_order(cfg: Config) -> list[list[str]]:
    """Who is asked first: the spec writer (the others need the specs), then all compared models together.

    Within the second group: the chat websites, then the APIs that gave no answer (Gemini).
    """
    llm = LLM(cfg)
    l = cfg["llm"]
    names = list(dict.fromkeys([*l["generators"], *l["optimizers"]]))
    chat = [n for n in names if llm.get(n).kind == "manual"]
    return [[l["spec_writer"]], chat + [n for n in names if n not in chat]]


def _address(p) -> str:
    return paste_site(p)[1] if paste_site(p) else p.base_url or "its chat website"


def _which_model(cfg: Config, p) -> str:
    """Ask once per run which model a website uses."""
    known = cfg.__dict__.setdefault("model_shown", {})
    if p.name not in known:
        want = p.model if paste_site(p) else p.choose
        if paste_site(p):
            print(f"{p.name}: at {_address(p)}, choose the model {p.model} and set the temperature to "
                  f"{cfg['llm']['temperature']}, so the answers are comparable with the ones from the API.")
        elif want:
            print(f"{p.name}: at {_address(p)}, choose the model {want}.")
        if want:
            known[p.name] = input(f"   Press Enter if you chose {want}, or type the name of the model you use "
                                  "instead: ").strip() or want
            if known[p.name] != want:
                print(f"   Note: {known[p.name]} is not the model this study uses. The results will show this.")
        else:
            known[p.name] = input(f"{p.name}: which model does {_address(p)} say it is using today (e.g. the name "
                                  "in the model menu)? ").strip()
    return known[p.name]


def waiting(cfg: Config, names: list[str], cids: set[str] | None = None) -> list[tuple[str, list[tuple[str, str, str]]]]:
    """Waiting prompts, same text together: [(prompt, [(provider, key, "<contract> <version>")])].

    Most prompts are word for word the same for every model, so one copy can be pasted into all websites.
    Prompts the person skipped in this run are left out.
    """
    llm = LLM(cfg)
    skipped = cfg.__dict__.setdefault("paste_skipped", set())
    same: dict[str, list[tuple[str, str, str]]] = {}
    for n in names:
        for key, what in llm.parked(n, cids):
            if (n, key) not in skipped:
                text = (llm.manual_dir(llm.get(n)) / f"{key}.prompt.md").read_text(encoding="utf-8")
                same.setdefault(text, []).append((n, key, what))
    return sorted(same.items(), key=lambda x: x[1][0][2])


def paste_prompts(cfg: Config, names: list[str], cids: set[str] | None = None) -> tuple[int, bool]:
    """Go through the waiting prompts of these providers. Returns (answers saved, True if the person typed q)."""
    llm = LLM(cfg)
    todo = waiting(cfg, names, cids)
    if not todo:
        return 0, False
    sites = [n for n in names if any(n == x[0] for _, jobs in todo for x in jobs)]
    total = sum(len(jobs) for _, jobs in todo)
    print(f"\n{len(todo)} prompts are waiting, for {total} answers. Open these websites, each in its own tab:")
    for n in sites:
        p = llm.get(n)
        print(f"   {n:<18} {_address(p)}" + (f"   (model: {p.choose})" if p.choose else ""))
    print("For each prompt: start a NEW chat in every tab named, paste (Ctrl+V, or Cmd+V on a Mac), and let them all")
    print("write at the same time. Then copy the answers one by one with the website's Copy button.")
    print("s + Enter skips, p + Enter copies the prompt again, q + Enter stops.\n")
    shown = {n: _which_model(cfg, llm.get(n)) for n in sites}
    clip = _Clipboard()
    saved, stop = 0, False
    for i, (prompt, jobs) in enumerate(todo, 1):
        print(f"\n[{i}/{len(todo)}] {jobs[0][2]}")
        if clip.mode:
            n, stop = _collect(cfg, llm, clip, prompt, jobs, shown)
        else:
            n, stop = _collect_files(cfg, llm, jobs, shown)
        saved += n
        if stop:
            break
    clip.close()
    return saved, stop


def _label(name: str, shown: dict[str, str]) -> str:
    """"claude_web (Sonnet 5.6)": two models can share one website, so the name alone is easy to mix up."""
    return f"{name} ({shown[name]})" if shown.get(name) else name


def _skip(cfg: Config, name: str, key: str) -> None:
    cfg.__dict__.setdefault("paste_skipped", set()).add((name, key))


def _save(llm: LLM, name: str, key: str, shown: str, answer: str | None) -> None:
    p = llm.get(name)
    d = llm.manual_dir(p)
    write_json(d / f"{key}.meta.json", {"model_shown": shown, "site": _address(p),
                                        "pasted_at": time.strftime("%Y-%m-%d %H:%M:%S")})
    if answer is not None:
        (d / f"{key}.answer.md").write_text(answer, encoding="utf-8")


def _collect(cfg, llm, clip, prompt, jobs, shown) -> tuple[int, bool]:
    """One prompt through the clipboard: paste it everywhere, then take the answers one by one."""
    clip.set(prompt)
    names = ", ".join(_label(n, shown) for n, _, _ in jobs)
    cmd = input(f"   Prompt copied ({len(prompt)} chars). Paste it into: {names}. Press Enter when done: ").strip().lower()
    if cmd == "q":
        return 0, True
    if cmd == "s":
        for n, key, _ in jobs:
            _skip(cfg, n, key)
        return 0, False
    saved, last = 0, None
    for n, key, _ in jobs:
        while True:
            cmd = input(f"   Copy the answer of {_label(n, shown)}, then press Enter: ").strip().lower()
            if cmd == "p":
                clip.set(prompt)
                print("   Prompt copied again.")
                continue
            if cmd == "q":
                return saved, True
            if cmd == "s":
                _skip(cfg, n, key)
                break
            ans = clip.get()
            if not ans.strip() or ans.strip() == prompt.strip():
                print("   The clipboard still holds the prompt. Copy the model's answer first.")
                continue
            if last and ans.strip() == last[1]:  # Enter without a new copy would save the wrong model's answer
                if input(f"   This is exactly the answer of {last[0]}. Did you copy the one of {_label(n, shown)}? Save it anyway? "
                         "(y/n): ").strip().lower() != "y":
                    continue
            if "```" not in ans and "contract " not in ans and len(ans) < 200:
                if input("   That answer looks short. Save it anyway? (y/n): ").strip().lower() != "y":
                    continue
            _save(llm, n, key, shown[n], ans)
            last = (n, ans.strip())
            saved += 1
            break
    return saved, False


def _collect_files(cfg, llm, jobs, shown) -> tuple[int, bool]:
    """The same without a clipboard: the person saves the answers as files."""
    first = llm.manual_dir(llm.get(jobs[0][0])) / f"{jobs[0][1]}.prompt.md"
    print(f"   Open {first} and paste its text into a new chat of: {', '.join(_label(n, shown) for n, _, _ in jobs)}")
    saved = 0
    for n, key, _ in jobs:
        f = llm.manual_dir(llm.get(n)) / f"{key}.answer.md"
        while True:
            cmd = input(f"   Save the answer of {_label(n, shown)} as {f}, then press Enter: ").strip().lower()
            if cmd == "q":
                return saved, True
            if cmd == "s":
                _skip(cfg, n, key)
                break
            if not f.exists() or not f.stat().st_size:
                print("   That file does not exist yet, or it is empty.")
                continue
            _save(llm, n, key, shown[n], None)
            saved += 1
            break
    return saved, False
