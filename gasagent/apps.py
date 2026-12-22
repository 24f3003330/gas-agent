"""Ask a model through its maker's own command line app, signed in with the person's own account.

    claude   Claude Code (Anthropic)        claude -p
    codex    Codex CLI (OpenAI / ChatGPT)   codex exec
    grok     Grok Build (xAI)               grok --prompt-file

These apps are coding agents that can read files and search the web. Here they may only answer: otherwise a model
could look up the human code it is compared with. So every prompt runs in an empty folder, with the tools turned
off as far as the app allows, and an answer is thrown away if the app used a tool anyway.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from .common import FROM_ENV_FILE

TIMEOUT = 900  # seconds for one answer
MAX_TOKENS = 32000  # longest answer Claude Code may ask for, thinking included

TITLES = {"claude": "Claude Code", "codex": "Codex", "grok": "Grok Build"}
HELP = {
    "claude": "install Claude Code (https://code.claude.com/docs), then run 'claude auth login'",
    "codex": "install it with 'npm install -g @openai/codex', then run 'codex login'",
    "grok": "install it with 'npm install -g @xai-official/grok', then run 'grok login'",
}
# With one of these set, the apps use an API account or another service (such as OpenRouter) instead of the
# person's own plan. Everything that starts with a PREFIX is left out too.
PAID_KEYS = {"OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY", "XAI_API_KEY"}
PREFIXES = ("ANTHROPIC_", "CLAUDE_CODE_USE_")
APP_ENV = {
    "claude": {"CLAUDE_CODE_MAX_OUTPUT_TOKENS": str(MAX_TOKENS)},
    # Grok gives up after 300 s without output, which is too short when it thinks for long. It would also read
    # the person's own rules and tools for other apps.
    "grok": {"GROK_HEADLESS_RETRY_DEADLINE_SECS": str(TIMEOUT),
             **{f"GROK_{a}_{w}_ENABLED": "false" for a in ("CLAUDE", "CURSOR", "CODEX")
                for w in ("SKILLS", "RULES", "AGENTS", "MCPS", "HOOKS")}},
}

CODEX_OFF = ("shell_tool", "unified_exec", "apps", "plugins", "browser_use", "computer_use", "in_app_browser",
             "image_generation", "view_image")
GROK_DENY = ("Bash", "Read", "Edit", "Write", "Grep", "WebFetch", "MCPTool")
GROK_OFF = "run_terminal_cmd,read_file,grep,list_dir,search_replace,web_search,web_fetch,todo_write,search_tool,use_tool,Agent"


# Grok expects to work in a project and otherwise only announces that it will look at the files.
NO_TOOLS = ("You have no tools and no access to files. Everything you need is in this message. "
            "Do not say what you are going to do: answer now, with the complete file.")


def only_announced(text: str) -> bool:
    """True for "I'll inspect the interfaces ...": a short text without any code instead of an answer."""
    return len(text) < 600 and "```" not in text and "pragma solidity" not in text


class AppError(Exception):
    """kind: "stop" (not signed in, plan limit: leave the app alone in this run), "busy" or "failed"."""

    def __init__(self, kind: str, message: str):
        super().__init__(message)
        self.kind = kind


def find(app: str) -> str | None:
    return shutil.which(app)


def ask(app: str, model: str, system: str, prompt: str) -> tuple[str, str, dict | None]:
    """Returns (answer, the model that answered as far as the app says, token usage)."""
    if app == "grok":
        system = f"{system} {NO_TOOLS}"
    answer = _ask(app, model, system, prompt)
    if "```solidity code block" in prompt and only_announced(answer[0]):  # once more, with a reminder
        answer = _ask(app, model, system, f"{prompt}\n\n{NO_TOOLS}")
        if only_announced(answer[0]):
            raise AppError("failed", f"{TITLES[app]} gave no code: {' '.join(answer[0].split())[:200]}")
    return answer


def _ask(app: str, model: str, system: str, prompt: str) -> tuple[str, str, dict | None]:
    exe = find(app)
    if not exe:
        raise AppError("stop", f"{TITLES[app]} is not installed: {HELP[app]}")
    env = {k: v for k, v in os.environ.items()
           if k not in PAID_KEYS | FROM_ENV_FILE and not k.startswith(PREFIXES)} | APP_ENV.get(app, {})
    with tempfile.TemporaryDirectory(prefix="gas-agent-") as tmp:
        args, stdin = _command(app, model, system, prompt, Path(tmp))
        work = Path(tmp) / "empty"
        work.mkdir()
        try:
            r = subprocess.run([exe, *args], input=stdin, cwd=work, env=env, capture_output=True,
                               text=True, encoding="utf-8", errors="replace", timeout=TIMEOUT + 60)
        except subprocess.TimeoutExpired:
            raise AppError("busy", f"no answer within {TIMEOUT // 60} minutes")
        except OSError as e:
            raise AppError("stop", f"{TITLES[app]} could not be started: {e}")
    text, used, usage, tools, error = _READ[app](r.stdout)
    if error or r.returncode != 0 or not text.strip():
        raise _error(app, error or (r.stderr or r.stdout).strip()[-600:] or "empty answer")
    if tools:
        raise AppError("failed", f"answer thrown away, because {TITLES[app]} used a tool ({', '.join(sorted(tools))})")
    if model and used and not any(u.startswith(model) for u in used):
        raise AppError("failed", f"answer thrown away, because it came from {', '.join(used)} instead of {model}")
    return text, next((u for u in used if model and u.startswith(model)), used[0] if used else model), usage


def _command(app: str, model: str, system: str, prompt: str, tmp: Path) -> tuple[list[str], str]:
    pick = ["--model", model] if model else []
    if app == "claude":
        return ["-p", *pick, "--system-prompt", system, "--tools", "", "--safe-mode", "--strict-mcp-config",
                "--setting-sources", "",  # the settings file can send Claude Code to another service
                "--no-session-persistence", "--output-format", "json"], prompt
    if app == "codex":
        s = tmp / "system.md"
        s.write_text(system, encoding="utf-8")
        off = [x for f in CODEX_OFF for x in ("--disable", f)]
        return ["exec", *pick, "--json", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config",
                "--sandbox", "read-only", "--no-subagents", *off, "-c", "web_search=disabled",
                "-c", f"model_instructions_file={s.as_posix()}", "-c", "project_doc_max_bytes=0", "-"], prompt
    f = tmp / "prompt.md"
    f.write_text(prompt, encoding="utf-8")
    deny = [x for rule in GROK_DENY for x in ("--deny", rule)]
    return [*pick, "--prompt-file", str(f), "--verbatim", "--system-prompt-override", system,
            "--tools", "todo_write", "--disallowed-tools", GROK_OFF, *deny, "--disable-web-search", "--no-subagents", "--no-plan",
            "--no-memory", "--output-format", "streaming-json"], ""


# ------------------------------------------------------------ reading what the apps print
# each returns (answer, models used, token usage, tools used, error)
def _lines(out: str) -> list[dict]:
    rows = []
    for line in out.splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if isinstance(row, dict):
            rows.append(row)
    return rows


def _read_claude(out: str):
    res = next((r for r in reversed(_lines(out)) if r.get("type") == "result"), None)
    if res is None:
        return "", [], None, set(), ""
    text = str(res.get("result") or "")
    error = (text or str(res.get("subtype"))) if res.get("is_error") else ""
    return text, list(res.get("modelUsage") or {}), res.get("usage"), set(), error


def _read_codex(out: str):
    text, usage, tools, error = "", None, set(), ""
    for e in _lines(out):
        kind, item = e.get("type"), e.get("item") or {}
        if kind == "item.completed" and item.get("type") == "agent_message":
            text = item.get("text") or ""
        elif str(kind).startswith("item.") and item.get("type") not in ("agent_message", "reasoning", "error",
                                                                       "todo_list"):
            tools.add(str(item.get("type")))
        elif kind == "turn.completed":
            usage, error = e.get("usage"), ""  # errors before this were retried by Codex itself
        elif kind == "turn.failed":
            error = str((e.get("error") or {}).get("message") or e)
        elif kind == "error":
            error = str(e.get("message") or e)
    return text, [], usage, tools, error


def _read_grok(out: str):
    text, used, usage, tools, error = "", [], None, set(), ""
    for e in _lines(out):
        kind = e.get("type")
        if kind == "text":
            text += e.get("data") or ""
        elif kind == "tool_call":
            tools.add(str(e.get("toolName") or e.get("title")))
        elif kind == "end":
            used, usage = list(e.get("modelUsage") or {}), e.get("usage")
            if e.get("stopReason") not in (None, "end_turn"):
                error = f"stopped early: {e['stopReason']}"
        elif kind == "error":
            error = str(e.get("message") or e)
    return text, used, usage, tools, error


_READ = {"claude": _read_claude, "codex": _read_codex, "grok": _read_grok}


def _error(app: str, message: str) -> AppError:
    low, short = message.lower(), " ".join(message.split())[:300]
    if re.search(r"signed in|sign in|log ?in|logged in|authenticat|unauthorized|\b401\b|\b403\b", low):
        return AppError("stop", f"{TITLES[app]} is not signed in: {HELP[app]} ({short})")
    if re.search(r"unknown option|unexpected argument|unrecognized|unknown feature", low):
        return AppError("stop", f"{TITLES[app]} is too old or too new for this agent, update it first ({short})")
    if re.search(r"overloaded|\b5\d\d\b|timed? ?out|connection|network|stream disconnected|deadline", low):
        return AppError("busy", short)
    if re.search(r"limit|quota|credit|\b429\b|upgrade|not supported|not available|does not exist", low):
        return AppError("stop", f"{TITLES[app]}: {short}")
    return AppError("failed", short)
