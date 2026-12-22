"""Light-weight Solidity source parsing (no compiler needed) and forge helpers."""
from __future__ import annotations

import re
from pathlib import Path

from .common import Config, parse_json_output, run, first_error

DECL_RE = re.compile(r"^\s*(abstract\s+)?(contract|library|interface)\s+([A-Za-z_]\w*)", re.M)
CODE_BLOCK_RE = re.compile(r"```(?:solidity|sol)?[ \t]*\n(.*?)```", re.S | re.I)


def strip_comments(src: str) -> str:
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c in "\"'":
            j = i + 1
            while j < n and src[j] != c:
                j += 2 if src[j] == "\\" else 1
            out.append(src[i:j + 1]); i = j + 1
        elif src.startswith("//", i):
            j = src.find("\n", i); i = n if j < 0 else j
        elif src.startswith("/*", i):
            j = src.find("*/", i + 2)
            nl = src[i:(n if j < 0 else j)].count("\n")
            out.append("\n" * nl); i = n if j < 0 else j + 2
        else:
            out.append(c); i += 1
    return "".join(out)


def declarations(src: str) -> list[tuple[str, str]]:
    """[(kind, name)] with kind in contract/abstract/library/interface."""
    res = []
    for m in DECL_RE.finditer(strip_comments(src)):
        kind = "abstract" if m.group(1) else m.group(2)
        res.append((kind, m.group(3)))
    return res


def _body(src: str, name: str) -> tuple[str, str] | None:
    """Return (header, body) of contract `name` using brace matching."""
    m = re.search(rf"^\s*(?:abstract\s+)?(?:contract|library|interface)\s+{re.escape(name)}\b[^{{]*", src, re.M)
    if not m:
        return None
    start = src.index("{", m.end() - 1 if src[m.end() - 1] == "{" else m.end())
    depth, i = 0, start
    while i < len(src):
        if src[i] == "{":
            depth += 1
        elif src[i] == "}":
            depth -= 1
            if depth == 0:
                return m.group(0).strip(), src[start + 1:i]
        i += 1
    return None


def file_level(clean: str, name: str) -> list[str]:
    """Declarations outside the contract (interfaces, errors, structs, ...) that other files may import."""
    hb = _body(clean, name)
    if not hb:
        return []
    start = clean.index(hb[0])
    end = clean.index(hb[1], start) + len(hb[1]) + 1
    rest = clean[:start] + "\n" + clean[end:]
    out, cur, depth = [], [], 0
    for ch in rest:
        cur.append(ch)
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
        if depth == 0 and ch in ";}":
            text = "".join(cur).strip()
            # an import or a constant with braces goes on until its semicolon
            if ch == "}" and re.match(r"import\b", text):
                continue
            cur = []
            if text == ";" or re.match(r"(pragma|import)\b", text):
                continue
            if re.match(r"function\b", text):
                text = text.split("{")[0].strip() + ";"
            out.append(re.sub(r"\n\s*\n+", "\n", text))
    return out


def is_inherited(name: str, files: list[Path]) -> bool:
    """True if another contract in the repo inherits from `name` (so it can use internal members)."""
    pat = re.compile(rf"\b(?:contract|interface)\s+\w+\s+is\b[^{{;]*\b{re.escape(name)}\b")
    return any(pat.search(strip_comments(f.read_text(encoding="utf-8", errors="replace"))) for f in files)


def interface_skeleton(src: str, name: str, internals: bool = False) -> str:
    """The parts other code (and the tests) depend on: pragma, imports, declarations outside the
    contract, inheritance, public/external function signatures, constructor, events, errors, types,
    public state. With `internals` (libraries, abstract and inherited contracts) also internal
    functions, modifiers and internal state."""
    clean = strip_comments(src)
    lines = []
    for m in re.finditer(r"^\s*(pragma\s[^;]+;|import\s[^;]+;)", clean, re.M):
        lines.append(m.group(1).strip())
    hb = _body(clean, name)
    if not hb:
        return "\n".join(lines)
    header, body = hb
    lines.append("")
    lines.extend(file_level(clean, name))
    lines.append(header + " {")
    # split body into top-level statements (depth 0 inside the contract)
    depth, cur, items = 0, [], []
    for ch in body:
        if ch == "{":
            if depth == 0:
                items.append(("".join(cur).strip(), True)); cur = []
            depth += 1
            continue
        if ch == "}":
            depth -= 1
            if depth == 0:
                cur = []
            continue
        if depth == 0:
            if ch == ";":
                items.append(("".join(cur).strip(), False)); cur = []
            else:
                cur.append(ch)
    keep = []
    for text, has_block in items:
        t = " ".join(text.split())
        if not t:
            continue
        hm = re.match(r"\w+", t)
        head = hm.group(0) if hm else ""
        if head in ("function", "constructor", "receive", "fallback"):
            if head == "function" and not re.search(r"\b(public|external)\b", t) \
                    and (not internals or re.search(r"\bprivate\b", t)):
                continue
            keep.append("    " + t + ";")
        elif head in ("event", "error", "using"):
            keep.append("    " + t + ";")
        elif head in ("struct", "enum"):
            block = _block_text(body, t)
            keep.append("    " + t + " " + block)
        elif head == "modifier":
            if internals:
                keep.append("    " + t + ";")
        elif re.search(r"\bpublic\b", t):
            if re.search(r"\bconstant\b", t):
                keep.append("    " + t + ";")
            else:
                keep.append("    " + re.split(r"=(?!>)", t)[0].strip() + ";   // public state variable (getter)")
        elif internals and not re.search(r"\bprivate\b", t) and re.match(r"[\w.]+", t):
            keep.append("    " + (t if re.search(r"\bconstant\b", t) else re.split(r"=(?!>)", t)[0].strip()) + ";")
    lines.extend(keep)
    lines.append("}")
    return "\n".join(lines)


def _block_text(body: str, head: str) -> str:
    name = head.split()[1] if len(head.split()) > 1 else ""
    m = re.search(rf"\b(struct|enum)\s+{re.escape(name)}\s*\{{([^}}]*)\}}", body)
    if not m:
        return "{ }"
    inner = " ".join(m.group(2).split())
    return "{ " + inner + " }"


def pragma_line(src: str) -> str:
    m = re.search(r"^\s*pragma\s+solidity[^;]+;", strip_comments(src), re.M)
    return m.group(0).strip() if m else ""


def imports(src: str) -> list[str]:
    return [m.group(0).strip() for m in re.finditer(r"^\s*import\s[^;]+;", strip_comments(src), re.M)]


def extract_code(text: str) -> str | None:
    """Pull the Solidity file out of an LLM answer."""
    blocks = CODE_BLOCK_RE.findall(text or "")
    blocks = [b for b in blocks if re.search(r"\b(contract|library)\s+\w+", b)]
    if blocks:
        return max(blocks, key=len).strip() + "\n"
    if text and "pragma solidity" in text and re.search(r"\bcontract\s+\w+", text):
        start = text.find("// SPDX")
        if start < 0:
            start = text.index("pragma solidity")
        return text[start:].strip() + "\n"
    return None


def count_lines(src: str) -> int:
    return sum(1 for l in strip_comments(src).splitlines() if l.strip())


# ------------------------------------------------------------------ forge

def forge_paths(cfg: Config, repo: Path) -> tuple[str, str]:
    """(src_dir, test_dir) as configured in the repo's foundry.toml."""
    code, out, _ = run([cfg.forge(), "config", "--json"], cwd=repo, timeout=120, env=cfg.forge_env())
    conf = parse_json_output(out) if code == 0 else None
    if isinstance(conf, dict):
        return conf.get("src", "src"), conf.get("test", "test")
    return "src", "test"


def test_contracts_in(files: list[Path]) -> list[str]:
    names = []
    for f in files:
        for kind, n in declarations(f.read_text(encoding="utf-8", errors="replace")):
            if kind == "contract":
                names.append(n)
    return names


def forge_test(cfg: Config, repo: Path, match_contracts: list[str] | None = None) -> dict:
    """Run forge test --json. Returns {compiled, error, tests: {id: {ok, gas}}}."""
    cmd = [cfg.forge(), "test", "--json"]
    if match_contracts:
        cmd += ["--match-contract", "^(" + "|".join(sorted(set(match_contracts))) + ")$"]
    code, out, err = run(cmd, cwd=repo, timeout=cfg["filter"]["test_timeout"], env=cfg.forge_env())
    data = parse_json_output(out)
    if not isinstance(data, dict):
        return {"compiled": False, "error": first_error(out + "\n" + err), "tests": {}}
    tests = {}
    for suite, res in data.items():
        for tname, t in (res.get("test_results") or {}).items():
            kind = t.get("kind") or {}
            gas = None
            if "Unit" in kind:
                gas = kind["Unit"].get("gas")
            elif "Fuzz" in kind:
                gas = kind["Fuzz"].get("median_gas")
            tests[f"{suite}::{tname}"] = {"ok": t.get("status") == "Success", "gas": gas}
    return {"compiled": True, "error": "", "tests": tests}


def forge_gas_report(cfg: Config, repo: Path, contract_name: str, rel_path: str,
                     match_contracts: list[str] | None = None) -> dict | None:
    cmd = [cfg.forge(), "test", "--gas-report", "--json"]
    if match_contracts:
        cmd += ["--match-contract", "^(" + "|".join(sorted(set(match_contracts))) + ")$"]
    code, out, err = run(cmd, cwd=repo, timeout=cfg["filter"]["test_timeout"], env=cfg.forge_env())
    data = parse_json_output(out)
    if not isinstance(data, list):
        return None
    rel = rel_path.replace("\\", "/")
    best = None
    for entry in data:
        cname = entry.get("contract", "")
        path, _, name = cname.rpartition(":")
        if name != contract_name:
            continue
        if path.replace("\\", "/").endswith(rel) or best is None:
            best = entry
    if not best:
        return None
    dep = best.get("deployment") or {}
    # --gas-report runs every call as its own transaction, and some tests fail only in that mode.
    # Per-function gas from failing tests means nothing, so leave it out (deployment gas is still right).
    funcs = {k: v.get("median") for k, v in (best.get("functions") or {}).items()} if code == 0 else {}
    # forge says 0 when it saw no direct deployment (e.g. a factory creates the contract), so 0 = not measured
    return {"deploy_gas": dep.get("gas") or None, "deploy_size": dep.get("size"), "functions": funcs}
