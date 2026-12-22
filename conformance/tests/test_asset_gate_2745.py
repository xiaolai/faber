"""Regression tests for #2745 (Decision #363): direct .icon / .appiconset --path auditing."""

from __future__ import annotations

import json
from pathlib import Path

from PIL import Image, ImageDraw

from conformance import asset_gate


def _build_icon_bundle(bundle_dir: Path) -> None:
    assets_dir = bundle_dir / "Assets"
    assets_dir.mkdir(parents=True, exist_ok=True)
    fg = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    draw = ImageDraw.Draw(fg)
    # Optical ink ~78% (inside 72-86% HIG keyline zone)
    draw.rounded_rectangle((112, 112, 912, 912), radius=120, fill=(240, 240, 245, 255))
    fg.save(assets_dir / "foreground.png", "PNG")
    bg = Image.new("RGBA", (1024, 1024), (30, 58, 138, 255))
    bg.save(assets_dir / "background.png", "PNG")
    icon_json = {
        "fill": {"solid": "#1e3a8a"},
        "groups": [
            {"layers": [{"image-name": "foreground.png", "name": "fg"}]},
            {"layers": [{"image-name": "background.png", "name": "bg"}]},
        ],
        "supported-platforms": {"squares": "shared"},
    }
    (bundle_dir / "icon.json").write_text(json.dumps(icon_json), encoding="utf-8")


def test_discover_preserves_icon_bundle_segment_for_parent_and_direct_path(tmp_path: Path) -> None:
    design = tmp_path / "design"
    bundle = design / "Sample.icon"
    _build_icon_bundle(bundle)

    from_parent = asset_gate.discover(design)
    from_bundle = asset_gate.discover(bundle)

    assert from_parent["macos"] == [bundle / "icon.json"]
    assert from_parent["ios"] == [bundle / "icon.json"]
    assert from_bundle["macos"] == [bundle / "icon.json"]
    assert from_bundle["ios"] == [bundle / "icon.json"]


def test_audit_assets_succeeds_for_direct_icon_bundle_path(tmp_path: Path) -> None:
    design = tmp_path / "design"
    bundle = design / "Sample.icon"
    _build_icon_bundle(bundle)

    parent_report = asset_gate.audit_assets(design)
    bundle_report = asset_gate.audit_assets(bundle)

    assert parent_report["exitCode"] == 0, parent_report
    assert bundle_report["exitCode"] == 0, bundle_report
    assert not any(c["id"] == "ASSETS-NONE" for c in bundle_report["checks"])
    assert not any(c["id"] == "MACOS-ASSETS-MISSING" for c in bundle_report["checks"])
    bundle_ids = {c["id"] for c in bundle_report["checks"]}
    assert "APPLE-DOCK-INK" in bundle_ids
    assert "IOS-ICON-INK" in bundle_ids


def test_audit_assets_direct_icon_bundle_with_explicit_macos_platform(tmp_path: Path) -> None:
    bundle = tmp_path / "App.icon"
    _build_icon_bundle(bundle)

    report = asset_gate.audit_assets(bundle, platform="macos")
    assert report["exitCode"] == 0, report
    assert not any(c["id"] == "MACOS-ASSETS-MISSING" for c in report["checks"])
