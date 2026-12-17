from __future__ import annotations

import hashlib
import json
import shutil
from pathlib import Path

import pytest

from conformance import harvest

REPO_ROOT = Path(__file__).resolve().parents[2]


def maven(tmp_path: Path, release: str = "1.4.0", coordinate: str = "androidx.compose.material3:material3") -> Path:
    group, artifact = coordinate.split(":")
    xml = tmp_path / f"{artifact}.xml"
    xml.write_text(
        f"<metadata><groupId>{group}</groupId><artifactId>{artifact}</artifactId>"
        f"<versioning><latest>1.5.0-alpha01</latest><release>{release}</release></versioning></metadata>",
        encoding="utf-8",
    )
    return xml


@pytest.mark.parametrize("check", [True, False])
def test_no_sdk_evidence_is_unknown_even_with_valid_pins(check: bool, tmp_path: Path, capsys) -> None:
    out_file = tmp_path / "report.json"
    args = ["--stacks-dir", str(REPO_ROOT / "stacks"), "--out", str(out_file), "--json"]
    assert harvest.main(args + (["--check"] if check else [])) == 3
    payload = json.loads(capsys.readouterr().out)
    assert payload["status"] == "UNKNOWN"
    assert payload["mutatedLockfiles"] == []
    assert payload["proposalCount"] == 0
    assert payload["pinsChecked"] and not payload["coverage"]
    assert payload["findings"] and payload["remediation"]
    if check:
        assert payload["mode"] == "CHECK_DRY_RUN"
        assert not out_file.exists()
    else:
        assert json.loads(out_file.read_text()) == payload


@pytest.mark.parametrize("flag,content", [
    ("--gir", "<malformed"),
    ("--gir", "<repository/>"),
    ("--swiftinterface", "// no symbols or version evidence"),
    ("--mdn-bcd", "{}"),
    ("--mdn-bcd", "{bad json"),
    ("--maven", "<metadata/>"),
    ("--maven", None),
])
def test_partial_or_corrupt_inputs_override_drift(flag: str, content: str | None, tmp_path: Path, capsys) -> None:
    path = tmp_path / "bad"
    if content is not None:
        path.write_text(content)
    args = ["--maven", str(maven(tmp_path, "1.5.0")), flag, str(path), "--check", "--json"]
    assert harvest.main(args) == 3
    report = json.loads(capsys.readouterr().out)
    assert report["status"] == "UNKNOWN"
    assert report["proposalCount"] == 1
    assert str(path) in report["findings"][0]


@pytest.mark.parametrize("coordinate,version,key", [
    ("androidx.compose.material3:material3", "1.4.0", "material3"),
    ("androidx.compose:compose-bom", "2025.10.00", "compose-bom"),
    ("androidx.window:window", "1.4.0", "window"),
])
def test_maven_coordinate_normalization_is_clean_and_read_only(
    tmp_path: Path, capsys, coordinate: str, version: str, key: str,
) -> None:
    xml = maven(tmp_path, version, coordinate)
    out = tmp_path / "ignored.json"
    args = ["--maven", str(xml), "--source", "local", "--platform", "android", "--out", str(out), "--check", "--json"]
    assert harvest.main(args) == 0
    report = json.loads(capsys.readouterr().out)
    assert not out.exists()
    assert report["status"] == "CLEAN"
    assert report["proposals"] == []
    assert report["coverage"] == ["android"]
    assert report["sourceDigests"][str(xml)] == hashlib.sha256(xml.read_bytes()).hexdigest()
    assert report["harvested"]["maven"][0]["pinKey"] == key


def test_maven_drift_uses_lock_key_and_correct_exit(tmp_path: Path, capsys) -> None:
    path = maven(tmp_path, "1.5.1")
    args = ["--maven", str(path), "--json"]
    for flags, code in [([], 0), (["--check"], 2)]:
        assert harvest.main(args + flags) == code
        report = json.loads(capsys.readouterr().out)
        assert report["status"] == "DRIFT"
        assert report["proposals"] == [{
            "platform": "android", "field": "runtimePins.material3", "current": "1.4.0",
            "proposed": "1.5.1", "source": str(path), "kind": "maven-release-delta",
        }]


def test_missing_mapping_lock_and_requested_coverage_fail_closed(tmp_path: Path) -> None:
    path = maven(tmp_path)
    stacks = tmp_path / "stacks"
    shutil.copytree(REPO_ROOT / "stacks/android", stacks / "android")
    args = dict(stacks_dir=stacks, maven_paths=[path])
    for overrides in [{"platform": "all"}, {"source": "both"}, {"platform": "web"}, {"faber_lock_path": tmp_path / "absent"}]:
        assert harvest.harvest_specs(**args, **overrides)["status"] == "UNKNOWN"
    sources = stacks / "android/sources.json"
    sources.write_text(json.dumps({"pinKeyMap": {"androidx.compose.material3:material3": "window"}}))
    assert harvest.harvest_specs(**args)["harvested"]["maven"][0]["pinKey"] == "window"
    (stacks / "android/pins.lock.json").write_text("{")
    assert harvest.harvest_specs(**args)["status"] == "UNKNOWN"
    sources.write_text("{}")
    assert "pinKeyMap" in harvest.harvest_specs(**args)["findings"][0]


def test_availability_and_namespace_are_not_installed_versions(tmp_path: Path) -> None:
    swift = tmp_path / "SwiftUI.swiftinterface"
    swift.write_text("@available(macOS 99.0, iOS 78.1, *)\npublic struct Example {}")
    gir = tmp_path / "Gtk-4.0.gir"
    gir.write_text('<repository><namespace name="Gtk" version="4.0"/></repository>')
    report = harvest.harvest_specs(swiftinterface_paths=[swift], gir_paths=[gir])
    assert report["status"] == "CLEAN"
    assert report["coverage"] == ["ios", "linux", "macos"]
    assert not report["proposals"]
    module = report["harvested"]["swiftinterface"][0]
    assert module["maxPlatformVersions"] == {"macos": "99.0", "ios": "78.1"}
    assert module["sdkVersion"] is None
    assert report["harvested"]["gir"][0]["namespaces"] == [{"name": "Gtk", "version": "4.0"}]
    swift.write_text("// swift-module-flags: -target arm64-apple-macosx13.0 -target-sdk-version 27.1\n" + swift.read_text())
    report = harvest.harvest_specs(swiftinterface_paths=[swift])
    assert report["coverage"] == ["macos"]
    assert report["proposalCount"] == 1
    assert report["proposals"][0]["proposed"] == "27.1"


def test_scheduled_check_reads_sdk_settings_or_reports_unknown(tmp_path: Path, monkeypatch) -> None:
    def sdk_path(*args, **kwargs):
        return harvest.subprocess.CompletedProcess(args, 0, stdout=str(tmp_path))

    monkeypatch.setattr(harvest.subprocess, "run", sdk_path)
    assert harvest.harvest_specs(xcode_sdk="macosx")["status"] == "UNKNOWN"
    (tmp_path / "SDKSettings.json").write_text('{"Version":"26.0"}')
    module = tmp_path / "System/Library/Frameworks/SwiftUI.framework/Modules/SwiftUI.swiftmodule"
    module.mkdir(parents=True)
    (module / "arm64e-apple-macos.swiftinterface").write_text("@available(macOS 99.9, *)\npublic struct Example {}")
    report = harvest.harvest_specs(xcode_sdk="macosx", platform="macos")
    assert report["status"] == "CLEAN"
    assert report["coverage"] == ["macos"]
    assert report["harvested"]["swiftinterface"][0]["installedSDKVersion"] == "26.0"


def test_output_cannot_overwrite_inputs_or_pins(tmp_path: Path) -> None:
    sdk = maven(tmp_path)
    lock = tmp_path / "faber.lock.json"
    lock.write_text("{}")
    alias = tmp_path / "alias.json"
    alias.symlink_to(lock)
    malformed = tmp_path / "invalid.xml"
    malformed.write_text("<metadata")
    for out in [sdk, lock, alias, malformed]:
        original = out.read_bytes()
        with pytest.raises(SystemExit) as exc:
            harvest.main(["--maven", str(sdk), "--maven", str(malformed), "--out", str(out)])
        assert exc.value.code == 2
        assert out.read_bytes() == original
