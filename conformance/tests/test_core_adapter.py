"""Installed and portable Python transports resolve the matching Rust binary."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

import pytest

from conformance import core_adapter


ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture(scope="module")
def helper():
    output = subprocess.check_output([
        "cargo", "build", "--manifest-path", str(ROOT / "core/conformance/Cargo.toml"),
        "--frozen", "--message-format=json", "--bin", "faber-conformance",
    ], text=True)
    return next(Path(item["executable"]) for item in map(json.loads, output.splitlines())
                if item.get("executable") and item["target"]["name"] == "faber-conformance")


@pytest.mark.parametrize(("folder", "binary"), [
    ("Contents/Resources", "Contents/Helpers/faber-conformance-dev"),
    ("share/faber", "bin/faber-conformance"),
    ("share/faber-dev", "bin/faber-conformance-dev"),
    ("portable", "portable/faber-conformance"),
])
def test_packaged_no_build_toolchain(tmp_path, helper, folder, binary):
    root, tool = tmp_path / folder, tmp_path / binary
    (root / "conformance").mkdir(parents=True)
    tool.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(helper, tool)
    shutil.copy2(ROOT / "conformance/core_adapter.py", root / "conformance")
    shutil.copytree(ROOT / "stacks/web", root / "stacks/web")
    shutil.copy2(ROOT / "stacks/stack_adapter.py", root / "stacks")
    env = dict(os.environ, PATH="", PYTHONPATH="")
    result = subprocess.check_output([sys.executable, "stacks/web/detect.py"], cwd=root, env=env, text=True)
    assert json.loads(result)["status"] == "UNSUPPORTED_ENV"
    script = "from core_adapter import evaluate; print(evaluate('combine',0,0,0,1,1))"
    assert subprocess.check_output([sys.executable, "-c", script], cwd=root / "conformance",
                                   env=env, text=True).strip() == "4"


def test_missing_core_does_not_report_ready(tmp_path):
    with pytest.raises(FileNotFoundError):
        core_adapter.command(tmp_path)


def test_grader_persistent_transport():
    assert core_adapter.evaluate("luminance", 255, 255, 255) == 1
    with pytest.raises(ValueError):
        core_adapter.evaluate("unknown")
    assert core_adapter.evaluate("distance", 13, 6, 12) == 4


@pytest.mark.parametrize("broken_rlib", [False, True])
def test_stale_source_binary_rebuilds_in_isolation(tmp_path, monkeypatch, helper, broken_rlib):
    manifest = tmp_path / "core/conformance/Cargo.toml"
    manifest.parent.mkdir(parents=True)
    manifest.touch()
    calls = []

    def build(path, *extra):
        assert path == manifest
        calls.append(extra)
        if broken_rlib and not extra:
            raise subprocess.CalledProcessError(101, "cargo", stderr="missing module")
        if extra:
            return helper
        stale = tmp_path / "stale-binary"
        stale.write_bytes(b"unsupported executable")
        return stale

    monkeypatch.setenv("HOME", str(tmp_path / "empty-home"))
    monkeypatch.delenv("FABER_CONFORMANCE_BIN", raising=False)
    monkeypatch.setenv("FABER_ALLOW_RUNTIME_CARGO_BUILD", "1")
    monkeypatch.setattr(core_adapter, "_build", build)
    snapshot = Path(core_adapter.command(tmp_path)[0])
    assert snapshot.parent.name == hashlib.sha256(helper.read_bytes()).hexdigest()
    assert snapshot.read_bytes() == helper.read_bytes()
    assert len(calls) == 2 and calls[0] == ()
    assert calls[1][0] == "--target-dir"
    target = Path(calls[1][1])
    assert target.parent == tmp_path / "core/target"
    assert target.name.startswith(f"conformance-{core_adapter._PROTOCOL}-")
    source = manifest.parent / "src/lib.rs"
    source.parent.mkdir()
    source.write_text("pub mod registry;")
    core_adapter.command.cache_clear()
    core_adapter.command(tmp_path)
    assert Path(calls[-1][1]) != target


def test_incompatible_package_never_builds(tmp_path, monkeypatch):
    monkeypatch.setattr(core_adapter, "_packaged", lambda root: tmp_path / "stale-binary")
    monkeypatch.setattr(core_adapter, "_build", lambda *_: pytest.fail("unexpected Cargo build"))
    with pytest.raises(RuntimeError, match="expected protocol"):
        core_adapter.command(tmp_path)

def test_worker_survives_concurrent_relink(tmp_path, helper, monkeypatch):
    manifest = tmp_path / "core/conformance/Cargo.toml"
    manifest.parent.mkdir(parents=True)
    manifest.touch()
    artifact = tmp_path / helper.name
    calls = []

    def relink(*_args):
        calls.append(True)
        if len(calls) > 1:
            shutil.copy2(helper, artifact)
        return artifact

    monkeypatch.setenv("HOME", str(tmp_path / "empty-home"))
    monkeypatch.delenv("FABER_CONFORMANCE_BIN", raising=False)
    monkeypatch.setenv("FABER_ALLOW_RUNTIME_CARGO_BUILD", "1")
    monkeypatch.setattr(core_adapter, "_build", relink)
    command = core_adapter.command(tmp_path)
    assert len(calls) == 2
    artifact.unlink()
    response = subprocess.check_output([*command, "grade", "--json"], text=True,
                                       input="test-file 1 0 0 0\n")
    assert json.loads(response) is True


def test_prebuilt_binary_used_without_runtime_cargo_build(tmp_path, helper, monkeypatch):
    manifest = tmp_path / "core/conformance/Cargo.toml"
    manifest.parent.mkdir(parents=True)
    manifest.touch()
    prebuilt = tmp_path / "core/target/debug/faber-conformance"
    prebuilt.parent.mkdir(parents=True)
    shutil.copy2(helper, prebuilt)
    monkeypatch.delenv("FABER_CONFORMANCE_BIN", raising=False)
    monkeypatch.delenv("FABER_ALLOW_RUNTIME_CARGO_BUILD", raising=False)
    monkeypatch.setattr(core_adapter, "_build", lambda *_: pytest.fail("unexpected Cargo build"))
    core_adapter.command.cache_clear()
    assert core_adapter.command(tmp_path) == (str(prebuilt),)


def test_missing_prebuilt_refuses_runtime_cargo_build_by_default(tmp_path, monkeypatch):
    manifest = tmp_path / "core/conformance/Cargo.toml"
    manifest.parent.mkdir(parents=True)
    manifest.touch()
    monkeypatch.setenv("HOME", str(tmp_path / "empty-home"))
    monkeypatch.delenv("FABER_CONFORMANCE_BIN", raising=False)
    monkeypatch.delenv("FABER_ALLOW_RUNTIME_CARGO_BUILD", raising=False)
    monkeypatch.setattr(core_adapter, "_build", lambda *_: pytest.fail("unexpected Cargo build"))
    core_adapter.command.cache_clear()
    with pytest.raises(FileNotFoundError, match="FABER_ALLOW_RUNTIME_CARGO_BUILD"):
        core_adapter.command(tmp_path)
