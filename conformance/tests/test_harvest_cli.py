from __future__ import annotations

import json
from pathlib import Path

from conformance import harvest

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_harvest_check_clean_dry_run_does_not_write_files(tmp_path: Path, capsys) -> None:
    out_file = tmp_path / "should-not-be-written.json"
    rc = harvest.main([
        "--stacks-dir",
        str(REPO_ROOT / "stacks"),
        "--out",
        str(out_file),
        "--check",
        "--json",
    ])
    assert rc == 0
    assert not out_file.exists()
    payload = json.loads(capsys.readouterr().out)
    assert payload["mode"] == "CHECK_DRY_RUN"
    assert payload["mutatedLockfiles"] == []
    assert payload["proposalCount"] == 0
    assert len(payload["pinsChecked"]) >= 1


def test_harvest_check_returns_exit_2_on_drift_proposal(tmp_path: Path, capsys) -> None:
    gir = tmp_path / "Gtk-4.0.gir"
    gir.write_text(
        '<?xml version="1.0"?>'
        '<repository version="1.2">'
        '<namespace name="Gtk" version="99.0"><class name="Window"/></namespace>'
        "</repository>",
        encoding="utf-8",
    )
    rc = harvest.main([
        "--stacks-dir",
        str(REPO_ROOT / "stacks"),
        "--gir",
        str(gir),
        "--check",
        "--json",
    ])
    assert rc == 2
    payload = json.loads(capsys.readouterr().out)
    assert payload["mode"] == "CHECK_DRY_RUN"
    assert payload["proposalCount"] >= 1
    assert payload["mutatedLockfiles"] == []
