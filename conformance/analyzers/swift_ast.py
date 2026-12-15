"""Swift AST / structural conformance analyzer (macOS & iOS SwiftUI)."""

from __future__ import annotations

import re
from pathlib import Path
from typing import Dict, List, Set

from ..rules import Finding, make_finding
from .common import (
    HEX_COLOR_RE,
    LAUNDERING_CONTAINER_RE,
    extract_balanced_calls,
    extract_brace_block,
    find_placeholders,
    has_allow_comment,
    has_token_arithmetic,
    line_at_offset,
    split_top_level_args,
    strip_c_comments,
    try_fold_numeric_expr,
)

SWIFT_TOKEN_PREFIXES = ("DS.", "DSTokens.", "FaberTokens.", "Tokens.")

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

APPKIT_CHROME_RE = re.compile(
    r"\b(NSWindow|NSHostingView|NSVisualEffectView|NSApplicationDelegate)\b|\btitlebarAppearsTransparent\b"
)

IOS_CHROME_ON_MACOS_RE = re.compile(
    r"\.listStyle\s*\(\s*\.insetGrouped\s*\)|\.formStyle\s*\(\s*\.grouped\s*\)|\.toolbarBackground\s*\("
)


def _extract_local_constants(code: str) -> Dict[str, float]:
    """Track `let`/`var` bindings with foldable numeric values (including indirect chains)."""
    consts: Dict[str, float] = {}
    decl_re = re.compile(
        r"\b(?:private\s+|fileprivate\s+|internal\s+|static\s+)*(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)(?:\s*:\s*[A-Za-z0-9_.<>?]+)?\s*=\s*([^\n;]+)"
    )
    # Multi-pass propagation for chained constants (e.g. a = 8; b = a + 4)
    matches = list(decl_re.finditer(code))
    for _ in range(3):
        for m in matches:
            name = m.group(1)
            rhs = m.group(2).strip()
            val = try_fold_numeric_expr(rhs, consts)
            if val is not None:
                consts[name] = val
    return consts


def _check_laundering_containers(code: str, file_str: str, findings: List[Finding]) -> None:
    """Detect private structs/enums/classes like `StudioMetrics` defining numeric layout constants."""
    decl_re = re.compile(r"\b(?:enum|struct|class)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::[^{]+)?\{")
    for m in decl_re.finditer(code):
        name = m.group(1)
        if name in {"DS", "DSTokens", "Tokens"}:
            continue
        if not LAUNDERING_CONTAINER_RE.search(name):
            continue
        body, _ = extract_brace_block(code, m.end() - 1)
        if re.search(r"\b(?:let|var)\s+[A-Za-z_][A-Za-z0-9_]*(?:\s*:\s*(?:CGFloat|Double|Float|Int))?\s*=\s*[-+]?\d", body):
            findings.append(
                make_finding(
                    "TOK-001",
                    f"Local metrics laundering container '{name}' defines raw numeric layout constants outside Generated/DS.swift.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )


def _check_fake_traffic_lights(code: str, file_str: str, findings: List[Finding]) -> None:
    """Detect hand-drawn macOS traffic-light dots (3 Circles with red/yellow/green)."""
    for m in re.finditer(r"\bHStack\b[^{]*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        circles = re.findall(r"\bCircle\s*\(\s*\)", body)
        if len(circles) >= 3:
            has_ryg = (
                bool(re.search(r"\.red\b|Color\.red|#FF5F56|#FF5F57|0xFF5F56", body, re.IGNORECASE))
                and bool(re.search(r"\.yellow\b|Color\.yellow|#FFBD2E|0xFFBD2E", body, re.IGNORECASE))
                and bool(re.search(r"\.green\b|Color\.green|#27C93F|#28C840|0x27C93F", body, re.IGNORECASE))
            )
            if has_ryg:
                findings.append(
                    make_finding(
                        "SDK-001",
                        "Hand-rolled fake macOS traffic lights (3 red/yellow/green Circles) detected; use native SwiftUI WindowGroup chrome.",
                        path=file_str,
                        line=line_at_offset(code, m.start()),
                        snippet=m.group(0),
                    )
                )


def _check_icon_buttons_and_parity(code: str, file_str: str, findings: List[Finding]) -> None:
    """Check TOK-004 (missing accessibilityLabel on icon-only Button) and OPT-002 (sibling icon weight mismatch)."""
    # TOK-004: Button with Image(systemName: ...) and no Text(...) and no .accessibilityLabel(...)
    for m in re.finditer(r"\bButton\s*\([^)]*\)\s*\{", code):
        body, close_idx = extract_brace_block(code, m.end() - 1)
        if "Image(systemName:" in body and "Text(" not in body:
            # Check trailing modifiers after closing brace (up to next newline/sibling)
            tail = code[close_idx + 1 : close_idx + 240]
            if ".accessibilityLabel(" not in body and ".accessibilityLabel(" not in tail:
                findings.append(
                    make_finding(
                        "TOK-004",
                        "Icon-only Button using Image(systemName:) is missing .accessibilityLabel(...).",
                        path=file_str,
                        line=line_at_offset(code, m.start()),
                        snippet=m.group(0),
                    )
                )

    # OPT-002: Sibling Image(systemName:) inside same HStack/ToolbarItemGroup with mismatched fontWeight
    for m in re.finditer(r"\b(?:HStack|ToolbarItemGroup)\b[^{]*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if body.count("Image(systemName:") >= 2:
            weights = set(re.findall(r"\.fontWeight\s*\(\s*(\.[a-zA-Z]+)\s*\)", body))
            weights |= set(re.findall(r"weight\s*:\s*(\.[a-zA-Z]+)", body))
            if len(weights) >= 2:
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
    # STA-001
    for m in re.finditer(r"\bfunc\s+(keyDown|textDidChange)\s*\([^)]*\)[^{]*\{", code):
        body, _ = extract_brace_block(code, m.end() - 1)
        if "hasMarkedText" not in body and "markedRange" not in body:
            findings.append(
                make_finding(
                    "STA-001",
                    f"Composer handler '{m.group(1)}' intercepts input without checking hasMarkedText() for CJK IME composition.",
                    path=file_str,
                    line=line_at_offset(code, m.start()),
                    snippet=m.group(0),
                )
            )

    # STA-002
    for m in re.finditer(r"\bMenuBarExtra\b[^{]*\{", code):
        # Scan header + label closure
        header = code[m.start() : m.end() + 400]
        if re.search(r"(?:indexingProgress|syncProgress|isIndexing|progress)", header) and (
            ".opacity(" in header or "systemImage:" in header
        ):
            if "IndexingProgressGate" not in header and "hysteresis" not in header.lower():
                findings.append(
                    make_finding(
                        "STA-002",
                        "MenuBarExtra icon/opacity is bound directly to high-frequency progress/sync state without hysteresis; tray icon must remain static.",
                        path=file_str,
                        line=line_at_offset(code, m.start()),
                        snippet=header.splitlines()[0],
                    )
                )


def analyze_swift(path: Path, source: str) -> List[Finding]:
    """Analyze a Swift source file for Tier 1 scar rules."""
    findings: List[Finding] = []
    file_str = str(path)

    # Generated/DS.swift is verified by Tier 0 SHA-256 lock, not scanned as UI consumer code
    if path.name == "DS.swift" and "Generated" in path.parts:
        return findings

    raw_lines = source.splitlines()
    code = strip_c_comments(source, nested_block=True)
    local_consts = _extract_local_constants(code)

    # SDK-001: AppKit window chrome
    for m in APPKIT_CHROME_RE.finditer(code):
        line_no = line_at_offset(code, m.start())
        if not has_allow_comment(raw_lines, line_no, "appkit-bridge"):
            findings.append(
                make_finding(
                    "SDK-001",
                    f"Hand-rolled AppKit chrome '{m.group(0)}' forbidden in pure SwiftUI targets.",
                    path=file_str,
                    line=line_no,
                    snippet=raw_lines[line_no - 1] if line_no <= len(raw_lines) else m.group(0),
                )
            )

    _check_fake_traffic_lights(code, file_str, findings)

    # SDK-003: iOS grouped chrome / toolbarBackground override on macOS
    for m in IOS_CHROME_ON_MACOS_RE.finditer(code):
        line_no = line_at_offset(code, m.start())
        findings.append(
            make_finding(
                "SDK-003",
                f"Forbidden iOS grouped chrome or Liquid Glass override '{m.group(0)}'.",
                path=file_str,
                line=line_no,
                snippet=m.group(0),
            )
        )

    # TOK-001: Laundering containers (e.g. StudioMetrics)
    _check_laundering_containers(code, file_str, findings)

    # TOK-001: Multiline layout calls, constant folding, indirect local constants, token arithmetic
    for call in extract_balanced_calls(code, SWIFT_LAYOUT_CALLEES):
        args = split_top_level_args(call.args_text)
        if not args:
            continue
        for arg in args:
            if ":" in arg:
                label, val_expr = arg.split(":", 1)
                label = label.strip()
                val_expr = val_expr.strip()
                if label not in SWIFT_NUMERIC_ARG_LABELS and call.callee not in {".padding", ".cornerRadius", ".lineSpacing"}:
                    continue
            else:
                label = ""
                val_expr = arg.strip()
                # Skip edge sets like `.horizontal`, `.all`, `.leading`, or `.infinity`
                if val_expr.startswith(".") or val_expr in {".infinity", "CGFloat.infinity"}:
                    continue
                if call.callee in {"VStack", "HStack", "LazyVStack", "LazyHStack", "Grid"}:
                    continue

            if val_expr in {".infinity", "CGFloat.infinity", "nil"}:
                continue

            # Check token arithmetic (e.g. DS.Space.md + 4)
            if has_token_arithmetic(val_expr, SWIFT_TOKEN_PREFIXES):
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

            # Check laundering container reference (e.g. StudioMetrics.gap)
            if LAUNDERING_CONTAINER_RE.search(val_expr) and not any(p in val_expr for p in SWIFT_TOKEN_PREFIXES):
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

            # Check foldable numeric literal / expression / indirect local constant
            folded = try_fold_numeric_expr(val_expr, local_consts)
            if folded is not None:
                # Allow exact 0 only for zero-inset/zero-offset if not cornerRadius/padding magic
                if folded == 0.0 and label in {"x", "y"}:
                    continue
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw/folded numeric literal '{val_expr}' (={folded:g}) in {call.callee}(...) violates zero-magic-number policy.",
                        path=file_str,
                        line=call.start_line,
                        snippet=f"{call.callee}({arg})",
                    )
                )

    # TOK-002: Raw hex colors & hardcoded blue focus rings
    for m in re.finditer(r'Color\s*\(\s*hex\s*:|"#[0-9a-fA-F]{3,8}"|0x[0-9a-fA-F]{6,8}\b', code):
        line_no = line_at_offset(code, m.start())
        findings.append(
            make_finding(
                "TOK-002",
                f"Raw hex color literal '{m.group(0)}' forbidden; use semantic DS color tokens.",
                path=file_str,
                line=line_no,
                snippet=m.group(0),
            )
        )
    for m in re.finditer(r"\.overlay\s*\([^)]*Color\.blue|\.border\s*\(\s*Color\.blue", code):
        line_no = line_at_offset(code, m.start())
        findings.append(
            make_finding(
                "TOK-002",
                "Hardcoded Color.blue focus/border ring forbidden; use semantic focus elevation token.",
                path=file_str,
                line=line_no,
                snippet=m.group(0),
            )
        )

    # TOK-003: Stray hairline dividers
    for m in re.finditer(r"\bDivider\s*\(\s*\)|\bNSBox\s*\([^)]*\.separator", code):
        line_no = line_at_offset(code, m.start())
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
    _check_icon_buttons_and_parity(code, file_str, findings)

    # OPT-003: Placeholder strings
    for line_no, lit in find_placeholders(code):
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
    _check_ime_and_tray_state(code, file_str, findings)

    return findings
