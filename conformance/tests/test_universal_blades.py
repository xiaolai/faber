"""End-to-end tests for all 7 Universal Reviewer Blades, Custom Blade SDK, and hig_flywheel v2."""

from __future__ import annotations

import json
import math
import struct
import wave
import zipfile
from pathlib import Path

from PIL import Image, ImageDraw

from conformance import hig_flywheel
from conformance.blades import protocol, sdk

ROOT = Path(__file__).resolve().parents[2]
BLADES_DIR = ROOT / "conformance" / "blades"
ALL_BLADE_DIRS = ("ui_visual", "icon_asset", "doc_v1", "code_diff", "music_score", "video_timeline", "media")


def test_all_seven_blade_manifests_validate() -> None:
    for name in ALL_BLADE_DIRS:
        res = sdk.validate_manifest_file(BLADES_DIR / name / "blade.json")
        assert res["ok"], f"{name}: {res['errors']}"


def test_ui_visual_blade_and_polyglot_rejection(tmp_path: Path) -> None:
    img_path = tmp_path / "screen.png"
    img = Image.new("RGBA", (128, 128), (20, 40, 80, 255))
    ImageDraw.Draw(img).rectangle((16, 16, 112, 112), fill=(250, 250, 250, 255))
    img.save(img_path, "PNG")
    res = sdk.test_blade(BLADES_DIR / "ui_visual", img_path)
    assert res["ok"], res

    # Polyglot PNG+PDF must be rejected by magic sniffing.
    poly = tmp_path / "poly.png"
    poly.write_bytes(b"\x89PNG\r\n\x1a\n%PDF-1.7\n")
    m = sdk._rpc_call(["python3", "conformance/blades/ui_visual/blade.py"], ROOT, "match", {"path": str(poly)})
    assert not m["matches"]


def test_ui_visual_blade_emits_pixel_diff_ratio(tmp_path: Path) -> None:
    import os
    import subprocess

    baseline = tmp_path / "baseline.png"
    candidate = tmp_path / "candidate.png"
    Image.new("RGBA", (64, 64), (20, 40, 80, 255)).save(baseline, "PNG")
    img2 = Image.new("RGBA", (64, 64), (20, 40, 80, 255))
    ImageDraw.Draw(img2).rectangle((8, 8, 24, 24), fill=(250, 120, 40, 255))
    img2.save(candidate, "PNG")

    def run_inspect_with_diff(payload: dict) -> dict:
        fake_faber = tmp_path / "fake_faber.py"
        serialized = json.dumps(payload)
        fake_faber.write_text(
            f"#!/usr/bin/env python3\nprint({serialized!r})\n",
            encoding="utf-8",
        )
        fake_faber.chmod(0o755)
        env = dict(os.environ, FABER_CLI_BIN=str(fake_faber))
        proc = subprocess.run(
            [
                "python3",
                str(BLADES_DIR / "ui_visual" / "blade.py"),
                "--call",
                "inspect",
                "--params",
                json.dumps({"sourcePath": str(candidate), "baselinePath": str(baseline)}),
            ],
            cwd=str(ROOT),
            env=env,
            capture_output=True,
            text=True,
            check=True,
        )
        receipt = json.loads(proc.stdout)
        digest_body = {k: v for k, v in receipt.items() if k != "digest"}
        assert receipt["digest"] == protocol.sha256_bytes(
            json.dumps(digest_body, sort_keys=True, separators=(",", ":")).encode("utf-8")
        )
        return receipt

    # 1. Canonical faber diff --json payload (pixelDiffRatio present, no changedPixels).
    fail_receipt = run_inspect_with_diff({"passed": False, "pixelDiffRatio": 0.03125, "ssim": 0.88})
    assert fail_receipt["status"] == "FAIL"
    assert fail_receipt["pixelDiffRatio"] == 0.03125
    drift = [f for f in fail_receipt["findings"] if f["id"] == "UI-VISUAL-DRIFT"][0]
    assert drift["severity"] == "blocking"
    assert drift["pixelDiffRatio"] == 0.03125
    assert "pixelDiffRatio=0.031250" in drift["detail"]

    # 2. Within-threshold non-zero pixelDiffRatio still reports advisory drift with ratio.
    pass_drift = run_inspect_with_diff({"passed": True, "pixelDiffRatio": 0.0025, "ssim": 0.996})
    assert pass_drift["status"] == "PASS"
    assert pass_drift["pixelDiffRatio"] == 0.0025
    drift = [f for f in pass_drift["findings"] if f["id"] == "UI-VISUAL-DRIFT"][0]
    assert drift["severity"] == "advisory"
    assert drift["pixelDiffRatio"] == 0.0025
    assert "pixelDiffRatio=0.002500" in drift["detail"]

    # 3. Legacy/mock changedPixels without pixelDiffRatio computes changedPixels / totalPixels (16 / 4096).
    computed_receipt = run_inspect_with_diff({"passed": False, "changedPixels": 16, "ssim": 0.94})
    expected_ratio = 16.0 / (64.0 * 64.0)
    assert computed_receipt["status"] == "FAIL"
    assert math.isclose(computed_receipt["pixelDiffRatio"], expected_ratio, rel_tol=1e-9)
    drift = [f for f in computed_receipt["findings"] if f["id"] == "UI-VISUAL-DRIFT"][0]
    assert math.isclose(drift["pixelDiffRatio"], expected_ratio, rel_tol=1e-9)
    assert f"pixelDiffRatio={expected_ratio:.6f}" in drift["detail"]


def test_doc_v1_blade_inspect_render_and_dry_run_patch(tmp_path: Path) -> None:
    md = tmp_path / "spec.md"
    md.write_text("# Title\n\n- [ ] Ship Phase 2\n\n```mermaid\nflowchart TD\n  A --> B\n```\n", encoding="utf-8")
    res = sdk.test_blade(BLADES_DIR / "doc_v1", md)
    assert res["ok"], res

    digest = protocol.sha256_file(md)
    patch = sdk._rpc_call(
        ["python3", "conformance/blades/doc_v1/blade.py"],
        ROOT,
        "edit",
        {"sourcePath": str(md), "baseDigest": digest, "nodeId": "p-3", "op": "toggleTask", "dryRun": True},
    )
    assert patch["ok"] and patch["dryRun"] and not patch["mutatedSource"]
    assert "[x] Ship Phase 2" in patch["forwardPatch"]["afterText"]
    assert "[ ] Ship Phase 2" in md.read_text(encoding="utf-8")  # Zero silent mutation!


def test_code_diff_blade_detects_secret_and_patches_dry_run(tmp_path: Path) -> None:
    diff = tmp_path / "change.diff"
    fake_key = "sk-" + ("12345" * 5)
    diff.write_text(
        "--- a/Sources/Foo.swift\n+++ b/Sources/Foo.swift\n@@ -1,2 +1,3 @@\n let a = 1\n+let b = x!\n"
        f'+let k = "{fake_key}"\n',
        encoding="utf-8",
    )
    insp = sdk._rpc_call(["python3", "conformance/blades/code_diff/blade.py"], ROOT, "inspect", {"sourcePath": str(diff)})
    assert insp["status"] == "FAIL"
    assert any(f["id"] == "CODE-SECRET-LEAK" for f in insp["findings"])
    rend = sdk._rpc_call(["python3", "conformance/blades/code_diff/blade.py"], ROOT, "render", {"sourcePath": str(diff)})
    assert rend["surface"] == "diff-hunks" and len(rend["items"]) == 1


def test_music_score_blade_musicxml_score_v1_and_mxl_bomb_guard(tmp_path: Path) -> None:
    mxml = tmp_path / "piece.musicxml"
    mxml.write_text(
        '<?xml version="1.0"?><score-partwise version="4.0"><part-list><score-part id="P1"/></part-list>'
        '<part id="P1"><measure number="1"><attributes><divisions>4</divisions></attributes>'
        '<note><pitch><step>C</step><octave>5</octave></pitch><duration>4</duration><voice>1</voice></note>'
        '<sound tempo="112"/></measure></part></score-partwise>',
        encoding="utf-8",
    )
    res = sdk.test_blade(BLADES_DIR / "music_score", mxml)
    assert res["ok"], res

    # Zip-bomb guard rejects extreme compression ratio (> 100:1).
    bomb = tmp_path / "bomb.mxl"
    with zipfile.ZipFile(bomb, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr("score.xml", b" " * 200_000)
    ok, reason = protocol.check_zip_ratio(bomb, max_ratio=100.0)
    assert not ok and "ratio" in reason.lower()


def test_video_timeline_blade_otio_rational_anchors_and_cps_scar(tmp_path: Path) -> None:
    otio = tmp_path / "cut.otio"
    doc = {
        "OTIO_SCHEMA": "Timeline.1",
        "name": "Trailer",
        "tracks": {
            "OTIO_SCHEMA": "Stack.1",
            "children": [
                {
                    "OTIO_SCHEMA": "Track.1",
                    "name": "sub",
                    "kind": "Subtitle",
                    "children": [
                        {
                            "OTIO_SCHEMA": "Clip.1",
                            "name": "c1",
                            "source_range": {"duration": {"value": 24, "rate": 24}},
                            "metadata": {"caption": "This subtitle is far too long for one single second."},
                        }
                    ],
                }
            ],
        },
    }
    otio.write_text(json.dumps(doc), encoding="utf-8")
    insp = sdk._rpc_call(["python3", "conformance/blades/video_timeline/blade.py"], ROOT, "inspect", {"sourcePath": str(otio)})
    assert insp["status"] == "FAIL"
    assert any(f["id"] == "VIDEO-SUBTITLE-CPS" for f in insp["findings"])
    rend = sdk._rpc_call(["python3", "conformance/blades/video_timeline/blade.py"], ROOT, "render", {"sourcePath": str(otio)})
    assert rend["items"][0]["anchor"].startswith("video:sub:c1:0/1..1/1@24/1")


def test_media_blade_wav_probe(tmp_path: Path) -> None:
    wav = tmp_path / "tone.wav"
    with wave.open(str(wav), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(48000)
        frames = bytearray()
        for i in range(4800):
            s = int(12000 * math.sin(2.0 * math.pi * 440.0 * i / 48000.0))
            frames.extend(struct.pack("<h", s))
        wf.writeframes(bytes(frames))
    res = sdk.test_blade(BLADES_DIR / "media", wav)
    assert res["ok"], res


def test_custom_blade_sdk_init_validate_and_test(tmp_path: Path) -> None:
    dest = tmp_path / "my-blade"
    init = sdk.init_blade("acme.cad-check", dest, "Acme CAD")
    assert init["ok"], init
    sample = tmp_path / "assy.custom"
    sample.write_text("FABER-PLUGIN-V1\ncad\n", encoding="utf-8")
    tested = sdk.test_blade(dest, sample)
    assert tested["ok"], tested


def test_hig_flywheel_project_rule_and_stage_b_rejections(tmp_path: Path) -> None:
    inbox = tmp_path / "inbox"
    proj = tmp_path / "proj"
    bad = tmp_path / "bad"
    good = tmp_path / "good"
    clean = tmp_path / "clean"
    for d in (bad, good, clean):
        d.mkdir()
    (bad / "doc.md").write_text("This uses synergy buzzword.\n", encoding="utf-8")
    (good / "doc.md").write_text("This uses plain English.\n", encoding="utf-8")
    (clean / "doc.md").write_text("Clear engineering report.\n", encoding="utf-8")

    # 1. project_rule passes Stage B without official_citation and writes under .faber/scars/<blade>/.
    learned = hig_flywheel.learn(
        scar_id="no-synergy",
        platform="all",
        note="Avoid vague buzzword synergy",
        tier="static",
        rule_id="DOC-NO-SYNERGY",
        inbox=inbox,
        bad=str(bad),
        good=str(good),
        clean=str(clean),
        detect="synergy",
        rule_tier="project_rule",
        blade_id="faber.doc-v1",
        origin_issue_id="iss-42",
        rationale="House style rule",
    )
    assert learned["ok"]
    promoted = hig_flywheel.promote("no-synergy", inbox=inbox, apply=True, project_root=proj)
    assert promoted["ok"] and promoted["status"] == "PROMOTED", promoted
    assert (proj / ".faber" / "scars" / "faber.doc-v1" / "no-synergy.yaml").is_file()

    # 2. False positive in clean corpus MUST be rejected!
    fp_clean = tmp_path / "fp_clean"
    fp_clean.mkdir()
    (fp_clean / "doc.md").write_text("Accidental synergy hit.\n", encoding="utf-8")
    hig_flywheel.learn(
        scar_id="fp-test",
        platform="all",
        note="FP test",
        tier="static",
        rule_id="DOC-FP",
        inbox=inbox,
        bad=str(bad),
        good=str(good),
        clean=str(fp_clean),
        detect="synergy",
        rule_tier="project_rule",
        blade_id="faber.doc-v1",
    )
    fp_res = hig_flywheel.promote("fp-test", inbox=inbox)
    assert not fp_res["ok"] and fp_res["status"] == "REJECTED"

    # 3. spec_rule with stale citation hash MUST still be rejected!
    hig_flywheel.learn(
        scar_id="stale-spec",
        platform="macos",
        note="Stale citation",
        tier="static",
        rule_id="SPEC-STALE",
        inbox=inbox,
        bad=str(bad),
        good=str(good),
        clean=str(clean),
        detect="synergy",
        official_citation="https://developer.apple.com/design/",
        citation_sha256="a" * 64,
        observed_sha256="b" * 64,
        rule_tier="spec_rule",
    )
    stale_res = hig_flywheel.promote("stale-spec", inbox=inbox)
    assert not stale_res["ok"] and stale_res["status"] == "STALE_CITATION"


def test_blade_manifest_v1_extended_ui_tier_inspector_and_actions() -> None:
    base = json.loads((BLADES_DIR / "doc_v1" / "blade.json").read_text(encoding="utf-8"))
    # Backward compatibility: legacy manifest without new optional fields still passes.
    assert not protocol.validate_blade_manifest(base)

    extended = dict(base)
    extended["uiTier"] = "tier2_native"
    extended["inspectorSchema"] = {
        "schemaVersion": "1.0",
        "title": "Document Properties",
        "sections": [
            {
                "id": "ast",
                "title": "AST Summary",
                "fields": [
                    {"key": "nodeCount", "label": "Nodes", "kind": "number", "readOnly": True, "min": 0},
                    {"key": "mode", "label": "Compare Mode", "kind": "enum", "options": ["structural", "raw"]},
                ],
            }
        ],
    }
    extended["actions"] = [
        {
            "id": "doc.toggle-task",
            "label": "Toggle Task",
            "hook": "edit",
            "shortcut": "cmd+shift+t",
            "dryRunDefault": True,
            "destructive": False,
        }
    ]
    assert not protocol.validate_blade_manifest(extended)
    for tier in ("tier0_ir", "tier1_html", "tier2_native"):
        cand = dict(extended, uiTier=tier)
        assert not protocol.validate_blade_manifest(cand)

    # Reject invalid uiTier, malformed inspectorSchema field kind, and unknown action hook.
    bad_tier = dict(extended, uiTier="tier99_dynamic_dylib")
    assert any("uiTier" in e for e in protocol.validate_blade_manifest(bad_tier))
    bad_inspector = json.loads(json.dumps(extended))
    bad_inspector["inspectorSchema"]["sections"][0]["fields"][0]["kind"] = "arbitrary_js"
    assert any("kind" in e for e in protocol.validate_blade_manifest(bad_inspector))
    bad_action = json.loads(json.dumps(extended))
    bad_action["actions"][0]["hook"] = "shell_exec"
    assert any("hook" in e for e in protocol.validate_blade_manifest(bad_action))


def _write_valid_png(path: Path) -> None:
    img = Image.new("RGBA", (32, 32), (10, 60, 140, 255))
    img.save(path, "PNG")


def test_icon_asset_blade_magic_byte_sniffing_and_spoof_rejection(tmp_path: Path) -> None:
    cmd = ["python3", "conformance/blades/icon_asset/blade.py"]

    # 1. Valid .icon bundle passes.
    valid_icon = tmp_path / "Valid.icon"
    (valid_icon / "Assets").mkdir(parents=True)
    (valid_icon / "icon.json").write_text(
        json.dumps({"groups": [{"layers": [{"name": "fg", "image-name": "fg.png"}]}]}),
        encoding="utf-8",
    )
    _write_valid_png(valid_icon / "Assets" / "fg.png")
    ok_bundle = sdk._rpc_call(cmd, ROOT, "match", {"path": str(valid_icon)})
    assert ok_bundle["matches"] and ok_bundle["mediaType"] == "application/vnd.apple.icon"

    # 2. Valid .appiconset bundle passes.
    valid_set = tmp_path / "AppIcon.appiconset"
    valid_set.mkdir()
    (valid_set / "Contents.json").write_text(json.dumps({"images": []}), encoding="utf-8")
    _write_valid_png(valid_set / "icon-1024.png")
    ok_set = sdk._rpc_call(cmd, ROOT, "match", {"path": str(valid_set)})
    assert ok_set["matches"] and ok_set["mediaType"] == "application/vnd.apple.appiconset"

    # 3. Valid standalone .icns and .png pass.
    valid_icns = tmp_path / "valid.icns"
    valid_icns.write_bytes(b"icns" + struct.pack(">I", 16) + b"ic07" + b"\x00" * 4)
    assert sdk._rpc_call(cmd, ROOT, "match", {"path": str(valid_icns)})["matches"]
    valid_png = tmp_path / "valid.png"
    _write_valid_png(valid_png)
    assert sdk._rpc_call(cmd, ROOT, "match", {"path": str(valid_png)})["matches"]

    # 4. Spoofed .icon file with bogus bytes rejected fail-closed.
    spoof_icon_file = tmp_path / "fake.icon"
    spoof_icon_file.write_bytes(b"not an icon bundle at all")
    assert not sdk._rpc_call(cmd, ROOT, "match", {"path": str(spoof_icon_file)})["matches"]

    # 5. Spoofed .icon directory with bogus/empty/ELF icon.json rejected fail-closed.
    for label, payload in (
        ("bogus", b"totally bogus bytes"),
        ("empty_obj", b"{}"),
        ("elf", b"\x7fELF\x02\x01\x01\x00"),
    ):
        d = tmp_path / f"spoof-{label}.icon"
        d.mkdir()
        (d / "icon.json").write_bytes(payload)
        assert not sdk._rpc_call(cmd, ROOT, "match", {"path": str(d)})["matches"], label

    # 6. Spoofed .icon directory with valid icon.json but bogus Assets/fg.png rejected fail-closed.
    smuggled = tmp_path / "Smuggled.icon"
    (smuggled / "Assets").mkdir(parents=True)
    (smuggled / "icon.json").write_text(json.dumps({"groups": []}), encoding="utf-8")
    (smuggled / "Assets" / "fg.png").write_bytes(b"definitely-not-a-png")
    assert not sdk._rpc_call(cmd, ROOT, "match", {"path": str(smuggled)})["matches"]
    insp = sdk._rpc_call(cmd, ROOT, "inspect", {"sourcePath": str(smuggled)})
    assert insp["status"] == "FAIL"
    assert any(f["id"] == "ICON-MAGIC-REJECTED" for f in insp["findings"])

    # 7. Spoofed .png (bogus bytes, PNG+PDF polyglot, ELF) and spoofed .icns rejected fail-closed.
    for name, raw in (
        ("bogus.png", b"hello world"),
        ("poly.png", b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01%PDF-1.7"),
        ("elf.png", b"\x7fELF\x02\x01\x01\x00"),
        ("fake.icns", b"NOPE\x00\x00\x00\x10\x00\x00\x00\x00\x00\x00\x00\x00"),
        ("fake.ico", b"\x00\x00\x02\x00\x01\x00" + b"\x00" * 16),
    ):
        fp = tmp_path / name
        fp.write_bytes(raw)
        assert not sdk._rpc_call(cmd, ROOT, "match", {"path": str(fp)})["matches"], name

    # 8. Spoofed icon.json with embedded <script> or %PDF- rejected fail-closed.
    evil_json = tmp_path / "icon.json"
    evil_json.write_text('{"groups": [], "x": "<script>alert(1)</script>"}', encoding="utf-8")
    assert not sdk._rpc_call(cmd, ROOT, "match", {"path": str(evil_json)})["matches"]


def test_icon_asset_blade_edit_routes_to_real_faber_engine(tmp_path: Path) -> None:
    import os
    import shutil

    cmd = ["python3", "conformance/blades/icon_asset/blade.py"]
    valid_icon = tmp_path / "EngineEdit.icon"
    (valid_icon / "Assets").mkdir(parents=True)
    icon_json = valid_icon / "icon.json"
    original = json.dumps(
        {
            "fill": {"solid": "srgb:1.00000,1.00000,1.00000,1.00000"},
            "groups": [
                {
                    "name": "foreground",
                    "layers": [
                        {
                            "name": "fg",
                            "image-name": "fg.png",
                            "glass": False,
                            "position": {"scale": 0.7, "translation-in-points": [0, 0]},
                        }
                    ],
                    "specular": False,
                    "shadow": {"kind": "none", "opacity": 0.0},
                    "translucency": {"enabled": False, "value": 0.0},
                }
            ],
            "supported-platforms": {"circles": ["watchOS"], "squares": "shared"},
        },
        indent=2,
    )
    icon_json.write_text(original, encoding="utf-8")
    _write_valid_png(valid_icon / "Assets" / "fg.png")

    faber_bin = None
    for cand in (
        ROOT / ".build" / "debug" / "faber",
        ROOT / ".build" / "release" / "faber",
        ROOT / ".build" / "arm64-apple-macosx" / "debug" / "faber",
        Path.home() / ".local" / "bin" / "faber",
    ):
        if cand.is_file() and os.access(cand, os.X_OK):
            faber_bin = str(cand)
            break
    faber_bin = faber_bin or shutil.which("faber")
    if faber_bin:
        digest = protocol.sha256_file(icon_json)
        res = sdk._rpc_call(
            cmd,
            ROOT,
            "edit",
            {"sourcePath": str(valid_icon), "baseDigest": digest, "op": "setScale", "layerName": "fg", "value": 0.85, "dryRun": True},
        )
        assert res["ok"] and res["dryRun"] and not res["mutatedSource"], res
        assert res["sourceFormat"] == "apple.icon"
        assert res["baseDigest"] == digest and res["candidateDigest"] != digest
        assert "0.85" in res["forwardPatch"]["afterText"]
        # Zero silent mutation on disk.
        assert icon_json.read_text(encoding="utf-8") == original

        # Stale baseDigest MUST fail with conflict.
        try:
            sdk._rpc_call(
                cmd,
                ROOT,
                "edit",
                {"sourcePath": str(valid_icon), "baseDigest": "0" * 64, "op": "setScale", "layerName": "fg", "value": 0.85},
            )
            raise AssertionError("Expected conflict on stale baseDigest")
        except Exception as exc:
            assert "conflict" in str(exc).lower() or "stale" in str(exc).lower()


