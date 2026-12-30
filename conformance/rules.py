"""Canonical registry of Faber v2 empirical scar rules & Tier 0/1/2 findings."""

from __future__ import annotations

from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any, Dict, Optional

from .core_adapter import evaluate
from .yaml_compat import loads_yaml


@dataclass(frozen=True)
class RuleSpec:
    rule_id: str
    category: str
    tier: str  # "tier0" | "tier1" | "tier2"
    severity: str  # "error" | "warning"
    title: str
    description: str
    canonical_id: Optional[str] = None
    legacy_alias: Optional[str] = None
    confidence: str = "measured"


@dataclass(frozen=True)
class Finding:
    rule_id: str
    tier: str
    severity: str
    message: str
    path: str = ""
    line: int = 0
    snippet: str = ""
    confidence: str = "measured"
    legacy_alias: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        payload = asdict(self)
        if payload.get("legacy_alias") is None:
            payload.pop("legacy_alias", None)
        return payload


# All 21 empirical scar rules (full taxonomy SDK/TOK/GEO/OPT/STA/XPL/VIS)
# plus Tier 0 provenance & schema rules.
ALL_RULES: Dict[str, RuleSpec] = {
    # Tier 0: Provenance & Schema
    "PROV-001": RuleSpec(
        "PROV-001", "Provenance", "tier0", "error",
        "Generated DS SHA-256 Lock Mismatch",
        "Generated/DS.* file hash does not match faber.lock.json or is missing.",
    ),
    "PROV-002": RuleSpec(
        "PROV-002", "Provenance", "tier0", "error",
        "Corrupt or Missing Lockfile",
        "faber.lock.json is malformed, missing required fields, or fails integrity check.",
    ),
    "SCHEMA-001": RuleSpec(
        "SCHEMA-001", "Schema", "tier0", "error",
        "Raw Numeric Literal or Disallowed Property in UI IR",
        "faber.ui.json must contain zero raw numeric literals and no unknown properties.",
    ),
    "SCHEMA-002": RuleSpec(
        "SCHEMA-002", "Schema", "tier0", "error",
        "Invalid Archetype or Platform Constraint",
        "Archetype must be in closed 4-archetype enum; utility.menu-bar is macOS-only.",
    ),
    # Category 1: Pre-Training SDK & HIG Lag (SDK-001..004)
    "SDK-001": RuleSpec(
        "SDK-001", "SDK", "tier1", "error",
        "Zero Hand-Rolled Window Chrome",
        "Forbids custom NSWindow subclasses/instantiations, titlebarAppearsTransparent, .fullSizeContentView mutations, standardWindowButton hiding, non-overlay NSHostingView/NSVisualEffectView, and fake traffic lights.",
    ),
    "SDK-002": RuleSpec(
        "SDK-002", "SDK", "tier2", "error",
        "Native Titlebar & Traffic-Light Alignment Probe",
        "Traffic lights must align within <=1pt of toolbar row center with zero '>>' overflow.",
    ),
    "SDK-003": RuleSpec(
        "SDK-003", "SDK", "tier1", "error",
        "No iOS Grouped Chrome on macOS",
        "Forbids .listStyle(.insetGrouped) and .toolbarBackground overriding Liquid Glass (native macOS .formStyle(.grouped) is allowed).",
    ),
    "SDK-004": RuleSpec(
        "SDK-004", "SDK", "tier1", "error",
        "Pure Native Desktop Stack Guard",
        "Rejects Tauri/Electron manifests and dependencies in native desktop spikes.",
    ),
    # Category 2: Magic Numbers, Hand-Rolled Chrome & Harsh Borders (TOK-001..004)
    "TOK-001": RuleSpec(
        "TOK-001", "Tokens", "tier1", "error",
        "Zero Magic Numbers in UI Layout",
        "Forbids raw numeric literals, constant-folded expressions, indirect constants, token arithmetic, and local metric laundering in layout modifiers.",
    ),
    "TOK-002": RuleSpec(
        "TOK-002", "Tokens", "tier1", "error",
        "Zero Raw Hex / Hardcoded Blue Focus Rings",
        "Forbids raw hex colors, Color.blue / outline-color: blue, all-around 3px focus halos, and :focus border-color mutation.",
    ),
    "TOK-003": RuleSpec(
        "TOK-003", "Tokens", "tier1", "error",
        "Ban Stray Hairline Dividers",
        "Forbids Divider(), HorizontalDivider(), <hr>, GtkSeparator, and 1px hairline borders without explicit faber-allow: semantic-separator.",
    ),
    "TOK-004": RuleSpec(
        "TOK-004", "Tokens", "tier1", "error",
        "Icon-Button Consistency & Accessibility",
        "Icon-only buttons must carry accessibilityLabel / aria-label / contentDescription / AutomationProperties.Name and consistent sizing.",
    ),
    # Category 3: Layout, Hairline, Clipping & Window Geometry (GEO-001..003 + CLIP/CJK canonicals)
    "GEO-001": RuleSpec(
        "GEO-001", "Geometry", "tier2", "error",
        "Runtime Vertical/Horizontal Alignment & Clipping Audit",
        "Horizontal bar siblings share midY <=1pt, zero clipping/overlap, min inter-card gap >= token.space.sm.",
        canonical_id="layout.row-alignment",
    ),
    "GEO-002": RuleSpec(
        "GEO-002", "Geometry", "tier2", "error",
        "Window Relaunch & Resize Invariant",
        "abs(relaunchFrame - savedFrame) <= 1pt across sidepane states and multi-display bounds.",
    ),
    "GEO-003": RuleSpec(
        "GEO-003", "Geometry", "tier2", "error",
        "Aspect-Ratio Optical Square Check",
        "Camera/video/mirror surfaces must keep rendered 1:1 target abs(w/h - 1.0) <= 0.03.",
    ),
    "CLIP-001": RuleSpec(
        "CLIP-001", "Geometry", "tier2", "error",
        "Viewport, Container, or Scroll Overflow Clipping",
        "Visible elements must remain inside viewport/parent bounds without unintended scroll overflow.",
        canonical_id="layout.clip",
    ),
    "CJK-001": RuleSpec(
        "CJK-001", "Typography", "tier2", "error",
        "Unintended CJK Text Truncation",
        "CJK labels must not clip or truncate unexpectedly.",
        canonical_id="layout.cjk-truncation",
    ),
    "CJK-002": RuleSpec(
        "CJK-002", "Typography", "tier2", "error",
        "CJK Line-Height Breathing Room Floor (1.35x)",
        "CJK text must maintain at least 1.35x line-height ratio.",
        canonical_id="layout.cjk-leading",
    ),
    "layout.clip": RuleSpec(
        "layout.clip", "Geometry", "tier2", "error",
        "Viewport, Container, or Scroll Overflow Clipping",
        "Visible elements must remain inside viewport/parent bounds without unintended scroll overflow.",
        canonical_id="layout.clip",
        legacy_alias="CLIP-001",
    ),
    "layout.cjk-truncation": RuleSpec(
        "layout.cjk-truncation", "Typography", "tier2", "error",
        "Unintended CJK Text Truncation",
        "CJK labels must not clip or truncate unexpectedly.",
        canonical_id="layout.cjk-truncation",
        legacy_alias="CJK-001",
    ),
    "layout.cjk-leading": RuleSpec(
        "layout.cjk-leading", "Typography", "tier2", "error",
        "CJK Line-Height Breathing Room Floor (1.35x)",
        "CJK text must maintain at least 1.35x line-height ratio.",
        canonical_id="layout.cjk-leading",
        legacy_alias="CJK-002",
    ),
    "layout.row-alignment": RuleSpec(
        "layout.row-alignment", "Geometry", "tier2", "error",
        "Horizontal Sibling Row MidY Alignment (<= 1pt)",
        "Controls sharing a declared horizontal rowGroup must align vertically within 1.0pt.",
        canonical_id="layout.row-alignment",
        legacy_alias="GEO-001",
    ),
    # Canonical Web & Cross-Platform Executable HIG Rules
    "web.target.hit-area": RuleSpec(
        "web.target.hit-area", "Accessibility", "tier2", "error",
        "Interactive Hit Target Size Floor (24x24 CSS px)",
        "Interactive enabled Web controls must provide at least 24x24 CSS px hit area.",
        canonical_id="web.target.hit-area",
    ),
    "a11y.name.missing": RuleSpec(
        "a11y.name.missing", "Accessibility", "tier2", "error",
        "Accessible Name Missing on Interactive Control or Image",
        "Visible interactive controls and non-decorative images require a non-empty accessible name.",
        canonical_id="a11y.name.missing",
    ),
    "contrast.wcag-aa.text": RuleSpec(
        "contrast.wcag-aa.text", "Visual", "tier2", "error",
        "WCAG 2.2 AA Normal Text Contrast (>= 4.5:1)",
        "Normal text foreground against resolved background must meet >= 4.5:1 contrast.",
        canonical_id="contrast.wcag-aa.text",
    ),
    "contrast.wcag-aa.ui": RuleSpec(
        "contrast.wcag-aa.ui", "Visual", "tier2", "error",
        "WCAG 2.2 AA Large Text & UI Component Contrast (>= 3.0:1)",
        "Large text and UI components must meet >= 3.0:1 contrast.",
        canonical_id="contrast.wcag-aa.ui",
    ),
    "contrast.apca.text": RuleSpec(
        "contrast.apca.text", "Visual", "tier2", "error",
        "APCA Perceptual Body Text Contrast (|Lc| >= 60)",
        "Normal body text must achieve perceptual lightness contrast |Lc| >= 60.",
        canonical_id="contrast.apca.text",
    ),
    "contrast.apca.ui": RuleSpec(
        "contrast.apca.ui", "Visual", "tier2", "error",
        "APCA Perceptual UI & Large Text Contrast (|Lc| >= 45)",
        "Large text and UI components must achieve perceptual lightness contrast |Lc| >= 45.",
        canonical_id="contrast.apca.ui",
    ),
    "web.a11y.div-click": RuleSpec(
        "web.a11y.div-click", "Accessibility", "tier1", "error",
        "Semantic Action Control Over Clickable <div> / <span>",
        "Interactive click handlers must live on native <button> or <a href>, never clickable <div> or <span>.",
        canonical_id="web.a11y.div-click",
        legacy_alias="WEB-CLICKABLE-NONSEMANTIC",
    ),
    "web.focus.outline-none": RuleSpec(
        "web.focus.outline-none", "Accessibility", "tier1", "error",
        "Visible Focus Indicator Required (No Bare outline: none)",
        "Never strip focus outlines with outline: none/0 or outline-none without an explicit :focus-visible replacement.",
        canonical_id="web.focus.outline-none",
        legacy_alias="WEB-OUTLINE-NONE",
    ),
    "web.a11y.img-no-alt": RuleSpec(
        "web.a11y.img-no-alt", "Accessibility", "tier1", "error",
        "Image Missing alt Attribute",
        "Every <img> element must specify an alt attribute.",
        canonical_id="web.a11y.img-no-alt",
        legacy_alias="WEB-IMG-NO-ALT",
    ),
    "web.a11y.block-paste": RuleSpec(
        "web.a11y.block-paste", "Accessibility", "tier1", "error",
        "Never Block Paste in Inputs",
        "Blocking paste via onPaste preventDefault breaks password managers and accessibility.",
        canonical_id="web.a11y.block-paste",
        legacy_alias="WEB-BLOCK-PASTE",
    ),
    "web.layout.grid-overflow-375": RuleSpec(
        "web.layout.grid-overflow-375", "Geometry", "tier1", "error",
        "Mobile 375px Grid Overflow Guard",
        "CSS Grid minmax(>200px, 1fr) overflows 375px viewports unless wrapped in min(..., 100%).",
        canonical_id="web.layout.grid-overflow-375",
        legacy_alias="WEB-GRID-OVERFLOW-375",
    ),
    "web.motion.transition-all": RuleSpec(
        "web.motion.transition-all", "Motion", "tier1", "warning",
        "Avoid transition: all (Compositor-Only Transitions)",
        "Specify explicit compositor properties (transform, opacity) instead of transition: all.",
        canonical_id="web.motion.transition-all",
        legacy_alias="WEB-TRANSITION-ALL",
    ),
    "web.motion.reduced-motion": RuleSpec(
        "web.motion.reduced-motion", "Motion", "tier1", "warning",
        "Respect prefers-reduced-motion: reduce",
        "Stylesheets defining animations or transitions must declare prefers-reduced-motion: reduce.",
        canonical_id="web.motion.reduced-motion",
        legacy_alias="WEB-REDUCED-MOTION",
    ),
    "web.layout.raw-vh": RuleSpec(
        "web.layout.raw-vh", "Geometry", "tier1", "warning",
        "Prefer Dynamic Viewport Units (dvh) Over vh",
        "Full-height 100vh layouts clip under mobile browser toolbars; use 100dvh.",
        canonical_id="web.layout.raw-vh",
        legacy_alias="WEB-RAW-VH",
    ),
    "web.typography.user-select-none": RuleSpec(
        "web.typography.user-select-none", "Typography", "tier1", "error",
        "Keep Body and Prose Text Selectable",
        "Never apply user-select: none to body, main, article, or paragraph elements.",
        canonical_id="web.typography.user-select-none",
        legacy_alias="WEB-USER-SELECT-NONE",
    ),
    "web.chrome.no-fake-traffic-lights": RuleSpec(
        "web.chrome.no-fake-traffic-lights", "Platform", "tier1", "error",
        "No Fake macOS Window Chrome in Web UI",
        "Web interfaces must honor browser chrome and must not render fake macOS traffic-light dots.",
        canonical_id="web.chrome.no-fake-traffic-lights",
    ),
    # Category 4: Optical Sizing, Icons, Tray/Menu Bar & Avatars (OPT-001..003)
    "OPT-001": RuleSpec(
        "OPT-001", "Optical", "tier2", "error",
        "Icon Ink-Area & Keyline Analyzer",
        "macOS AppIcon full-bleed + 62%-76% subject keyline; tray icon 72%-86% inked height.",
    ),
    "OPT-002": RuleSpec(
        "OPT-002", "Optical", "tier1", "error",
        "Sibling Icon Weight & Size Parity",
        "Sibling icons in the same toolbar/bar group must share identical weight and optical size.",
    ),
    "OPT-003": RuleSpec(
        "OPT-003", "Optical", "tier1", "error",
        "Zero Placeholder Identity Strings",
        "Forbids 'Unassigned', 'Placeholder', 'Lorem ipsum', and broken images in UI.",
    ),
    # Category 5: State, Flicker, Focus, Composer & CJK IME (STA-001..005)
    "STA-001": RuleSpec(
        "STA-001", "State", "tier1", "error",
        "CJK IME Composition Guard",
        "Every keyDown/onKeyDown/textDidChange composer handler must guard isComposing / hasMarkedText() / ComposingRegion.",
    ),
    "STA-002": RuleSpec(
        "STA-002", "State", "tier1", "error",
        "Hysteresis & Static Tray Rule",
        "MenuBarExtra / NSStatusItem image/opacity must never bind directly to high-frequency progress/sync state.",
    ),
    "STA-003": RuleSpec(
        "STA-003", "State", "tier2", "error",
        "Full-Area Composer Hit-Test & Caret Test",
        "Clicking center and bottom-right of empty composer must focus the editor.",
    ),
    "STA-004": RuleSpec(
        "STA-004", "State", "tier2", "error",
        "Toggle Persistence Stability Check",
        "Mode/appearance/@AppStorage toggles must not snap back after 3s.",
    ),
    "STA-005": RuleSpec(
        "STA-005", "State", "tier2", "error",
        "Cursor-Hit & Menu-Bar Cmd+Q Contract",
        "Menu-bar apps hide on Cmd+Q without exit; non-text canvas uses arrow cursor.",
    ),
    # Category 6: Cross-Platform, Foldable & Cover-Screen Gaps (XPL-001..003)
    "XPL-001": RuleSpec(
        "XPL-001", "CrossPlatform", "tier2", "error",
        "Shared Adaptive Layout Fixture Matrix",
        "Multi-platform apps must pass canonical Cover/Phone/Duo/Unfolded/Tabletop/Desktop fixtures.",
    ),
    "XPL-002": RuleSpec(
        "XPL-002", "CrossPlatform", "tier1", "error",
        "Safe-Area & Inset Enforcement",
        "Root docks/IMEs must use navigationBarsPadding()/imePadding()/safeAreaInset/expandSafeArea.",
    ),
    "XPL-003": RuleSpec(
        "XPL-003", "CrossPlatform", "tier2", "error",
        "Bidirectional Feature & Layout Parity Ledger",
        "Multi-platform UI updates must keep feature-parity-ledger.json aligned.",
    ),
    # Category 7: Visual Verification & 'Fake Done' Blind Spots (VIS-001..003)
    "VIS-001": RuleSpec(
        "VIS-001", "Visual", "tier2", "error",
        "Mandatory Real-App State-Matrix Receipt",
        "Requires SHA-bound screenshots for multi-view, populated/scrolled, interactive, and Light+Dark+toggle-ON.",
    ),
    "VIS-002": RuleSpec(
        "VIS-002", "Visual", "tier2", "error",
        "Automated Contrast & Blank-Frame Pre-Screen",
        "Requires WCAG 2.2 AA contrast (>=4.5:1 text, >=3.0:1 UI) and non-blank frame entropy.",
    ),
    "VIS-003": RuleSpec(
        "VIS-003", "Visual", "tier2", "error",
        "Zero Gallery-Only Sign-Off",
        "Rejects Gallery/Storybook/Preview-only receipts lacking a real app bundle identifier.",
    ),
    # Category 8: Cross-Struct SwiftUI Layout & Accessibility Rules (Mochie Countermeasures)
    "SWIFT-SHEET-FRAME": RuleSpec(
        "SWIFT-SHEET-FRAME", "Layout", "tier1", "error",
        "macOS Sheet Must Declare Explicit Min/Ideal Height",
        "macOS .sheet content (including 1-hop child View structs) wrapping ScrollView or omitting minHeight/idealHeight risks collapsing to a single row.",
    ),
    "SWIFT-NESTED-SCROLL-FORM": RuleSpec(
        "SWIFT-NESTED-SCROLL-FORM", "Layout", "tier1", "error",
        "No ScrollView Wrapping Grouped Form",
        "Forbids ScrollView wrapping Form { ... }.formStyle(.grouped) directly or via 1-hop local property/helper.",
    ),
    "SWIFT-SEGMENTED-CONDITIONAL": RuleSpec(
        "SWIFT-SEGMENTED-CONDITIONAL", "Layout", "tier1", "error",
        "Segmented Picker Must Not Conditionally Collapse Below 2 Segments",
        "Forbids unguarded conditional `if` branches inside Picker(...).pickerStyle(.segmented) that can collapse below 2 segments.",
    ),
    "SWIFT-ICON-BUTTON-HELP": RuleSpec(
        "SWIFT-ICON-BUTTON-HELP", "Accessibility", "tier1", "warning",
        "macOS Icon-Only Button Missing Tooltip (.help)",
        "macOS icon-only SwiftUI Buttons should attach .help(...) for pointer users (warning; fails under --strict).",
    ),
    "SWIFT-STACKED-PRESENTATION": RuleSpec(
        "SWIFT-STACKED-PRESENTATION", "Controls", "tier1", "error",
        "Multiple Presentation Modifiers Stacked on Same SwiftUI View",
        "Chaining 2+ .fileImporter/.fileExporter/.sheet/.popover/.confirmationDialog modifiers on one view silently drops presentations; isolate onto sibling .background anchors or unify via a single enum/item.",
    ),
    "SWIFT-NESTED-BUTTON": RuleSpec(
        "SWIFT-NESTED-BUTTON", "Controls", "tier1", "error",
        "Nested SwiftUI Button Inside Button Label Closure",
        "Nesting a Button inside another Button's label closure breaks hit-testing and accessibility; move the secondary Button into a sibling container outside the outer Button.",
    ),
    "XAML-PARSE-ERROR": RuleSpec(
        "XAML-PARSE-ERROR", "Windows", "tier1", "error",
        "Malformed XAML XML Syntax",
        "Fail-closed: XAML source could not be parsed by the XML AST parser.",
    ),
}


def _register_pack_rules() -> None:
    """Keep new, platform-specific detectors and the legacy gate on the same catalog."""
    root = Path(__file__).resolve().parents[1] / "guidelines"
    for file in sorted(root.glob("*/rules.yaml")):
        for rule in loads_yaml(file.read_text(encoding="utf-8"))["rules"]:
            rid = rule["id"]
            tier = evaluate("register", rid in ALL_RULES, rule["tier"] == "rubric", rule["tier"] == "static")
            if tier == 0:
                continue
            ALL_RULES[rid] = RuleSpec(
                rid, file.parent.name, f"tier{tier}",
                rule["severity"], rule["title"], rule["description"], canonical_id=rid,
                legacy_alias=next(iter(rule.get("legacy_aliases") or []), None),
                confidence=rule["confidence"],
            )


_register_pack_rules()


def make_finding(
    rule_id: str,
    message: str,
    path: str = "",
    line: int = 0,
    snippet: str = "",
    severity: Optional[str] = None,
    confidence: Optional[str] = None,
) -> Finding:
    spec = ALL_RULES[rule_id]
    overrides, excerpt = evaluate("finding", bool(severity), bool(confidence), "x" + snippet.encode().hex())
    return Finding(
        rule_id=rule_id,
        tier=spec.tier,
        severity=severity if overrides & 1 else spec.severity,
        message=message,
        path=path,
        line=line,
        snippet=bytes.fromhex(excerpt).decode(),
        confidence=confidence if overrides & 2 else spec.confidence,
        legacy_alias=spec.legacy_alias,
    )
