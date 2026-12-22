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
    sample.write_text("cad", encoding="utf-8")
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
