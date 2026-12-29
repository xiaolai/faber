"""Wave B performance & hygiene regression tests."""

from __future__ import annotations

import importlib.util
import os
from pathlib import Path
import time
import warnings

from conformance.analyzers.common import strip_c_comments, try_fold_numeric_expr
from conformance.audit import main as audit_main, run_unified_audit

ROOT = Path(__file__).resolve().parents[2]


def _load_drift_module():
    spec = importlib.util.spec_from_file_location(
        "check_zero_home_drift",
        ROOT / "scripts/check-zero-home-drift.py",
    )
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_audit_source_paths_batching_and_skip_surface_coverage(tmp_path: Path, capsys) -> None:
    dir_a = tmp_path / "FeatureA"
    dir_b = tmp_path / "FeatureB"
    dir_c = tmp_path / "Ignored"
    for d in (dir_a, dir_b, dir_c):
        d.mkdir(parents=True)
    (dir_a / "A.swift").write_text(
        "import SwiftUI\n// faber-allow: TOK-001 test waiver\nstruct AView: View { var body: some View { Text(\"A\") } }\n",
        encoding="utf-8",
    )
    (dir_b / "B.swift").write_text(
        "import SwiftUI\nstruct BView: View { var body: some View { Text(\"B\") } }\n",
        encoding="utf-8",
    )
    (dir_c / "C.swift").write_text(
        "import SwiftUI\nstruct CView: View { var body: some View { Text(\"C\") } }\n",
        encoding="utf-8",
    )

    receipt = run_unified_audit(
        target_path=tmp_path,
        source_paths=[dir_a, dir_b],
        skip_surface_coverage=True,
        platform="macos",
        static=True,
    )
    assert receipt["summary"]["filesScanned"] == 2
    assert "surfaceCoverage" not in receipt
    assert any(item["ruleId"] == "TOK-001" for item in receipt["suppressed"])

    rc = audit_main([
        "--target", str(tmp_path),
        "--source-paths", str(dir_a),
        "--source-paths", str(dir_b),
        "--skip-surface-coverage",
        "--platform", "macos",
        "--static",
        "--json",
    ])
    assert rc in (0, 1)
    out = capsys.readouterr().out
    assert '"filesScanned": 2' in out
    assert '"surfaceCoverage"' not in out


def test_try_fold_numeric_expr_emits_zero_syntax_warnings() -> None:
    samples = [
        r'"\("hello")"',
        r"Text(\"label \(value)\")",
        r"12px + 4",
        r"CGFloat(8 + 12)",
        r"foo ?? bar",
        r"1_000 + 2.5f32",
        r"url = 'https://example.com/\(id)'",
    ]
    with warnings.catch_warnings(record=True) as caught:
        warnings.simplefilter("always", SyntaxWarning)
        results = [try_fold_numeric_expr(s) for s in samples]
    assert not [w for w in caught if issubclass(w.category, SyntaxWarning)]
    assert results[2] == 16.0
    assert results[3] == 20.0
    assert results[0] is None
    assert results[1] is None


def test_strip_c_comments_preserves_lines_and_strings() -> None:
    sample = (
        'let url = "https://example.com/a/*b*/c"\n'
        '// line comment\n'
        'let x = 1 /* outer /* nested */ still comment\n'
        'end */ + 2\n'
        'let multi = """\n'
        '// not a comment\n'
        '"""\n'
    )
    out_nested = strip_c_comments(sample, nested_block=True)
    assert out_nested.count("\n") == sample.count("\n")
    assert '"https://example.com/a/*b*/c"' in out_nested
    assert "// line comment" not in out_nested
    assert "// not a comment" in out_nested
    assert "let x = 1 " in out_nested and " + 2" in out_nested


def test_zero_home_drift_stat_fast_path_and_change_detection(tmp_path: Path, monkeypatch) -> None:
    mod = _load_drift_module()
    faber_dir = tmp_path / ".faber"
    faber_dir.mkdir()
    unchanged = faber_dir / "big.bin"
    unchanged.write_bytes(b"A" * 4096)

    hash_calls: list[Path] = []
    real_sha = mod._sha256_file

    def tracked_sha(path: Path) -> str:
        hash_calls.append(path)
        return real_sha(path)

    monkeypatch.setattr(mod, "_sha256_file", tracked_sha)

    before = mod.snapshot(tmp_path)
    assert hash_calls == [], "initial stat snapshot must not hash files"

    # Unchanged metadata skips hashing completely.
    after_same = mod.snapshot(tmp_path, previous=before)
    assert hash_calls == []
    assert after_same == before

    # Same-size replacement with bumped mtime_ns is caught immediately and hashed.
    st = unchanged.stat()
    unchanged.write_bytes(b"B" * 4096)
    os.utime(unchanged, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000))
    after_mod = mod.snapshot(tmp_path, previous=before)
    assert after_mod[".faber/big.bin"] != before[".faber/big.bin"]
    assert unchanged in hash_calls

    # New file is detected and hashed.
    added = faber_dir / "new.txt"
    added.write_text("hello", encoding="utf-8")
    hash_calls.clear()
    after_add = mod.snapshot(tmp_path, previous=after_mod)
    assert ".faber/new.txt" in after_add
    assert added in hash_calls

    # Deleted file is detected.
    added.unlink()
    after_del = mod.snapshot(tmp_path, previous=after_add)
    assert ".faber/new.txt" not in after_del
    assert time.time() > 0


def test_audit_source_paths_preserves_child_allowlist_and_scopes_guards(tmp_path: Path) -> None:
    import json
    import pytest

    web_dir = tmp_path / "web"
    other_dir = tmp_path / "ignored-desktop"
    web_dir.mkdir()
    other_dir.mkdir()
    (web_dir / "faber.allowlist.json").write_text(
        json.dumps({"allow": [{"rule": "TOK-001", "path": "index.css", "justification": "child waiver"}]}),
        encoding="utf-8",
    )
    (web_dir / "index.css").write_text("body { padding: 13px; }\n", encoding="utf-8")
    # Unrelated sibling desktop wrapper manifest must NOT fire when --source-paths scopes to web/.
    (other_dir / "tauri.conf.json").write_text("{}", encoding="utf-8")

    receipt = run_unified_audit(
        target_path=tmp_path,
        source_paths=[web_dir],
        skip_surface_coverage=True,
        platform="web",
        static=True,
    )
    assert not any(f["ruleId"] == "SDK-004" for f in receipt["findings"])
    assert any(s["ruleId"] == "TOK-001" and s["reason"] == "faber.allowlist.json" for s in receipt["suppressed"])

    # Scoped desktop guard on ignored_desktop does fire SDK-004 when selected,
    # and does NOT fire when only web/ is selected.
    mac_dir = tmp_path / "mac-app"
    mac_dir.mkdir()
    (mac_dir / "App.swift").write_text("import SwiftUI\nstruct AppView: View { var body: some View { Text(\"ok\") } }\n", encoding="utf-8")
    mac_receipt = run_unified_audit(
        target_path=tmp_path,
        source_paths=[mac_dir],
        skip_surface_coverage=True,
        platform="macos",
        static=True,
    )
    assert not any(f["ruleId"] == "SDK-004" for f in mac_receipt["findings"])

    # Positive control: SDK-004 DOES fire when other_dir itself is included in source_paths.
    other_receipt = run_unified_audit(
        target_path=tmp_path,
        source_paths=[other_dir],
        skip_surface_coverage=True,
        platform="macos",
        static=True,
    )
    assert any(f["ruleId"] == "SDK-004" for f in other_receipt["findings"])

    # --skip-surface-coverage + --require-full must fail closed.
    with pytest.raises(ValueError, match="skip-surface-coverage"):
        run_unified_audit(
            target_path=tmp_path,
            skip_surface_coverage=True,
            require_full=True,
            platform="web",
            static=True,
        )
    with pytest.raises(SystemExit) as exc:
        audit_main([
            "--target", str(tmp_path),
            "--skip-surface-coverage",
            "--require-full",
            "--platform", "web",
            "--static",
        ])
    assert exc.value.code == 2
