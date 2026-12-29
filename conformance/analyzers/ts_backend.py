"""Optional tree-sitter AST backend with deterministic stdlib fallback.

Supports Swift (`tree_sitter_swift`), Rust (`tree_sitter_rust`), and C# (`tree_sitter_c_sharp`),
plus `tree_sitter_languages` when installed. When wheels are absent in a minimal Python
environment, callers fall back cleanly to the hardened structured parser and record
`"parser_backend": "fallback"` in output metadata.
"""

from __future__ import annotations

import importlib
from typing import Any, Callable, Dict, Iterator, List, Optional, Sequence, Set, Tuple

from .common import CallExpr, _consume_lang_string

_LANGUAGE_MODULES: Dict[str, Tuple[str, str]] = {
    "swift": ("tree_sitter_swift", "swift"),
    "rust": ("tree_sitter_rust", "rust"),
    "c_sharp": ("tree_sitter_c_sharp", "c_sharp"),
    "csharp": ("tree_sitter_c_sharp", "c_sharp"),
}

_PARSER_CACHE: Dict[str, Optional[Any]] = {}


def clear_parser_cache() -> None:
    """Reset cached tree-sitter parsers (primarily for unit tests)."""
    _PARSER_CACHE.clear()


def _normalize_language(language: str) -> str:
    low = language.lower().strip()
    if low == "csharp":
        return "c_sharp"
    return low


def _load_parser(language: str) -> Optional[Any]:
    """Attempt to construct a tree-sitter Parser for `language`, returning None if unavailable."""
    norm = _normalize_language(language)
    if norm in _PARSER_CACHE:
        return _PARSER_CACHE[norm]

    spec = _LANGUAGE_MODULES.get(norm)
    if not spec:
        _PARSER_CACHE[norm] = None
        return None

    mod_name, tsl_name = spec
    parser: Optional[Any] = None

    # Path 1: Modern tree_sitter (>=0.22) + dedicated language binding wheel
    try:
        ts = importlib.import_module("tree_sitter")
        lang_mod = importlib.import_module(mod_name)
        raw_lang = lang_mod.language()
        lang_obj = ts.Language(raw_lang) if hasattr(ts, "Language") else raw_lang
        try:
            parser = ts.Parser(lang_obj)
        except TypeError:
            parser = ts.Parser()
            if hasattr(parser, "language"):
                parser.language = lang_obj
            elif hasattr(parser, "set_language"):
                parser.set_language(lang_obj)
    except Exception:
        parser = None

    # Path 2: tree_sitter_languages convenience bundle
    if parser is None:
        try:
            tsl = importlib.import_module("tree_sitter_languages")
            if hasattr(tsl, "get_parser"):
                parser = tsl.get_parser(tsl_name)
        except Exception:
            parser = None

    _PARSER_CACHE[norm] = parser
    return parser


def is_available(language: str) -> bool:
    """Return True if a real tree-sitter parser is loadable for `language`."""
    return _load_parser(language) is not None


def get_backend_name(language: str) -> str:
    """Return 'tree-sitter' if a real tree-sitter parser is available, else 'fallback'."""
    return "tree-sitter" if is_available(language) else "fallback"


def parse_source(language: str, source: str) -> Tuple[Optional[Any], bytes, str]:
    """Parse `source` with tree-sitter when available.

    Returns `(root_node, source_bytes, backend_name)` where `backend_name` is
    `"tree-sitter"` or `"fallback"`.
    """
    source_bytes = source.encode("utf-8")
    parser = _load_parser(language)
    if parser is None:
        return None, source_bytes, "fallback"
    try:
        tree = parser.parse(source_bytes)
        root = getattr(tree, "root_node", None)
        if root is None:
            return None, source_bytes, "fallback"
        return root, source_bytes, "tree-sitter"
    except Exception:
        return None, source_bytes, "fallback"


def iter_nodes(root: Any) -> Iterator[Any]:
    """Iterative depth-first traversal over a tree-sitter syntax tree."""
    stack: List[Any] = [root]
    while stack:
        node = stack.pop()
        yield node
        children = getattr(node, "children", None) or ()
        for child in reversed(children):
            stack.append(child)


def node_text(node: Any, source_bytes: bytes) -> str:
    """Decode the exact UTF-8 source slice covered by `node`."""
    start = int(getattr(node, "start_byte", 0))
    end = int(getattr(node, "end_byte", start))
    return source_bytes[start:end].decode("utf-8", errors="replace")


def node_lines(node: Any) -> Tuple[int, int]:
    """Return 1-based `(start_line, end_line)` for `node`."""
    sp = getattr(node, "start_point", (0, 0))
    ep = getattr(node, "end_point", sp)
    return int(sp[0]) + 1, int(ep[0]) + 1


def strip_comments_from_tree(root: Any, source_bytes: bytes, comment_types: Set[str]) -> str:
    """Blank out AST comment nodes while preserving exact newlines and byte offsets."""
    spans: List[Tuple[int, int]] = []
    for node in iter_nodes(root):
        if getattr(node, "type", "") in comment_types:
            spans.append((int(node.start_byte), int(node.end_byte)))

    if not spans:
        return source_bytes.decode("utf-8", errors="replace")

    spans.sort()
    buf = bytearray(source_bytes)
    for start, end in spans:
        for i in range(max(0, start), min(len(buf), end)):
            if buf[i] != 10:  # preserve '\n'
                buf[i] = 32  # replace with space
    return buf.decode("utf-8", errors="replace")


def _extract_callee_name(callee_text: str) -> Tuple[str, str]:
    """Extract `(dot_or_bare_name, bare_name)` from a callee expression like `foo.padding` or `VStack`."""
    cleaned = callee_text.strip()
    if "." in cleaned:
        tail = cleaned.rsplit(".", 1)[-1].strip()
        return f".{tail}", tail
    if "::" in cleaned:
        tail = cleaned.rsplit("::", 1)[-1].strip()
        return tail, tail
    return cleaned, cleaned


def _infer_language_from_call_types(call_node_types: Set[str]) -> str:
    if "invocation_expression" in call_node_types:
        return "c_sharp"
    return ""


def _ast_callee_and_args(
    node: Any,
    source_bytes: bytes,
) -> Optional[Tuple[str, str, Tuple[int, int], str]]:
    """Extract `(callee_text, args_text, (start_line, end_line), raw_slice)` directly from AST child/field nodes."""
    if not hasattr(node, "child_by_field_name"):
        return None
    node_type = getattr(node, "type", "")

    # Rust / C# / JS-style: `function` + `arguments` / `argument_list`
    func_node = node.child_by_field_name("function")
    args_node = node.child_by_field_name("arguments")
    if func_node is not None:
        callee_node = func_node
        ftype = getattr(func_node, "type", "")
        if ftype == "field_expression":
            field = func_node.child_by_field_name("field")
            if field is not None:
                callee_node = field
                callee_text = "." + node_text(field, source_bytes)
            else:
                callee_text = node_text(func_node, source_bytes)
        elif ftype == "member_access_expression":
            name_node = func_node.child_by_field_name("name")
            if name_node is not None:
                callee_node = name_node
                callee_text = "." + node_text(name_node, source_bytes)
            else:
                callee_text = node_text(func_node, source_bytes)
        elif ftype == "navigation_expression":
            suffix_node = func_node.child_by_field_name("suffix")
            if suffix_node is not None:
                callee_node = suffix_node
                raw_suf = node_text(suffix_node, source_bytes).strip()
                callee_text = raw_suf if raw_suf.startswith(".") else "." + raw_suf
            else:
                callee_text = node_text(func_node, source_bytes)
        else:
            callee_text = node_text(func_node, source_bytes)

        if args_node is None:
            for ch in getattr(node, "children", ()) or ():
                if getattr(ch, "type", "") in {"arguments", "argument_list", "value_arguments"}:
                    args_node = ch
                    break
        if args_node is None:
            return None
        args_raw = node_text(args_node, source_bytes)
        if not (args_raw.startswith("(") and args_raw.endswith(")")):
            return None
        args_text = args_raw[1:-1]
        start_line = node_lines(callee_node)[0]
        end_line = node_lines(args_node)[1]
        raw_end = int(getattr(args_node, "end_byte", getattr(node, "end_byte", 0)))
        raw_start = int(getattr(node, "start_byte", 0))
        raw_slice = source_bytes[raw_start:raw_end].decode("utf-8", errors="replace")
        return callee_text, args_text, (start_line, end_line), raw_slice

    # Swift `call_expression`: first child is target expression, `call_suffix` holds `value_arguments`
    if node_type == "call_expression":
        children = list(getattr(node, "children", ()) or ())
        target = node.child_by_field_name("target") or (children[0] if children else None)
        suffix = None
        for ch in children:
            if getattr(ch, "type", "") == "call_suffix":
                suffix = ch
                break
        if target is None or suffix is None:
            return None
        val_args = None
        for ch in getattr(suffix, "children", ()) or ():
            if getattr(ch, "type", "") == "value_arguments":
                val_args = ch
                break
        if val_args is None:
            return None
        callee_node = target
        if getattr(target, "type", "") == "navigation_expression":
            nav_suf = target.child_by_field_name("suffix")
            if nav_suf is None:
                for ch in reversed(getattr(target, "children", ()) or ()):
                    if getattr(ch, "type", "") == "navigation_suffix":
                        nav_suf = ch
                        break
            if nav_suf is not None:
                inner_suf = nav_suf.child_by_field_name("suffix")
                callee_node = inner_suf if inner_suf is not None else nav_suf
                raw_suf = node_text(callee_node, source_bytes).strip()
                callee_text = raw_suf if raw_suf.startswith(".") else "." + raw_suf
            else:
                callee_text = node_text(target, source_bytes)
        else:
            callee_text = node_text(target, source_bytes)
        args_raw = node_text(val_args, source_bytes)
        if not (args_raw.startswith("(") and args_raw.endswith(")")):
            return None
        args_text = args_raw[1:-1]
        start_line = node_lines(callee_node)[0]
        end_line = node_lines(val_args)[1]
        raw_end = int(getattr(val_args, "end_byte", getattr(node, "end_byte", 0)))
        raw_start = int(getattr(node, "start_byte", 0))
        raw_slice = source_bytes[raw_start:raw_end].decode("utf-8", errors="replace")
        return callee_text, args_text, (start_line, end_line), raw_slice

    return None


def _find_top_level_call_parens(raw: str, language: str) -> Tuple[int, int]:
    """Fallback scanner finding the outermost trailing `(args)` pair, skipping language-aware strings and nested calls."""
    n = len(raw)
    i = 0
    last_open = -1
    last_close = -1
    depth_p = depth_b = depth_k = 0
    while i < n:
        lit_end = _consume_lang_string(raw, i, language)
        if lit_end is not None and lit_end > i:
            i = lit_end
            continue
        ch = raw[i]
        if ch == "(":
            if depth_p == 0 and depth_b == 0 and depth_k == 0:
                last_open = i
            depth_p += 1
        elif ch == ")":
            if depth_p > 0:
                depth_p -= 1
                if depth_p == 0 and depth_b == 0 and depth_k == 0 and last_open != -1:
                    last_close = i
        elif ch == "{":
            if depth_p == 0 and depth_b == 0 and depth_k == 0 and last_close != -1:
                break  # Trailing closure begins after the call's argument list
            depth_b += 1
        elif ch == "}":
            depth_b = max(0, depth_b - 1)
        elif ch == "[":
            depth_k += 1
        elif ch == "]":
            depth_k = max(0, depth_k - 1)
        i += 1
    if last_open == -1 or last_close == -1 or last_close < last_open:
        return -1, -1
    return last_open, last_close


def extract_calls_from_tree(
    root: Any,
    source_bytes: bytes,
    callee_names: Set[str],
    call_node_types: Set[str],
    *,
    language: str = "",
) -> List[CallExpr]:
    """Extract matching CallExpr instances by walking real tree-sitter call AST nodes."""
    eff_lang = _normalize_language(language) if language else _infer_language_from_call_types(call_node_types)
    calls: List[CallExpr] = []
    for node in iter_nodes(root):
        if getattr(node, "type", "") not in call_node_types:
            continue

        ast_parts = _ast_callee_and_args(node, source_bytes)
        if ast_parts is not None:
            callee_part, args_text, (start_line, end_line), raw_slice = ast_parts
        else:
            raw = node_text(node, source_bytes)
            paren_idx, close_idx = _find_top_level_call_parens(raw, eff_lang)
            if paren_idx == -1 or close_idx == -1:
                continue
            callee_part = raw[:paren_idx].strip()
            args_text = raw[paren_idx + 1 : close_idx]
            start_line, end_line = node_lines(node)
            raw_slice = raw[: close_idx + 1]

        dot_name, bare_name = _extract_callee_name(callee_part)
        if bare_name not in callee_names and dot_name not in callee_names:
            continue
        matched_callee = dot_name if dot_name in callee_names else bare_name
        calls.append(
            CallExpr(
                callee=matched_callee,
                args_text=args_text,
                start_line=start_line,
                end_line=end_line,
                raw=raw_slice,
            )
        )
    return calls


def extract_string_literals_from_tree(
    root: Any,
    source_bytes: bytes,
    string_node_types: Set[str],
) -> List[Tuple[int, str, int, int]]:
    """Return `(start_line, text, start_byte, end_byte)` for all AST string literal nodes."""
    out: List[Tuple[int, str, int, int]] = []
    for node in iter_nodes(root):
        if getattr(node, "type", "") in string_node_types:
            start_line, _ = node_lines(node)
            out.append((start_line, node_text(node, source_bytes), int(node.start_byte), int(node.end_byte)))
    return out
