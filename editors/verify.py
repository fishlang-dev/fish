#!/usr/bin/env python3
"""Validate tree-sitter queries, editor configs, and cross-editor query sync."""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def load_grammar(node_types_path: Path):
    with node_types_path.open("r", encoding="utf-8") as f:
        entries = json.load(f)

    named_nodes: dict[str, set[str]] = {}
    supertypes: dict[str, list[str]] = {}
    unnamed_tokens: set[str] = set()

    for entry in entries:
        node_type = entry["type"]
        if entry.get("named"):
            fields = set(entry.get("fields", {}).keys())
            named_nodes[node_type] = fields
            if "subtypes" in entry:
                supertypes[node_type] = [s["type"] for s in entry["subtypes"] if s.get("named")]
        else:
            unnamed_tokens.add(node_type)

    # Supertypes inherit fields from their subtypes for query matching
    for st, subs in supertypes.items():
        for sub in subs:
            if sub in named_nodes:
                named_nodes[st].update(named_nodes[sub])

    return named_nodes, unnamed_tokens


def tokenize_scm(text: str, path: Path):
    tokens = []
    i = 0
    n = len(text)
    line = 1
    while i < n:
        ch = text[i]
        if ch == "\n":
            line += 1
            i += 1
        elif ch.isspace():
            i += 1
        elif ch == ";":
            while i < n and text[i] != "\n":
                i += 1
        elif ch in "()[]":
            tokens.append((ch, ch, line))
            i += 1
        elif ch == '"':
            start_line = line
            i += 1
            buf = []
            closed = False
            while i < n:
                c = text[i]
                if c == "\\" and i + 1 < n:
                    nxt = text[i + 1]
                    escapes = {"n": "\n", "r": "\r", "t": "\t", '"': '"', "\\": "\\"}
                    buf.append(escapes.get(nxt, nxt))
                    i += 2
                elif c == '"':
                    closed = True
                    i += 1
                    break
                else:
                    if c == "\n":
                        line += 1
                    buf.append(c)
                    i += 1
            if not closed:
                raise ValueError(f"{path}:{start_line}: unterminated string literal")
            tokens.append(("STRING", "".join(buf), start_line))
        else:
            start = i
            while i < n and not text[i].isspace() and text[i] not in '()[];"':
                i += 1
            word = text[start:i]
            if word.startswith("@"):
                tokens.append(("CAPTURE", word, line))
            elif word.startswith("#"):
                tokens.append(("PREDICATE", word, line))
            elif word.endswith(":") and len(word) > 1:
                tokens.append(("FIELD", word[:-1], line))
            elif word in ("*", "+", "?", "."):
                tokens.append(("OP", word, line))
            elif word.startswith("!"):
                tokens.append(("NEGFIELD", word[1:], line))
            else:
                tokens.append(("IDENT", word, line))
    return tokens


def validate_scm(path: Path, named_nodes: dict[str, set[str]], unnamed_tokens: set[str]) -> list[str]:
    errors: list[str] = []
    text = path.read_text(encoding="utf-8")
    try:
        tokens = tokenize_scm(text, path)
    except ValueError as e:
        return [str(e)]

    # Stack entries: (delimiter, node_type_or_None, is_predicate)
    stack: list[tuple[str, str | None, bool]] = []
    captures = 0
    i = 0
    while i < len(tokens):
        kind, val, line = tokens[i]

        if kind == "(":
            if i + 1 < len(tokens):
                nkind, nval, nline = tokens[i + 1]
                if nkind == "PREDICATE":
                    stack.append(("(", None, True))
                    i += 2
                    continue
                if nkind == "IDENT":
                    if nval not in named_nodes and nval not in ("_", "ERROR", "MISSING"):
                        errors.append(f"{path}:{nline}: unknown node type '({nval})'")
                    stack.append(("(", nval, False))
                    i += 2
                    continue
            stack.append(("(", None, False))
            i += 1
            continue

        if kind == "[":
            in_pred = any(s[2] for s in stack)
            parent_node = stack[-1][1] if stack else None
            stack.append(("[", parent_node, in_pred))
            i += 1
            continue

        if kind in (")", "]"):
            expected = "(" if kind == ")" else "["
            if not stack or stack[-1][0] != expected:
                errors.append(f"{path}:{line}: unmatched '{kind}'")
            else:
                stack.pop()
            i += 1
            continue

        in_pred = any(s[2] for s in stack)

        if kind == "CAPTURE":
            captures += 1
        elif kind == "STRING" and not in_pred:
            if val not in unnamed_tokens and val not in named_nodes:
                errors.append(f"{path}:{line}: unknown literal token {val!r}")
        elif kind == "FIELD" and not in_pred:
            parent_node = None
            for delim, ntype, _ in reversed(stack):
                if delim == "(" and ntype is not None:
                    parent_node = ntype
                    break
            if parent_node and parent_node in named_nodes:
                if val not in named_nodes[parent_node]:
                    errors.append(
                        f"{path}:{line}: unknown field '{val}:' on node '{parent_node}'"
                    )
        elif kind == "NEGFIELD" and not in_pred:
            parent_node = None
            for delim, ntype, _ in reversed(stack):
                if delim == "(" and ntype is not None:
                    parent_node = ntype
                    break
            if parent_node and parent_node in named_nodes:
                if val not in named_nodes[parent_node]:
                    errors.append(
                        f"{path}:{line}: unknown negated field '!{val}' on node '{parent_node}'"
                    )

        i += 1

    if stack:
        errors.append(f"{path}: unclosed delimiter '{stack[-1][0]}'")
    if captures == 0:
        errors.append(f"{path}: query contains no @captures")

    return errors


def check_sync() -> list[str]:
    errors: list[str] = []
    canonical = ROOT / "tree-sitter-fsh" / "queries"
    pairs = [
        (canonical / "highlights.scm", ROOT / "neovim" / "queries" / "fsh" / "highlights.scm"),
        (canonical / "highlights.scm", ROOT / "helix" / "runtime" / "queries" / "fsh" / "highlights.scm"),
        (canonical / "highlights.scm", ROOT / "zed" / "languages" / "fsh" / "highlights.scm"),
        (canonical / "textobjects.scm", ROOT / "neovim" / "queries" / "fsh" / "textobjects.scm"),
        (canonical / "textobjects.scm", ROOT / "helix" / "runtime" / "queries" / "fsh" / "textobjects.scm"),
        (canonical / "locals.scm", ROOT / "neovim" / "queries" / "fsh" / "locals.scm"),
        (canonical / "locals.scm", ROOT / "helix" / "runtime" / "queries" / "fsh" / "locals.scm"),
        (canonical / "folds.scm", ROOT / "neovim" / "queries" / "fsh" / "folds.scm"),
        (canonical / "indents.scm", ROOT / "helix" / "runtime" / "queries" / "fsh" / "indents.scm"),
    ]
    for src, dst in pairs:
        if not src.exists():
            errors.append(f"missing canonical query: {src}")
            continue
        if not dst.exists():
            errors.append(f"missing synced query: {dst}")
            continue
        if src.read_bytes() != dst.read_bytes():
            errors.append(
                f"query out of sync: {dst.relative_to(ROOT)} differs from {src.relative_to(ROOT)}"
            )
    return errors


def check_toml_and_json() -> list[str]:
    errors: list[str] = []

    # Helix languages.toml
    helix_toml = ROOT / "helix" / "languages.toml"
    with helix_toml.open("rb") as f:
        data = tomllib.load(f)
    ls = data.get("language-server", {}).get("fishc", {})
    if ls.get("command") != "fishc" or ls.get("args") != ["lsp"]:
        errors.append(f"{helix_toml}: expected [language-server.fishc] command='fishc', args=['lsp']")
    langs = [l for l in data.get("language", []) if l.get("name") == "fsh"]
    if not langs:
        errors.append(f"{helix_toml}: missing [[language]] entry with name='fsh'")
    else:
        lang = langs[0]
        if "fsh" not in lang.get("file-types", []):
            errors.append(f"{helix_toml}: language 'fsh' missing file-types=['fsh']")
        if "fishc" not in lang.get("language-servers", []):
            errors.append(f"{helix_toml}: language 'fsh' missing 'fishc' in language-servers")
        if lang.get("grammar") != "fsh":
            errors.append(f"{helix_toml}: language 'fsh' must set grammar='fsh'")
    grammars = [g for g in data.get("grammar", []) if g.get("name") == "fsh"]
    if not grammars:
        errors.append(f"{helix_toml}: missing [[grammar]] entry with name='fsh'")

    # Zed extension.toml
    zed_ext = ROOT / "zed" / "extension.toml"
    with zed_ext.open("rb") as f:
        ext = tomllib.load(f)
    if ext.get("id") != "fsh":
        errors.append(f"{zed_ext}: expected id='fsh'")
    if ext.get("schema_version") != 1:
        errors.append(f"{zed_ext}: expected schema_version=1")
    if "fsh" not in ext.get("grammars", {}):
        errors.append(f"{zed_ext}: missing [grammars.fsh]")
    if "fishc" not in ext.get("language_servers", {}):
        errors.append(f"{zed_ext}: missing [language_servers.fishc]")

    # Zed Cargo.toml
    zed_cargo = ROOT / "zed" / "Cargo.toml"
    with zed_cargo.open("rb") as f:
        cargo = tomllib.load(f)
    if cargo.get("package", {}).get("publish") is not False:
        errors.append(f"{zed_cargo}: package.publish must be false")
    if "cdylib" not in cargo.get("lib", {}).get("crate-type", []):
        errors.append(f"{zed_cargo}: [lib] crate-type must include 'cdylib'")
    if "zed_extension_api" not in cargo.get("dependencies", {}):
        errors.append(f"{zed_cargo}: missing zed_extension_api dependency")

    # Zed languages/fsh/config.toml
    zed_lang = ROOT / "zed" / "languages" / "fsh" / "config.toml"
    with zed_lang.open("rb") as f:
        zlang = tomllib.load(f)
    if zlang.get("grammar") != "fsh":
        errors.append(f"{zed_lang}: expected grammar='fsh'")
    if "fsh" not in zlang.get("path_suffixes", []):
        errors.append(f"{zed_lang}: expected 'fsh' in path_suffixes")

    # tree-sitter.json
    ts_json = ROOT / "tree-sitter-fsh" / "tree-sitter.json"
    with ts_json.open("r", encoding="utf-8") as f:
        ts_cfg = json.load(f)
    for g in ts_cfg.get("grammars", []):
        for key in ("highlights", "locals"):
            val = g.get(key)
            paths = [val] if isinstance(val, str) else (val or [])
            for rel in paths:
                if not (ROOT / "tree-sitter-fsh" / rel).exists():
                    errors.append(f"{ts_json}: referenced {key} path '{rel}' does not exist")

    return errors


def check_lua_files() -> list[str]:
    errors: list[str] = []
    lua_files = sorted((ROOT / "neovim").rglob("*.lua"))
    if not lua_files:
        return ["no Lua files found under editors/neovim"]

    luac = shutil.which("luac")
    nvim = shutil.which("nvim")

    for path in lua_files:
        if luac:
            res = subprocess.run([luac, "-p", str(path)], capture_output=True, text=True)
            if res.returncode != 0:
                errors.append(f"{path}: luac syntax error: {res.stderr.strip()}")
        elif nvim:
            res = subprocess.run(
                [nvim, "--headless", "-u", "NONE", "-c", f"lua assert(loadfile('{path}'))", "-c", "qa!"],
                capture_output=True,
                text=True,
            )
            if res.returncode != 0:
                errors.append(f"{path}: nvim loadfile error: {res.stderr.strip()}")
        else:
            # Lightweight delimiter and string balance check when neither luac nor nvim is installed
            text = path.read_text(encoding="utf-8")
            stack = []
            i = 0
            n = len(text)
            while i < n:
                ch = text[i]
                if ch == "-" and i + 1 < n and text[i + 1] == "-":
                    while i < n and text[i] != "\n":
                        i += 1
                elif ch in ('"', "'"):
                    q = ch
                    i += 1
                    while i < n and text[i] != q:
                        if text[i] == "\\":
                            i += 2
                        else:
                            i += 1
                    if i >= n:
                        errors.append(f"{path}: unterminated Lua string")
                        break
                    i += 1
                elif ch in "({[":
                    stack.append(ch)
                    i += 1
                elif ch in ")}]":
                    pairs = {")": "(", "}": "{", "]": "["}
                    if not stack or stack[-1] != pairs[ch]:
                        errors.append(f"{path}: unmatched '{ch}'")
                        break
                    stack.pop()
                    i += 1
                else:
                    i += 1
            if stack:
                errors.append(f"{path}: unclosed '{stack[-1]}'")
    return errors


def check_zed_rust() -> list[str]:
    errors: list[str] = []
    lib_rs = ROOT / "zed" / "src" / "lib.rs"
    if not lib_rs.exists():
        return [f"missing {lib_rs}"]

    rustc = shutil.which("rustc")
    if not rustc:
        return errors

    stub = """
pub type Result<T> = std::result::Result<T, String>;
pub struct LanguageServerId(String);
impl AsRef<str> for LanguageServerId {
    fn as_ref(&self) -> &str { &self.0 }
}
pub struct Worktree;
impl Worktree {
    pub fn which(&self, _binary: &str) -> Option<String> { None }
    pub fn shell_env(&self) -> Vec<(String, String)> { Vec::new() }
}
pub struct Command {
    pub command: String,
    pub args: Vec<String>,
    pub env: Vec<(String, String)>,
}
pub mod settings {
    use std::collections::HashMap;
    pub struct CommandSettings {
        pub path: Option<String>,
        pub arguments: Option<Vec<String>>,
        pub env: Option<HashMap<String, String>>,
    }
    pub struct LspSettings {
        pub binary: Option<CommandSettings>,
    }
    impl LspSettings {
        pub fn for_worktree(_name: &str, _wt: &crate::Worktree) -> crate::Result<Self> {
            Ok(Self { binary: None })
        }
    }
}
pub trait Extension {
    fn new() -> Self where Self: Sized;
    fn language_server_command(
        &mut self,
        _language_server_id: &LanguageServerId,
        _worktree: &Worktree,
    ) -> Result<Command>;
}
#[macro_export]
macro_rules! register_extension {
    ($t:ty) => {
        const _: fn() = || {
            fn _assert<T: $crate::Extension>() {}
            _assert::<$t>();
        };
    };
}
"""
    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        stub_rs = tmp_path / "stub.rs"
        stub_rs.write_text(stub, encoding="utf-8")
        stub_rlib = tmp_path / "libzed_extension_api.rlib"
        res1 = subprocess.run(
            [rustc, "--edition", "2021", "--crate-type", "lib", "--crate-name", "zed_extension_api",
             str(stub_rs), "-o", str(stub_rlib)],
            capture_output=True,
            text=True,
        )
        if res1.returncode != 0:
            errors.append(f"failed to compile zed_extension_api stub: {res1.stderr.strip()}")
            return errors

        res2 = subprocess.run(
            [rustc, "--edition", "2021", "--crate-type", "lib", "--emit=metadata",
             "--extern", f"zed_extension_api={stub_rlib}",
             str(lib_rs), "-o", str(tmp_path / "libzed_fsh.rmeta")],
            capture_output=True,
            text=True,
        )
        if res2.returncode != 0:
            errors.append(f"{lib_rs}: rustc check failed:\n{res2.stderr.strip()}")

    return errors


def check_corpus_coverage() -> list[str]:
    errors: list[str] = []
    corpus_path = ROOT / "tree-sitter-fsh" / "test" / "corpus" / "fish.txt"
    if not corpus_path.exists():
        return [f"missing corpus file: {corpus_path}"]

    corpus_text = corpus_path.read_text(encoding="utf-8")
    queries_dir = ROOT / "tree-sitter-fsh" / "queries"
    combined_queries = "\n".join(
        p.read_text(encoding="utf-8") for p in sorted(queries_dir.glob("*.scm"))
    )

    fish_nodes = [
        "match_expression",
        "match_arm",
        "variant_pattern",
        "wildcard_pattern",
        "object_match_pattern",
        "array_match_pattern",
        "pipe_expression",
        "topic",
        "comptime_statement",
        "unsafe_statement",
        "unsafe_expression",
        "macro_declaration",
        "using_declaration",
        "jsx_element",
        "jsx_opening_element",
        "jsx_closing_element",
        "jsx_self_closing_element",
        "jsx_attribute",
    ]
    for node in fish_nodes:
        if f"({node}" not in corpus_text:
            errors.append(f"corpus {corpus_path} does not exercise ({node})")
        if node not in combined_queries:
            errors.append(f"canonical queries do not reference Fish node '{node}'")

    return errors


def main() -> int:
    node_types_path = ROOT / "tree-sitter-fsh" / "src" / "node-types.json"
    named_nodes, unnamed_tokens = load_grammar(node_types_path)

    scm_files = sorted(
        list((ROOT / "tree-sitter-fsh" / "queries").glob("*.scm"))
        + list((ROOT / "neovim" / "queries" / "fsh").glob("*.scm"))
        + list((ROOT / "helix" / "runtime" / "queries" / "fsh").glob("*.scm"))
        + list((ROOT / "zed" / "languages" / "fsh").glob("*.scm"))
    )

    all_errors: list[str] = []
    for scm in scm_files:
        all_errors.extend(validate_scm(scm, named_nodes, unnamed_tokens))

    all_errors.extend(check_sync())
    all_errors.extend(check_toml_and_json())
    all_errors.extend(check_lua_files())
    all_errors.extend(check_zed_rust())
    all_errors.extend(check_corpus_coverage())

    if all_errors:
        for err in all_errors:
            print(f"FAIL: {err}", file=sys.stderr)
        print(f"\nVerification failed with {len(all_errors)} error(s).", file=sys.stderr)
        return 1

    print(
        f"OK: validated {len(scm_files)} query files against {len(named_nodes)} named / "
        f"{len(unnamed_tokens)} unnamed grammar nodes, sync checks, TOML/JSON configs, Lua files, "
        f"Zed Rust extension, and corpus coverage."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
