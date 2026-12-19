import json

from conformance.provenance import verify_provenance


def test_lockfile_cannot_hash_external_files(tmp_path):
    root = tmp_path / "project"
    root.mkdir()
    outside = tmp_path / "other"
    outside.write_text("outside", encoding="utf-8")
    (root / "alias").symlink_to(outside)
    (root / "faber.lock.json").write_text(json.dumps({"files": {"../other": "", "alias": ""}}))
    findings, info = verify_provenance(root)
    assert [f.rule_id for f in findings] == ["PROV-001", "PROV-001"]
    assert not info["verified_files"]


def test_ui_target_and_numeric_exemptions(tmp_path):
    (tmp_path / "faber.ui.json").write_text(json.dumps({
        "archetype": "utility.menu-bar", "targets": ["macos", "web", "unsupported"],
        "schemaVersion": 1, "states": [False, {"size": 6}],
    }))
    findings, _ = verify_provenance(tmp_path)
    assert [f.rule_id for f in findings] == ["SCHEMA-002", "SCHEMA-002", "SCHEMA-001"]
    assert findings[-1].snippet == "states[1].size: 6"
