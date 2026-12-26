"""Unit tests for CARGO_TARGET_DIR subpath safety validation in conformance/blades/sdk.py."""
from pathlib import Path
import tempfile

from conformance.blades.sdk import _validate_cargo_target_artifact


def test_cargo_target_artifact_accepts_valid_release_binary() -> None:
    with tempfile.TemporaryDirectory() as raw_tmp:
        tmp = Path(raw_tmp).resolve()
        target_dir = tmp / "cargo-target"
        rel_bin = target_dir / "release" / "demo-blade"
        rel_bin.parent.mkdir(parents=True)
        rel_bin.write_bytes(b"bin")
        ok, err = _validate_cargo_target_artifact(
            built_path=rel_bin.resolve(),
            expected_bin="demo-blade",
            raw_target_dir=str(target_dir),
            blade_dir=tmp / "blade",
        )
        assert ok is True, err


def test_cargo_target_artifact_accepts_cross_triple_release_binary() -> None:
    with tempfile.TemporaryDirectory() as raw_tmp:
        tmp = Path(raw_tmp).resolve()
        target_dir = tmp / "cargo-target"
        rel_bin = target_dir / "aarch64-apple-darwin" / "release" / "demo-blade"
        rel_bin.parent.mkdir(parents=True)
        rel_bin.write_bytes(b"bin")
        ok, err = _validate_cargo_target_artifact(
            built_path=rel_bin.resolve(),
            expected_bin="demo-blade",
            raw_target_dir=str(target_dir),
            blade_dir=tmp / "blade",
        )
        assert ok is True, err


def test_cargo_target_artifact_rejects_escape_symlink_and_wrong_dir() -> None:
    with tempfile.TemporaryDirectory() as raw_tmp:
        tmp = Path(raw_tmp).resolve()
        target_dir = tmp / "cargo-target"
        (target_dir / "release").mkdir(parents=True)
        outside = tmp / "evil-blade"
        outside.write_bytes(b"evil")

        # Direct escape
        ok, err = _validate_cargo_target_artifact(
            built_path=outside.resolve(),
            expected_bin="evil-blade",
            raw_target_dir=str(target_dir),
            blade_dir=tmp / "blade",
        )
        assert not ok and "escapes" in err

        # Symlink escape resolved before check
        link = target_dir / "release" / "demo-blade"
        link.symlink_to(outside)
        ok, err = _validate_cargo_target_artifact(
            built_path=link.resolve(),
            expected_bin="demo-blade",
            raw_target_dir=str(target_dir),
            blade_dir=tmp / "blade",
        )
        assert not ok and "escapes" in err

        # Debug binary rejected
        dbg = target_dir / "debug" / "demo-blade"
        dbg.parent.mkdir(parents=True)
        dbg.write_bytes(b"dbg")
        ok, err = _validate_cargo_target_artifact(
            built_path=dbg.resolve(),
            expected_bin="demo-blade",
            raw_target_dir=str(target_dir),
            blade_dir=tmp / "blade",
        )
        assert not ok and "release" in err

        # Nested unrelated directories under release/ rejected
        for bad_rel in (("release", "debug", "demo-blade"), ("release", "deps", "demo-blade")):
            nested = target_dir.joinpath(*bad_rel)
            nested.parent.mkdir(parents=True, exist_ok=True)
            nested.write_bytes(b"nested")
            ok, err = _validate_cargo_target_artifact(
                built_path=nested.resolve(),
                expected_bin="demo-blade",
                raw_target_dir=str(target_dir),
                blade_dir=tmp / "blade",
            )
            assert not ok and "release" in err

        # NUL byte rejected
        ok, err = _validate_cargo_target_artifact(
            built_path=dbg.resolve(),
            expected_bin="demo-blade",
            raw_target_dir=f"{target_dir}\x00bad",
            blade_dir=tmp / "blade",
        )
        assert not ok and "NUL" in err
