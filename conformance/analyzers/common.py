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
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Set, Tuple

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
})

TEST_FILE_SUFFIXES = (
    "tests.cs",
    "test.cs",
    "tests.swift",
    "test.swift",
    "_test.rs",
    "_tests.rs",
    "tests.kt",
    "test.kt",
    ".test.ts",
    ".test.tsx",
    ".spec.ts",
    ".spec.tsx",
)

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


def is_test_file(path: Path) -> bool:
    """Return True if path belongs to a unit/integration test project or test file."""
    for part in path.parts[:-1]:
        low = part.lower()
        if low in TEST_DIR_NAMES or low.endswith((".tests", ".test")):
            return True
    name_lower = path.name.lower()
    return name_lower.endswith(TEST_FILE_SUFFIXES)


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


def find_placeholders(code: str) -> List[Tuple[int, str]]:
    """Find forbidden placeholder strings inside string literals, excluding sanitizer/equality checks."""
    hits: List[Tuple[int, str]] = []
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
        hits.append((line_at_offset(code, m.start()), lit))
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
