"""Windows 11 WinUI 3 XAML real XML AST conformance analyzer."""

from __future__ import annotations

import re
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import List

from ..rules import Finding, make_finding
from .common import HEX_COLOR_RE, PLACEHOLDER_PATTERNS

XAML_NUMERIC_ATTRS = frozenset({
    "Margin",
    "Padding",
    "CornerRadius",
    "Spacing",
    "Width",
    "Height",
    "MinWidth",
    "MaxWidth",
    "MinHeight",
    "MaxHeight",
    "FontSize",
})

XAML_COLOR_ATTRS = frozenset({
    "Background",
    "Foreground",
    "BorderBrush",
    "Fill",
    "Stroke",
})

ICON_BUTTON_TAGS = frozenset({"AppBarButton", "Button"})


def _local_tag(tag: str) -> str:
    if "}" in tag:
        return tag.split("}", 1)[1]
    return tag


def _is_resource_ref(val: str) -> bool:
    v = val.strip()
    return v.startswith("{StaticResource ") or v.startswith("{ThemeResource ") or v.startswith("{x:Bind ")


def _is_raw_numeric_thickness(val: str) -> bool:
    """Detect raw numeric values like '12', '12,8', '12,8,12,8' (ignoring exact '0')."""
    v = val.strip()
    if _is_resource_ref(v) or v.lower() == "auto":
        return False
    parts = [p.strip() for p in re.split(r"[,\s]+", v) if p.strip()]
    if not parts:
        return False
    nums: List[float] = []
    for p in parts:
        try:
            nums.append(float(p))
        except ValueError:
            return False
    return any(x != 0.0 for x in nums)


def analyze_xaml(path: Path, source: str) -> List[Finding]:
    """Parse XAML with xml.etree.ElementTree (real XML AST) and enforce Tier 1 scar rules."""
    findings: List[Finding] = []
    file_str = str(path)

    if path.name == "DSResources.xaml" and "Generated" in path.parts:
        return findings

    try:
        root = ET.fromstring(source)
    except ET.ParseError as exc:
        findings.append(
            make_finding(
                "TOK-001",
                f"Fail-closed: malformed XAML could not be parsed by XML AST: {exc}",
                path=file_str,
            )
        )
        return findings

    for elem in root.iter():
        tag = _local_tag(elem.tag)

        # TOK-003: Stray hairline separators
        if tag in {"MenuFlyoutSeparator", "AppBarSeparator"}:
            if "faber-allow: semantic-separator" not in source:
                findings.append(
                    make_finding(
                        "TOK-003",
                        f"Stray XAML separator <{tag}/> forbidden without 'faber-allow: semantic-separator'.",
                        path=file_str,
                        snippet=f"<{tag}/>",
                    )
                )

        # Inspect attributes
        has_icon = False
        has_text = False
        has_a11y_name = False

        for attr_key, attr_val in elem.attrib.items():
            attr_name = _local_tag(attr_key)

            if attr_name in {"Icon", "Glyph"}:
                has_icon = True
            if attr_name in {"Content", "Label"} and attr_val.strip():
                has_text = True
            if attr_name.endswith("AutomationProperties.Name") or attr_name == "Name" and "AutomationProperties" in attr_key:
                has_a11y_name = True

            # TOK-001: Raw numeric layout attributes
            if attr_name in XAML_NUMERIC_ATTRS and _is_raw_numeric_thickness(attr_val):
                findings.append(
                    make_finding(
                        "TOK-001",
                        f"Raw numeric XAML attribute {attr_name}=\"{attr_val}\" on <{tag}>; use {{StaticResource DS...}}.",
                        path=file_str,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )

            # TOK-002: Raw hex color attributes
            if attr_name in XAML_COLOR_ATTRS and HEX_COLOR_RE.search(attr_val):
                findings.append(
                    make_finding(
                        "TOK-002",
                        f"Raw hex color {attr_name}=\"{attr_val}\" on <{tag}>; use {{ThemeResource ...}} or DSResources.",
                        path=file_str,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )

            # OPT-003: Placeholder strings in Text/Content/Header attributes
            if attr_name in {"Text", "Content", "Header", "Title"}:
                for pat in PLACEHOLDER_PATTERNS:
                    if pat.search(attr_val):
                        findings.append(
                            make_finding(
                                "OPT-003",
                                f"Forbidden placeholder string {attr_name}=\"{attr_val}\" on <{tag}>.",
                                path=file_str,
                                snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                            )
                        )
                        break

        # TOK-004: Icon-only AppBarButton / Button missing AutomationProperties.Name
        if tag in ICON_BUTTON_TAGS and has_icon and not has_text and not has_a11y_name:
            findings.append(
                make_finding(
                    "TOK-004",
                    f"Icon-only <{tag}> is missing AutomationProperties.Name.",
                    path=file_str,
                    snippet=f"<{tag} .../>",
                )
            )

    return findings
