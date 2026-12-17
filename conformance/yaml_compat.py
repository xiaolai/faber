"""Stdlib-only deterministic YAML 1.2 subset parser for Faber guidelines and manifests."""

from __future__ import annotations

import json
import re
from typing import Any, Dict, List, Optional, Tuple


def _strip_comment(line: str) -> str:
    in_quote: Optional[str] = None
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if in_quote:
            if ch == "\\" and in_quote == '"' and i + 1 < n:
                i += 2
                continue
            if ch == in_quote:
                if in_quote == "'" and i + 1 < n and line[i + 1] == "'":
                    i += 2
                    continue
                in_quote = None
        else:
            if ch in ('"', "'"):
                in_quote = ch
            elif ch == "#" and (i == 0 or line[i - 1].isspace()):
                return line[:i]
        i += 1
    return line


def _split_top_level(text: str, sep: str = ",") -> List[str]:
    parts: List[str] = []
    buf: List[str] = []
    depth = 0
    in_quote: Optional[str] = None
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if in_quote:
            buf.append(ch)
            if ch == "\\" and in_quote == '"' and i + 1 < n:
                i += 1
                buf.append(text[i])
            elif ch == in_quote:
                in_quote = None
        else:
            if ch in ('"', "'"):
                in_quote = ch
                buf.append(ch)
            elif ch in ("[", "{"):
                depth += 1
                buf.append(ch)
            elif ch in ("]", "}"):
                depth = max(0, depth - 1)
                buf.append(ch)
            elif ch == sep and depth == 0:
                parts.append("".join(buf).strip())
                buf = []
                i += 1
                continue
            else:
                buf.append(ch)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        parts.append(tail)
    return parts


def _parse_scalar(raw: str) -> Any:
    s = raw.strip()
    if not s or s in ("null", "~", "Null", "NULL"):
        return None
    if s in ("true", "True", "TRUE"):
        return True
    if s in ("false", "False", "FALSE"):
        return False
    if len(s) >= 2 and s[0] == '"' and s[-1] == '"':
        return bytes(s[1:-1], "utf-8").decode("unicode_escape")
    if len(s) >= 2 and s[0] == "'" and s[-1] == "'":
        return s[1:-1].replace("''", "'")
    if s.startswith("[") and s.endswith("]"):
        inner = s[1:-1].strip()
        if not inner:
            return []
        return [_parse_scalar(item) for item in _split_top_level(inner)]
    if s.startswith("{") and s.endswith("}"):
        inner = s[1:-1].strip()
        if not inner:
            return {}
        out: Dict[str, Any] = {}
        for item in _split_top_level(inner):
            k, v = _split_key_value(item)
            out[str(_parse_scalar(k))] = _parse_scalar(v)
        return out
    if re.fullmatch(r"[+-]?\d+", s):
        return int(s)
    if re.fullmatch(r"[+-]?(?:\d+\.\d*|\.\d+)(?:[eE][+-]?\d+)?", s):
        return float(s)
    return s


def _split_key_value(text: str) -> Tuple[str, str]:
    in_quote: Optional[str] = None
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        if in_quote:
            if ch == "\\" and in_quote == '"' and i + 1 < n:
                i += 2
                continue
            if ch == in_quote:
                in_quote = None
        else:
            if ch in ('"', "'"):
                in_quote = ch
            elif ch == ":" and (i + 1 == n or text[i + 1].isspace()):
                return text[:i].strip(), text[i + 1 :].strip()
        i += 1
    raise ValueError(f"Expected key: value in YAML line: {text!r}")


def _has_key_value(text: str) -> bool:
    try:
        _split_key_value(text)
        return True
    except ValueError:
        return False


def loads_yaml(text: str) -> Any:
    """Parse YAML 1.2 block/flow subset into Python objects."""
    stripped = text.lstrip()
    if stripped.startswith(("{", "[")):
        return json.loads(text)

    lines: List[Tuple[int, str]] = []
    for raw_line in text.splitlines():
        if "\t" in raw_line[: len(raw_line) - len(raw_line.lstrip(" \t"))]:
            raise ValueError(f"Tabs are not permitted in YAML indentation: {raw_line!r}")
        cleaned = _strip_comment(raw_line).rstrip()
        if not cleaned.strip():
            continue
        indent = len(cleaned) - len(cleaned.lstrip(" "))
        lines.append((indent, cleaned.strip()))

    if not lines:
        return {}

    def parse_node(idx: int, min_indent: int) -> Tuple[Any, int]:
        indent, content = lines[idx]
        if content == "-" or content.startswith("- "):
            return parse_seq(idx, indent)
        return parse_map(idx, indent)

    def parse_seq(idx: int, seq_indent: int) -> Tuple[List[Any], int]:
        items: List[Any] = []
        n = len(lines)
        while idx < n:
            indent, content = lines[idx]
            if indent < seq_indent:
                break
            if indent != seq_indent or not (content == "-" or content.startswith("- ")):
                break
            rest = content[1:].strip() if len(content) > 1 else ""
            idx += 1
            if not rest:
                if idx < n and lines[idx][0] > seq_indent:
                    val, idx = parse_node(idx, seq_indent + 1)
                    items.append(val)
                else:
                    items.append(None)
                continue
            if _has_key_value(rest):
                item_map: Dict[str, Any] = {}
                key_raw, val_raw = _split_key_value(rest)
                key = str(_parse_scalar(key_raw))
                item_indent = seq_indent + 2
                if val_raw:
                    item_map[key] = _parse_scalar(val_raw)
                elif idx < n and lines[idx][0] >= item_indent:
                    val, idx = parse_node(idx, item_indent)
                    item_map[key] = val
                else:
                    item_map[key] = None
                # Parse remaining sibling keys at the nested item indent
                while idx < n:
                    next_indent, next_content = lines[idx]
                    if next_indent < item_indent:
                        break
                    if next_indent == seq_indent and (next_content == "-" or next_content.startswith("- ")):
                        break
                    if next_indent > item_indent:
                        break
                    if not _has_key_value(next_content):
                        break
                    nk_raw, nv_raw = _split_key_value(next_content)
                    nk = str(_parse_scalar(nk_raw))
                    idx += 1
                    if nv_raw:
                        item_map[nk] = _parse_scalar(nv_raw)
                    elif idx < n and lines[idx][0] > next_indent:
                        nval, idx = parse_node(idx, next_indent + 1)
                        item_map[nk] = nval
                    elif idx < n and lines[idx][0] == next_indent and (
                        lines[idx][1] == "-" or lines[idx][1].startswith("- ")
                    ):
                        nval, idx = parse_seq(idx, next_indent)
                        item_map[nk] = nval
                    else:
                        item_map[nk] = None
                items.append(item_map)
            else:
                items.append(_parse_scalar(rest))
        return items, idx

    def parse_map(idx: int, map_indent: int) -> Tuple[Dict[str, Any], int]:
        mapping: Dict[str, Any] = {}
        n = len(lines)
        while idx < n:
            indent, content = lines[idx]
            if indent < map_indent:
                break
            if indent != map_indent or content == "-" or content.startswith("- "):
                break
            key_raw, val_raw = _split_key_value(content)
            key = str(_parse_scalar(key_raw))
            if key in mapping:
                raise ValueError(f"Duplicate YAML key {key!r}")
            idx += 1
            if val_raw:
                mapping[key] = _parse_scalar(val_raw)
            elif idx < n and lines[idx][0] > indent:
                val, idx = parse_node(idx, indent + 1)
                mapping[key] = val
            elif idx < n and lines[idx][0] == indent and (
                lines[idx][1] == "-" or lines[idx][1].startswith("- ")
            ):
                val, idx = parse_seq(idx, indent)
                mapping[key] = val
            else:
                mapping[key] = None
        return mapping, idx

    parsed, _ = parse_node(0, lines[0][0])
    return parsed
