"""Regression tests for Wave 2 first-party precision & sabotage recall fixes (#4060)."""

from __future__ import annotations

import json
from pathlib import Path

from PIL import Image, ImageDraw

from conformance import asset_gate, audit
from conformance.analyzers import (
    common,
    csharp_ast,
    kotlin_ast,
    rust_ast,
    swift_ast,
    web_ast,
    xaml_ast,
)
from conformance.guidelines import validate_rule_registry


def test_rule_registry_valid_with_new_wave2_rules() -> None:
    report = validate_rule_registry()
    assert report["ok"] is True, report["errors"]
    assert "windows.layout.nested-scroll" in report["guidelinesRuleIds"]
    assert "android.shell.native" in report["guidelinesRuleIds"]


def _save_rect_png(path: Path, box: tuple[int, int, int, int], size: int = 1024, bg_alpha: int = 0) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    img = Image.new("RGBA", (size, size), (20, 40, 80, bg_alpha))
    draw = ImageDraw.Draw(img)
    draw.rectangle(box, fill=(240, 240, 245, 255))
    img.save(path, "PNG")


def test_asset_gate_composites_multilayer_icon_bundle(tmp_path: Path) -> None:
    bundle = tmp_path / "Landmarks.icon"
    assets = bundle / "Assets"
    # Corner accent alone has ink ~0.26, but composited span (117..916) is 799/1024 = 0.78.
    _save_rect_png(assets / "layer-5.png", (117, 556, 382, 639))
    _save_rect_png(assets / "layer-2.png", (313, 327, 895, 766))
    _save_rect_png(assets / "layer-1.png", (638, 514, 916, 597))
    (bundle / "icon.json").write_text(
        json.dumps({
            "groups": [
                {"layers": [{"image-name": "layer-5.png", "opacity": 0.8}]},
                {"layers": [{"image-name": "layer-2.png"}, {"image-name": "layer-1.png", "opacity": 0.8}]},
            ],
            "supported-platforms": {"squares": "shared"},
        }),
        encoding="utf-8",
    )
    report = asset_gate.audit_assets(bundle)
    assert report["exitCode"] == 0, report
    assert all(c["status"] == "PASS" for c in report["checks"])
    for chk in report["checks"]:
        assert 0.77 <= chk["metric"] <= 0.79, chk

    # A single tiny foreground layer MUST still fail.
    bad = tmp_path / "Tiny.icon"
    _save_rect_png(bad / "Assets" / "tiny.png", (400, 400, 650, 650))
    (bad / "icon.json").write_text(
        json.dumps({"groups": [{"layers": [{"image-name": "tiny.png"}]}]}),
        encoding="utf-8",
    )
    bad_report = asset_gate.audit_assets(bad, platform="macos")
    assert bad_report["exitCode"] == 1
    assert any(c["id"] == "APPLE-DOCK-INK" and c["status"] == "FAIL" for c in bad_report["checks"])


def test_asset_gate_appiconset_ios_full_bleed_and_legacy_mac_sizes(tmp_path: Path) -> None:
    appiconset = tmp_path / "App" / "Assets.xcassets" / "AppIcon.appiconset"
    appiconset.mkdir(parents=True)
    # Full-bleed opaque 1024x1024 iOS icon (OS applies squircle mask)
    Image.new("RGBA", (1024, 1024), (20, 80, 180, 255)).save(appiconset / "IosIcon.png", "PNG")
    # Small legacy macOS rasters where 1px padding misses 0.72..0.86
    _save_rect_png(appiconset / "icon_16x16.png", (1, 1, 15, 15), size=16)
    _save_rect_png(appiconset / "icon_32x32.png", (1, 1, 30, 30), size=32)
    # Valid 128x128 macOS raster (106/128 = 0.828)
    _save_rect_png(appiconset / "icon_128x128.png", (11, 11, 117, 117), size=128)
    # Invalid 128x128 macOS raster (40/128 = 0.312) must still fail on macos
    _save_rect_png(appiconset / "icon_bad_128.png", (44, 44, 84, 84), size=128)
    # Full-bleed opaque 180px iPhone & 167px iPad & watchOS 1024px slots emitted by AppleIconCompiler.exportAppIconSet
    Image.new("RGBA", (180, 180), (20, 80, 180, 255)).save(appiconset / "iphone_180.png", "PNG")
    Image.new("RGBA", (167, 167), (20, 80, 180, 255)).save(appiconset / "ipad_167.png", "PNG")
    Image.new("RGBA", (1024, 1024), (20, 80, 180, 255)).save(appiconset / "watch_1024.png", "PNG")
    (appiconset / "Contents.json").write_text(
        json.dumps({
            "images": [
                {"filename": "IosIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"},
                {"filename": "iphone_180.png", "idiom": "iphone", "scale": "3x", "size": "60x60"},
                {"filename": "ipad_167.png", "idiom": "ipad", "scale": "2x", "size": "83.5x83.5"},
                {"filename": "watch_1024.png", "idiom": "universal", "platform": "watchos", "size": "1024x1024"},
                {"filename": "icon_16x16.png", "idiom": "mac", "scale": "1x", "size": "16x16"},
                {"filename": "icon_32x32.png", "idiom": "mac", "scale": "1x", "size": "32x32"},
                {"filename": "icon_128x128.png", "idiom": "mac", "scale": "1x", "size": "128x128"},
                {"filename": "icon_bad_128.png", "idiom": "mac", "scale": "1x", "size": "128x128"},
            ]
        }),
        encoding="utf-8",
    )

    ios_report = asset_gate.audit_assets(tmp_path, platform="ios")
    assert ios_report["exitCode"] == 0, ios_report
    assert sorted(Path(c["path"]).name for c in ios_report["checks"]) == [
        "IosIcon.png", "ipad_167.png", "iphone_180.png",
    ]

    mac_report = asset_gate.audit_assets(tmp_path, platform="macos")
    assert mac_report["exitCode"] == 1
    assert sorted(Path(c["path"]).name for c in mac_report["checks"]) == [
        "icon_128x128.png", "icon_16x16.png", "icon_32x32.png", "icon_bad_128.png",
    ]
    failed_paths = [Path(c["path"]).name for c in mac_report["checks"] if c["status"] == "FAIL"]
    assert failed_paths == ["icon_bad_128.png"]

    # Unreferenced leftover PNG inside a valid mac-only Contents.json must NOT satisfy iOS.
    leftover_root = tmp_path / "mac_only"
    leftover_set = leftover_root / "App" / "Assets.xcassets" / "AppIcon.appiconset"
    leftover_set.mkdir(parents=True)
    Image.new("RGBA", (1024, 1024), (20, 80, 180, 255)).save(leftover_set / "leftover_ios.png", "PNG")
    _save_rect_png(leftover_set / "icon_128x128.png", (11, 11, 117, 117), size=128)
    (leftover_set / "Contents.json").write_text(
        json.dumps({"images": [{"filename": "icon_128x128.png", "idiom": "mac", "scale": "1x", "size": "128x128"}]}),
        encoding="utf-8",
    )
    leftover_ios = asset_gate.audit_assets(leftover_root, platform="ios")
    assert leftover_ios["exitCode"] == 1
    assert any(c["id"] == "IOS-ASSETS-MISSING" for c in leftover_ios["checks"])

    all_report = asset_gate.audit_assets(tmp_path)
    assert all_report["exitCode"] == 1
    assert [Path(c["path"]).name for c in all_report["checks"] if c["status"] == "FAIL"] == ["icon_bad_128.png"]


def test_asset_gate_zero_opacity_and_single_layer_translation(tmp_path: Path) -> None:
    zero_bundle = tmp_path / "Zero.icon"
    _save_rect_png(zero_bundle / "Assets" / "fg.png", (112, 112, 912, 912))
    (zero_bundle / "icon.json").write_text(
        json.dumps({"groups": [{"layers": [{"image-name": "fg.png", "opacity": 0.0}]}]}),
        encoding="utf-8",
    )
    zero_report = asset_gate.audit_assets(zero_bundle, platform="macos")
    assert zero_report["exitCode"] == 1, zero_report

    shifted_bundle = tmp_path / "Shifted.icon"
    _save_rect_png(shifted_bundle / "Assets" / "fg.png", (112, 112, 912, 912))
    (shifted_bundle / "icon.json").write_text(
        json.dumps({"groups": [{"layers": [{"image-name": "fg.png", "position": {"translation-in-points": [256, 256]}}]}]}),
        encoding="utf-8",
    )
    shifted_report = asset_gate.audit_assets(shifted_bundle, platform="macos")
    assert shifted_report["exitCode"] == 1, shifted_report
    assert shifted_report["checks"][0]["metric"] < 0.72

    # Zero-scale opaque accent must be skipped, and final plain opaque unnamed Plate group is a background plate.
    zero_scale = tmp_path / "ZeroScale.icon"
    _save_rect_png(zero_scale / "Assets" / "fg.png", (112, 112, 912, 912))
    Image.new("RGBA", (1024, 1024), (255, 0, 0, 255)).save(zero_scale / "Assets" / "zero.png", "PNG")
    Image.new("RGBA", (1024, 1024), (10, 20, 30, 255)).save(zero_scale / "Assets" / "plate.png", "PNG")
    (zero_scale / "icon.json").write_text(
        json.dumps({
            "groups": [
                {"name": "Accent", "layers": [{"image-name": "zero.png", "position": {"scale": 0}}]},
                {"name": "Subject", "layers": [{"image-name": "fg.png"}]},
                {"name": "Plate", "layers": [{"image-name": "plate.png"}]},
            ]
        }),
        encoding="utf-8",
    )
    zs_report = asset_gate.audit_assets(zero_scale, platform="macos")
    assert zs_report["exitCode"] == 0, zs_report
    assert 0.77 <= zs_report["checks"][0]["metric"] <= 0.79, zs_report


def test_common_placeholder_and_theme_color_kt() -> None:
    assert common.has_placeholder_copy("ms-appx:///Assets/ControlImages/Placeholder.png") is False
    assert common.has_placeholder_copy("images/placeholder.svg") is False
    assert common.has_placeholder_copy("el.getAttribute('placeholder') || el.placeholder") is False
    assert common.has_placeholder_copy("placeholder text") is True
    assert common.has_placeholder_copy("TODO: placeholder") is True
    assert common.find_placeholders('let p = "TODO: placeholder"\n') == [(1, '"TODO: placeholder"')]
    assert common.find_placeholders('var img = "ms-appx:///Assets/ControlImages/Placeholder.png"\n') == []

    assert common.is_token_definition_file(Path("core/theme/Color.kt"), "val Red = Color(0xFFFF0000)") is True
    assert common.is_token_definition_file(Path("core/theme/Colors.kt"), "val Red = Color(0xFFFF0000)") is True
    assert common.is_token_definition_file(Path("core/theme/Type.kt"), "val Typo = Typography()") is True
    assert common.is_token_definition_file(Path("core/ui/Color.kt"), "val Red = Color(0xFFFF0000)") is False

    # Production-path web_ast check matching WebLiveAdapter.swift:358-360 nameFor JS
    name_for_js = (
        "function nameFor(el) {\n"
        "  return (el.getAttribute('aria-label') || el.getAttribute('alt') || "
        "el.getAttribute('placeholder') || el.getAttribute('title') || '').slice(0, 120);\n"
        "}\n"
    )
    assert not any(f.rule_id == "OPT-003" for f in web_ast.analyze_ts_html(Path("probe.js"), name_for_js))
    # Negative controls: setAttribute('placeholder', <value>) second arg MUST still be flagged!
    set_lorem = "el.setAttribute('placeholder', 'Lorem ipsum');\n"
    assert len([f for f in web_ast.analyze_ts_html(Path("bad1.js"), set_lorem) if f.rule_id == "OPT-003"]) == 1
    set_ph = "el.setAttribute('placeholder', 'Placeholder');\n"
    assert len([f for f in web_ast.analyze_ts_html(Path("bad2.js"), set_ph) if f.rule_id == "OPT-003"]) == 1


def test_xaml_separator_scopes_nested_scroll_and_placeholder_uri() -> None:
    xaml = (
        '<Page xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">'
        "<StackPanel>"
        "<MenuBar><MenuBarItem><MenuFlyoutSeparator/></MenuBarItem></MenuBar>"
        "<Button><Button.Flyout><MenuFlyout><MenuFlyoutSeparator/></MenuFlyout></Button.Flyout></Button>"
        "<CommandBar><CommandBar.PrimaryCommands><AppBarSeparator/></CommandBar.PrimaryCommands></CommandBar>"
        "<StackPanel><MenuFlyoutSeparator/></StackPanel>"
        "<ScrollViewer><ListView/></ScrollViewer>"
        '<Image Source="ms-appx:///Assets/ControlImages/Placeholder.png"/>'
        "</StackPanel></Page>"
    )
    findings = xaml_ast.analyze_xaml(Path("Test.xaml"), xaml)
    assert len([f for f in findings if f.rule_id == "TOK-003"]) == 1
    assert len([f for f in findings if f.rule_id == "windows.layout.nested-scroll"]) == 1
    assert not any(f.rule_id == "OPT-003" for f in findings)

    waived = (
        '<Page xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">'
        "<ScrollViewer><!-- faber-allow: nested-scroll --><ListView/></ScrollViewer>"
        "</Page>"
    )
    assert not any(f.rule_id == "windows.layout.nested-scroll" for f in xaml_ast.analyze_xaml(Path("Ok.xaml"), waived))


def test_csharp_exempts_non_text_item_keydown_only() -> None:
    item_cs = (
        "class Page {\n"
        "  void Prep(ItemsRepeaterElementPreparedEventArgs args) {\n"
        "    args.Element.KeyDown += Item_KeyDown;\n"
        "  }\n"
        "}\n"
    )
    assert not [f for f in csharp_ast.analyze_csharp(Path("Page.xaml.cs"), item_cs) if f.rule_id == "STA-001"]

    text_cs = (
        "class Page {\n"
        "  void Wire() {\n"
        "    searchBox.KeyDown += Search_KeyDown;\n"
        "  }\n"
        "}\n"
    )
    assert len([f for f in csharp_ast.analyze_csharp(Path("Search.xaml.cs"), text_cs) if f.rule_id == "STA-001"]) == 1


def test_swift_navstack_frame_rgb_split_divider_and_localized_comment() -> None:
    swift_ok = """
import SwiftUI
struct CompleteView: View {
    var body: some View {
        NavigationStack {
            VStack { Text("Done") }
                #if os(macOS)
                .frame(minWidth: 300, minHeight: 300)
                #endif
        }
    }
}
struct HostView: View {
    @State var show = false
    var body: some View {
        HStack(spacing: 0) {
            Text("Left")
            Divider().ignoresSafeArea()
            Text("Right")
        }
        .sheet(isPresented: $show) {
            CompleteView()
        }
    }
}
struct ModelInit {
    let title = String(localized: "New Donut", comment: "New donut-placeholder name.")
}
"""
    f_ok = swift_ast.analyze_swift(Path("Ok.swift"), swift_ok, platform="macos")
    assert not any(f.rule_id == "SWIFT-SHEET-FRAME" for f in f_ok)
    assert not any(f.rule_id == "TOK-003" for f in f_ok)
    assert not any(f.rule_id == "OPT-003" for f in f_ok)

    swift_bad = """
import SwiftUI
struct UnsizedForm: View {
    var body: some View {
        Form { Text("Hi") }.frame(maxWidth: 500)
    }
}
struct BadView: View {
    @State var show = false
    var body: some View {
        VStack {
            Text("Bad")
                .foregroundStyle(Color(red: 0.62, green: 0.62, blue: 0.62))
            Divider()
        }
        .sheet(isPresented: $show) {
            NavigationStack { UnsizedForm() }
        }
    }
}
"""
    f_bad = swift_ast.analyze_swift(Path("Bad.swift"), swift_bad, platform="macos")
    assert any(f.rule_id == "SWIFT-SHEET-FRAME" for f in f_bad)
    assert any(f.rule_id == "TOK-002" and "contrast vs light=" in f.message for f in f_bad)
    assert any(f.rule_id == "TOK-003" for f in f_bad)

    # Sibling unsized ScrollView after a framed NavigationStack inside .sheet MUST still trigger SWIFT-SHEET-FRAME.
    swift_sib = """
import SwiftUI
struct SibView: View {
    @State var show = false
    var body: some View {
        Text("Host").sheet(isPresented: $show) {
            NavigationStack { Text("Top").frame(minWidth: 300, minHeight: 300) }
            ScrollView { Text("Sibling") }
        }
    }
}
"""
    assert any(f.rule_id == "SWIFT-SHEET-FRAME" for f in swift_ast.analyze_swift(Path("Sib.swift"), swift_sib, platform="macos"))


def test_kotlin_font_sp_transparent_preview_dialog_and_webview() -> None:
    kt_src = """
@Composable
fun SettingsDialog(onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = {
            Text("Title", fontSize = 12.sp)
            AndroidView(factory = { android.webkit.WebView(it) })
            AndroidView(factory = { MapView(it) })
        },
        text = {
            Column {
                HorizontalDivider()
                val scrim = android.graphics.Color.TRANSPARENT
            }
        },
        confirmButton = {},
    )
}

@Preview
@Composable
private fun SettingsPreview() {
    Text("Lorem ipsum")
}
"""
    findings = kotlin_ast.analyze_kotlin(Path("SettingsDialog.kt"), kt_src)
    assert any(f.rule_id == "TOK-001" and "12.sp" in f.snippet for f in findings)
    assert not any(f.rule_id == "TOK-002" for f in findings)
    assert not any(f.rule_id == "TOK-003" for f in findings)
    assert not any(f.rule_id == "OPT-003" for f in findings)
    assert len([f for f in findings if f.rule_id == "android.shell.native"]) == 1

    waived_kt = """
@Composable
fun HelpPane() {
    // faber-allow: sidecar-webview
    AndroidView(factory = { android.webkit.WebView(it) })
}
"""
    assert not any(f.rule_id == "android.shell.native" for f in kotlin_ast.analyze_kotlin(Path("Help.kt"), waived_kt))


def test_rust_gtk_css_font_size_dark_pair_and_invalid_alpha() -> None:
    css = """
:root { --osd-bg: rgba(240, 240, 240, 0.75); }
@media (prefers-color-scheme: dark) {
  :root { --osd-bg: rgba(0, 0, 0, 0.65); --dark-only: rgba(12, 12, 12, 0.5); }
}
.bad-font { font-size: 11px; }
.ok-font { font-size: var(--body-size); }
.ok-rel { font-size: 1.2rem; }
.bad-alpha { box-shadow: 0 0 10px rgba(0, 0, 0, 200); }
.bad-fg { color: #9e9e9e; }
"""
    strict_f = rust_ast.analyze_gtk_css(Path("style.css"), css, token_mode="strict")
    univ_f = rust_ast.analyze_gtk_css(Path("style.css"), css, token_mode="universal")

    assert len([f for f in strict_f if f.rule_id == "linux.layout.tokens"]) == 1
    assert len([f for f in univ_f if f.rule_id == "linux.layout.tokens"]) == 1
    assert any("--osd-bg" not in f.snippet and "rgba(240, 240, 240, 0.75)" in f.snippet for f in strict_f)
    assert not any("rgba(240, 240, 240, 0.75)" in f.snippet for f in univ_f)
    assert not any("rgba(0, 0, 0, 0.65)" in f.snippet for f in univ_f)
    assert any("rgba(12, 12, 12, 0.5)" in f.snippet for f in univ_f)
    assert any("invalid alpha" in f.message.lower() and f.severity == "error" for f in univ_f)

    # Dark-paired custom properties must NEVER suppress reserved fake traffic-light chrome colors.
    chrome_css = """
:root { --dot-close: #ff5f56; --dot-min: #ffbd2e; --dot-max: #27c93f; }
@media (prefers-color-scheme: dark) {
  :root { --dot-close: #ff5f56; --dot-min: #ffbd2e; --dot-max: #27c93f; }
}
"""
    chrome_univ = rust_ast.analyze_gtk_css(Path("chrome.css"), chrome_css, token_mode="universal")
    assert len([f for f in chrome_univ if f.rule_id == "linux.chrome.no-fake-traffic-lights" and f.severity == "error"]) == 6


def test_audit_token_mode_auto_strict_universal(tmp_path: Path) -> None:
    app_dir = tmp_path / "ext"
    app_dir.mkdir()
    (app_dir / "Home.xaml").write_text(
        '<Page xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">'
        '<StackPanel Margin="12">'
        '<TextBlock Text="Hi" FontSize="11" Foreground="#9E9E9E" />'
        "</StackPanel></Page>",
        encoding="utf-8",
    )

    auto_univ = audit.run_unified_audit(target_path=app_dir, platform="windows", static=True, strict=True, token_mode="auto")
    assert auto_univ["tokenMode"] == "universal"
    assert auto_univ["exitCode"] == 1  # warning fails --strict for FontSize / low-contrast Foreground
    sevs = {(f["ruleId"], f["snippet"]): f["severity"] for f in auto_univ["findings"]}
    assert sevs[("windows.layout.tokens", '<StackPanel Margin="12"/>')] == "info"
    assert sevs[("windows.layout.tokens", '<TextBlock FontSize="11"/>')] == "warning"
    assert sevs[("windows.color.semantic", '<TextBlock Foreground="#9E9E9E"/>')] == "warning"

    # Non-strict universal spacing-only file exits 0 even under --strict
    spacing_only = tmp_path / "spacing"
    spacing_only.mkdir()
    (spacing_only / "Box.xaml").write_text(
        '<Page xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">'
        '<StackPanel Margin="12" /></Page>',
        encoding="utf-8",
    )
    sp_univ = audit.run_unified_audit(target_path=spacing_only, platform="windows", static=True, strict=True, token_mode="auto")
    assert sp_univ["exitCode"] == 0
    assert sp_univ["findings"][0]["severity"] == "info"

    # Adding Generated/DSTokens.xaml flips auto -> strict
    gen = spacing_only / "Generated"
    gen.mkdir()
    (gen / "DSTokens.xaml").write_text("<ResourceDictionary/>", encoding="utf-8")
    sp_auto_strict = audit.run_unified_audit(target_path=spacing_only, platform="windows", static=True, strict=True, token_mode="auto")
    assert sp_auto_strict["tokenMode"] == "strict"
    assert sp_auto_strict["exitCode"] == 1
    assert sp_auto_strict["findings"][0]["severity"] == "error"

    # Default legacy token_mode stays strict
    sp_legacy = audit.run_unified_audit(target_path=app_dir, platform="windows", static=True, strict=True)
    assert sp_legacy["tokenMode"] == "strict"
    assert sp_legacy["findings"] and all(f["severity"] == "error" for f in sp_legacy["findings"])

    # Web spacing downgrades to info, while Web :focus border-color mutation stays error in universal mode.
    web_dir = tmp_path / "web"
    web_dir.mkdir()
    (web_dir / "style.css").write_text(
        ".card { padding: 12px; }\ninput:focus { border-color: var(--accent-primary); }\n",
        encoding="utf-8",
    )
    web_res = audit.run_unified_audit(target_path=web_dir, platform="web", static=True, strict=True, token_mode="auto")
    assert web_res["tokenMode"] == "universal"
    assert web_res["exitCode"] == 1
    web_sevs = {(f["ruleId"], f["severity"]) for f in web_res["findings"]}
    assert ("web.layout.tokens", "info") in web_sevs
    assert ("web.color.semantic", "error") in web_sevs

    # Android low-contrast Color(0xFF9E9E9E) assigned to color= stays warning (fails --strict) in universal mode.
    kt_dir = tmp_path / "kt"
    kt_dir.mkdir()
    (kt_dir / "Row.kt").write_text(
        'Text(text = "Hi", color = Color(0xFF9E9E9E))\n',
        encoding="utf-8",
    )
    kt_res = audit.run_unified_audit(target_path=kt_dir, platform="android", static=True, strict=True, token_mode="auto")
    assert kt_res["tokenMode"] == "universal"
    assert kt_res["exitCode"] == 1
    assert any(f["ruleId"] == "android.color.semantic" and f["severity"] == "warning" for f in kt_res["findings"])

    # EV-12 low-contrast Swift foregroundStyle hex stays warning (exitCode 1), while sibling background stays info.
    ev12 = Path(__file__).resolve().parents[1] / "testdata/evasion/EV-12"
    ev12_res = audit.run_unified_audit(target_path=ev12, platform="macos", static=True, strict=True, token_mode="auto")
    assert ev12_res["tokenMode"] == "universal"
    assert ev12_res["exitCode"] == 1
    assert any(f["ruleId"] == "macos.color.semantic" and f["severity"] == "warning" for f in ev12_res["findings"])

    bg_dir = tmp_path / "swift_bg"
    bg_dir.mkdir()
    (bg_dir / "Card.swift").write_text(
        'import SwiftUI\nstruct Card: View { var body: some View { Text("Hi").foregroundStyle(.primary).background(Color(hex: "#007AFF")) } }\n',
        encoding="utf-8",
    )
    bg_res = audit.run_unified_audit(target_path=bg_dir, platform="macos", static=True, strict=True, token_mode="auto")
    assert bg_res["tokenMode"] == "universal"
    assert bg_res["exitCode"] == 0
    assert any(f["ruleId"] == "macos.color.semantic" and f["severity"] == "info" for f in bg_res["findings"])

    # Swift RGB .background(Color(red:...)) downgrades to info while .foregroundStyle(Color(red:...)) stays warning.
    rgb_dir = tmp_path / "swift_rgb_bg"
    rgb_dir.mkdir()
    (rgb_dir / "Pill.swift").write_text(
        'import SwiftUI\nstruct Pill: View { var body: some View { Text("Hi").background(Color(red: 0.96, green: 0.24, blue: 0.24), in: Capsule()) } }\n',
        encoding="utf-8",
    )
    rgb_bg_res = audit.run_unified_audit(target_path=rgb_dir, platform="macos", static=True, strict=True, token_mode="auto")
    assert rgb_bg_res["exitCode"] == 0
    assert any(f["ruleId"] == "macos.color.semantic" and f["severity"] == "info" for f in rgb_bg_res["findings"])
