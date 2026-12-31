#!/usr/bin/env python3
"""Unified Executable HIG Audit Engine (`conformance/audit.py`).

Unifies static AST/structural checks (`conformance/gate.py` + analyzers),
live runtime `inspect` / `EvidenceBundle` grading (`conformance/grader.py` + `tier2.py`),
and optional advisory rubric rows into one deterministic JSON receipt matching
`Sources/FaberConformance/UnifiedAuditBridge.swift` 1:1.

Exit codes (RFC Section 1.5.1 & 2.4):
- 0: PASS (or advisory/inferred-only findings)
- 1: FAIL (one or more measured error/strict findings)
- 2: Usage / invalid arguments
- 3: EXIT_INFRA (unsettled frame, missing file, or infra error)
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Set

if __package__ in (None, ""):
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
    from conformance.analyzers import (  # type: ignore[import-not-found]
        analyze_arkts,
        analyze_css,
        analyze_csharp,
        analyze_kotlin,
        analyze_rust,
        analyze_swift,
        analyze_ts_html,
        analyze_xaml,
    )
    from conformance.gate import (  # type: ignore[import-not-found]
        _check_repo_level_guards,
        _collect_source_files,
        _get_git_changed_files,
        _is_allowlisted,
        _load_allowlist,
        _normalize_finding_path,
    )
    from conformance.grader import (  # type: ignore[import-not-found]
        EXIT_FAIL,
        EXIT_INFRA,
        EXIT_PASS,
        EXIT_USAGE,
        Verdict,
        clean_frame_path,
        grade_bundle,
        grade_inspect_payload,
    )
    from conformance.analyzers.common import (  # type: ignore[import-not-found]
        _consume_lang_string,
        is_token_definition_file,
        load_faber_yaml_config,
        resolve_token_prefixes,
    )
    from conformance.analyzers.rust_ast import analyze_gtk_css
    from conformance.analyzers.swift_ast import extract_swift_view_structs, is_swift_file_for_platform
    from conformance.rubric import build_rubric, MAX_SCREENS
    from conformance.surface_coverage import scan_surface_coverage, surface_coverage_warning  # type: ignore[import-not-found]
    from conformance.evidence_freshness import check_evidence_freshness  # type: ignore[import-not-found]
    from conformance.critique import run_critique  # type: ignore[import-not-found]
    from conformance.guidelines import PLATFORMS, get_rule_metadata_map, platform_key  # type: ignore[import-not-found]
    from conformance.core_adapter import evaluate
    from conformance.rules import ALL_RULES, Finding  # type: ignore[import-not-found]
else:
    from .analyzers import (
        analyze_arkts,
        analyze_css,
        analyze_csharp,
        analyze_kotlin,
        analyze_rust,
        analyze_swift,
        analyze_ts_html,
        analyze_xaml,
    )
    from .gate import (
        _check_repo_level_guards,
        _collect_source_files,
        _get_git_changed_files,
        _is_allowlisted,
        _load_allowlist,
        _normalize_finding_path,
    )
    from .grader import (
        EXIT_FAIL,
        EXIT_INFRA,
        EXIT_PASS,
        EXIT_USAGE,
        Verdict,
        clean_frame_path,
        grade_bundle,
        grade_inspect_payload,
    )
    from .analyzers.common import (
        _consume_lang_string,
        is_token_definition_file,
        load_faber_yaml_config,
        resolve_token_prefixes,
    )
    from .analyzers.rust_ast import analyze_gtk_css
    from .analyzers.swift_ast import extract_swift_view_structs, is_swift_file_for_platform
    from .rubric import build_rubric, MAX_SCREENS
    from .surface_coverage import scan_surface_coverage, surface_coverage_warning
    from .evidence_freshness import check_evidence_freshness
    from .critique import run_critique
    from .guidelines import PLATFORMS, get_rule_metadata_map, platform_key
    from .core_adapter import evaluate
    from .rules import ALL_RULES, Finding

PLATFORM_EXTENSIONS: Dict[str, Set[str]] = {
    key: set(items) for key, items in evaluate("audit-extensions").items()
}

EXTENSION_ANALYZERS = {
    ".swift": analyze_swift,
    ".css": analyze_css,
    ".js": analyze_ts_html,
    ".mjs": analyze_ts_html,
    ".cjs": analyze_ts_html,
    ".ts": analyze_ts_html,
    ".tsx": analyze_ts_html,
    ".jsx": analyze_ts_html,
    ".vue": analyze_ts_html,
    ".svelte": analyze_ts_html,
    ".html": analyze_ts_html,
    ".htm": analyze_ts_html,
    ".kt": analyze_kotlin,
    ".ets": analyze_arkts,
    ".xaml": analyze_xaml,
    ".cs": analyze_csharp,
    ".rs": analyze_rust,
}

# Explicit set of rule IDs and waiver tags eligible for inline `faber-allow:` suppression.
# Provenance (tier0), coverage/budget meta-rules (AUD-*), and arbitrary unknown IDs cannot be waived inline.
WAIVABLE_INLINE_RULES: frozenset[str] = frozenset({
    "TOK-001", "TOK-002", "TOK-003", "TOK-004", "OPT-003", "STA-001",
    "SDK-001", "SDK-004",
    "SWIFT-SHEET-FRAME", "SWIFT-NESTED-SCROLL-FORM", "SWIFT-SEGMENTED-CONDITIONAL", "SWIFT-ICON-BUTTON-HELP",
    "SWIFT-STACKED-PRESENTATION", "SWIFT-NESTED-BUTTON",
    "macos.layout.tokens", "macos.color.semantic", "macos.layout.semantic-separator",
    "macos.chrome.native", "macos.sidebar.native-selection",
    "ios.layout.tokens", "ios.layout.semantic-separator",
    "android.layout.tokens", "android.layout.semantic-separator",
    "harmony.layout.tokens", "harmony.layout.semantic-separator",
    "windows.layout.tokens", "windows.layout.semantic-separator", "windows.layout.nested-scroll",
    "android.shell.native", "nested-scroll",
    "linux.layout.tokens", "linux.layout.semantic-separator", "linux.adw.window",
    "linux.shell.no-root-webview", "linux.css.button-min-height", "linux.font.system-cjk-safe",
    "linux.style.no-prefer-dark", "linux.list.no-tree-view", "linux.actions.single-suggested",
    "linux.a11y.icon-button-name", "linux.dialog.adw-alert", "linux.nav.no-bottom-tabs-desktop",
    "linux.prefs.adw", "linux.tokens.named-colors", "linux.css.no-global-widget-override",
    "web.focus.outline-none", "WEB-OUTLINE-NONE",
    "web.a11y.div-click", "WEB-CLICKABLE-NONSEMANTIC",
    "web.a11y.img-no-alt", "WEB-IMG-NO-ALT",
    "web.a11y.block-paste", "WEB-BLOCK-PASTE",
    "web.motion.transition-all", "WEB-TRANSITION-ALL",
    "web.motion.reduced-motion", "WEB-REDUCED-MOTION",
    "web.layout.grid-overflow-375", "WEB-GRID-OVERFLOW-375",
    "web.layout.raw-vh", "WEB-RAW-VH",
    "web.typography.user-select-none", "WEB-USER-SELECT-NONE",
    "web.color.semantic", "web.chrome.no-fake-traffic-lights",
    "semantic-separator", "chrome-native", "appkit-bridge", "toolbar-hijack",
    "toolbar-label-style", "sidebar-native-selection", "macos-sidebar-fake-selection",
    "unsized-sheet", "unsized-popover", "status.placeholder",
    "raw-color", "raw-unit", "gtk4-14-css", "raw-gtk-window",
    "custom-backdrop", "sidecar-webview", "legacy-windows-interop", "ime-handled",
})

INLINE_ALLOW_COMMENT_RE = re.compile(
    r"(?://|#|/\*|<!--)\s*faber-allow:\s*([A-Za-z0-9_.-]+)(?:\s+(.*?))?(?:\*/|-->|$)"
)


def _ext_to_lang(ext: str) -> Optional[str]:
    return {
        ".swift": "swift",
        ".rs": "rust",
        ".html": "html",
        ".htm": "html",
        ".vue": "html",
        ".svelte": "html",
        ".cs": "c_sharp",
    }.get(ext.lower())


def _mask_strings_for_allow_scan(content: str, ext: str) -> str:
    """Replace string literal contents with spaces (preserving newlines/offsets) so `faber-allow:` inside strings is ignored."""
    if ext.lower() in {".xaml", ".xml"}:
        # In XML/XAML, waivers live strictly inside `<!-- ... -->` comments; blank out attribute values/text outside comments.
        out: List[str] = []
        pos = 0
        for m in re.finditer(r"<!--[\s\S]*?-->", content):
            gap = content[pos : m.start()]
            out.append("".join("\n" if c == "\n" else " " for c in gap))
            out.append(m.group(0))
            pos = m.end()
        tail = content[pos:]
        out.append("".join("\n" if c == "\n" else " " for c in tail))
        return "".join(out)

    lang = _ext_to_lang(ext)
    out = []
    i = 0
    n = len(content)
    while i < n:
        ch = content[i]
        # Never treat comment openers as string delimiters
        if ch == "/" and i + 1 < n and content[i + 1] == "/":
            nl = content.find("\n", i + 2)
            end = n if nl == -1 else nl
            out.append(content[i:end])
            i = end
            continue
        if ch == "/" and i + 1 < n and content[i + 1] == "*":
            close = content.find("*/", i + 2)
            end = n if close == -1 else close + 2
            out.append(content[i:end])
            i = end
            continue
        if ch == "<" and content.startswith("<!--", i):
            close = content.find("-->", i + 4)
            end = n if close == -1 else close + 3
            out.append(content[i:end])
            i = end
            continue
        if ch in ('"', "'", "`", "#", "r", "b", "c"):
            lit_end = _consume_lang_string(content, i, lang)
            if lit_end is not None and lit_end > i:
                out.append("".join("\n" if c == "\n" else " " for c in content[i:lit_end]))
                i = lit_end
                continue
        out.append(ch)
        i += 1
    return "".join(out)


def _scan_inline_allows(file_path: Path, root: Path, content: Optional[str] = None) -> List[Dict[str, Any]]:
    records: List[Dict[str, Any]] = []
    if content is None:
        try:
            content = file_path.read_text(encoding="utf-8")
        except OSError:
            return records
    if "faber-allow:" not in content:
        return records
    masked = _mask_strings_for_allow_scan(content, file_path.suffix)
    rel = _normalize_finding_path(str(file_path), root)
    for idx, line in enumerate(masked.splitlines(), start=1):
        m = INLINE_ALLOW_COMMENT_RE.search(line)
        if m:
            rule_id = m.group(1).strip()
            if rule_id not in WAIVABLE_INLINE_RULES:
                continue
            records.append(
                {
                    "ruleId": rule_id,
                    "reason": (m.group(2) or "explicit faber-allow").strip(),
                    "source": "static",
                    "path": rel,
                    "line": idx,
                }
            )
    return records


def _lower_level(detector: str, metadata: Dict[str, Any], key: str) -> str:
    """Neither the detector nor a pinned policy can promote the other's evidence."""
    levels = ("info", "warning", "error") if key == "severity" else ("advisory", "inferred", "measured")
    configured = metadata.get(key, detector)
    observed = (detector, configured)
    return levels[evaluate("audit-cap", levels[0] in observed, levels[1] in observed)]


def _enrich_static_finding(
    finding: Finding,
    root: Path,
    rule_meta: Dict[str, Dict[str, Any]],
) -> Dict[str, Any]:
    meta = rule_meta.get(finding.rule_id, {})
    spec = ALL_RULES.get(finding.rule_id)
    legacy_alias = finding.legacy_alias or (spec.legacy_alias if spec else None)
    if not legacy_alias and meta.get("legacy_aliases"):
        legacy_alias = str(meta["legacy_aliases"][0])
    return {
        "ruleId": meta.get("id", finding.rule_id),
        "legacyAlias": legacy_alias,
        "source": "static",
        "tier": "static",
        "severity": _lower_level(finding.severity, meta, "severity"),
        "confidence": _lower_level(finding.confidence, meta, "confidence"),
        "message": finding.message,
        "path": _normalize_finding_path(finding.path, root) if finding.path else "",
        "line": int(finding.line or 0),
        "snippet": finding.snippet,
        "elementId": "",
        "officialCitation": meta.get("official_citation"),
        "nativeFix": meta.get("native_fix"),
    }


def _enrich_live_finding(
    raw: Dict[str, Any],
    rule_meta: Dict[str, Dict[str, Any]],
) -> Dict[str, Any]:
    code = str(raw.get("code") or raw.get("ruleId") or "UNKNOWN")
    meta = rule_meta.get(code, {})
    spec = ALL_RULES.get(code)
    legacy_alias = raw.get("legacy_alias") or (spec.legacy_alias if spec else None)
    if not legacy_alias and meta.get("legacy_aliases"):
        legacy_alias = str(meta["legacy_aliases"][0])
    raw_sev = str(raw.get("severity") or "error").lower()
    severity = evaluate("baseline-rank", raw_sev in ("fail", "error"),
                        raw_sev in ("warn", "warning", "review_required"))
    return {
        "ruleId": meta.get("id", code),
        "legacyAlias": legacy_alias,
        "source": "live",
        "tier": "runtime",
        "severity": _lower_level(severity, meta, "severity"),
        "confidence": _lower_level(raw.get("confidence") or "measured", meta, "confidence"),
        "message": str(raw.get("message") or ""),
        "path": "",
        "line": 0,
        "snippet": str(raw.get("element_id") or raw.get("cell_id") or ""),
        "cellId": str(raw.get("cell_id") or ""),
        "metrics": raw.get("metrics") or {},
        "elementId": str(raw.get("element_id") or ""),
        "officialCitation": meta.get("official_citation"),
        "nativeFix": meta.get("native_fix"),
    }


def _canonical_metrics(value: Any) -> Any:
    # Swift re-encodes integral JSON doubles as integers. Preserve fractional
    # differences, which can represent a regression in the same control.
    if isinstance(value, float) and value.is_integer():
        return int(value)
    if isinstance(value, dict):
        return {k: _canonical_metrics(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_canonical_metrics(v) for v in value]
    return value


def _baseline_row(item: Dict[str, Any], protected: bool = False) -> str:
    """Encode parser output losslessly for the whitespace-delimited Rust worker."""
    fields = (
        item.get("ruleId") or item.get("rule_id") or item.get("code"),
        item.get("source"), item.get("path"), item.get("elementId") or item.get("element_id"),
        item.get("cellId") or item.get("cell_id"), item.get("snippet"), item.get("message"),
        item.get("severity", "error"),
        json.dumps(_canonical_metrics(item.get("metrics") or {}), sort_keys=True, separators=(",", ":")),
    )
    values = [str(value or "").encode("utf-8", errors="surrogatepass").hex() for value in fields]
    values.extend((str(int(item.get("confidence", "measured") == "measured")), str(int(protected))))
    return ",".join(values)


def _load_unified_baseline(baseline_path: Path, platform: str) -> List[str]:
    data = json.loads(baseline_path.read_text(encoding="utf-8"))
    if isinstance(data, dict):
        if data.get("mode") == "multi-platform" and isinstance(data.get("results"), list):
            matched = next(
                (
                    entry
                    for entry in data["results"]
                    if isinstance(entry, dict)
                    and entry.get("platform")
                    and platform_key(str(entry["platform"])) == platform
                ),
                None,
            )
            if matched is None:
                data = []
            else:
                raw_findings = matched.get("findings")
                if raw_findings is None:
                    entries: List[Any] = []
                elif isinstance(raw_findings, list):
                    entries = list(raw_findings)
                else:
                    raise ValueError(f"Invalid findings list for platform '{platform}' in {baseline_path}")
                # Preserve exact baseline round-trips for shared Apple findings deduplicated in multi-platform output.
                raw_dedup = matched.get("deduplicatedFindings")
                if raw_dedup is not None:
                    if not isinstance(raw_dedup, list):
                        raise ValueError(f"Invalid deduplicatedFindings list for platform '{platform}' in {baseline_path}")
                    entries.extend(raw_dedup)
                data = entries
        else:
            declared = data.get("platform")
            if not evaluate("baseline-platform", bool(declared), platform_key(declared) == platform if declared else False):
                return []
            data = data.get("findings") or data.get("entries") or []
    if not isinstance(data, list):
        raise ValueError(f"Invalid baseline JSON structure in {baseline_path}")
    return [_baseline_row(item) for item in data if isinstance(item, dict)]


def _compute_coverage(
    rule_meta: Dict[str, Dict[str, Any]],
    excluded: Set[str],
    *,
    static: bool,
    live: bool,
    rubric: bool,
) -> tuple[str, List[str], Dict[str, int]]:
    unique_rules: Dict[str, Dict[str, Any]] = {}
    for rule in rule_meta.values():
        if not isinstance(rule, dict):
            continue
        rid = str(rule.get("id") or "").strip()
        engine_id = str(rule.get("engine_id") or "").strip()
        if not rid or rid in excluded or (engine_id and engine_id in excluded):
            continue
        unique_rules[rid] = rule
    static_total = sum(1 for r in unique_rules.values() if r.get("tier") == "static")
    runtime_total = sum(1 for r in unique_rules.values() if r.get("tier") == "runtime")
    rubric_total = sum(1 for r in unique_rules.values() if r.get("tier") == "rubric")
    total_rules = len(unique_rules)
    checked = (static_total if static else 0) + (runtime_total if live else 0) + (rubric_total if rubric else 0)
    skipped_runtime = 0 if live else runtime_total
    if static and live:
        status = "FULL"
    elif static:
        status = "STATIC_ONLY_PARTIAL"
    elif live:
        status = "LIVE_ONLY_PARTIAL"
    elif rubric:
        status = "RUBRIC_ONLY"
    else:
        status = "UNMEASURED"
    unmeasured: List[str] = ["assets"]
    if not static:
        unmeasured.append("static")
    if not live:
        unmeasured.append("runtime")
    return (
        status,
        sorted(set(unmeasured)),
        {
            "checkedRuleCount": checked,
            "totalPlatformRules": total_rules,
            "skippedRuntimeRuleCount": skipped_runtime,
        },
    )


def _build_suppression_budget(
    suppressed: Sequence[Dict[str, Any]],
    max_allowed: Optional[int],
) -> Dict[str, Any]:
    inline_count = 0
    allowlist_count = 0
    by_rule: Dict[str, int] = {}
    for item in suppressed:
        if item.get("reason") == "faber.allowlist.json":
            allowlist_count += 1
        else:
            inline_count += 1
        rid = str(item.get("ruleId") or "unknown")
        by_rule[rid] = by_rule.get(rid, 0) + 1
    total = len(suppressed)
    exceeded = max_allowed is not None and total > max_allowed
    return {
        "inlineCount": inline_count,
        "allowlistCount": allowlist_count,
        "totalSuppressed": total,
        "maxAllowed": max_allowed,
        "exceeded": exceeded,
        "byRule": dict(sorted(by_rule.items())),
    }


_UNIVERSAL_LAYOUT_TOKEN_RULES: frozenset[str] = frozenset({
    "TOK-001",
    "macos.layout.tokens",
    "ios.layout.tokens",
    "windows.layout.tokens",
    "android.layout.tokens",
    "harmony.layout.tokens",
    "linux.layout.tokens",
    "web.layout.tokens",
})
_UNIVERSAL_COLOR_TOKEN_RULES: frozenset[str] = frozenset({
    "TOK-002",
    "macos.color.semantic",
    "ios.color.semantic",
    "windows.color.semantic",
    "android.color.semantic",
    "harmony.color.semantic",
    "linux.tokens.named-colors",
    "web.color.semantic",
})
_TYPOGRAPHY_TOKEN_RE = re.compile(
    r"(?:\bfontSize\b|\bfont-size\b|\.font\s*\(|\.system\s*\(\s*size:|\bFontSize\b|\btextSize\b|\blineHeight\b|\bline-height\b)",
    re.IGNORECASE,
)
_COLOR_HEX_RE = re.compile(r"#([0-9a-fA-F]{3,8})\b")
_COLOR_0X_RE = re.compile(r"\b0x([0-9a-fA-F]{6,8})\b")
_COLOR_SWIFT_RGB_RE = re.compile(
    r"red\s*:\s*([0-9]+(?:\.[0-9]+)?(?:\s*/\s*255(?:\.0)?)?)\s*,\s*"
    r"green\s*:\s*([0-9]+(?:\.[0-9]+)?(?:\s*/\s*255(?:\.0)?)?)\s*,\s*"
    r"blue\s*:\s*([0-9]+(?:\.[0-9]+)?(?:\s*/\s*255(?:\.0)?)?)"
)
_COLOR_CSS_RGB_RE = re.compile(
    r"\brgba?\s*\(\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)\s*,\s*(\d+(?:\.\d+)?)"
)
_FOREGROUND_COLOR_HINT_RE = re.compile(
    r"(?:\bForeground\b|\bcolor\s*[:=]|\bin property '(?:color|contentColor|textColor|tint|iconTint|borderColor|strokeColor|foreground\w*)'|\bin CSS '(?:color|fill|stroke|outline-color|border-color)'|\bforeground(?:Style|Color)\b|\btint\b|\bstroke\b|\bColor\s*\(\s*(?:\.[A-Za-z]+\s*,\s*)?red\s*:)",
    re.IGNORECASE,
)


def _srgb_lum(r: float, g: float, b: float) -> float:
    def _lin(c: float) -> float:
        c = max(0.0, min(1.0, c))
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

    return 0.2126 * _lin(r) + 0.7152 * _lin(g) + 0.0722 * _lin(b)


def _parse_rgb_unit(raw: str) -> float:
    raw = raw.strip()
    if "/" in raw:
        num, den = raw.split("/", 1)
        return float(num.strip()) / float(den.strip())
    return float(raw)


def _extract_raw_rgb_unit(text: str) -> Optional[tuple[float, float, float]]:
    m_swift = _COLOR_SWIFT_RGB_RE.search(text)
    if m_swift:
        try:
            return tuple(_parse_rgb_unit(m_swift.group(i)) for i in (1, 2, 3))  # type: ignore[return-value]
        except (ValueError, ZeroDivisionError):
            return None
    m_css = _COLOR_CSS_RGB_RE.search(text)
    if m_css:
        return (float(m_css.group(1)) / 255.0, float(m_css.group(2)) / 255.0, float(m_css.group(3)) / 255.0)
    m_0x = _COLOR_0X_RE.search(text)
    if m_0x:
        h = m_0x.group(1)
        if len(h) == 8:
            h = h[2:]
        return (int(h[0:2], 16) / 255.0, int(h[2:4], 16) / 255.0, int(h[4:6], 16) / 255.0)
    m_hex = _COLOR_HEX_RE.search(text)
    if m_hex:
        h = m_hex.group(1)
        if len(h) in (3, 4):
            r, g, b = h[0] * 2, h[1] * 2, h[2] * 2
        elif len(h) in (6, 8):
            r, g, b = h[0:2], h[2:4], h[4:6]
        else:
            return None
        return (int(r, 16) / 255.0, int(g, 16) / 255.0, int(b, 16) / 255.0)
    return None


def _is_low_contrast_raw_color(snippet: str, message: str) -> bool:
    combined = f"{snippet} {message}"
    rgb = _extract_raw_rgb_unit(combined)
    if rgb is None:
        return False
    lum = _srgb_lum(*rgb)
    dark_lum = _srgb_lum(0x1C / 255.0, 0x1C / 255.0, 0x1E / 255.0)
    c_light = 1.05 / (lum + 0.05)
    c_dark = (max(lum, dark_lum) + 0.05) / (min(lum, dark_lum) + 0.05)
    # Flag muddy mid-tones that cannot reach AAA (7:1) on either light or dark surfaces.
    return max(c_light, c_dark) < 7.0


def _has_generated_ds_tokens(root: Path, files: Sequence[Path]) -> bool:
    for fpath in files:
        if "Generated" in fpath.parts and re.search(r"(?:DS|Token|Color|Theme)", fpath.stem, re.IGNORECASE):
            return True
    gen_dir = root / "Generated"
    if gen_dir.is_dir():
        for cand in gen_dir.rglob("*"):
            if cand.is_file() and re.search(r"(?:DS|Token|Color|Theme)", cand.stem, re.IGNORECASE):
                return True
    return False


def _resolve_effective_token_mode(
    token_mode: str,
    faber_cfg: Dict[str, Any],
    platform: str,
    root: Path,
    files: Sequence[Path],
) -> str:
    mode = (token_mode or "strict").strip().lower()
    if mode not in ("auto", "strict", "universal"):
        raise ValueError(f"Unknown token_mode: {token_mode}")
    if mode in ("strict", "universal"):
        return mode
    has_cfg_tokens = bool(faber_cfg.get("token_files")) or bool(resolve_token_prefixes(faber_cfg, platform))
    if has_cfg_tokens or _has_generated_ds_tokens(root, files):
        return "strict"
    return "universal"


def _apply_universal_token_policy(enriched: Dict[str, Any]) -> None:
    rid = str(enriched.get("ruleId") or "")
    snippet = str(enriched.get("snippet") or "")
    message = str(enriched.get("message") or "")
    if rid in _UNIVERSAL_LAYOUT_TOKEN_RULES:
        if _TYPOGRAPHY_TOKEN_RE.search(snippet) or _TYPOGRAPHY_TOKEN_RE.search(message):
            if enriched.get("severity") == "error":
                enriched["severity"] = "warning"
        else:
            enriched["severity"] = "info"
    elif rid in _UNIVERSAL_COLOR_TOKEN_RULES:
        low_msg = message.lower()
        if (
            "invalid alpha" in low_msg
            or "focus/border ring" in low_msg
            or "focus ring" in low_msg
            or "focus halo" in low_msg
            or ":focus rule mutates" in low_msg
            or "traffic light" in low_msg
        ):
            return
        if _is_low_contrast_raw_color(snippet, message) and (
            _FOREGROUND_COLOR_HINT_RE.search(snippet)
            or _FOREGROUND_COLOR_HINT_RE.search(message)
        ):
            if enriched.get("severity") == "error":
                enriched["severity"] = "warning"
        else:
            enriched["severity"] = "info"


def run_unified_audit(
    *,
    target_path: Optional[Path] = None,
    inspect_payload: Optional[Dict[str, Any]] = None,
    bundle_dir: Optional[Path] = None,
    image_path: Optional[Path] = None,
    platform: str = "web",
    static: Optional[bool] = None,
    live: bool = False,
    rubric: bool = False,
    strict: bool = True,
    token_mode: str = "strict",
    include_inferred: bool = False,
    changed_only: bool = False,
    git_ref: str = "HEAD",
    baseline_path: Optional[Path] = None,
    allowlist_path: Optional[Path] = None,
    advisory_findings: Optional[Sequence[Dict[str, Any]]] = None,
    project_rules: Optional[Dict[str, Any]] = None,
    max_suppressions: Optional[int] = None,
    require_full: bool = False,
    evidence_receipt_path: Optional[Path] = None,
    critique: bool = False,
    require_critique: bool = False,
    author_family: Optional[str] = None,
    source_paths: Optional[Sequence[Path]] = None,
    skip_surface_coverage: bool = False,
) -> Dict[str, Any]:
    """Run unified static + live + advisory HIG audit and return a structured receipt."""
    if skip_surface_coverage and require_full:
        raise ValueError("--skip-surface-coverage cannot be combined with --require-full")
    if static is None:
        static = not rubric
    platform = platform_key(platform)
    if platform not in PLATFORMS:
        raise ValueError(f"Unknown audit platform: {platform}")
    # The Swift resolver binds this policy to the project's exact release and
    # target era. Filter before applying any allowlist or baseline budget.
    rule_meta = project_rules["metadata"] if project_rules is not None else get_rule_metadata_map(platform)
    excluded = set(project_rules["excluded"]) if project_rules is not None else set()
    if project_rules is not None:
        # A historical pack cannot explicitly exclude rules that did not yet
        # exist. Canonical guideline IDs and their legacy aliases require pack
        # membership. Core checks without a guideline ID (e.g. provenance,
        # token and evidence guards) remain independent of the project era.
        for spec in ALL_RULES.values():
            canonical = spec.canonical_id
            if evaluate("audit-exclude", bool(canonical), canonical in rule_meta, canonical in excluded):
                excluded.add(spec.rule_id)
                if spec.legacy_alias:
                    excluded.add(spec.legacy_alias)
    findings: List[Dict[str, Any]] = []
    provenance = set()
    suppressed: List[Dict[str, Any]] = []
    files_scanned = 0
    elements_inspected = 0
    contrast_report: Optional[Dict[str, Any]] = None
    reason: Optional[str] = None
    static_executed = False
    live_executed = False
    surface_coverage: Optional[Dict[str, Any]] = None
    evidence_freshness: Optional[Dict[str, Any]] = None
    critique_result: Optional[Dict[str, Any]] = None
    faber_cfg: Dict[str, Any] = {}
    cfg_max_suppressions: Optional[int] = None
    effective_token_mode = token_mode if token_mode in ("strict", "universal") else "strict"
    if target_path is not None:
        cfg_root = target_path.resolve()
        cfg_root = cfg_root if cfg_root.is_dir() else cfg_root.parent
        if cfg_root.exists():
            faber_cfg = load_faber_yaml_config(cfg_root)
            cfg_max_suppressions = faber_cfg.get("max_suppressions")

    # 1. Static pass
    if static and target_path is not None:
        resolved = target_path.resolve()
        if not resolved.exists():
            cov_status, unmeasured, cov_info = _compute_coverage(
                rule_meta, excluded, static=False, live=False, rubric=rubric
            )
            return {
                "schemaVersion": "1.0",
                "verdict": Verdict.INFRA_ERROR.value,
                "exitCode": EXIT_INFRA,
                "platform": platform,
                "strict": strict,
                "modes": {"static": static, "live": live, "rubric": rubric},
                "coverageStatus": cov_status,
                "unmeasuredTiers": unmeasured,
                "coverage": cov_info,
                "suppressionBudget": _build_suppression_budget(suppressed, max_suppressions),
                "summary": {
                    "totalFindings": 0,
                    "measuredCount": 0,
                    "inferredCount": 0,
                    "advisoryCount": 0,
                    "suppressedCount": 0,
                    "filesScanned": 0,
                    "elementsInspected": 0,
                },
                "contrast": None,
                "findings": [],
                "suppressed": [],
                "baseline": None,
                "reason": f"TARGET_NOT_FOUND:{resolved}",
            }

        root = resolved if resolved.is_dir() else resolved.parent
        allowlist = _load_allowlist(root, allowlist_path)
        effective_source_paths: Optional[Sequence[Path]] = source_paths
        if not effective_source_paths and resolved.is_dir() and faber_cfg:
            manifest_dir = faber_cfg.get("manifest_dir")
            cfg_sp = (faber_cfg.get("source_paths_by_platform") or {}).get(platform) or []
            if manifest_dir is not None and resolved == manifest_dir and cfg_sp:
                existing_sp = [Path(p) for p in cfg_sp if (root / p).exists()]
                if existing_sp:
                    effective_source_paths = existing_sp
        resolved_source_paths: List[Path] = []
        if effective_source_paths:
            for sp in effective_source_paths:
                sp_path = sp if sp.is_absolute() else (root / sp)
                sp_resolved = sp_path.resolve()
                if sp_resolved.exists():
                    resolved_source_paths.append(sp_resolved)
            if allowlist_path is None:
                seen_allow = {
                    (e.get("_scope_dir"), e.get("rule"), e.get("path", ""), e.get("justification"))
                    for e in allowlist
                }
                for sp_resolved in resolved_source_paths:
                    if not sp_resolved.is_dir() or sp_resolved == root.resolve():
                        continue
                    sub_cand = sp_resolved / "faber.allowlist.json"
                    if not sub_cand.is_file():
                        continue
                    try:
                        sub_data = json.loads(sub_cand.read_text(encoding="utf-8"))
                        sub_raw = sub_data.get("allow", []) if isinstance(sub_data, dict) else []
                        for e in sub_raw:
                            if not isinstance(e, dict) or not e.get("rule") or not e.get("justification"):
                                continue
                            copied = dict(e)
                            copied["_scope_dir"] = str(sp_resolved)
                            key = (copied["_scope_dir"], copied.get("rule"), copied.get("path", ""), copied.get("justification"))
                            if key not in seen_allow:
                                seen_allow.add(key)
                                allowlist.append(copied)
                    except Exception:
                        pass
        changed_paths: Optional[Set[Path]] = None
        if changed_only:
            changed_paths = _get_git_changed_files(root, git_ref=git_ref)

        allowed_exts = PLATFORM_EXTENSIONS.get(platform)
        raw_static: List[Finding] = []
        if platform in ("windows", "macos", "linux"):
            guard_roots = resolved_source_paths if effective_source_paths else [resolved]
            seen_guard_keys: Set[tuple[str, str, int, str]] = set()
            for guard_root in guard_roots:
                for gf in _check_repo_level_guards(guard_root, changed_paths=changed_paths):
                    gkey = (gf.rule_id, gf.path or "", int(gf.line or 0), gf.message)
                    if gkey not in seen_guard_keys:
                        seen_guard_keys.add(gkey)
                        raw_static.append(gf)

        files: List[Path]
        if effective_source_paths:
            seen_files: Set[Path] = set()
            collected: List[Path] = []
            for sp_resolved in resolved_source_paths:
                for candidate in _collect_source_files(sp_resolved, changed_paths=changed_paths):
                    key = candidate.resolve()
                    if key not in seen_files:
                        seen_files.add(key)
                        collected.append(candidate)
            files = sorted(collected, key=lambda p: str(p))
        else:
            files = _collect_source_files(resolved, changed_paths=changed_paths)
        if allowed_exts is not None:
            files = [f for f in files if f.suffix.lower() in allowed_exts]

        if not faber_cfg:
            faber_cfg = load_faber_yaml_config(root)
            cfg_max_suppressions = faber_cfg.get("max_suppressions")
        extra_token_files = faber_cfg["token_files"]
        extra_token_prefixes = resolve_token_prefixes(faber_cfg, platform)
        effective_token_mode = _resolve_effective_token_mode(token_mode, faber_cfg, platform, root, files)
        inline = {}
        files_scanned = 0
        swift_module_views: Dict[str, str] = {}
        cached_sources: Dict[Path, str] = {}
        for fpath in files:
            if fpath.suffix.lower() != ".swift":
                continue
            src = fpath.read_text(encoding="utf-8")
            if not is_swift_file_for_platform(fpath, src, platform, root=root):
                continue
            cached_sources[fpath] = src
            swift_module_views.update(extract_swift_view_structs(src, platform=platform))

        for fpath in files:
            ext = fpath.suffix.lower()
            if ext == ".swift":
                if fpath not in cached_sources:
                    continue
                src = cached_sources[fpath]
            else:
                src = fpath.read_text(encoding="utf-8")
            files_scanned += 1
            for item in _scan_inline_allows(fpath, root, content=src):
                if item["ruleId"] not in excluded:
                    inline[(item["path"], item["line"], item["ruleId"])] = item
                    suppressed.append(item)
            if ext == ".swift":
                file_findings = analyze_swift(
                    fpath,
                    src,
                    platform=platform,
                    mask_platform_branches=True,
                    extra_token_prefixes=extra_token_prefixes,
                    module_views=swift_module_views,
                )
            elif platform == "linux" and ext == ".css":
                file_findings = analyze_gtk_css(
                    fpath, src, extra_token_prefixes=extra_token_prefixes, token_mode=effective_token_mode
                )
            elif ext == ".rs":
                file_findings = analyze_rust(
                    fpath, src, extra_token_prefixes=extra_token_prefixes, token_mode=effective_token_mode
                )
            else:
                file_findings = EXTENSION_ANALYZERS[ext](
                    fpath, src, extra_token_prefixes=extra_token_prefixes
                )
            if extra_token_files and is_token_definition_file(fpath, src, extra_token_files):
                file_findings = [f for f in file_findings if f.rule_id != "TOK-002"]
            raw_static.extend(file_findings)
        static_executed = files_scanned > 0
        if not skip_surface_coverage:
            surface_coverage = scan_surface_coverage(resolved, platform=platform, faber_cfg=faber_cfg)

        for sf in raw_static:
            if sf.rule_id in excluded or sf.legacy_alias in excluded:
                continue
            enriched = _enrich_static_finding(sf, root, rule_meta)
            ids = (sf.rule_id, sf.legacy_alias, enriched["ruleId"])
            inline_match = any(
                key in WAIVABLE_INLINE_RULES and (enriched["path"], line, key) in inline
                for key in ids
                for line in (sf.line, sf.line - 1)
            )
            if evaluate("gate-filter", sf.tier == "tier0", inline_match, False, False) == 1:
                continue
            allowed = _is_allowlisted(sf, allowlist, enriched["ruleId"])
            if evaluate("gate-filter", sf.tier == "tier0", allowed, False, False) == 1:
                suppressed.append(
                    {
                        "ruleId": sf.rule_id,
                        "reason": "faber.allowlist.json",
                        "source": "static",
                        "path": _normalize_finding_path(sf.path, root),
                        "line": int(sf.line or 0),
                    }
                )
                continue
            if sf.tier == "tier0":
                provenance.add(enriched["ruleId"])
            if effective_token_mode == "universal":
                _apply_universal_token_policy(enriched)
            findings.append(enriched)

    # 2. Live pass
    if live:
        live_report: Optional[Dict[str, Any]] = None
        if inspect_payload is not None:
            live_report = grade_inspect_payload(
                inspect_payload,
                image_path=image_path,
                platform_override=platform,
            )
            # Optional inline faberAllow entries inside inspect payload
            raw_allows = inspect_payload.get("faberAllow") or []
            allow_map: Dict[str, str] = {}
            for entry in raw_allows:
                if isinstance(entry, dict) and entry.get("rule"):
                    allow_map[str(entry["rule"])] = str(entry.get("reason") or "explicit faber-allow")
        elif bundle_dir is not None:
            live_report = grade_bundle(bundle_dir, platform_override=platform)
            allow_map = {}
        else:
            live_report = {
                "verdict": Verdict.SKIPPED.value,
                "reason": "NO_LIVE_OBSERVATION",
                "exitCodeHint": EXIT_INFRA,
                "contrast": {
                    "contrastStatus": "UNMEASURED",
                    "checkedColorPairs": 0,
                    "minTextRatio": None,
                    "minUIRatio": None,
                },
                "summary": {"elementsInspected": 0},
                "findings": [],
            }
            allow_map = {}

        contrast_report = live_report.get("contrast")
        elements_inspected = int((live_report.get("summary") or {}).get("elementsInspected") or 0)

        observed = (inspect_payload or {}).get("platform") or live_report.get("platform")
        if observed and observed != "unknown" and platform_key(observed) != platform:
            live_report = {"verdict": Verdict.INFRA_ERROR.value, "reason": "PLATFORM_MISMATCH"}
            contrast_report = None
        if evaluate("audit-gap", live_report.get("exitCodeHint") == EXIT_INFRA,
                    live_report.get("verdict") == Verdict.INFRA_ERROR.value,
                    live_report.get("verdict") == Verdict.SKIPPED.value):
            reason = str(live_report.get("reason") or "INFRA_ERROR")
            effective_max_early = max_suppressions if max_suppressions is not None else cfg_max_suppressions
            cov_status, unmeasured, cov_info = _compute_coverage(
                rule_meta, excluded, static=static_executed, live=False, rubric=rubric
            )
            return {
                "schemaVersion": "1.0",
                "verdict": live_report.get("verdict", Verdict.SKIPPED.value),
                "exitCode": EXIT_INFRA,
                "platform": platform,
                "strict": strict,
                "modes": {"static": static, "live": live, "rubric": rubric},
                "coverageStatus": cov_status,
                "unmeasuredTiers": unmeasured,
                "coverage": cov_info,
                "suppressionBudget": _build_suppression_budget(suppressed, effective_max_early),
                "summary": {
                    "totalFindings": len(findings),
                    "measuredCount": sum(1 for f in findings if f["confidence"] == "measured"),
                    "inferredCount": 0,
                    "advisoryCount": 0,
                    "suppressedCount": len(suppressed),
                    "filesScanned": files_scanned,
                    "elementsInspected": elements_inspected,
                },
                "contrast": contrast_report,
                "findings": findings,
                "suppressed": suppressed,
                "baseline": None,
                "reason": reason,
            }

        live_executed = True
        contrast_failed = False
        for lf in live_report.get("findings", []):
            enriched = _enrich_live_finding(lf, rule_meta)
            rid = enriched["ruleId"]
            alias = enriched.get("legacyAlias")
            if rid in excluded or alias in excluded or lf.get("code") in excluded:
                continue
            if str(lf.get("code")).startswith("contrast.") and enriched["confidence"] == "measured":
                contrast_failed = True
            allow_reason = allow_map.get(rid) or allow_map.get(lf.get("code")) or allow_map.get(alias)
            if allow_reason:
                suppressed.append(
                    {
                        "ruleId": rid,
                        "reason": allow_reason,
                        "source": "live",
                        "path": enriched.get("elementId") or "",
                        "line": 0,
                    }
                )
                continue
            findings.append(enriched)

        if project_rules is not None and contrast_report:
            contrast_codes = ("contrast.wcag-aa.text", "contrast.wcag-aa.ui", "contrast.apca.text", "contrast.apca.ui")
            measured = any(code in rule_meta and code not in excluded and
                           rule_meta[code].get("confidence") == "measured" for code in contrast_codes)
            status = evaluate("baseline-contrast", measured, bool(contrast_report["checkedColorPairs"]), contrast_failed)
            if status == "UNMEASURED":
                contrast_report = {"contrastStatus": "UNMEASURED", "checkedColorPairs": 0,
                                   "minTextRatio": None, "minUIRatio": None}
            else:
                contrast_report["contrastStatus"] = status

    # 3. Optional advisory rubric findings (never exit 1)
    shelf = None
    if rubric:
        shelf, prompts = build_rubric(
            platform, rule_meta, excluded, inspect=inspect_payload, image=image_path,
            bundle=bundle_dir or target_path, pinned=project_rules is not None,
        )
        for af in [*prompts, *(advisory_findings or [])[:MAX_SCREENS]]:
            if af.get("ruleId") in excluded:
                continue
            findings.append(
                {
                    "ruleId": str(af.get("ruleId") or "advisory.taste"),
                    "legacyAlias": af.get("legacyAlias"),
                    "source": "rubric",
                    "tier": "rubric",
                    "severity": "info",
                    "confidence": "advisory",
                    "message": str(af.get("message") or ""),
                    "path": str(af.get("path") or ""),
                    "line": int(af.get("line") or 0),
                    "snippet": str(af.get("snippet") or ""),
                    "elementId": str(af.get("elementId") or ""),
                    "officialCitation": af.get("officialCitation"),
                    "nativeFix": af.get("nativeFix"),
                }
            )

    # 4. Hide `inferred` findings unless --include-inferred
    if not evaluate("baseline-show", True, include_inferred):
        findings = [f for f in findings if f.get("confidence") != "inferred"]

    # 5. Apply optional --baseline ratchet
    baseline_meta: Optional[Dict[str, Any]] = None
    if baseline_path is not None and (static or live):
        try:
            baseline = _load_unified_baseline(baseline_path, platform)
        except (OSError, ValueError):
            reason = "INVALID_BASELINE"
            baseline = []
        records = [_baseline_row(item, item["ruleId"] in provenance) for item in findings]
        result = evaluate("baseline-pair", len(baseline), *baseline, *records)
        waived = result["waived"]
        if len(waived) != len(findings):
            raise ValueError("Incomplete Rust baseline result")
        findings = [item for item, consumed in zip(findings, waived) if not consumed]
        baseline_meta = {
            "path": str(baseline_path),
            "suppressedCount": sum(waived),
            "newFindingsCount": len(findings),
            "resolvedCount": result["resolved"],
        }

    # 6. Coverage honesty, suppression budget ratchet & --require-full gate (never waived by baseline)
    coverage_status, unmeasured_tiers, coverage_info = _compute_coverage(
        rule_meta, excluded, static=static_executed, live=live_executed, rubric=rubric
    )
    effective_max_suppressions = max_suppressions if max_suppressions is not None else cfg_max_suppressions
    suppression_budget = _build_suppression_budget(suppressed, effective_max_suppressions)
    if suppression_budget["exceeded"]:
        findings.append(
            {
                "ruleId": "AUD-SUPPRESSION-BUDGET",
                "legacyAlias": None,
                "source": "static",
                "tier": "static",
                "severity": "error",
                "confidence": "measured",
                "message": (
                    f"Suppression budget exceeded: {suppression_budget['totalSuppressed']} active suppression(s) "
                    f"> max allowed {effective_max_suppressions}."
                ),
                "path": "",
                "line": 0,
                "snippet": "",
                "elementId": "",
                "officialCitation": None,
                "nativeFix": "Remove faber-allow comments/allowlist entries or raise audit.max_suppressions in faber.yaml.",
            }
        )
    if require_full and coverage_status != "FULL":
        findings.append(
            {
                "ruleId": "AUD-INCOMPLETE-COVERAGE",
                "legacyAlias": None,
                "source": "audit",
                "tier": "runtime" if "runtime" in unmeasured_tiers else "static",
                "severity": "error",
                "confidence": "measured",
                "message": (
                    f"Incomplete audit coverage ({coverage_status}); "
                    f"unmeasured tiers: {', '.join(unmeasured_tiers)}."
                ),
                "path": "",
                "line": 0,
                "snippet": "",
                "elementId": "",
                "officialCitation": None,
                "nativeFix": "Run both static and live audits (or use `faber check`) for full coverage.",
            }
        )

    # 7. Wave 3: surface-inventory completeness, SHA-bound evidence freshness, optional critique
    if surface_coverage is not None and require_full and surface_coverage.get("status") != "FULL":
        missing_parts: List[str] = []
        if surface_coverage.get("missingSurfaces"):
            missing_parts.append(f"uncovered={', '.join(surface_coverage['missingSurfaces'])}")
        if surface_coverage.get("missingEmptyStates"):
            missing_parts.append(f"missingEmpty={', '.join(surface_coverage['missingEmptyStates'])}")
        findings.append(
            {
                "ruleId": "AUD-SURFACE-COVERAGE",
                "legacyAlias": None,
                "source": "audit",
                "tier": "static",
                "severity": "error",
                "confidence": "measured",
                "message": (
                    f"Surface inventory coverage is {surface_coverage.get('status')} "
                    f"({surface_coverage.get('coveredSurfaces')}/{surface_coverage.get('declaredSurfaces')} covered"
                    f"{'; ' + '; '.join(missing_parts) if missing_parts else ''})."
                ),
                "path": "",
                "line": 0,
                "snippet": "",
                "elementId": "",
                "officialCitation": None,
                "nativeFix": "Declare every sheet, popover, settings tab, and workspace route with empty+populated fixtures in faber.yaml.",
            }
        )

    if target_path is not None:
        fresh_root = target_path.resolve()
        if fresh_root.exists():
            fresh_dir = fresh_root if fresh_root.is_dir() else fresh_root.parent
            evidence_freshness = check_evidence_freshness(
                fresh_dir,
                evidence_receipt_path=evidence_receipt_path,
                strict=strict,
                require_full=require_full,
            )
            findings.extend(evidence_freshness.get("findings") or [])
    elif evidence_receipt_path is not None:
        fallback_dir = evidence_receipt_path.resolve().parent if evidence_receipt_path.exists() else Path.cwd()
        evidence_freshness = check_evidence_freshness(
            fallback_dir,
            evidence_receipt_path=evidence_receipt_path,
            strict=strict,
            require_full=require_full,
        )
        findings.extend(evidence_freshness.get("findings") or [])

    if critique or require_critique:
        panels: List[Dict[str, Any]] = []
        if shelf is not None and isinstance(shelf.get("screens"), list):
            for s in shelf["screens"]:
                if isinstance(s, dict):
                    panels.append({
                        "panelId": str(s.get("id") or "panel"),
                        "bounds": s.get("bounds"),
                        "image": s.get("image"),
                        "citation": s.get("citation"),
                    })
        elif live:
            if inspect_payload is not None:
                panels.append({
                    "panelId": str(inspect_payload.get("snapshot") or inspect_payload.get("id") or "live-inspect"),
                    "bounds": inspect_payload.get("viewport"),
                    "image": str(image_path) if image_path else None,
                    "elements": inspect_payload.get("nodes") if isinstance(inspect_payload.get("nodes"), list) else [],
                })
            elif bundle_dir is not None and bundle_dir.is_dir():
                if __package__ in (None, ""):
                    from conformance.rubric import _bundle_screens  # type: ignore[import-not-found]
                else:
                    from .rubric import _bundle_screens
                for screen_id, data, frame_path in _bundle_screens(bundle_dir, platform):
                    panels.append({
                        "panelId": screen_id,
                        "bounds": data.get("viewport"),
                        "image": str(frame_path) if frame_path else None,
                        "elements": data.get("nodes") if isinstance(data.get("nodes"), list) else [],
                    })
        repo_for_critique = (
            (target_path.resolve() if target_path.resolve().is_dir() else target_path.resolve().parent)
            if target_path is not None and target_path.resolve().exists()
            else None
        )
        critique_result = run_critique(
            platform=platform,
            panels=panels,
            author_family=author_family,
            repo_root=repo_for_critique,
            detectors_metrics={"findingCount": len(findings)},
            require_critique=require_critique,
            som=True,
        )
        if require_critique and critique_result.get("exitCode", 0) != 0:
            findings.append(
                {
                    "ruleId": "AUD-CRITIQUE-REQUIRED",
                    "legacyAlias": None,
                    "source": "critique",
                    "tier": "runtime",
                    "severity": "error",
                    "confidence": "measured",
                    "message": (
                        f"Required cross-family critique status={critique_result.get('status')} "
                        f"(reason={critique_result.get('reason')}, evaluator={critique_result.get('evaluatorFamily')})."
                    ),
                    "path": "",
                    "line": 0,
                    "snippet": "",
                    "elementId": "",
                    "officialCitation": None,
                    "nativeFix": "Configure a decoupled cross-family evaluator via FABER_CRITIQUE_CMD or omit --require-critique.",
                }
            )

    measured_count = sum(1 for f in findings if f["confidence"] == "measured")
    inferred_count = sum(1 for f in findings if f["confidence"] == "inferred")
    advisory_count = sum(1 for f in findings if f["confidence"] == "advisory")

    failed = any(evaluate("blocks", f["confidence"] == "measured", f["severity"] == "error",
                          f["severity"] == "warning", strict) for f in findings)
    exit_code = evaluate("gate", reason == "INVALID_BASELINE", failed)
    verdict = {EXIT_PASS: Verdict.PASS, EXIT_FAIL: Verdict.FAIL, EXIT_INFRA: Verdict.INFRA_ERROR}[exit_code]

    return {
        "schemaVersion": "1.0",
        "verdict": verdict.value,
        "exitCode": exit_code,
        "platform": platform,
        "strict": strict,
        "tokenMode": effective_token_mode,
        "modes": {"static": static, "live": live, "rubric": rubric},
        "coverageStatus": coverage_status,
        "unmeasuredTiers": unmeasured_tiers,
        "coverage": coverage_info,
        "suppressionBudget": suppression_budget,
        "summary": {
            "totalFindings": len(findings),
            "measuredCount": measured_count,
            "inferredCount": inferred_count,
            "advisoryCount": advisory_count,
            "suppressedCount": len(suppressed),
            "filesScanned": files_scanned,
            "elementsInspected": elements_inspected,
        },
        "contrast": contrast_report,
        "findings": findings,
        "suppressed": suppressed,
        "baseline": baseline_meta,
        **({"rubric": shelf} if shelf is not None else {}),
        **({"surfaceCoverage": surface_coverage} if surface_coverage is not None else {}),
        **({"evidenceFreshness": evidence_freshness} if evidence_freshness is not None else {}),
        **({"headSha": evidence_freshness.get("headSha")} if evidence_freshness is not None and evidence_freshness.get("headSha") else {}),
        **({"visualEvidenceSha": evidence_freshness.get("visualEvidenceSha")} if evidence_freshness is not None and evidence_freshness.get("visualEvidenceSha") else {}),
        **({"critique": critique_result} if critique_result is not None else {}),
        "reason": reason,
    }


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        prog="faber-audit",
        description="Faber Unified Executable HIG Audit (static + live + rubric).",
    )
    parser.add_argument("--target", type=Path, default=None, help="Source directory or file for static audit")
    parser.add_argument(
        "--source-paths",
        dest="source_paths",
        action="append",
        type=Path,
        default=None,
        help="Optional subset of source directories/files to scan under --target (repeatable)",
    )
    parser.add_argument(
        "--skip-surface-coverage",
        dest="skip_surface_coverage",
        action="store_true",
        help="Skip embedded surface_coverage scan (used when caller runs it once per repo)",
    )
    parser.add_argument(
        "--geometry-json",
        "--inspect-json",
        dest="geometry_json",
        type=Path,
        default=None,
        help="Live `faber inspect` or geometry JSON file",
    )
    parser.add_argument("--bundle", type=Path, default=None, help="EvidenceBundle directory for live audit")
    parser.add_argument("--image", type=Path, default=None, help="Captured frame PNG for --geometry-json")
    parser.add_argument("--platform", type=platform_key, choices=PLATFORMS, default="web", help="Target platform (default: web)")
    parser.add_argument("--static", action="store_true", help="Enable static AST/structural checks")
    parser.add_argument("--live", action="store_true", help="Enable live geometry/contrast/tier2 checks")
    parser.add_argument("--rubric", action="store_true", help="Enable Tier 3 advisory rubric checks (exit 0)")
    parser.add_argument("--strict", action="store_true", help="Treat measured warnings as failures")
    parser.add_argument(
        "--token-mode",
        choices=("auto", "strict", "universal"),
        default="strict",
        help="Token rule mode: strict (default, legacy), universal (downgrade spacing/frame literals to info), or auto (strict iff faber.yaml token config or Generated/ tokens exist)",
    )
    parser.add_argument("--include-inferred", action="store_true", help="Include inferred findings (exit 0)")
    parser.add_argument("--changed-only", action="store_true", help="Scan only git-changed files")
    parser.add_argument("--git-ref", type=str, default="HEAD", help="Git ref for --changed-only")
    def _non_negative_int(raw: str) -> int:
        val = int(raw)
        if val < 0:
            raise argparse.ArgumentTypeError("must be a non-negative integer")
        return val

    parser.add_argument("--baseline", type=Path, default=None, help="Baseline ratchet JSON file")
    parser.add_argument("--allowlist", type=Path, default=None, help="Optional faber.allowlist.json")
    parser.add_argument("--max-suppressions", type=_non_negative_int, default=None, help="Fail if active suppressions exceed N")
    parser.add_argument("--require-full", action="store_true", help="Fail if coverageStatus != FULL")
    parser.add_argument("--evidence-receipt", type=Path, default=None, help="Saved visual/matrix receipt JSON to check against HEAD")
    parser.add_argument("--critique", action="store_true", help="Run opt-in decoupled Analyze-then-Judge critique")
    parser.add_argument("--require-critique", action="store_true", help="Fail if --critique is UNMEASURED or reports FAIL items")
    parser.add_argument("--author-family", type=str, default=None, help="Explicit author model family for cross-family critique enforcement")
    parser.add_argument("--project-rules", type=Path, help=argparse.SUPPRESS)
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON")
    args = parser.parse_args(argv)

    if args.skip_surface_coverage and args.require_full:
        parser.error("--skip-surface-coverage cannot be combined with --require-full")
        return EXIT_USAGE

    implicit = not (args.static or args.live or args.rubric)
    run_static = args.static or (implicit and args.target is not None)
    run_live = args.live or (implicit and (args.geometry_json is not None or args.bundle is not None))

    if not run_static and not run_live and not args.rubric:
        parser.error("Provide --target and/or --geometry-json / --bundle")
        return EXIT_USAGE

    inspect_payload = None
    if args.geometry_json is not None:
        try:
            inspect_payload = json.loads(args.geometry_json.read_text(encoding="utf-8"))
            if not isinstance(inspect_payload, dict):
                raise ValueError("Expected an observation object")
            if args.image is None:
                args.image = clean_frame_path(inspect_payload, args.geometry_json.parent)
        except (OSError, ValueError, RuntimeError):
            inspect_payload = {"status": "INFRA_ERROR", "reason": "INVALID_INSPECT_EVIDENCE"}

    try:
        receipt = run_unified_audit(
            target_path=args.target,
            inspect_payload=inspect_payload,
            bundle_dir=args.bundle,
            image_path=args.image,
            platform=args.platform,
            static=run_static,
            live=run_live,
            rubric=args.rubric,
            strict=args.strict,
            token_mode=args.token_mode,
            include_inferred=args.include_inferred,
            changed_only=args.changed_only,
            git_ref=args.git_ref,
            baseline_path=args.baseline,
            allowlist_path=args.allowlist,
            project_rules=json.loads(args.project_rules.read_text(encoding="utf-8")) if args.project_rules else None,
            max_suppressions=args.max_suppressions,
            require_full=args.require_full,
            evidence_receipt_path=args.evidence_receipt,
            critique=args.critique,
            require_critique=args.require_critique,
            author_family=args.author_family,
            source_paths=args.source_paths,
            skip_surface_coverage=args.skip_surface_coverage,
        )
    except ValueError as exc:
        if args.json:
            print(json.dumps({
                "schemaVersion": "1.0",
                "verdict": Verdict.INFRA_ERROR.value,
                "exitCode": EXIT_USAGE,
                "platform": args.platform,
                "strict": args.strict,
                "findings": [],
                "suppressed": [],
                "reason": str(exc),
            }, indent=2))
        else:
            print(f"ERROR: {exc}", file=sys.stderr)
        return EXIT_USAGE

    if args.json:
        print(json.dumps(receipt, indent=2))
    else:
        print(
            f"[{receipt['verdict']}] platform={receipt['platform']} "
            f"findings={receipt['summary']['totalFindings']} "
            f"suppressed={receipt['summary']['suppressedCount']}"
        )
        cov_status = receipt.get("coverageStatus", "FULL")
        sup_count = receipt["summary"]["suppressedCount"]
        cov = receipt.get("coverage") or {}
        if cov_status != "FULL" or sup_count > 0:
            clauses: List[str] = []
            skipped_rt = int(cov.get("skippedRuntimeRuleCount") or 0)
            if skipped_rt > 0:
                clauses.append(f"{skipped_rt} runtime rules UNMEASURED")
            unmeasured = receipt.get("unmeasuredTiers") or []
            if unmeasured:
                clauses.append(f"unmeasured tiers: {', '.join(unmeasured)}")
            if sup_count > 0:
                clauses.append(f"{sup_count} faber-allow suppressions active")
            print(f"WARNING: {cov_status} — {'; '.join(clauses)}")
        surf_cov = receipt.get("surfaceCoverage")
        if isinstance(surf_cov, dict):
            surf_warn = surface_coverage_warning(surf_cov)
            if surf_warn:
                print(surf_warn)
        fresh = receipt.get("evidenceFreshness")
        if isinstance(fresh, dict) and fresh.get("status") == "STALE":
            print(f"WARNING: AUD-STALE-EVIDENCE — {len(fresh.get('staleReceipts') or [])} stale visual receipt(s) against HEAD")
        for f in receipt["findings"]:
            loc = f"{f['path']}:{f['line']}" if f.get("line") else (f.get("elementId") or f.get("path") or "-")
            print(f"  {f['ruleId']} ({f['confidence']}/{f['severity']}) {loc}: {f['message']}")
        if receipt.get("reason"):
            print(receipt["reason"])
        if receipt.get("rubric", {}).get("reason"):
            print(receipt["rubric"]["reason"])
            for criterion in receipt["rubric"]["criteria"]:
                print(f"  {criterion['ruleId']} (advisory) {criterion['prompt']}")

    return int(receipt["exitCode"])


if __name__ == "__main__":
    raise SystemExit(main())
