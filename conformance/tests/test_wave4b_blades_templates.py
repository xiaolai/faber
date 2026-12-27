"""Wave 4B tests: doc_v1 link traversal, music_score bpm:0/bool/bounds, and SDK template CLI/polyglot parity."""

from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path

from conformance.blades import sdk
from conformance.blades.doc_v1 import blade as doc_blade
from conformance.blades.music_score import blade as score_blade

ROOT = Path(__file__).resolve().parents[2]


def test_doc_v1_rejects_absolute_backslash_and_symlink_link_traversal(tmp_path: Path) -> None:
    outside = tmp_path / "outside.txt"
    outside.write_text("secret", encoding="utf-8")

    doc_dir = tmp_path / "docs"
    doc_dir.mkdir()
    ok_target = doc_dir / "ok.md"
    ok_target.write_text("# OK\n", encoding="utf-8")

    sym_escape = doc_dir / "leak.md"
    sym_escape.symlink_to(outside)

    # 1. Valid local link passes cleanly.
    clean_md = doc_dir / "clean.md"
    clean_md.write_text("# Clean\n\nSee [ok](ok.md).\n", encoding="utf-8")
    clean_res = doc_blade.handle_inspect({"sourcePath": str(clean_md)})
    assert clean_res["status"] == "PASS", clean_res
    assert clean_res["findings"] == []

    # 2. Absolute path (/etc/passwd and non-existent /nonexistent_abs_path) must fail
    #    with DOC-LINK-TRAVERSAL before .exists() is ever called.
    abs_md = doc_dir / "abs.md"
    abs_md.write_text(
        "# Abs\n\n[passwd](/etc/passwd) and [missing](/nonexistent_abs_path) and [win](\\\\etc\\\\passwd).\n",
        encoding="utf-8",
    )
    abs_res = doc_blade.handle_inspect({"sourcePath": str(abs_md)})
    assert abs_res["status"] == "FAIL", abs_res
    traversal_details = [f["detail"] for f in abs_res["findings"] if f["id"] == "DOC-LINK-TRAVERSAL"]
    assert len(traversal_details) == 3, abs_res
    assert all(f["severity"] == "blocking" for f in abs_res["findings"])

    # 3. Symlink inside doc root pointing outside doc root must fail with DOC-LINK-TRAVERSAL.
    sym_md = doc_dir / "sym.md"
    sym_md.write_text("# Sym\n\nSee [leak](leak.md).\n", encoding="utf-8")
    sym_res = doc_blade.handle_inspect({"sourcePath": str(sym_md)})
    assert sym_res["status"] == "FAIL", sym_res
    assert any(f["id"] == "DOC-LINK-TRAVERSAL" and f["severity"] == "blocking" for f in sym_res["findings"])


def test_music_score_set_tempo_bpm_validation(tmp_path: Path) -> None:
    score_json = tmp_path / "piece.score.json"
    score_json.write_text(
        json.dumps({"schemaVersion": "score-v1", "timing": {"bpm": 100}, "events": []}),
        encoding="utf-8",
    )
    mxml = tmp_path / "piece.musicxml"
    mxml.write_text(
        '<?xml version="1.0"?><score-partwise version="4.0"><part-list><score-part id="P1"/></part-list>'
        '<part id="P1"><measure number="1"><sound tempo="100"/></measure></part></score-partwise>',
        encoding="utf-8",
    )

    for artifact in (score_json, mxml):
        for bad_bpm in (0, False, True, 19, 301, "120", 120.5):
            try:
                score_blade.handle_edit({"sourcePath": str(artifact), "op": "setTempo", "bpm": bad_bpm})
            except score_blade.BladeError as exc:
                assert exc.code == "invalidRequest", (artifact.name, bad_bpm, exc)
                assert exc.exit_code == 2
            else:
                raise AssertionError(f"Expected BladeError for {artifact.name} with bpm={bad_bpm!r}")

        for good_bpm in (20, 300):
            res = score_blade.handle_edit({"sourcePath": str(artifact), "op": "setTempo", "bpm": good_bpm})
            assert res["ok"] and res["dryRun"] and not res["mutatedSource"]
            assert f"{good_bpm} BPM" in res["previewSummary"]

        default_res = score_blade.handle_edit({"sourcePath": str(artifact), "op": "setTempo"})
        assert default_res["ok"] and "120 BPM" in default_res["previewSummary"]


def test_python_template_cli_call_missing_or_malformed_args(tmp_path: Path) -> None:
    dest = tmp_path / "acme.pyargs"
    created = sdk.new_blade("acme.pyargs", dest_dir=dest, template="python")
    assert created["ok"], created

    cases = [
        ["--call"],
        ["--call", "--params", "{}"],
        ["--call", "match", "--params"],
        ["--call", "match", "--params", "{bad"],
        ["--call", "match", "--params", "[]"],
    ]
    for argv in cases:
        proc = subprocess.run(
            [sys.executable, "blade.py", *argv],
            cwd=str(dest),
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        assert proc.returncode == 2, (argv, proc.returncode, proc.stdout, proc.stderr)
        assert "Traceback" not in proc.stderr
        payload = json.loads(proc.stdout)
        assert payload["ok"] is False
        assert payload["code"] == "invalidRequest"


def test_rust_template_cli_call_malformed_params_and_missing_args(tmp_path: Path) -> None:
    dest = tmp_path / "acme.rsargs"
    created = sdk.new_blade("acme.rsargs", dest_dir=dest, template="rust")
    assert created["ok"], created

    build = subprocess.run(
        ["cargo", "build", "--release", "--offline", "--message-format=json"],
        cwd=str(dest),
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    assert build.returncode == 0, build.stderr

    bin_path: Path | None = None
    for line in build.stdout.splitlines():
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if msg.get("reason") == "compiler-artifact" and "bin" in (msg.get("target") or {}).get("kind", []):
            exe = msg.get("executable")
            if isinstance(exe, str) and Path(exe).is_file():
                bin_path = Path(exe)
    assert bin_path is not None and bin_path.is_file()

    cases = [
        ["--call"],
        ["--call", "--params", "{}"],
        ["--call", "match", "--params"],
        ["--call", "match", "--params", "{bad"],
        ["--call", "match", "--params", "[]"],
        ["--call", "match", "--params", "{} trailing"],
    ]
    for argv in cases:
        proc = subprocess.run(
            [str(bin_path), *argv],
            cwd=str(dest),
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        assert proc.returncode != 0, (argv, proc.stdout, proc.stderr)
        payload = json.loads(proc.stdout)
        assert payload["ok"] is False
        assert payload["code"] == "invalidRequest"


def test_swift_template_rejects_png_polyglot(tmp_path: Path) -> None:
    dest = tmp_path / "acme.swiftpoly"
    created = sdk.new_blade("acme.swiftpoly", dest_dir=dest, template="swift", faber_package=ROOT)
    assert created["ok"], created

    module_name = sdk._slug_to_pascal("acme.swiftpoly")
    pkg_text = (dest / "Package.swift").read_text(encoding="utf-8")
    pkg_text = pkg_text.replace(
        "    targets: [",
        f'    targets: [\n        .executableTarget(name: "PolyProbe", dependencies: ["{module_name}"]),',
    )
    (dest / "Package.swift").write_text(pkg_text, encoding="utf-8")

    probe_dir = dest / "Sources" / "PolyProbe"
    probe_dir.mkdir(parents=True, exist_ok=True)
    (probe_dir / "main.swift").write_text(
        f"""import Foundation
import {module_name}

let plugin = {module_name}()
for arg in CommandLine.arguments.dropFirst() {{
    let res = plugin.match(path: URL(fileURLWithPath: arg))
    print("\\(URL(fileURLWithPath: arg).lastPathComponent)=\\(res.matches)")
}}
""",
        encoding="utf-8",
    )

    valid_file = tmp_path / "valid.custom"
    valid_file.write_bytes(b"FABER-PLUGIN-V1\nclean\n")
    png_poly = tmp_path / "poly_png.custom"
    png_poly.write_bytes(b"FABER-PLUGIN-V1\x89PNG\r\n\x1a\nIHDR-no-null-bytes")
    pdf_poly = tmp_path / "poly_pdf.custom"
    pdf_poly.write_bytes(b"FABER-PLUGIN-V1%PDF-1.7\n")

    env = os.environ.copy()
    core_archive = sdk._resolve_faber_core_archive(ROOT)
    if not core_archive:
        bridge_target = tmp_path / "bridge-target"
        bridge_env = env.copy()
        bridge_env["CARGO_TARGET_DIR"] = str(bridge_target)
        bridge_build = subprocess.run(
            [
                "cargo",
                "build",
                "--release",
                "--offline",
                "--manifest-path",
                str(ROOT / "runtime" / "host-bridge" / "Cargo.toml"),
            ],
            cwd=str(ROOT),
            env=bridge_env,
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
        assert bridge_build.returncode == 0, bridge_build.stderr
        built_lib = bridge_target / "release" / "libfaber_host_bridge.a"
        assert built_lib.is_file()
        core_archive = str(built_lib)
    env["FABER_CORE_ARCHIVE"] = core_archive

    proc = subprocess.run(
        [
            "swift",
            "run",
            "--package-path",
            str(dest),
            "PolyProbe",
            str(valid_file),
            str(png_poly),
            str(pdf_poly),
        ],
        env=env,
        capture_output=True,
        text=True,
        timeout=240,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr + "\n" + proc.stdout
    lines = [line.strip() for line in proc.stdout.splitlines() if "=" in line]
    results = dict(line.split("=", 1) for line in lines)
    assert results.get("valid.custom") == "true", results
    assert results.get("poly_png.custom") == "false", results
    assert results.get("poly_pdf.custom") == "false", results
