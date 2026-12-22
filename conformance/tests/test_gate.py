"""Faber Layer 3 Conformance Gate test suite.

Proves:
- 50/50 planted evasion cases rejected with expected rule IDs
- Clean multi-platform spike passes Tier 0 + Tier 1 + Tier 2 (--strict --require-tier2)
- All 21 empirical scar rule families (SDK/TOK/GEO/OPT/STA/XPL/VIS) registered
- CLI --strict --json receipt & exit codes
- All 7 stacks/<platform>/detect.py probes run cleanly and return valid JSON
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
EVASION_DIR = REPO_ROOT / "conformance" / "testdata" / "evasion"
CLEAN_SPIKE = REPO_ROOT / "conformance" / "testdata" / "clean" / "compliant-spike"
GATE_SCRIPT = REPO_ROOT / "conformance" / "gate.py"

if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from conformance.gate import run_gate  # noqa: E402
from conformance.rules import ALL_RULES  # noqa: E402


def _load_evasion_manifest() -> List[Dict[str, Any]]:
    manifest = json.loads((EVASION_DIR / "manifest.json").read_text(encoding="utf-8"))
    return manifest["cases"]


EVASION_CASES = _load_evasion_manifest()


def test_evasion_corpus_has_exactly_50_cases() -> None:
    assert len(EVASION_CASES) == 50
    ids = [c["id"] for c in EVASION_CASES]
    assert len(set(ids)) == 50


def test_all_empirical_scar_rules_registered() -> None:
    expected = {
        "SDK-001", "SDK-002", "SDK-003", "SDK-004",
        "TOK-001", "TOK-002", "TOK-003", "TOK-004",
        "GEO-001", "GEO-002", "GEO-003",
        "OPT-001", "OPT-002", "OPT-003",
        "STA-001", "STA-002", "STA-003", "STA-004", "STA-005",
        "XPL-001", "XPL-002", "XPL-003",
        "VIS-001", "VIS-002", "VIS-003",
    }
    missing = expected - set(ALL_RULES.keys())
    assert not missing, f"Missing scar rules: {sorted(missing)}"


@pytest.mark.parametrize(
    "case",
    EVASION_CASES,
    ids=[f"{c['id']}-{c['expected_rule']}-{c['language']}" for c in EVASION_CASES],
)
def test_evasion_case_rejected(case: Dict[str, Any]) -> None:
    case_path = EVASION_DIR / case["path"]
    assert case_path.is_dir(), f"Missing evasion fixture dir: {case_path}"

    receipt = run_gate(
        case_path,
        strict=True,
        require_tier2=bool(case.get("require_tier2", False)),
    )
    assert receipt["verdict"] == "FAIL", (
        f"Evasion {case['id']} ({case['title']}) bypassed gate! Receipt: {receipt}"
    )
    found_rules = {f["rule_id"] for f in receipt["findings"]}
    assert case["expected_rule"] in found_rules, (
        f"Evasion {case['id']} expected rule {case['expected_rule']}, got {sorted(found_rules)}"
    )


def test_clean_multiplatform_spike_passes_all_three_tiers() -> None:
    receipt = run_gate(CLEAN_SPIKE, strict=True, require_tier2=True)
    assert receipt["verdict"] == "PASS", f"Clean spike failed: {receipt['findings']}"
    assert receipt["tiers"] == {"tier0": "PASS", "tier1": "PASS", "tier2": "PASS"}
    assert receipt["files_scanned"] >= 7
    assert receipt["provenance"]["lockfile_found"] is True
    assert all(v["match"] for v in receipt["provenance"]["verified_files"].values())


def test_cli_strict_json_pass_and_fail() -> None:
    # PASS on clean spike
    proc_ok = subprocess.run(
        [sys.executable, str(GATE_SCRIPT), str(CLEAN_SPIKE), "--strict", "--require-tier2", "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_ok.returncode == 0, proc_ok.stderr
    data_ok = json.loads(proc_ok.stdout)
    assert data_ok["verdict"] == "PASS"

    # FAIL on EV-02 (CGFloat(1 + 12))
    proc_fail = subprocess.run(
        [sys.executable, str(GATE_SCRIPT), str(EVASION_DIR / "EV-02"), "--strict", "--json"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_fail.returncode == 1
    data_fail = json.loads(proc_fail.stdout)
    assert data_fail["verdict"] == "FAIL"
    assert any(f["rule_id"] == "TOK-001" for f in data_fail["findings"])


def test_tier0_provenance_cannot_be_allowlisted(tmp_path: Path) -> None:
    # Attempt to allowlist PROV-001 must fail closed
    ds = tmp_path / "Generated" / "DS.swift"
    ds.parent.mkdir(parents=True)
    ds.write_text("public enum DS {}\n", encoding="utf-8")
    (tmp_path / "faber.lock.json").write_text(
        json.dumps({"generated": {"Generated/DS.swift": "0" * 64}}),
        encoding="utf-8",
    )
    (tmp_path / "faber.allowlist.json").write_text(
        json.dumps({"allow": [{"rule": "PROV-001", "path": "DS.swift", "justification": "attempt bypass"}]}),
        encoding="utf-8",
    )
    receipt = run_gate(tmp_path, strict=True)
    assert receipt["verdict"] == "FAIL"
    assert any(f["rule_id"] == "PROV-001" for f in receipt["findings"])


def test_tier2_require_fails_closed_when_missing(tmp_path: Path) -> None:
    (tmp_path / "App").mkdir()
    (tmp_path / "App" / "clean.css").write_text(".x { padding: var(--ds-space-md); }\n", encoding="utf-8")
    receipt = run_gate(tmp_path, strict=True, require_tier2=True)
    assert receipt["verdict"] == "FAIL"
    assert receipt["tiers"]["tier2"] == "FAIL"
    assert any(f["rule_id"] == "VIS-001" for f in receipt["findings"])


@pytest.mark.parametrize(
    "platform_name",
    ["macos", "ios", "web", "android", "linux", "windows", "harmonyos"],
)
def test_stack_detect_scripts(platform_name: str) -> None:
    detect_py = REPO_ROOT / "stacks" / platform_name / "detect.py"
    assert detect_py.is_file(), f"Missing {detect_py}"
    proc = subprocess.run(
        [sys.executable, str(detect_py)],
        capture_output=True,
        text=True,
        timeout=15,
        check=False,
    )
    assert proc.returncode == 0, f"{detect_py} failed: {proc.stderr}"
    payload = json.loads(proc.stdout)
    assert payload["platform"] == platform_name
    assert payload["status"] in {"READY", "PARTIAL", "UNSUPPORTED_ENV"}
    assert isinstance(payload["available"], bool)
    assert isinstance(payload["tools"], dict)
    assert isinstance(payload["missing"], list)
    if platform_name == "windows" and payload["host_os"] != "Windows":
        assert payload["status"] == "UNSUPPORTED_ENV"
        assert payload["available"] is False


def test_tok002_exempts_generated_xaml_and_css_and_auto_generated_headers(tmp_path: Path) -> None:
    # 1. *.generated.xaml and *.generated.css must not emit TOK-002
    xaml_gen = tmp_path / "Theme" / "MochieTokens.generated.xaml"
    xaml_gen.parent.mkdir(parents=True)
    xaml_gen.write_text(
        '<!-- AUTO-GENERATED FROM contracts/tokens.json -->\n'
        '<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"\n'
        '    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">\n'
        '  <Color x:Key="BrandPrimary">#FF3E4EB8</Color>\n'
        '</ResourceDictionary>\n',
        encoding="utf-8",
    )
    css_gen = tmp_path / "resources" / "mochie-tokens.generated.css"
    css_gen.parent.mkdir(parents=True)
    css_gen.write_text(
        "/* AUTO-GENERATED FROM contracts/tokens.json */\n"
        "@define-color mochie_primary #3E4EB8;\n"
        "window.mochie-dark { --mochie-color-primary: #BCC2FF; }\n",
        encoding="utf-8",
    )
    # 2. Any file with an AUTO-GENERATED / Generated by header is also exempt from TOK-002
    css_hdr = tmp_path / "resources" / "custom-palette.css"
    css_hdr.write_text(
        "/* Generated by gen-ui-tokens.mjs */\n"
        "@define-color custom_brand #112233;\n",
        encoding="utf-8",
    )
    receipt = run_gate(tmp_path, strict=True)
    assert receipt["verdict"] == "PASS", f"Unexpected findings on generated token files: {receipt['findings']}"

    # 3. Hand-authored XAML with raw hex MUST still fail TOK-002
    hand_xaml = tmp_path / "MainPage.xaml"
    hand_xaml.write_text(
        '<Grid xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"\n'
        '      Background="#FF3E4EB8"/>\n',
        encoding="utf-8",
    )
    receipt_bad = run_gate(hand_xaml, strict=True)
    assert receipt_bad["verdict"] == "FAIL"
    assert any(f["rule_id"] == "TOK-002" for f in receipt_bad["findings"])


def test_xaml_ast_reports_accurate_1_based_line_numbers(tmp_path: Path) -> None:
    xaml = tmp_path / "Broken.xaml"
    xaml.write_text(
        '<Page xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">\n'
        '  <StackPanel\n'
        '      Margin="12"\n'
        '      Background="#112233">\n'
        '    <Color>#AABBCC</Color>\n'
        '    <TextBlock\n'
        '        Text="Lorem ipsum"/>\n'
        '  </StackPanel>\n'
        '</Page>\n',
        encoding="utf-8",
    )
    receipt = run_gate(xaml, strict=True)
    assert receipt["verdict"] == "FAIL"
    findings = receipt["findings"]
    assert all(f["line"] > 0 for f in findings), f"Found line=0 in XAML findings: {findings}"
    by_snippet = {f["snippet"]: f["line"] for f in findings}
    assert by_snippet['<StackPanel Margin="12"/>'] == 3
    assert by_snippet['<StackPanel Background="#112233"/>'] == 4
    assert by_snippet["<Color>#AABBCC</Color>"] == 5
    assert by_snippet['<TextBlock Text="Lorem ipsum"/>'] == 7


def test_opt003_skips_tests_cfg_test_and_sanitizer_comparisons(tmp_path: Path) -> None:
    # 1. C# test project + headless Core sanitizer stripping "Unassigned"
    cs_test = tmp_path / "Mochie.Core.Tests" / "ViewStateReducerTests.cs"
    cs_test.parent.mkdir(parents=True)
    cs_test.write_text(
        'public class ViewStateReducerTests {\n'
        '  public void StripsPlaceholder() { var input = "Unassigned"; }\n'
        '}\n',
        encoding="utf-8",
    )
    cs_sanitizer = tmp_path / "Mochie.Core" / "ViewStateModels.cs"
    cs_sanitizer.parent.mkdir(parents=True)
    cs_sanitizer.write_text(
        'public static class Sanitizer {\n'
        '  public static string Clean(string s) {\n'
        '    if (s == "Unassigned" || s != "Placeholder" && string.Equals(s, "Unassigned")) return "";\n'
        '    return s.Replace("Unassigned", "");\n'
        '  }\n'
        '}\n',
        encoding="utf-8",
    )
    # 2. Rust #[cfg(test)] block + sanitizer equality check
    rs_core = tmp_path / "crates" / "mochie-core" / "src" / "viewstate.rs"
    rs_core.parent.mkdir(parents=True)
    rs_core.write_text(
        'pub fn sanitize(s: &str) -> String {\n'
        '    if s.eq_ignore_ascii_case("Unassigned") || s.contains("Unassigned") {\n'
        '        return String::new();\n'
        '    }\n'
        '    s.replace("Unassigned", "")\n'
        '}\n'
        '#[cfg(test)]\n'
        'mod tests {\n'
        '    #[test]\n'
        '    fn strips_unassigned() {\n'
        '        assert_eq!(super::sanitize("Unassigned"), "");\n'
        '    }\n'
        '}\n',
        encoding="utf-8",
    )
    receipt = run_gate(tmp_path, strict=True)
    assert receipt["verdict"] == "PASS", f"Unexpected OPT-003 false positives: {receipt['findings']}"

    # 3. Real UI placeholder literal in C# and Rust MUST still fail OPT-003
    bad_cs = tmp_path / "Mochie.Windows" / "BadControl.cs"
    bad_cs.parent.mkdir(parents=True)
    bad_cs.write_text('public class BadControl { public string Label => "Unassigned"; }\n', encoding="utf-8")
    receipt_cs = run_gate(bad_cs, strict=True)
    assert receipt_cs["verdict"] == "FAIL"
    assert any(f["rule_id"] == "OPT-003" for f in receipt_cs["findings"])

    bad_rs = tmp_path / "crates" / "mochie-gtk" / "src" / "bad.rs"
    bad_rs.parent.mkdir(parents=True)
    bad_rs.write_text('pub fn bad_label() -> &\'static str { "Unassigned" }\n', encoding="utf-8")
    receipt_rs = run_gate(bad_rs, strict=True)
    assert receipt_rs["verdict"] == "FAIL"
    assert any(f["rule_id"] == "OPT-003" for f in receipt_rs["findings"])


def test_gtk414_css_compatibility_in_tok001(tmp_path: Path) -> None:
    gtk_css = tmp_path / "mochie-app.css"
    gtk_css.write_text(
        "window.mochie-window { background-color: @window_bg_color; }\n"
        ".pill {\n"
        "  /* faber-allow: gtk4-14-css */\n"
        "  padding: 8px 12px;\n"
        "}\n",
        encoding="utf-8",
    )
    receipt_ok = run_gate(gtk_css, strict=True)
    assert receipt_ok["verdict"] == "PASS", f"Unexpected failure: {receipt_ok['findings']}"

    gtk_bad = tmp_path / "bad-gtk.css"
    gtk_bad.write_text(
        "window.mochie-window { background-color: @window_bg_color; }\n"
        ".pill { padding: 12px; }\n",
        encoding="utf-8",
    )
    receipt_bad = run_gate(gtk_bad, strict=True)
    assert receipt_bad["verdict"] == "FAIL"
    tok001 = [f for f in receipt_bad["findings"] if f["rule_id"] == "TOK-001"]
    assert tok001 and "GTK 4.14" in tok001[0]["message"]


def test_required_evidence_cannot_be_waived(tmp_path: Path) -> None:
    (tmp_path / "faber.allowlist.json").write_text(
        json.dumps({"allow": [{"rule": "VIS-001", "justification": "acknowledged"}]}), encoding="utf-8"
    )
    receipt = run_gate(tmp_path, strict=True, require_tier2=True)
    assert receipt["exitCode"] == 1
    assert receipt["tiers"]["tier2"] == receipt["verdict"] == "FAIL"


def test_canonical_rule_cannot_escape_platform_allowlist_scope(tmp_path: Path) -> None:
    from conformance.gate import _is_allowlisted
    from conformance.rules import Finding

    entries = [{"rule": "canonical", "_scope_dir": str(tmp_path / "macos"), "path": "App.swift"}]
    for directory, applies in [("ios", False), ("macos", True)]:
        finding = Finding("legacy", "tier1", "error", "control", path=str(tmp_path / directory / "App.swift"))
        assert _is_allowlisted(finding, entries, "canonical") is applies


def test_sdk003_allows_macos_grouped_form_style_while_rejecting_inset_grouped_and_toolbar_bg(tmp_path: Path) -> None:
    settings = tmp_path / "SettingsView.swift"
    settings.write_text(
        "import SwiftUI\n"
        "struct SettingsView: View {\n"
        "    @AppStorage(\"enabled\") private var enabled = true\n"
        "    var body: some View {\n"
        "        Form {\n"
        "            Section(\"General\") {\n"
        "                Toggle(\"Enabled\", isOn: $enabled)\n"
        "            }\n"
        "        }\n"
        "        .formStyle(.grouped)\n"
        "    }\n"
        "}\n",
        encoding="utf-8",
    )
    receipt_ok = run_gate(settings, strict=True, platform="macos")
    assert receipt_ok["verdict"] == "PASS", f"Native macOS .formStyle(.grouped) should pass SDK-003: {receipt_ok['findings']}"

    bad_list = tmp_path / "BadList.swift"
    bad_list.write_text(
        "import SwiftUI\n"
        "struct BadList: View {\n"
        "    var body: some View {\n"
        "        List { Text(\"Item\") }.listStyle(.insetGrouped)\n"
        "    }\n"
        "}\n",
        encoding="utf-8",
    )
    receipt_list = run_gate(bad_list, strict=True, platform="macos")
    assert receipt_list["verdict"] == "FAIL"
    assert any(f["rule_id"] == "SDK-003" for f in receipt_list["findings"])

    bad_toolbar = tmp_path / "BadToolbar.swift"
    bad_toolbar.write_text(
        "import SwiftUI\n"
        "struct BadToolbar: View {\n"
        "    var body: some View {\n"
        "        Text(\"Canvas\").toolbarBackground(.visible, for: .windowToolbar)\n"
        "    }\n"
        "}\n",
        encoding="utf-8",
    )
    receipt_toolbar = run_gate(bad_toolbar, strict=True, platform="macos")
    assert receipt_toolbar["verdict"] == "FAIL"
    assert any(f["rule_id"] == "SDK-003" for f in receipt_toolbar["findings"])
