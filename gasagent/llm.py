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

from .common import Config, log, read_json, write_json


class QuotaExhausted(Exception):
    """The provider refuses more requests for now (daily cap or repeated 429s)."""


class ProviderError(Exception):
    pass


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

    @property
    def label(self) -> str:
        """Name used in results tables, e.g. gemini(gemini-2.5-flash)."""
        return self.name

    def api_key(self) -> str:
        return os.environ.get(self.api_key_env, "") if self.api_key_env else ""

    def available(self) -> tuple[bool, str]:
        if self.kind in ("echo", "manual"):
            return True, ""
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
        self.exhausted: set[str] = set()
        self.providers = {}
        for name, p in cfg["providers"].items():
            self.providers[name] = Provider(
                name=name, kind=p.get("kind", "openai"), base_url=p.get("base_url", "").rstrip("/"),
                api_key_env=p.get("api_key_env", ""), model=p.get("model", p.get("kind", "echo")),
                rpm=int(p.get("rpm", 0)), rpd=int(p.get("rpd", 0)),
                send_temperature=bool(p.get("send_temperature", True)),
                max_tokens_field=p.get("max_tokens_field", "max_tokens"))

    def get(self, name: str) -> Provider:
        if name not in self.providers:
            raise SystemExit(f"Provider '{name}' is not defined in config.toml [providers.{name}]")
        return self.providers[name]

    def usable(self, names: list[str]) -> list[Provider]:
        out = []
        for n in names:
            p = self.get(n)
            ok, why = p.available()
            if ok:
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
        blob = json.dumps({"base": p.base_url, "model": p.model, "messages": messages,
                           "temperature": l["temperature"], "max_tokens": l["max_tokens"]},
                          sort_keys=True)
        return hashlib.sha256(blob.encode()).hexdigest()[:32]

    def cached(self, p: Provider, messages: list[dict]) -> str | None:
        hit = read_json(self.dir / f"{self.cache_key(p, messages)}.json")
        return hit["response"] if hit else None

    def chat(self, p: Provider, messages: list[dict], echo: str = "") -> str:
        if p.kind == "echo":
            return echo
        key = self.cache_key(p, messages)
        hit = read_json(self.dir / f"{key}.json")
        if hit:
            return hit["response"]
        if p.kind == "manual":
            return self._manual(p, key, messages)
        if p.name in self.exhausted:
            raise QuotaExhausted(p.name)
        if p.rpd and self.used_today(p) >= p.rpd:
            self.exhausted.add(p.name)
            raise QuotaExhausted(f"{p.name}: daily cap of {p.rpd} requests reached (config rpd)")

        if p.kind == "anthropic":
            return self._anthropic(p, key, messages)

        l = self.cfg["llm"]
        body = {"model": p.model, "messages": messages, p.max_tokens_field: l["max_tokens"]}
        if p.send_temperature:
            body["temperature"] = l["temperature"]
        headers = {"Content-Type": "application/json"}
        if p.api_key():
            headers["Authorization"] = f"Bearer {p.api_key()}"
        url = f"{p.base_url}/chat/completions"

        delay = 10.0
        for attempt in range(l["max_retries"] + 1):
            self._throttle(p)
            t0 = time.time()
            try:
                r = requests.post(url, headers=headers, json=body, timeout=300)
            except requests.RequestException as e:
                log(f"  {p.name}: network error {e.__class__.__name__}, retrying")
                time.sleep(delay); delay = min(delay * 2, 300)
                continue
            self._count(p)
            if r.status_code == 200:
                data = r.json()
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
            if r.status_code == 429 or r.status_code >= 500:
                wait = _retry_after(r) or delay
                low = r.text.lower()
                if r.status_code == 429 and any(w in low for w in ("per day", "daily", "quota", "requests per day")) \
                        and attempt >= 1:
                    self.exhausted.add(p.name)
                    raise QuotaExhausted(f"{p.name}: {r.text[:200]}")
                log(f"  {p.name}: HTTP {r.status_code}, waiting {int(wait)}s (attempt {attempt + 1})")
                time.sleep(wait); delay = min(delay * 2, 300)
                continue
            if r.status_code in (401, 403):
                self.exhausted.add(p.name)
                raise QuotaExhausted(f"{p.name}: HTTP {r.status_code} (check the API key): {r.text[:200]}")
            raise ProviderError(f"{p.name}: HTTP {r.status_code}: {r.text[:300]}")
        self.exhausted.add(p.name)
        raise QuotaExhausted(f"{p.name}: still rate limited after {l['max_retries']} retries")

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
            raise ProviderError(f"{p.name}: HTTP {e.status_code}: {e.message}")
        except anthropic.APIConnectionError as e:
            raise ProviderError(f"{p.name}: connection failed ({e})")
        self._count(p)
        if resp.stop_reason == "refusal":
            text = "(the model declined this request)"
        else:
            text = "".join(b.text for b in resp.content if b.type == "text")
        self._store(p, key, messages, text, resp.usage.model_dump() if resp.usage else None,
                    time.time() - t0, {"model": p.model, "max_tokens": self.cfg["llm"]["max_tokens"],
                                       "stop_reason": resp.stop_reason})
        return text

    # ------------------------------------------------------------ copy-paste through a free chat website
    def manual_dir(self, p: Provider):
        d = self.cfg.cache / "manual" / p.name
        d.mkdir(parents=True, exist_ok=True)
        return d

    def _manual(self, p: Provider, key: str, messages: list[dict]) -> str:
        d = self.manual_dir(p)
        answer = d / f"{key}.answer.md"
        if answer.exists() and answer.read_text(encoding="utf-8").strip():
            text = answer.read_text(encoding="utf-8")
            meta = read_json(d / f"{key}.meta.json", {})
            self._store(p, key, messages, text, None, 0, {"model": p.model, "manual": True, **meta})
            return text
        prompt = "\n\n".join(m["content"] for m in messages)
        (d / f"{key}.prompt.md").write_text(prompt, encoding="utf-8")
        raise ManualPending(p.name)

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
