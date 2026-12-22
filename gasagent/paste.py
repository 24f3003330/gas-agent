"""Copy-paste helper for models used through their free chat website (chatgpt.com, claude.ai),
and for Gemini prompts that the API did not answer (Google AI Studio).

For each waiting prompt it puts the prompt on your clipboard. You paste it into a NEW chat,
copy the model's answer, and press Enter; the helper reads the answer from the clipboard.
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


def can_ask() -> bool:
    """True if a person can answer in this window."""
    return bool(sys.stdin and sys.stdin.isatty())


def paste(cfg: Config, provider: str) -> None:
    """The `paste` command: everything that waits for one provider."""
    p = LLM(cfg).get(provider)
    if p.kind != "manual" and not paste_site(p):
        raise SystemExit(f"'{provider}' has no website to paste from (kind = \"manual\" in config.toml)")
    if not LLM(cfg).parked(provider):
        log(f"No prompts waiting for {provider}. Run 'python agent.py run' first.")
        return
    saved, _ = paste_prompts(cfg, provider)
    log(f"saved {saved} answers. Now run 'python agent.py run' again to use them.")


def _which_model(cfg: Config, p) -> str:
    """Ask once per run which model the website uses."""
    known = cfg.__dict__.setdefault("model_shown", {})
    if p.name not in known:
        site = paste_site(p)
        if site:
            print(f"IMPORTANT: choose the model {p.model} and set the temperature to {cfg['llm']['temperature']}, "
                  "so the answers are comparable with the ones from the API.")
            known[p.name] = input(f"Press Enter if you chose {p.model}, or type the name of the model you use "
                                  "instead: ").strip() or p.model
            if known[p.name] != p.model:
                print(f"   Note: {known[p.name]} is not the model in config.toml. The results will show this.")
        else:
            known[p.name] = input("Which model does the website say it is using today (e.g. the name in the "
                                  "model menu)? ").strip()
    return known[p.name]


def paste_prompts(cfg: Config, provider: str, cids: set[str] | None = None) -> tuple[int, bool]:
    """Go through the waiting prompts of one provider. Returns (answers saved, True if the person typed q)."""
    llm = LLM(cfg)
    p = llm.get(provider)
    d = llm.manual_dir(p)
    todo = llm.parked(provider, cids)
    by_hand = paste_site(p)
    site = by_hand[1] if by_hand else p.base_url or "the chat website"
    print(f"\n{len(todo)} prompts for {provider}. Open {site} in your browser.")
    print("For each prompt: start a NEW chat, paste (Ctrl+V, or Cmd+V on a Mac), wait for the full answer,")
    print("click the answer's Copy button, then come back here and press Enter.")
    print("Type s + Enter to skip a prompt, q + Enter to stop.\n")
    shown = _which_model(cfg, p)
    clip = _Clipboard()
    done, cmd = 0, ""
    for i, (key, what) in enumerate(todo, 1):
        prompt_file, answer_file = d / f"{key}.prompt.md", d / f"{key}.answer.md"
        prompt = prompt_file.read_text(encoding="utf-8")
        if what:
            print(f"[{i}/{len(todo)}] {provider}: {what}")
        if clip.mode:
            clip.set(prompt)
        while True:
            if clip.mode:
                cmd = input(f"[{i}/{len(todo)}] prompt copied ({len(prompt)} chars). "
                            "Paste it, copy the answer, press Enter: ").strip().lower()
            else:
                print(f"[{i}/{len(todo)}] Open {prompt_file}, paste its text into a new chat, and save the answer as\n"
                      f"          {answer_file}")
                cmd = input("Press Enter when it is saved (s = skip, q = stop): ").strip().lower()
            if cmd in ("s", "q"):
                break
            if clip.mode:
                ans = clip.get()
                if not ans.strip() or ans.strip() == prompt.strip():
                    print("   The clipboard still holds the prompt. Copy the model's answer first.")
                    continue
                if "```" not in ans and "contract " not in ans and len(ans) < 200:
                    if input("   That answer looks short. Save it anyway? (y/n): ").strip().lower() != "y":
                        continue
                answer_file.write_text(ans, encoding="utf-8")
            elif not answer_file.exists() or not answer_file.stat().st_size:
                print("   That file does not exist yet, or it is empty.")
                continue
            write_json(d / f"{key}.meta.json",
                       {"model_shown": shown, "site": by_hand[0] if by_hand else site,
                        "pasted_at": time.strftime("%Y-%m-%d %H:%M:%S")})
            done += 1
            break
        if cmd == "q":
            break
    clip.close()
    return done, cmd == "q"
