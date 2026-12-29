"""Positive and negative regression tests for Claviger #3548 false-positive fixes."""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest
from PIL import Image

from conformance.analyzers.arkts_ast import analyze_arkts
from conformance.analyzers.swift_ast import analyze_swift
from conformance.analyzers.web_ast import analyze_css
from conformance.asset_gate import audit_assets


def test_hex_non_color_fourcc_and_hash_constants_while_keeping_colors_flagged(tmp_path: Path) -> None:
    swift_src = """
import Foundation
import SwiftUI

struct HotKeyDesc {
    static let defaultSignature: UInt32 = 0x434C5651
    static let eventSig = FourCharCode(
        0x41424344
    )
    let primary = 0xFF007AFF
    let badDirect = Color(0xFF007AFF)
    let badProp: UInt32 = 0xFF007AFF
    let bg: UInt32 = 0xFF007AFF
    let tintColor: UInt32 = 0xFF007AFF
}
"""
    swift_tok2 = [f for f in analyze_swift(tmp_path / "HotKey.swift", swift_src, platform="macos") if f.rule_id == "TOK-002"]
    # defaultSignature and FourCharCode(...) arg pass; next-line primary, Color(...), badProp: UInt32, bg: UInt32, and tintColor fail.
    assert [f.snippet for f in swift_tok2] == ["0xFF007AFF"] * 5
    assert [f.line for f in swift_tok2] == [10, 11, 12, 13, 14]

    arkts_src = """
@Component
struct TotpHelper {
  build() {
    let h0 = 0x67452301;
    let h1 = 0xefcdab89;
    let h2 = 0x98badcfe;
    let h3 = 0x10325476;
    let h4 = 0xc3d2e1f0;
    let k0 = 0x5a827999;
    let k1 = 0x6ed9eba1;
    let k2 = 0x8f1bbcdc;
    let k3 = 0xca62c1d6;
    let badColor = 0xFF007AFF;
    let badTintColor: Int32 = 0xFF336699;
  }
}
"""
    arkts_tok2 = [f for f in analyze_arkts(tmp_path / "Totp.ets", arkts_src) if f.rule_id == "TOK-002"]
    assert [f.snippet for f in arkts_tok2] == ["0xFF007AFF", "0xFF336699"]


def test_swift_menu_divider_exempt_while_layout_divider_flagged(tmp_path: Path) -> None:
    src = """
import SwiftUI

@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup {
            VStack {
                Text("Top")
                Divider()
                Menu("More") {
                    Button("One") {}
                    Divider()
                    Button("Two") {}
                }
                Text("Ctx").contextMenu {
                    Button("Copy") {}
                    Divider()
                    Button("Paste") {}
                }
            }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Divider()
                Button("Import") {}
            }
            CommandMenu("Vault") {
                Button("Lock") {}
                Divider()
                Button("Sign Out") {}
            }
        }
        MenuBarExtra("Demo", systemImage: "key.fill") {
            Button("Open") {}
            Divider()
            Button("Quit") {}
        }
    }
}
"""
    tok3 = [f for f in analyze_swift(tmp_path / "DemoApp.swift", src, platform="macos") if f.rule_id == "TOK-003"]
    assert len(tok3) == 1
    assert tok3[0].line == 10


def test_floating_nonactivating_nspanel_exempt_while_nswindow_and_titled_panel_flagged(tmp_path: Path) -> None:
    good_hud = """
import AppKit
import SwiftUI

@MainActor
final class HUDController {
    private var panel: NSPanel?

    private func ensurePanel() -> NSPanel {
        if let existing = panel { return existing }
        let created = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel = created
        return created
    }

    private func ensureHostingView(in hudPanel: NSPanel) -> NSHostingView<Text> {
        let hosting = NSHostingView(rootView: Text("Copied"))
        hudPanel.contentView = hosting
        return hosting
    }
}
"""
    assert [f for f in analyze_swift(tmp_path / "HUD.swift", good_hud, platform="macos") if f.rule_id == "SDK-001"] == []

    good_sub = """
import AppKit
import SwiftUI

private final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class QuickController {
    private var panel: FloatingPanel?

    func setMode(_ nonActivating: Bool) {
        guard let panel else { return }
        if nonActivating {
            panel.styleMask.insert(.nonactivatingPanel)
        }
    }

    func ensurePanel() -> FloatingPanel {
        let created = FloatingPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: Text("Quick"))
        created.contentView = hosting
        panel = created
        return created
    }
}
"""
    assert [f for f in analyze_swift(tmp_path / "Quick.swift", good_sub, platform="macos") if f.rule_id == "SDK-001"] == []

    bad_window = """
import AppKit
import SwiftUI

final class MainHost {
    func show() {
        let win = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: Text("Bad"))
        win.contentView = hosting
    }
}
"""
    bad_sdk = [f for f in analyze_swift(tmp_path / "BadWin.swift", bad_window, platform="macos") if f.rule_id == "SDK-001"]
    assert len(bad_sdk) >= 2

    # Unrelated styleMask.insert(.nonactivatingPanel) in another type and .titled insert on subclass var must NOT exempt BadPanel.
    bad_titled_insert = """
import AppKit
import SwiftUI

private final class BadPanel: NSPanel {}

final class UnrelatedOverlay {
    private var panel: BadPanel?
    func arm() { panel?.styleMask.insert(.nonactivatingPanel) }
}

final class TitledHost {
    private var panel: BadPanel?
    func show() {
        let created = BadPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        created.styleMask.insert(.titled)
        let hosting = NSHostingView(rootView: Text("Titled"))
        created.contentView = hosting
        panel = created
    }
}
"""
    assert any(
        f.rule_id == "SDK-001" and "NSHostingView(" in f.message
        for f in analyze_swift(tmp_path / "BadTitledInsert.swift", bad_titled_insert, platform="macos")
    )

    # Cross-method `let created` from another method must NOT make an ordinary titled panel exempt.
    bad_cross_method = """
import AppKit
import SwiftUI

final class CrossMethodController {
    private var panel: NSPanel?

    private func unusedHUD() {
        let created = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        created.orderOut(nil)
    }

    private func makeOrdinary() -> NSPanel {
        let created = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel = created
        return created
    }

    private func attachView() {
        let hosting = NSHostingView(rootView: Text("Ordinary"))
        panel?.contentView = hosting
    }
}
"""
    assert any(
        f.rule_id == "SDK-001" and "NSHostingView(" in f.message
        for f in analyze_swift(tmp_path / "BadCrossMethod.swift", bad_cross_method, platform="macos")
    )

    # Non-private helper `func attach(to target: NSPanel)` can receive arbitrary titled panels and must FAIL.
    bad_public_helper = """
import AppKit
import SwiftUI

final class PublicHelperController {
    private var panel: NSPanel?

    private func ensurePanel() -> NSPanel {
        let created = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel = created
        return created
    }

    func attach(to target: NSPanel) -> NSHostingView<Text> {
        let hosting = NSHostingView(rootView: Text("Exposed"))
        target.contentView = hosting
        return hosting
    }
}
"""
    assert any(
        f.rule_id == "SDK-001" and "NSHostingView(" in f.message
        for f in analyze_swift(tmp_path / "BadPublicHelper.swift", bad_public_helper, platform="macos")
    )


def test_css_theme_root_custom_props_allowed_while_visual_props_and_descendants_flagged(tmp_path: Path) -> None:
    css = """
:root[data-theme="dark"] {
  --bg: #0f141d;
  --fg: #edf2fa;
}
[data-theme="light"] {
  --bg: #ffffff;
}
[data-color-scheme="dark"] {
  --surface: #111111;
}
[data-appearance="dark"] {
  --border: #222222;
}
:host {
  --host-bg: #333333;
}
html[data-theme="dark"] {
  --html-bg: #444444;
}
[data-theme="dark"] .card {
  --nested: #555555;
}
[data-theme="dark"] {
  color: #ff0000;
}
.btn {
  color: #ff0000;
}
"""
    tok2 = [f for f in analyze_css(tmp_path / "app.css", css) if f.rule_id == "TOK-002"]
    assert [f.snippet for f in tok2] == ["--nested: #555555", "color: #ff0000", "color: #ff0000"]


@pytest.mark.skipif(sys.platform != "darwin", reason="macOS AppKit NSImage SVG rasterizer")
def test_asset_gate_rasterizes_icon_svg_and_flags_bad_ink(tmp_path: Path) -> None:
    good_bundle = tmp_path / "Good.icon"
    (good_bundle / "Assets").mkdir(parents=True)
    (good_bundle / "Assets" / "glyph.svg").write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">'
        '<circle cx="512" cy="512" r="390" fill="#FFFFFF"/>'
        "</svg>\n",
        encoding="utf-8",
    )
    (good_bundle / "icon.json").write_text(
        json.dumps({"groups": [{"name": "fg", "layers": [{"image-name": "glyph.svg", "name": "glyph"}]}]}),
        encoding="utf-8",
    )
    good_res = audit_assets(good_bundle, platform="macos")
    good_ink = [c for c in good_res["checks"] if c["id"] == "APPLE-DOCK-INK"]
    assert len(good_ink) == 1
    assert good_ink[0]["status"] == "PASS"
    assert 0.72 <= good_ink[0]["metric"] <= 0.86

    bad_bundle = tmp_path / "Bad.icon"
    (bad_bundle / "Assets").mkdir(parents=True)
    (bad_bundle / "Assets" / "tiny.svg").write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">'
        '<circle cx="512" cy="512" r="150" fill="#FFFFFF"/>'
        "</svg>\n",
        encoding="utf-8",
    )
    (bad_bundle / "icon.json").write_text(
        json.dumps({"groups": [{"name": "fg", "layers": [{"image-name": "tiny.svg", "name": "tiny"}]}]}),
        encoding="utf-8",
    )
    bad_res = audit_assets(bad_bundle, platform="macos")
    bad_ink = [c for c in bad_res["checks"] if c["id"] == "APPLE-DOCK-INK"]
    assert len(bad_ink) == 1
    assert bad_ink[0]["status"] == "FAIL"
    assert bad_ink[0]["metric"] < 0.72


def test_asset_gate_harmony_sibling_fallback_vs_missing_layered(tmp_path: Path) -> None:
    # Sibling AppScope fallback passes when entry media has a valid layered_image.json
    proj = tmp_path / "ok_proj"
    entry = proj / "entry" / "src" / "main" / "resources" / "base" / "media"
    appscope = proj / "AppScope" / "resources" / "base" / "media"
    entry.mkdir(parents=True)
    appscope.mkdir(parents=True)
    Image.new("RGBA", (64, 64), (255, 255, 255, 255)).save(entry / "foreground.png")
    Image.new("RGBA", (64, 64), (10, 20, 30, 255)).save(entry / "background.png")
    (entry / "layered_image.json").write_text(
        json.dumps({"layered-image": {"foreground": "$media:foreground", "background": "$media:background"}}),
        encoding="utf-8",
    )
    Image.new("RGBA", (64, 64), (20, 30, 40, 255)).save(appscope / "app_icon.png")

    ok_res = audit_assets(proj, platform="harmonyos")
    assert ok_res["status"] == "PASS"
    assert len(ok_res["checks"]) == 1

    # Separate feature module without layered_image.json MUST still fail HARMONY-LAYERED.
    feature_pay = proj / "feature_pay" / "src" / "main" / "resources" / "base" / "media"
    feature_pay.mkdir(parents=True)
    Image.new("RGBA", (64, 64), (20, 30, 40, 255)).save(feature_pay / "app_icon.png")
    pay_res = audit_assets(proj, platform="harmonyos")
    assert pay_res["status"] == "FAIL"
    assert any(c["status"] == "FAIL" and c["id"] == "HARMONY-LAYERED" and "feature_pay" in c["path"] for c in pay_res["checks"])

    # Missing layered_image.json everywhere still fails HARMONY-LAYERED
    bad_proj = tmp_path / "bad_proj"
    bad_appscope = bad_proj / "AppScope" / "resources" / "base" / "media"
    bad_appscope.mkdir(parents=True)
    Image.new("RGBA", (64, 64), (20, 30, 40, 255)).save(bad_appscope / "app_icon.png")

    bad_res = audit_assets(bad_proj, platform="harmonyos")
    assert bad_res["status"] == "FAIL"
    assert bad_res["checks"][0]["id"] == "HARMONY-LAYERED"
