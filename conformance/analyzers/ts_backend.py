"""Optional tree-sitter AST backend with deterministic stdlib fallback.

Supports Swift (`tree_sitter_swift`), Rust (`tree_sitter_rust`), and C# (`tree_sitter_c_sharp`),
plus `tree_sitter_languages` when installed. When wheels are absent in a minimal Python
environment, callers fall back cleanly to the hardened structured parser and record
`"parser_backend": "fallback"` in output metadata.
"""

from __future__ import annotations

import importlib
from typing import Any, Callable, Dict, Iterator, List, Optional, Sequence, Set, Tuple

from .common import CallExpr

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


def extract_calls_from_tree(
    root: Any,
    source_bytes: bytes,
    callee_names: Set[str],
    call_node_types: Set[str],
) -> List[CallExpr]:
    """Extract matching CallExpr instances by walking real tree-sitter call AST nodes."""
    calls: List[CallExpr] = []
    for node in iter_nodes(root):
        if getattr(node, "type", "") not in call_node_types:
            continue
        raw = node_text(node, source_bytes)
        paren_idx = raw.find("(")
        if paren_idx == -1:
            continue
        # Find matching closing paren for the first '('
        callee_part = raw[:paren_idx].strip()
        dot_name, bare_name = _extract_callee_name(callee_part)
        if bare_name not in callee_names and dot_name not in callee_names:
            continue

        # Locate the matching closing ')' (handles trailing closures after ')')
        depth = 0
        close_idx = -1
        in_str: Optional[str] = None
        i = paren_idx
        while i < len(raw):
            ch = raw[i]
            if in_str:
                if ch == "\\" and i + 1 < len(raw):
                    i += 2
                    continue
                if ch == in_str:
                    in_str = None
            else:
                if ch in ('"', "'", "`"):
                    in_str = ch
                elif ch == "(":
                    depth += 1
                elif ch == ")":
                    depth -= 1
                    if depth == 0:
                        close_idx = i
                        break
            i += 1

        if close_idx == -1:
            continue

        args_text = raw[paren_idx + 1 : close_idx]
        start_line, end_line = node_lines(node)
        matched_callee = dot_name if dot_name in callee_names else bare_name
        calls.append(
            CallExpr(
                callee=matched_callee,
                args_text=args_text,
                start_line=start_line,
                end_line=end_line,
                raw=raw[: close_idx + 1],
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
