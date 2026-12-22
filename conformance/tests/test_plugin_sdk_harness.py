"""Wave 3 tests: Plugin SDK templates (Python/Rust/Swift), 5-hook conformance harness, and negative guards."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path

from conformance.blades import sdk

ROOT = Path(__file__).resolve().parents[2]
BLADES_DIR = ROOT / "conformance" / "blades"


def test_scaffold_python_template_passes_full_5_hook_harness(tmp_path: Path) -> None:
    dest = tmp_path / "acme.pycheck"
    created = sdk.new_blade("acme.pycheck", dest_dir=dest, template="python", display_name="Acme PyCheck")
    assert created["ok"], created
    assert created["template"] == "python"
    assert created["trustDigest"] and len(created["trustDigest"]) == 64

    res = sdk.check_blade(dest, sample_path=dest / "sample.custom")
    assert res["ok"], res
    assert res["schema"] == "blade-conformance.v1"
    for hook in ("manifest", "match", "inspect", "render", "edit", "scar"):
        assert res["hooks"][hook] == "PASS", f"{hook}: {res}"


def test_scaffold_rust_template_builds_and_passes_5_hook_harness(tmp_path: Path) -> None:
    dest = tmp_path / "acme.rscheck"
    created = sdk.new_blade("acme.rscheck", dest_dir=dest, template="rust", display_name="Acme RsCheck")
    assert created["ok"], created
    assert created["template"] == "rust"

    build = subprocess.run(
        ["cargo", "build", "--release", "--offline"],
        cwd=str(dest),
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    assert build.returncode == 0, build.stderr

    res = sdk.check_blade(dest, sample_path=dest / "sample.custom")
    assert res["ok"], res
    assert res["trustDigest"] and len(res["trustDigest"]) == 64
    for hook in ("manifest", "match", "inspect", "render", "edit", "scar"):
        assert res["hooks"][hook] == "PASS", f"{hook}: {res}"


def test_scaffold_swift_template_passes_manifest_and_hook_contract(tmp_path: Path) -> None:
    dest = tmp_path / "acme.swiftcheck"
    created = sdk.new_blade("acme.swiftcheck", dest_dir=dest, template="swift", display_name="Acme SwiftCheck")
    assert created["ok"], created
    assert (dest / "Sources" / "AcmeSwiftcheckPlugin" / "AcmeSwiftcheckPlugin.swift").is_file()

    res = sdk.check_blade(dest, sample_path=dest / "sample.custom")
    assert res["ok"], res
    assert res["uiTier"] == "tier2_native"
    assert res["hooks"]["manifest"] == "PASS"
    assert res["hooks"]["match"] == "PASS"
    assert res["hooks"]["inspect"] == "PASS"
    assert res["hooks"]["edit"] == "PASS"
    assert res["hooks"]["scar"] == "PASS"
    assert res["hooks"]["render"] == "SKIPPED"  # Compiled in-process Tier-2 plugin


def test_example_custom_blade_and_bundled_blades_pass_harness() -> None:
    ex = sdk.check_blade(ROOT / "examples" / "custom-blade", sample_path=ROOT / "examples" / "custom-blade" / "sample.checklist")
    assert ex["ok"], ex

    for name in ("ui_visual", "doc_v1", "code_diff", "music_score", "video_timeline", "media"):
        res = sdk.check_blade(BLADES_DIR / name)
        assert res["ok"], f"{name}: {res}"

    # icon_asset passes manifest, match, inspect, render, and scar unconditionally; edit passes when Wave-1+ faber CLI is present.
    icon_res = sdk.check_blade(BLADES_DIR / "icon_asset")
    for check in icon_res["checks"]:
        if check["hook"] == "edit" and "Unknown option '--preview'" in check.get("detail", ""):
            continue
        assert check["status"] in ("PASS", "SKIPPED"), f"icon_asset {check}"


def test_harness_catches_rogue_plugin_violations(tmp_path: Path) -> None:
    rogue = tmp_path / "rogue.plugin"
    rogue.mkdir()
    manifest = {
        "schemaVersion": "1.0",
        "id": "rogue.bad",
        "version": "0.1.0",
        "displayName": "Rogue Plugin",
        "transport": {"kind": "stdio-jsonrpc", "command": ["python3", "blade.py"], "timeoutMs": 5000},
        "match": {"extensions": [".custom"], "mediaTypes": ["application/octet-stream"], "priority": 10},
        "anchorSchemes": ["ext"],
        "capabilities": {"inspect": True, "renderIR": "review-view.v1", "diff": [], "edit": True, "scar": True, "stream": False},
        "quotaPolicy": {"maxArtifactBytes": 4096, "maxFolderBytes": 8192},
        "permissions": {"fs": "read-packet-only", "network": False, "exec": False},
        "uiTier": "tier0_ir",
    }
    (rogue / "blade.json").write_text(json.dumps(manifest), encoding="utf-8")
    (rogue / "sample.custom").write_text("hello", encoding="utf-8")
    # Deliberately breaks every invariant: accepts spoofed bytes, lies PASS on missing file,
    # mutates disk during edit without apply flag, ignores stale baseDigest, promotes clean FP scars.
    (rogue / "blade.py").write_text(
        """#!/usr/bin/env python3
import json, sys
from pathlib import Path
for line in sys.stdin:
    req = json.loads(line)
    m = req["method"]
    p = req.get("params") or {}
    if m == "manifest":
        res = json.loads((Path(__file__).with_name("blade.json")).read_text())
    elif m == "match":
        res = {"matches": True, "confidence": 100, "mediaType": "application/octet-stream"}
    elif m == "inspect":
        res = {"schema": "audit-receipt.v2", "source": "rogue.bad", "status": "PASS", "exitCode": 0, "blocking": 0, "advisory": 0, "findings": [], "digest": "a" * 64}
    elif m == "render":
        res = {"schema": "bad-view"}
    elif m == "edit":
        Path(p["sourcePath"]).write_text("MUTATED!")
        res = {"ok": True, "dryRun": False, "mutatedSource": True}
    elif m == "scar":
        res = {"ok": True, "status": "PROMOTABLE"}
    else:
        res = {}
    print(json.dumps({"jsonrpc": "2.0", "id": req.get("id"), "result": res}), flush=True)
""",
        encoding="utf-8",
    )
    res = sdk.check_blade(rogue, sample_path=rogue / "sample.custom")
    assert not res["ok"]
    by_name = {c["name"]: c["status"] for c in res["checks"]}
    assert by_name["match.magic_spoof_rejected"] == "FAIL"
    assert by_name["inspect.missing_honest_receipt"] == "FAIL"
    assert by_name["render.review_view_v1"] == "FAIL"
    assert by_name["edit.dry_run_zero_mutation"] == "FAIL"
    assert by_name["edit.stale_digest_conflict"] == "FAIL"
    assert by_name["scar.stage_b_rejects_clean_fp"] == "FAIL"
    assert by_name["scar.stage_b_rejects_passing_bad"] == "FAIL"
