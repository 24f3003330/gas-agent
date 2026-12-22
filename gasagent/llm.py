"""Pluggable LLM providers (OpenAI-compatible chat API) with caching, rate limits and quotas.

Every answer is cached on disk under cache/llm/, keyed by provider + model + prompt.
Running a stage again never pays for the same prompt twice, so a run that stops on a
rate limit can simply be started again later.
"""
from __future__ import annotations

import hashlib
import json
import os
import time
from dataclasses import dataclass

import requests

from . import apps
from .common import Config, log, read_json, write_json


class QuotaExhausted(Exception):
    """The provider refuses more requests for now (daily cap or repeated 429s)."""


class ProviderError(Exception):
    pass


class ProviderBusy(ProviderError):
    """The provider is overloaded or unreachable (HTTP 5xx, timeout). Skip this prompt, try it again later."""


# An overloaded model: wait 10, 20, 40, 80 s between 5 tries (Gemini: only 2 tries, see PASTE_SITES), then skip
# the prompt. After 2 skipped prompts in a row the model is left alone for 10 minutes, so an outage does not
# hold up the rest of the run.
BUSY_TRIES, FIRST_WAIT, MAX_WAIT = 5, 10, 120
PAUSE_AFTER, PAUSE_SECONDS = 2, 600


# When this API gives no answer, the same prompt can be run by hand on the provider's own website, with the
# same model. The prompt is then saved and waits for the person, like the prompts for ChatGPT and Claude.
# (name, address, how often the API is tried before the prompt is left to the person)
PASTE_SITES = {"generativelanguage.googleapis.com": ("Google AI Studio", "https://aistudio.google.com", 2),
               "api.groq.com": ("the Groq playground", "https://console.groq.com/playground", BUSY_TRIES)}


def paste_site(p: "Provider") -> tuple[str, str, int] | None:
    """The entry of PASTE_SITES for an API provider, if it has one."""
    return next((site for host, site in PASTE_SITES.items() if host in p.base_url), None)


class ManualPending(Exception):
    """A copy-paste provider: the prompt was saved, the answer is not pasted in yet."""


@dataclass
class Provider:
    name: str
    kind: str
    base_url: str
    api_key_env: str
    model: str
    rpm: int
    rpd: int
    send_temperature: bool = True
    max_tokens_field: str = "max_tokens"
    choose: str = ""   # chat website: the model to pick in its menu ("" = whatever the free plan gives)

    app: str = ""      # kind "app": the command line app that runs this model (see apps.py)

    @property
    def label(self) -> str:
        """Name used in results tables, e.g. gemini(gemini-2.5-flash)."""
        return self.name

    def api_key(self) -> str:
        return os.environ.get(self.api_key_env, "") if self.api_key_env else ""

    def available(self) -> tuple[bool, str]:
        if self.kind in ("echo", "manual"):
            return True, ""
        if self.kind == "app":
            return (True, "") if apps.find(self.app) else (False, f"{apps.TITLES[self.app]} is not installed: "
                                                                  f"{apps.HELP[self.app]}")
        if self.kind == "anthropic" and not self.api_key():
            return True, ""  # the Anthropic SDK can also use an `ant auth login` sign-in
        if self.api_key_env and not self.api_key():
            return False, f"{self.api_key_env} is empty in .env"
        return True, ""


class LLM:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        self.dir = cfg.cache / "llm"
        self.usage_dir = cfg.cache / "usage"
        self.dir.mkdir(parents=True, exist_ok=True)
        self.usage_dir.mkdir(parents=True, exist_ok=True)
        self.last_call: dict[str, float] = {}
        self.job = ""   # what the current prompt is for, e.g. "<contract> gen-gemini"
        # shared by all stages and repos of one run, so each of them does not have to find out again
        state = cfg.__dict__.setdefault("llm_state", {"exhausted": set(), "busy": {}, "paused_until": {}})
        self.exhausted: set[str] = state["exhausted"]
        self.busy: dict[str, int] = state["busy"]                  # prompts skipped in a row
        self.paused_until: dict[str, float] = state["paused_until"]
        self.providers = {}
        for name, p in cfg["providers"].items():
            self.providers[name] = Provider(
                name=name, kind=p.get("kind", "openai"), base_url=p.get("base_url", "").rstrip("/"),
                api_key_env=p.get("api_key_env", ""), model=p.get("model", "" if p.get("kind") == "app" else p.get("kind", "echo")),
                rpm=int(p.get("rpm", 0)), rpd=int(p.get("rpd", 0)),
                send_temperature=bool(p.get("send_temperature", True)),
                max_tokens_field=p.get("max_tokens_field", "max_tokens"), choose=p.get("choose", ""),
                app=p.get("app", ""))
            if self.providers[name].kind == "app" and p.get("app") not in apps.TITLES:
                raise SystemExit(f"config.toml [providers.{name}]: app must be one of {', '.join(apps.TITLES)}")

    def get(self, name: str) -> Provider:
        if name not in self.providers:
            raise SystemExit(f"Provider '{name}' is not defined in config.toml [providers.{name}]")
        return self.providers[name]

    def usable(self, names: list[str]) -> list[Provider]:
        out = []
        for n in names:
            p = self.get(n)
            ok, why = p.available()
            if ok or paste_site(p):  # without a key, its prompts are run by hand
                out.append(p)
            else:
                log(f"skipping provider {n}: {why}")
        return out

    # ------------------------------------------------------------ usage counters
    def _usage_file(self, p: Provider):
        return self.usage_dir / f"{p.name}_{time.strftime('%Y-%m-%d')}.json"

    def used_today(self, p: Provider) -> int:
        return read_json(self._usage_file(p), {"calls": 0})["calls"]

    def _count(self, p: Provider) -> None:
        f = self._usage_file(p)
        u = read_json(f, {"calls": 0})
        u["calls"] += 1
        write_json(f, u)

    # ------------------------------------------------------------ main call
    def cache_key(self, p: Provider, messages: list[dict]) -> str:
        l = self.cfg["llm"]
        blob = json.dumps({"base": p.base_url or p.app, "model": p.model, "messages": messages,
                           "temperature": l["temperature"], "max_tokens": l["max_tokens"]},
                          sort_keys=True)
        return hashlib.sha256(blob.encode()).hexdigest()[:32]

    def may_ask(self, p: Provider) -> bool:
        """False while a provider is left alone (quota used up, or overloaded a moment ago)."""
        return p.name not in self.exhausted and time.time() >= self.paused_until.get(p.name, 0)

    def cached(self, p: Provider, messages: list[dict]) -> str | None:
        hit = read_json(self.dir / f"{self.cache_key(p, messages)}.json")
        return hit["response"] if hit else None

    def origin(self, p: Provider, messages: list[dict]) -> dict:
        """Where the saved answer to a prompt came from: the API, or pasted by hand from a website."""
        hit = read_json(self.dir / f"{self.cache_key(p, messages)}.json")
        if not hit:
            return {}
        params = hit.get("params") or {}
        return {"answer_from": "pasted by hand" if params.get("manual") else params.get("app") or "API",
                "model": params.get("model_shown") or hit.get("model", ""),
                "time": params.get("pasted_at") or hit.get("time", "")}

    def chat(self, p: Provider, messages: list[dict], echo: str = "", by_hand: bool = True) -> str:
        """by_hand = when the API gives no answer, save the prompt so it can be run by hand (see paste_site)."""
        if p.kind == "echo":
            return echo
        key = self.cache_key(p, messages)
        hit = read_json(self.dir / f"{key}.json")
        if hit and p.kind == "app" and "```solidity code block" in messages[-1]["content"] \
                and apps.only_announced(hit["response"]):
            hit = None  # saved by an older version of the agent; not an answer
        if hit:
            return hit["response"]
        if p.kind == "manual":
            return self._manual(p, key, messages)
        if not (by_hand and paste_site(p)):
            return self._api(p, key, messages)
        text = self._pasted(p, key, messages)
        if text is not None:
            return text
        try:
            ok, why = p.available()
            if not ok:
                raise ProviderBusy(why)
            text = self._api(p, key, messages)
        except (ProviderError, QuotaExhausted):
            self._save_prompt(p, key, messages)
            raise
        (self.manual_dir(p) / f"{key}.prompt.md").unlink(missing_ok=True)  # no need to run it by hand any more
        return text

    def _api(self, p: Provider, key: str, messages: list[dict]) -> str:
        if p.name in self.exhausted:
            raise QuotaExhausted(f"{p.name}: already stopped earlier in this run")
        if time.time() < self.paused_until.get(p.name, 0):
            raise ProviderBusy(f"{p.name} is overloaded; leaving it alone until "
                               + time.strftime("%H:%M", time.localtime(self.paused_until[p.name])))
        if p.rpd and self.used_today(p) >= p.rpd:
            self.exhausted.add(p.name)
            raise QuotaExhausted(f"{p.name}: daily cap of {p.rpd} requests reached (config rpd)")

        if p.kind == "anthropic":
            return self._anthropic(p, key, messages)
        if p.kind == "app":
            return self._app(p, key, messages)

        l = self.cfg["llm"]
        body = {"model": p.model, "messages": messages, p.max_tokens_field: l["max_tokens"]}
        if p.send_temperature:
            body["temperature"] = l["temperature"]
        headers = {"Content-Type": "application/json"}
        if p.api_key():
            headers["Authorization"] = f"Bearer {p.api_key()}"
        url = f"{p.base_url}/chat/completions"

        delay = FIRST_WAIT
        busy = 0
        attempt = -1
        while attempt < l["max_retries"]:
            attempt += 1
            self._throttle(p)
            t0 = time.time()
            try:
                r = requests.post(url, headers=headers, json=body, timeout=300)
            except requests.RequestException as e:
                # a timeout already took 5 minutes, so it counts as two tries
                busy += 2 if isinstance(e, requests.Timeout) else 1
                delay = self._wait_busy(p, busy, delay, e.__class__.__name__)
                continue
            if r.status_code >= 500:
                busy += 1
                delay = self._wait_busy(p, busy, delay, f"HTTP {r.status_code}", _retry_after(r))
                continue
            self._count(p)
            if r.status_code == 200:
                self.busy[p.name] = 0
                try:
                    data = r.json()
                except ValueError:
                    raise ProviderError(f"{p.name}: answer is not JSON: {r.text[:200]}")
                try:
                    text = data["choices"][0]["message"]["content"] or ""
                except (KeyError, IndexError, TypeError):
                    raise ProviderError(f"{p.name}: unexpected answer {str(data)[:300]}")
                self._store(p, key, messages, text, data.get("usage"), time.time() - t0,
                            {k: v for k, v in body.items() if k not in ("messages",)})
                return text
            if r.status_code == 400 and _fix_params(body, r.text):
                p.send_temperature = "temperature" in body
                if "max_completion_tokens" in body:
                    p.max_tokens_field = "max_completion_tokens"
                log(f"  {p.name}: adjusted request parameters for this model, retrying")
                continue
            if r.status_code == 429:
                wait = _retry_after(r) or delay
                low = r.text.lower()
                # Google says "quota" for the per-minute limit too; only the daily one can't be waited out
                if any(w in low for w in ("per day", "perday", "daily")) and attempt >= 1:
                    self.exhausted.add(p.name)
                    raise QuotaExhausted(f"{p.name}: {r.text[:200]}")
                if paste_site(p):
                    busy += 1
                    delay = self._wait_busy(p, busy, delay, "HTTP 429 (too many requests)", _retry_after(r))
                    continue
                log(f"  {p.name}: HTTP {r.status_code}, waiting {int(wait)}s (attempt {attempt + 1})")
                time.sleep(wait); delay = min(delay * 2, 300)
                continue
            if r.status_code in (401, 403):
                self.exhausted.add(p.name)
                raise QuotaExhausted(f"{p.name}: HTTP {r.status_code} (check the API key): {r.text[:200]}")
            raise ProviderError(f"{p.name}: HTTP {r.status_code}: {r.text[:300]}")
        self.exhausted.add(p.name)
        raise QuotaExhausted(f"{p.name}: still rate limited after {l['max_retries']} retries")

    def _wait_busy(self, p: Provider, tries: int, delay: float, why: str, asked: float | None = None) -> float:
        """Wait before the next try and return the wait after that, or give up on this prompt."""
        site = paste_site(p)
        most = site[2] if site else BUSY_TRIES
        if tries >= most:
            self._give_up(p, f"{why}, gave up")
        wait = min(asked or delay, MAX_WAIT)
        log(f"  {p.name}: {why}, waiting {int(wait)}s (try {tries} of {most})")
        time.sleep(wait)
        return min(delay * 2, MAX_WAIT)

    def _give_up(self, p: Provider, why: str) -> None:
        self.busy[p.name] = self.busy.get(p.name, 0) + 1
        if self.busy[p.name] >= PAUSE_AFTER:
            self.paused_until[p.name] = time.time() + PAUSE_SECONDS
            log(f"  {p.name} is not answering; leaving it alone for {PAUSE_SECONDS // 60} minutes and carrying on")
        raise ProviderBusy(f"{p.name}: {why}")

    def _store(self, p, key, messages, text, usage, seconds, params=None):
        write_json(self.dir / f"{key}.json", {
            "provider": p.name, "model": p.model, "time": time.strftime("%Y-%m-%d %H:%M:%S"),
            "seconds": round(seconds, 1), "usage": usage, "params": params,
            "messages": messages, "response": text})

    # ------------------------------------------------------------ Claude (official Anthropic SDK)
    def _anthropic(self, p: Provider, key: str, messages: list[dict]) -> str:
        try:
            import anthropic
        except ImportError:
            raise SystemExit("The Claude provider needs the Anthropic SDK: pip install anthropic")
        if not hasattr(self, "_claude"):
            self._claude = anthropic.Anthropic(api_key=p.api_key() or None, base_url=p.base_url or None,
                                               max_retries=self.cfg["llm"]["max_retries"], timeout=600)
        system = "\n".join(m["content"] for m in messages if m["role"] == "system")
        chat = [m for m in messages if m["role"] != "system"]
        if p.rpd and self.used_today(p) >= p.rpd:
            self.exhausted.add(p.name)
            raise QuotaExhausted(f"{p.name}: daily cap of {p.rpd} requests reached (config rpd)")
        self._throttle(p)
        t0 = time.time()
        try:
            # Claude's current models do not accept a custom temperature, so it is not sent.
            with self._claude.messages.stream(model=p.model, max_tokens=self.cfg["llm"]["max_tokens"],
                                              system=system, messages=chat) as stream:
                resp = stream.get_final_message()
        except anthropic.AuthenticationError as e:
            self.exhausted.add(p.name)
            raise QuotaExhausted(f"{p.name}: API key rejected ({e.message})")
        except anthropic.PermissionDeniedError as e:
            self.exhausted.add(p.name)
            raise QuotaExhausted(f"{p.name}: permission denied ({e.message})")
        except anthropic.RateLimitError as e:
            self.exhausted.add(p.name)
            raise QuotaExhausted(f"{p.name}: rate limited after retries ({e.message})")
        except anthropic.NotFoundError as e:
            raise ProviderError(f"{p.name}: model '{p.model}' not found ({e.message})")
        except anthropic.BadRequestError as e:
            if "credit" in str(e.message).lower():
                self.exhausted.add(p.name)
                raise QuotaExhausted(f"{p.name}: out of credit ({e.message})")
            raise ProviderError(f"{p.name}: {e.message}")
        except anthropic.APIStatusError as e:
            if e.status_code >= 500:  # the SDK has already retried
                self._give_up(p, f"HTTP {e.status_code}")
            raise ProviderError(f"{p.name}: HTTP {e.status_code}: {e.message}")
        except anthropic.APIConnectionError as e:
            self._give_up(p, f"connection failed ({e})")
        self._count(p)
        self.busy[p.name] = 0
        if resp.stop_reason == "refusal":
            text = "(the model declined this request)"
        else:
            text = "".join(b.text for b in resp.content if b.type == "text")
        self._store(p, key, messages, text, resp.usage.model_dump() if resp.usage else None,
                    time.time() - t0, {"model": p.model, "max_tokens": self.cfg["llm"]["max_tokens"],
                                       "stop_reason": resp.stop_reason})
        return text

    # ------------------------------------------------------------ the maker's own command line app
    def _app(self, p: Provider, key: str, messages: list[dict]) -> str:
        system = "\n".join(m["content"] for m in messages if m["role"] == "system") or "Answer the question."
        prompt = "\n\n".join(m["content"] for m in messages if m["role"] != "system")
        self._throttle(p)
        t0 = time.time()
        try:
            text, model, usage = apps.ask(p.app, p.model, system, prompt)
        except apps.AppError as e:
            if e.kind == "stop":
                self.exhausted.add(p.name)
                raise QuotaExhausted(f"{p.name}: {e}")
            if e.kind == "busy":
                self._give_up(p, str(e))
            raise ProviderError(f"{p.name}: {e}")
        self._count(p)
        self.busy[p.name] = 0
        self._store(p, key, messages, text, usage, time.time() - t0,
                    {"app": apps.TITLES[p.app], "model_shown": model or f"{apps.TITLES[p.app]}'s default model"})
        return text

    # ------------------------------------------------------------ copy-paste through a free chat website
    def manual_dir(self, p: Provider):
        d = self.cfg.cache / "manual" / p.name
        d.mkdir(parents=True, exist_ok=True)
        return d

    def _manual(self, p: Provider, key: str, messages: list[dict]) -> str:
        text = self._pasted(p, key, messages)
        if text is not None:
            return text
        self._save_prompt(p, key, messages)
        raise ManualPending(p.name)

    def _pasted(self, p: Provider, key: str, messages: list[dict]) -> str | None:
        """The answer pasted by hand, if there is one."""
        d = self.manual_dir(p)
        answer = d / f"{key}.answer.md"
        if answer.exists() and answer.read_text(encoding="utf-8").strip():
            text = answer.read_text(encoding="utf-8")
            meta = read_json(d / f"{key}.meta.json", {})
            self._store(p, key, messages, text, None, 0, {"model": p.model, "manual": True, **meta})
            return text
        return None

    def _save_prompt(self, p: Provider, key: str, messages: list[dict]) -> None:
        prompt = "\n\n".join(m["content"] for m in messages)
        d = self.manual_dir(p)
        (d / f"{key}.prompt.md").write_text(prompt, encoding="utf-8")
        if self.job:
            for old in d.glob("*.for.txt"):  # an older prompt for the same version is out of date
                k = old.name[:-len(".for.txt")]
                if k != key and old.read_text(encoding="utf-8") == self.job and not (d / f"{k}.answer.md").exists():
                    old.unlink()
                    (d / f"{k}.prompt.md").unlink(missing_ok=True)
            (d / f"{key}.for.txt").write_text(self.job, encoding="utf-8")

    def parked(self, name: str, cids: set[str] | None = None) -> list[tuple[str, str]]:
        """Prompts of one provider that wait for a pasted answer: [(key, "<contract> <version>")], in work order.

        cids = only prompts for these contracts. Prompts saved by an older agent have no note about what they
        are for; they are only returned (with "") if there are no others.
        """
        d = self.cfg.cache / "manual" / name
        out = []
        for f in d.glob("*.prompt.md"):
            k = f.name[:-len(".prompt.md")]
            answer = d / f"{k}.answer.md"
            if not (answer.exists() and answer.stat().st_size) and not (self.dir / f"{k}.json").exists():
                what = d / f"{k}.for.txt"
                out.append((k, what.read_text(encoding="utf-8") if what.exists() else ""))
        named = [x for x in out if x[1]]
        if cids is not None:
            out = [x for x in named if x[1].split(" ")[0] in cids]
        elif named:
            out = named
        return sorted(out, key=lambda x: x[1])

    def _throttle(self, p: Provider) -> None:
        if not p.rpm:
            return
        gap = 60.0 / p.rpm
        wait = self.last_call.get(p.name, 0) + gap - time.time()
        if wait > 0:
            time.sleep(wait)
        self.last_call[p.name] = time.time()


def _retry_after(r) -> float | None:
    v = r.headers.get("retry-after")
    try:
        return min(float(v), 600) if v else None
    except ValueError:
        return None


def _fix_params(body: dict, error_text: str) -> bool:
    """Some models reject temperature or want max_completion_tokens. Fix the body once."""
    low = error_text.lower()
    changed = False
    if "temperature" in low and "temperature" in body:
        body.pop("temperature")
        changed = True
    if "max_completion_tokens" in low and "max_tokens" in body:
        body["max_completion_tokens"] = body.pop("max_tokens")
        changed = True
    return changed
