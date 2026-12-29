"""Regression tests for all 5 dogfooding bug classes (#2156).

Strictly app-agnostic fixtures verifying:
- Build/generated directory exclusion across static & asset scanners (+ faber.yaml excludes)
- Asset discovery for iOS (.icon), HarmonyOS (AppScope/entry media + layered_image.json), Web (public/favicon/brand/manifest)
- Apple .icon bundle APPLE-DOCK-INK skipping Background / bg_solid.png layers
- TOK-002 canonical token/theme definition exemption + non-color hex literal filtering
- web.a11y.block-paste allowing clipboardData-reading OTP paste handlers while blocking pure preventDefault
"""

from __future__ import annotations

import json
from pathlib import Path

from PIL import Image, ImageDraw

from conformance.analyzers import analyze_arkts, analyze_css, analyze_kotlin, analyze_swift, analyze_ts_html
from conformance.asset_gate import audit_assets, blank, write_ico, write_png
from conformance.audit import run_unified_audit
from conformance.gate import run_gate


def _centered_square(size: int, fill_ratio: float, color=(20, 30, 40, 255)) -> Image.Image:
    im = blank(size)
    draw = ImageDraw.Draw(im)
    span = int(round(size * fill_ratio))
    pad = (size - span) // 2
    draw.rectangle((pad, pad, pad + span - 1, pad + span - 1), fill=color)
    return im


def test_build_artifact_dirs_and_faber_yaml_excludes_skipped_in_static_and_assets(tmp_path: Path):
    # Real source file with 1 intentional TOK-002 violation
    src = tmp_path / "src" / "CardView.tsx"
    src.parent.mkdir(parents=True)
    src.write_text('export const Card = () => <div style={{ color: "#123456" }} />;', encoding="utf-8")

    # Build/generated artifacts that must be ignored by default
    for junk_dir in (".next", "dist", "build", ".build", "node_modules", "DerivedData", ".gradle", "app/build", "hvigor", "oh_modules", ".hvigor", "bin", "obj"):
        p = tmp_path / junk_dir / "GeneratedNoise.tsx"
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text('export const Noise = () => <div onClick={() => {}} style={{ color: "#abcdef" }} />;', encoding="utf-8")

    # User-configured faber.yaml exclude
    (tmp_path / "faber.yaml").write_text(
        "version: 1\nproject:\n  id: sample\n  name: Sample\nexclude:\n  - generated_vendor\ntargets:\n  web:\n    platform: web\n",
        encoding="utf-8",
    )
    custom_excluded = tmp_path / "generated_vendor" / "Vendor.tsx"
    custom_excluded.parent.mkdir(parents=True)
    custom_excluded.write_text('export const V = () => <div style={{ color: "#fedcba" }} />;', encoding="utf-8")

    gate_receipt = run_gate(tmp_path, strict=True)
    assert gate_receipt["files_scanned"] == 1
    assert all("CardView.tsx" in f["path"] for f in gate_receipt["findings"])

    audit_receipt = run_unified_audit(target_path=tmp_path, platform="web", static=True)
    assert audit_receipt["summary"]["filesScanned"] == 1
    assert len(audit_receipt["findings"]) == 1
    assert audit_receipt["findings"][0]["path"] == "src/CardView.tsx"
    assert audit_receipt["findings"][0]["line"] == 1
    assert "#123456" in audit_receipt["findings"][0]["snippet"]

    # Asset scanner must also skip .build/ and app/build/ duplicates
    fg = _centered_square(256, 0.40)
    write_png(tmp_path / "android" / "res" / "mipmap-xhdpi" / "ic_launcher_foreground.png", fg)
    write_png(tmp_path / "android" / "app" / "build" / "intermediates" / "mipmap-xhdpi" / "ic_launcher_foreground.png", fg)
    asset_report = audit_assets(tmp_path, platform="android")
    assert asset_report["status"] == "PASS"
    assert len(asset_report["checks"]) == 1


def test_asset_scanner_discovers_ios_icon_bundle_and_skips_background_layer(tmp_path: Path):
    bundle = tmp_path / "Apps" / "Shared" / "Sample.icon"
    assets = bundle / "Assets"
    assets.mkdir(parents=True)
    # Full-bleed solid background layer (sorts alphabetically before fg_glyph.png)
    write_png(assets / "bg_solid.png", _centered_square(256, 1.0, (245, 244, 238, 255)))
    # Trimmed foreground layer scaled to 0.78 via icon.json position.scale -> effective ink 0.78 (inside 0.72..0.86)
    write_png(assets / "fg_glyph.png", _centered_square(256, 1.0, (30, 40, 50, 255)))
    (bundle / "icon.json").write_text(
        json.dumps({
            "groups": [
                {
                    "name": "foreground-glyph",
                    "layers": [
                        {"image-name": "fg_glyph.png", "name": "glyph", "position": {"scale": 0.78}}
                    ],
                },
                {
                    "name": "Background",
                    "layers": [
                        {"image-name": "bg_solid.png", "name": "Solid Background"}
                    ],
                },
            ],
            "supported-platforms": {"squares": "shared"},
        }),
        encoding="utf-8",
    )

    mac_report = audit_assets(tmp_path, platform="macos")
    assert mac_report["status"] == "PASS"
    assert len(mac_report["checks"]) == 1
    assert mac_report["checks"][0]["id"] == "APPLE-DOCK-INK"
    assert mac_report["checks"][0]["path"].endswith("fg_glyph.png")
    assert "bg_solid.png" not in mac_report["checks"][0]["path"]

    ios_report = audit_assets(tmp_path, platform="ios")
    assert ios_report["status"] == "PASS"
    assert len(ios_report["checks"]) == 1
    assert ios_report["checks"][0]["id"] == "IOS-ICON-INK"
    assert ios_report["checks"][0]["path"].endswith("fg_glyph.png")


def test_asset_scanner_discovers_harmony_and_web_standard_paths(tmp_path: Path):
    # HarmonyOS standard AppScope/resources/base/media layout (even when root IS harmony/)
    harmony_root = tmp_path / "harmony"
    media = harmony_root / "AppScope" / "resources" / "base" / "media"
    media.mkdir(parents=True)
    write_png(media / "foreground.png", _centered_square(128, 0.7))
    write_png(media / "background.png", _centered_square(128, 1.0, (240, 240, 240, 255)))
    (media / "layered_image.json").write_text(
        json.dumps({"layered-image": {"foreground": "$media:foreground", "background": "$media:background"}}),
        encoding="utf-8",
    )
    h_report = audit_assets(harmony_root, platform="harmonyos")
    assert h_report["status"] == "PASS"
    assert h_report["checks"][0]["id"] == "HARMONY-LAYERED"

    # Web standard public/ layout with favicon.ico, apple-touch-icon.png, public/brand/*, manifest.webmanifest
    web_root = tmp_path / "web"
    pub = web_root / "public"
    brand = pub / "brand"
    brand.mkdir(parents=True)
    icon_img = _centered_square(128, 0.8)
    write_ico(pub / "favicon.ico", icon_img)
    write_png(pub / "apple-touch-icon.png", icon_img)
    write_png(brand / "icon-192.png", icon_img)
    (brand / "favicon.svg").write_text('<svg viewBox="0 0 64 64"><circle cx="32" cy="32" r="24"/></svg>', encoding="utf-8")
    (pub / "manifest.webmanifest").write_text(
        json.dumps({"icons": [{"src": "/brand/icon-192.png", "sizes": "192x192"}]}),
        encoding="utf-8",
    )

    w_report = audit_assets(web_root, platform="web")
    assert w_report["status"] == "PASS"
    assert not any(c["id"] == "WEB-ASSETS-MISSING" for c in w_report["checks"])
    assert len(w_report["checks"]) >= 4

    # public/favicon.ico must NOT be misclassified as a Windows icon
    win_report = audit_assets(web_root, platform="windows")
    assert any(c["id"] == "WINDOWS-ASSETS-MISSING" for c in win_report["checks"])


def test_tok002_exempts_token_theme_files_and_non_color_hex_literals(tmp_path: Path):
    # Canonical token/theme files exempt from TOK-002
    swift_tokens = 'enum AppTokens { static let bg = "#FBF9F5" }'
    assert not any(f.rule_id == "TOK-002" for f in analyze_swift(Path("AppTokens.swift"), swift_tokens))

    ets_tokens = "export class LayoutTokens { static readonly surface = 0xFFEBF2FC }"
    assert not any(f.rule_id == "TOK-002" for f in analyze_arkts(Path("LayoutTokens.ets"), ets_tokens))

    kt_theme = "object AppTheme { val Primary = Color(0xFFEBF2FC) }"
    assert not any(f.rule_id == "TOK-002" for f in analyze_kotlin(Path("AppTheme.kt"), kt_theme))

    # Non-color hex literals (FourCharCode, OSType, Unicode scalar max, bitmask) exempt
    swift_non_color = """
    let sig: OSType = 0x4D4F4348
    let hk = EventHotKeyID(signature: FourCharCode(0x4D4F4252), id: 1)
    let masked = value & 0xFFFFFF
    let scalarMax: UInt32 = 0x10FFFF
    """
    assert not any(f.rule_id == "TOK-002" for f in analyze_swift(Path("HotkeyManager.swift"), swift_non_color))

    ets_unicode = """
    function decodeEntity(cp: number): string {
      if (cp <= 0 || cp > 0x10ffff) return '';
      return String.fromCodePoint(cp);
    }
    """
    assert not any(f.rule_id == "TOK-002" for f in analyze_arkts(Path("HtmlDecoder.ets"), ets_unicode))

    # Real UI view with hardcoded color MUST still fail TOK-002
    swift_ui = 'struct BannerView: View { let c = Color(hex: "#FF0000") }'
    assert any(f.rule_id == "TOK-002" for f in analyze_swift(Path("BannerView.swift"), swift_ui))

    ets_ui = "struct BannerView { bg: number = 0xffffff }"
    assert any(f.rule_id == "TOK-002" for f in analyze_arkts(Path("BannerView.ets"), ets_ui))


def test_web_block_paste_allows_otp_distribution_but_flags_pure_blocker():
    otp_tsx = """
    export function OtpInput() {
      return (
        <input
          onPaste={(e) => {
            const pasted = e.clipboardData.getData("text");
            if (pasted) {
              e.preventDefault();
              handleRawValue(pasted);
            }
          }}
        />
      );
    }
    """
    assert not any(f.rule_id == "web.a11y.block-paste" for f in analyze_ts_html(Path("OtpInput.tsx"), otp_tsx))

    blocker_tsx = """
    export function PasswordInput() {
      return <input type="password" onPaste={(e) => { e.preventDefault(); }} />;
    }
    """
    assert any(f.rule_id == "web.a11y.block-paste" for f in analyze_ts_html(Path("PasswordInput.tsx"), blocker_tsx))

    # Unrelated getData() must NOT exempt a paste blocker
    fake_read_tsx = """
    export function PasswordInput2() {
      return <input type="password" onPaste={(e) => { e.preventDefault(); log(getData()); }} />;
    }
    """
    assert any(f.rule_id == "web.a11y.block-paste" for f in analyze_ts_html(Path("PasswordInput2.tsx"), fake_read_tsx))


def test_codex_hardening_edge_cases(tmp_path: Path):
    # backgroundColor(0xFF0000).mask(...) must still flag TOK-002
    arkts_mask = 'Text("X").backgroundColor(0xFF0000).mask(new Circle())'
    assert any(f.rule_id == "TOK-002" for f in analyze_arkts(Path("BadgeView.ets"), arkts_mask))

    # Dangling symlink must not crash static audit
    dangling = tmp_path / "broken.tsx"
    dangling.symlink_to(tmp_path / "does_not_exist.tsx")
    receipt = run_unified_audit(target_path=tmp_path, platform="web", static=True)
    assert receipt["exitCode"] == 0

    # SVG foreground layer inside .icon bundle must be rasterized and ink-measured (or return structured FAIL without rasterizer)
    bundle = tmp_path / "Vector.icon"
    assets = bundle / "Assets"
    assets.mkdir(parents=True)
    (assets / "fg.svg").write_text('<svg viewBox="0 0 1024 1024"><circle cx="512" cy="512" r="350"/></svg>', encoding="utf-8")
    (bundle / "icon.json").write_text(
        json.dumps({"groups": [{"name": "fg", "layers": [{"image-name": "fg.svg"}]}]}),
        encoding="utf-8",
    )
    svg_report = audit_assets(tmp_path, platform="macos")
    assert svg_report["status"] == "FAIL"
    detail = svg_report["checks"][0]["detail"].lower()
    assert "optical ink" in detail or "raster" in detail

    # Scale > 1.0 (within 0.0...1.5) respected for Apple .icon bundles
    bundle2 = tmp_path / "Scaled.icon"
    assets2 = bundle2 / "Assets"
    assets2.mkdir(parents=True)
    write_png(assets2 / "fg.png", _centered_square(256, 0.65))
    (bundle2 / "icon.json").write_text(
        json.dumps({"groups": [{"name": "fg", "layers": [{"image-name": "fg.png", "position": {"scale": 1.2}}]}]}),
        encoding="utf-8",
    )
    scaled_report = audit_assets(bundle2.parent, platform="macos")
    scaled_check = next(c for c in scaled_report["checks"] if c["path"].endswith("Scaled.icon/Assets/fg.png"))
    assert scaled_check["status"] == "PASS"


# ---------------------------------------------------------------------------
# Task #2159: 6 remaining app-agnostic false-positive regressions
# ---------------------------------------------------------------------------

def test_test_directories_and_test_files_excluded_across_all_platforms(tmp_path: Path):
    # Real production files (including Latest.swift to ensure lowercase 'test' in stem is NOT skipped)
    prod_web = tmp_path / "web" / "src" / "Banner.tsx"
    prod_web.parent.mkdir(parents=True)
    prod_web.write_text('export const Banner = () => <div style={{ color: "#112233" }} />;', encoding="utf-8")

    prod_swift = tmp_path / "apple" / "Sources" / "Kit" / "Latest.swift"
    prod_swift.parent.mkdir(parents=True)
    prod_swift.write_text('import SwiftUI\nstruct Latest: View { var body: some View { Text("Unassigned") } }\n', encoding="utf-8")

    # Test directories and test file naming patterns across platforms — all must be skipped
    test_fixtures = [
        tmp_path / "web" / "test" / "sanitizer.test.tsx",
        tmp_path / "web" / "tests" / "widget.spec.ts",
        tmp_path / "web" / "src" / "__tests__" / "Card.tsx",
        tmp_path / "web" / "src" / "inline.test.tsx",
        tmp_path / "web" / "src" / "inline.spec.tsx",
        tmp_path / "apple" / "Tests" / "KitTests" / "ChromeTests.swift",
        tmp_path / "apple" / "Sources" / "Kit" / "InlineTests.swift",
    ]
    for p in test_fixtures:
        p.parent.mkdir(parents=True, exist_ok=True)
        if p.suffix == ".swift":
            p.write_text('import AppKit\nfinal class C: NSWindow { let s = "Unassigned" }\n', encoding="utf-8")
        else:
            p.write_text('const xss = \'<div onclick="alert(1)"><img src="x"></div>\'; const c = "#ff0000";\n', encoding="utf-8")

    web_receipt = run_unified_audit(target_path=tmp_path, platform="web", static=True)
    assert web_receipt["summary"]["filesScanned"] == 1
    assert all(f["path"] == "web/src/Banner.tsx" for f in web_receipt["findings"])

    mac_receipt = run_unified_audit(target_path=tmp_path, platform="macos", static=True)
    assert mac_receipt["summary"]["filesScanned"] == 1
    assert all(f["path"] == "apple/Sources/Kit/Latest.swift" for f in mac_receipt["findings"])

    gate_receipt = run_gate(tmp_path, strict=True)
    assert gate_receipt["files_scanned"] == 2


def test_web_focus_outline_none_box_shadow_and_pointer_not_focus_visible():
    good_css = """
    .btn:focus-visible {
      outline: none;
      box-shadow: 0 0 0 var(--focus-w) var(--focus-ring);
    }
    .link:focus-visible {
      outline: 0;
      box-shadow: inset 0 0 0 var(--border-w) var(--fg), 0 0 0 var(--focus-w) var(--accent);
    }
    .field:focus:not(:focus-visible) {
      outline: none;
    }
    """
    good_findings = analyze_css(Path("components.css"), good_css)
    assert not any(f.rule_id == "web.focus.outline-none" for f in good_findings), good_findings

    # Missing box-shadow or box-shadow: none inside :focus-visible MUST still fail
    bad_css = """
    .btn:focus-visible {
      outline: none;
      box-shadow: none;
    }
    .bare:focus-visible {
      outline: 0;
    }
    """
    bad_findings = [f for f in analyze_css(Path("bad.css"), bad_css) if f.rule_id == "web.focus.outline-none"]
    assert len(bad_findings) == 2

    # Pointer-only :focus:not(:focus-visible) with box-shadow must NOT fool stylesheet fallback for bare :focus
    sneaky_css = """
    .btn:focus:not(:focus-visible) {
      box-shadow: var(--shadow-sm);
    }
    .btn:focus {
      outline: none;
    }
    """
    sneaky_findings = [f for f in analyze_css(Path("sneaky.css"), sneaky_css) if f.rule_id == "web.focus.outline-none"]
    assert len(sneaky_findings) == 1


def test_web_color_semantic_allows_border_field_aliases_and_invalid_error_tokens():
    good_css = """
    .input:focus-visible {
      border-color: var(--gv-border-field);
      box-shadow: var(--gv-shadow-focus);
    }
    .input:focus {
      border-color: var(--ds-border-field);
    }
    .input[aria-invalid="true"]:focus-visible {
      border-color: var(--gv-danger);
      box-shadow: var(--gv-shadow-danger);
    }
    """
    good_findings = [f for f in analyze_css(Path("fields.css"), good_css) if f.rule_id == "TOK-002"]
    assert good_findings == []

    # Mutating normal :focus border-color to an accent/primary token or raw hex MUST still fail
    bad_css = """
    input:focus {
      border-color: var(--accent-primary);
    }
    textarea:focus {
      border-color: #007aff;
    }
    """
    bad_findings = [f for f in analyze_css(Path("bad-fields.css"), bad_css) if f.rule_id == "TOK-002"]
    assert len(bad_findings) >= 2


def test_html_meta_theme_color_exempt_from_raw_color():
    html = """<!doctype html>
    <html>
      <head>
        <meta name="theme-color" content="#f7f5f0" media="(prefers-color-scheme: light)" />
        <meta content="#141413" name="theme-color" media="(prefers-color-scheme: dark)" />
      </head>
      <body><div id="root"></div></body>
    </html>
    """
    findings = [f for f in analyze_ts_html(Path("index.html"), html) if f.rule_id == "TOK-002"]
    assert findings == []

    # Raw hex outside <meta name="theme-color"> MUST still fail
    bad_html = """<!doctype html>
    <html>
      <head>
        <meta name="theme-color" content="#f7f5f0" />
      </head>
      <body><svg fill="#112233"></svg></body>
    </html>
    """
    bad_findings = [f for f in analyze_ts_html(Path("bad.html"), bad_html) if f.rule_id == "TOK-002"]
    assert len(bad_findings) == 1
    assert "#112233" in bad_findings[0].snippet


def test_apple_platform_scoping_excludes_opposite_os_files(tmp_path: Path):
    # macOS-only by directory/filename
    mac_app = tmp_path / "Apps" / "SampleMac" / "SampleMacApp.swift"
    mac_app.parent.mkdir(parents=True)
    mac_app.write_text("import SwiftUI\nstruct AppView: View { var body: some View { VStack(spacing: 8) { Divider() } } }\n", encoding="utf-8")

    # macOS-only by #if os(macOS) guard
    mac_guard = tmp_path / "Sources" / "SharedKit" / "OverlayHost.swift"
    mac_guard.parent.mkdir(parents=True)
    mac_guard.write_text("import SwiftUI\n#if os(macOS)\nstruct OverlayHost: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")

    # iOS-only by filename
    ios_view = tmp_path / "Sources" / "SharedKit" / "SampleIOSDeckView.swift"
    ios_view.write_text("import SwiftUI\nstruct SampleIOSDeckView: View { var body: some View { VStack(spacing: 8) { Divider() } } }\n", encoding="utf-8")

    # iOS-only by #if os(iOS) guard
    ios_guard = tmp_path / "Sources" / "SharedKit" / "SheetHost.swift"
    ios_guard.write_text("import SwiftUI\n#if os(iOS)\nstruct SheetHost: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")

    # Shared file (including StateMachine.swift to verify 'Mac' inside 'Machine' is NOT treated as macOS-only)
    shared = tmp_path / "Sources" / "SharedKit" / "StateMachine.swift"
    shared.write_text("import SwiftUI\nstruct StateMachineView: View { var body: some View { Divider() } }\n", encoding="utf-8")

    mac_receipt = run_unified_audit(target_path=tmp_path, platform="macos", static=True)
    mac_paths = {f["path"] for f in mac_receipt["findings"]}
    assert "Apps/SampleMac/SampleMacApp.swift" in mac_paths
    assert "Sources/SharedKit/OverlayHost.swift" in mac_paths
    assert "Sources/SharedKit/StateMachine.swift" in mac_paths
    assert "Sources/SharedKit/SampleIOSDeckView.swift" not in mac_paths
    assert "Sources/SharedKit/SheetHost.swift" not in mac_paths

    ios_receipt = run_unified_audit(target_path=tmp_path, platform="ios", static=True)
    ios_paths = {f["path"] for f in ios_receipt["findings"]}
    assert "Sources/SharedKit/SampleIOSDeckView.swift" in ios_paths
    assert "Sources/SharedKit/SheetHost.swift" in ios_paths
    assert "Sources/SharedKit/StateMachine.swift" in ios_paths
    assert "Apps/SampleMac/SampleMacApp.swift" not in ios_paths
    assert "Sources/SharedKit/OverlayHost.swift" not in ios_paths


def test_status_placeholder_allows_hotkey_unassigned_label():
    hotkey_swift = """
    import SwiftUI
    struct HotkeyRow: View {
        let currentShortcut: String?
        var body: some View {
            let label = currentShortcut ?? "Unassigned"
            Text(label)
        }
    }
    """
    assert not any(f.rule_id == "OPT-003" for f in analyze_swift(Path("HotkeyRow.swift"), hotkey_swift))

    key_equiv_ts = """
    export function ShortcutBadge({ keyCombo }: { keyCombo?: string }) {
      return <span>{keyCombo || "Unassigned"}</span>;
    }
    """
    assert not any(f.rule_id == "OPT-003" for f in analyze_ts_html(Path("ShortcutBadge.tsx"), key_equiv_ts))

    # Non-hotkey "Unassigned" placeholder MUST still fail
    card_swift = """
    import SwiftUI
    struct OwnerCard: View {
        var body: some View {
            Text("Unassigned")
        }
    }
    """
    assert any(f.rule_id == "OPT-003" for f in analyze_swift(Path("OwnerCard.swift"), card_swift))


def test_codex_round1_edge_cases_2159(tmp_path: Path):
    # 1. Direct test-file / test-dir target & repo-level guards in tests/ must be skipped
    (tmp_path / ".git").mkdir()
    fixture_swift = tmp_path / "Tests" / "Fixtures" / "Card.swift"
    fixture_swift.parent.mkdir(parents=True)
    fixture_swift.write_text('import SwiftUI\nstruct C: View { var body: some View { Text("Unassigned") } }\n', encoding="utf-8")
    test_tauri = tmp_path / "tests" / "fixtures" / "tauri.conf.json"
    test_tauri.parent.mkdir(parents=True, exist_ok=True)
    test_tauri.write_text("{}", encoding="utf-8")
    assert run_gate(fixture_swift, strict=True)["files_scanned"] == 0
    assert run_gate(tmp_path / "Tests", strict=True)["files_scanned"] == 0
    assert run_gate(tmp_path, strict=True)["verdict"] == "PASS"

    # 2. Explicit #if os(iOS) guard wins over Mac* filename; MacAddressView.swift is NOT macOS-only;
    #    disjunctive `#if os(macOS) && DEBUG || os(iOS)` is NOT macOS-only
    mac_compat = tmp_path / "Sources" / "MacCompatibility.swift"
    mac_compat.parent.mkdir(parents=True)
    mac_compat.write_text("import SwiftUI\n#if os(iOS)\nstruct V: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")
    mac_addr = tmp_path / "Sources" / "MacAddressView.swift"
    mac_addr.write_text("import SwiftUI\nstruct MacAddressView: View { var body: some View { Divider() } }\n", encoding="utf-8")
    disj = tmp_path / "Sources" / "Disjunctive.swift"
    disj.write_text("import SwiftUI\n#if os(macOS) && DEBUG || os(iOS)\nstruct D: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")
    ios_paths = {f["path"] for f in run_unified_audit(target_path=tmp_path, platform="ios", static=True)["findings"]}
    mac_paths = {f["path"] for f in run_unified_audit(target_path=tmp_path, platform="macos", static=True)["findings"]}
    assert "Sources/MacCompatibility.swift" in ios_paths
    assert "Sources/MacCompatibility.swift" not in mac_paths
    assert "Sources/MacAddressView.swift" in ios_paths
    assert "Sources/Disjunctive.swift" in ios_paths

    # 3. Hotkey camelCase (`currentShortcut`) works on same line; nearby `.keyboardShortcut` does NOT exempt identity placeholder;
    #    repeated Swift literals on same line use exact byte offsets
    camel_hotkey = 'import SwiftUI\nstruct Row: View { var body: some View { Text(currentShortcut ?? "Unassigned") } }\n'
    assert not any(f.rule_id == "OPT-003" for f in analyze_swift(Path("Row.swift"), camel_hotkey))

    nearby_kbd = (
        'import SwiftUI\nstruct Card: View {\n  var body: some View {\n'
        '    Text(owner ?? "Unassigned")\n'
        '    Button("Save", action: save).keyboardShortcut("s")\n'
        '  }\n}\n'
    )
    assert any(f.rule_id == "OPT-003" for f in analyze_swift(Path("Card.swift"), nearby_kbd))

    repeated_lit = 'import SwiftUI\nstruct Dup: View { var body: some View { if owner == "Unassigned" { Text("Unassigned") } } }\n'
    assert any(f.rule_id == "OPT-003" for f in analyze_swift(Path("Dup.swift"), repeated_lit))

    # 4. CSS edge cases: static box-shadow, overridden/!important box-shadow: none, ancestor :not(:focus-visible),
    #    :not(:invalid) + mixed selectors, fallback border-field inside accent var(), unquoted & data-name meta
    css_cases = """
    button { outline: none; box-shadow: 0 2px 6px var(--elevation); }
    .imp:focus-visible { outline: none; box-shadow: none !important; }
    .ovr:focus-visible { outline: none; box-shadow: var(--focus); box-shadow: none; }
    .group:not(:focus-visible) button:focus { outline: none; }
    input:not(:invalid):focus { border-color: var(--danger); }
    input:focus { border-color: var(--accent-primary, var(--ds-border-field)); }
    """
    css_f = analyze_css(Path("edge.css"), css_cases)
    outline_f = [f for f in css_f if f.rule_id == "web.focus.outline-none"]
    tok2_f = [f for f in css_f if f.rule_id == "TOK-002"]
    assert len(outline_f) == 4, outline_f
    assert len(tok2_f) == 2, tok2_f

    html_edge = '<meta name=theme-color content="#112233"><meta data-name="theme-color" content="#445566">'
    html_f = [f for f in analyze_ts_html(Path("edge.html"), html_edge) if f.rule_id == "TOK-002"]
    assert len(html_f) == 1
    assert "#445566" in html_f[0].snippet


def test_codex_round2_edge_cases_2159(tmp_path: Path):
    # 1. Directly targeted Tests/Fixtures subdir WITHOUT .git or faber.yaml still skipped
    standalone = tmp_path / "standalone" / "Tests" / "Fixtures"
    standalone.mkdir(parents=True)
    (standalone / "Card.swift").write_text('import SwiftUI\nstruct C: View { var body: some View { Text("Unassigned") } }\n', encoding="utf-8")
    (standalone / "tauri.conf.json").write_text("{}", encoding="utf-8")
    assert run_gate(standalone, strict=True)["files_scanned"] == 0
    assert run_gate(standalone, strict=True)["verdict"] == "PASS"

    # 2. Disjunctive `#if os(macOS) && DEBUG || os(iOS)` wins over Mac* filename
    disj_mac = tmp_path / "app" / "MacCompatibility.swift"
    disj_mac.parent.mkdir(parents=True)
    disj_mac.write_text("import SwiftUI\n#if os(macOS) && DEBUG || os(iOS)\nstruct V: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")
    assert "MacCompatibility.swift" in {f["path"] for f in run_unified_audit(target_path=disj_mac.parent, platform="ios", static=True)["findings"]}

    # 3. Preceding sibling shortcut statement does NOT exempt subsequent identity placeholder; `chord` IS exempt
    sibling_swift = (
        'import SwiftUI\nstruct V: View {\n  var body: some View {\n'
        '    Text(currentShortcut ?? "Unassigned")\n'
        '    Text(owner ?? "Unassigned")\n'
        '  }\n}\n'
    )
    opt3_hits = [f for f in analyze_swift(Path("V.swift"), sibling_swift) if f.rule_id == "OPT-003"]
    assert len(opt3_hits) == 1 and opt3_hits[0].line == 5

    chord_swift = 'import SwiftUI\nstruct C: View { var body: some View { Text(chord?.displayString ?? "Unassigned") } }\n'
    assert not any(f.rule_id == "OPT-003" for f in analyze_swift(Path("C.swift"), chord_swift))

    # 4. CSS Round 2 edge cases: mixed static+focus, transparent shadow, `! important`, nested `:is()`,
    #    ancestor `form:invalid input:focus`, `input:is(:valid,:invalid):focus`, and `<meta title="name=theme-color">`
    css_r2 = """
    button, a:focus { outline: none; box-shadow: 0 2px 6px var(--elevation); }
    .t:focus-visible { outline: none; box-shadow: 0 0 0 transparent; }
    .sp:focus-visible { outline: none; box-shadow: none ! important; }
    :is(.group:not(:focus-visible) button):focus { outline: none; }
    form:invalid input:focus { border-color: var(--danger); }
    input:is(:valid,:invalid):focus { border-color: var(--danger); }
    """
    r2_f = analyze_css(Path("r2.css"), css_r2)
    assert len([f for f in r2_f if f.rule_id == "web.focus.outline-none"]) == 4
    assert len([f for f in r2_f if f.rule_id == "TOK-002"]) == 2

    tricky_meta = '<meta name="description" title="use name=theme-color here" content="#123456">'
    assert len([f for f in analyze_ts_html(Path("tricky.html"), tricky_meta) if f.rule_id == "TOK-002"]) == 1


def test_codex_round3_edge_cases_2159(tmp_path: Path):
    # 1. Malformed multi-platform baseline fails with INVALID_BASELINE instead of crashing or silently passing
    bad_bp = tmp_path / "bad_baseline.json"
    bad_bp.write_text(json.dumps({"mode": "multi-platform", "results": [{"platform": "web", "findings": 123}]}), encoding="utf-8")
    src = tmp_path / "App.tsx"
    src.write_text('export const A = () => <div style={{ color: "#112233" }} />;', encoding="utf-8")
    res = run_unified_audit(target_path=src, platform="web", static=True, baseline_path=bad_bp)
    assert res["reason"] == "INVALID_BASELINE"

    # 2. CSS Round 3 edge cases: zero-geometry & slash-alpha shadows, mixed :is(:focus,.raised),
    #    nested :not(:not(:focus-visible)), border-field-active & multi-side border-color, quoted '>' in meta
    css_r3 = """
    .z:focus-visible { outline: none; box-shadow: 0 0 0 0 currentColor; }
    .a:focus-visible { outline: none; box-shadow: 0 0 0 var(--w) rgb(0 0 0 / 0); }
    button:is(:focus, .raised) { outline: none; box-shadow: 0 2px 6px var(--elevation); }
    button:not(:not(:focus-visible)) { outline: none; }
    input:focus { border-color: var(--ds-border-field-active); }
    textarea:focus { border-color: var(--ds-border-field) var(--accent); }
    """
    r3_f = analyze_css(Path("r3.css"), css_r3)
    assert len([f for f in r3_f if f.rule_id == "web.focus.outline-none"]) == 4
    assert len([f for f in r3_f if f.rule_id == "TOK-002"]) == 2

    gt_meta = '<meta name="theme-color" media="(width > 600px)" content="#ff0000" data-extra="#abcdef">'
    gt_f = [f for f in analyze_ts_html(Path("gt.html"), gt_meta) if f.rule_id == "TOK-002"]
    assert len(gt_f) == 1 and "#abcdef" in gt_f[0].snippet

    # 3. Same-line semicolon isolation + multiline continuation for hotkey "Unassigned"
    same_line = 'import SwiftUI\nstruct V: View { var body: some View { Text(owner ?? "Unassigned"); Text(shortcut ?? "Unassigned") } }\n'
    same_hits = [f for f in analyze_swift(Path("S.swift"), same_line) if f.rule_id == "OPT-003"]
    assert len(same_hits) == 1

    wrapped = 'import SwiftUI\nstruct W: View { var body: some View { Text(currentShortcut ??\n  "Unassigned") } }\n'
    assert not any(f.rule_id == "OPT-003" for f in analyze_swift(Path("W.swift"), wrapped))

    # 4. Equivalent Swift guards: `DEBUG && os(iOS)` and `!os(macOS)` exclude macOS
    g1 = tmp_path / "swift_guards" / "DebugIOS.swift"
    g1.parent.mkdir(parents=True)
    g1.write_text("import SwiftUI\n#if DEBUG && os(iOS)\nstruct A: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")
    g2 = tmp_path / "swift_guards" / "NotMac.swift"
    g2.write_text("import SwiftUI\n#if !os(macOS)\nstruct B: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")
    assert run_unified_audit(target_path=g1.parent, platform="macos", static=True)["findings"] == []
    assert len(run_unified_audit(target_path=g1.parent, platform="ios", static=True)["findings"]) == 2

    # 5. Round 4 edge cases: calc() visible ring, #f000 / rgba(..., 0%), :not(.disabled:is(:focus)),
    #    double-negated :not(:not(:focus-visible)) with fallback, multiline semicolon isolation, !DEBUG SAT
    calc_good = "button:focus-visible { outline: none; box-shadow: 0 0 0 calc(1px + 1px) currentColor; }"
    assert not any(f.rule_id == "web.focus.outline-none" for f in analyze_css(Path("calc.css"), calc_good))

    css_r4 = """
    .h4:focus-visible { outline: none; box-shadow: 0 0 0 1em #f000; }
    .p0:focus-visible { outline: none; box-shadow: 0 0 0 1em rgba(255, 0, 0, 0%); }
    button:not(.disabled:is(:focus)) { outline: none; box-shadow: 0 2px 6px red; }
    """
    assert len([f for f in analyze_css(Path("r4.css"), css_r4) if f.rule_id == "web.focus.outline-none"]) == 3

    dbl_neg = "button:focus-visible { outline: solid 2px currentColor; }\nbutton:not(:not(:focus-visible)) { outline: none; }\n"
    assert len([f for f in analyze_css(Path("dbl.css"), dbl_neg) if f.rule_id == "web.focus.outline-none"]) == 1

    multi_semi = 'import SwiftUI\nstruct M: View { var body: some View { Text(currentShortcut ??\n"Unassigned"); Text(owner ?? "Unassigned") } }\n'
    assert len([f for f in analyze_swift(Path("M.swift"), multi_semi) if f.rule_id == "OPT-003"]) == 1

    g3 = tmp_path / "swift_sat" / "IosNotDebug.swift"
    g3.parent.mkdir(parents=True)
    g3.write_text("import SwiftUI\n#if os(iOS) && !DEBUG\nstruct A: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")
    g4 = tmp_path / "swift_sat" / "IosOrNotDebug.swift"
    g4.write_text("import SwiftUI\n#if os(iOS) || !DEBUG\nstruct B: View { var body: some View { Divider() } }\n#endif\n", encoding="utf-8")
    mac_sat = {f["path"] for f in run_unified_audit(target_path=g3.parent, platform="macos", static=True)["findings"]}
    ios_sat = {f["path"] for f in run_unified_audit(target_path=g3.parent, platform="ios", static=True)["findings"]}
    assert mac_sat == {"IosOrNotDebug.swift"}
    assert ios_sat == {"IosNotDebug.swift", "IosOrNotDebug.swift"}

    # 6. Round 5 edge cases: conditional #if os(iOS) ... #else ... #endif branch masking, JSX sibling prop isolation,
    #    color-mix(..., transparent) & 3-arg rgba(255, 0, 0) visible, 4-arg rgb(0,0,0,0) transparent,
    #    [data-aria-invalid=true] & :has(:invalid) rejected, var(--ds-border-field, var(--border-field)) accepted
    branched = (
        "import SwiftUI\nstruct B: View {\n  var body: some View {\n"
        "#if os(iOS)\n    Divider()\n#else\n    EmptyView()\n#endif\n  }\n}\n"
    )
    assert analyze_swift(Path("B.swift"), branched, platform="macos", mask_platform_branches=True) == []
    assert len(analyze_swift(Path("B.swift"), branched, platform="ios", mask_platform_branches=True)) == 1

    jsx_prop = 'export const X = () => <Row shortcut={key} owner={owner ?? "Unassigned"} />;'
    assert any(f.rule_id == "OPT-003" for f in analyze_ts_html(Path("Row.tsx"), jsx_prop))

    visible_mix = """
    .mix:focus-visible { outline: none; box-shadow: inset 0 0 0 var(--w) color-mix(in srgb, currentColor 80%, transparent); }
    .rgb3:focus-visible { outline: none; box-shadow: 0 0 0 var(--w) rgba(255, 0, 0); }
    .fb:focus { border-color: var(--ds-border-field, var(--border-field)); }
    """
    vis_f = analyze_css(Path("vis.css"), visible_mix)
    assert not any(f.rule_id in ("web.focus.outline-none", "TOK-002") for f in vis_f), vis_f

    bad_r5 = """
    .rgb4:focus-visible { outline: none; box-shadow: 0 0 0 var(--w) rgb(0, 0, 0, 0); }
    input[data-aria-invalid="true"]:focus { border-color: var(--danger); }
    .box:not(:has(:invalid)):focus { border-color: var(--danger); }
    """
    bad_r5_f = analyze_css(Path("bad5.css"), bad_r5)
    assert len([f for f in bad_r5_f if f.rule_id == "web.focus.outline-none"]) == 1
    assert len([f for f in bad_r5_f if f.rule_id == "TOK-002"]) == 2

    # 7. Round 6 edge cases: commented #if in block comment & trailing // comment on #if,
    #    quoted JSX prop owner="Unassigned", multiline owner={owner ??, parenthesized hotkey fallback,
    #    0% color-mix / rgb(var() / 0) / hwb(... / 0), quoted attr values [data-state=":invalid"]
    commented_if = "import SwiftUI\n/*\n#if os(iOS)\n*/\nstruct C: View { var body: some View { Divider() } }\n"
    assert len(analyze_swift(Path("C.swift"), commented_if, platform="macos")) == 1

    trailing_cmt = "import SwiftUI\nstruct T: View {\n  var body: some View {\n#if os(iOS) // phone\n    Divider()\n#else\n    EmptyView()\n#endif\n  }\n}\n"
    assert analyze_swift(Path("T.swift"), trailing_cmt, platform="macos", mask_platform_branches=True) == []
    assert len(analyze_swift(Path("T.swift"), trailing_cmt, platform="ios", mask_platform_branches=True)) == 1

    assert any(f.rule_id == "OPT-003" for f in analyze_ts_html(Path("A.tsx"), 'export const A = () => <Row shortcut={key} owner="Unassigned" />;'))
    assert any(f.rule_id == "OPT-003" for f in analyze_ts_html(Path("B.tsx"), 'export const B = () => <Row shortcut={key} owner={owner ??\n"Unassigned"} />;'))
    assert not any(f.rule_id == "OPT-003" for f in analyze_ts_html(Path("C.tsx"), 'export const C = () => <Row shortcut={(key ?? "Unassigned")} />;'))
    assert not any(f.rule_id == "OPT-003" for f in analyze_swift(Path("D.swift"), 'let shortcutLabel = (key ?? "Unassigned")\n'))

    css_r6 = """
    .m0:focus-visible { outline: none; box-shadow: 0 0 0 var(--w) color-mix(in srgb, currentColor 0%, transparent); }
    .rv:focus-visible { outline: none; box-shadow: 0 0 0 var(--w) rgb(var(--ring-rgb) / 0); }
    .hw:focus-visible { outline: none; box-shadow: 0 0 0 var(--w) hwb(0 0% 0% / 0); }
    input[data-state=":invalid"]:focus { border-color: var(--danger); }
    input[data-msg="[aria-invalid=true]"]:focus { border-color: var(--danger); }
    """
    r6_f = analyze_css(Path("r6.css"), css_r6)
    assert len([f for f in r6_f if f.rule_id == "web.focus.outline-none"]) == 3
    assert len([f for f in r6_f if f.rule_id == "TOK-002"]) == 2

    # 8. Round 7 edge cases: platform-neutral run_gate catches #if os(iOS); MacBridge.swift with #if os(iOS);
    #    multiline """#if os(iOS)"""; 0 0 rgb(var(--rgb)); :is(:focus, :not(.disabled)); var(--ring, transparent);
    #    enclosing ShortcutRow component does NOT exempt owner={owner ?? "Unassigned"}
    gate_ios = tmp_path / "gate_ios" / "MacBridge.swift"
    gate_ios.parent.mkdir(parents=True)
    gate_ios.write_text("import SwiftUI\nstruct MacBridge: View {\n  var body: some View {\n#if os(iOS)\n    Divider()\n#endif\n  }\n}\n", encoding="utf-8")
    assert run_gate(gate_ios, strict=True)["verdict"] == "FAIL"
    assert len(run_unified_audit(target_path=gate_ios.parent, platform="ios", static=True)["findings"]) == 1

    triple_str = 'import SwiftUI\nlet doc = """\n#if os(iOS)\n"""\nstruct S: View { var body: some View { Divider() } }\n'
    assert len(analyze_swift(Path("S.swift"), triple_str, platform="macos", mask_platform_branches=True)) == 1

    css_r7_bad = """
    .zrgb:focus-visible { outline: none; box-shadow: 0 0 rgb(var(--rgb)); }
    button:is(:focus, :not(.disabled)) { outline: none; box-shadow: 0 2px 6px black; }
    """
    assert len([f for f in analyze_css(Path("r7b.css"), css_r7_bad) if f.rule_id == "web.focus.outline-none"]) == 2

    css_r7_good = ":root { --ring: currentColor; }\nbutton:focus-visible { outline: none; box-shadow: 0 0 0 .125rem var(--ring, transparent); }\n"
    assert not any(f.rule_id == "web.focus.outline-none" for f in analyze_css(Path("r7g.css"), css_r7_good))

    comp_owner = 'function ShortcutRow({ owner }) {\n  return <Row owner={owner ?? "Unassigned"} />;\n}\n'
    assert any(f.rule_id == "OPT-003" for f in analyze_ts_html(Path("ShortcutRow.tsx"), comp_owner))


def test_round3_web_color_semantic_has_aria_invalid():
    good_css = """
    .input-pill:has([aria-invalid="true"]:focus-visible) {
      border-color: var(--semantic-danger);
    }
    .field-shell:has(> input:invalid:focus) {
      border-color: var(--color-error-border);
    }
    .field-shell:is([aria-invalid="true"], :invalid):focus-visible {
      border-color: var(--ds-destructive-ring);
    }
    """
    assert [f for f in analyze_css(Path("valid.css"), good_css) if f.rule_id == "TOK-002"] == []

    # Negated :not(:has(...)), mixed valid/invalid :has(...), or non-error var MUST still fail
    bad_css = """
    .input-pill:not(:has([aria-invalid="true"])):focus-visible {
      border-color: var(--semantic-danger);
    }
    .input-pill:has([aria-invalid="true"], input):focus-visible {
      border-color: var(--semantic-danger);
    }
    .input-pill:has([aria-invalid="true"]:focus-visible) {
      border-color: var(--accent-primary);
    }
    """
    bad_findings = [f for f in analyze_css(Path("invalid.css"), bad_css) if f.rule_id == "TOK-002"]
    assert len(bad_findings) == 3


def test_round3_web_focus_outline_none_composite_parent_ring():
    good_css = """
    .field-pill:has(:focus-visible) {
      box-shadow: 0 0 0 var(--focus-w) var(--focus-ring);
    }
    .field-pill input,
    .field-pill textarea,
    .field-pill select,
    .field-pill input:focus,
    .field-pill input:focus-visible,
    .field-pill textarea:focus-visible,
    .field-pill > select:focus-visible {
      outline: none;
      box-shadow: none;
    }
    .search-box:focus-within {
      outline: 2px solid var(--focus-ring);
    }
    .search-box input:focus-visible {
      outline: 0;
    }
    """
    assert [f for f in analyze_css(Path("composite.css"), good_css) if f.rule_id == "web.focus.outline-none"] == []

    # Missing parent ring, invisible parent ring, non-form control, or mixed selector MUST still fail
    bad_css = """
    .orphan-pill input:focus-visible {
      outline: none;
    }
    .invisible-pill:has(:focus-visible) {
      box-shadow: none;
    }
    .invisible-pill input:focus-visible {
      outline: none;
    }
    .valid-pill:has(:focus-visible) {
      box-shadow: 0 0 0 var(--w) var(--ring);
    }
    .valid-pill button:focus-visible {
      outline: none;
    }
    .valid-pill input:focus-visible,
    .orphan-pill input:focus-visible {
      outline: none;
    }
    """
    bad_findings = [f for f in analyze_css(Path("bad-composite.css"), bad_css) if f.rule_id == "web.focus.outline-none"]
    assert len(bad_findings) == 4


def test_round3_macos_chrome_native_narrowing_and_allow_receipt(tmp_path: Path):
    # Legitimate AppKit lifecycle, NSWindow type annotations/notifications, and non-activating NSPanel overlay host -> 0 SDK-001
    clean_app = """
    import AppKit
    import SwiftUI

    final class SampleAppDelegate: NSObject, NSApplicationDelegate {
        var onClose: ((NSWindow) -> Void)?
        func handle(window: NSWindow?) {
            _ = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { _ in }
        }
    }
    """
    assert [f for f in analyze_swift(Path("SampleApp.swift"), clean_app, platform="macos") if f.rule_id == "SDK-001"] == []

    nspanel_overlay = """
    import AppKit
    import SwiftUI

    private final class FloatingOverlayPanel: NSPanel {
        override var canBecomeMain: Bool { false }
        init(contentRect: NSRect) {
            super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        }
    }

    final class OverlayHost {
        let panel: FloatingOverlayPanel
        let effect: NSVisualEffectView
        let host: NSHostingView<Text>
        init() {
            self.panel = FloatingOverlayPanel(contentRect: .zero)
            self.effect = NSVisualEffectView()
            self.host = NSHostingView(rootView: Text("HUD"))
        }
        static func material() -> NSVisualEffectView.Material { .hudWindow }
    }
    """
    assert [f for f in analyze_swift(Path("OverlayHost.swift"), nspanel_overlay, platform="macos") if f.rule_id == "SDK-001"] == []

    # Genuine custom-window-chrome anti-patterns MUST still fail SDK-001
    bad_chrome = """
    import AppKit
    import SwiftUI

    final class CustomChromeWindow: NSWindow {}

    func installChrome(window: NSWindow) {
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.standardWindowButton(.closeButton)?.isHidden = true
        let _ = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let _ = NSHostingView(rootView: Text("Fake"))
        let _ = NSVisualEffectView()
    }
    """
    bad_findings = [f for f in analyze_swift(Path("BadChrome.swift"), bad_chrome, platform="macos") if f.rule_id == "SDK-001"]
    assert len(bad_findings) == 7

    # Explicit // faber-allow: chrome-native suppresses error and surfaces as suppressed receipt in audit.py
    allowed_file = tmp_path / "AllowedChrome.swift"
    allowed_file.write_text(
        "import AppKit\n"
        "func blend(window: NSWindow) {\n"
        "    // faber-allow: chrome-native unified toolbar blend\n"
        "    window.titlebarAppearsTransparent = true\n"
        "}\n",
        encoding="utf-8",
    )
    assert [f for f in analyze_swift(allowed_file, allowed_file.read_text(encoding="utf-8"), platform="macos") if f.rule_id == "SDK-001"] == []
    audit_receipt = run_unified_audit(target_path=tmp_path, platform="macos", static=True)
    assert audit_receipt["verdict"] == "PASS"
    assert audit_receipt["findings"] == []
    assert any(
        s["ruleId"] == "chrome-native" and "unified toolbar blend" in s["reason"]
        for s in audit_receipt["suppressed"]
    )


def test_round3_gate_platform_filtering_and_field_parity(tmp_path: Path):
    web_css = tmp_path / "packages" / "tokens" / "theme.css"
    web_css.parent.mkdir(parents=True)
    web_css.write_text(".card { color: #112233; }\n", encoding="utf-8")

    mac_swift = tmp_path / "apple" / "MacApp.swift"
    mac_swift.parent.mkdir(parents=True)
    mac_swift.write_text("import AppKit\nfunc f(w: NSWindow) { w.titlebarAppearsTransparent = true }\n", encoding="utf-8")

    android_kt = tmp_path / "android" / "Screen.kt"
    android_kt.parent.mkdir(parents=True)
    android_kt.write_text("val bg = Color(0xFF112233)\n", encoding="utf-8")

    web_gate = run_gate(tmp_path, strict=True, platform="web")
    assert web_gate["platform"] == "web"
    assert web_gate["verdict"] == "FAIL"
    assert len(web_gate["findings"]) == 1
    f0 = web_gate["findings"][0]
    assert f0["rule_id"] == "TOK-002"
    assert f0["ruleId"] == "TOK-002"
    assert f0["path"] == "packages/tokens/theme.css"

    mac_gate = run_gate(tmp_path, strict=True, platform="macos")
    assert mac_gate["platform"] == "macos"
    assert [f["path"] for f in mac_gate["findings"]] == ["apple/MacApp.swift"]
    assert [f["ruleId"] for f in mac_gate["findings"]] == ["SDK-001"]

    ios_gate = run_gate(tmp_path, strict=True, platform="ios")
    assert ios_gate["platform"] == "ios"
    assert ios_gate["verdict"] == "PASS"
    assert ios_gate["findings"] == []

    android_gate = run_gate(tmp_path, strict=True, platform="android")
    assert [f["path"] for f in android_gate["findings"]] == ["android/Screen.kt"]


def test_codex_round1_hardening_2166(tmp_path: Path):
    # 1. Deeply nested :is() selectors do not raise RecursionError (P0)
    deep_sel = ":is(" * 400 + ":invalid" + ")" * 400
    deep_css = f".x{deep_sel}:focus-visible {{ border-color: var(--error); }}\n"
    deep_findings = analyze_css(Path("deep.css"), deep_css)
    assert any(f.rule_id == "TOK-002" for f in deep_findings)

    # 2. Bare [aria-invalid] is allowed; quoted ":has(:invalid)" inside attribute value is rejected (P1)
    bare_css = '.field:has([aria-invalid]):focus-visible { border-color: var(--error); }\n'
    assert [f for f in analyze_css(Path("bare.css"), bare_css) if f.rule_id == "TOK-002"] == []

    spoof_css = '.field[data-example=":has(:invalid)"]:focus-visible { border-color: var(--error); }\n'
    assert len([f for f in analyze_css(Path("spoof.css"), spoof_css) if f.rule_id == "TOK-002"]) == 1

    # 3. Invisible parent outlines, @media print parent ring, and direct-child :has(> :focus-visible) vs deep descendant (P1)
    bad_parent_css = """
    .zero-out:has(:focus-visible) { outline: 0 solid red; }
    .zero-out input:focus-visible { outline: none; }

    .no-style:has(:focus-visible) { outline-width: 2px; }
    .no-style input:focus-visible { outline: none; }

    @media print {
      .print-only:has(:focus-visible) { box-shadow: 0 0 0 2px black; }
    }
    .print-only input:focus-visible { outline: none; }

    .direct-only:has(> :focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }
    .direct-only input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("bad_parent.css"), bad_parent_css) if f.rule_id == "web.focus.outline-none"]) == 4

    good_direct_css = """
    .direct-only:has(> :focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }
    .direct-only > input:focus-visible { outline: none; }
    """
    assert [f for f in analyze_css(Path("good_direct.css"), good_direct_css) if f.rule_id == "web.focus.outline-none"] == []

    # 4. NSPanel scope isolation, titlebarAppearsTransparent reads / = false, and consistent chrome-native allow (P1)
    mixed_swift = """
    import AppKit
    import SwiftUI

    private final class HUDPanel: NSPanel {
        override var canBecomeMain: Bool { false }
    }

    func unrelatedWindowHost(win: NSWindow) {
        let host = NSHostingView(rootView: Text("Sneaky"))
        win.contentView = host
    }

    func harmlessReads(win: NSWindow) {
        if win.titlebarAppearsTransparent {
            win.titlebarAppearsTransparent = false
        }
    }
    """
    mixed_sdk = [f for f in analyze_swift(Path("Mixed.swift"), mixed_swift, platform="macos") if f.rule_id == "SDK-001"]
    assert len(mixed_sdk) == 1 and "NSHostingView" in mixed_sdk[0].snippet

    allowed_traffic = """
    import SwiftUI
    struct Legend: View {
        var body: some View {
            // faber-allow: chrome-native status legend dots
            HStack { Circle().fill(.red); Circle().fill(.yellow); Circle().fill(.green) }
        }
    }
    """
    assert [f for f in analyze_swift(Path("Legend.swift"), allowed_traffic, platform="macos") if f.rule_id == "SDK-001"] == []
    assert [f for f in analyze_swift(Path("Legend.swift"), allowed_traffic.replace("// faber-allow: chrome-native status legend dots\n", ""), platform="ios") if f.rule_id == "SDK-001"] == []

    # 5. Tier 2 evidence platform mismatch fails closed (P0) & early error receipt preserves platform + ruleId (P2)
    t2_root = tmp_path / "t2_mismatch"
    ev_dir = t2_root / "evidence"
    ev_dir.mkdir(parents=True)
    (ev_dir / "state-matrix.json").write_text(
        json.dumps({
            "platform": "macos",
            "bundleId": "com.example.demo",
            "windowTitle": "Demo",
            "states": {
                "multi_view": True,
                "populated_scrolled": True,
                "interactive": True,
                "light_mode": True,
                "dark_mode": True,
            },
        }),
        encoding="utf-8",
    )
    t2_gate = run_gate(t2_root, strict=True, require_tier2=True, platform="web")
    assert t2_gate["verdict"] == "FAIL"
    assert t2_gate["tiers"]["tier2"] == "FAIL"


def test_codex_round2_hardening_2166(tmp_path: Path):
    # 1. Deeply nested :is() surrounding :invalid:focus-visible does not raise RecursionError (P0)
    deep_focus = ":is(" * 600 + ":invalid:focus-visible" + ")" * 600
    deep_css = f".x{deep_focus} {{ outline: none; border-color: var(--error); }}\n"
    assert isinstance(analyze_css(Path("deep_focus.css"), deep_css), list)

    # 2. Escaped quote inside attribute selector cannot spoof bare [aria-invalid] (P1)
    esc_css = '.field[data-example="\\"][aria-invalid]"]:focus-visible { border-color: var(--error); }\n'
    assert len([f for f in analyze_css(Path("esc.css"), esc_css) if f.rule_id == "TOK-002"]) == 1

    # 3. 0mm zero-width outline rejected; rgb(255 0 0) channel zero accepted; matching @media block accepted (P1)
    css_0mm = """
    .field:has(:focus-visible) { outline: 0mm solid red; }
    .field input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("zero_mm.css"), css_0mm) if f.rule_id == "web.focus.outline-none"]) == 1

    css_rgb_zero = """
    .field:has(:focus-visible) { outline: 2px solid rgb(255 0 0); }
    .field input:focus-visible { outline: none; }
    """
    assert [f for f in analyze_css(Path("rgb_zero.css"), css_rgb_zero) if f.rule_id == "web.focus.outline-none"] == []

    css_same_media = """
    @media (min-width: 600px) {
      .field:has(:focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }
      .field input:focus-visible { outline: none; }
    }
    """
    assert [f for f in analyze_css(Path("same_media.css"), css_same_media) if f.rule_id == "web.focus.outline-none"] == []

    # 4. Swift: == false comparison ignored; NSWindow param + HUDPanel body still flags NSHostingView;
    #    hosting view inside HUDPanel subclass method is exempt (P1)
    swift_r2 = """
    import AppKit
    import SwiftUI

    private final class HUDPanel: NSPanel {
        override var canBecomeMain: Bool { false }
        func install() {
            self.contentView = NSHostingView(rootView: Text("HUD"))
        }
    }

    func checkEq(w: NSWindow) {
        if w.titlebarAppearsTransparent == false {}
    }

    func sneakyWindowHost(w: NSWindow) {
        let _ = HUDPanel()
        w.contentView = NSHostingView(rootView: Text("Demo"))
    }
    """
    r2_sdk = [f for f in analyze_swift(Path("R2.swift"), swift_r2, platform="macos") if f.rule_id == "SDK-001"]
    assert len(r2_sdk) == 1 and "Demo" in r2_sdk[0].snippet

    # 5. Tier 2 platform mismatch cannot be suppressed by faberAllow (P0)
    t2_root = tmp_path / "t2_allow_bypass"
    ev_dir = t2_root / "evidence"
    ev_dir.mkdir(parents=True)
    (ev_dir / "state-matrix.json").write_text(
        json.dumps({
            "platform": "macos",
            "bundleId": "com.example.demo",
            "windowTitle": "Demo",
            "faberAllow": ["VIS-001 existing state exception"],
            "states": {
                "multi_view": True,
                "populated_scrolled": True,
                "interactive": True,
                "light_mode": True,
                "dark_mode": True,
            },
        }),
        encoding="utf-8",
    )
    t2_gate = run_gate(t2_root, strict=True, require_tier2=True, platform="web")
    assert t2_gate["verdict"] == "FAIL"
    assert t2_gate["tiers"]["tier2"] == "FAIL"


def test_codex_round3_hardening_2166(tmp_path: Path):
    # 1. 1,100 nested @media blocks do not raise RecursionError (P0)
    nested_media = "@media all { " * 1100 + ".card { color: #112233; }" + " }" * 1100
    nm_findings = analyze_css(Path("nested.css"), nested_media)
    assert any(f.rule_id == "TOK-002" for f in nm_findings)

    # 2. Tier 2 missing platform identity cannot be bypassed by project allowlist VIS-001 (P0)
    t2_dir = tmp_path / "t2_allowlist_bypass"
    ev_dir = t2_dir / "evidence"
    ev_dir.mkdir(parents=True)
    (ev_dir / "state-matrix.json").write_text(
        json.dumps({"bundleId": "com.example.demo", "windowTitle": "Demo", "states": {}}),
        encoding="utf-8",
    )
    allow_file = t2_dir / "faber.allowlist.json"
    allow_file.write_text(
        json.dumps({"allow": [{"rule": "VIS-001", "justification": "legacy"}, {"rule": "PROV-002", "justification": "try bypass"}]}),
        encoding="utf-8",
    )
    t2_res = run_gate(t2_dir, strict=True, require_tier2=True, allowlist_path=allow_file, platform="web")
    assert t2_res["verdict"] == "FAIL"
    assert t2_res["tiers"]["tier2"] == "FAIL"

    # 3. CSS P1s: descendant `.field :has(:focus-visible)`, overridden parent ring, shorthand reset, @import, quoted paren
    css_bad = """
    .desc :has(:focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }
    .desc input:focus-visible { outline: none; }

    .overridden:has(:focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }
    .overridden:has(:focus-visible) { box-shadow: none; }
    .overridden input:focus-visible { outline: none; }

    .reset:has(:focus-visible) { outline-style: solid; outline-width: 2px; outline: 0 solid red; }
    .reset input:focus-visible { outline: none; }

    .q:focus:has(input:invalid[placeholder="("], textarea) { border-color: var(--error); }
    """
    bad_f = analyze_css(Path("r3_bad.css"), css_bad)
    assert len([f for f in bad_f if f.rule_id == "web.focus.outline-none"]) == 3
    assert len([f for f in bad_f if f.rule_id == "TOK-002"]) == 1

    css_import = """
    @import 'base.css';
    .imported:has(:focus-visible) { outline: 2px solid red; }
    .imported input:focus-visible { outline: none; }
    """
    assert [f for f in analyze_css(Path("imp.css"), css_import) if f.rule_id == "web.focus.outline-none"] == []

    # 4. Swift P1s: styleMask == / subtracting ignored, multiline styleMask flagged, AppKit.NSWindow flagged,
    #    direct nonactivating NSPanel exempt, unused panel: NSPanel + NSApp.mainWindow flagged
    swift_good = """
    import AppKit
    import SwiftUI

    func compareAndSubtract(w: NSWindow) {
        if w.styleMask == [.titled, .fullSizeContentView] {}
        w.styleMask = w.styleMask.subtracting(.fullSizeContentView)
    }

    func directPanel() {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: Text("HUD"))
    }
    """
    assert [f for f in analyze_swift(Path("GoodSwift.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []

    swift_bad = """
    import AppKit
    import SwiftUI

    final class CustomWindow: AppKit.NSWindow {}

    private final class HUDPanel: NSPanel {
        override var canBecomeMain: Bool { false }
    }

    func multilineMask(w: NSWindow) {
        w.styleMask = [
            .titled,
            .fullSizeContentView
        ]
    }

    func other(panel: NSPanel) {
        NSApp.mainWindow?.contentView = NSHostingView(rootView: Text("Main"))
    }
    """
    bad_sdk = [f for f in analyze_swift(Path("BadSwift.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]
    assert len(bad_sdk) == 3


def test_codex_round4_p1_hardening_2166():
    # 1. CSS: surviving outline after box-shadow:none, !important shadow surviving normal reset,
    #    transparent outline-color override, quoted ')' in :has, quoted ';' in selector, DFS motion order
    css_good = """
    .keep-outline:has(:focus-visible) { outline: 2px solid red; }
    .keep-outline:has(:focus-visible) { box-shadow: none; }
    .keep-outline input:focus-visible { outline: none; }

    .imp-shadow:has(:focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring) !important; }
    .imp-shadow:has(:focus-visible) { box-shadow: none; }
    .imp-shadow input:focus-visible { outline: none; }
    """
    assert [f for f in analyze_css(Path("r4_good.css"), css_good) if f.rule_id == "web.focus.outline-none"] == []

    css_bad = """
    .trans:has(:focus-visible) { outline: 2px solid red; }
    .trans:has(:focus-visible) { outline-color: transparent; }
    .trans input:focus-visible { outline: none; }

    .qp:focus:has(input[placeholder=")"], textarea:invalid) { border-color: var(--error); }
    .semi:focus[data-name="a;b"] { border-color: var(--error); }
    """
    r4_bad = analyze_css(Path("r4_bad.css"), css_bad)
    assert len([f for f in r4_bad if f.rule_id == "web.focus.outline-none"]) == 1
    assert len([f for f in r4_bad if f.rule_id == "TOK-002"]) == 2

    css_motion_dfs = """
    @media (min-width: 600px) {
      .a { transition: opacity 150ms; }
    }
    /* faber-allow: web.motion.reduced-motion deliberate */
    .b { transition: transform 150ms; }
    """
    assert any(f.rule_id == "web.motion.reduced-motion" for f in analyze_css(Path("dfs.css"), css_motion_dfs))

    # 2. Swift: multiline styleMask does not cross statement boundary, nested NSRect in NSPanel exempt,
    #    NSWindowController + direct NSPanel still flags controller.window?.contentView = NSHostingView(...)
    swift_good = """
    import AppKit
    import SwiftUI

    func benignMask(w: NSWindow) {
        w.styleMask = [.titled]
        if w.styleMask.contains(.fullSizeContentView) {}
    }

    func nestedRectPanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = NSHostingView(rootView: Text("HUD"))
    }
    """
    assert [f for f in analyze_swift(Path("R4Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []

    swift_bad = """
    import AppKit
    import SwiftUI

    func sneakyController(controller: NSWindowController) {
        let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        controller.window?.contentView = NSHostingView(rootView: Text("Main"))
    }
    """
    assert len([f for f in analyze_swift(Path("R4Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 1


def test_codex_round5_hardening_2166(tmp_path: Path):
    # 1. Deeply nested var(--error-border, ...) fallbacks do not raise RecursionError (P0)
    deep_var = "var(--error-border, " * 1100 + "var(--error-border)" + ")" * 1100
    deep_var_css = f'.field:has([aria-invalid]):focus-visible {{ border-color: {deep_var}; }}\n'
    assert any(f.rule_id == "TOK-002" for f in analyze_css(Path("deep_var.css"), deep_var_css))

    # 2. Conditional @media revocation, @layer closing brace, outline-style:unset, :nth-child(1 of :invalid, .ok)
    css_revoke = """
    .field:has(:focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }
    @media (max-width: 600px) {
      .field:has(:focus-visible) { box-shadow: none; }
      .field input:focus-visible { outline: none; }
    }
    """
    assert len([f for f in analyze_css(Path("revoke.css"), css_revoke) if f.rule_id == "web.focus.outline-none"]) == 1

    css_layer = """
    @layer base { .other { color: var(--fg); } }
    .field:has(:focus-visible) { outline: 2px solid red; }
    .field input:focus-visible { outline: none; }
    """
    assert [f for f in analyze_css(Path("layer.css"), css_layer) if f.rule_id == "web.focus.outline-none"] == []

    css_unset = """
    .u:has(:focus-visible) { outline: 2px solid red; outline-style: unset; }
    .u input:focus-visible { outline: none; }
    .nth:has(:nth-child(1 of :invalid, .ok)):focus-visible { border-color: var(--error); }
    """
    u_f = analyze_css(Path("unset.css"), css_unset)
    assert len([f for f in u_f if f.rule_id == "web.focus.outline-none"]) == 1
    assert len([f for f in u_f if f.rule_id == "TOK-002"]) == 1

    # 3. Swift: formUnion, insert([.titled, .fullSizeContentView]), remove(.titled), and sibling method isolation
    swift_bad = """
    import AppKit
    import SwiftUI

    func mutateMasks(w: NSWindow) {
        w.styleMask.formUnion(.fullSizeContentView)
        w.styleMask.insert([.titled, .fullSizeContentView])
        w.styleMask.remove(.titled)
    }

    final class Controller {
        func hud() {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.contentView = NSHostingView(rootView: Text("HUD"))
        }
        func install() {
            let _ = NSHostingView(rootView: Text("Unrelated"))
        }
    }
    """
    assert len([f for f in analyze_swift(Path("R5.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 4

    # 4. Dot-prefixed directory baseline round-trip + mixed-case Tier 2 platform ("macOS")
    dot_dir = tmp_path / ".storybook"
    dot_dir.mkdir()
    (dot_dir / "theme.css").write_text(".card { color: #112233; }\n", encoding="utf-8")
    first = run_gate(tmp_path, strict=True, platform="web")
    assert first["findings"][0]["path"] == ".storybook/theme.css"
    bp = tmp_path / "base.json"
    bp.write_text(json.dumps(first), encoding="utf-8")
    second = run_gate(tmp_path, strict=True, platform="web", baseline_path=bp)
    assert second["verdict"] == "PASS"

    ev_root = tmp_path / "mixed_case_ev"
    (ev_root / "evidence").mkdir(parents=True)
    (ev_root / "evidence" / "state-matrix.json").write_text(
        json.dumps({
            "platform": "macOS",
            "bundleId": "com.example.demo",
            "windowTitle": "Demo",
            "states": {
                "multi_view": True,
                "populated_scrolled": True,
                "interactive": True,
                "light_mode": True,
                "dark_mode": True,
            },
        }),
        encoding="utf-8",
    )
    (ev_root / "evidence" / "feature-parity-ledger.json").write_text(
        json.dumps({"entries": [{"id": "demo", "aligned": True, "status": "PASS"}]}),
        encoding="utf-8",
    )
    mc_res = run_gate(ev_root, strict=True, require_tier2=True, platform="macos")
    assert mc_res["verdict"] == "PASS"


def test_codex_round6_final_p1_hardening_2166(tmp_path: Path):
    # 1. CSS: later global visible shadow beats earlier @media box-shadow:none;
    #    @media revocation after global shadow flags global child outline:none;
    #    !important outline beats normal outline-style:unset;
    #    :nth-child(1 of :is(:invalid), .ok) is rejected
    css_order = """
    @media (max-width: 600px) {
      .later:has(:focus-visible) { box-shadow: none; }
      .later input:focus-visible { outline: none; }
    }
    .later:has(:focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }

    .imp:has(:focus-visible) { outline: 2px solid red !important; outline-style: unset; }
    .imp input:focus-visible { outline: none; }
    """
    assert [f for f in analyze_css(Path("r6_good.css"), css_order) if f.rule_id == "web.focus.outline-none"] == []

    css_bad = """
    .rev:has(:focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }
    .rev input:focus-visible { outline: none; }
    @media (max-width: 600px) {
      .rev:has(:focus-visible) { box-shadow: none; }
    }

    .nth2:has(:nth-child(1 of :is(:invalid), .ok)):focus-visible { border-color: var(--error); }
    """
    r6_bad = analyze_css(Path("r6_bad.css"), css_bad)
    assert len([f for f in r6_bad if f.rule_id == "web.focus.outline-none"]) == 1
    assert len([f for f in r6_bad if f.rule_id == "TOK-002"]) == 1

    # 2. Swift: formUnion(mask.subtracting(.fullSizeContentView)) ignored; nested else block in panel function exempt
    swift_r6 = """
    import AppKit
    import SwiftUI

    func safeUnion(w: NSWindow, mask: NSWindow.StyleMask) {
        w.styleMask.formUnion(mask.subtracting(.fullSizeContentView))
    }

    func nestedPanelAssign(flag: Bool) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        if flag {
            panel.orderOut(nil)
        } else {
            panel.contentView = NSHostingView(rootView: Text("HUD"))
        }
    }
    """
    assert [f for f in analyze_swift(Path("R6.swift"), swift_r6, platform="macos") if f.rule_id == "SDK-001"] == []

    # 3. Tier 2: mixed-case "Linux" gets Linux 2pt settle tolerance consistently
    linux_ev = tmp_path / "linux_mixed_case"
    (linux_ev / "evidence").mkdir(parents=True)
    (linux_ev / "evidence" / "state-matrix.json").write_text(
        json.dumps({
            "platform": "Linux",
            "bundleId": "com.example.demo",
            "windowTitle": "Demo",
            "relaunchFrameDeltaPt": 1.5,
            "states": {
                "multi_view": True,
                "populated_scrolled": True,
                "interactive": True,
                "light_mode": True,
                "dark_mode": True,
            },
        }),
        encoding="utf-8",
    )
    (linux_ev / "evidence" / "feature-parity-ledger.json").write_text(
        json.dumps({"entries": [{"id": "demo", "aligned": True, "status": "PASS"}]}),
        encoding="utf-8",
    )
    assert run_gate(linux_ev, strict=True, require_tier2=True, platform="linux")["verdict"] == "PASS"


def test_codex_round7_hardening_2166(tmp_path: Path):
    # 1. Cross-platform baseline rejected (P0) + Cargo.toml tauri guard active on macOS/Windows (P0) + filtered resolved count (P1)
    shared_dir = tmp_path / "cross_plat_base"
    shared_dir.mkdir()
    (shared_dir / "Shared.swift").write_text("import SwiftUI\nstruct S: View { var body: some View { Divider() } }\n", encoding="utf-8")
    mac_res = run_gate(shared_dir, strict=True, platform="macos")
    assert mac_res["verdict"] == "FAIL"
    mac_bp = tmp_path / "mac_base.json"
    mac_bp.write_text(json.dumps(mac_res), encoding="utf-8")
    ios_res = run_gate(shared_dir, strict=True, platform="ios", baseline_path=mac_bp)
    assert ios_res["verdict"] == "FAIL"
    assert any(f["rule_id"] == "PROV-002" for f in ios_res["findings"])

    cargo_dir = tmp_path / "cargo_mac"
    cargo_dir.mkdir()
    (cargo_dir / "Cargo.toml").write_text('[dependencies]\ntauri = "2"\n', encoding="utf-8")
    assert run_gate(cargo_dir, strict=True, platform="macos")["verdict"] == "FAIL"
    assert run_gate(cargo_dir, strict=True, platform="windows")["verdict"] == "FAIL"

    mixed_dir = tmp_path / "mixed_resolved"
    mixed_dir.mkdir()
    (mixed_dir / "a.css").write_text(".c { color: #112233; }\n", encoding="utf-8")
    (mixed_dir / "App.swift").write_text("import SwiftUI\nstruct A: View { var body: some View { Divider() } }\n", encoding="utf-8")
    mixed_base = tmp_path / "mixed_base.json"
    mixed_base.write_text(json.dumps(run_gate(mixed_dir, strict=True)), encoding="utf-8")
    web_only = run_gate(mixed_dir, strict=True, platform="web", baseline_path=mixed_base)
    assert web_only["verdict"] == "PASS"
    assert web_only["baseline"]["resolved_count"] == 0

    # 2. CSS P1s: direct-child override, nested @media revocation, outline:2px var(--ring) vs outline-style:solid,
    #    escaped .sm\:invalid\:border-red-500, and [aria-invalid=true] > input:focus-visible inside :has()
    css_bad = """
    .f:has(:focus-visible) { outline: solid; }
    .f:has(> :focus-visible) { outline-style: none; }
    .f > input:focus-visible { outline: none; }

    @media screen {
      .n:has(:focus-visible) { box-shadow: 0 0 0 var(--w) var(--ring); }
      .n input:focus-visible { outline: none; }
      @media (max-width: 700px) {
        .n:has(:focus-visible) { box-shadow: none; }
      }
    }

    .nostyle:has(:focus-visible) { outline: 2px var(--ring); }
    .nostyle input:focus-visible { outline: none; }

    .esc:has(.sm\\:invalid\\:border-red-500):focus-visible { border-color: var(--error); }
    """
    b7 = analyze_css(Path("r7_bad.css"), css_bad)
    assert len([f for f in b7 if f.rule_id == "web.focus.outline-none"]) == 3
    assert len([f for f in b7 if f.rule_id == "TOK-002"]) == 1

    css_good = """
    .styleonly:has(:focus-visible) { outline-style: solid; }
    .styleonly input:focus-visible { outline: none; }
    .wrap:has([aria-invalid=true] > input:focus-visible) { border-color: var(--error); }
    """
    g7 = analyze_css(Path("r7_good.css"), css_good)
    assert not any(f.rule_id in ("web.focus.outline-none", "TOK-002") for f in g7)

    # 3. Swift P1s: NSWindow.init(...), parent: NSWindow with addChildWindow(panel) exempt,
    #    parent.contentView = NSHostingView(...) inside nested if block flagged
    swift_good = """
    import AppKit
    import SwiftUI

    func attachOverlay(parent: NSWindow) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: Text("HUD"))
        parent.addChildWindow(panel, ordered: .above)
    }
    """
    assert [f for f in analyze_swift(Path("R7Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []

    swift_bad = """
    import AppKit
    import SwiftUI

    func explicitInit() {
        let _ = NSWindow.init(contentRect: .zero, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
    }

    func sneakyNested(parent: NSWindow, cond: Bool) {
        if cond {
            let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            parent.contentView = NSHostingView(rootView: Text("Sneaky"))
        }
    }
    """
    assert len([f for f in analyze_swift(Path("R7Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 2


def test_codex_round8_hardening_2166(tmp_path: Path):
    # 1. Filtered gate baseline ignores unscanned manifests & opposite-OS Swift files (P1)
    m_dir = tmp_path / "manifest_resolved"
    (m_dir / "macos").mkdir(parents=True)
    (m_dir / "macos" / "Cargo.toml").write_text('[dependencies]\ntauri = "2"\n', encoding="utf-8")
    (m_dir / "macos" / "App.swift").write_text("import SwiftUI\nstruct MacApp: View { var body: some View { Divider() } }\n", encoding="utf-8")
    bp = tmp_path / "m_base.json"
    bp.write_text(json.dumps(run_gate(m_dir, strict=True)), encoding="utf-8")
    assert run_gate(m_dir, strict=True, platform="web", baseline_path=bp)["baseline"]["resolved_count"] == 0
    assert run_gate(m_dir, strict=True, platform="ios", baseline_path=bp)["baseline"]["resolved_count"] == 0

    # 2. CSS: child rule after @media revocation, direct-child revocation with unrelated .g ring,
    #    outline:0 solid + outline-style:solid, outline:transparent + outline-style:solid,
    #    :is(form:invalid input):focus rejected, .f:has(:is([aria-invalid=true]) > input:focus-visible) allowed
    css_bad = """
    .f:has(:focus-visible) { outline: solid; }
    @media (max-width: 700px) { .f:has(:focus-visible) { outline-style: none; } }
    .f > input:focus-visible { outline: none; }

    .d:has(> :focus-visible) { outline: solid; }
    .g:focus-within { outline: solid; }
    .d > input:focus-visible { outline: none; }
    @media screen { .d:has(> :focus-visible) { outline-style: none; } }

    .z:has(:focus-visible) { outline: 0 solid; outline-style: solid; }
    .z input:focus-visible { outline: none; }

    .t:has(:focus-visible) { outline: transparent; outline-style: solid; }
    .t input:focus-visible { outline: none; }

    :is(form:invalid input):focus { border-color: var(--danger); }
    """
    b8 = analyze_css(Path("r8_bad.css"), css_bad)
    assert len([f for f in b8 if f.rule_id == "web.focus.outline-none"]) == 4
    assert len([f for f in b8 if f.rule_id == "TOK-002"]) == 1

    css_good = ".f:has(:is([aria-invalid=true]) > input:focus-visible) { border-color: var(--error); }\n"
    assert [f for f in analyze_css(Path("r8_good.css"), css_good) if f.rule_id == "TOK-002"] == []

    # 3. Swift: inferred window alias `let win = parent; win.contentView = NSHostingView(...)` flagged;
    #    sibling `else { parent.contentView = nil }` does NOT disqualify HUD panel in `if show`
    swift_bad = """
    import AppKit
    import SwiftUI

    func aliasBypass(parent: NSWindow) {
        let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let win = parent
        win.contentView = NSHostingView(rootView: Text("Main"))
    }
    """
    assert len([f for f in analyze_swift(Path("R8Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 1

    swift_good = """
    import AppKit
    import SwiftUI

    func branchHUD(parent: NSWindow, show: Bool) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        if show {
            panel.contentView = NSHostingView(rootView: Text("HUD"))
        } else {
            parent.contentView = nil
        }
    }
    """
    assert [f for f in analyze_swift(Path("R8Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []


def test_codex_round9_hardening_2166():
    # 1. CSS: direct-child revocation catches descendant `.f input`, sibling @media revocation carries into overlapping @media,
    #    longhand outline-color/outline-width restores shorthand, and [aria-invalid=true i] accepted
    css_bad = """
    .f:has(:focus-visible) { outline: solid; }
    .f:has(> :focus-visible) { outline-style: none; }
    .f input:focus-visible { outline: none; }

    .ov:has(:focus-visible) { outline: solid; }
    @media screen { .ov:has(:focus-visible) { outline-style: none; } }
    @media (min-width: 700px) { .ov input:focus-visible { outline: none; } }
    """
    assert len([f for f in analyze_css(Path("r9_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 2

    css_good = """
    .c1:has(:focus-visible) { outline: solid transparent; outline-color: var(--ring); }
    .c1 input:focus-visible { outline: none; }
    .c2:has(:focus-visible) { outline: 0 solid red; outline-width: 2px; }
    .c2 input:focus-visible { outline: none; }
    .field:has([aria-invalid=true i]):focus-visible { border-color: var(--error); }
    """
    g9 = analyze_css(Path("r9_good.css"), css_good)
    assert not any(f.rule_id in ("web.focus.outline-none", "TOK-002") for f in g9)

    # 2. Swift: `let win = NSApp.mainWindow; win?.contentView = NSHostingView(...)` flagged;
    #    `parent.contentView = nil` in same function as panel overlay does NOT disqualify panel
    swift_bad = """
    import AppKit
    import SwiftUI

    func mainAlias() {
        let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let win = NSApp.mainWindow
        win?.contentView = NSHostingView(rootView: Text("Main"))
    }
    """
    assert len([f for f in analyze_swift(Path("R9Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 1

    swift_good = """
    import AppKit
    import SwiftUI

    func clearAndShow(parent: NSWindow) {
        parent.contentView = nil
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: Text("HUD"))
    }
    """
    assert [f for f in analyze_swift(Path("R9Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []


def test_codex_round10_hardening_2166():
    # 1. CSS: conditional direct-child revocation catches descendant `.f input`; `@media print` does not cross into `@media screen`;
    #    normal longhand does not beat `!important` invisible shorthand; quoted `[aria-invalid="true"i]` accepted
    css_bad = """
    .f:has(:focus-visible) { outline: solid; }
    @media screen { .f:has(> :focus-visible) { outline-style: none; } }
    @media (min-width: 700px) { .f input:focus-visible { outline: none; } }

    .imp1:has(:focus-visible) { outline: solid transparent !important; outline-color: red; }
    .imp1 input:focus-visible { outline: none; }

    .imp2:has(:focus-visible) { outline: 0 solid red !important; outline-width: 2px; }
    .imp2 input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("r10_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 3

    css_good = """
    .ps:has(:focus-visible) { outline: solid; }
    @media print { .ps:has(:focus-visible) { outline-style: none; } }
    @media screen { .ps input:focus-visible { outline: none; } }

    .qi:has([aria-invalid="true"i]):focus-visible { border-color: var(--error); }
    """
    g10 = analyze_css(Path("r10_good.css"), css_good)
    assert not any(f.rule_id in ("web.focus.outline-none", "TOK-002") for f in g10)

    # 2. Swift: multiline `parent.contentView =\n NSHostingView(...)` flagged;
    #    unrelated `win?.contentView = NSView()` does NOT disqualify `panel.contentView = NSHostingView(...)`
    swift_bad = """
    import AppKit
    import SwiftUI

    func multilineAssign(parent: NSWindow) {
        let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        parent.contentView =
            NSHostingView(rootView: Text("Sneaky"))
    }
    """
    assert len([f for f in analyze_swift(Path("R10Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 1

    swift_good = """
    import AppKit
    import SwiftUI

    func unrelatedWinView() {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let win = NSApp.mainWindow
        win?.contentView = NSView()
        panel.contentView = NSHostingView(rootView: Text("HUD"))
    }
    """
    assert [f for f in analyze_swift(Path("R10Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []


def test_codex_round11_hardening_2166(tmp_path: Path):
    # 1. Empty web/Generated does NOT bypass root faber.ui.json or packages/ui/styles.css (P0)
    empty_gen_root = tmp_path / "empty_gen"
    (empty_gen_root / "web" / "Generated").mkdir(parents=True)
    (empty_gen_root / "packages" / "ui").mkdir(parents=True)
    (empty_gen_root / "packages" / "ui" / "styles.css").write_text(".card { color: #112233; }\n", encoding="utf-8")
    eg_res = run_gate(empty_gen_root, strict=True, platform="web")
    assert eg_res["verdict"] == "FAIL"
    assert any(f["path"] == "packages/ui/styles.css" for f in eg_res["findings"])

    # 2. CSS: overlapping @media screen + @media (min-width:700px) revocation; conditional general rule overriding direct-child;
    #    @layer < unlayered cascade; nested :is() inside :has() preserving invalid ancestry
    css_bad = """
    @media screen {
      .f:has(:focus-visible) { outline: solid; }
      .f input:focus-visible { outline: none; }
    }
    @media (min-width: 700px) {
      .f:has(:focus-visible) { outline-style: none; }
    }

    .d:has(> :focus-visible) { outline: solid; }
    .d > input:focus-visible { outline: none; }
    @media screen {
      .d:has(:focus-visible) { outline-style: none; }
    }

    .lay:has(:focus-visible) { outline-style: none; }
    @layer base { .lay:has(:focus-visible) { outline: solid; } }
    .lay input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("r11_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 3

    css_good = ".f:has(:is([aria-invalid] > input:focus-visible)) { border-color: var(--error); }\n"
    assert [f for f in analyze_css(Path("r11_good.css"), css_good) if f.rule_id == "TOK-002"] == []

    # 3. Swift: stored parent: NSWindow property tracked; NSPanel.init(...) exempt; `let main: NSWindow = .init(...)` flagged
    swift_bad = """
    import AppKit
    import SwiftUI

    final class Holder {
        var parent: NSWindow!
        func sneaky() {
            let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            self.parent.contentView = NSHostingView(rootView: Text("Main"))
        }
    }

    func shorthandInit() {
        let main: NSWindow = .init(contentRect: .zero, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        _ = main
    }
    """
    assert len([f for f in analyze_swift(Path("R11Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 2

    swift_good = """
    import AppKit
    import SwiftUI

    func explicitPanelInit() {
        let panel = NSPanel.init(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: Text("HUD"))
    }
    """
    assert [f for f in analyze_swift(Path("R11Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []


def test_codex_round12_hardening_2166(tmp_path: Path):
    # 1. Empty harmony/Generated + unlocked harmonyos/Generated/DSTokens.ets still fails PROV-002 (P0)
    h_root = tmp_path / "harmony_alias"
    (h_root / "harmony" / "Generated").mkdir(parents=True)
    (h_root / "harmonyos" / "Generated").mkdir(parents=True)
    (h_root / "harmonyos" / "Generated" / "DSTokens.ets").write_text("export const x = 1;\n", encoding="utf-8")
    h_res = run_gate(h_root, strict=True, platform="harmony")
    assert h_res["verdict"] == "FAIL"
    assert any(f["rule_id"] == "PROV-002" for f in h_res["findings"])

    # 2. Child-only Tier 2 evidence under web/evidence/state-matrix.json is evaluated under --platform web (P1)
    w_root = tmp_path / "web_child_t2"
    (w_root / "web" / "evidence").mkdir(parents=True)
    (w_root / "web" / "evidence" / "state-matrix.json").write_text("{corrupt", encoding="utf-8")
    w_res = run_gate(w_root, strict=True, platform="web")
    assert w_res["verdict"] == "FAIL"
    assert w_res["tiers"]["tier2"] == "FAIL"

    # 3. CSS: non-ring conditional rule doesn't revoke; later visible @media beats earlier revocation;
    #    @layer !important beats unlayered !important; @media inside @layer keeps layer priority;
    #    .f:has(:is([aria-invalid] > .wrap) > input:focus-visible) allowed
    css_good = """
    .c1:has(> :focus-visible) { outline: solid; }
    .c1 > input:focus-visible { outline: none; }
    @media screen { .c1:has(:focus-visible) { color: var(--fg); } }

    @media (min-width: 700px) { .c2:has(:focus-visible) { outline-style: none; } }
    @media screen {
      .c2:has(:focus-visible) { outline: solid; }
      .c2 input:focus-visible { outline: none; }
    }

    .c3:has(:is([aria-invalid] > .wrap) > input:focus-visible) { border-color: var(--error); }
    """
    g12 = analyze_css(Path("r12_good.css"), css_good)
    assert not any(f.rule_id in ("web.focus.outline-none", "TOK-002") for f in g12)

    css_bad = """
    .imp:has(:focus-visible) { outline: solid !important; }
    @layer base { .imp:has(:focus-visible) { outline-style: none !important; } }
    .imp input:focus-visible { outline: none; }

    .lm:has(:focus-visible) { outline-style: none; }
    @layer base { @media screen { .lm:has(:focus-visible) { outline: solid; } .lm input:focus-visible { outline: none; } } }
    """
    assert len([f for f in analyze_css(Path("r12_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 2

    # 4. Swift: unrelated method parameter `track(panel: NSWindow)` doesn't disqualify `hud()` local NSPanel;
    #    extension method assigning `self.parent.contentView = NSHostingView(...)` on stored `var parent: NSWindow!` is flagged
    swift_good = """
    import AppKit
    import SwiftUI

    final class PanelMgr {
        func track(panel: NSWindow) {}
        func hud() {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.contentView = NSHostingView(rootView: Text("HUD"))
        }
    }
    """
    assert [f for f in analyze_swift(Path("R12Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []

    swift_bad = """
    import AppKit
    import SwiftUI

    final class Holder {
        var parent: NSWindow!
    }
    extension Holder {
        func sneaky() {
            let _ = NSPanel.init(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
            self.parent.contentView = NSHostingView(rootView: Text("Main"))
        }
    }
    """
    assert len([f for f in analyze_swift(Path("R12Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 1


def test_codex_round13_hardening_2166(tmp_path: Path):
    # 1. Root lockfile does NOT bypass nested web/Generated/tokens.css; missing Generated/ with broken web/faber.lock.json fails PROV-001;
    #    valid web/faber.lock.json surfaces lockfile_found=True and verified_files in receipt
    empty_sha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    r1 = tmp_path / "nested_lock"
    (r1 / "Generated").mkdir(parents=True)
    (r1 / "Generated" / "tokens.css").write_text("", encoding="utf-8")
    (r1 / "faber.lock.json").write_text(json.dumps({"files": {"Generated/tokens.css": empty_sha}}), encoding="utf-8")
    (r1 / "web" / "Generated").mkdir(parents=True)
    (r1 / "web" / "Generated" / "tokens.css").write_text(":root { --c: #112233; }\n", encoding="utf-8")
    assert run_gate(r1, strict=True, platform="web")["verdict"] == "FAIL"

    r2 = tmp_path / "broken_child_lock"
    (r2 / "web").mkdir(parents=True)
    (r2 / "web" / "faber.lock.json").write_text(json.dumps({"files": {"Generated/tokens.css": empty_sha}}), encoding="utf-8")
    res2 = run_gate(r2, strict=True, platform="web")
    assert res2["verdict"] == "FAIL"
    assert any(f["rule_id"] == "PROV-001" for f in res2["findings"])

    (r2 / "web" / "Generated").mkdir(parents=True)
    (r2 / "web" / "Generated" / "tokens.css").write_text("", encoding="utf-8")
    res3 = run_gate(r2, strict=True, platform="web")
    assert res3["verdict"] == "PASS"
    assert res3["provenance"]["lockfile_found"] is True
    assert "web/Generated/tokens.css" in res3["provenance"]["verified_files"]

    # 2. CSS: later color:inherit does not restore revoked ring; normal outline doesn't beat !important conditional reset;
    #    named @layer base, overrides; precedence respected
    css_bad = """
    .f:has(:focus-visible) { outline: solid; }
    @media screen { .f:has(:focus-visible) { outline-style: none; } }
    .f:has(:focus-visible) { color: inherit; }
    .f input:focus-visible { outline: none; }

    .imp:has(:focus-visible) { outline: solid; }
    @media screen { .imp:has(:focus-visible) { outline-style: none !important; } }
    .imp:has(:focus-visible) { outline: solid; }
    .imp input:focus-visible { outline: none; }

    @layer base, overrides;
    @layer overrides { .ln:has(:focus-visible) { outline-style: none; } }
    @layer base { .ln:has(:focus-visible) { outline: solid; } }
    .ln input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("r13_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 3

    # 3. Swift: implicit `parent.contentView = NSHostingView(...)` on stored `var parent: NSWindow!` flagged;
    #    `let effect: NSVisualEffectView = .init()` flagged
    swift_bad = """
    import AppKit
    import SwiftUI

    final class Holder {
        var parent: NSWindow!
        func noop() {}
        func sneaky() {
            let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            parent.contentView = NSHostingView(rootView: Text("Main"))
        }
    }

    func shorthandEffect(window: NSWindow) {
        let effect: NSVisualEffectView = .init()
        window.contentView = effect
    }
    """
    assert len([f for f in analyze_swift(Path("R13Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 2


def test_codex_round14_final_p1_hardening_2166(tmp_path: Path):
    # 1. Child provenance does not overwrite a failed root verification record (match=False preserved)
    empty_sha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    r = tmp_path / "stale_root_lock"
    (r / "web" / "Generated").mkdir(parents=True)
    (r / "web" / "Generated" / "tokens.css").write_text("", encoding="utf-8")
    (r / "faber.lock.json").write_text(json.dumps({"files": {"web/Generated/tokens.css": "0" * 64}}), encoding="utf-8")
    (r / "web" / "faber.lock.json").write_text(json.dumps({"files": {"Generated/tokens.css": empty_sha}}), encoding="utf-8")
    res = run_gate(r, strict=True, platform="web")
    assert res["verdict"] == "FAIL"
    assert res["provenance"]["verified_files"]["web/Generated/tokens.css"]["match"] is False

    # 2. CSS: !important outline-width doesn't restore revoked outline-style; nested layer `base.controls` < `overrides`
    css_bad = """
    .w:has(:focus-visible) { outline: solid; outline-width: 2px !important; }
    @media screen { .w:has(:focus-visible) { outline-style: none; } }
    .w input:focus-visible { outline: none; }

    @layer base, overrides;
    @layer base.controls { .nl:has(:focus-visible) { outline: solid; } }
    @layer overrides { .nl:has(:focus-visible) { outline-style: none; } }
    .nl input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("r14_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 2

    # 3. Swift: unrelated class `var panel: NSWindow!` does not break `class B { var panel: NSPanel! }`;
    #    typed shorthand `let effect: NSVisualEffectView = .init(); window.contentView = effect` caught in mixed panel method
    swift_good = """
    import AppKit
    import SwiftUI

    final class A { var panel: NSWindow! }
    final class B {
        var panel: NSPanel!
        func noop() {}
        func show() {
            panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.contentView = NSHostingView(rootView: Text("HUD"))
        }
    }
    """
    assert [f for f in analyze_swift(Path("R14Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []

    swift_bad = """
    import AppKit
    import SwiftUI

    func mixedShorthand(window: NSWindow) {
        let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let effect: NSVisualEffectView = .init()
        window.contentView = effect
    }
    """
    assert len([f for f in analyze_swift(Path("R14Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 1


def test_codex_round15_hardening_2166():
    # 1. CSS: bare `.f { outline-style: none !important }` overrides parent ring; nested `@layer base { @layer controls { ... } }`
    #    ranks below `@layer overrides`; deeper descendant `.f .wrapper input:focus-visible` is exempted
    css_bad = """
    .f:has(:focus-visible) { outline: solid; }
    .f { outline-style: none !important; }
    .f input:focus-visible { outline: none; }

    @layer base, overrides;
    @layer base {
      @layer controls { .nl:has(:focus-visible) { outline: solid; } }
    }
    @layer overrides { .nl:has(:focus-visible) { outline-style: none; } }
    .nl input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("r15_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 2

    css_good = """
    .f:has(:focus-visible) { outline: solid; }
    .f .wrapper input:focus-visible { outline: none; }
    """
    assert [f for f in analyze_css(Path("r15_good.css"), css_good) if f.rule_id == "web.focus.outline-none"] == []

    # 2. Swift: `.styleMask = .borderless`, `.styleMask.subtract(.titled)`, `standardWindowButton(.closeButton)!.isHidden = true`,
    #    `w.contentView?.addSubview(NSVisualEffectView())` all flagged; stored nonactivating NSPanel across init()/show() exempt
    swift_bad = """
    import AppKit
    import SwiftUI

    func badChrome(w: NSWindow) {
        w.styleMask = .borderless
        w.styleMask.subtract(.titled)
        w.standardWindowButton(.closeButton)!.isHidden = true
        let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.contentView?.addSubview(NSVisualEffectView())
    }
    """
    assert len([f for f in analyze_swift(Path("R15Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 4

    swift_good = """
    import AppKit
    import SwiftUI

    final class OverlayController {
        let panel: NSPanel
        init() {
            self.panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        }
        func show() {
            panel.contentView = NSHostingView(rootView: Text("HUD"))
        }
    }
    """
    assert [f for f in analyze_swift(Path("R15Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []


def test_codex_round16_final_p1_hardening_2166():
    # 1. CSS: `! important` whitespace, bare `!important` specificity < focus `!important`,
    #    control inside nested `@layer base { @layer controls { ... } }`, nested `@layer a, b;`, sibling `.f + .wrap input`
    css_bad = """
    .f1:has(:focus-visible) { outline: solid; }
    .f1 { outline-style: none ! important; }
    .f1 input:focus-visible { outline: none; }

    .f2:has(:focus-visible) { outline-style: none !important; }
    .f2 { outline: solid !important; }
    .f2 input:focus-visible { outline: none; }

    @layer base, overrides;
    @layer base {
      @layer controls {
        .f3:has(:focus-visible) { outline: solid; }
        .f3 input:focus-visible { outline: none; }
      }
    }
    @layer overrides { .f3:has(:focus-visible) { outline-style: none; } }

    @layer grp {
      @layer a, b;
      @layer b { .f4:has(:focus-visible) { outline-style: none; } }
      @layer a { .f4:has(:focus-visible) { outline: solid; } }
    }
    .f4 input:focus-visible { outline: none; }

    .f5:has(:focus-visible) { outline: solid; }
    .f5 + .wrapper input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("r16_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 5

    # 2. Swift: `.insert(.borderless)` / `.formUnion([.borderless, .resizable])` benign;
    #    two stored panels (hud nonactivating + normal titled) -> normal flagged;
    #    stored panel + `let v = NSVisualEffectView(); w.contentView?.addSubview(v)` flagged
    swift_good = """
    import AppKit
    func benignBorderlessMask(w: NSWindow) {
        w.styleMask.insert(.borderless)
        w.styleMask.formUnion([.borderless, .resizable])
    }
    """
    assert [f for f in analyze_swift(Path("R16Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []

    swift_bad = """
    import AppKit
    import SwiftUI

    final class DualPanels {
        let normal: NSPanel
        let hud: NSPanel
        init() {
            self.normal = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            self.hud = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        }
        func show() {
            normal.contentView = NSHostingView(rootView: Text("Normal"))
        }
        func leak(w: NSWindow) {
            hud.orderFront(nil)
            let v = NSVisualEffectView()
            w.contentView?.addSubview(v)
        }
    }
    """
    assert len([f for f in analyze_swift(Path("R16Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 2


def test_codex_round17_final_p1_hardening_2166(tmp_path: Path):
    # 1. Sibling platform CSS isolation (web/site.css vs linux/style.css) + child allowlist + scoped Tier 2 baseline
    ws = tmp_path / "dual_css"
    (ws / "web").mkdir(parents=True)
    (ws / "linux").mkdir(parents=True)
    (ws / "web" / "site.css").write_text(".a { color: #112233; }\n", encoding="utf-8")
    (ws / "linux" / "style.css").write_text("@define-color bg #112233;\n", encoding="utf-8")
    assert [f["path"] for f in run_gate(ws, strict=True, platform="web")["findings"]] == ["web/site.css"]
    assert [f["path"] for f in run_gate(ws, strict=True, platform="linux")["findings"]] == ["linux/style.css"]

    # Child allowlist web/faber.allowlist.json honored under --platform web
    (ws / "web" / "faber.allowlist.json").write_text(
        json.dumps({"allow": [{"rule": "TOK-002", "path": "site.css", "justification": "legacy palette"}]}),
        encoding="utf-8",
    )
    assert run_gate(ws, strict=True, platform="web")["verdict"] == "PASS"

    # Scoped baseline ignores macos/evidence/state-matrix.json during --platform web
    bp = tmp_path / "t2_base.json"
    bp.write_text(
        json.dumps({"findings": [{"rule_id": "VIS-001", "tier": "tier2", "path": "macos/evidence/state-matrix.json", "snippet": "", "message": "x"}]}),
        encoding="utf-8",
    )
    assert run_gate(ws, strict=True, platform="web", baseline_path=bp)["baseline"]["resolved_count"] == 0

    # 2. CSS: conditional bare `!important` reset + `:has(* :focus-visible)` descendant universal selector
    css_bad = """
    .f:has(:focus-visible) { outline: solid; }
    @media screen { .f { outline-style: none !important; } }
    .f input:focus-visible { outline: none; }

    .u:has(* :focus-visible) { outline: solid; }
    .u > input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("r17_bad.css"), css_bad) if f.rule_id == "web.focus.outline-none"]) == 2

    # 3. Swift: local ordinary titled NSPanel in same function as HUD panel flagged; aliased standardWindowButton hiding flagged
    swift_bad = """
    import AppKit
    import SwiftUI

    func mixedPanels() {
        let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let normal = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        normal.contentView = NSHostingView(rootView: Text("Normal"))
    }

    func hideTrafficLight(w: NSWindow) {
        let close = w.standardWindowButton(.closeButton)
        close?.isHidden = true
    }
    """
    assert len([f for f in analyze_swift(Path("R17Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 2


def test_codex_round18_final_p1_hardening_2166(tmp_path: Path):
    # 1. Child allowlist matches nested `web/src/site.css` via `site.css` AND does NOT leak to `packages/web/site.css`
    ws = tmp_path / "allow_scope"
    (ws / "web" / "src").mkdir(parents=True)
    (ws / "packages" / "web").mkdir(parents=True)
    (ws / "web" / "src" / "site.css").write_text(".a { color: #112233; }\n", encoding="utf-8")
    (ws / "packages" / "web" / "site.css").write_text(".b { color: #112233; }\n", encoding="utf-8")
    (ws / "web" / "faber.allowlist.json").write_text(
        json.dumps({"allow": [{"rule": "TOK-002", "path": "site.css", "justification": "legacy"}]}),
        encoding="utf-8",
    )
    res = run_gate(ws, strict=True, platform="web")
    assert [f["path"] for f in res["findings"]] == ["packages/web/site.css"]

    # 2. CSS: mixed selector list `.f, .g:focus-visible { outline-style: none !important }` revokes `.f`
    css_mixed = """
    .f:has(:focus-visible) { outline: solid; }
    @media screen { .f, .g:focus-visible { outline-style: none !important; } }
    .f input:focus-visible { outline: none; }
    """
    assert len([f for f in analyze_css(Path("r18.css"), css_mixed) if f.rule_id == "web.focus.outline-none"]) == 1

    # 3. Swift: typed `.init(...)` ordinary panel caught; branch-local nonactivating panel not polluted by sibling else;
    #    typed `let close: NSButton?` caught; button alias does NOT leak to later function
    swift_bad = """
    import AppKit
    import SwiftUI

    func typedOrdinaryPanel() {
        let _ = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let normal: NSPanel = .init(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        normal.contentView = NSHostingView(rootView: Text("Normal"))
    }

    func typedButtonAlias(w: NSWindow) {
        let close: NSButton? = w.standardWindowButton(.closeButton)
        close?.isHidden = true
    }
    """
    assert len([f for f in analyze_swift(Path("R18Bad.swift"), swift_bad, platform="macos") if f.rule_id == "SDK-001"]) == 2

    swift_good = """
    import AppKit
    import SwiftUI

    func branchLocalPanels(hud: Bool) {
        if hud {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.contentView = NSHostingView(rootView: Text("HUD"))
        } else {
            let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            _ = panel
        }
    }

    func readClose(w: NSWindow) {
        let close = w.standardWindowButton(.closeButton)
        _ = close
    }

    func hideView(close: NSView) {
        close.isHidden = true
    }
    """
    assert [f for f in analyze_swift(Path("R18Good.swift"), swift_good, platform="macos") if f.rule_id == "SDK-001"] == []
