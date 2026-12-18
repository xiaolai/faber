"""Shared deterministic lexical/structural parsing primitives (stdlib-only).

Replaces brittle single-line regexes with:
- Exact line-preserving comment & string tokenization (supports nested /* */ for Swift/Rust)
- Balanced parenthesis/brace call-tree extraction across arbitrary newlines
- Safe AST-based constant folding (`1 + 12`, `CGFloat(1 + 12)`, `8 * 2`)
- Local numeric constant & laundering container tracking (`StudioMetrics`, `LocalMetrics`, etc.)
- Token arithmetic detection (`DS.Space.md + 4`, `DSTokens.spaceMd + 4.dp`, `ds_tokens::SPACE_MD + 4`)
"""

from __future__ import annotations

import ast
import fnmatch
import os
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

IGNORED_DIRS = frozenset({
    ".git",
    ".build",
    ".wt",
    ".factory",
    ".swiftpm",
    "node_modules",
    "target",
    "__pycache__",
    ".pytest_cache",
    "dist",
    "build",
    "out",
    ".next",
    ".nuxt",
    ".svelte-kit",
    ".turbo",
    ".vercel",
    ".output",
    ".cache",
    ".parcel-cache",
    ".angular",
    ".expo",
    ".storybook-static",
    ".dart_tool",
    "DerivedData",
    ".gradle",
    "hvigor",
    ".hvigor",
    "oh_modules",
    "bin",
    "obj",
    "coverage",
    ".venv",
    "venv",
    "Pods",
    "Carthage",
})

PLACEHOLDER_PATTERNS = (
    re.compile(r"\bUnassigned\b"),
    re.compile(r"\bLorem\s+ipsum\b", re.IGNORECASE),
    re.compile(r"\bPlaceholder\b"),
)

LAUNDERING_CONTAINER_RE = re.compile(
    r"\b(?:Studio|Local|App|View|Custom|My|Screen|Pane|Card|Toolbar)?(?:Metrics|Spacing|LayoutConstants|Dimensions|Sizes|Paddings|Radii|Colors|Palette|ThemeConstants)\b"
)

HEX_COLOR_RE = re.compile(r"#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})\b")

GENERATED_HEADER_RE = re.compile(r"(?:AUTO-GENERATED|GENERATED\s+BY)", re.IGNORECASE)

TEST_DIR_NAMES = frozenset({
    "tests",
    "test",
    "__tests__",
    "androidtest",
    "uitests",
    "unittest",
    "unittests",
})

# Case-insensitive for dotted/underscored test markers (*.test.*, *.spec.*, *_test.*);
# case-sensitive PascalCase for *Test(s).{swift,kt,cs,ets} so words like Latest.swift are never skipped.
_DOTTED_OR_SNAKE_TEST_FILE_RE = re.compile(
    r"(?:\.(?:test|spec)\.[A-Za-z0-9]+|_tests?\.[A-Za-z0-9]+)$",
    re.IGNORECASE,
)
_PASCAL_TEST_FILE_RE = re.compile(
    r"(?:^|[^a-z]|[a-z])Tests?\.(?:swift|kt|cs|ets)$",
)

HOTKEY_CONTEXT_RE = re.compile(
    r"[A-Za-z0-9_]*(?:hot[-_]?key|shortcut|keyEquivalent|keyCombo|keyBinding|keybind|accelerator|chord)[A-Za-z0-9_]*",
    re.IGNORECASE,
)
_SWIFTUI_KEYBOARD_SHORTCUT_MODIFIER_RE = re.compile(r"\.\s*keyboardShortcut\s*\(", re.IGNORECASE)

SANITIZER_CALL_BEFORE_RE = re.compile(
    r"(?:"
    r"===?|!==?"
    r"|\b(?:equals|eq_ignore_ascii_case|contains|replace|strip_prefix|strip_suffix|"
    r"starts_with|ends_with|startswith|endswith|indexof|trim_matches|matches|filter|"
    r"assert_eq!?|assert_ne!?|debug_assert_eq!?|debug_assert_ne!?)\s*\([^()\n]*"
    r")\s*$",
    re.IGNORECASE,
)

SANITIZER_AFTER_RE = re.compile(
    r"^\s*(?:===?|!==?|\.(?:equals|eq_ignore_ascii_case|contains|replace)\s*\()",
    re.IGNORECASE,
)


def is_generated_token_file(path: Path, source: str) -> bool:
    """Return True for generated design-token files (*.generated.xaml/.css or AUTO-GENERATED headers)."""
    name_lower = path.name.lower()
    if name_lower.endswith((".generated.xaml", ".generated.css")):
        return True
    if path.name in {"DSResources.xaml", "tokens.css", "gtk-tokens.css"} and "Generated" in path.parts:
        return True
    header = "\n".join(source.splitlines()[:10])
    return bool(GENERATED_HEADER_RE.search(header))


TOKEN_DEF_STEM_RE = re.compile(
    r"(?:^|[-_.])(?:design[-_]?)?(?:tokens?|palette|color[-_]?tokens?)$"
    r"|(?:^|[A-Za-z0-9])(?:Tokens?|Palette)$",
)

CODE_THEME_STEM_RE = re.compile(
    r"(?:^|[-_.])theme$|(?:^|[A-Za-z0-9])Theme$",
)

_UNICODE_BOUNDARY_HEX = frozenset({
    "0x10ffff",
    "0x010000",
    "0x10000",
    "0xffff",
    "0x0000",
    "0xd800",
    "0xdfff",
    "0xfeff",
    "0xfffd",
})

_NON_COLOR_CONTEXT_RE = re.compile(
    r"\b(?:FourCharCode|OSType|ResType|AEKeyword|EventHotKeyID|signature|kEvent\w*|kAE\w*|"
    r"fourcc|unicode|codepoint|code_point|codePoint|scalar|fromCodePoint|charCode|"
    r"utf8|utf16|utf32|surrogate|bitmask)\b",
    re.IGNORECASE,
)

_COLOR_CTOR_BEFORE_RE = re.compile(
    r"\b(?:Color|NSColor|UIColor|Color\.FromArgb|rgb|rgba|argb|"
    r"backgroundColor|foregroundColor|fontColor|borderColor|fillColor|strokeColor|tintColor|"
    r"fill|stroke|background)\s*\([^()\n]*$",
    re.IGNORECASE,
)

_COLOR_PROP_CONTEXT_RE = re.compile(
    r"\b(?:color|fill|stroke|background|foreground|tint|accent|border|shadow|highlight|brush)\b",
    re.IGNORECASE,
)

_BITWISE_BEFORE_RE = re.compile(r"(?:[&|^~]|<<|>>)\s*$")
_BITWISE_AFTER_RE = re.compile(r"^\s*(?:[&|^]|<<|>>)")


def is_token_definition_file(
    path: Path,
    source: str,
    extra_token_files: Sequence[str] = (),
) -> bool:
    """Return True for canonical design-token / theme definition files (app-agnostic)."""
    if is_generated_token_file(path, source):
        return True
    stem = path.stem
    if TOKEN_DEF_STEM_RE.search(stem):
        return True
    if path.suffix.lower() != ".css" and CODE_THEME_STEM_RE.search(stem):
        return True
    if extra_token_files:
        posix = path.as_posix()
        name = path.name
        for pat in extra_token_files:
            cleaned = pat.strip().lstrip("./")
            if not cleaned:
                continue
            if fnmatch.fnmatch(name, cleaned) or fnmatch.fnmatch(posix, cleaned) or fnmatch.fnmatch(posix, f"*/{cleaned}"):
                return True
    return False


def is_non_color_hex_literal(code: str, start: int, end: int, match_text: str) -> bool:
    """Return True when a 0x... hex literal is clearly non-color (Unicode, FourCharCode, bitmask)."""
    low = match_text.lower()
    if not low.startswith("0x"):
        return False
    line_start = code.rfind("\n", 0, start) + 1
    line_end = code.find("\n", end)
    if line_end == -1:
        line_end = len(code)
    before = code[line_start:start]
    after = code[end:line_end]
    line_text = code[line_start:line_end]

    # Explicit color constructors are always colors
    if _COLOR_CTOR_BEFORE_RE.search(before):
        return False

    # Bitwise masks / shifts
    if _BITWISE_BEFORE_RE.search(before) or _BITWISE_AFTER_RE.search(after):
        return True

    # Apple FourCharCode / OSType / Carbon event / Unicode scalar / bitmask context
    if _NON_COLOR_CONTEXT_RE.search(line_text):
        return True

    # Well-known Unicode codepoint bounds outside color-related lines
    if low in _UNICODE_BOUNDARY_HEX and not _COLOR_PROP_CONTEXT_RE.search(line_text):
        return True

    return False


def load_faber_yaml_config(root: Path) -> Dict[str, Any]:
    """Read optional `exclude` and `token_files` lists plus manifest directory from the nearest faber.yaml."""
    result: Dict[str, Any] = {"exclude": [], "token_files": [], "manifest_dir": None}
    cur = root.resolve() if root.is_dir() else root.resolve().parent
    yaml_path: Optional[Path] = None
    for candidate in (cur, *cur.parents):
        p = candidate / "faber.yaml"
        if p.is_file():
            yaml_path = p
            break
        if (candidate / ".git").exists():
            break
    if yaml_path is None:
        return result
    result["manifest_dir"] = yaml_path.parent.resolve()
    try:
        from ..yaml_compat import loads_yaml

        parsed = loads_yaml(yaml_path.read_text(encoding="utf-8"))
        if not isinstance(parsed, dict):
            return result
        for key in ("exclude", "excludes", "ignore"):
            raw = parsed.get(key)
            if isinstance(raw, list):
                result["exclude"].extend(str(item).strip() for item in raw if isinstance(item, str) and item.strip())
        for key in ("token_files", "tokenFiles"):
            raw = parsed.get(key)
            if isinstance(raw, list):
                result["token_files"].extend(str(item).strip() for item in raw if isinstance(item, str) and item.strip())
    except Exception:
        return result
    return result


def is_path_excluded(
    rel_posix: str,
    rel_parts: Sequence[str],
    extra_excludes: Sequence[str] = (),
) -> bool:
    """Return True if a relative path matches built-in IGNORED_DIRS or user-configured faber.yaml excludes."""
    if any(part in IGNORED_DIRS for part in rel_parts):
        return True
    for raw_pat in extra_excludes:
        pat = raw_pat.strip().strip("/")
        if not pat:
            continue
        if pat in rel_parts:
            return True
        if rel_posix == pat or rel_posix.startswith(f"{pat}/"):
            return True
        if fnmatch.fnmatch(rel_posix, pat) or any(fnmatch.fnmatch(part, pat) for part in rel_parts):
            return True
    return False


def is_full_path_excluded(
    path: Path,
    root: Path,
    extra_excludes: Sequence[str] = (),
    manifest_dir: Optional[Path] = None,
) -> bool:
    """Evaluate exclusions relative to both scan `root` and optional `manifest_dir`."""
    resolved = path.resolve()
    bases = [root.resolve()]
    if manifest_dir is not None:
        md = manifest_dir.resolve()
        if md not in bases:
            bases.append(md)
    for base in bases:
        try:
            rel = resolved.relative_to(base)
        except ValueError:
            continue
        if is_path_excluded(rel.as_posix(), rel.parts, extra_excludes):
            return True
    return False


def walk_files(
    root: Path,
    extra_excludes: Sequence[str] = (),
    manifest_dir: Optional[Path] = None,
) -> List[Path]:
    """Deterministically walk regular files under `root`, pruning ignored & excluded directories in place."""
    if not root.is_dir():
        return [root] if root.is_file() else []
    collected: List[Path] = []
    root_resolved = root.resolve()
    manifest_resolved = manifest_dir.resolve() if manifest_dir is not None else None
    for dirpath, dirnames, filenames in os.walk(root_resolved):
        cur_dir = Path(dirpath)
        rel_dir = cur_dir.relative_to(root_resolved)
        rel_dir_parts = rel_dir.parts
        kept_dirs: List[str] = []
        for d in sorted(dirnames):
            child_parts = (*rel_dir_parts, d)
            child_posix = "/".join(child_parts)
            if is_path_excluded(child_posix, child_parts, extra_excludes):
                continue
            if manifest_resolved is not None:
                try:
                    m_rel = (cur_dir / d).relative_to(manifest_resolved)
                    if is_path_excluded(m_rel.as_posix(), m_rel.parts, extra_excludes):
                        continue
                except ValueError:
                    pass
            kept_dirs.append(d)
        dirnames[:] = kept_dirs
        for fname in sorted(filenames):
            candidate = cur_dir / fname
            if not candidate.is_file():
                continue
            file_parts = (*rel_dir_parts, fname)
            file_posix = "/".join(file_parts)
            if is_path_excluded(file_posix, file_parts, extra_excludes):
                continue
            if manifest_resolved is not None:
                try:
                    m_rel = candidate.relative_to(manifest_resolved)
                    if is_path_excluded(m_rel.as_posix(), m_rel.parts, extra_excludes):
                        continue
                except ValueError:
                    pass
            collected.append(candidate)
    return collected


def is_test_dir_name(name: str) -> bool:
    """Return True if a single directory segment name represents a test directory."""
    low = name.lower()
    return low in TEST_DIR_NAMES or low.endswith((".tests", ".test"))


def find_project_root(path: Path) -> Optional[Path]:
    """Locate nearest enclosing project root (.git or faber.yaml) for relative path checks."""
    cur = path.resolve() if path.is_dir() else path.resolve().parent
    for candidate in (cur, *cur.parents):
        if (candidate / ".git").exists() or (candidate / "faber.yaml").is_file():
            return candidate
    return None


def is_test_file(path: Path, *, root: Optional[Path] = None) -> bool:
    """Return True if path belongs to a unit/integration test directory or test file."""
    dir_parts: Sequence[str]
    resolved = path.resolve()
    is_dir = path.is_dir()
    if root is not None:
        try:
            rel = resolved.relative_to(root.resolve())
            dir_parts = rel.parts if is_dir else rel.parts[:-1]
        except ValueError:
            dir_parts = path.parts if is_dir else path.parts[:-1]
    else:
        dir_parts = path.parts if is_dir else path.parts[:-1]

    if any(is_test_dir_name(part) for part in dir_parts):
        return True
    if is_dir:
        return False
    name = path.name
    if _DOTTED_OR_SNAKE_TEST_FILE_RE.search(name):
        return True
    if _PASCAL_TEST_FILE_RE.search(name):
        return True
    return False


def strip_rust_cfg_test_blocks(code: str) -> str:
    """Blank out Rust `#[cfg(test)]` modules/functions while preserving exact line numbers."""
    cfg_re = re.compile(r"#\s*\[\s*cfg\s*\(\s*(?:test|all\s*\([^)]*\btest\b[^)]*\))\s*\)\s*\]")
    out: List[str] = []
    pos = 0
    n = len(code)
    while pos < n:
        m = cfg_re.search(code, pos)
        if not m:
            out.append(code[pos:])
            break
        out.append(code[pos : m.start()])
        # Find the opening '{' of the annotated item (skipping attributes/signatures, stopping on ';')
        i = m.end()
        brace_idx = -1
        while i < n:
            ch = code[i]
            if ch == "{":
                brace_idx = i
                break
            if ch == ";":
                # e.g. `#[cfg(test)] mod tests;`
                i += 1
                break
            i += 1
        if brace_idx != -1:
            _, close_idx = extract_brace_block(code, brace_idx)
            span = code[m.start() : close_idx + 1]
            out.append("\n" * span.count("\n"))
            pos = close_idx + 1
        else:
            span = code[m.start() : i]
            out.append("\n" * span.count("\n"))
            pos = i
    return "".join(out)


@dataclass(frozen=True)
class CallExpr:
    """A parsed call expression `callee(args_text)` with exact start/end line numbers."""
    callee: str
    args_text: str
    start_line: int
    end_line: int
    raw: str


def strip_c_comments(source: str, *, nested_block: bool = False) -> str:
    """Strip // and /* ... */ comments while preserving exact newlines and string literals."""
    out: List[str] = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""

        # String literal (", ', `)
        if ch in ('"', "'", "`"):
            quote = ch
            # Triple-quoted string (Swift/Kotlin)
            if quote == '"' and source[i : i + 3] == '"""':
                out.append('"""')
                i += 3
                while i < n:
                    if source[i : i + 3] == '"""':
                        out.append('"""')
                        i += 3
                        break
                    out.append(source[i])
                    i += 1
                continue
            out.append(quote)
            i += 1
            while i < n:
                c = source[i]
                out.append(c)
                if c == "\\" and i + 1 < n:
                    i += 1
                    out.append(source[i])
                elif c == quote:
                    i += 1
                    break
                i += 1
            continue

        # Line comment //
        if ch == "/" and nxt == "/":
            i += 2
            while i < n and source[i] != "\n":
                i += 1
            continue

        # Block comment /* ... */
        if ch == "/" and nxt == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if nested_block and source[i : i + 2] == "/*":
                    depth += 1
                    i += 2
                elif source[i : i + 2] == "*/":
                    depth -= 1
                    i += 2
                else:
                    if source[i] == "\n":
                        out.append("\n")
                    i += 1
            continue

        out.append(ch)
        i += 1
    return "".join(out)


def extract_allow_reason(
    raw_lines: Sequence[str],
    line_no: int,
    tag: str,
    aliases: Sequence[str] = (),
) -> Optional[str]:
    """Return justification reason if `faber-allow: <tag>` (or alias) appears on `line_no` or the preceding line."""
    candidates = [tag, *aliases]
    for idx in (line_no - 1, line_no - 2):
        if 0 <= idx < len(raw_lines):
            line = raw_lines[idx]
            for cand in candidates:
                m = re.search(rf"faber-allow:\s*{re.escape(cand)}(?=$|[\s*/>\-])(.*)$", line)
                if m:
                    tail = m.group(1).strip()
                    tail = re.sub(r"(?:\*/|-->)\s*$", "", tail).strip()
                    return tail or "explicit faber-allow comment"
    return None


def has_allow_comment(
    raw_lines: Sequence[str],
    line_no: int,
    tag: str,
    aliases: Sequence[str] = (),
) -> bool:
    """Check if `faber-allow: <tag>` appears on `line_no` or the immediately preceding line."""
    return extract_allow_reason(raw_lines, line_no, tag, aliases=aliases) is not None


def line_at_offset(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def extract_balanced_calls(code: str, callee_names: Set[str]) -> List[CallExpr]:
    """Find all calls `.name(...)` or `name(...)` across arbitrary multiline spans."""
    results: List[CallExpr] = []
    # Match identifier immediately before '(' (allowing whitespace/newlines between name and '(')
    pattern = re.compile(r"(\.?\b[A-Za-z_][A-Za-z0-9_]*)\s*\(")
    n = len(code)
    for m in pattern.finditer(code):
        raw_name = m.group(1)
        bare_name = raw_name.lstrip(".")
        if bare_name not in callee_names and raw_name not in callee_names:
            continue
        open_idx = m.end() - 1
        depth = 1
        i = open_idx + 1
        in_str: Optional[str] = None
        while i < n and depth > 0:
            c = code[i]
            if in_str:
                if c == "\\" and i + 1 < n:
                    i += 2
                    continue
                if c == in_str:
                    in_str = None
            else:
                if c in ('"', "'", "`"):
                    in_str = c
                elif c == "(":
                    depth += 1
                elif c == ")":
                    depth -= 1
            i += 1
        if depth == 0:
            args_text = code[open_idx + 1 : i - 1]
            start_line = line_at_offset(code, m.start())
            end_line = line_at_offset(code, i - 1)
            results.append(
                CallExpr(
                    callee=raw_name,
                    args_text=args_text,
                    start_line=start_line,
                    end_line=end_line,
                    raw=code[m.start() : i],
                )
            )
    return results


def split_top_level_args(args_text: str) -> List[str]:
    """Split call arguments by commas at nesting depth 0."""
    args: List[str] = []
    buf: List[str] = []
    depth_p = depth_b = depth_k = 0
    in_str: Optional[str] = None
    i = 0
    n = len(args_text)
    while i < n:
        c = args_text[i]
        if in_str:
            buf.append(c)
            if c == "\\" and i + 1 < n:
                i += 1
                buf.append(args_text[i])
            elif c == in_str:
                in_str = None
        else:
            if c in ('"', "'", "`"):
                in_str = c
                buf.append(c)
            elif c == "(":
                depth_p += 1
                buf.append(c)
            elif c == ")":
                depth_p = max(0, depth_p - 1)
                buf.append(c)
            elif c == "[":
                depth_k += 1
                buf.append(c)
            elif c == "]":
                depth_k = max(0, depth_k - 1)
                buf.append(c)
            elif c == "{":
                depth_b += 1
                buf.append(c)
            elif c == "}":
                depth_b = max(0, depth_b - 1)
                buf.append(c)
            elif c == "," and depth_p == 0 and depth_b == 0 and depth_k == 0:
                args.append("".join(buf).strip())
                buf = []
            else:
                buf.append(c)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        args.append(tail)
    return args


def _eval_numeric_ast(node: ast.AST) -> Optional[float]:
    if isinstance(node, ast.Constant) and isinstance(node.value, (int, float)) and not isinstance(node.value, bool):
        return float(node.value)
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.UAdd, ast.USub)):
        v = _eval_numeric_ast(node.operand)
        if v is None:
            return None
        return v if isinstance(node.op, ast.UAdd) else -v
    if isinstance(node, ast.BinOp) and isinstance(node.op, (ast.Add, ast.Sub, ast.Mult, ast.Div, ast.FloorDiv)):
        left = _eval_numeric_ast(node.left)
        right = _eval_numeric_ast(node.right)
        if left is None or right is None:
            return None
        if isinstance(node.op, ast.Add):
            return left + right
        if isinstance(node.op, ast.Sub):
            return left - right
        if isinstance(node.op, ast.Mult):
            return left * right
        if isinstance(node.op, ast.Div):
            return left / right if right != 0 else None
        if isinstance(node.op, ast.FloorDiv):
            return left // right if right != 0 else None
    if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
        # Unwrap numeric casts: CGFloat(1 + 12), Double(8), Float(4), Int(10), f32(8), i32(12)
        if node.func.id in {"CGFloat", "Double", "Float", "Int", "Int32", "CGSize", "i32", "f32", "f64", "Number"}:
            if len(node.args) == 1:
                return _eval_numeric_ast(node.args[0])
    return None


def try_fold_numeric_expr(expr: str, local_constants: Optional[Dict[str, float]] = None) -> Optional[float]:
    """Deterministically evaluate a numeric expression including casts, units (.dp/.sp/.pt/px), and local constants."""
    cleaned = expr.strip()
    if not cleaned:
        return None
    # Strip Kotlin/Swift/CSS unit suffixes on numbers: 12.dp -> 12, 8.sp -> 8, 12px -> 12
    cleaned = re.sub(r"\b(\d+(?:\.\d+)?)\s*\.(?:dp|sp|pt)\b", r"\1", cleaned)
    cleaned = re.sub(r"\b(\d+(?:\.\d+)?)\s*(?:px|dp|sp|pt|rem|em|vp|fp)\b", r"\1", cleaned)
    # Strip Rust numeric type suffixes: 12_i32 -> 12, 8.0f32 -> 8.0
    cleaned = re.sub(r"\b(\d+(?:\.\d+)?)_?(?:i32|i64|u32|u64|usize|isize|f32|f64)\b", r"\1", cleaned)

    # Substitute known local constants (identifier match)
    if local_constants:
        for name, val in sorted(local_constants.items(), key=lambda kv: -len(kv[0])):
            cleaned = re.sub(rf"\b{re.escape(name)}\b", str(val), cleaned)

    try:
        tree = ast.parse(cleaned, mode="eval")
    except SyntaxError:
        return None
    return _eval_numeric_ast(tree.body)


def has_token_arithmetic(expr: str, token_prefixes: Sequence[str]) -> bool:
    """Detect arithmetic applied to design-system tokens (e.g. `DS.Space.md + 4`, `DSTokens.spaceMd * 2`)."""
    has_token = any(p in expr for p in token_prefixes)
    if not has_token:
        return False
    # Look for +, -, *, / combined with a numeric literal or another operand
    return bool(re.search(r"[+\-*/]\s*(?:CGFloat|Double|Float|Int)?\s*\(?\s*\d", expr) or
                re.search(r"\d(?:\.\d+)?(?:\.(?:dp|sp)|px|dp|sp)?\s*[+\-*/]", expr))


_CONTINUATION_TAIL_RE = re.compile(r"(?:\?\?|\|\||[?:=(,{])\s*$")


def _extract_local_expression_clause(raw_line: str, col_start: int, lit_len: int) -> Tuple[str, int]:
    """Extract the immediate expression/prop clause containing the literal at `col_start` (stopping at `;`, `,`, or JSX prop boundaries)."""
    stmt_start = raw_line.rfind(";", 0, col_start) + 1
    # Fast path for quoted JSX attribute value like `owner="Unassigned"`
    before_lit = raw_line[:col_start]
    m_jsx_str = re.search(r"(?:^|\s)([A-Za-z_][A-Za-z0-9_-]*)\s*=\s*$", before_lit)
    if m_jsx_str:
        return raw_line[m_jsx_str.start(1) : col_start + lit_len], stmt_start

    # Walk backward from col_start respecting balanced (), {}, [] to find enclosing clause boundary
    depth_p = depth_b = depth_k = 0
    clause_start = 0
    i = col_start - 1
    while i >= 0:
        ch = raw_line[i]
        if ch == ")":
            depth_p += 1
        elif ch == "(":
            if depth_p > 0:
                depth_p -= 1
            else:
                # Only stop at a call `callee(...)`; keep walking past grouping `(` (e.g. `shortcut={(key ?? "Unassigned")}`)
                j = i - 1
                while j >= 0 and raw_line[j].isspace():
                    j -= 1
                if j >= 0 and (raw_line[j].isalnum() or raw_line[j] in "_."):
                    while j >= 0 and (raw_line[j].isalnum() or raw_line[j] in "_."):
                        j -= 1
                    clause_start = j + 1
                    break
        elif ch == "}":
            depth_b += 1
        elif ch == "{":
            if depth_b > 0:
                depth_b -= 1
            else:
                # Include JSX prop name right before '={' (e.g. `shortcut={key ?? "Unassigned"}`)
                prefix = raw_line[:i].rstrip()
                m_prop = re.search(r"([A-Za-z_][A-Za-z0-9_-]*)\s*=$", prefix)
                clause_start = m_prop.start(1) if m_prop else i + 1
                break
        elif ch == "]":
            depth_k += 1
        elif ch == "[":
            if depth_k > 0:
                depth_k -= 1
            else:
                clause_start = i + 1
                break
        elif depth_p == 0 and depth_b == 0 and depth_k == 0 and ch in (";", ","):
            clause_start = i + 1
            break
        i -= 1

    clause_end = raw_line.find(";", col_start + lit_len)
    if clause_end == -1:
        clause_end = len(raw_line)
    d_p = d_b = 0
    for k in range(col_start + lit_len, clause_end):
        c = raw_line[k]
        if c == "(":
            d_p += 1
        elif c == ")":
            if d_p == 0:
                clause_end = k
                break
            d_p -= 1
        elif c == "{":
            d_b += 1
        elif c == "}":
            if d_b == 0:
                clause_end = k
                break
            d_b -= 1
        elif c == "," and d_p == 0 and d_b == 0:
            clause_end = k
            break
    return raw_line[clause_start:clause_end], stmt_start


def _trailing_continuation_clause(prev_line: str) -> str:
    """Extract only the trailing expression/prop clause of a continuation line (e.g. `owner={owner ??` from `<Row shortcut={k} owner={owner ??`)."""
    s = prev_line.rstrip()
    clause, _ = _extract_local_expression_clause(s, len(s), 0)
    return clause


def is_hotkey_unassigned_context(
    lines: Sequence[str],
    line_no: int,
    lit: str,
    *,
    col_start: Optional[int] = None,
) -> bool:
    """Return True when an 'Unassigned' literal is clearly a keyboard-shortcut / hotkey empty-state label."""
    if not re.search(r"\bUnassigned\b", lit):
        return False
    if re.search(r"\b(?:Lorem\s+ipsum|Placeholder)\b", lit, re.IGNORECASE):
        return False
    idx = line_no - 1
    if not (0 <= idx < len(lines)):
        return False
    # 1. Local expression/prop clause on the same line (so sibling props/statements never leak)
    raw_line = lines[idx]
    stmt_start = 0
    if col_start is not None and 0 <= col_start <= len(raw_line):
        local_clause, stmt_start = _extract_local_expression_clause(raw_line, col_start, len(lit))
    else:
        local_clause = raw_line
    same_line = _SWIFTUI_KEYBOARD_SHORTCUT_MODIFIER_RE.sub("", local_clause)
    if HOTKEY_CONTEXT_RE.search(same_line):
        return True
    # 2. Immediately preceding continuation line (only the trailing clause for the first statement on this line)
    if stmt_start == 0 and idx > 0 and _CONTINUATION_TAIL_RE.search(lines[idx - 1].rstrip()):
        prev_clean = _SWIFTUI_KEYBOARD_SHORTCUT_MODIFIER_RE.sub("", _trailing_continuation_clause(lines[idx - 1]))
        if HOTKEY_CONTEXT_RE.search(prev_clean):
            return True
    # 3. Enclosing block header up to 4 lines above:
    #    - Skip if the literal is a continuation of a non-hotkey expression on the previous line (e.g. `owner={owner ??\n"Unassigned"}`).
    #    - Skip if the local clause is a JSX prop/element binding with an unrelated field (e.g. `owner={owner ?? "Unassigned"}`).
    #    - Allow `return "Unassigned"` and `return key ?? "Unassigned"` inside hotkey-named functions/properties.
    if stmt_start == 0 and idx > 0 and _CONTINUATION_TAIL_RE.search(lines[idx - 1].rstrip()):
        return False
    if "=" in local_clause or "<" in local_clause:
        return False
    if re.search(r"\b(?:owner|user|assignee|author|member|agent|person)\b", local_clause, re.IGNORECASE):
        return False
    brace_balance = 0
    for i in range(idx - 1, max(-1, idx - 5), -1):
        ln = lines[i]
        if not ln.strip():
            break
        cleaned = _SWIFTUI_KEYBOARD_SHORTCUT_MODIFIER_RE.sub("", ln)
        opens = cleaned.count("{")
        closes = cleaned.count("}")
        brace_balance += opens - closes
        if opens > closes and brace_balance > 0:
            header_part = cleaned[: cleaned.rfind("{")]
            # For JSX prop expressions like `<Row shortcut={key} owner={`, inspect only the prop right before `{`.
            m_jsx_prop = re.search(r"<\s*[A-Za-z_][^>]*\s+([A-Za-z_][A-Za-z0-9_-]*)\s*=\s*$", header_part)
            if m_jsx_prop:
                header_part = m_jsx_prop.group(1)
            if HOTKEY_CONTEXT_RE.search(header_part):
                return True
    return False


def find_placeholders(code: str) -> List[Tuple[int, str]]:
    """Find forbidden placeholder strings inside string literals, excluding sanitizer checks & hotkey labels."""
    hits: List[Tuple[int, str]] = []
    lines = code.splitlines()
    for m in re.finditer(r'(["\'])(?:\\.|(?!\1).)*\1', code):
        lit = m.group(0)
        if not any(pat.search(lit) for pat in PLACEHOLDER_PATTERNS):
            continue
        # Extract same-line context around the literal to skip explicit equality/sanitization checks
        line_start = code.rfind("\n", 0, m.start()) + 1
        line_end = code.find("\n", m.end())
        if line_end == -1:
            line_end = len(code)
        before = code[line_start : m.start()]
        after = code[m.end() : line_end]
        if SANITIZER_CALL_BEFORE_RE.search(before) or SANITIZER_AFTER_RE.search(after):
            continue
        line_no = line_at_offset(code, m.start())
        col_start = m.start() - line_start
        if is_hotkey_unassigned_context(lines, line_no, lit, col_start=col_start):
            continue
        hits.append((line_no, lit))
    return hits


def extract_brace_block(code: str, start_idx: int) -> Tuple[str, int]:
    """Given the index of '{', return (inner_text, closing_brace_index)."""
    n = len(code)
    depth = 1
    i = start_idx + 1
    in_str: Optional[str] = None
    while i < n and depth > 0:
        c = code[i]
        if in_str:
            if c == "\\" and i + 1 < n:
                i += 2
                continue
            if c == in_str:
                in_str = None
        else:
            if c in ('"', "'", "`"):
                in_str = c
            elif c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
        i += 1
    return code[start_idx + 1 : i - 1], i - 1
