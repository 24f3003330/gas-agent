"""Shared helpers: config, .env, paths, CSV files, running commands."""
from __future__ import annotations

import csv
import json
import os
import re
import shutil
import subprocess
import sys
import time
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIST_VERSION = 3            # raise this when list/ changes, so finished repos get refreshed
FOUNDRY_VERSION = "0.3.0"   # Foundry 1.x removed testFail* tests, which many 2022 repos use


def log(msg: str) -> None:
    print(time.strftime("[%H:%M:%S] ") + msg, flush=True)


FROM_ENV_FILE: set[str] = set()   # names that came from .env, not from the computer's own settings


def load_env(path: Path) -> None:
    """Tiny .env loader (KEY=value lines). Real environment variables win."""
    if not path.exists():
        return
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key, val = key.strip(), val.strip().strip('"').strip("'")
        if val and key not in os.environ:
            os.environ[key] = val
            FROM_ENV_FILE.add(key)


class Config:
    def __init__(self, path: Path):
        self.path = path
        with open(path, "rb") as fh:
            self.raw = tomllib.load(fh)
        base = path.parent
        p = self.raw["paths"]
        self.data = (base / p["data_dir"]).resolve()
        self.work = (base / p["work_dir"]).resolve()
        self.cache = (base / p["cache_dir"]).resolve()
        for d in (self.data, self.work, self.cache):
            d.mkdir(parents=True, exist_ok=True)

    def __getitem__(self, key):
        return self.raw[key]

    # ---- the verified list that ships with the agent (list/repos.csv, list/contracts.csv)
    @property
    def use_list(self) -> bool:
        return bool(self.raw.get("list", {}).get("use_verified_list", True))

    def list_repos(self) -> list[dict]:
        return read_csv(self.path.parent / "list" / "repos.csv") if self.use_list else []

    def list_contracts(self, repo_id: str | None = None) -> list[dict]:
        if not self.use_list:
            return []
        rows = read_csv(self.path.parent / "list" / "contracts.csv")
        return [r for r in rows if repo_id is None or r["repo_id"] == repo_id]

    def list_contracts_has(self, cid: str) -> bool:
        if not hasattr(self, "_listed_cids"):
            self._listed_cids = {r["cid"] for r in self.list_contracts()}
        return cid in self._listed_cids

    def list_repo(self, repo_id: str) -> dict:
        """The list row of one repo ({} if it is not on the list)."""
        return next((r for r in self.list_repos() if r["repo_id"] == repo_id), {})

    def project_dir(self, repo_id: str) -> Path:
        """Folder with foundry.toml: the clone itself, or a folder inside it."""
        return self.repo_dir(repo_id) / (self.list_repo(repo_id).get("subdir") or "")

    # ---- shared files (tracked in git; every repo has its own files, so people never collide)
    @property
    def candidates_csv(self) -> Path:
        """The master list of repos (built once with `build-list`), in processing order."""
        (self.data / "queue").mkdir(parents=True, exist_ok=True)
        return self.data / "queue" / "repos.csv"

    @property
    def claims_dir(self) -> Path:
        d = self.data / "queue" / "claims"
        d.mkdir(parents=True, exist_ok=True)
        return d

    def repo_json(self, repo_id: str) -> Path:
        """Result of building + testing one repo."""
        return self.data / "repos" / f"{repo_id}.json"

    def picked_json(self, repo_id: str) -> Path:
        """Contracts picked from one repo."""
        return self.data / "picked" / f"{repo_id}.json"

    def all_repos(self) -> list[dict]:
        return [read_json(f) for f in sorted((self.data / "repos").glob("*.json"))]

    def all_contracts(self) -> list[dict]:
        rows = []
        for f in sorted((self.data / "picked").glob("*.json")):
            rows.extend(read_json(f, []))
        return rows

    @property
    def reports(self) -> Path:
        """Combined tables and charts (made locally from everyone's results, not tracked)."""
        d = getattr(self, "reports_dir", None) or self.path.parent / "reports"
        d.mkdir(exist_ok=True)
        return d

    def repo_dir(self, repo_id: str) -> Path:
        return self.work / "repos" / repo_id

    def contract_dir(self, cid: str) -> Path:
        d = self.data / "contracts" / cid
        d.mkdir(parents=True, exist_ok=True)
        return d

    def forge(self) -> str:
        exe = self["foundry"]["forge"]
        found = shutil.which(exe)
        if not found:
            for folder in (Path("C:/foundry/bin"), Path.home() / ".foundry" / "bin"):
                for name in ("forge.exe", "forge"):
                    if (folder / name).exists():
                        return str(folder / name)
            sys.exit("ERROR: 'forge' not found. Install Foundry (see GUIDE.md step 3) "
                     "or set [foundry] forge = full path in config.toml")
        return found

    def forge_version(self) -> str:
        """Version number of the installed forge, e.g. '0.3.0'."""
        if not getattr(self, "_forge_version", None):
            out = run([self.forge(), "--version"], timeout=60)[1]
            m = re.search(r"\d+\.\d+\.\d+", out)
            self._forge_version = m.group(0) if m else "unknown"
        return self._forge_version

    def require_forge(self) -> None:
        """Stop if this is not the Foundry version the whole team must use."""
        want = self["foundry"].get("version", FOUNDRY_VERSION)
        have = self.forge_version()
        if want and have != want:
            sys.exit(f"ERROR: this study needs Foundry {want}, but {self.forge()} is version {have}.\n"
                     f"Install {want} (see step 1c of the guide), open a new window, and run this again.")

    def forge_env(self) -> dict:
        env = dict(os.environ)
        f = self["foundry"]
        env["FOUNDRY_FUZZ_SEED"] = str(f["fuzz_seed"])
        env["FOUNDRY_FUZZ_RUNS"] = str(f["fuzz_runs"])
        env["FOUNDRY_INVARIANT_RUNS"] = str(f["invariant_runs"])
        env.pop("ETH_RPC_URL", None)  # never fork mainnet by accident
        env["FOUNDRY_FFI"] = "false"            # tests must not run programs on your computer
        env["FOUNDRY_DENY_WARNINGS"] = "false"  # a compiler warning is not a failure
        env["NO_COLOR"] = "1"
        return env


def repo_id_of(full_name: str) -> str:
    return full_name.replace("/", "__")


def safe_name(s: str) -> str:
    return re.sub(r"[^A-Za-z0-9_.-]+", "_", s)


def read_csv(path: Path) -> list[dict]:
    if not path.exists():
        return []
    with open(path, newline="", encoding="utf-8") as fh:
        return list(csv.DictReader(fh))


def write_csv(path: Path, rows: list[dict], fields: list[str] | None = None) -> None:
    if fields is None:
        fields = []
        for r in rows:
            for k in r:
                if k not in fields:
                    fields.append(k)
    tmp = path.with_suffix(".tmp")
    with open(tmp, "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        w.writerows(rows)
    os.replace(tmp, path)


def append_csv(path: Path, row: dict, fields: list[str]) -> None:
    new = not path.exists()
    with open(path, "a", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=fields, extrasaction="ignore")
        if new:
            w.writeheader()
        w.writerow(row)


def write_json(path: Path, obj) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(obj, indent=2), encoding="utf-8")
    os.replace(tmp, path)


def read_json(path: Path, default=None):
    if not path.exists():
        return default
    return json.loads(path.read_text(encoding="utf-8"))


def run(cmd: list[str], cwd: Path | None = None, timeout: int = 600, env: dict | None = None):
    """Run a command, never raise. Returns (returncode, stdout, stderr)."""
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=timeout, env=env)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired as e:
        out = e.stdout.decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        return -9, out, f"TIMEOUT after {timeout}s"
    except FileNotFoundError as e:
        return -1, "", f"command not found: {e}"


def parse_json_output(text: str):
    """forge sometimes prints lines before the JSON. Find and decode the JSON part."""
    dec = json.JSONDecoder()
    for i, ch in enumerate(text):
        if ch in "[{":
            try:
                obj, _ = dec.raw_decode(text[i:])
                return obj
            except json.JSONDecodeError:
                continue
    return None


def first_error(text: str, limit: int = 300) -> str:
    lines = [l for l in text.splitlines() if l.strip()]
    for i, l in enumerate(lines):
        if re.match(r"\s*(Error|TypeError|ParserError|DeclarationError)\s*(\(\d+\))?:", l) and "run failed" not in l \
                and "Compilation failed" not in l:
            return " | ".join(x.strip() for x in lines[i:i + 2])[:limit]
    for i, l in enumerate(lines):
        if "Error" in l or "error" in l:
            return " | ".join(lines[i:i + 3])[:limit]
    return " | ".join(lines[-3:])[:limit]


def remove_tree(path: Path) -> None:
    """Delete a folder, including read-only git files on Windows."""
    import stat

    def onerr(func, p, _exc):
        try:
            os.chmod(p, stat.S_IWRITE)
            func(p)
        except OSError:
            pass

    if not Path(path).exists():
        return
    if sys.version_info >= (3, 12):
        shutil.rmtree(path, onexc=onerr)
    else:
        shutil.rmtree(path, onerror=onerr)
