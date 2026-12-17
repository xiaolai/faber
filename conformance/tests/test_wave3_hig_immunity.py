"""Wave 3 Track 3B: asset gate, HIG brief, scar flywheel, citation brake, radar."""

from __future__ import annotations

import json
from pathlib import Path

from PIL import Image, ImageDraw

from conformance import asset_gate, harvest, hig_brief, hig_flywheel, radar, stale_citation

REPO = Path(__file__).resolve().parents[2]
SHA_A = "a" * 64
SHA_B = "b" * 64


def _square(size: int, box: tuple[int, int, int, int], color: tuple[int, int, int, int]) -> Image.Image:
    image = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    ImageDraw.Draw(image).rectangle(box, fill=color)
    return image


def _save(path: Path, image: Image.Image) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, "PNG")


def _good_tree(root: Path) -> None:
    ink = (16, 16, 111, 111)
    black = (0, 0, 0, 255)
    _save(root / "macos" / "dock.png", _square(128, ink, black))
    _save(root / "macos" / "tray.png", _square(128, ink, black))
    _save(root / "ios" / "AppIcon.png", _square(128, ink, black))
    asset_gate.write_ico(root / "windows" / "tray-unplated.ico", _square(32, (8, 8, 23, 23), black))
    _save(root / "android" / "ic_launcher_foreground.png", _square(128, (40, 40, 87, 87), black))
    _save(root / "harmony" / "foreground.png", _square(64, (16, 16, 47, 47), black))
    _save(root / "harmony" / "background.png", _square(64, (0, 0, 63, 63), (20, 40, 80, 255)))
    svg = root / "linux" / "hicolor" / "scalable" / "apps" / "app.svg"
    svg.parent.mkdir(parents=True, exist_ok=True)
    svg.write_text(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128"><path d="M40 40h48v48H40z"/></svg>',
        encoding="utf-8",
    )
    favicon = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
    ImageDraw.Draw(favicon).rectangle((3, 3, 12, 12), fill=black)
    _save(root / "web" / "favicon.png", favicon)


def _ids(report: dict, status: str | None = None) -> list[str]:
    return [item["id"] for item in report["checks"] if status is None or item["status"] == status]


def test_good_assets_pass_all_seven_platforms(tmp_path: Path) -> None:
    _good_tree(tmp_path)
    report = asset_gate.audit_assets(tmp_path)
    assert report["status"] == "PASS"
    assert report["exitCode"] == 0
    assert report["failureCount"] == 0
    passed = set(_ids(report, "PASS"))
    assert {
        "APPLE-DOCK-INK", "APPLE-TRAY-TEMPLATE", "APPLE-TRAY-18PT", "IOS-ICON-INK",
        "WIN-ICON-UNPLATED", "ANDROID-ADAPTIVE-66", "HARMONY-LAYERED",
        "LINUX-HICOLOR-SVG", "WEB-FAVICON-INK",
    } <= passed


def test_known_bad_assets_fail_closed(tmp_path: Path) -> None:
    _save(tmp_path / "macos" / "dock.png", _square(128, (4, 4, 123, 123), (0, 0, 0, 255)))
    _save(tmp_path / "macos" / "tiny-tray.png", _square(128, (50, 50, 77, 77), (0, 0, 0, 255)))
    hairline = Image.new("RGBA", (128, 128), (0, 0, 0, 0))
    ImageDraw.Draw(hairline).line((64, 16, 64, 111), fill=(0, 0, 0, 255), width=1)
    _save(tmp_path / "macos" / "tray-hairline.png", hairline)
    _save(tmp_path / "macos" / "tray-color.png", _square(128, (16, 16, 111, 111), (200, 10, 10, 255)))
    asset_gate.write_ico(tmp_path / "windows" / "plated.ico", Image.new("RGBA", (32, 32), (10, 20, 200, 255)))
    _save(tmp_path / "android" / "ic_launcher_foreground.png", _square(128, (0, 0, 127, 127), (0, 0, 0, 255)))
    _save(tmp_path / "harmony" / "foreground.png", _square(32, (8, 8, 24, 24), (0, 0, 0, 255)))
    plated = tmp_path / "linux" / "hicolor" / "scalable" / "apps" / "plated.svg"
    plated.parent.mkdir(parents=True, exist_ok=True)
    plated.write_text('<svg viewBox="0 0 128 128"><rect width="128" height="128" rx="28" fill="#111"/></svg>', encoding="utf-8")
    _save(tmp_path / "web" / "favicon.png", _square(16, (7, 7, 8, 8), (0, 0, 0, 255)))

    report = asset_gate.audit_assets(tmp_path)
    assert report["exitCode"] == 1
    failed = set(_ids(report, "FAIL"))
    assert "APPLE-DOCK-INK" in failed
    assert "APPLE-TRAY-TEMPLATE" in failed
    assert "APPLE-TRAY-18PT" in failed
    assert "WIN-ICON-UNPLATED" in failed
    assert "ANDROID-ADAPTIVE-66" in failed
    assert "HARMONY-LAYERED" in failed
    assert "LINUX-HICOLOR-SVG" in failed
    assert "WEB-FAVICON-INK" in failed


def test_asset_cli_exit_codes(tmp_path: Path, capsys) -> None:
    _save(tmp_path / "macos" / "dock.png", _square(128, (16, 16, 111, 111), (0, 0, 0, 255)))
    assert asset_gate.main(["--path", str(tmp_path), "--platform", "macos", "--json"]) == 0
    payload = json.loads(capsys.readouterr().out)
    assert payload["status"] == "PASS"
    assert asset_gate.main(["--path", str(tmp_path), "--platform", "nope"]) == 2


def test_brief_stays_within_forty_lines() -> None:
    for platform, surfaces in (
        ("macos", ["tray-icon", "dock-icon"]),
        ("windows", ["tray-icon"]),
        ("android", ["dock-icon"]),
        ("harmony", ["dock-icon"]),
        ("linux", ["dock-icon"]),
        ("web", ["dock-icon", "window-shell"]),
        ("ios", ["dock-icon"]),
    ):
        card = hig_brief.render_brief(platform, surfaces, stacks=REPO / "stacks")
        assert card["lineCount"] <= 40
        assert card["lineCount"] == len(card["text"].splitlines())
        assert card["text"].startswith("Faber HIG")
        assert "Verify: faber audit --assets" in card["text"]
    macos = hig_brief.render_brief("macos", ["tray-icon"], stacks=REPO / "stacks")
    assert "sdkVersion=26.0" in macos["sdk"]
    assert "72-86%" in macos["text"]
    assert hig_brief.main(["--platform", "macos", "--surface", "missing", "--json"]) == 2


def test_flywheel_promotes_measured_scar_and_brakes_stale_citation(tmp_path: Path) -> None:
    bad = tmp_path / "src-bad"
    good = tmp_path / "src-good"
    clean = tmp_path / "src-clean"
    _save(bad / "macos" / "dock.png", _square(128, (2, 2, 125, 125), (0, 0, 0, 255)))
    _save(good / "macos" / "dock.png", _square(128, (16, 16, 111, 111), (0, 0, 0, 255)))
    _save(clean / "macos" / "dock.png", _square(128, (16, 16, 111, 111), (0, 0, 0, 255)))
    inbox = tmp_path / "inbox"
    learned = hig_flywheel.learn(
        scar_id="dock-oversize", platform="macos", note="Dock ink is a full circle too big.",
        tier="assets", rule_id="APPLE-DOCK-INK", inbox=inbox,
        bad=str(bad), good=str(good), clean=str(clean),
        official_citation="apple-hig-app-icons", citation_sha256=SHA_A, observed_sha256=SHA_A,
        threshold="0.72..0.86", since="26.0", native_fix="Shrink the glyph onto the keyline.",
        golden_snippet="full-bleed foreground, opaque background group",
    )
    assert learned["status"] == "candidate"
    rules = tmp_path / "guidelines" / "macos" / "rules.yaml"
    promoted = hig_flywheel.promote("dock-oversize", inbox=inbox, apply=True, rules_path=rules)
    assert promoted["status"] == "PROMOTED"
    assert promoted["promoted"] is True
    assert "APPLE-DOCK-INK" in rules.read_text(encoding="utf-8")
    assert promoted["mutatedPinnedRules"] is False

    stale = hig_flywheel.learn(
        scar_id="dock-stale", platform="macos", note="stale", tier="assets",
        rule_id="APPLE-DOCK-INK", inbox=inbox, bad=str(bad), good=str(good), clean=str(clean),
        official_citation="apple-hig-app-icons", citation_sha256=SHA_A, observed_sha256=SHA_B,
        threshold="0.72..0.86", since="26.0", native_fix="Shrink.", golden_snippet="foreground",
    )
    assert stale["ok"] is True
    refused = hig_flywheel.promote("dock-stale", inbox=inbox, apply=True, rules_path=tmp_path / "nope.yaml")
    assert refused["status"] == "STALE_CITATION"
    assert refused["promoted"] is False
    assert not (tmp_path / "nope.yaml").exists()


def test_static_flywheel_rejects_false_positive_and_holds_advisory(tmp_path: Path) -> None:
    inbox = tmp_path / "inbox"
    bad = tmp_path / "bad"
    good = tmp_path / "good"
    clean = tmp_path / "clean"
    bad.mkdir()
    good.mkdir()
    clean.mkdir()
    (bad / "Window.swift").write_text("let window = NSWindow()\n", encoding="utf-8")
    (good / "Window.swift").write_text("NavigationSplitView { Text(\"Hi\") }\n", encoding="utf-8")
    (clean / "Clean.swift").write_text("NavigationSplitView { Text(\"Hi\") }\n", encoding="utf-8")
    hig_flywheel.learn(
        scar_id="ns-window", platform="macos", note="Hand-rolled window.", tier="static",
        rule_id="APPLE-NO-NSWINDOW", inbox=inbox, bad=str(bad), good=str(good), clean=str(clean),
        official_citation="apple-hig-windows", citation_sha256=SHA_A, threshold="forbid",
        since="26.0", native_fix="Use the SwiftUI scene.", golden_snippet="WindowGroup",
        detect="NSWindow",
    )
    rules = tmp_path / "rules.yaml"
    assert hig_flywheel.promote("ns-window", inbox=inbox, apply=True, rules_path=rules)["promoted"] is True

    (clean / "Oops.swift").write_text("NSWindow()\n", encoding="utf-8")
    hig_flywheel.learn(
        scar_id="ns-window-fp", platform="macos", note="fp", tier="static",
        rule_id="APPLE-NO-NSWINDOW", inbox=inbox, bad=str(bad), good=str(good), clean=str(clean),
        official_citation="apple-hig-windows", citation_sha256=SHA_A, threshold="forbid",
        since="26.0", native_fix="Use SwiftUI.", golden_snippet="WindowGroup", detect="NSWindow",
    )
    refused = hig_flywheel.promote("ns-window-fp", inbox=inbox, apply=True, rules_path=tmp_path / "fp.yaml")
    assert refused["status"] == "REJECTED"
    assert "false positive" in refused["detail"]

    held = hig_flywheel.learn(
        scar_id="prose", platform="macos", note="feels off", tier="assets", rule_id="ADVISORY-1",
        inbox=inbox, confidence="advisory",
    )
    assert held["ok"] is True
    advice = hig_flywheel.promote("prose", inbox=inbox)
    assert advice["status"] == "ADVISORY"
    assert advice["promoted"] is False
    assert advice["exitCode"] == 0


def test_stale_citation_brake_skips_failures_without_inventing_rules() -> None:
    ledger = {"wcag22-sc-2-5-8": {"content_sha256": SHA_A, "verified": True}}
    judged = stale_citation.evaluate(
        ledger,
        {"wcag22-sc-2-5-8": SHA_B},
        {"web.target.hit-area": "wcag22-sc-2-5-8", "web.other": "missing-citation"},
    )
    assert judged["staleRules"] == ["web.target.hit-area"]
    assert judged["atlasNote"] == "1 rule needs a look"
    assert "web.other" in judged["partialRules"]
    kept, skipped = stale_citation.brake_findings(
        [{"id": "web.target.hit-area", "status": "FAIL"}, {"id": "layout.clip", "status": "FAIL"}],
        judged["staleRules"],
    )
    assert [item["id"] for item in skipped] == ["web.target.hit-area"]
    assert [item["id"] for item in kept] == ["layout.clip"]
    assert stale_citation.sdk_bump_creates_rules(
        {"sdkVersion": "26.0", "rules": ["A"]},
        {"sdkVersion": "27.0", "rules": ["A", "B"]},
    )


def test_radar_is_report_only_and_honors_six_hour_due(tmp_path: Path) -> None:
    guidelines = tmp_path / "guidelines"
    web = guidelines / "web"
    web.mkdir(parents=True)
    (web / "rules.yaml").write_text(
        "schema_version: \"1.0\"\nplatform: web\nrules:\n"
        "  - id: web.target.hit-area\n    tier: runtime\n    official_citation: wcag22-sc-2-5-8\n",
        encoding="utf-8",
    )
    (guidelines / "citations.lock.json").write_text(json.dumps({
        "schemaVersion": "1.0",
        "citations": {"wcag22-sc-2-5-8": {"content_sha256": SHA_A, "verified": True}},
    }), encoding="utf-8")
    before = (web / "rules.yaml").read_bytes()
    state = tmp_path / "radar" / "state.json"
    moment = radar._now()
    first = radar.refresh(
        guidelines=guidelines, state_path=state, due=True, auto_promote_safe=True,
        observed={"wcag22-sc-2-5-8": SHA_B}, now=moment,
    )
    assert first["status"] == "OK"
    assert first["exitCode"] == 0
    assert first["atlasNote"] == "1 rule needs a look"
    assert first["alerts"][0]["kind"] == "STALE_CITATION"
    assert first["autoPromoted"] == []
    assert first["mutatedLockfiles"] == []
    assert first["mutatedRules"] == []
    assert first["cadence"]["startIntervalSeconds"] == 21600
    assert first["promotionPolicy"] == "report-only"
    assert (web / "rules.yaml").read_bytes() == before
    second = radar.refresh(guidelines=guidelines, state_path=state, due=True, now=moment)
    assert second["status"] == "NOT_DUE"
    forced = radar.refresh(guidelines=guidelines, state_path=state, due=True, force=True, now=moment)
    assert forced["status"] == "OK"


def test_radar_plist_cadence() -> None:
    text = (REPO / "packaging" / "com.lixiaolai.faber.radar.plist").read_text(encoding="utf-8")
    assert "<string>com.lixiaolai.faber.radar</string>" in text
    assert "<key>RunAtLoad</key>" in text
    assert "<true/>" in text
    assert "<integer>21600</integer>" in text
    assert "conformance/radar.py" in text
    assert "--auto-promote-safe" in text
    assert "--due" in text
    assert "<integer>3</integer>" in text and "<integer>15</integer>" in text
    assert "<key>Weekday</key>" in text


def test_windows_and_harmony_extractors(tmp_path: Path) -> None:
    matched = tmp_path / "Microsoft.WindowsAppSDK.json"
    matched.write_text(json.dumps(["1.6.0", "1.7.0", "1.8.0-preview"]), encoding="utf-8")
    clean = harvest.harvest_specs(win_paths=[matched], platform="windows")
    assert clean["status"] == "CLEAN"
    assert clean["coverage"] == ["windows"]
    assert clean["proposals"] == []
    assert clean["mutatedLockfiles"] == []
    assert clean["harvested"]["winmd"][0]["pinKey"] == "windows-app-sdk"

    drifted = tmp_path / "Microsoft.WindowsAppSDK.drift.json"
    drifted.write_text(json.dumps({"id": "Microsoft.WindowsAppSDK", "version": "1.8.0"}), encoding="utf-8")
    drift = harvest.harvest_specs(win_paths=[drifted], platform="windows")
    assert drift["status"] == "DRIFT"
    assert drift["proposals"][0]["field"] == "runtimePins.windows-app-sdk"
    assert drift["proposals"][0]["proposed"] == "1.8.0"

    winmd = tmp_path / "Windows.winmd"
    winmd.write_bytes(b"\0Microsoft.UI.Xaml.Controls.TitleBar\0")
    symbols = harvest.harvest_specs(win_paths=[winmd], platform="windows")
    assert symbols["status"] == "CLEAN"
    assert "Microsoft.UI.Xaml.Controls.TitleBar" in symbols["harvested"]["winmd"][0]["symbols"]

    empty = tmp_path / "empty.winmd"
    empty.write_bytes(b"\0\0not-a-type")
    assert harvest.harvest_specs(win_paths=[empty], platform="windows")["status"] == "UNKNOWN"

    harmony = tmp_path / "sdk-pkg.json"
    harmony.write_text(json.dumps({
        "apiVersion": 12, "version": "6.1.0", "interfaces": ["UIContext.setKeyboardAvoidMode"],
    }), encoding="utf-8")
    assert harvest.harvest_specs(harmony_paths=[harmony], platform="harmonyos")["status"] == "CLEAN"
    bumped = tmp_path / "sdk-pkg-13.json"
    bumped.write_text(json.dumps({"apiVersion": 13, "version": "6.2.0"}), encoding="utf-8")
    bumped_report = harvest.harvest_specs(harmony_paths=[bumped], platform="harmony")
    assert bumped_report["status"] == "DRIFT"
    assert bumped_report["proposals"][0]["proposed"] == "api-13"
    assert bumped_report["proposals"][0]["current"] == "api-12"

    dts = tmp_path / "ArkUI.d.ts"
    dts.write_text(
        "/** @since 12 */\nexport declare class UIContext {\n  setKeyboardAvoidMode(mode: number): void;\n}\n",
        encoding="utf-8",
    )
    parsed = harvest.harvest_specs(harmony_paths=[dts], platform="harmonyos")
    assert parsed["status"] == "CLEAN"
    assert "UIContext" in parsed["harvested"]["harmony"][0]["symbols"]

    assert harvest.main(["--winmd", str(empty), "--check", "--json", "--platform", "windows"]) == 3
