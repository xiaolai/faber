"""Kotlin / Android Jetpack Compose structural conformance analyzer."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Dict, List, Sequence, Set

from ..core_adapter import evaluate
from ..rules import Finding, make_finding
from .common import (
    comment_only_lines,
    generated_source,
    LAUNDERING_CONTAINER_RE,
    extract_balanced_calls,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    is_test_file,
    merge_token_prefixes,
    mobile_dimension,
    is_token_definition_file,
    line_at_offset,
    split_top_level_args,
    strip_c_comments,
    try_fold_numeric_expr,
)

KT_TOKEN_PREFIXES = ("DSTokens.", "DS.", "FaberTokens.", "R.dimen.")

KT_LAYOUT_CALLEES: Set[str] = {
    ".padding",
    ".size",
    ".width",
    ".height",
    ".requiredSize",
    ".spacedBy",
    "RoundedCornerShape",
    "Spacer",
    ".offset",
}

def _match_balanced_parens(code: str, open_idx: int) -> int:
    """Return closing `)` index for `code[open_idx] == '('`, or -1 if unbalanced."""
    if open_idx < 0 or open_idx >= len(code) or code[open_idx] != "(":
        return -1
    depth = 1
    i = open_idx + 1
    n = len(code)
    in_str: str | None = None
    while i < n and depth > 0:
        ch = code[i]
        if in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_str:
                in_str = None
        else:
            if ch in ('"', "'"):
                in_str = ch
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
        i += 1
    return i - 1 if depth == 0 else -1


def _split_named_arg(arg: str) -> tuple[str | None, str]:
    """Split Kotlin named arg `name = expr` while ignoring `==`, `!=`, `<=`, `>=`."""
    depth_p = depth_b = depth_k = 0
    in_str: str | None = None
    i = 0
    n = len(arg)
    while i < n:
        ch = arg[i]
        if in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_str:
                in_str = None
        else:
            if ch in ('"', "'"):
                in_str = ch
            elif ch == "(":
                depth_p += 1
            elif ch == ")":
                depth_p = max(0, depth_p - 1)
            elif ch == "{":
                depth_b += 1
            elif ch == "}":
                depth_b = max(0, depth_b - 1)
            elif ch == "[":
                depth_k += 1
            elif ch == "]":
                depth_k = max(0, depth_k - 1)
            elif ch == "=" and depth_p == 0 and depth_b == 0 and depth_k == 0:
                prev_ch = arg[i - 1] if i > 0 else ""
                next_ch = arg[i + 1] if i + 1 < n else ""
                if prev_ch not in ("=", "!", "<", ">") and next_ch != "=":
                    lhs = arg[:i].strip()
                    if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", lhs):
                        return lhs, arg[i + 1 :].strip()
                    break
        i += 1
    return None, arg.strip()


_KT_NAMED_COLOR_RE = re.compile(
    r"\bColor\s*\(\s*0x[0-9a-fA-F]{6,8}[lLuU]?\s*\)"
    r"|\bColor\.(?!Transparent\b|TRANSPARENT\b|Unspecified\b|Companion\b)[A-Z][A-Za-z]+\b"
)
_KT_FONT_SIZE_SP_RE = re.compile(r"\bfontSize\s*=\s*(\d+(?:\.\d+)?)\s*\.sp\b")
_KT_DIALOG_CALL_RE = re.compile(r"\b[A-Za-z0-9_]*Dialog\s*\(")
_KT_PREVIEW_ANNOT_RE = re.compile(r"@Preview(?:\s*\([^)]*\))?")


def _is_inside_kotlin_dialog(code: str, pos: int) -> bool:
    """Return True if `pos` sits inside an enclosing Compose `*Dialog(...)` call or trailing/named lambda."""
    stack: List[bool] = []
    i = 0
    n = pos
    in_str: str | None = None
    while i < n:
        ch = code[i]
        if in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_str:
                in_str = None
            i += 1
            continue
        if ch in ('"', "'"):
            in_str = ch
            i += 1
            continue
        if ch == "(":
            # Look backwards for callee identifier
            j = i - 1
            while j >= 0 and code[j].isspace():
                j -= 1
            k = j
            while k >= 0 and (code[k].isalnum() or code[k] == "_"):
                k -= 1
            callee = code[k + 1 : j + 1]
            stack.append(bool(callee.endswith("Dialog") and len(callee) >= len("Dialog")))
        elif ch == ")":
            if stack:
                stack.pop()
        elif ch == "{":
            # Inherit dialog scope for trailing/named lambdas like `AlertDialog(text = { ... })`
            j = i - 1
            while j >= 0 and code[j].isspace():
                j -= 1
            if j >= 0 and code[j] == ")":
                # Check if preceding `)` closed a `*Dialog(...)` call
                depth = 1
                m = j - 1
                while m >= 0 and depth > 0:
                    if code[m] == ")":
                        depth += 1
                    elif code[m] == "(":
                        depth -= 1
                    m -= 1
                p_end = m
                while p_end >= 0 and code[p_end].isspace():
                    p_end -= 1
                p_start = p_end
                while p_start >= 0 and (code[p_start].isalnum() or code[p_start] == "_"):
                    p_start -= 1
                callee = code[p_start + 1 : p_end + 1]
                stack.append(bool(callee.endswith("Dialog") and len(callee) >= len("Dialog")))
            else:
                stack.append(False)
        elif ch == "}":
            if stack:
                stack.pop()
        i += 1
    return any(stack)


def _mask_kotlin_preview_functions(code: str) -> str:
    """Replace @Preview-annotated function bodies with spaces (preserving newlines) for placeholder scanning."""
    out = list(code)
    n = len(code)
    for m in _KT_PREVIEW_ANNOT_RE.finditer(code):
        fn_m = re.search(r"\bfun\s+[A-Za-z_][A-Za-z0-9_]*\s*\(", code[m.end() :])
        if not fn_m:
            continue
        fn_abs = m.end() + fn_m.start()
        between = code[m.end() : fn_abs]
        # Only bridge annotations/modifiers between @Preview and fun
        if re.search(r"[;{}]", between):
            continue
        open_p = m.end() + fn_m.end() - 1
        close_p = _match_balanced_parens(code, open_p)
        if close_p == -1:
            continue
        j = close_p + 1
        while j < n and code[j].isspace():
            j += 1
        if j < n and code[j] == ":":
            while j < n and code[j] not in "{=":
                j += 1
        if j < n and code[j] == "{":
            _body, end_b = extract_brace_block(code, j)
            for idx in range(j, min(n, end_b + 1)):
                if out[idx] != "\n":
                    out[idx] = " "
        elif j < n and code[j] == "=":
            k = j + 1
            dp = db = dk = 0
            while k < n:
                ch = code[k]
                if ch == "(":
                    dp += 1
                elif ch == ")":
                    dp = max(0, dp - 1)
                elif ch == "{":
                    db += 1
                elif ch == "}":
                    if db > 0:
                        db -= 1
                        if db == 0 and dp == 0:
                            k += 1
                            break
                    else:
                        break
                elif ch == "[":
                    dk += 1
                elif ch == "]":
                    dk = max(0, dk - 1)
                elif dp == 0 and db == 0 and dk == 0 and ch == "\n":
                    rest = code[k + 1 :].lstrip()
                    if not rest or rest.startswith(("@", "fun ", "private ", "internal ", "public ", "class ", "object ", "val ", "var ")):
                        break
                k += 1
            for idx in range(j + 1, min(n, k)):
                if out[idx] != "\n":
                    out[idx] = " "
    return "".join(out)


def _extract_kt_constants(code: str) -> Dict[str, float]:
    consts: Dict[str, float] = {}
    decl_re = re.compile(
        r"\b(?:private\s+|const\s+)*(?:val|var)\s+([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*[A-Za-z0-9_.<>?]+)?\s*=\s*([^\n;]+)"
    )
    matches = list(decl_re.finditer(code))
    for _ in range(3):
        for m in matches:
            val = try_fold_numeric_expr(m.group(2).strip(), consts)
            if val is not None:
                consts[m.group(1)] = val
    return consts


def analyze_kotlin(
    path: Path,
    source: str,
    *,
    extra_token_prefixes: Sequence[str] = (),
) -> List[Finding]:
    """Analyze Kotlin / Compose source for Tier 1 scar rules."""
    findings: List[Finding] = []
    file_str = str(path)
    token_prefixes = merge_token_prefixes(KT_TOKEN_PREFIXES, extra_token_prefixes)

    if generated_source("kotlin", path):
        return findings

    raw_lines = comment_only_lines(source, ext=path.suffix or ".kt")
    code = strip_c_comments(source, nested_block=False)
    local_consts = _extract_kt_constants(code)

    # TOK-001: Laundering object/class
    for m in re.finditer(r"\b(?:object|class)\s+([A-Za-z_][A-Za-z0-9_]*)\s*\{", code):
        name = m.group(1)
        body, _ = extract_brace_block(code, m.end() - 1)
        raw = re.search(r"\bval\s+\w+\s*=\s*\d+(?:\.\d+)?(?:\.(?:dp|sp))?", body)
        is_declared = any(
            p.strip().rstrip(".").split(".")[0] == name for p in extra_token_prefixes if isinstance(p, str) and p.strip()
        )
        if not is_declared and evaluate("mobile-container", name, bool(LAUNDERING_CONTAINER_RE.search(name)), bool(raw)):
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Local metrics laundering object '{name}' defines raw numeric layout constants.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # TOK-001: Layout modifiers & token arithmetic
    for call in extract_balanced_calls(code, KT_LAYOUT_CALLEES):
        for arg in split_top_level_args(call.args_text):
            label, val_expr = _split_named_arg(arg)

            action, folded = mobile_dimension("kotlin", label, val_expr, token_prefixes, local_consts)
            if action == 1:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Token arithmetic '{val_expr}' in {call.callee}(...) is forbidden; define an explicit token.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
                    )
                )
                continue

            if action == 2:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Laundered metric reference '{val_expr}' in {call.callee}(...) is forbidden.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
                    )
                )
                continue

            if action == 3:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw/folded numeric literal '{val_expr}' (={folded:g}) in {call.callee}(...) violates zero-magic-number policy.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
                    )
                )

    # TOK-001: Raw fontSize = <n>.sp outside MaterialTheme.typography / token definitions
    if not is_token_definition_file(path, source):
        for m in _KT_FONT_SIZE_SP_RE.finditer(code):
            line_no = line_at_offset(code, m.start())
            if has_allow_comment(raw_lines, line_no, "TOK-001", aliases=("android.layout.tokens", "raw-unit")):
                continue
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Raw fontSize literal '{m.group(0)}' bypasses MaterialTheme.typography / DSTokens.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # TOK-002: Raw hex Color(0xFF...) or named Color.* literals (excluding Transparent/TRANSPARENT/Unspecified)
    if not is_token_definition_file(path, source):
        for m in _KT_NAMED_COLOR_RE.finditer(code):
            line_start = code.rfind("\n", 0, m.start()) + 1
            before = code[line_start : m.start()]
            prop_m = re.search(
                r"\b(color|contentColor|textColor|tint|iconTint|borderColor|strokeColor|foreground\w*)\s*=\s*$",
                before,
                re.IGNORECASE,
            )
            prop_note = f" (in property '{prop_m.group(1)}')" if prop_m else ""
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw color literal '{m.group(0)}'{prop_note} forbidden; use DSTokens color tokens.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # TOK-003: Stray HorizontalDivider / Divider (exempt Material 3 dialog containers)
    for m in re.finditer(r"\b(?:HorizontalDivider|VerticalDivider|Divider)\s*\(", code):
        line_no = line_at_offset(code, m.start())
        if _is_inside_kotlin_dialog(code, m.start()):
            continue
        if evaluate("detector", True, has_allow_comment(raw_lines, line_no, "semantic-separator"), False, False):
            findings.append(
                make_finding(
                    "TOK-003",
                    f"Stray divider '{m.group(0)}' forbidden without '// faber-allow: semantic-separator'.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # android.shell.native: AndroidView wrapping WebView without explicit waiver
    for m in re.finditer(r"\bAndroidView\s*\(", code):
        close_p = _match_balanced_parens(code, m.end() - 1)
        if close_p == -1:
            continue
        call_span = code[m.start() : close_p + 1]
        j = close_p + 1
        while j < len(code) and code[j].isspace():
            j += 1
        if j < len(code) and code[j] == "{":
            lam_body, _ = extract_brace_block(code, j)
            call_span = f"{call_span} {{{lam_body}}}"
        if not re.search(r"\bWebView\b", call_span):
            continue
        line_no = line_at_offset(code, m.start())
        if has_allow_comment(raw_lines, line_no, "sidecar-webview", aliases=("android.shell.native",)):
            continue
        findings.append(
            make_finding(
                "android.shell.native",
                "AndroidView embeds WebView inside a Compose screen without '// faber-allow: sidecar-webview'.",
                path=file_str,
                line=line_no,
                snippet=call_span.splitlines()[0][:100],
            )
        )

    # TOK-004: IconButton with Icon(..., contentDescription = null) (balanced paren extraction)
    for m in re.finditer(r"\bIconButton\s*\(", code):
        close_p = _match_balanced_parens(code, m.end() - 1)
        if close_p == -1:
            continue
        j = close_p + 1
        while j < len(code) and code[j].isspace():
            j += 1
        if j < len(code) and code[j] == "{":
            body, _ = extract_brace_block(code, j)
        else:
            body = code[m.end() : close_p]
        if re.search(r"contentDescription\s*=\s*null\b", body):
            findings.append(
                make_finding(
                    "TOK-004",
                    "IconButton has Icon with contentDescription = null; provide accessible description.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # XPL-002: Android bottom dock / IME composable missing imePadding() / navigationBarsPadding()
    # (handles both block-bodied `{ ... }` and expression-bodied `= Row(Modifier.imePadding()) { ... }`).
    for m in re.finditer(r"@Composable\s+fun\s+([A-Za-z_][A-Za-z0-9_]*(?:Dock|Composer|InputBar|ImeRoot|BottomBar)[A-Za-z0-9_]*)\s*\(", code):
        close_p = _match_balanced_parens(code, m.end() - 1)
        if close_p == -1:
            continue
        tail_idx = close_p + 1
        n = len(code)
        body = ""
        # Skip optional whitespace and return type before `{` or `=`
        while tail_idx < n and code[tail_idx].isspace():
            tail_idx += 1
        if tail_idx < n and code[tail_idx] == ":":
            while tail_idx < n and code[tail_idx] not in "{=":
                tail_idx += 1
        if tail_idx < n and code[tail_idx] == "{":
            body, _ = extract_brace_block(code, tail_idx)
        elif tail_idx < n and code[tail_idx] == "=":
            expr_start = tail_idx + 1
            j = expr_start
            depth_p = depth_b = depth_k = 0
            while j < n:
                ch = code[j]
                if ch == "(":
                    depth_p += 1
                elif ch == ")":
                    depth_p = max(0, depth_p - 1)
                elif ch == "{":
                    depth_b += 1
                elif ch == "}":
                    if depth_b > 0:
                        depth_b -= 1
                        if depth_b == 0 and depth_p == 0:
                            j += 1
                            break
                    else:
                        break
                elif ch == "[":
                    depth_k += 1
                elif ch == "]":
                    depth_k = max(0, depth_k - 1)
                elif depth_p == 0 and depth_b == 0 and depth_k == 0 and ch == "\n":
                    rest = code[j + 1 :].lstrip()
                    if not rest or rest.startswith(("@", "fun ", "private ", "internal ", "public ", "class ", "object ", "val ", "var ")):
                        break
                j += 1
            body = code[expr_start:j]
        else:
            continue
        if evaluate("mobile-insets", "imePadding(" in body, "navigationBarsPadding(" in body, "windowInsetsPadding(" in body):
            findings.append(
                make_finding(
                    "XPL-002",
                    f"Android composable '{m.group(1)}' omits imePadding()/navigationBarsPadding() safe-area insets.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # STA-001: onKeyEvent / onPreviewKeyEvent missing composing guard
    for m in re.finditer(r"\.(?:onKeyEvent|onPreviewKeyEvent)\s*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        has_composing = bool(re.search(r"\b(?:isComposing|Composing)\b", body))
        if evaluate("mobile-guard", "Key.Enter" in body, has_composing, has_composing):
            findings.append(
                make_finding(
                    "STA-001",
                    "Compose key handler intercepts Key.Enter without checking IME composing state.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # OPT-003: Placeholders (skip unit test files and @Preview functions)
    if not is_test_file(path):
        for line_no, lit in find_placeholders(_mask_kotlin_preview_functions(code)):
            findings.append(
                make_finding(
                    "OPT-003",
                    f"Forbidden placeholder string {lit} found in Kotlin UI.",
                    path=file_str,
                    line=line_no,
                    snippet=lit,
                )
            )

    return findings
