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
    "Color",
})

MACOS_TRAFFIC_LIGHT_HEXES = frozenset({
    "#FF5F56",
    "#FFBD2E",
    "#27C93F",
    "#FFFF5F56",
    "#FFFFBD2E",
    "#FF27C93F",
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

    root_tag = _local_tag(root.tag)
    if root_tag == "Window":
        has_native_backdrop = any(
            _local_tag(e.tag) in {"MicaBackdrop", "DesktopAcrylicBackdrop"}
            for e in root.iter()
        )
        if not has_native_backdrop and "faber-allow: custom-backdrop" not in source:
            findings.append(
                make_finding(
                    "SDK-001",
                    "WinUI 3 <Window> is missing native <MicaBackdrop /> or <DesktopAcrylicBackdrop /> (add 'faber-allow: custom-backdrop' only if justified).",
                    path=file_str,
                    snippet="<Window>",
                )
            )
        # Reject WebView2 as root/primary window shell (sidecars only, Decision #197)
        direct_non_backdrop_tags = [
            _local_tag(child.tag)
            for child in list(root)
            if _local_tag(child.tag) not in {"Window.SystemBackdrop", "SystemBackdrop"}
        ]
        if any(t == "WebView2" for t in direct_non_backdrop_tags) and "faber-allow: sidecar-webview" not in source:
            findings.append(
                make_finding(
                    "SDK-004",
                    "<WebView2> cannot be used as the root <Window> shell in pure-native WinUI 3 apps (Decision #197; sidecar panes only).",
                    path=file_str,
                    snippet="<WebView2>",
                )
            )

    for elem in root.iter():
        tag = _local_tag(elem.tag)

        # TOK-002: Raw <Color>#RRGGBB</Color> outside Generated/DSResources.xaml
        if tag == "Color" and elem.text and HEX_COLOR_RE.search(elem.text.strip()):
            findings.append(
                make_finding(
                    "TOK-002",
                    f"Raw hex <Color>{elem.text.strip()}</Color> forbidden outside Generated/DSResources.xaml.",
                    path=file_str,
                    snippet=f"<Color>{elem.text.strip()}</Color>",
                )
            )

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

            # SDK-001: Legacy WPF frameless window chrome & fake macOS traffic lights
            if attr_name in {"WindowStyle", "AllowsTransparency"} and attr_val.strip() in {"None", "True"}:
                findings.append(
                    make_finding(
                        "SDK-001",
                        f"Legacy WPF frameless chrome {attr_name}=\"{attr_val}\" forbidden on WinUI 3; use ExtendsContentIntoTitleBar + TitleBar.",
                        path=file_str,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )
            if attr_name == "Name" and "trafficlight" in attr_val.lower().replace("_", "").replace("-", ""):
                findings.append(
                    make_finding(
                        "SDK-001",
                        f"Fake macOS traffic light control '{attr_val}' forbidden on Windows 11 (respect native Snap Layouts caption buttons).",
                        path=file_str,
                        snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                    )
                )

            # TOK-002: Raw hex color attributes
            if attr_name in XAML_COLOR_ATTRS and HEX_COLOR_RE.search(attr_val):
                hex_val = HEX_COLOR_RE.search(attr_val).group(0).upper()
                if hex_val in MACOS_TRAFFIC_LIGHT_HEXES:
                    findings.append(
                        make_finding(
                            "SDK-001",
                            f"Fake macOS traffic light color {attr_name}=\"{attr_val}\" forbidden on Windows 11.",
                            path=file_str,
                            snippet=f'<{tag} {attr_name}="{attr_val}"/>',
                        )
                    )
                else:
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
