"""Depth-tracking Swift (and C-style/Rust) comment and string lexer.

Preserves exact line counts (`\\n` characters) so gate diagnostics report
accurate source line numbers.
"""
from __future__ import annotations

__all__ = ["strip_comments", "strip_comments_and_strings"]


def _is_ident_char(ch: str) -> bool:
    return ch.isalnum() or ch == "_"


def _skip_block_comment(text: str, start: int, out: list[str]) -> int:
    """Skip a possibly-nested /* ... */ comment starting at `start`."""
    n = len(text)
    i = start + 2
    depth = 1
    nl = 0
    while i < n and depth > 0:
        if text.startswith("/*", i):
            depth += 1
            i += 2
        elif text.startswith("*/", i):
            depth -= 1
            i += 2
        else:
            if text[i] == "\n":
                nl += 1
            i += 1
    if nl > 0:
        out.append("\n" * nl)
    else:
        out.append(" ")
    return i


def _lex_rust_raw_string(
    text: str, start: int, prefix_len: int, hashes: int, out: list[str], strip_strings: bool
) -> int:
    """Scan a Rust raw string: r"...", r#"..."#, br#"..."#, cr#"..."#."""
    n = len(text)
    open_end = start + prefix_len + hashes + 1
    close_delim = '"' + ("#" * hashes)
    if not strip_strings:
        out.append(text[start:open_end])
    i = open_end
    while i < n:
        if text.startswith(close_delim, i):
            if not strip_strings:
                out.append(close_delim)
            return i + len(close_delim)
        ch = text[i]
        if not strip_strings or ch == "\n":
            out.append(ch)
        i += 1
    return i


def _lex_swift_string(
    text: str, start: int, hashes: int, out: list[str], strip_strings: bool
) -> int:
    """Scan a Swift standard, multiline, or raw (#*\"...\"#* / #*\"\"\"...\"\"\"#*) string."""
    n = len(text)
    quote_idx = start + hashes
    multiline = text.startswith('"""', quote_idx)
    delim_len = 3 if multiline else 1
    open_end = quote_idx + delim_len
    close_delim = ('"""' if multiline else '"') + ("#" * hashes)
    escape_prefix = "\\" + ("#" * hashes)

    if not strip_strings:
        out.append(text[start:open_end])

    i = open_end
    while i < n:
        if text.startswith(escape_prefix, i):
            if not strip_strings:
                out.append(escape_prefix)
            i += len(escape_prefix)
            if i < n:
                if text[i] == "(":
                    if not strip_strings:
                        out.append("(")
                    else:
                        out.append(" ")
                    i = _lex_code(text, i + 1, out, strip_strings=strip_strings, paren_stop=True)
                    if strip_strings:
                        out.append(" ")
                else:
                    if not strip_strings or text[i] == "\n":
                        out.append(text[i])
                    i += 1
            continue

        if text.startswith(close_delim, i):
            if not strip_strings:
                out.append(close_delim)
            return i + len(close_delim)

        ch = text[i]
        if not multiline and ch == "\n":
            # Single-line string cannot span an unescaped newline; recover at EOL.
            return i
        if not strip_strings or ch == "\n":
            out.append(ch)
        i += 1
    return i


def _lex_code(
    text: str, start: int, out: list[str], *, strip_strings: bool, paren_stop: bool = False
) -> int:
    """Scan code outside string literals and comments."""
    n = len(text)
    i = start
    paren_depth = 1 if paren_stop else 0

    while i < n:
        ch = text[i]

        if paren_stop:
            if ch == "(":
                paren_depth += 1
                out.append(ch)
                i += 1
                continue
            if ch == ")":
                paren_depth -= 1
                if paren_depth == 0:
                    if not strip_strings:
                        out.append(")")
                    return i + 1
                out.append(ch)
                i += 1
                continue

        if ch == "/" and i + 1 < n:
            nxt = text[i + 1]
            if nxt == "/":
                i += 2
                while i < n and text[i] != "\n":
                    i += 1
                continue
            if nxt == "*":
                i = _skip_block_comment(text, i, out)
                continue

        if ch == "#":
            j = i
            while j < n and text[j] == "#":
                j += 1
            if j < n and text[j] == '"':
                i = _lex_swift_string(text, i, j - i, out, strip_strings)
                continue
            out.append(text[i:j])
            i = j
            continue

        if ch in ("r", "b", "c") and (i == 0 or not _is_ident_char(text[i - 1])):
            prefix_len = 0
            if ch == "r":
                prefix_len = 1
            elif i + 1 < n and text[i + 1] == "r":
                prefix_len = 2
            if prefix_len:
                j = i + prefix_len
                while j < n and text[j] == "#":
                    j += 1
                if j < n and text[j] == '"':
                    i = _lex_rust_raw_string(
                        text, i, prefix_len, j - (i + prefix_len), out, strip_strings
                    )
                    continue

        if ch == '"':
            i = _lex_swift_string(text, i, 0, out, strip_strings)
            continue

        if ch == "'":
            if i + 2 < n and text[i + 1] not in ("\\", "'", "\n") and text[i + 2] == "'":
                if not strip_strings:
                    out.append(text[i : i + 3])
                i += 3
                continue
            if i + 3 < n and text[i + 1] == "\\" and text[i + 2] != "\n" and text[i + 3] == "'":
                if not strip_strings:
                    out.append(text[i : i + 4])
                i += 4
                continue

        out.append(ch)
        i += 1

    return i


def strip_comments(text: str) -> str:
    """Strip // and nested /* ... */ comments outside string literals, preserving line count."""
    out: list[str] = []
    _lex_code(text, 0, out, strip_strings=False)
    return "".join(out)


def strip_comments_and_strings(text: str) -> str:
    """Strip comments and string literals (keeping interpolated expressions), preserving line count."""
    out: list[str] = []
    _lex_code(text, 0, out, strip_strings=True)
    return "".join(out)
