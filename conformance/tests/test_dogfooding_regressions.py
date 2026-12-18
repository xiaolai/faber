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

from conformance.analyzers import analyze_arkts, analyze_kotlin, analyze_swift, analyze_ts_html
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

    # SVG foreground layer inside .icon bundle must return structured FAIL (not crash Pillow)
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
    assert "raster" in svg_report["checks"][0]["detail"].lower()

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

