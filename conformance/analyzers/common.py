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
from urllib.parse import quote

from ..core_adapter import evaluate

IGNORED_DIRS = frozenset(evaluate("schema-table", "IGNORED_DIRS"))

PLACEHOLDER_PATTERNS = (
    re.compile(r"\bUnassigned\b"),
    re.compile(r"\bLorem\s+ipsum\b", re.IGNORECASE),
    re.compile(r"\bPlaceholder\b", re.IGNORECASE),
    re.compile(r"\bTODO\s*:", re.IGNORECASE),
)

_PLACEHOLDER_ASSET_URI_RE = re.compile(
    r"(?:ms-appx|pack|file|res|https?)://[^\s\"'`<>]+"
    r"|(?<![A-Za-z0-9])[A-Za-z0-9_./\\-]+\.(?:png|jpe?g|svg|webp|ico|gif|bmp)\b",
    re.IGNORECASE,
)
_PLACEHOLDER_DOM_LOOKUP_RE = re.compile(
    r"(?:\b(?:getAttribute|setAttribute|hasAttribute|removeAttribute)\s*\(\s*['\"]placeholder['\"]"
    r"|\.\s*placeholder\b)",
    re.IGNORECASE,
)


def has_placeholder_copy(text: str) -> bool:
    """Return True when text contains placeholder UI copy outside asset URIs, image filenames, or DOM lookups."""
    if not text:
        return False
    cleaned = _PLACEHOLDER_ASSET_URI_RE.sub("", text)
    cleaned = _PLACEHOLDER_DOM_LOOKUP_RE.sub("", cleaned)
    return any(pat.search(cleaned) for pat in PLACEHOLDER_PATTERNS)

LAUNDERING_CONTAINER_RE = re.compile(
    r"\b(?:Studio|Local|App|View|Custom|My|Screen|Pane|Card|Toolbar)?(?:Metrics|Spacing|LayoutConstants|Dimensions|Sizes|Paddings|Radii|Colors|Palette|ThemeConstants)\b"
)

HEX_COLOR_RE = re.compile(r"#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})\b")

GENERATED_HEADER_RE = re.compile(r"(?:AUTO-GENERATED|GENERATED\s+BY)", re.IGNORECASE)

TEST_DIR_NAMES = frozenset(evaluate("schema-table", "TEST_DIR_NAMES"))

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
    header = "\n".join(source.splitlines()[:10])
    return evaluate("schema-generated", quote(path.name) or "-", "Generated" in path.parts,
                    bool(GENERATED_HEADER_RE.search(header)))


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

_HASH_AND_ROUND_HEX = frozenset({
    # SHA-1 / MD5 initial vectors & SHA-1 round constants
    "0x67452301",
    "0xefcdab89",
    "0x98badcfe",
    "0x10325476",
    "0xc3d2e1f0",
    "0x5a827999",
    "0x6ed9eba1",
    "0x8f1bbcdc",
    "0xca62c1d6",
    # SHA-256 initial vectors
    "0x6a09e667",
    "0xbb67ae85",
    "0x3c6ef372",
    "0xa54ff53a",
    "0x510e527f",
    "0x9b05688c",
    "0x1f83d9ab",
    "0x5be0cd19",
    # SHA-256 K round constants (FIPS 180-4)
    "0x428a2f98", "0x71374491", "0xb5c0fbcf", "0xe9b5dba5",
    "0x3956c25b", "0x59f111f1", "0x923f82a4", "0xab1c5ed5",
    "0xd807aa98", "0x12835b01", "0x243185be", "0x550c7dc3",
    "0x72be5d74", "0x80deb1fe", "0x9bdc06a7", "0xc19bf174",
    "0xe49b69c1", "0xefbe4786", "0x0fc19dc6", "0x240ca1cc",
    "0x2de92c6f", "0x4a7484aa", "0x5cb0a9dc", "0x76f988da",
    "0x983e5152", "0xa831c66d", "0xb00327c8", "0xbf597fc7",
    "0xc6e00bf3", "0xd5a79147", "0x06ca6351", "0x14292967",
    "0x27b70a85", "0x2e1b2138", "0x4d2c6dfc", "0x53380d13",
    "0x650a7354", "0x766a0abb", "0x81c2c92e", "0x92722c85",
    "0xa2bfe8a1", "0xa81a664b", "0xc24b8b70", "0xc76c51a3",
    "0xd192e819", "0xd6990624", "0xf40e3585", "0x106aa070",
    "0x19a4c116", "0x1e376c08", "0x2748774c", "0x34b0bcb5",
    "0x391c0cb3", "0x4ed8aa4a", "0x5b9cca4f", "0x682e6ff3",
    "0x748f82ee", "0x78a5636f", "0x84c87814", "0x8cc70208",
    "0x90befffa", "0xa4506ceb", "0xbef9a3f7", "0xc67178f2",
    # Common 31/32-bit integer sentinel masks
    "0x7fffffff",
    "0xffffffff",
})

_NON_COLOR_HEX = _UNICODE_BOUNDARY_HEX | _HASH_AND_ROUND_HEX

_NON_COLOR_CONTEXT_RE = re.compile(
    r"\b(?:FourCharCode|OSType|ResType|AEKeyword|EventHotKeyID|EventHotKey\w*|signature|defaultSignature|"
    r"kEvent\w*|kAE\w*|fourcc|unicode|codepoint|code_point|codePoint|scalar|fromCodePoint|charCode|"
    r"utf8|utf16|utf32|surrogate|bitmask|hotKey|hotkey|rotl|rotr|"
    r"sha1|sha256|hmac|totp|crc32|magic)\b",
    re.IGNORECASE,
)

_FOURCC_CALL_BEFORE_PAREN_RE = re.compile(r"\b(?:FourCharCode|OSType|EventHotKeyID)\s*$")


def _is_inside_fourcc_call(code: str, pos: int) -> bool:
    """Return True when `pos` sits directly inside a `FourCharCode(...)` / `OSType(...)` / `EventHotKeyID(...)` argument list."""
    depth = 0
    i = pos - 1
    while i >= 0:
        ch = code[i]
        if ch in "{};":
            return False
        if ch == ")":
            depth += 1
        elif ch == "(":
            if depth == 0:
                return bool(_FOURCC_CALL_BEFORE_PAREN_RE.search(code[max(0, i - 64) : i]))
            depth -= 1
        i -= 1
    return False

_COLOR_CTOR_BEFORE_RE = re.compile(
    r"\b(?:Color|NSColor|UIColor|Color\.FromArgb|rgb|rgba|argb|"
    r"backgroundColor|foregroundColor|fontColor|borderColor|fillColor|strokeColor|tintColor|"
    r"fill|stroke|background)\s*\([^()\n]*$",
    re.IGNORECASE,
)

_COLOR_PROP_CONTEXT_RE = re.compile(
    r"(?i:\b(?:color|fill|stroke|background|foreground|tint|accent|border|shadow|highlight|brush)\b)"
    r"|(?<=[a-z])(?:Color|Fill|Stroke|Background|Foreground|Tint|Accent|Border|Shadow|Highlight|Brush)\b"
    r"|\b(?:color|fill|stroke|background|foreground|tint|accent|border|shadow|highlight|brush)(?=[A-Z])"
)

_BITWISE_BEFORE_RE = re.compile(r"(?:[&|^~]|<<|>>)\s*$")
_BITWISE_AFTER_RE = re.compile(r"^\s*(?:[&|^]|<<|>>)")


def generated_source(language: str, path: Path) -> bool:
    return evaluate("generated", language, "Generated" in path.parts,
                    quote(path.name, errors="surrogatepass") or "-")


def is_token_definition_file(
    path: Path,
    source: str,
    extra_token_files: Sequence[str] = (),
) -> bool:
    """Return True for canonical design-token / theme definition files (app-agnostic)."""
    posix = path.as_posix()
    patterns = [p.strip().lstrip("./") for p in extra_token_files]
    extra = any(p and (fnmatch.fnmatch(path.name, p) or fnmatch.fnmatch(posix, p)
                       or fnmatch.fnmatch(posix, f"*/{p}")) for p in patterns)
    is_theme_token_kt = (
        path.suffix.lower() == ".kt"
        and path.stem.lower() in {"color", "colors", "type", "typography"}
        and any(part.lower() == "theme" for part in path.parts[:-1])
    )
    return evaluate("token", is_generated_token_file(path, source), bool(TOKEN_DEF_STEM_RE.search(path.stem)),
                    path.suffix.lower() == ".css", bool(CODE_THEME_STEM_RE.search(path.stem)), extra or is_theme_token_kt)


def is_non_color_hex_literal(code: str, start: int, end: int, match_text: str) -> bool:
    """Return True when a 0x... hex literal is clearly non-color (Unicode, FourCharCode, hash IV, bitmask)."""
    low = match_text.lower()
    line_start = code.rfind("\n", 0, start) + 1
    line_end = code.find("\n", end)
    if line_end == -1:
        line_end = len(code)
    before = code[line_start:start]
    after = code[end:line_end]
    line_text = code[line_start:line_end]

    has_non_color_ctx = bool(_NON_COLOR_CONTEXT_RE.search(line_text)) or _is_inside_fourcc_call(code, start)
    has_color_prop = bool(_COLOR_PROP_CONTEXT_RE.search(line_text))
    # Never let non-color context keywords mask a real color property like `let tintColor: FourCharCode = 0xFF007AFF`.
    if has_color_prop and low not in _NON_COLOR_HEX:
        has_non_color_ctx = False

    return evaluate("noncolor", low.startswith("0x"), bool(_COLOR_CTOR_BEFORE_RE.search(before)),
                    bool(_BITWISE_BEFORE_RE.search(before) or _BITWISE_AFTER_RE.search(after)),
                    has_non_color_ctx, low in _NON_COLOR_HEX,
                    has_color_prop)


def load_faber_yaml_config(root: Path) -> Dict[str, Any]:
    """Read optional `exclude`, `token_files`, `token_prefixes`, `audit.max_suppressions`, `targets.<platform>.sourcePaths`, and macOS `targetOS` from the nearest faber.yaml."""
    result: Dict[str, Any] = {
        "exclude": [],
        "token_files": [],
        "token_prefixes": [],
        "token_prefixes_by_platform": {},
        "source_paths_by_platform": {},
        "max_suppressions": None,
        "manifest_dir": None,
        "macos_target_os": None,
    }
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
        # Do not leak a parent project's dogfood token_prefixes or config into explicitly excluded
        # subtrees (e.g., conformance/testdata fixtures scanned standalone against that subtree).
        manifest_dir = yaml_path.parent.resolve()
        if cur != manifest_dir:
            try:
                rel_parts = cur.relative_to(manifest_dir).parts
            except ValueError:
                rel_parts = ()
            for raw_excl in result["exclude"]:
                excl_parts = Path(raw_excl.strip().strip("/")).parts
                if excl_parts and rel_parts[: len(excl_parts)] == excl_parts:
                    return {
                        "exclude": [],
                        "token_files": [],
                        "token_prefixes": [],
                        "token_prefixes_by_platform": {},
                        "source_paths_by_platform": {},
                        "max_suppressions": None,
                        "manifest_dir": None,
                        "macos_target_os": None,
                    }
        for key in ("token_files", "tokenFiles"):
            raw = parsed.get(key)
            if isinstance(raw, list):
                result["token_files"].extend(str(item).strip() for item in raw if isinstance(item, str) and item.strip())

        def _append_unique(target: List[str], values: Any) -> None:
            if not isinstance(values, list):
                return
            for item in values:
                if isinstance(item, str):
                    cleaned = item.strip()
                    if cleaned and cleaned not in target:
                        target.append(cleaned)

        def _merge_by_platform(raw_map: Any) -> None:
            if not isinstance(raw_map, dict):
                return
            by_plat: Dict[str, List[str]] = result["token_prefixes_by_platform"]
            for plat_k, plat_vals in raw_map.items():
                if not isinstance(plat_k, str):
                    continue
                norm = plat_k.strip().lower()
                if norm == "harmonyos":
                    norm = "harmony"
                if norm:
                    _append_unique(by_plat.setdefault(norm, []), plat_vals)

        for key in ("token_prefixes", "tokenPrefixes"):
            _append_unique(result["token_prefixes"], parsed.get(key))
        _merge_by_platform(parsed.get("token_prefixes_by_platform"))
        _merge_by_platform(parsed.get("tokenPrefixesByPlatform"))

        tokens_cfg = parsed.get("tokens")
        if isinstance(tokens_cfg, dict):
            _append_unique(result["token_prefixes"], tokens_cfg.get("prefixes"))
            _merge_by_platform(tokens_cfg.get("byPlatform"))
            _merge_by_platform(tokens_cfg.get("by_platform"))

        audit_cfg = parsed.get("audit")
        raw_max_sup: Any = None
        if isinstance(audit_cfg, dict):
            for key in ("max_suppressions", "maxSuppressions"):
                if key in audit_cfg:
                    raw_max_sup = audit_cfg.get(key)
                    break
        if raw_max_sup is None:
            for key in ("max_suppressions", "maxSuppressions"):
                if key in parsed:
                    raw_max_sup = parsed.get(key)
                    break
        if isinstance(raw_max_sup, int) and not isinstance(raw_max_sup, bool) and raw_max_sup >= 0:
            result["max_suppressions"] = raw_max_sup

        platforms = parsed.get("platforms")
        if isinstance(platforms, dict):
            for plat_key in ("macos", "apple"):
                plat_cfg = platforms.get(plat_key)
                if isinstance(plat_cfg, dict):
                    raw_target = plat_cfg.get("targetOS")
                    if raw_target is not None and not isinstance(raw_target, bool):
                        text = str(raw_target).strip()
                        if text:
                            result["macos_target_os"] = text
                            break

        targets = parsed.get("targets")
        if isinstance(targets, dict):
            src_by_plat: Dict[str, List[str]] = result["source_paths_by_platform"]
            for tkey, tval in targets.items():
                if not isinstance(tval, dict):
                    continue
                raw_plat = str(tval.get("platform") or tkey).strip().lower()
                if raw_plat == "harmonyos":
                    raw_plat = "harmony"
                raw_paths = tval.get("sourcePaths")
                if raw_plat and isinstance(raw_paths, list):
                    _append_unique(src_by_plat.setdefault(raw_plat, []), raw_paths)
    except Exception:
        return result
    return result


def resolve_token_prefixes(cfg: Dict[str, Any], platform: Optional[str] = None) -> Tuple[str, ...]:
    """Return deduplicated project-declared token prefixes for an optional platform."""
    out: List[str] = []
    for item in cfg.get("token_prefixes") or ():
        if isinstance(item, str):
            cleaned = item.strip()
            if cleaned and cleaned not in out:
                out.append(cleaned)
    if platform:
        norm = platform.strip().lower()
        if norm == "harmonyos":
            norm = "harmony"
        by_plat = cfg.get("token_prefixes_by_platform") or {}
        if isinstance(by_plat, dict):
            for item in by_plat.get(norm) or ():
                if isinstance(item, str):
                    cleaned = item.strip()
                    if cleaned and cleaned not in out:
                        out.append(cleaned)
    return tuple(out)


def merge_token_prefixes(base: Sequence[str], extra: Sequence[str] = ()) -> Tuple[str, ...]:
    """Merge built-in and project-declared token prefixes preserving order."""
    out: List[str] = list(base)
    for item in extra:
        if isinstance(item, str):
            cleaned = item.strip()
            if cleaned and cleaned not in out:
                out.append(cleaned)
    return tuple(out)


def is_path_excluded(
    rel_posix: str,
    rel_parts: Sequence[str],
    extra_excludes: Sequence[str] = (),
) -> bool:
    """Return True if a relative path matches built-in IGNORED_DIRS or user-configured faber.yaml excludes."""
    patterns = [p for raw in extra_excludes if (p := raw.strip().strip("/"))]
    return evaluate(
        "schema-excluded", any(part in IGNORED_DIRS for part in rel_parts),
        any(p in rel_parts for p in patterns),
        any(rel_posix == p or rel_posix.startswith(f"{p}/") for p in patterns),
        any(fnmatch.fnmatch(rel_posix, p) or any(fnmatch.fnmatch(part, p) for part in rel_parts) for p in patterns),
    )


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


def _matches_exclude_pattern(
    rel_posix: str,
    rel_parts: Sequence[str],
    raw_pattern: str,
) -> bool:
    """Return True if a relative path matches a single faber.yaml exclude pattern (excluding IGNORED_DIRS)."""
    p = raw_pattern.strip().strip("/")
    if not p:
        return False
    return bool(
        p in rel_parts
        or rel_posix == p
        or rel_posix.startswith(f"{p}/")
        or fnmatch.fnmatch(rel_posix, p)
        or any(fnmatch.fnmatch(part, p) for part in rel_parts)
    )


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
    manifest_excludes: Tuple[str, ...] = tuple(extra_excludes)
    if manifest_resolved is not None and root_resolved != manifest_resolved:
        try:
            root_rel = root_resolved.relative_to(manifest_resolved)
        except ValueError:
            root_rel = None
        if root_rel is not None and root_rel.parts:
            manifest_excludes = tuple(
                raw
                for raw in extra_excludes
                if not _matches_exclude_pattern(root_rel.as_posix(), root_rel.parts, raw)
            )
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
                    if is_path_excluded(m_rel.as_posix(), m_rel.parts, manifest_excludes):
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
                    if is_path_excluded(m_rel.as_posix(), m_rel.parts, manifest_excludes):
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

    return evaluate("test-file", any(is_test_dir_name(part) for part in dir_parts), is_dir,
                    bool(_DOTTED_OR_SNAKE_TEST_FILE_RE.search(path.name)), bool(_PASCAL_TEST_FILE_RE.search(path.name)))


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


_COMMENT_OR_STRING_TOKEN_RE = re.compile(r'"""|["\'`]|//|/\*')
_NUMERIC_EXPR_CHARS_RE = re.compile(r"^[A-Za-z0-9_.\s+\-*/(),]+$")
_HAS_DIGIT_RE = re.compile(r"\d")


_RUST_CHAR_LITERAL_RE = re.compile(r"'(?:\\(?:x[0-9a-fA-F]{2}|u\{[0-9a-fA-F_]{1,6}\}|.)|[^'\\\n])'")
_RUST_RAW_STRING_RE = re.compile(r"\b(?:b|c)?r(#*)\"")
_SWIFT_RAW_STRING_RE = re.compile(r'(#+)"""|(#+)"')


def _consume_lang_string(source: str, start: int, language: Optional[str]) -> Optional[int]:
    """If a string/char literal opens at `start` for `language`, return the end offset (exclusive), else None."""
    lang = (language or "").lower().strip()
    if lang == "csharp":
        lang = "c_sharp"
    ch = source[start]
    n = len(source)

    if lang == "swift":
        if ch == "#":
            m = _SWIFT_RAW_STRING_RE.match(source, start)
            if not m:
                return None
            if m.group(1) is not None:
                close_tok = '"""' + m.group(1)
            else:
                close_tok = '"' + m.group(2)
            end = source.find(close_tok, m.end())
            return n if end == -1 else end + len(close_tok)
        if source.startswith('"""', start):
            end = source.find('"""', start + 3)
            return n if end == -1 else end + 3
        if ch == '"':
            i = start + 1
            while i < n:
                if source[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if source[i] == '"':
                    return i + 1
                i += 1
            return n
        return None  # Swift has no single-quoted string/char literals

    if lang in ("html", "htm"):
        if ch == '"':
            i = start + 1
            while i < n:
                if source[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if source[i] == '"':
                    return i + 1
                i += 1
            return n
        # Preserve single-quoted HTML attribute values (e.g. `src='https://cdn.example.com/logo.png'`)
        # without treating prose apostrophes like `Don't` as string delimiters.
        if ch == "'":
            j = start - 1
            while j >= 0 and source[j] in " \t":
                j -= 1
            if j >= 0 and source[j] == "=":
                i = start + 1
                while i < n:
                    if source[i] == "\\" and i + 1 < n:
                        i += 2
                        continue
                    if source[i] == "'":
                        return i + 1
                    i += 1
                return n
        return None

    if lang == "rust":
        if ch in ("r", "b", "c"):
            m = _RUST_RAW_STRING_RE.match(source, start)
            if m:
                close_tok = '"' + m.group(1)
                end = source.find(close_tok, m.end())
                return n if end == -1 else end + len(close_tok)
            return None
        if ch == "'":
            cm = _RUST_CHAR_LITERAL_RE.match(source, start)
            return cm.end() if cm else None  # Lifetimes like 'a, 'static, '_ return None
        if ch == '"':
            i = start + 1
            while i < n:
                if source[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if source[i] == '"':
                    return i + 1
                i += 1
            return n
        return None

    if source.startswith('"""', start):
        end = source.find('"""', start + 3)
        return n if end == -1 else end + 3
    if ch in ('"', "'", "`"):
        stop_at_newline = ch in ("'", '"') and lang in {"js", "ts", "tsx", "jsx", "mjs", "cjs"}
        i = start + 1
        while i < n:
            c = source[i]
            if c == "\\" and i + 1 < n:
                i += 2
                continue
            if stop_at_newline and c == "\n":
                # In JS/TS/JSX/TSX, single/double-quoted strings cannot span raw newlines;
                # stop so prose apostrophes like `<p>Don't panic</p>` never swallow later comments.
                return None
            if c == ch:
                return i + 1
            i += 1
        return None if stop_at_newline else n
    return None


_HTML_SCRIPT_BLOCK_RE = re.compile(r"(<script\b[^>]*>)([\s\S]*?)(</script\s*>)", re.IGNORECASE)


def _strip_c_comments_single_lang(
    source: str,
    *,
    nested_block: bool = False,
    language: Optional[str] = None,
) -> str:
    if "//" not in source and "/*" not in source:
        return source
    lang = (language or "").lower().strip()
    if lang == "csharp":
        lang = "c_sharp"
    if lang == "rust":
        tok_re = re.compile(r'\b(?:b|c)?r#*"|["\']|//|/\*')
    elif lang == "swift":
        tok_re = re.compile(r'#+"""|#+"|"""|"|//|/\*')
    elif lang in ("html", "htm"):
        tok_re = re.compile(r'["\']|//|/\*')
    else:
        tok_re = _COMMENT_OR_STRING_TOKEN_RE
    out: List[str] = []
    pos = 0
    n = len(source)
    search = tok_re.search
    while pos < n:
        match = search(source, pos)
        if match is None:
            out.append(source[pos:])
            break
        start = match.start()
        if start > pos:
            out.append(source[pos:start])
        tok = match.group(0)
        if tok == "//":
            nl = source.find("\n", start + 2)
            if nl == -1:
                break
            pos = nl
        elif tok == "/*":
            depth = 1
            i = start + 2
            if nested_block:
                while i < n and depth > 0:
                    open_pos = source.find("/*", i)
                    close_pos = source.find("*/", i)
                    if close_pos == -1:
                        nl_count = source.count("\n", i)
                        if nl_count:
                            out.append("\n" * nl_count)
                        i = n
                        break
                    if open_pos != -1 and open_pos < close_pos:
                        nl_count = source.count("\n", i, open_pos + 2)
                        if nl_count:
                            out.append("\n" * nl_count)
                        depth += 1
                        i = open_pos + 2
                    else:
                        nl_count = source.count("\n", i, close_pos + 2)
                        if nl_count:
                            out.append("\n" * nl_count)
                        depth -= 1
                        i = close_pos + 2
            else:
                close_pos = source.find("*/", i)
                if close_pos == -1:
                    nl_count = source.count("\n", i)
                    if nl_count:
                        out.append("\n" * nl_count)
                    i = n
                else:
                    nl_count = source.count("\n", i, close_pos + 2)
                    if nl_count:
                        out.append("\n" * nl_count)
                    i = close_pos + 2
            pos = i
        else:
            lit_end = _consume_lang_string(source, start, lang)
            if lit_end is None:
                out.append(source[start : match.end()])
                pos = match.end()
            else:
                out.append(source[start:lit_end])
                pos = lit_end
    return "".join(out)


def strip_c_comments(
    source: str,
    *,
    nested_block: bool = False,
    language: Optional[str] = None,
) -> str:
    """Strip // and /* ... */ comments while preserving exact newlines and language-aware string literals."""
    if "//" not in source and "/*" not in source:
        return source
    lang = (language or "").lower().strip()
    if lang in ("html", "htm", "vue", "svelte") and "<script" in source.lower():
        out: List[str] = []
        pos = 0
        for sm in _HTML_SCRIPT_BLOCK_RE.finditer(source):
            if sm.start() > pos:
                out.append(_strip_c_comments_single_lang(source[pos : sm.start()], nested_block=nested_block, language="html"))
            out.append(sm.group(1))
            out.append(_strip_c_comments_single_lang(sm.group(2), nested_block=nested_block, language="js"))
            out.append(sm.group(3))
            pos = sm.end()
        if pos < len(source):
            out.append(_strip_c_comments_single_lang(source[pos:], nested_block=nested_block, language="html"))
        return "".join(out)
    return _strip_c_comments_single_lang(source, nested_block=nested_block, language=language)


_ALLOW_COMMENT_PREFIX_RE = re.compile(r"(?:^|[\s;{}()\[\],])(?://|#|/\*|<!--)[^\n]*$")


def _prefix_comment_continuation(comment_text: str, marker: str) -> str:
    """Keep exact line count while marking multiline block/XML comment lines so line-scoped checks match."""
    lines = comment_text.splitlines(keepends=True)
    if len(lines) <= 1:
        return comment_text
    out = [lines[0]]
    for ln in lines[1:]:
        if "faber-allow:" in ln and not ln.lstrip().startswith((marker, "//", "#")):
            out.append(f"{marker} {ln}")
        else:
            out.append(ln)
    return "".join(out)


def _comment_only_segment(source: str, *, lang: Optional[str], allow_hash: bool = False) -> str:
    out: List[str] = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            nl = source.find("\n", i + 2)
            end = n if nl == -1 else nl
            out.append(source[i:end])
            i = end
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            close = source.find("*/", i + 2)
            end = n if close == -1 else close + 2
            out.append(_prefix_comment_continuation(source[i:end], "/*"))
            i = end
            continue
        if ch == "<" and source.startswith("<!--", i):
            close = source.find("-->", i + 4)
            end = n if close == -1 else close + 3
            out.append(_prefix_comment_continuation(source[i:end], "<!--"))
            i = end
            continue
        if allow_hash and ch == "#":
            nl = source.find("\n", i + 1)
            end = n if nl == -1 else nl
            out.append(source[i:end])
            i = end
            continue
        if ch in ('"', "'", "`", "#", "r", "b", "c"):
            lit_end = _consume_lang_string(source, i, lang)
            if lit_end is not None and lit_end > i:
                out.append("".join("\n" if c == "\n" else " " for c in source[i:lit_end]))
                i = lit_end
                continue
        out.append("\n" if ch == "\n" else " ")
        i += 1
    return "".join(out)


def comment_only_lines(source: str, *, ext: str = "") -> List[str]:
    """Return lines preserving ONLY real language comments (`//`, `/* ... */`, `<!-- ... -->`, `#`).

    Everything outside comments (including string literals and XML attribute values) is blanked to
    spaces while preserving exact line numbers, so `faber-allow:` inside string literals or XML
    attributes can never suppress findings.
    """
    low_ext = ext.lower()
    if low_ext in {".xaml", ".xml"}:
        out: List[str] = []
        pos = 0
        for m in re.finditer(r"<!--[\s\S]*?-->", source):
            gap = source[pos : m.start()]
            out.append("".join("\n" if c == "\n" else " " for c in gap))
            out.append(_prefix_comment_continuation(m.group(0), "<!--"))
            pos = m.end()
        tail = source[pos:]
        out.append("".join("\n" if c == "\n" else " " for c in tail))
        return "".join(out).splitlines()

    if low_ext in {".html", ".htm", ".vue", ".svelte"} and "<script" in source.lower():
        parts: List[str] = []
        pos = 0
        for sm in _HTML_SCRIPT_BLOCK_RE.finditer(source):
            if sm.start() > pos:
                parts.append(_comment_only_segment(source[pos : sm.start()], lang="html"))
            parts.append("".join("\n" if c == "\n" else " " for c in sm.group(1)))
            parts.append(_comment_only_segment(sm.group(2), lang="js"))
            parts.append("".join("\n" if c == "\n" else " " for c in sm.group(3)))
            pos = sm.end()
        if pos < len(source):
            parts.append(_comment_only_segment(source[pos:], lang="html"))
        return "".join(parts).splitlines()

    lang_map = {
        ".swift": "swift",
        ".rs": "rust",
        ".html": "html",
        ".htm": "html",
        ".vue": "html",
        ".svelte": "html",
        ".cs": "c_sharp",
        ".js": "js",
        ".mjs": "js",
        ".cjs": "js",
        ".ts": "ts",
        ".tsx": "tsx",
        ".jsx": "jsx",
    }
    lang = lang_map.get(low_ext)
    allow_hash = low_ext in {".py", ".sh", ".yaml", ".yml"}
    return _comment_only_segment(source, lang=lang, allow_hash=allow_hash).splitlines()


def extract_allow_reason(
    raw_lines: Sequence[str],
    line_no: int,
    tag: str,
    aliases: Sequence[str] = (),
    *,
    allow_prev_line: bool = True,
) -> Optional[str]:
    """Return justification reason if `faber-allow: <tag>` (or alias) appears inside a real comment on `line_no` or the preceding line."""
    candidates = [tag, *aliases]
    indices = (line_no - 1, line_no - 2) if allow_prev_line else (line_no - 1,)
    for idx in indices:
        if 0 <= idx < len(raw_lines):
            line = raw_lines[idx]
            if "faber-allow:" not in line:
                continue
            for cand in candidates:
                m = re.search(rf"faber-allow:\s*{re.escape(cand)}(?=$|[\s*/>\-])(.*)$", line)
                if not m:
                    continue
                # Verify the waiver sits inside an actual comment token, never inside a quoted string/attribute.
                prefix = line[: m.start()]
                if not _ALLOW_COMMENT_PREFIX_RE.search(prefix):
                    continue
                # Also reject naive single-line quoted wrappers like `let s = "// faber-allow: ..."`
                if prefix.count('"') % 2 == 1 or prefix.count("`") % 2 == 1:
                    continue
                if evaluate("source-waiver", idx == line_no - 1, idx == line_no - 2, cand != tag):
                    tail = m.group(1).strip()
                    tail = re.sub(r"(?:\*/|-->)\s*$", "", tail).strip()
                    return tail or "explicit faber-allow comment"
    return None


def has_allow_comment(
    raw_lines: Sequence[str],
    line_no: int,
    tag: str,
    aliases: Sequence[str] = (),
    *,
    allow_prev_line: bool = True,
) -> bool:
    """Check if `faber-allow: <tag>` appears inside a real comment on `line_no` or (optionally) the immediately preceding line."""
    return extract_allow_reason(raw_lines, line_no, tag, aliases=aliases, allow_prev_line=allow_prev_line) is not None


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
        if node.func.id in {
            "CGFloat", "Double", "Float", "Int", "Int8", "Int16", "Int32", "Int64",
            "UInt8", "UInt16", "UInt32", "UInt64", "CGSize",
            "i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "i128", "u128",
            "f32", "f64", "Number",
        }:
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
    # Strip Rust numeric type suffixes: 12_i32 -> 12, 8.0f32 -> 8.0, 4u8 -> 4, 16_u128 -> 16
    cleaned = re.sub(
        r"\b(\d+(?:\.\d+)?)_?(?:i8|u8|i16|u16|i32|i64|i128|u32|u64|u128|usize|isize|f32|f64)\b",
        r"\1",
        cleaned,
    )

    # Substitute known local constants (identifier match)
    if local_constants:
        for name, val in sorted(local_constants.items(), key=lambda kv: -len(kv[0])):
            cleaned = re.sub(rf"\b{re.escape(name)}\b", str(val), cleaned)

    # Guard ast.parse against non-Python escape sequences/quotes in Swift/JS inputs
    # so zero SyntaxWarnings emit and non-numeric expressions return immediately.
    if not _HAS_DIGIT_RE.search(cleaned) or not _NUMERIC_EXPR_CHARS_RE.fullmatch(cleaned):
        return None

    try:
        tree = ast.parse(cleaned, mode="eval")
    except SyntaxError:
        return None
    return _eval_numeric_ast(tree.body)


def mobile_dimension(language: str, key: Optional[str], expr: str, prefixes: Sequence[str],
                     constants: Dict[str, float]) -> Tuple[int, Optional[float]]:
    folded = try_fold_numeric_expr(expr, constants)
    label = "@" if key is None else quote(key) or "-"
    action = evaluate("mobile-dimension", language, label, folded if folded is not None else "none",
                      bool(re.fullmatch(r"['\"]\d+%['\"]", expr)), has_token_arithmetic(expr, prefixes),
                      bool(LAUNDERING_CONTAINER_RE.search(expr)), any(p in expr for p in prefixes))
    return action, folded


def has_token_arithmetic(expr: str, token_prefixes: Sequence[str]) -> bool:
    """Detect arithmetic applied to design-system tokens (e.g. `DS.Space.md + 4`, `DS.Space.md + DS.Space.sm`, `DSTokens.spaceMd * 2`)."""
    has_token = any(p in expr for p in token_prefixes)
    if not has_token:
        return False
    # Look for arithmetic with a numeric literal OR between two operands/tokens
    # (avoid matching hyphenated CSS custom property names like `--ds-space-md`).
    if re.search(r"[+\-*/]\s*(?:CGFloat|Double|Float|Int)?\s*\(?\s*\d", expr):
        return True
    if re.search(r"\d(?:\.\d+)?(?:\.(?:dp|sp)|px|dp|sp)?\s*[+\-*/]", expr):
        return True
    if re.search(r"(?:^|\s)[+*/]\s*(?:[A-Za-z_$]|var\()", expr):
        return True
    if re.search(r"\s-\s+(?:[A-Za-z_$]|var\()", expr):
        return True
    return False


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
    if not evaluate("detector", bool(re.search(r"\bUnassigned\b", lit)), False, False,
                    bool(re.search(r"\b(?:Lorem\s+ipsum|Placeholder)\b|\bTODO\s*:", lit, re.IGNORECASE))):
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
    continuation = bool(stmt_start == 0 and idx > 0 and _CONTINUATION_TAIL_RE.search(lines[idx - 1].rstrip()))
    prev_clean = _SWIFTUI_KEYBOARD_SHORTCUT_MODIFIER_RE.sub("", _trailing_continuation_clause(lines[idx - 1])) if idx else ""
    owner = re.search(r"\b(?:owner|user|assignee|author|member|agent|person)\b", local_clause, re.IGNORECASE)
    header = False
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
                header = True
                break
    return evaluate("hotkey", bool(HOTKEY_CONTEXT_RE.search(same_line)), continuation,
                    bool(HOTKEY_CONTEXT_RE.search(prev_clean)), "=" in local_clause or "<" in local_clause,
                    bool(owner), header)


_STRING_LITERAL_FOR_PLACEHOLDER_RE = re.compile(
    r'(#+)"""[\s\S]*?"""\1|"""[\s\S]*?"""|(#+)"(?:\\.|(?!\2").)*"\2|`(?:\\.|[^`\\])*`|(["\'])(?:\\.|(?!\3).)*\3'
)


_ATTR_LOOKUP_BEFORE_RE = re.compile(
    r"\b(?:get|set|has|remove)Attribute\s*\(\s*$",
    re.IGNORECASE,
)


def find_placeholders(code: str) -> List[Tuple[int, str]]:
    """Find forbidden placeholder strings inside string literals (incl. `\"\"\"...\"\"\"` and JS template literals), excluding sanitizer checks, DOM attribute lookups & hotkey labels."""
    hits: List[Tuple[int, str]] = []
    lines = code.splitlines()
    for m in _STRING_LITERAL_FOR_PLACEHOLDER_RE.finditer(code):
        lit = m.group(0)
        if not has_placeholder_copy(lit):
            continue
        if re.fullmatch(r"['\"]placeholder['\"]", lit, re.IGNORECASE) and _ATTR_LOOKUP_BEFORE_RE.search(
            code[max(0, m.start() - 40) : m.start()]
        ):
            continue
        # Extract same-line context around the literal to skip explicit equality/sanitization checks
        line_start = code.rfind("\n", 0, m.start()) + 1
        line_end = code.find("\n", m.end())
        if line_end == -1:
            line_end = len(code)
        before = code[line_start : m.start()]
        after = code[m.end() : line_end]
        line_no = line_at_offset(code, m.start())
        col_start = m.start() - line_start
        if evaluate("placeholder", True, bool(SANITIZER_CALL_BEFORE_RE.search(before)),
                    bool(SANITIZER_AFTER_RE.search(after)),
                    is_hotkey_unassigned_context(lines, line_no, lit, col_start=col_start)):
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
