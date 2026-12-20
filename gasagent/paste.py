"""Copy-paste helper for models used through their free chat website (chatgpt.com, claude.ai).

For each waiting prompt it puts the prompt on your clipboard. You paste it into a NEW chat,
copy the model's answer, and press Enter; the helper reads the answer from the clipboard.
"""
from __future__ import annotations

import subprocess
import sys
import time

from .common import Config, log, write_json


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
from .llm import LLM


def paste(cfg: Config, provider: str) -> None:
    llm = LLM(cfg)
    p = llm.get(provider)
    if p.kind != "manual":
        raise SystemExit(f"'{provider}' is not a copy-paste provider (kind = \"manual\" in config.toml)")
    d = llm.manual_dir(p)
    todo = sorted(f for f in d.glob("*.prompt.md")
                  if not (d / f.name.replace(".prompt.md", ".answer.md")).exists())
    if not todo:
        log(f"No prompts waiting for {provider}. Run 'python agent.py run' first.")
        return
    clip = _Clipboard()
    root = clip if clip.mode else None

    site = p.base_url or "the chat website"
    print(f"\n{len(todo)} prompts for {provider}. Open {site} in your browser.")
    print("For each prompt: start a NEW chat, paste (Ctrl+V, or Cmd+V on a Mac), wait for the full answer,")
    print("click the answer's Copy button, then come back here and press Enter.")
    print("Type s + Enter to skip a prompt, q + Enter to stop.\n")
    shown = input("Which model does the website say it is using today (e.g. the name in the model menu)? ").strip()
    done = 0
    for i, f in enumerate(todo, 1):
        prompt = f.read_text(encoding="utf-8")
        answer_file = d / f.name.replace(".prompt.md", ".answer.md")
        if root is None:
            print(f"[{i}/{len(todo)}] Open {f}, paste its text into a new chat, and save the answer as\n"
                  f"          {answer_file}")
            if input("Press Enter for the next one (q = stop): ").strip().lower() == "q":
                break
            continue
        clip.set(prompt)
        while True:
            cmd = input(f"[{i}/{len(todo)}] prompt copied ({len(prompt)} chars). "
                        "Paste it, copy the answer, press Enter: ").strip().lower()
            if cmd in ("s", "q"):
                break
            ans = clip.get()
            if not ans.strip() or ans.strip() == prompt.strip():
                print("   The clipboard still holds the prompt. Copy the model's answer first.")
                continue
            if "```" not in ans and "contract " not in ans and len(ans) < 200:
                if input("   That answer looks short. Save it anyway? (y/n): ").strip().lower() != "y":
                    continue
            answer_file.write_text(ans, encoding="utf-8")
            write_json(d / f.name.replace(".prompt.md", ".meta.json"),
                       {"model_shown": shown, "pasted_at": time.strftime("%Y-%m-%d %H:%M:%S")})
            done += 1
            break
        if cmd == "q":
            break
    clip.close()
    log(f"saved {done} answers. Now run 'python agent.py run' again to use them.")
