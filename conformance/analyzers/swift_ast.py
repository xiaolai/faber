"""Swift AST / structural conformance analyzer (macOS & iOS SwiftUI).

Uses real `tree-sitter` (`tree_sitter_swift`) AST traversal when available, falling back
cleanly to the hardened stdlib structural parser when tree-sitter wheels are absent,
recording `"parser_backend": "tree-sitter" | "fallback"` in output metadata.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set, Tuple

from ..core_adapter import evaluate
from ..rules import Finding, make_finding
from .common import (
    comment_only_lines,
    generated_source,
    LAUNDERING_CONTAINER_RE,
    CallExpr,
    extract_balanced_calls,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    has_token_arithmetic,
    is_hotkey_unassigned_context,
    is_non_color_hex_literal,
    is_test_file,
    is_token_definition_file,
    line_at_offset,
    merge_token_prefixes,
    has_placeholder_copy,
    SANITIZER_AFTER_RE,
    SANITIZER_CALL_BEFORE_RE,
    split_top_level_args,
    strip_c_comments,
    try_fold_numeric_expr,
)
from .ts_backend import (
    extract_calls_from_tree,
    extract_string_literals_from_tree,
    get_backend_name,
    iter_nodes,
    node_lines,
    node_text,
    parse_source,
    strip_comments_from_tree,
)

SWIFT_TOKEN_PREFIXES = ("DS.", "DSTokens.", "FaberTokens.", "Tokens.")

_MACOS_PATH_DIRS = frozenset({"macos", "mac", "appkit"})
_IOS_PATH_DIRS = frozenset({"ios", "uikit", "iphone", "ipad"})
_MACOS_TOKEN_RE = re.compile(
    r"(?<![A-Za-z])(?:macOS|MacOS|macos|mac_os)(?![a-z])|(?:^|[^A-Za-z]|[a-z])Mac(?!Address(?=$|[^a-z]))(?=$|[^a-z])"
)
_IOS_TOKEN_RE = re.compile(r"(?<![A-Za-z])ios(?![a-z])|(?:^|[^A-Za-z]|[a-z])(?:iOS|IOS)(?=$|[^a-z])")


def _eval_swift_if_cond_for_os(cond: str, target_os: str) -> Optional[bool]:
    """Return True if a Swift `#if <cond>` expression is satisfiable on `target_os` ('macOS' or 'iOS') for some assignment of build flags."""
    def _repl_os(m: re.Match[str]) -> str:
        return "True" if m.group(1) == target_os else "False"

    expr = re.sub(r"\bos\(\s*([A-Za-z0-9_]+)\s*\)", _repl_os, cond)
    # Replace other Swift compile-time predicates with unique synthetic boolean variable names
    fn_idx = 0
    def _repl_fn(_m: re.Match[str]) -> str:
        nonlocal fn_idx
        fn_idx += 1
        return f"__faber_pred_{fn_idx}"

    expr = re.sub(r"\b(?:canImport|arch|targetEnvironment|swift|compiler)\s*\([^)]*\)", _repl_fn, expr)
    expr = expr.replace("&&", " and ").replace("||", " or ")
    expr = re.sub(r"!(?!=)", " not ", expr)
    try:
        import ast as _ast

        tree = _ast.parse(expr.strip(), mode="eval")
        unknown_vars: List[str] = []
        for node in _ast.walk(tree.body):
            if isinstance(node, _ast.Name) and node.id not in unknown_vars:
                unknown_vars.append(node.id)
        if len(unknown_vars) > 8:
            return True

        def _eval(node: _ast.AST, env: Dict[str, bool]) -> bool:
            if isinstance(node, _ast.Constant) and isinstance(node.value, bool):
                return node.value
            if isinstance(node, _ast.Name):
                return env[node.id]
            if isinstance(node, _ast.UnaryOp) and isinstance(node.op, _ast.Not):
                return not _eval(node.operand, env)
            if isinstance(node, _ast.BoolOp) and isinstance(node.op, _ast.And):
                return all(_eval(v, env) for v in node.values)
            if isinstance(node, _ast.BoolOp) and isinstance(node.op, _ast.Or):
                return any(_eval(v, env) for v in node.values)
            raise ValueError("unsupported")

        for mask in range(1 << len(unknown_vars)):
            env = {name: bool((mask >> bit) & 1) for bit, name in enumerate(unknown_vars)}
            if _eval(tree.body, env):
                return True
        return False
    except Exception:
        return None


def _top_level_os_guard(source: str) -> Optional[str]:
    """Return 'macos', 'ios', or 'both' if the entire non-import file body is guarded by `#if os(...)`."""
    stripped = strip_c_comments(source, nested_block=True)
    lines = [ln.strip() for ln in stripped.splitlines() if ln.strip()]
    start_idx = 0
    while start_idx < len(lines) and re.match(r"^(?:@\w+\s+)*import\s+", lines[start_idx]):
        start_idx += 1
    body_lines = lines[start_idx:]
    if len(body_lines) < 2:
        return None
    first = body_lines[0]
    m_if = re.match(r"^#\s*if\s+(.+)$", first)
    if not m_if or not re.match(r"^#\s*endif\b", body_lines[-1]):
        return None
    has_top_branch = False
    depth = 0
    for idx, ln in enumerate(body_lines):
        if re.match(r"^#\s*if\b", ln):
            depth += 1
        elif re.match(r"^#\s*(?:else|elseif)\b", ln):
            if depth == 1:
                has_top_branch = True
        elif re.match(r"^#\s*endif\b", ln):
            depth -= 1
            if depth == 0 and idx != len(body_lines) - 1:
                return None
    if depth != 0:
        return None
    cond = m_if.group(1)
    if not re.search(r"\bos\(\s*(?:macOS|iOS)\s*\)", cond):
        return None
    if has_top_branch:
        return "both"
    can_mac = _eval_swift_if_cond_for_os(cond, "macOS")
    can_ios = _eval_swift_if_cond_for_os(cond, "iOS")
    if can_mac is True and can_ios is False:
        return "macos"
    if can_ios is True and can_mac is False:
        return "ios"
    if can_mac is True and can_ios is True:
        return "both"
    return None


def is_swift_file_for_platform(
    path: Path,
    source: str,
    platform: str,
    *,
    root: Optional[Path] = None,
) -> bool:
    """Return False when a Swift file clearly targets the opposite Apple platform (macOS vs iOS)."""
    plat = platform.lower()
    guard = _top_level_os_guard(source)
    if root is not None:
        try:
            rel_parts = path.resolve().relative_to(root.resolve()).parts
        except ValueError:
            rel_parts = path.parts
    else:
        rel_parts = path.parts

    dir_parts = rel_parts[:-1]
    stem = path.stem

    has_macos_path = any(
        part.lower() in _MACOS_PATH_DIRS or bool(_MACOS_TOKEN_RE.search(part))
        for part in dir_parts
    ) or bool(_MACOS_TOKEN_RE.search(stem))
    has_ios_path = any(
        part.lower() in _IOS_PATH_DIRS or bool(_IOS_TOKEN_RE.search(part))
        for part in dir_parts
    ) or bool(_IOS_TOKEN_RE.search(stem))

    branch = False
    if has_macos_path != has_ios_path and plat in ("ios", "macos"):
        target = "iOS" if plat == "ios" else "macOS"
        branch = bool(re.search(rf"^\s*#\s*(?:if|elseif)\b[^\n]*\bos\(\s*{target}\s*\)",
                                strip_c_comments(source, nested_block=True), re.MULTILINE))
    return evaluate("swift-source", plat == "macos", plat == "ios", guard is not None,
                    guard in ("both", plat), has_macos_path, has_ios_path, branch)


SWIFT_LAYOUT_CALLEES: Set[str] = {
    ".padding",
    ".frame",
    ".cornerRadius",
    ".offset",
    ".position",
    "VStack",
    "HStack",
    "LazyVStack",
    "LazyHStack",
    "RoundedRectangle",
    "UnevenRoundedRectangle",
    "ConcentricRectangle",
    "Grid",
    "EdgeInsets",
    ".font",
    ".lineSpacing",
}

SWIFT_NUMERIC_ARG_LABELS = {
    "width",
    "height",
    "minWidth",
    "idealWidth",
    "maxWidth",
    "minHeight",
    "idealHeight",
    "maxHeight",
    "spacing",
    "cornerRadius",
    "topLeadingRadius",
    "topTrailingRadius",
    "bottomLeadingRadius",
    "bottomTrailingRadius",
    "size",
    "top",
    "leading",
    "bottom",
    "trailing",
    "x",
    "y",
    "horizontalSpacing",
    "verticalSpacing",
}

CHROME_NATIVE_ALLOW_ALIASES = ("appkit-bridge", "macos.chrome.native", "SDK-001")

APPKIT_WINDOW_CHROME_RE = re.compile(
    r"\btitlebarAppearsTransparent\s*=(?!=)\s*(?!false\b)\S+"
    r"|\.styleMask\.(?:insert|formUnion)\s*\((?:(?!\b(?:subtracting|remove)\b)[^)])*\.fullSizeContentView\b"
    r"|\.styleMask\.(?:remove|subtract)\s*\([^)]*\.titled\b"
    r"|\bstyleMask\s*(?:=(?!=)|\|=)\s*(?:\[[^\]]*\.fullSizeContentView\b|(?:(?!\b(?:subtracting|remove)\b)[^\n;{}])*\.fullSizeContentView\b)"
    r"|\bstyleMask\s*=(?!=)\s*(?:\[[^\]]*\.borderless\b|(?:(?!\b(?:subtracting|remove)\b)[^\n;{}])*\.borderless\b)"
    r"|\bstandardWindowButton\s*\([^)]*\)\s*[?!]?\.\s*(?:isHidden\s*=\s*true|removeFromSuperview\s*\()"
    r"|\bclass\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:<[^>]+>)?\s*:\s*(?:AppKit\.)?NSWindow\b"
    r"|\b(?:AppKit\.)?NSWindow(?:\.init)?\s*\("
    r"|\b(?:let|var)\s+[A-Za-z_][A-Za-z0-9_]*\s*:\s*(?:AppKit\.)?NSWindow\s*=\s*\.init\s*\("
)

APPKIT_HOSTING_VIEW_RE = re.compile(
    r"\b(?:AppKit\.)?(?:NSHostingView(?:<[^>]+>)?|NSVisualEffectView)(?:\.init)?\s*\("
    r"|\bclass\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:<[^>]+>)?\s*:\s*(?:AppKit\.)?(?:NSHostingView|NSVisualEffectView)\b"
    r"|\b(?:let|var)\s+[A-Za-z_][A-Za-z0-9_]*\s*:\s*(?:AppKit\.)?(?:NSHostingView(?:<[^>]+>)?|NSVisualEffectView)\s*=\s*\.init\s*\("
)

NSPANEL_SUBCLASS_RE = re.compile(
    r"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?:<[^>]+>)?\s*:\s*(?:AppKit\.)?NSPanel\b[^{]*\{"
)
NSPANEL_NON_ACTIVATING_RE = re.compile(
    r"\.nonactivatingPanel\b|\boverride\s+var\s+canBecomeMain\s*:\s*Bool\s*\{\s*(?:return\s+)?false\s*\}"
)
MAIN_WINDOW_TARGET_RE = re.compile(
    r"\b(?:NSWindow|NSWindowController|mainWindow|keyWindow)\b|NSApp\.windows\b|\.\s*window\s*\??\.\s*contentView\b"
)


def _nspanel_call_at_is_nonactivating(text: str, open_idx: int) -> bool:
    """Return True if the `(...)` call starting at `open_idx` contains `.nonactivatingPanel`."""
    n = len(text)
    depth = 1
    j = open_idx + 1
    in_str: Optional[str] = None
    while j < n and depth > 0:
        c = text[j]
        if in_str:
            if c == "\\" and j + 1 < n:
                j += 2
                continue
            if c == in_str:
                in_str = None
        else:
            if c in ('"', "'"):
                in_str = c
            elif c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
        j += 1
    return depth == 0 and ".nonactivatingPanel" in text[open_idx + 1 : j - 1]


def _has_direct_non_activating_nspanel_call(text: str) -> bool:
    """Return True if `text` directly constructs `NSPanel(...)` or `NSPanel.init(...)` with `.nonactivatingPanel`."""
    for m in re.finditer(r"\b(?:AppKit\.)?NSPanel(?:\.init)?\s*\(", text):
        if _nspanel_call_at_is_nonactivating(text, m.end() - 1):
            return True
    return False


_SWIFT_MENU_SCOPE_RE = re.compile(
    r"(?:^|[^A-Za-z0-9_])(?:CommandGroup|CommandMenu|MenuBarExtra|Menu)(?=$|[^A-Za-z0-9_])|\.contextMenu(?=$|[^A-Za-z0-9_])"
)
_SWIFT_COMMANDS_TYPE_RE = re.compile(
    r"\b(?:struct|extension)\s+[A-Za-z_][A-Za-z0-9_]*\s*:[^{]*\bCommands\b"
)
_SWIFT_CASE_DIVIDER_RE = re.compile(r"\bcase\s+\.divider\b")
_SWIFT_ANY_CASE_RE = re.compile(r"(?:^|\n)\s*(?:case\s+|default\s*:)")
_SWIFT_NON_MENU_CONTAINER_RE = re.compile(
    r"(?:^|[^A-Za-z0-9_])(?:VStack|HStack|ZStack|LazyVStack|LazyHStack|List|Form|ScrollView|Grid)(?=$|[^A-Za-z0-9_])"
)
_STYLE_MASK_INSERT_NONACTIVATING_RE = re.compile(
    r"\b([A-Za-z_][A-Za-z0-9_]*)\s*[?!]?\.\s*styleMask\.(?:insert|formUnion)\s*\([^)]*\.nonactivatingPanel\b"
)
_STYLE_MASK_INSERT_TITLED_RE = re.compile(
    r"\b([A-Za-z_][A-Za-z0-9_]*)\s*[?!]?\.\s*styleMask\.(?:insert|formUnion)\s*\([^)]*\.titled\b"
)
_TYPE_DECL_BLOCK_RE = re.compile(
    r"\b(?:class|struct|enum|actor|extension)\s+([A-Za-z_][A-Za-z0-9_]*)\b[^{]*\{"
)
_METHOD_BLOCK_RE = re.compile(r"\b(?:func\s+[A-Za-z_][A-Za-z0-9_]*|init[?!]?)\s*(?:<[^>]*>)?\s*\([^)]*\)[^{]*\{")


def _enclosing_brace_span_pairs(
    code: str,
    pos: int,
    *,
    brace_spans: Optional[List[Tuple[int, int]]] = None,
) -> List[Tuple[int, int]]:
    """Return enclosing `(open_idx, close_idx)` pairs (innermost to outermost) containing `pos`."""
    import bisect

    spans = brace_spans if brace_spans is not None else _build_brace_spans(code)
    if not spans:
        return []
    opens = [s[0] for s in spans]
    idx = bisect.bisect_left(opens, pos) - 1
    matched: List[Tuple[int, int]] = []
    while idx >= 0:
        o, c = spans[idx]
        if o < pos < c:
            matched.append((o, c))
        idx -= 1
    return matched


def _is_in_swiftui_menu_scope(
    code: str,
    pos: int,
    *,
    brace_spans: Optional[List[Tuple[int, int]]] = None,
) -> bool:
    """Return True if `Divider()` at `pos` is enclosed in a SwiftUI menu container or `Commands` / `case .divider:`."""
    pairs = _enclosing_brace_span_pairs(code, pos, brace_spans=brace_spans)
    if pairs:
        inner_open, _ = pairs[0]
        before = code[inner_open + 1 : pos]
        cases = list(_SWIFT_ANY_CASE_RE.finditer(before))
        if cases and _SWIFT_CASE_DIVIDER_RE.search(before[cases[-1].start() :]):
            return True
    for open_idx, _ in pairs:
        hdr_start = open_idx
        while hdr_start > 0 and code[hdr_start - 1] not in "{};":
            hdr_start -= 1
        header = code[hdr_start:open_idx]
        if _TYPE_DECL_HEADER_RE.search(header):
            if _SWIFT_COMMANDS_TYPE_RE.search(header):
                return True
            break
        if _SWIFT_NON_MENU_CONTAINER_RE.search(header):
            return False
        if _SWIFT_MENU_SCOPE_RE.search(header):
            return True
    return False


def _non_activating_nspanel_names(code: str) -> set[str]:
    """Return class names of NSPanel subclasses whose own body marks them non-activating."""
    names: set[str] = set()
    for m in NSPANEL_SUBCLASS_RE.finditer(code):
        sub_name = m.group(1)
        body, _ = extract_brace_block(code, m.end() - 1)
        if NSPANEL_NON_ACTIVATING_RE.search(body):
            names.add(sub_name)
    return names


def _type_scoped_nonactivating_subclasses(code: str, type_body: str) -> set[str]:
    """Return NSPanel subclass names configured as non-activating strictly inside `type_body` without `.titled`."""
    names: set[str] = set()
    nonact_vars = {im.group(1) for im in _STYLE_MASK_INSERT_NONACTIVATING_RE.finditer(type_body)}
    if not nonact_vars:
        return names
    titled_vars = {im.group(1) for im in _STYLE_MASK_INSERT_TITLED_RE.finditer(type_body)}
    for m in NSPANEL_SUBCLASS_RE.finditer(code):
        sub_name = m.group(1)
        typed_vars = {
            vm.group(1)
            for vm in re.finditer(
                rf"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*{re.escape(sub_name)}[?!]?\b|(?::[^=\n]+)?=\s*{re.escape(sub_name)}(?:\.init)?\s*\()",
                type_body,
            )
        }
        if not (typed_vars & nonact_vars) or (typed_vars & titled_vars):
            continue
        has_titled_ctor = False
        for cm in re.finditer(rf"\b{re.escape(sub_name)}(?:\.init)?\s*\(", type_body):
            args, _ = _extract_paren_block(type_body, cm.end() - 1)
            if ".titled" in args:
                has_titled_ctor = True
                break
        if not has_titled_ctor:
            names.add(sub_name)
    return names


def _build_brace_spans(code: str) -> List[Tuple[int, int]]:
    """Build sorted `(open_idx, close_idx)` brace pairs in O(N), skipping Swift string literals."""
    _, close_for_open = _build_delim_maps(code)
    return sorted(
        (open_idx, close_idx)
        for open_idx, close_idx in close_for_open.items()
        if code[open_idx] == "{"
    )


def _enclosing_brace_scopes(
    code: str,
    pos: int,
    *,
    brace_spans: Optional[List[Tuple[int, int]]] = None,
) -> List[str]:
    """Return enclosing declaration+block scopes (innermost to outermost) containing `pos` in O(log N + depth)."""
    scopes: List[str] = []
    for open_idx, close_idx in _enclosing_brace_span_pairs(code, pos, brace_spans=brace_spans):
        hdr_start = open_idx
        while hdr_start > 0 and code[hdr_start - 1] not in "{};":
            hdr_start -= 1
        scopes.append(code[hdr_start : close_idx + 1])
    return scopes


_TYPE_DECL_HEADER_RE = re.compile(r"\b(?:class|struct|enum|actor|extension|protocol)\s+([A-Za-z_][A-Za-z0-9_]*)\b")
_WINDOW_VAR_DECL_RE = re.compile(
    r"\b([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:AppKit\.)?(?:NSWindow|NSWindowController)\b"
)
_WINDOW_CONTENT_ASSIGN_RE = re.compile(
    r"\b(?:mainWindow|keyWindow)\s*\??\.\s*contentView\s*=|NSApp\.windows\b|\.\s*window\s*\??\.\s*contentView\s*="
)


def _is_in_nspanel_overlay_scope(
    code: str,
    pos: int,
    panel_names: set[str],
    *,
    brace_spans: Optional[List[Tuple[int, int]]] = None,
) -> bool:
    """Return True only when the hosting/effect view at `pos` belongs to a non-activating NSPanel overlay (never an NSWindow)."""
    scopes = _enclosing_brace_scopes(code, pos, brace_spans=brace_spans)
    line_start = code.rfind("\n", 0, pos) + 1
    line_end = code.find("\n", pos)
    if line_end == -1:
        line_end = len(code)
    curr_line = code[line_start:line_end]
    if _WINDOW_CONTENT_ASSIGN_RE.search(curr_line):
        return evaluate("swift-panel", True, False, False, False)
    if not scopes:
        return evaluate("swift-panel", bool(MAIN_WINDOW_TARGET_RE.search(code)),
                        _has_direct_non_activating_nspanel_call(code), False, False)

    # Collect enclosing function/control-flow scopes up to (but not crossing) the enclosing type declaration,
    # and retain the enclosing type scope (if any) so stored `NSWindow` properties (`self.parent.contentView = ...`) are tracked.
    func_scopes: List[str] = []
    enclosing_type_name: Optional[str] = None
    enclosing_is_panel_subclass = False
    for scope in scopes:
        header = scope.split("{", 1)[0]
        type_match = _TYPE_DECL_HEADER_RE.search(header)
        if type_match:
            enclosing_type_name = type_match.group(1)
            enclosing_is_panel_subclass = bool(panel_names and enclosing_type_name in panel_names)
            break
        func_scopes.append(scope)

    # Collect stored `let`/`var` window properties AND stored nonactivating NSPanel properties
    # declared ONLY on the same enclosing type (including extensions of that same type).
    outermost_func = func_scopes[-1] if func_scopes else scopes[0]
    innermost = scopes[0]
    win_vars = {m.group(1) for m in _WINDOW_VAR_DECL_RE.finditer(outermost_func)}
    stored_win_props: set[str] = set()
    stored_nonactivating_panels: set[str] = set()
    if enclosing_type_name:
        type_bodies: List[str] = []
        for tm in re.finditer(
            rf"\b(?:class|struct|enum|actor|extension)\s+{re.escape(enclosing_type_name)}\b[^{{]*\{{",
            code,
        ):
            tbody, _ = extract_brace_block(code, tm.end() - 1)
            type_bodies.append(tbody)
            for pm in re.finditer(
                r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:AppKit\.)?(?:NSWindow|NSWindowController)\b",
                tbody,
            ):
                stored_win_props.add(pm.group(1))
        combined_type = "\n".join(type_bodies)
        method_bodies: List[str] = []
        for mm in _METHOD_BLOCK_RE.finditer(combined_type):
            mbody, _ = extract_brace_block(combined_type, mm.end() - 1)
            method_bodies.append(mbody)
        for pm in re.finditer(
            r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:AppKit\.)?NSPanel\b",
            combined_type,
        ):
            pname = pm.group(1)
            # Only exempt `pname` if `pname` ITSELF is assigned a nonactivating NSPanel constructor
            # (directly or via a 1-hop local variable constructed with `.nonactivatingPanel` in the SAME method).
            for am in re.finditer(
                rf"\b(?:self\s*\.\s*)?{re.escape(pname)}\s*=\s*(?:AppKit\.)?NSPanel(?:\.init)?\s*\(",
                combined_type,
            ):
                if _nspanel_call_at_is_nonactivating(combined_type, am.end() - 1):
                    stored_nonactivating_panels.add(pname)
                    break
            if pname not in stored_nonactivating_panels:
                for mbody in method_bodies:
                    local_nonact: set[str] = set()
                    local_ordinary: set[str] = set()
                    for lm in re.finditer(
                        r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*(?:AppKit\.)?NSPanel\s*=\s*\.init|(?::[^=\n]+)?=\s*(?:AppKit\.)?NSPanel(?:\.init)?)\s*\(",
                        mbody,
                    ):
                        if _nspanel_call_at_is_nonactivating(mbody, lm.end() - 1):
                            local_nonact.add(lm.group(1))
                        else:
                            local_ordinary.add(lm.group(1))
                    if local_nonact and any(
                        re.search(rf"\b(?:self\s*\.\s*)?{re.escape(pname)}\s*=\s*{re.escape(lv)}\b", mbody)
                        for lv in (local_nonact - local_ordinary)
                    ):
                        stored_nonactivating_panels.add(pname)
                        break
    local_decls_in_func = {
        m.group(1)
        for m in re.finditer(r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\b", outermost_func)
    }
    # Include unshadowed stored window properties of this type so implicit `parent.contentView = ...` is also caught!
    win_vars |= (stored_win_props - local_decls_in_func)
    for wm in re.finditer(
        r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:[A-Za-z_][A-Za-z0-9_]*\s*\??\.\s*)*(?:mainWindow|keyWindow|window)\b",
        outermost_func,
    ):
        win_vars.add(wm.group(1))
    # Track local NSPanel variables constructed WITHOUT `.nonactivatingPanel` (including typed `.init(...)`),
    # respecting branch-local shadowing in `innermost` so sibling if/else branches with the same variable name don't collide.
    inner_nonactivating_panels: set[str] = set()
    for opm in re.finditer(
        r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*(?:AppKit\.)?NSPanel\s*=\s*\.init|(?::[^=]+)?=\s*(?:AppKit\.)?NSPanel(?:\.init)?)\s*\(",
        innermost,
    ):
        if _nspanel_call_at_is_nonactivating(innermost, opm.end() - 1):
            inner_nonactivating_panels.add(opm.group(1))
        else:
            win_vars.add(opm.group(1))
    for opm in re.finditer(
        r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*(?:AppKit\.)?NSPanel\s*=\s*\.init|(?::[^=]+)?=\s*(?:AppKit\.)?NSPanel(?:\.init)?)\s*\(",
        outermost_func,
    ):
        pname = opm.group(1)
        if pname not in inner_nonactivating_panels and not _nspanel_call_at_is_nonactivating(outermost_func, opm.end() - 1):
            win_vars.add(pname)
    if stored_win_props:
        for wm in re.finditer(
            r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*self\s*\??\.\s*([A-Za-z_][A-Za-z0-9_]*)\b",
            outermost_func,
        ):
            if wm.group(2) in stored_win_props:
                win_vars.add(wm.group(1))
    changed = True
    while changed and win_vars:
        changed = False
        for am in re.finditer(r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([A-Za-z_][A-Za-z0-9_]*)\b", outermost_func):
            if am.group(2) in win_vars and am.group(1) not in win_vars:
                win_vars.add(am.group(1))
                changed = True

    # Look backward from `pos` across whitespace/newlines to inspect the assignment LHS for this expression,
    # and also check typed shorthand declarations starting right at `pos` (`let effect: NSVisualEffectView = .init()`).
    bound_var: Optional[str] = None
    shorthand_m = re.match(r"(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\b", code[pos : pos + 120])
    if shorthand_m:
        bound_var = shorthand_m.group(1)
    prefix_slice = code[max(0, pos - 240) : pos]
    # Reject direct `window.contentView?.addSubview(NSVisualEffectView())` / `mainWindow?.contentView?.addSubview(...)`
    subview_m = re.search(r"([^\n;{}]+?)\s*\.\s*addSubview\s*\(\s*$", prefix_slice)
    if subview_m:
        recv = subview_m.group(1).strip()
        if re.search(r"\b(?:mainWindow|keyWindow)\s*[?!]?\.\s*contentView[?!]?$|\.\s*window\s*[?!]?\.\s*contentView[?!]?$", recv):
            return evaluate("swift-panel", True, False, False, False)
        for sp in stored_win_props:
            if re.search(rf"\bself\s*[?!]?\.\s*{re.escape(sp)}\s*[?!]?\.\s*contentView[?!]?$", recv):
                return evaluate("swift-panel", True, False, False, False)
        for wv in win_vars:
            if re.search(rf"\b{re.escape(wv)}\s*[?!]?\.\s*contentView[?!]?$", recv):
                return evaluate("swift-panel", True, False, False, False)

    assign_m = re.search(r"([^\n;{}]+?)\s*=\s*$", prefix_slice)
    if assign_m:
        lhs = assign_m.group(1).strip()
        if re.search(r"\b(?:mainWindow|keyWindow)\s*\??\.\s*contentView$|\.\s*window\s*\??\.\s*contentView$", lhs):
            return evaluate("swift-panel", True, False, False, False)
        for sp in stored_win_props:
            if re.search(rf"\bself\s*\??\.\s*{re.escape(sp)}\s*\??\.\s*contentView$", lhs):
                return evaluate("swift-panel", True, False, False, False)
        for wv in win_vars:
            if re.search(rf"\b{re.escape(wv)}\s*\??\.\s*contentView$", lhs):
                return evaluate("swift-panel", True, False, False, False)
        var_m = re.search(r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::[^=]+)?$", lhs)
        if var_m:
            bound_var = var_m.group(1)
    if bound_var:
        if re.search(
            rf"(?:\b(?:mainWindow|keyWindow)\s*[?!]?\.\s*contentView|\.\s*window\s*[?!]?\.\s*contentView)(?:\s*=\s*|\s*[?!]?\.\s*addSubview\s*\(\s*){re.escape(bound_var)}\b",
            innermost,
        ):
            return evaluate("swift-panel", True, False, False, False)
        for sp in stored_win_props:
            if re.search(
                rf"\bself\s*[?!]?\.\s*{re.escape(sp)}\s*[?!]?\.\s*contentView(?:\s*=\s*|\s*[?!]?\.\s*addSubview\s*\(\s*){re.escape(bound_var)}\b",
                innermost,
            ):
                return evaluate("swift-panel", True, False, False, False)
        for wv in win_vars:
            if re.search(
                rf"\b{re.escape(wv)}\s*[?!]?\.\s*contentView(?:\s*=\s*|\s*[?!]?\.\s*addSubview\s*\(\s*){re.escape(bound_var)}\b",
                innermost,
            ):
                return evaluate("swift-panel", True, False, False, False)

    # Also track private/fileprivate helper methods taking an `NSPanel` parameter inside a controller
    # that exclusively owns non-activating `NSPanel` property/properties (zero window properties, zero ordinary NSPanel ctors).
    if (
        bound_var
        and stored_nonactivating_panels
        and not stored_win_props
        and not win_vars
        and enclosing_type_name
    ):
        has_ordinary_panel_ctor = any(
            not _nspanel_call_at_is_nonactivating(combined_type, pm.end() - 1)
            for pm in re.finditer(r"\b(?:AppKit\.)?NSPanel(?:\.init)?\s*\(", combined_type)
        )
        if not has_ordinary_panel_ctor:
            func_hdr = outermost_func.split("{", 1)[0]
            if (
                re.search(r"\b(?:private|fileprivate)\s+(?:static\s+)?func\b", func_hdr)
                and not MAIN_WINDOW_TARGET_RE.search(outermost_func)
            ):
                for pm in re.finditer(
                    r"(?:[A-Za-z_][A-Za-z0-9_]*\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(?:AppKit\.)?NSPanel\b",
                    func_hdr,
                ):
                    param_name = pm.group(1)
                    if re.search(
                        rf"\b{re.escape(param_name)}\s*[?!]?\.\s*contentView(?:\s*=\s*|\s*[?!]?\.\s*addSubview\s*\(\s*){re.escape(bound_var)}\b",
                        innermost,
                    ):
                        return True

    type_scoped_panels = _type_scoped_nonactivating_subclasses(code, combined_type) if enclosing_type_name else set()
    names = panel_names | stored_nonactivating_panels | type_scoped_panels
    panel_re = re.compile(r"\b(?:" + "|".join(map(re.escape, sorted(names))) + r")\b") if names else None
    direct = any(_has_direct_non_activating_nspanel_call(scope) for scope in func_scopes)
    named = bool(panel_re and any(panel_re.search(scope) for scope in func_scopes))
    return evaluate("swift-panel", False, direct, enclosing_is_panel_subclass, named)


HIDDEN_TITLEBAR_RE = re.compile(
    r"\.windowStyle\s*\(\s*(?:\.hiddenTitleBar|HiddenTitleBarWindowStyle\s*\(\s*\))\s*\)"
)

TOOLBAR_HIJACK_ASSIGN_RE = re.compile(
    r"\b[A-Za-z_][A-Za-z0-9_]*\s*\??\.\s*toolbar\s*=(?!=)\s*(?!nil\b)(\S+)"
)

SWIFTUI_VIEW_FILE_RE = re.compile(r"\b(?:import\s+SwiftUI|@ViewBuilder|:\s*(?:some\s+)?View\b)")
SWIFTUI_HOSTED_WRAPPER_RE = re.compile(
    r"\b(?:NSViewRepresentable|NSViewControllerRepresentable|WindowGroup)\b"
)
APPKIT_OWNED_WINDOW_CONTROLLER_RE = re.compile(r":\s*NSWindowController\b")
APPKIT_CONTENT_RECT_RE = re.compile(r"\bcontentRect\s*:")

IOS_CHROME_ON_MACOS_RE = re.compile(
    r"\.listStyle\s*\(\s*\.insetGrouped\s*\)|\.toolbarBackground\s*\("
)

SYSTEM_FONT_SIZE_CALL_RE = re.compile(r"^(?:Font\s*)?\.system\s*\(\s*size\s*:\s*([^,)]+)")
LOCAL_CGFLOAT_SIZE_RE = re.compile(r"\b(?:let|var)\s+([A-Za-z0-9_]*[Ss]ize)\s*:\s*CGFloat\s*=\s*([^;\n]+)")

SHEET_CALL_RE = re.compile(r"\.sheet\s*\(")
POPOVER_CALL_RE = re.compile(r"\.popover\s*\(")
SCROLL_CONTAINER_RE = re.compile(r"\b(?:List|Form|ScrollView)\b")
MIN_IDEAL_FRAME_RE = re.compile(r"\.frame\s*\([^)]*minWidth\s*:[^)]*idealWidth\s*:")
EXPLICIT_WH_FRAME_RE = re.compile(r"\.frame\s*\([^)]*width\s*:[^)]*height\s*:")

TOOLBAR_BLOCK_RE = re.compile(r"\.toolbar\s*(?:\([^)]*\))?\s*\{")
FORCED_TOOLBAR_LABEL_STYLE_RE = re.compile(
    r"\.labelStyle\s*\(\s*(?:\.titleAndIcon|TitleAndIconLabelStyle\s*\(\s*\))\s*\)"
)
PLAIN_BUTTON_STYLE_RE = re.compile(r"\.buttonStyle\s*\(\s*(?:\.plain|PlainButtonStyle\s*\(\s*\))\s*\)")
SIDEBAR_LIST_STYLE_RE = re.compile(r"\.listStyle\s*\(\s*(?:\.sidebar|SidebarListStyle\s*\(\s*\))\s*\)")
LIST_STYLE_MOD_RE = re.compile(r"\.listStyle\s*\(")
LIST_ROW_BACKGROUND_RE = re.compile(r"\.listRowBackground\s*(?:\(|\{)")
SIDEBAR_SELECTION_ALLOW_ALIASES = ("macos.sidebar.native-selection", "macos-sidebar-fake-selection")
BG_PILL_RE = re.compile(r"\.background\s*(?:\(|\{)[^}\n]*\b(?:Capsule|RoundedRectangle)\s*\(")
GLASS_CALL_RE = re.compile(r"\.glassEffect\s*\(")


def get_parser_backend() -> str:
    """Return 'tree-sitter' when tree_sitter_swift is available, else 'fallback'."""
    return get_backend_name("swift")


def _extract_constants_from_decl_pairs(decl_pairs: List[Tuple[str, str]]) -> Dict[str, float]:
    consts: Dict[str, float] = {}
    for _ in range(3):
        for name, rhs in decl_pairs:
            val = try_fold_numeric_expr(rhs, consts)
            if val is not None:
                consts[name] = val
    return consts


_PROP_DECL_RE = re.compile(
    r"\b(?:private[ \t]+|fileprivate[ \t]+|internal[ \t]+|static[ \t]+)*(?:let|var)[ \t]+([A-Za-z_][A-Za-z0-9_]*)(?:[ \t]*:[ \t]*[A-Za-z0-9_.<>?]+)?[ \t]*=(?:[ \t]*([^\n;]+)|[ \t]*\n[ \t]*((?:[-+(]|\d|\.\d)[^\n;]*))"
)


def _extract_local_constants(
    code: str,
    root: Optional[Any] = None,
    source_bytes: bytes = b"",
) -> Dict[str, float]:
    """Track top-level (file-scoped) `let`/`var` bindings with foldable numeric values."""
    decl_pairs: List[Tuple[str, str]] = []
    # Blank out top-level type bodies so constants inside `struct A` do not leak into `struct B`.
    top_chars = list(code)
    for m in _TYPE_DECL_BLOCK_RE.finditer(code):
        _, close_idx = extract_brace_block(code, m.end() - 1)
        for i in range(m.end() - 1, min(len(top_chars), close_idx + 1)):
            if top_chars[i] != "\n":
                top_chars[i] = " "
    top_code = "".join(top_chars)
    for m in _PROP_DECL_RE.finditer(top_code):
        decl_pairs.append((m.group(1), (m.group(2) or m.group(3) or "").strip()))
    return _extract_constants_from_decl_pairs(decl_pairs)


def _extract_scoped_constants(
    code: str,
    *,
    file_consts: Dict[str, float],
    brace_spans: List[Tuple[int, int]],
) -> List[Tuple[int, int, Dict[str, float]]]:
    """Return `(open_idx, close_idx, merged_consts)` per top-level type declaration for scoped constant folding."""
    scoped: List[Tuple[int, int, Dict[str, float]]] = []
    for m in _TYPE_DECL_BLOCK_RE.finditer(code):
        open_idx = m.end() - 1
        body, close_idx = extract_brace_block(code, open_idx)
        merged = dict(file_consts)
        decl_pairs = [(pm.group(1), (pm.group(2) or pm.group(3) or "").strip()) for pm in _PROP_DECL_RE.finditer(body)]
        for _ in range(3):
            for name, rhs in decl_pairs:
                val = try_fold_numeric_expr(rhs, merged)
                if val is not None:
                    merged[name] = val
        scoped.append((open_idx, close_idx, merged))
    return scoped


def _consts_for_line(
    line_no: int,
    code: str,
    file_consts: Dict[str, float],
    scoped_consts: List[Tuple[int, int, Dict[str, float]]],
    line_offsets: List[int],
) -> Dict[str, float]:
    if not scoped_consts:
        return file_consts
    offset = line_offsets[line_no - 1] if 1 <= line_no <= len(line_offsets) else 0
    for open_idx, close_idx, consts in scoped_consts:
        if open_idx <= offset <= close_idx:
            return consts
    return file_consts


def _metrics_container(name: str, body: str, extra_token_prefixes: Sequence[str] = ()) -> bool:
    numeric = re.search(r"\b(?:let|var)\s+[A-Za-z_][A-Za-z0-9_]*(?:\s*:\s*(?:CGFloat|Double|Float|Int))?\s*=\s*[-+]?\d", body)
    is_declared = name in {"DS", "DSTokens", "Tokens"} or any(
        p.strip().rstrip(".").split(".")[0] == name for p in extra_token_prefixes if isinstance(p, str) and p.strip()
    )
    return evaluate("source-metrics", is_declared,
                    bool(LAUNDERING_CONTAINER_RE.search(name)), bool(numeric))


def _check_laundering_containers(
    code: str,
    file_str: str,
    findings: List[Finding],
    *,
    root: Optional[Any] = None,
    source_bytes: bytes = b"",
    extra_token_prefixes: Sequence[str] = (),
) -> None:
    """Detect private structs/enums/classes like `StudioMetrics` defining numeric layout constants."""
    seen_lines: Set[int] = set()
    if root is not None and source_bytes:
        for node in iter_nodes(root):
            if getattr(node, "type", "") in {"class_declaration", "struct_declaration", "enum_declaration"}:
                text = node_text(node, source_bytes)
                m = re.match(r"\s*(?:[a-z]+\s+)*(?:enum|struct|class)\s+([A-Za-z_][A-Za-z0-9_]*)", text)
                if not m:
                    continue
                name = m.group(1)
                if _metrics_container(name, text, extra_token_prefixes=extra_token_prefixes):
                    ln, _ = node_lines(node)
                    seen_lines.add(ln)
                    findings.append(
                        make_finding(
                            "TOK-001",
                            f"Local metrics laundering container '{name}' defines raw numeric layout constants outside Generated/DS.swift.",
                            path=file_str,
                            line=ln,
                            snippet=text.splitlines()[0],
                        )
                    )
        if seen_lines:
            return

    decl_re = re.compile(r"\b(?:enum|struct|class)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::[^{]+)?\{")
    for m in decl_re.finditer(code):
        name = m.group(1)
        body, _ = extract_brace_block(code, m.end() - 1)
        if _metrics_container(name, body, extra_token_prefixes=extra_token_prefixes):
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Local metrics laundering container '{name}' defines raw numeric layout constants outside Generated/DS.swift.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )


def _check_fake_traffic_lights(
    code: str,
    raw_lines: List[str],
    file_str: str,
    findings: List[Finding],
    *,
    unmasked_code: Optional[str] = None,
) -> None:
    """Detect hand-drawn macOS traffic-light dots (3 Circles with red/yellow/green).

    Scan unmasked source ONLY for hex color literals (`#FF5F56`, etc.), and masked source
    ONLY for symbolic colors (`.red`, `Color.red`, etc.) so strings like
    `.accessibilityIdentifier("status.red")` never trigger false `SDK-001`.
    """
    hex_source = unmasked_code if unmasked_code is not None else code
    for m in re.finditer(r"\bHStack\b[^{]*\{", code):
        body, close_idx = extract_brace_block(code, m.end() - 1)
        hex_body = hex_source[m.end() : close_idx]
        circles = re.findall(r"\bCircle\s*\(\s*\)", body)
        line_no = line_at_offset(code, m.start())
        has_red = bool(
            re.search(r"\.red\b|Color\.red", body)
            or re.search(r"#FF5F56|#FF5F57|0xFF5F56", hex_body, re.IGNORECASE)
        )
        has_yellow = bool(
            re.search(r"\.yellow\b|Color\.yellow", body)
            or re.search(r"#FFBD2E|0xFFBD2E", hex_body, re.IGNORECASE)
        )
        has_green = bool(
            re.search(r"\.green\b|Color\.green", body)
            or re.search(r"#27C93F|#28C840|0x27C93F", hex_body, re.IGNORECASE)
        )
        if evaluate(
            "chrome-dots", len(circles),
            has_red,
            has_yellow,
            has_green,
            has_allow_comment(raw_lines, line_no, "chrome-native", aliases=CHROME_NATIVE_ALLOW_ALIASES),
        ):
            findings.append(
                make_finding(
                    "SDK-001",
                    "Hand-rolled fake macOS traffic lights (3 red/yellow/green Circles) detected; use native SwiftUI WindowGroup chrome.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )


def _check_icon_buttons_and_parity(code: str, file_str: str, findings: List[Finding]) -> None:
    """Check TOK-004 (missing accessibilityLabel on icon-only Button) and OPT-002 (sibling icon weight mismatch)."""
    for m in re.finditer(r"\bButton\s*(?:\(|\{)", code):
        label_body = ""
        label_end = -1
        if code[m.end() - 1] == "(":
            args_text, close_paren = _extract_paren_block(code, m.end() - 1)
            chk = _skip_ws_fwd(code, close_paren + 1)
            if chk >= len(code) or code[chk] != "{":
                continue
            first_body, first_end = extract_brace_block(code, chk)
            lm = re.match(r"\s*label\s*:\s*\{", code[first_end + 1 :])
            if lm:
                lstart = first_end + 1 + lm.end() - 1
                label_body, label_end = extract_brace_block(code, lstart)
            elif re.search(r"\baction\s*:", args_text):
                label_body, label_end = first_body, first_end
            else:
                continue
        else:
            _, act_end = extract_brace_block(code, m.end() - 1)
            lm = re.match(r"\s*label\s*:\s*\{", code[act_end + 1 :])
            if not lm:
                continue
            lstart = act_end + 1 + lm.end() - 1
            label_body, label_end = extract_brace_block(code, lstart)

        if not label_body or label_end < 0:
            continue
        tail = _extract_modifier_tail(code, label_end + 1, max_chars=400)
        if evaluate("desktop-icon", "Image(systemName:" in label_body, "Text(" in label_body,
                    ".accessibilityLabel(" in label_body, ".accessibilityLabel(" in tail, False, False):
            findings.append(
                make_finding(
                    "TOK-004",
                    "Icon-only Button using Image(systemName:) is missing .accessibilityLabel(...).",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    for m in re.finditer(r"\b(?:HStack|ToolbarItemGroup)\b[^{]*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if "Image(systemName:" in body:
            weights = set(re.findall(r"\.fontWeight\s*\(\s*(\.[a-zA-Z]+)\s*\)", body))
            weights |= set(re.findall(r"weight\s*:\s*(\.[a-zA-Z]+)", body))
            if evaluate("icon-weights", body.count("Image(systemName:"), len(weights)):
                findings.append(
                    make_finding(
                        "OPT-002",
                        f"Sibling toolbar/bar icons have mismatched stroke weights {sorted(weights)} in the same container.",
                        path=file_str,
                        line=line_at_offset(code, m.start()),
                        snippet=f"weights={sorted(weights)}",
                    )
                )


def _check_ime_and_tray_state(code: str, file_str: str, findings: List[Finding]) -> None:
    """Check STA-001 (missing hasMarkedText in keyDown/textDidChange) and STA-002 (MenuBarExtra bound to progress)."""
    for m in re.finditer(r"\bfunc\s+(keyDown|textDidChange)\s*\([^)]*\)[^{]*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if not any(guard in body for guard in ("hasMarkedText", "markedRange", "markedTextRange")):
            findings.append(
                make_finding(
                    "STA-001",
                    f"Composer handler '{m.group(1)}' intercepts input without checking hasMarkedText() for CJK IME composition.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    for m in re.finditer(r"\bMenuBarExtra\b[^{]*\{", code):
        header = code[m.start() : m.end() + 400]
        if evaluate("progress-gate", bool(re.search(r"(?:indexingProgress|syncProgress|isIndexing|progress)", header)),
                    ".opacity(" in header, "systemImage:" in header,
                    "IndexingProgressGate" in header, "hysteresis" in header.lower()):
            findings.append(
                make_finding(
                    "STA-002",
                    "MenuBarExtra icon/opacity is bound directly to high-frequency progress/sync state without hysteresis; tray icon must remain static.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=header.splitlines()[0],
                )
            )


def _find_trailing_closure_body(code: str, open_paren_idx: int) -> Optional[str]:
    """Given index of '(' in `.sheet(...) { ... }`, return the trailing closure body text if present."""
    n = len(code)
    depth = 1
    i = open_paren_idx + 1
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
    if depth != 0:
        return None
    while i < n and code[i].isspace():
        i += 1
    if i < n and code[i] == "{":
        body, _ = extract_brace_block(code, i)
        return body
    return None


def _build_delim_maps(code: str) -> Tuple[Dict[int, int], Dict[int, int]]:
    """Build matching delimiter index maps while skipping Swift string literals."""
    open_for_close: Dict[int, int] = {}
    close_for_open: Dict[int, int] = {}
    stack: List[Tuple[str, int]] = []
    pairs = {")": "(", "]": "[", "}": "{"}
    i = 0
    n = len(code)
    while i < n:
        ch = code[i]
        # Raw string literals #"..."# or #"""..."""#
        if ch == "#":
            j = i
            while j < n and code[j] == "#":
                j += 1
            if j < n and code[j] == '"':
                hashes = code[i:j]
                if code[j : j + 3] == '"""':
                    end_tok = '"""' + hashes
                    close_idx = code.find(end_tok, j + 3)
                    i = close_idx + len(end_tok) if close_idx != -1 else n
                    continue
                end_tok = '"' + hashes
                k = j + 1
                while k < n:
                    if code[k] == "\\" and code[k + 1 : k + 1 + len(hashes)] == hashes:
                        k += 2 + len(hashes)
                        continue
                    if code.startswith(end_tok, k):
                        k += len(end_tok)
                        break
                    k += 1
                i = k
                continue
        if ch == '"':
            if code[i : i + 3] == '"""':
                close_idx = code.find('"""', i + 3)
                i = close_idx + 3 if close_idx != -1 else n
                continue
            k = i + 1
            while k < n:
                if code[k] == "\\" and k + 1 < n:
                    k += 2
                    continue
                if code[k] == '"':
                    k += 1
                    break
                k += 1
            i = k
            continue
        if ch in ("(", "[", "{"):
            stack.append((ch, i))
        elif ch in pairs:
            if stack and stack[-1][0] == pairs[ch]:
                _, open_idx = stack.pop()
                open_for_close[i] = open_idx
                close_for_open[open_idx] = i
        i += 1
    return open_for_close, close_for_open


def _skip_ws_back(code: str, idx: int) -> int:
    while idx >= 0 and code[idx].isspace():
        idx -= 1
    return idx


def _skip_ws_fwd(code: str, idx: int) -> int:
    n = len(code)
    while idx < n and code[idx].isspace():
        idx += 1
    return idx


def _read_ident_back(code: str, end_inclusive: int) -> Tuple[int, str]:
    j = end_inclusive
    while j >= 0 and (code[j].isalnum() or code[j] == "_"):
        j -= 1
    return j + 1, code[j + 1 : end_inclusive + 1]


def _scan_trailing_modifiers(
    code: str,
    start_idx: int,
    close_for_open: Dict[int, int],
) -> int:
    """Advance past chained `.modifier(...)` calls (and trailing closures) starting at `start_idx`."""
    n = len(code)
    expr_end = start_idx
    while expr_end < n:
        k = _skip_ws_fwd(code, expr_end)
        if k >= n or code[k] != ".":
            break
        j = _skip_ws_fwd(code, k + 1)
        m_ident = re.match(r"[A-Za-z_][A-Za-z0-9_]*", code[j:])
        if not m_ident:
            break
        j += m_ident.end()
        after = _skip_ws_fwd(code, j)
        if after < n and code[after] == "(" and after in close_for_open:
            j = close_for_open[after] + 1
            after = _skip_ws_fwd(code, j)
        if after < n and code[after] == "{" and after in close_for_open:
            j = close_for_open[after] + 1
            while True:
                nxt = _skip_ws_fwd(code, j)
                m_lbl = re.match(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*\{", code[nxt:])
                if not m_lbl:
                    break
                brace_idx = nxt + m_lbl.end() - 1
                if brace_idx not in close_for_open:
                    break
                j = close_for_open[brace_idx] + 1
        if j <= expr_end:
            break
        expr_end = j
    return expr_end


def _find_list_spans(
    code: str,
    close_for_open: Dict[int, int],
) -> List[Tuple[int, int, bool]]:
    """Return `(body_open, body_close, is_sidebar)` for every `List { ... }` block in `code`."""
    raw_lists: List[Tuple[int, int, str]] = []
    n = len(code)
    for m in re.finditer(r"\bList\b", code):
        prev = _skip_ws_back(code, m.start() - 1)
        if prev >= 0 and code[prev] == ".":
            continue
        j = _skip_ws_fwd(code, m.end())
        if j < n and code[j] == "(" and j in close_for_open:
            j = _skip_ws_fwd(code, close_for_open[j] + 1)
        if j >= n or code[j] != "{" or j not in close_for_open:
            continue
        body_open = j
        body_close = close_for_open[body_open]
        mod_end = _scan_trailing_modifiers(code, body_close + 1, close_for_open)
        raw_lists.append((body_open, body_close, code[body_close + 1 : mod_end]))

    if not raw_lists:
        return []

    styled_blocks: Optional[List[Tuple[int, int, bool]]] = None
    result: List[Tuple[int, int, bool]] = []
    for body_open, body_close, mods_text in raw_lists:
        if SIDEBAR_LIST_STYLE_RE.search(mods_text):
            result.append((body_open, body_close, True))
        elif LIST_STYLE_MOD_RE.search(mods_text):
            result.append((body_open, body_close, False))
        else:
            if styled_blocks is None:
                styled_blocks = []
                for b_open, b_close in close_for_open.items():
                    if code[b_open] != "{":
                        continue
                    b_mod_end = _scan_trailing_modifiers(code, b_close + 1, close_for_open)
                    b_mods = code[b_close + 1 : b_mod_end]
                    if LIST_STYLE_MOD_RE.search(b_mods):
                        styled_blocks.append((b_open, b_close, bool(SIDEBAR_LIST_STYLE_RE.search(b_mods))))
            enclosing = [blk for blk in styled_blocks if blk[0] < body_open and body_close < blk[1]]
            if enclosing:
                innermost = min(enclosing, key=lambda blk: blk[1] - blk[0])
                result.append((body_open, body_close, innermost[2]))
            else:
                result.append((body_open, body_close, False))
    return result


def _find_decl_spans(
    code: str,
    close_for_open: Dict[int, int],
) -> List[Tuple[int, int, str, str]]:
    """Return `(body_open, body_close, name, kind)` for `func`/`var`/`struct`/`class`/`enum` blocks."""
    spans: List[Tuple[int, int, str, str]] = []
    n = len(code)
    for m in re.finditer(r"\b(func|var|struct|class|enum)\s+([A-Za-z_][A-Za-z0-9_]*)\b", code):
        kind, name = m.group(1), m.group(2)
        j = m.end()
        brace_open = -1
        while j < n:
            ch = code[j]
            if ch == "(":
                if j in close_for_open:
                    j = close_for_open[j] + 1
                    continue
                break
            if ch == "[":
                if j in close_for_open:
                    j = close_for_open[j] + 1
                    continue
                break
            if ch == "{":
                brace_open = j
                break
            if ch == ";" or (kind == "var" and ch == "="):
                break
            if kind == "var" and ch == "\n":
                # Allow `var foo: some View\n{` only if next non-ws token is `{`
                nxt = _skip_ws_fwd(code, j + 1)
                if nxt < n and code[nxt] == "{":
                    brace_open = nxt
                break
            j += 1
        if brace_open != -1 and brace_open in close_for_open:
            spans.append((brace_open, close_for_open[brace_open], name, kind))
    return spans


def _reachable_sidebar_helpers(
    code: str,
    sidebar_lists: Sequence[Tuple[int, int, bool]],
    decl_spans: Sequence[Tuple[int, int, str, str]],
) -> Set[str]:
    """Return helper declaration names referenced inside sidebar `List` spans (up to 2 hops)."""
    decl_bodies: Dict[str, List[str]] = {}
    for d_open, d_close, d_name, _d_kind in decl_spans:
        if d_name != "body":
            decl_bodies.setdefault(d_name, []).append(code[d_open + 1 : d_close])

    frontier_text = "\n".join(code[o + 1 : c] for o, c, _ in sidebar_lists)
    reachable: Set[str] = set()
    for _ in range(3):  # hop 0 (direct) + 2 transitive helper hops
        newly_added: List[str] = []
        for name, bodies in decl_bodies.items():
            if name in reachable:
                continue
            if re.search(rf"\b{re.escape(name)}\b", frontier_text):
                reachable.add(name)
                newly_added.extend(bodies)
        if not newly_added:
            break
        frontier_text = "\n".join(newly_added)
    return reachable


def _extract_view_modifier_chain(
    code: str,
    match_start: int,
    match_end: int,
    open_for_close: Dict[int, int],
    close_for_open: Dict[int, int],
) -> str:
    """Extract the full SwiftUI view expression + modifier chain containing `.listRowBackground`."""
    expr_start = match_start
    pos = match_start
    while pos > 0:
        j = _skip_ws_back(code, pos - 1)
        if j < 0:
            expr_start = 0
            break
        ch = code[j]
        if ch in (")", "]"):
            open_idx = open_for_close.get(j)
            if open_idx is None:
                expr_start = pos
                break
            before = _skip_ws_back(code, open_idx - 1)
            ident_start = open_idx
            if before >= 0 and (code[before].isalnum() or code[before] == "_"):
                ident_start, _ = _read_ident_back(code, before)
            expr_start = ident_start
            dot_idx = _skip_ws_back(code, ident_start - 1)
            if dot_idx >= 0 and code[dot_idx] == ".":
                pos = dot_idx
                continue
            break
        if ch == "}":
            open_idx = open_for_close.get(j)
            if open_idx is None:
                expr_start = pos
                break
            before = _skip_ws_back(code, open_idx - 1)
            # Labeled trailing closure (e.g. `Button { ... } label: { ... }`)
            if before >= 0 and code[before] == ":":
                lbl_before = _skip_ws_back(code, before - 1)
                if lbl_before >= 0 and (code[lbl_before].isalnum() or code[lbl_before] == "_"):
                    lbl_start, _ = _read_ident_back(code, lbl_before)
                    prev_after_lbl = _skip_ws_back(code, lbl_start - 1)
                    if prev_after_lbl >= 0 and code[prev_after_lbl] in ("}", ")"):
                        pos = prev_after_lbl + 1
                        continue
                expr_start = open_idx
                break
            # Trailing closure immediately after `(...)` (e.g. `Button(action: action) { ... }`)
            if before >= 0 and code[before] == ")":
                paren_open = open_for_close.get(before)
                if paren_open is None:
                    expr_start = open_idx
                    break
                name_before = _skip_ws_back(code, paren_open - 1)
                ident_start = paren_open
                if name_before >= 0 and (code[name_before].isalnum() or code[name_before] == "_"):
                    ident_start, _ = _read_ident_back(code, name_before)
                expr_start = ident_start
                dot_idx = _skip_ws_back(code, ident_start - 1)
                if dot_idx >= 0 and code[dot_idx] == ".":
                    pos = dot_idx
                    continue
                break
            # Trailing closure immediately after identifier (e.g. `Button { ... }`, `HStack { ... }`)
            ident_start = open_idx
            if before >= 0 and (code[before].isalnum() or code[before] == "_"):
                ident_start, _ = _read_ident_back(code, before)
            expr_start = ident_start
            dot_idx = _skip_ws_back(code, ident_start - 1)
            if dot_idx >= 0 and code[dot_idx] == ".":
                pos = dot_idx
                continue
            break
        if ch.isalnum() or ch in "_?!":
            k = j
            while k >= 0 and (code[k].isalnum() or code[k] in "_?!"):
                k -= 1
            ident_start = k + 1
            expr_start = ident_start
            dot_idx = _skip_ws_back(code, ident_start - 1)
            if dot_idx >= 0 and code[dot_idx] == ".":
                pos = dot_idx
                continue
            break
        expr_start = pos
        break

    n = len(code)
    delim_idx = match_end - 1
    expr_end = close_for_open[delim_idx] + 1 if delim_idx in close_for_open else match_end
    # Consume optional trailing closure on `.listRowBackground(...) { ... }`
    if code[delim_idx] == "(":
        k = _skip_ws_fwd(code, expr_end)
        if k < n and code[k] == "{" and k in close_for_open:
            expr_end = close_for_open[k] + 1
    expr_end = _scan_trailing_modifiers(code, expr_end, close_for_open)
    return code[expr_start:expr_end]


def _check_sidebar_fake_selection(
    code: str,
    raw_lines: List[str],
    file_str: str,
    findings: List[Finding],
) -> None:
    """Detect `.buttonStyle(.plain)` paired with `.listRowBackground(...)` scoped to `.listStyle(.sidebar)` lists and their helpers."""
    if not SIDEBAR_LIST_STYLE_RE.search(code):
        return
    matches = list(LIST_ROW_BACKGROUND_RE.finditer(code))
    if not matches:
        return
    open_for_close, close_for_open = _build_delim_maps(code)
    list_spans = _find_list_spans(code, close_for_open)
    sidebar_lists = [span for span in list_spans if span[2]]
    if not sidebar_lists:
        return
    decl_spans: Optional[List[Tuple[int, int, str, str]]] = None
    reachable_helpers: Optional[Set[str]] = None
    seen_lines: Set[int] = set()
    for m in matches:
        pos = m.start()
        enclosing_lists = [span for span in list_spans if span[0] < pos < span[1]]
        if enclosing_lists:
            innermost = min(enclosing_lists, key=lambda span: span[1] - span[0])
            if not innermost[2]:
                continue
        else:
            if decl_spans is None:
                decl_spans = _find_decl_spans(code, close_for_open)
                reachable_helpers = _reachable_sidebar_helpers(code, sidebar_lists, decl_spans)
            enclosing_decls = [d for d in decl_spans if d[0] < pos < d[1]]
            fn_var_decls = [d for d in enclosing_decls if d[3] in ("func", "var") and d[2] != "body"]
            if fn_var_decls:
                owner = min(fn_var_decls, key=lambda d: d[1] - d[0])[2]
            else:
                type_decls = [d for d in enclosing_decls if d[3] in ("struct", "class", "enum")]
                if not type_decls:
                    continue
                owner = min(type_decls, key=lambda d: d[1] - d[0])[2]
            if not reachable_helpers or owner not in reachable_helpers:
                continue
        line_no = line_at_offset(code, pos)
        if line_no in seen_lines:
            continue
        chain_text = _extract_view_modifier_chain(code, pos, m.end(), open_for_close, close_for_open)
        if not PLAIN_BUTTON_STYLE_RE.search(chain_text):
            continue
        if has_allow_comment(
            raw_lines,
            line_no,
            "sidebar-native-selection",
            aliases=SIDEBAR_SELECTION_ALLOW_ALIASES,
        ):
            continue
        seen_lines.add(line_no)
        snippet = (raw_lines[line_no - 1].strip() if 1 <= line_no <= len(raw_lines) else "") or m.group(0)
        findings.append(
            make_finding(
                "macos.sidebar.native-selection",
                "Sidebar row pairs .buttonStyle(.plain) with .listRowBackground(...) inside .listStyle(.sidebar), bypassing native macOS 26/27 List(selection:) Liquid Glass inset selection pills.",
                path=file_str,
                line=line_no,
                snippet=snippet,
            )
        )


def _check_apple_hig_rules(
    path: Path,
    code: str,
    raw_lines: List[str],
    local_consts: Dict[str, float],
    file_str: str,
    findings: List[Finding],
    *,
    macos: bool,
    token_prefixes: Sequence[str] = SWIFT_TOKEN_PREFIXES,
    scoped_consts: Optional[List[Tuple[int, int, Dict[str, float]]]] = None,
    line_offsets: Optional[List[int]] = None,
) -> None:
    """High-severity Apple HIG rules ported from `audit_apple.py` (`code` already has comments & string literals masked)."""
    is_swiftui_view = bool(SWIFTUI_VIEW_FILE_RE.search(code))
    is_token_file = (
        path.name.endswith(("Tokens.swift", "Metrics.swift"))
        or "DesignSystem" in path.parts
    )

    # 1. Banned AppKit window hack: .windowStyle(.hiddenTitleBar)
    for m in HIDDEN_TITLEBAR_RE.finditer(code) if macos else ():
        line_no = line_at_offset(code, m.start())
        if not has_allow_comment(raw_lines, line_no, "chrome-native", aliases=CHROME_NATIVE_ALLOW_ALIASES):
            findings.append(
                make_finding(
                    "SDK-001",
                    "Banned AppKit window chrome hack '.windowStyle(.hiddenTitleBar)' breaks native macOS 26/27 Liquid Glass titlebar.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # 2. Banned AppKit window hack: non-nil window.toolbar = ... inside SwiftUI-hosted windows (KVO SIGTRAP)
    if macos and not is_test_file(path):
        owns_appkit_window = bool(
            APPKIT_OWNED_WINDOW_CONTROLLER_RE.search(code) and APPKIT_CONTENT_RECT_RE.search(code)
        )
        is_swiftui_hosted = bool(SWIFTUI_HOSTED_WRAPPER_RE.search(code)) or (
            is_swiftui_view and not owns_appkit_window
        )
        if is_swiftui_hosted:
            for m in TOOLBAR_HIJACK_ASSIGN_RE.finditer(code):
                line_no = line_at_offset(code, m.start())
                if (
                    has_allow_comment(raw_lines, line_no, "toolbar-hijack")
                    or has_allow_comment(raw_lines, line_no, "chrome-native", aliases=CHROME_NATIVE_ALLOW_ALIASES)
                ):
                    continue
                findings.append(
                    make_finding(
                        "SDK-001",
                        "Assigning non-nil NSToolbar directly to window.toolbar inside SwiftUI-hosted window triggers macOS 27 KVO SIGTRAP; use SwiftUI .toolbar.",
                        path=file_str,
                        line=line_no,
                        snippet=m.group(0),
                    )
                )

    # 3. Unsized .sheet is enforced once by unified SWIFT-SHEET-FRAME in _check_mochie_swiftui_rules (width + height).

    # 4. Unsized .popover without explicit .frame(width:height:)
    for m in POPOVER_CALL_RE.finditer(code) if macos else ():
        line_no = line_at_offset(code, m.start())
        body = _find_trailing_closure_body(code, m.end() - 1)
        if evaluate("sheet-size", body is not None, False, bool(SCROLL_CONTAINER_RE.search(body or "")),
                    bool(EXPLICIT_WH_FRAME_RE.search(body or "")), has_allow_comment(raw_lines, line_no, "unsized-popover")):
            findings.append(
                make_finding(
                    "SDK-003",
                    "Unsized .popover lacks explicit .frame(width:height:); macOS popovers require explicit sizing.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                    severity="warning",
                )
            )

    # 5. Toolbar custom pill (.buttonStyle(.plain) + Capsule/RoundedRectangle background inside .toolbar)
    #    and forced .labelStyle(.titleAndIcon) breaking native macOS toolbar display modes.
    seen_toolbar_label_lines: Set[int] = set()
    for m in TOOLBAR_BLOCK_RE.finditer(code):
        line_no = line_at_offset(code, m.start())
        body, _ = extract_brace_block(code, m.end() - 1)
        if PLAIN_BUTTON_STYLE_RE.search(body) and BG_PILL_RE.search(body):
            findings.append(
                make_finding(
                    "SDK-003",
                    "Custom .buttonStyle(.plain) + Capsule/RoundedRectangle pill in .toolbar violates Liquid Glass HIG; use native .buttonStyle(.glass).",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )
        if macos:
            for lm in FORCED_TOOLBAR_LABEL_STYLE_RE.finditer(body):
                label_line_no = line_at_offset(code, m.end() + lm.start())
                if label_line_no in seen_toolbar_label_lines:
                    continue
                if has_allow_comment(raw_lines, label_line_no, "toolbar-label-style") or has_allow_comment(
                    raw_lines, line_no, "toolbar-label-style"
                ):
                    continue
                seen_toolbar_label_lines.add(label_line_no)
                findings.append(
                    make_finding(
                        "SDK-003",
                        "Forced .labelStyle(.titleAndIcon) inside .toolbar breaks native macOS Icon Only / Icon and Text / Text Only toolbar display modes; let macOS manage Label presentation (or document with '// faber-allow: toolbar-label-style <reason>').",
                        path=file_str,
                        line=label_line_no,
                        snippet=lm.group(0),
                    )
                )

    # 6. Nested .glassEffect inside .glassEffect (handles multiline chains; excludes sibling .sheet/.popover closures)
    _, close_for_open = _build_delim_maps(code)
    seen_glass_lines: Set[int] = set()
    for open_idx, close_idx in sorted(close_for_open.items()):
        if code[open_idx] != "{":
            continue
        inner = _blank_modal_closures(code[open_idx + 1 : close_idx])
        if not GLASS_CALL_RE.search(inner):
            continue
        mod_tail = _blank_modal_closures(_extract_modifier_tail(code, close_idx + 1, max_chars=400))
        gm = GLASS_CALL_RE.search(mod_tail)
        if gm:
            glass_line = line_at_offset(code, close_idx + 1 + gm.start())
            if glass_line not in seen_glass_lines:
                seen_glass_lines.add(glass_line)
                snippet = (raw_lines[glass_line - 1].strip() if 1 <= glass_line <= len(raw_lines) else "") or gm.group(0)
                findings.append(
                    make_finding(
                        "SDK-003",
                        "Nested .glassEffect inside .glassEffect is forbidden; group sibling controls in GlassEffectContainer.",
                        path=file_str,
                        line=glass_line,
                        snippet=snippet,
                    )
                )

    # 7. Native sidebar selection: reject .buttonStyle(.plain) + .listRowBackground(...) in .listStyle(.sidebar)
    if macos:
        _check_sidebar_fake_selection(code, raw_lines, file_str, findings)

    # 8. Magic `let *Size: CGFloat = <num>` declarations in SwiftUI views
    if is_swiftui_view and not is_token_file:
        for m in LOCAL_CGFLOAT_SIZE_RE.finditer(code):
            rhs = m.group(2).strip()
            if any(p in rhs for p in token_prefixes):
                continue
            line_no = line_at_offset(code, m.start())
            active_consts = (
                _consts_for_line(line_no, code, local_consts, scoped_consts, line_offsets)
                if scoped_consts is not None and line_offsets is not None
                else local_consts
            )
            folded = try_fold_numeric_expr(rhs, active_consts)
            if evaluate("numeric", "swift", folded if folded is not None else "none"):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw magic size constant '{m.group(1)}: CGFloat = {rhs}' (={folded:g}) in SwiftUI view; use Generated/DS tokens.",
                        path=file_str,
                        line=line_no,
                        snippet=m.group(0),
                    )
                )


def _mask_inactive_platform_branches(source: str, platform: str) -> str:
    """Blank out `#if os(...)` / `#elseif` / `#else` branches that are unsatisfiable on `platform`, preserving exact line numbers."""
    plat = platform.lower()
    if plat not in ("macos", "ios") or "#if" not in source:
        return source
    target_os = "macOS" if plat == "macos" else "iOS"
    comment_free = strip_c_comments(source, nested_block=True)
    raw_lines = source.splitlines(keepends=True)
    clean_lines = comment_free.splitlines(keepends=True)
    if len(clean_lines) != len(raw_lines):
        return source
    out_lines: List[str] = []
    # Stack entries: (branch_active: bool, any_prev_guaranteed_true: bool, parent_active: bool)
    stack: List[Tuple[bool, bool, bool]] = []
    triple_close_token: Optional[str] = None
    for raw_line, clean_line in zip(raw_lines, clean_lines):
        # Track Swift multiline string boundaries (including raw strings `#""" ... """#`).
        was_in_triple = triple_close_token is not None
        scan_pos = 0
        while scan_pos < len(clean_line):
            if triple_close_token is not None:
                close_idx = clean_line.find(triple_close_token, scan_pos)
                if close_idx == -1:
                    break
                scan_pos = close_idx + len(triple_close_token)
                triple_close_token = None
            else:
                m_open = re.search(r'(#*)"""', clean_line[scan_pos:])
                if not m_open:
                    break
                hashes = m_open.group(1)
                triple_close_token = '"""' + hashes
                scan_pos += m_open.end()
        if was_in_triple:
            parent_active = stack[-1][0] if stack else True
            if parent_active:
                out_lines.append(raw_line)
            else:
                newline = "\r\n" if raw_line.endswith("\r\n") else ("\n" if raw_line.endswith("\n") else "")
                out_lines.append(newline)
            continue

        stripped = clean_line.strip()
        m_if = re.match(r"^#\s*if\s+(.+)$", stripped)
        m_elseif = re.match(r"^#\s*elseif\s+(.+)$", stripped)
        m_else = re.match(r"^#\s*else\b", stripped)
        m_endif = re.match(r"^#\s*endif\b", stripped)

        parent_active = stack[-1][0] if stack else True
        if m_if:
            cond = m_if.group(1)
            if re.search(r"\bos\(\s*(?:macOS|iOS)\s*\)", cond):
                sat = _eval_swift_if_cond_for_os(cond, target_os)
                # Guaranteed true when `!cond` is unsatisfiable on target_os
                neg_sat = _eval_swift_if_cond_for_os(f"!({cond})", target_os)
                active = parent_active and (sat is not False)
                guaranteed = (sat is True) and (neg_sat is False)
            else:
                active = parent_active
                guaranteed = False
            stack.append((active, guaranteed, parent_active))
            out_lines.append(raw_line)
        elif m_elseif and stack:
            _, prev_guaranteed, p_active = stack.pop()
            cond = m_elseif.group(1)
            if prev_guaranteed:
                active = False
                guaranteed = True
            elif re.search(r"\bos\(\s*(?:macOS|iOS)\s*\)", cond):
                sat = _eval_swift_if_cond_for_os(cond, target_os)
                neg_sat = _eval_swift_if_cond_for_os(f"!({cond})", target_os)
                active = p_active and (sat is not False)
                guaranteed = (sat is True) and (neg_sat is False)
            else:
                active = p_active
                guaranteed = False
            stack.append((active, prev_guaranteed or guaranteed, p_active))
            out_lines.append(raw_line)
        elif m_else and stack:
            _, prev_guaranteed, p_active = stack.pop()
            active = p_active and (not prev_guaranteed)
            stack.append((active, True, p_active))
            out_lines.append(raw_line)
        elif m_endif and stack:
            stack.pop()
            out_lines.append(raw_line)
        else:
            if parent_active:
                out_lines.append(raw_line)
            else:
                newline = "\r\n" if raw_line.endswith("\r\n") else ("\n" if raw_line.endswith("\n") else "")
                out_lines.append(newline)
    return "".join(out_lines)


_SWIFT_VIEW_STRUCT_RE = re.compile(
    r"\bstruct\s+([A-Z][A-Za-z0-9_]*)\s*:[^{]*\bView\b[^{]*\{"
)
_SWIFT_LOCAL_VIEW_MEMBER_RE = re.compile(
    r"(?:\bvar\s+([a-z_][A-Za-z0-9_]*)\s*:\s*(?:some\s+View|AnyView)\s*\{|\bfunc\s+([a-z_][A-Za-z0-9_]*)\s*\([^)]*\)\s*->\s*(?:some\s+View|AnyView)\s*\{)"
)
_SWIFT_HEIGHT_FRAME_RE = re.compile(r"\.frame\s*\([^)]*\b(?:minHeight|idealHeight)\s*:")
_SWIFT_FIXED_HEIGHT_FRAME_RE = re.compile(r"\.frame\s*\([^)]*\bheight\s*:")
_SWIFT_WIDTH_FRAME_RE = re.compile(r"\.frame\s*\([^)]*\b(?:minWidth|idealWidth|width)\s*:")
_SWIFT_SHEET_WRAPPER_CONTAINERS = frozenset({"NavigationStack", "NavigationView", "Group"})
_SWIFT_GROUPED_FORM_RE = re.compile(r"\bForm\s*\{[\s\S]*?\.formStyle\s*\(\s*\.grouped\s*\)")
_SWIFT_COND_IF_RE = re.compile(r"(?<!#)\bif\s+")
_SWIFT_SEGMENT_GUARD_RE = re.compile(r"\.count\s*(?:>=|>)\s*(\d+)\b")
_SWIFT_STRING_LITERAL_RE = re.compile(r'"(?:\\.|[^"\\])*"')
_SWIFT_NON_VIEW_CTORS = frozenset({
    "Text", "Image", "Button", "Label", "ScrollView", "Form", "List", "Group",
    "VStack", "HStack", "ZStack", "LazyVStack", "LazyHStack", "Grid", "Section",
    "NavigationStack", "NavigationSplitView", "GeometryReader", "ForEach",
    "Spacer", "Divider", "Color", "Rectangle", "RoundedRectangle", "Circle",
    "Capsule", "Picker", "Toggle", "Slider", "TextField", "TextEditor",
    "ProgressView", "EmptyView", "AnyView", "ToolbarItem", "Menu", "Link",
    "ContentUnavailableView", "ViewThatFits", "TimelineView",
})


def extract_swift_view_structs(source: str, *, platform: Optional[str] = None) -> Dict[str, str]:
    """Return `{StructName: bodyText}` for `View`-conforming structs in a Swift file."""
    masked = _mask_inactive_platform_branches(source, platform) if platform else source
    cleaned = strip_c_comments(masked, nested_block=True)
    views: Dict[str, str] = {}
    for m in _SWIFT_VIEW_STRUCT_RE.finditer(cleaned):
        body, _ = extract_brace_block(cleaned, m.end() - 1)
        if body:
            views[m.group(1)] = body
    return views


_SWIFT_LEADING_KEYWORDS = frozenset({
    "let", "var", "return", "if", "else", "switch", "case", "for", "while",
    "guard", "do", "try", "await", "throw", "defer", "func", "struct",
})


def _mask_swift_string_literals(text: str) -> str:
    """Replace Swift string literal contents with spaces, preserving offsets and newlines."""
    out: List[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        # Raw strings: #"..."#, #"""..."""#, ##"..."##, etc.
        if ch == "#":
            j = i
            while j < n and text[j] == "#":
                j += 1
            if j < n and text[j] == '"':
                hashes = j - i
                if text[j : j + 3] == '"""':
                    close_tok = '"""' + ("#" * hashes)
                    end = text.find(close_tok, j + 3)
                    stop = n if end == -1 else end + len(close_tok)
                else:
                    close_tok = '"' + ("#" * hashes)
                    end = text.find(close_tok, j + 1)
                    stop = n if end == -1 else end + len(close_tok)
                out.append("".join("\n" if c == "\n" else " " for c in text[i:stop]))
                i = stop
                continue
        if ch == '"':
            if text[i : i + 3] == '"""':
                end = i + 3
                while end < n:
                    if text[end] == "\\" and end + 1 < n:
                        end += 2
                        continue
                    if text[end : end + 3] == '"""':
                        end += 3
                        break
                    end += 1
                out.append("".join("\n" if c == "\n" else " " for c in text[i:end]))
                i = end
                continue
            end = i + 1
            while end < n:
                if text[end] == "\\" and end + 1 < n:
                    end += 2
                    continue
                if text[end] == '"':
                    end += 1
                    break
                end += 1
            out.append("".join("\n" if c == "\n" else " " for c in text[i:end]))
            i = end
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def _strip_string_literals(text: str) -> str:
    return _SWIFT_STRING_LITERAL_RE.sub(lambda m: '""' + "\n" * m.group(0).count("\n"), text)


def _blank_modal_closures(body: str) -> str:
    """Blank out `.sheet(...) { ... }` / `.popover(...) { ... }` closures inside a container body."""
    out = list(body)
    for m in re.finditer(r"\.(?:sheet|popover)\s*\(", body):
        _, close_p = _extract_paren_block(body, m.end() - 1)
        chk = close_p + 1
        while chk < len(body) and body[chk] in " \t\r\n":
            chk += 1
        if chk < len(body) and body[chk] == "{":
            _, b_end = extract_brace_block(body, chk)
            for idx in range(m.start(), min(len(out), b_end + 1)):
                if out[idx] != "\n":
                    out[idx] = " "
        else:
            for idx in range(m.start(), min(len(out), close_p + 1)):
                if out[idx] != "\n":
                    out[idx] = " "
    return "".join(out)


def _root_modifier_tail(body: str) -> str:
    """Return the modifier chain attached directly to the root view inside `body`."""
    m_body = re.search(r"\bvar\s+body\s*:\s*some\s+View\s*\{", body)
    scope = extract_brace_block(body, m_body.end() - 1)[0] if m_body else body
    trimmed = _strip_closure_param_header(scope)
    if not trimmed:
        return ""
    m_bare = re.match(r"([A-Za-z_][A-Za-z0-9_]*)(?:\.[A-Za-z_][A-Za-z0-9_]*)*\s*(?=\.)", trimmed)
    if m_bare and m_bare.group(1) not in _SWIFT_LEADING_KEYWORDS:
        return _extract_modifier_tail(trimmed, m_bare.end(), max_chars=800)
    first_brace = trimmed.find("{")
    first_paren = trimmed.find("(")
    if first_brace != -1 and (first_paren == -1 or first_brace < first_paren):
        _, b_end = extract_brace_block(trimmed, first_brace)
        return _extract_modifier_tail(trimmed, b_end + 1, max_chars=800)
    if first_paren != -1:
        _, p_end = _extract_paren_block(trimmed, first_paren)
        chk = _skip_ws_fwd(trimmed, p_end + 1)
        if chk < len(trimmed) and trimmed[chk] == "{":
            _, b_end = extract_brace_block(trimmed, chk)
            return _extract_modifier_tail(trimmed, b_end + 1, max_chars=800)
        return _extract_modifier_tail(trimmed, p_end + 1, max_chars=800)
    return ""


def _top_level_frame_calls(tail: str) -> List[str]:
    """Return raw `.frame(...)` calls attached directly to the root view (never inside `.toolbar { ... }` / `.overlay { ... }`)."""
    frames: List[str] = []
    i = 0
    n = len(tail)
    depth_b = 0
    while i < n:
        ch = tail[i]
        if ch == "{":
            depth_b += 1
            i += 1
            continue
        if ch == "}":
            depth_b = max(0, depth_b - 1)
            i += 1
            continue
        if depth_b == 0 and ch == ".":
            m = re.match(r"\.frame\s*\(", tail[i:])
            if m:
                open_idx = i + m.end() - 1
                _, close_idx = _extract_paren_block(tail, open_idx)
                if close_idx > open_idx:
                    frames.append(tail[i : close_idx + 1])
                    i = close_idx + 1
                    continue
        i += 1
    return frames


def _root_has_height_frame(body: str) -> bool:
    """Check whether the root view inside `body` has direct `.frame(minHeight:/idealHeight:/height:)`."""
    direct_frames = " ".join(_top_level_frame_calls(_root_modifier_tail(body)))
    return bool(_SWIFT_HEIGHT_FRAME_RE.search(direct_frames) or _SWIFT_FIXED_HEIGHT_FRAME_RE.search(direct_frames))


def _is_split_pane_divider(code: str, pos: int, brace_spans: Optional[List[Tuple[int, int]]] = None) -> bool:
    """Return True for a full-height vertical Divider() inside an HStack split-pane layout."""
    after = code[pos : min(len(code), pos + 80)]
    has_ignores_safe_area = bool(re.match(r"Divider\s*\(\s*\)\s*\.ignoresSafeArea\b", after))
    pairs = _enclosing_brace_span_pairs(code, pos, brace_spans=brace_spans)
    if not pairs:
        return False
    open_idx, _ = pairs[0]
    hdr_start = open_idx
    while hdr_start > 0 and code[hdr_start - 1] not in "{};":
        hdr_start -= 1
    best_header = code[hdr_start:open_idx]
    if not re.search(r"\bHStack\b(?:\s*\([^)]*\))?\s*$", best_header.strip()):
        return False
    return has_ignores_safe_area or bool(re.search(r"\bHStack\s*\([^)]*\bspacing\s*:\s*0(?:\.0)?\b", best_header))


_SWIFT_RGB_COLOR_RE = re.compile(
    r"\b(?:Color|NSColor|UIColor)\s*\(\s*(?:\.[A-Za-z]+\s*,\s*)?"
    r"red\s*:\s*([0-9]+(?:\.[0-9]+)?(?:\s*/\s*255(?:\.0)?)?)\s*,\s*"
    r"green\s*:\s*([0-9]+(?:\.[0-9]+)?(?:\s*/\s*255(?:\.0)?)?)\s*,\s*"
    r"blue\s*:\s*([0-9]+(?:\.[0-9]+)?(?:\s*/\s*255(?:\.0)?)?)"
    r"(?:\s*,\s*(?:opacity|alpha)\s*:\s*([0-9.]+))?\s*\)"
)


def _srgb_channel_lum(c: float) -> float:
    c = max(0.0, min(1.0, c))
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def _rgb_unit(raw: str) -> float:
    raw = raw.strip()
    if "/" in raw:
        num, den = raw.split("/", 1)
        return float(num.strip()) / float(den.strip())
    return float(raw)


def _swift_rgb_contrast_note(r_raw: str, g_raw: str, b_raw: str, alpha_raw: Optional[str] = None) -> str:
    try:
        r, g, b = _rgb_unit(r_raw), _rgb_unit(g_raw), _rgb_unit(b_raw)
        alpha = max(0.0, min(1.0, float(alpha_raw))) if alpha_raw is not None else 1.0
    except (ValueError, ZeroDivisionError):
        return ""

    def _contrast(bg: Tuple[float, float, float]) -> float:
        cr = r * alpha + bg[0] * (1.0 - alpha)
        cg = g * alpha + bg[1] * (1.0 - alpha)
        cb = b * alpha + bg[2] * (1.0 - alpha)
        fg_lum = 0.2126 * _srgb_channel_lum(cr) + 0.7152 * _srgb_channel_lum(cg) + 0.0722 * _srgb_channel_lum(cb)
        bg_lum = 0.2126 * _srgb_channel_lum(bg[0]) + 0.7152 * _srgb_channel_lum(bg[1]) + 0.0722 * _srgb_channel_lum(bg[2])
        return (max(fg_lum, bg_lum) + 0.05) / (min(fg_lum, bg_lum) + 0.05)

    c_light = _contrast((1.0, 1.0, 1.0))
    c_dark = _contrast((0x1C / 255.0, 0x1C / 255.0, 0x1E / 255.0))
    alpha_note = f", alpha={alpha:.2f}" if alpha < 1.0 else ""
    return f" (contrast vs light={c_light:.2f}:1, dark={c_dark:.2f}:1{alpha_note})"


def _unwrap_single_navstack_child(scope: str) -> Optional[str]:
    trimmed = _strip_closure_param_header(scope)
    m_nav = re.match(r"NavigationStack\s*(?:\([^)]*\))?\s*\{", trimmed)
    if not m_nav:
        return None
    open_b = m_nav.end() - 1
    inner, close_b = extract_brace_block(trimmed, open_b)
    if close_b <= open_b:
        return None
    # Reject if NavigationStack itself is followed by another sibling view expression.
    nav_tail = _extract_modifier_tail(trimmed, close_b + 1, max_chars=800)
    rem_after_nav = trimmed[close_b + 1 + len(nav_tail) :].strip()
    if rem_after_nav and not rem_after_nav.startswith("#"):
        return None
    inner_trim = _strip_closure_param_header(inner)
    if not inner_trim:
        return None
    # Verify inner has a single root view (no trailing unconsumed sibling statement after its modifier chain).
    child_tail = _root_modifier_tail(inner_trim)
    if not child_tail and not nav_tail:
        return inner_trim
    m_bare = re.match(r"([A-Za-z_][A-Za-z0-9_]*)(?:\.[A-Za-z_][A-Za-z0-9_]*)*\s*(?=\.)", inner_trim)
    end_pos = 0
    if m_bare and m_bare.group(1) not in _SWIFT_LEADING_KEYWORDS:
        end_pos = m_bare.end()
    else:
        fb = inner_trim.find("{")
        fp = inner_trim.find("(")
        if fb != -1 and (fp == -1 or fb < fp):
            _, end_pos = extract_brace_block(inner_trim, fb)
            end_pos += 1
        elif fp != -1:
            _, p_end = _extract_paren_block(inner_trim, fp)
            chk = _skip_ws_fwd(inner_trim, p_end + 1)
            if chk < len(inner_trim) and inner_trim[chk] == "{":
                _, b_end = extract_brace_block(inner_trim, chk)
                end_pos = b_end + 1
            else:
                end_pos = p_end + 1
    if end_pos > 0:
        consumed = _extract_modifier_tail(inner_trim, end_pos, max_chars=1600)
        rem = inner_trim[end_pos + len(consumed) :].strip()
        if rem and not rem.startswith("#"):
            return None
    return inner_trim


def _root_has_size_frame(body: str) -> Tuple[bool, bool]:
    """Return `(has_width, has_height)` for direct `.frame(...)` modifiers on the root view (unwrapping sole-child NavigationStack)."""
    direct_frames = " ".join(_top_level_frame_calls(_root_modifier_tail(body)))
    has_w = bool(_SWIFT_WIDTH_FRAME_RE.search(direct_frames))
    has_h = bool(_SWIFT_HEIGHT_FRAME_RE.search(direct_frames) or _SWIFT_FIXED_HEIGHT_FRAME_RE.search(direct_frames))
    if not (has_w and has_h):
        m_body = re.search(r"\bvar\s+body\s*:\s*some\s+View\s*\{", body)
        scope = extract_brace_block(body, m_body.end() - 1)[0] if m_body else body
        cur = _unwrap_single_navstack_child(scope)
        depth = 0
        while cur and depth < 2 and not (has_w and has_h):
            child_frames = " ".join(_top_level_frame_calls(_root_modifier_tail(cur)))
            has_w = has_w or bool(_SWIFT_WIDTH_FRAME_RE.search(child_frames))
            has_h = has_h or bool(_SWIFT_HEIGHT_FRAME_RE.search(child_frames) or _SWIFT_FIXED_HEIGHT_FRAME_RE.search(child_frames))
            cur = _unwrap_single_navstack_child(cur)
            depth += 1
    return has_w, has_h


_CLOSURE_PARAM_PREFIX_RE = re.compile(
    r"^\s*(?:\[[^\]]*\]\s*)?(?:\([^)]*\)|[A-Za-z_][A-Za-z0-9_,\s]*)\s+in\b\s*"
)


def _strip_closure_param_header(body: str) -> str:
    return _CLOSURE_PARAM_PREFIX_RE.sub("", body.strip(), count=1).strip()


def _unwrap_sheet_root_view_name(sheet_body: str) -> Optional[str]:
    """Extract the root custom view constructor name from a sheet body (skipping closure params, unwrapping NavigationStack/Group only)."""
    cur = _strip_closure_param_header(sheet_body)
    for _ in range(3):
        m_wrap = re.match(r"([A-Z][A-Za-z0-9_]*)\s*(?:\([^)]*\))?\s*\{", cur)
        if m_wrap and m_wrap.group(1) in _SWIFT_SHEET_WRAPPER_CONTAINERS:
            open_brace = m_wrap.end() - 1
            inner, _ = extract_brace_block(cur, open_brace)
            cur = _strip_closure_param_header(inner)
            continue
        m_ctor = re.match(r"([A-Z][A-Za-z0-9_]*)\s*\(", cur)
        if m_ctor:
            cname = m_ctor.group(1)
            if cname not in _SWIFT_NON_VIEW_CTORS:
                return cname
        return None
    return None


def _has_enclosing_count_guard(code: str, target_pos: int) -> bool:
    """Require a `.count >= 2` (or `> 1`) guard to actually enclose `target_pos`."""
    for m in re.finditer(r"\bif\s+([^{]+)\{", code[:target_pos]):
        cond = m.group(1)
        gm = _SWIFT_SEGMENT_GUARD_RE.search(cond)
        if not gm:
            continue
        threshold = int(gm.group(1))
        op = ">=" if ">=" in gm.group(0) else ">"
        if not ((op == ">=" and threshold >= 2) or (op == ">" and threshold >= 1)):
            continue
        _, close_b = extract_brace_block(code, m.end() - 1)
        if m.end() <= target_pos <= close_b:
            return True
    return False


def _extract_swift_local_view_members(code: str) -> Dict[str, str]:
    members: Dict[str, str] = {}
    for m in _SWIFT_LOCAL_VIEW_MEMBER_RE.finditer(code):
        name = m.group(1) or m.group(2)
        body, _ = extract_brace_block(code, m.end() - 1)
        if name and body:
            members[name] = body
    return members


def _extract_paren_block(text: str, open_idx: int) -> Tuple[str, int]:
    if open_idx < 0 or open_idx >= len(text) or text[open_idx] != "(":
        return "", open_idx
    depth = 0
    in_str = False
    esc = False
    for idx in range(open_idx, len(text)):
        ch = text[idx]
        if in_str:
            if esc:
                esc = False
            elif ch == "\\":
                esc = True
            elif ch == '"':
                in_str = False
            continue
        if ch == '"':
            in_str = True
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth == 0:
                return text[open_idx + 1 : idx], idx
    return "", open_idx


def _extract_modifier_tail(code: str, start_idx: int, max_chars: int = 360) -> str:
    """Capture chained `.modifier(...)` or `.modifier { ... }` calls immediately following a view closing brace (skipping `#if`/`#endif` lines)."""
    pos = start_idx
    n = len(code)
    collected: List[str] = []
    while pos < n and len("".join(collected)) < max_chars:
        ws_end = pos
        while ws_end < n and code[ws_end] in " \t\r\n":
            ws_end += 1
        # Allow preprocessor lines (`#if os(macOS)`, `#endif`, etc.) inside modifier chains
        if ws_end < n and code[ws_end] == "#":
            eol = code.find("\n", ws_end)
            next_pos = n if eol == -1 else eol + 1
            collected.append(code[pos:next_pos])
            pos = next_pos
            continue
        if ws_end < n and code[ws_end] == ".":
            m = re.match(r"\.[A-Za-z_][A-Za-z0-9_]*", code[ws_end:])
            if not m:
                break
            after = ws_end + len(m.group(0))
            if after < n and code[after] == "(":
                _, close_idx = _extract_paren_block(code, after)
                if close_idx <= after:
                    break
                end_pos = close_idx + 1
                chk = end_pos
                while chk < n and code[chk] in " \t":
                    chk += 1
                if chk < n and code[chk] == "{":
                    _, b_end = extract_brace_block(code, chk)
                    end_pos = b_end + 1
                collected.append(code[pos:end_pos])
                pos = end_pos
                continue
            # Handle paren-less trailing-closure modifiers like `.overlay { ... }` / `.background { ... }`
            chk = after
            while chk < n and code[chk] in " \t":
                chk += 1
            if chk < n and code[chk] == "{":
                _, b_end = extract_brace_block(code, chk)
                if b_end > chk:
                    collected.append(code[pos : b_end + 1])
                    pos = b_end + 1
                    continue
            collected.append(code[pos:after])
            pos = after
            continue
        break
    return "".join(collected)


_SWIFT_PRESENTATION_NAMES = frozenset(
    {"fileImporter", "fileExporter", "sheet", "popover", "confirmationDialog"}
)
_SWIFT_PRESENTATION_MOD_RE = re.compile(
    r"\.(fileImporter|fileExporter|sheet|popover|confirmationDialog)\s*\("
)
_SWIFT_DETACHED_CLOSURE_MOD_RE = re.compile(
    r"\.(?:sheet|popover|confirmationDialog|contextMenu|alert)\s*(?:\(|\{)"
)
_SWIFT_CHAIN_MOD_RE = re.compile(r"\.([A-Za-z_][A-Za-z0-9_]*)")
_SWIFT_BUTTON_START_RE = re.compile(r"(?<![.\w])Button\s*(?:\(|\{)")


def _skip_ws_and_preproc(code: str, pos: int) -> int:
    n = len(code)
    while pos < n:
        if code[pos] in " \t\r\n":
            pos += 1
            continue
        if code[pos] == "#":
            eol = code.find("\n", pos)
            pos = n if eol == -1 else eol + 1
            continue
        break
    return pos


def _step_over_modifier_call(code: str, dot_pos: int) -> Optional[Tuple[str, int]]:
    """Given `dot_pos` pointing at `.`, return `(modifier_name, end_pos)` for one chained modifier call."""
    n = len(code)
    if dot_pos >= n or code[dot_pos] != ".":
        return None
    m = _SWIFT_CHAIN_MOD_RE.match(code, dot_pos)
    if not m:
        return None
    name = m.group(1)
    pos = m.end()
    chk = pos
    while chk < n and code[chk] in " \t":
        chk += 1
    if chk < n and code[chk] == "(":
        _, close_p = _extract_paren_block(code, chk)
        if close_p <= chk:
            return None
        pos = close_p + 1
        while True:
            after_ws = _skip_ws_fwd(code, pos)
            if after_ws < n and code[after_ws] == "{":
                _, close_b = extract_brace_block(code, after_ws)
                if close_b <= after_ws:
                    break
                pos = close_b + 1
                while True:
                    lbl_ws = _skip_ws_fwd(code, pos)
                    lm = re.match(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*\{", code[lbl_ws:])
                    if not lm:
                        break
                    lopen = lbl_ws + lm.end() - 1
                    _, close_lb = extract_brace_block(code, lopen)
                    if close_lb <= lopen:
                        break
                    pos = close_lb + 1
                break
            break
        return name, pos
    if chk < n and code[chk] == "{":
        _, close_b = extract_brace_block(code, chk)
        if close_b > chk:
            return name, close_b + 1
    return name, pos


def _blank_modal_and_menu_closures(body: str) -> str:
    """Blank out detached modal/menu modifier closures (`.sheet`, `.popover`, `.confirmationDialog`, `.contextMenu`, `.alert`)."""
    out = list(body)
    for m in _SWIFT_DETACHED_CLOSURE_MOD_RE.finditer(body):
        step = _step_over_modifier_call(body, m.start())
        if step is None:
            continue
        _, end_pos = step
        for idx in range(m.start(), min(len(out), end_pos)):
            if out[idx] != "\n":
                out[idx] = " "
    return "".join(out)


def _check_mochie_swiftui_rules(
    code: str,
    raw_lines: List[str],
    file_str: str,
    platform: str,
    findings: List[Finding],
    *,
    module_views: Optional[Dict[str, str]] = None,
) -> None:
    """Cross-struct SwiftUI AST rules preventing collapsed sheets, nested scroll forms, dynamic segmented pickers, and missing .help tooltips."""
    local_views = extract_swift_view_structs(code)
    all_views: Dict[str, str] = {}
    if module_views:
        all_views.update(module_views)
    all_views.update(local_views)

    # 1. Unified SWIFT-SHEET-FRAME (macOS only; checks both width & height, unwraps NavigationStack/Group only, never duplicates SDK-003)
    if platform == "macos":
        for m in re.finditer(r"\.sheet\s*\(", code):
            line_no = line_at_offset(code, m.start())
            if has_allow_comment(raw_lines, line_no, "SWIFT-SHEET-FRAME", aliases=("unsized-sheet",)):
                continue
            open_paren = m.end() - 1
            args_text, close_paren = _extract_paren_block(code, open_paren)
            sheet_body = ""
            chk = _skip_ws_fwd(code, close_paren + 1)
            if chk < len(code) and code[chk] == "{":
                sheet_body, _ = extract_brace_block(code, chk)
            else:
                cm = re.search(r"\bcontent\s*:\s*\{", args_text)
                if cm:
                    sheet_body, _ = extract_brace_block(args_text, cm.end() - 1)
            if not sheet_body:
                continue
            has_w_direct, has_h_direct = _root_has_size_frame(sheet_body)
            child_bodies: List[str] = []
            child_names: List[str] = []
            root_cname = _unwrap_sheet_root_view_name(sheet_body)
            if root_cname and root_cname in all_views:
                child_bodies.append(all_views[root_cname])
                child_names.append(root_cname)
            has_w_child = any(_root_has_size_frame(cb)[0] for cb in child_bodies)
            has_h_child = any(_root_has_size_frame(cb)[1] for cb in child_bodies)
            has_width = has_w_direct or has_w_child
            has_height = has_h_direct or has_h_child
            has_scroll = bool(
                SCROLL_CONTAINER_RE.search(sheet_body)
                or any(SCROLL_CONTAINER_RE.search(cb) for cb in child_bodies)
            )
            missing_width = has_scroll and not has_width
            if not has_height or missing_width:
                via = f" (via {', '.join(child_names[:2])})" if child_names else ""
                scroll_note = " wrapping List/Form/ScrollView" if has_scroll else ""
                missing_dims = (
                    "width and height" if (missing_width and not has_height)
                    else ("width" if missing_width else "height")
                )
                findings.append(
                    make_finding(
                        "SWIFT-SHEET-FRAME",
                        f"macOS .sheet{scroll_note}{via} lacks explicit {missing_dims} (minWidth/idealWidth/minHeight/idealHeight) in .frame(...) and risks collapsing.",
                        path=file_str,
                        line=line_no,
                        snippet=m.group(0) + (child_names[0] if child_names else ""),
                    )
                )

    # 2. SWIFT-NESTED-SCROLL-FORM (per-struct local_members, mask nested modals, follow 1-hop child structs)
    struct_scopes: List[Tuple[int, str]] = []
    for sm in _SWIFT_VIEW_STRUCT_RE.finditer(code):
        sbody, _ = extract_brace_block(code, sm.end() - 1)
        if sbody:
            struct_scopes.append((sm.end(), sbody))
    if not struct_scopes:
        struct_scopes = [(0, code)]

    for scope_offset, scope_body in struct_scopes:
        local_members = _extract_swift_local_view_members(scope_body)
        for m in re.finditer(r"\bScrollView\b(?:\s*\([^)]*\))?\s*\{", scope_body):
            abs_start = scope_offset + m.start()
            line_no = line_at_offset(code, abs_start)
            if has_allow_comment(raw_lines, line_no, "SWIFT-NESTED-SCROLL-FORM"):
                continue
            scroll_body, _ = extract_brace_block(scope_body, m.end() - 1)
            if not scroll_body:
                continue
            sanitized_scroll = _blank_modal_closures(scroll_body)
            nested = bool(_SWIFT_GROUPED_FORM_RE.search(sanitized_scroll))
            via = ""
            if not nested:
                for ident in re.findall(r"\b([a-z_][A-Za-z0-9_]*)\b", sanitized_scroll):
                    mbody = local_members.get(ident)
                    if mbody and _SWIFT_GROUPED_FORM_RE.search(_blank_modal_closures(mbody)):
                        nested = True
                        via = f" via '{ident}'"
                        break
            if not nested:
                for cname in re.findall(r"\b([A-Z][A-Za-z0-9_]*)\s*\(", sanitized_scroll):
                    if cname in _SWIFT_NON_VIEW_CTORS:
                        continue
                    cbody = all_views.get(cname)
                    if cbody and _SWIFT_GROUPED_FORM_RE.search(_blank_modal_closures(cbody)):
                        nested = True
                        via = f" via '{cname}'"
                        break
            if nested:
                findings.append(
                    make_finding(
                        "SWIFT-NESTED-SCROLL-FORM",
                        f"ScrollView wraps a grouped Form{via}; remove outer ScrollView because Form(.grouped) already scrolls.",
                        path=file_str,
                        line=line_no,
                        snippet=m.group(0),
                    )
                )

    # 3. SWIFT-SEGMENTED-CONDITIONAL (strip strings; require enclosing `.count >= 2` guard)
    for m in re.finditer(r"\bPicker\s*\(", code):
        line_no = line_at_offset(code, m.start())
        if has_allow_comment(raw_lines, line_no, "SWIFT-SEGMENTED-CONDITIONAL"):
            continue
        open_paren = m.end() - 1
        _, close_paren = _extract_paren_block(code, open_paren)
        chk = close_paren + 1
        while chk < len(code) and code[chk] in " \t\r\n":
            chk += 1
        if chk >= len(code) or code[chk] != "{":
            continue
        picker_body, b_end = extract_brace_block(code, chk)
        mod_tail = _extract_modifier_tail(code, b_end + 1)
        if not re.search(r"\.pickerStyle\s*\(\s*\.segmented\s*\)", mod_tail):
            continue
        if not _SWIFT_COND_IF_RE.search(_strip_string_literals(picker_body)):
            continue
        if _has_enclosing_count_guard(code, m.start()):
            continue
        findings.append(
            make_finding(
                "SWIFT-SEGMENTED-CONDITIONAL",
                "Segmented Picker contains conditional `if` branches without an outer count >= 2 guard.",
                path=file_str,
                line=line_no,
                snippet=picker_body.strip().splitlines()[0][:80] if picker_body.strip() else "Picker(.segmented)",
            )
        )

    # 4. SWIFT-ICON-BUTTON-HELP (macOS only, warning; handle Button(role:) { action } without label:)
    if platform == "macos":
        for m in re.finditer(r"\bButton\s*(?:\(|\{)", code):
            line_no = line_at_offset(code, m.start())
            if has_allow_comment(raw_lines, line_no, "SWIFT-ICON-BUTTON-HELP"):
                continue
            label_body = ""
            end_after = m.end()
            if code[m.end() - 1] == "(":
                args_text, close_paren = _extract_paren_block(code, m.end() - 1)
                chk = _skip_ws_fwd(code, close_paren + 1)
                if chk < len(code) and code[chk] == "{":
                    first_body, first_end = extract_brace_block(code, chk)
                    rest = code[first_end + 1 :]
                    lm = re.match(r"\s*label\s*:\s*\{", rest)
                    if lm:
                        lstart = first_end + 1 + lm.end() - 1
                        label_body, b_end = extract_brace_block(code, lstart)
                        end_after = b_end + 1
                    elif re.search(r"\baction\s*:", args_text):
                        label_body = first_body
                        end_after = first_end + 1
                    else:
                        continue
                else:
                    continue
            else:
                _, act_end = extract_brace_block(code, m.end() - 1)
                rest = code[act_end + 1 :]
                lm = re.match(r"\s*label\s*:\s*\{", rest)
                if not lm:
                    continue
                lstart = act_end + 1 + lm.end() - 1
                label_body, b_end = extract_brace_block(code, lstart)
                end_after = b_end + 1
            if not label_body:
                continue
            mod_tail = _extract_modifier_tail(code, end_after)
            has_sf_symbol = bool(re.search(r"\bImage\s*\(\s*systemName\s*:", label_body))
            is_icon_only_style = bool(re.search(r"\.labelStyle\s*\(\s*\.iconOnly\s*\)", mod_tail))
            has_text = bool(
                re.search(r"\bText\s*\(", label_body)
                or (re.search(r"\bLabel\s*\{", label_body) and not is_icon_only_style)
            )
            has_icon_only_label = bool(
                (re.search(r"\bLabel\s*\([^)]*systemImage\s*:", label_body) or re.search(r"\bLabel\s*\{", label_body))
                and is_icon_only_style
            )
            if not ((has_sf_symbol and not has_text) or has_icon_only_label):
                continue
            if re.search(r"\.help\s*\(", mod_tail):
                continue
            snippet = (raw_lines[line_no - 1].strip()[:80] if 1 <= line_no <= len(raw_lines) else "") or "Button"
            findings.append(
                make_finding(
                    "SWIFT-ICON-BUTTON-HELP",
                    "macOS icon-only Button lacks `.help(...)` tooltip.",
                    path=file_str,
                    line=line_no,
                    snippet=snippet,
                    severity="warning",
                )
            )

    # 5. SWIFT-STACKED-PRESENTATION (SwiftUI macOS & iOS)
    visited_pres_pos: Set[int] = set()
    for m in _SWIFT_PRESENTATION_MOD_RE.finditer(code):
        start_pos = m.start()
        if start_pos in visited_pres_pos:
            continue
        chain: List[Tuple[str, int, int]] = []
        cur_pos = start_pos
        while cur_pos < len(code):
            step = _step_over_modifier_call(code, cur_pos)
            if step is None:
                break
            mod_name, end_pos = step
            if mod_name in _SWIFT_PRESENTATION_NAMES:
                visited_pres_pos.add(cur_pos)
                chain.append((mod_name, cur_pos, line_at_offset(code, cur_pos)))
            nxt = _skip_ws_and_preproc(code, end_pos)
            if nxt < len(code) and code[nxt] == ".":
                cur_pos = nxt
            else:
                break
        if len(chain) >= 2:
            first_line = chain[0][2]
            second_line = chain[1][2]
            if has_allow_comment(raw_lines, first_line, "SWIFT-STACKED-PRESENTATION") or has_allow_comment(
                raw_lines, second_line, "SWIFT-STACKED-PRESENTATION"
            ):
                continue
            summary = ", ".join(f".{name} (L{ln})" for name, _, ln in chain)
            findings.append(
                make_finding(
                    "SWIFT-STACKED-PRESENTATION",
                    f"Multiple presentation modifiers chained on the same SwiftUI view ({summary}); isolate each onto a sibling .background anchor node or unify via .sheet(item:)/single enum.",
                    path=file_str,
                    line=second_line,
                    snippet=f".{chain[0][0]}(...) + .{chain[1][0]}(...)",
                )
            )

    # 6. SWIFT-NESTED-BUTTON (SwiftUI macOS & iOS)
    for m in _SWIFT_BUTTON_START_RE.finditer(code):
        prefix = code[max(0, m.start() - 16) : m.start()].rstrip()
        if prefix.endswith(("func", "struct", "class", "enum", "extension", "protocol", "typealias")):
            continue
        line_no = line_at_offset(code, m.start())
        if has_allow_comment(raw_lines, line_no, "SWIFT-NESTED-BUTTON"):
            continue
        label_body = ""
        label_start = -1
        if code[m.end() - 1] == "(":
            args_text, close_paren = _extract_paren_block(code, m.end() - 1)
            chk = _skip_ws_fwd(code, close_paren + 1)
            if chk < len(code) and code[chk] == "{":
                first_body, first_end = extract_brace_block(code, chk)
                rest_start = _skip_ws_fwd(code, first_end + 1)
                lm = re.match(r"label\s*:\s*\{", code[rest_start:])
                if lm:
                    lopen = rest_start + lm.end() - 1
                    label_body, _ = extract_brace_block(code, lopen)
                    label_start = lopen + 1
                elif re.search(r"\baction\s*:", args_text):
                    label_body = first_body
                    label_start = chk + 1
            else:
                lm = re.search(r"\blabel\s*:\s*\{", args_text)
                if lm:
                    lopen_in_args = lm.end() - 1
                    label_body, _ = extract_brace_block(args_text, lopen_in_args)
                    label_start = m.end() + lopen_in_args + 1
        else:
            _, act_end = extract_brace_block(code, m.end() - 1)
            rest_start = _skip_ws_fwd(code, act_end + 1)
            lm = re.match(r"label\s*:\s*\{", code[rest_start:])
            if lm:
                lopen = rest_start + lm.end() - 1
                label_body, _ = extract_brace_block(code, lopen)
                label_start = lopen + 1
        if not label_body:
            continue
        sanitized_label = _blank_modal_and_menu_closures(label_body)
        inner_hit = _SWIFT_BUTTON_START_RE.search(sanitized_label)
        if inner_hit:
            inner_line = line_at_offset(code, label_start + inner_hit.start())
            if has_allow_comment(raw_lines, inner_line, "SWIFT-NESTED-BUTTON"):
                continue
            code_lines = code.splitlines()
            snippet = (code_lines[inner_line - 1].strip()[:80] if 1 <= inner_line <= len(code_lines) else "") or "Button(...)"
            findings.append(
                make_finding(
                    "SWIFT-NESTED-BUTTON",
                    "Nested Button inside another Button's label closure breaks hit-testing and accessibility; move the secondary action into a sibling row outside the outer Button.",
                    path=file_str,
                    line=inner_line,
                    snippet=snippet,
                )
            )


def analyze_swift_with_meta(
    path: Path,
    source: str,
    *,
    platform: str = "macos",
    mask_platform_branches: bool = False,
    extra_token_prefixes: Sequence[str] = (),
    module_views: Optional[Dict[str, str]] = None,
) -> Tuple[List[Finding], Dict[str, Any]]:
    """Analyze a Swift source file for Tier 1 scar rules and return `(findings, metadata)`."""
    findings: List[Finding] = []
    file_str = str(path)
    token_prefixes = merge_token_prefixes(SWIFT_TOKEN_PREFIXES, extra_token_prefixes)

    # Generated/DS.swift is verified by Tier 0 SHA-256 lock, not scanned as UI consumer code
    if generated_source("swift", path):
        return findings, {"parser_backend": get_parser_backend()}

    if mask_platform_branches:
        source = _mask_inactive_platform_branches(source, platform)

    root, source_bytes, backend = parse_source("swift", source)
    source_lines = source.splitlines()
    raw_lines = comment_only_lines(source, ext=path.suffix or ".swift")

    if root is not None:
        code = strip_comments_from_tree(root, source_bytes, {"comment", "multiline_comment"})
    else:
        code = strip_c_comments(source, nested_block=True, language="swift")

    # Mask Swift string literals once before ALL structural/chrome/HIG/layout regexes.
    # Keep unmasked `code` strictly for TOK-002 quoted hex literals and OPT-003 placeholder literals.
    code_no_strings = _mask_swift_string_literals(code)
    brace_spans = _build_brace_spans(code_no_strings)
    line_offsets: List[int] = [0]
    for idx_ch, ch in enumerate(code_no_strings):
        if ch == "\n":
            line_offsets.append(idx_ch + 1)

    local_consts = _extract_local_constants(code_no_strings, root=root, source_bytes=source_bytes)
    scoped_consts = _extract_scoped_constants(code_no_strings, file_consts=local_consts, brace_spans=brace_spans)

    macos = platform == "macos"

    # SDK-001: AppKit window chrome (narrowed to genuine custom-window-chrome anti-patterns)
    if macos:
        panel_names = _non_activating_nspanel_names(code_no_strings)
        chrome_matches = list(APPKIT_WINDOW_CHROME_RE.finditer(code_no_strings))
        for m in APPKIT_HOSTING_VIEW_RE.finditer(code_no_strings):
            if not _is_in_nspanel_overlay_scope(code_no_strings, m.start(), panel_names, brace_spans=brace_spans):
                chrome_matches.append(m)
        chrome_matches.sort(key=lambda m: m.start())
        seen_chrome_lines: set[int] = set()
        for m in chrome_matches:
            line_no = line_at_offset(code_no_strings, m.start())
            if line_no in seen_chrome_lines:
                continue
            if not has_allow_comment(raw_lines, line_no, "chrome-native", aliases=CHROME_NATIVE_ALLOW_ALIASES):
                seen_chrome_lines.add(line_no)
                findings.append(
                    make_finding(
                        "SDK-001",
                        f"Hand-rolled AppKit chrome '{m.group(0)}' forbidden in pure SwiftUI targets (or document with '// faber-allow: chrome-native <reason>').",
                        path=file_str,
                        line=line_no,
                        snippet=source_lines[line_no - 1] if line_no <= len(source_lines) else m.group(0),
                    )
                )

        # Also catch aliased standardWindowButton hiding (`let close: NSButton? = w.standardWindowButton(.closeButton); close?.isHidden = true`),
        # scoped strictly to the enclosing block/function so unrelated later functions never collide.
        for bm in re.finditer(
            r"\b(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::[^=]+)?=\s*[^\n;{}]*\bstandardWindowButton\s*\(",
            code_no_strings,
        ):
            bvar = bm.group(1)
            b_scopes = _enclosing_brace_scopes(code_no_strings, bm.start(), brace_spans=brace_spans)
            if b_scopes:
                scope_text = b_scopes[0]
                scope_start = code_no_strings.find(scope_text)
                rel_offset = bm.end() - scope_start if scope_start != -1 else 0
                search_region = scope_text[max(0, rel_offset) :]
                base_pos = (scope_start + max(0, rel_offset)) if scope_start != -1 else bm.end()
            else:
                search_region = code_no_strings[bm.end() :]
                base_pos = bm.end()
            for hm in re.finditer(
                rf"\b{re.escape(bvar)}\s*[?!]?\.\s*(?:isHidden\s*=\s*true|removeFromSuperview\s*\()",
                search_region,
            ):
                line_no = line_at_offset(code_no_strings, base_pos + hm.start())
                if line_no in seen_chrome_lines:
                    continue
                if not has_allow_comment(raw_lines, line_no, "chrome-native", aliases=CHROME_NATIVE_ALLOW_ALIASES):
                    seen_chrome_lines.add(line_no)
                    findings.append(
                        make_finding(
                            "SDK-001",
                            f"Hand-rolled AppKit chrome '{hm.group(0)}' hides native standardWindowButton (or document with '// faber-allow: chrome-native <reason>').",
                            path=file_str,
                            line=line_no,
                            snippet=source_lines[line_no - 1] if line_no <= len(source_lines) else hm.group(0),
                        )
                    )

        _check_fake_traffic_lights(code_no_strings, raw_lines, file_str, findings, unmasked_code=code)

    # SDK-003: iOS grouped chrome / toolbarBackground override on macOS
    for m in IOS_CHROME_ON_MACOS_RE.finditer(code_no_strings) if macos else ():
        line_no = line_at_offset(code_no_strings, m.start())
        findings.append(
            make_finding(
                "SDK-003",
                f"Forbidden iOS grouped chrome or Liquid Glass override '{m.group(0)}'.",
                path=file_str,
                line=line_no,
                snippet=m.group(0),
            )
        )

    # High-severity Apple HIG rules ported from audit_apple.py
    _check_apple_hig_rules(
        path,
        code_no_strings,
        raw_lines,
        local_consts,
        file_str,
        findings,
        macos=macos,
        token_prefixes=token_prefixes,
        scoped_consts=scoped_consts,
        line_offsets=line_offsets,
    )

    # TOK-001: Laundering containers (e.g. StudioMetrics)
    _check_laundering_containers(code_no_strings, file_str, findings, root=root, source_bytes=source_bytes, extra_token_prefixes=extra_token_prefixes)

    # TOK-001: Multiline layout calls, constant folding, indirect local constants, token arithmetic
    if root is not None:
        calls: List[CallExpr] = extract_calls_from_tree(
            root, source_bytes, SWIFT_LAYOUT_CALLEES, {"call_expression"}, language="swift"
        )
        if not calls:
            calls = extract_balanced_calls(code_no_strings, SWIFT_LAYOUT_CALLEES)
    else:
        calls = extract_balanced_calls(code_no_strings, SWIFT_LAYOUT_CALLEES)

    for call in calls:
        args = split_top_level_args(call.args_text)
        if not args:
            continue
        active_consts = _consts_for_line(call.start_line, code_no_strings, local_consts, scoped_consts, line_offsets)
        for arg in args:
            # Special case: .font(.system(size: 14))
            if call.callee == ".font":
                m_sys = SYSTEM_FONT_SIZE_CALL_RE.search(arg.strip())
                if m_sys:
                    size_expr = m_sys.group(1).strip()
                    folded_sz = try_fold_numeric_expr(size_expr, active_consts)
                    font_issue = evaluate("swift-font", has_token_arithmetic(size_expr, token_prefixes),
                                          folded_sz is not None)
                    if font_issue == 1:
                        findings.append(
                            make_finding(
                                "TOK-001",
                                f"Token arithmetic '{size_expr}' inside .font(.system(size:)) is forbidden.",
                                path=file_str,
                                line=call.start_line,
                                snippet=f"{call.callee}({arg})",
                            )
                        )
                        continue
                    if font_issue == 2:
                        findings.append(
                            make_finding(
                                "TOK-001",
                                f"Raw magic font size '{size_expr}' (={folded_sz:g}) in .font(.system(size:)) violates zero-magic-number policy.",
                                path=file_str,
                                line=call.start_line,
                                snippet=f"{call.callee}({arg})",
                            )
                        )
                        continue

            if ":" in arg:
                label, val_expr = arg.split(":", 1)
                label = label.strip()
                val_expr = val_expr.strip()
                if label not in SWIFT_NUMERIC_ARG_LABELS and call.callee not in {".padding", ".cornerRadius", ".lineSpacing"}:
                    continue
            else:
                label = ""
                val_expr = arg.strip()
                if val_expr.startswith(".") or val_expr in {".infinity", "CGFloat.infinity"}:
                    continue
                if call.callee in {"VStack", "HStack", "LazyVStack", "LazyHStack", "Grid"}:
                    continue

            if val_expr in {".infinity", "CGFloat.infinity", "nil"}:
                continue

            folded = try_fold_numeric_expr(val_expr, active_consts)
            is_extra_tok = any(p in val_expr for p in extra_token_prefixes if isinstance(p, str) and p.strip())
            # Exempt exact `0` for axis offsets and flush SwiftUI stacks (`VStack/HStack/LazyVStack/LazyHStack(spacing: 0)`)
            # via the existing `axis` flag so the formally-proved `token_source` postcondition remains intact.
            zero_exempt_axis = label in {"x", "y"} or (
                label == "spacing" and call.callee in {"VStack", "HStack", "LazyVStack", "LazyHStack"}
            )
            issue = evaluate("token-source", has_token_arithmetic(val_expr, token_prefixes),
                             bool(LAUNDERING_CONTAINER_RE.search(val_expr)) and not is_extra_tok,
                             any(p in val_expr for p in token_prefixes), folded is not None,
                             folded == 0, zero_exempt_axis)
            if issue == 1:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Token arithmetic '{val_expr}' inside {call.callee}(...) is forbidden; define an explicit semantic token.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
                    )
                )
                continue

            if issue == 2:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Laundered metric reference '{val_expr}' inside {call.callee}(...) is forbidden; use Generated/DS tokens.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
                    )
                )
                continue

            if issue == 3:
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw/folded numeric literal '{val_expr}' (={folded:g}) in {call.callee}(...) violates zero-magic-number policy.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
                    )
                )

    # TOK-002: Raw hex colors (Color/NSColor/UIColor) & hardcoded blue focus rings
    _color_mod_before_re = re.compile(r"\.\s*(foregroundStyle|foregroundColor|tint|stroke)\s*$")
    _color_wrapper_before_re = re.compile(r"(?:^|[^A-Za-z0-9_.])(?:Color|NSColor|UIColor)\s*$")

    def _color_modifier_hint(src: str, pos: int) -> str:
        depth = 0
        i = pos - 1
        while i >= 0:
            ch = src[i]
            if ch in "{};":
                return ""
            if ch == '"':
                i -= 1
                while i >= 0:
                    if src[i] == '"' and (i == 0 or src[i - 1] != "\\"):
                        break
                    i -= 1
                i -= 1
                continue
            if ch == ")":
                depth += 1
            elif ch == "(":
                if depth == 0:
                    prefix = src[max(0, i - 64) : i]
                    mod_m = _color_mod_before_re.search(prefix)
                    if mod_m:
                        return f" (in modifier '{mod_m.group(1)}')"
                    if _color_wrapper_before_re.search(prefix):
                        i -= 1
                        continue
                    return ""
                depth -= 1
            i -= 1
        return ""

    if not is_token_definition_file(path, source):
        seen_hex_locs: Set[Tuple[int, str]] = set()
        for m in re.finditer(r"(?:Color|NSColor|UIColor)\s*\(\s*hex\s*:|0x[0-9a-fA-F]{6,8}\b", code_no_strings):
            if is_non_color_hex_literal(code_no_strings, m.start(), m.end(), m.group(0)):
                continue
            line_no = line_at_offset(code_no_strings, m.start())
            key = (line_no, m.group(0))
            if key in seen_hex_locs:
                continue
            seen_hex_locs.add(key)
            mod_note = _color_modifier_hint(code_no_strings, m.start())
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw hex color literal '{m.group(0)}'{mod_note} forbidden; use semantic DS color tokens.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )
        for m in re.finditer(r'"#[0-9a-fA-F]{3,8}"', code):
            if is_non_color_hex_literal(code, m.start(), m.end(), m.group(0)):
                continue
            line_no = line_at_offset(code, m.start())
            key = (line_no, m.group(0))
            if key in seen_hex_locs:
                continue
            seen_hex_locs.add(key)
            mod_note = _color_modifier_hint(code, m.start())
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw hex color literal '{m.group(0)}'{mod_note} forbidden; use semantic DS color tokens.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )
        for m in _SWIFT_RGB_COLOR_RE.finditer(code_no_strings):
            line_no = line_at_offset(code_no_strings, m.start())
            if has_allow_comment(raw_lines, line_no, "TOK-002", aliases=("raw-color", "color.semantic", "macos.color.semantic")):
                continue
            key = (line_no, m.group(0))
            if key in seen_hex_locs:
                continue
            seen_hex_locs.add(key)
            contrast_note = _swift_rgb_contrast_note(m.group(1), m.group(2), m.group(3), m.group(4))
            mod_note = _color_modifier_hint(code_no_strings, m.start())
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw RGB color literal '{m.group(0)}'{mod_note}{contrast_note} forbidden; use semantic DS color tokens.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )
    for m in re.finditer(r"\.overlay\s*\([^)]*Color\.blue|\.border\s*\(\s*Color\.blue", code_no_strings):
        line_no = line_at_offset(code_no_strings, m.start())
        findings.append(
            make_finding(
                "TOK-002",
                "Hardcoded Color.blue focus/border ring forbidden; use semantic focus elevation token.",
                path=file_str,
                line=line_no,
                snippet=m.group(0),
            )
        )

    # TOK-003: Stray hairline dividers (exempt native menu separators and HStack split-pane dividers)
    for m in re.finditer(r"\bDivider\s*\(\s*\)|\bNSBox\s*\([^)]*\.separator", code_no_strings):
        if m.group(0).startswith("Divider") and (
            _is_in_swiftui_menu_scope(code_no_strings, m.start(), brace_spans=brace_spans)
            or _is_split_pane_divider(code_no_strings, m.start(), brace_spans=brace_spans)
        ):
            continue
        line_no = line_at_offset(code_no_strings, m.start())
        if not has_allow_comment(raw_lines, line_no, "semantic-separator"):
            findings.append(
                make_finding(
                    "TOK-003",
                    f"Stray hairline divider '{m.group(0)}' forbidden without '// faber-allow: semantic-separator'.",
                    path=file_str,
                    line=line_no,
                    snippet=m.group(0),
                )
            )

    # TOK-004 & OPT-002
    _check_icon_buttons_and_parity(code_no_strings, file_str, findings)

    # OPT-003: Placeholder strings (use AST string literals when tree-sitter is active)
    if root is not None:
        str_lits = extract_string_literals_from_tree(
            root, source_bytes, {"line_string_literal", "multi_line_string_literal"}
        )
        if str_lits:
            for line_no, lit, start_b, end_b in str_lits:
                if not has_placeholder_copy(lit):
                    continue
                line_start_b = source_bytes.rfind(b"\n", 0, start_b) + 1
                line_end_b = source_bytes.find(b"\n", end_b)
                if line_end_b == -1:
                    line_end_b = len(source_bytes)
                before = source_bytes[line_start_b:start_b].decode("utf-8", errors="replace")
                after = source_bytes[end_b:line_end_b].decode("utf-8", errors="replace")
                if not evaluate("swift-placeholder",
                                is_hotkey_unassigned_context(source_lines, line_no, lit, col_start=len(before)),
                                has_allow_comment(raw_lines, line_no, "OPT-003", aliases=("status.placeholder",)),
                                bool(SANITIZER_CALL_BEFORE_RE.search(before) or SANITIZER_AFTER_RE.search(after))):
                    continue
                if re.search(r"\bcomment\s*:\s*$", before):
                    continue
                findings.append(
                    make_finding(
                        "OPT-003",
                        f"Forbidden placeholder identity string {lit} found in SwiftUI view.",
                        path=file_str,
                        line=line_no,
                        snippet=lit,
                    )
                )
        else:
            for line_no, lit in find_placeholders(code):
                if has_allow_comment(raw_lines, line_no, "OPT-003", aliases=("status.placeholder",)):
                    continue
                if 1 <= line_no <= len(source_lines) and re.search(r"\bcomment\s*:\s*" + re.escape(lit), source_lines[line_no - 1]):
                    continue
                findings.append(
                    make_finding(
                        "OPT-003",
                        f"Forbidden placeholder identity string {lit} found in SwiftUI view.",
                        path=file_str,
                        line=line_no,
                        snippet=lit,
                    )
                )
    else:
        for line_no, lit in find_placeholders(code):
            if has_allow_comment(raw_lines, line_no, "OPT-003", aliases=("status.placeholder",)):
                continue
            if 1 <= line_no <= len(source_lines) and re.search(r"\bcomment\s*:\s*" + re.escape(lit), source_lines[line_no - 1]):
                continue
            findings.append(
                make_finding(
                    "OPT-003",
                    f"Forbidden placeholder identity string {lit} found in SwiftUI view.",
                    path=file_str,
                    line=line_no,
                    snippet=lit,
                )
            )

    # STA-001 & STA-002
    _check_ime_and_tray_state(code_no_strings, file_str, findings)

    # Cross-struct SwiftUI layout & accessibility rules (Mochie countermeasures)
    _check_mochie_swiftui_rules(
        code_no_strings, raw_lines, file_str, platform.lower(), findings, module_views=module_views
    )

    return findings, {"parser_backend": backend}


def analyze_swift(
    path: Path,
    source: str,
    *,
    platform: str = "macos",
    mask_platform_branches: bool = False,
    extra_token_prefixes: Sequence[str] = (),
    module_views: Optional[Dict[str, str]] = None,
) -> List[Finding]:
    """Analyze a Swift source file for Tier 1 scar rules."""
    findings, _ = analyze_swift_with_meta(
        path,
        source,
        platform=platform,
        mask_platform_branches=mask_platform_branches,
        extra_token_prefixes=extra_token_prefixes,
        module_views=module_views,
    )
    return findings
