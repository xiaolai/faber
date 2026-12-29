"""Wave 0 tests: faber.yaml token_prefixes across all 7 analyzers, epistemic honesty & suppression ratchet."""

from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from conformance.analyzers import (
    analyze_arkts,
    analyze_csharp,
    analyze_css,
    analyze_kotlin,
    analyze_rust,
    analyze_swift,
    analyze_ts_html,
    analyze_xaml,
)
from conformance.analyzers.common import load_faber_yaml_config, resolve_token_prefixes
from conformance.audit import main as audit_main, run_unified_audit
from conformance.gate import run_gate


def test_load_faber_yaml_config_parses_prefixes_and_suppression_budget(tmp_path: Path) -> None:
    (tmp_path / "faber.yaml").write_text(
        """
version: 1
project: { id: demo, name: Demo }
token_prefixes:
  - "ScenaTokens."
  - "ClavigerSpace"
tokenPrefixes:
  - "LegacyPrefix."
tokens:
  prefixes:
    - "SharedTokens."
    - "ScenaTokens."
  byPlatform:
    macos:
      - "MacOnlyTokens."
    harmonyos:
      - "HarmonyTokens."
audit:
  max_suppressions: 7
""",
        encoding="utf-8",
    )
    cfg = load_faber_yaml_config(tmp_path)
    assert cfg["token_prefixes"] == [
        "ScenaTokens.",
        "ClavigerSpace",
        "LegacyPrefix.",
        "SharedTokens.",
    ]
    assert resolve_token_prefixes(cfg, "macos") == (
        "ScenaTokens.",
        "ClavigerSpace",
        "LegacyPrefix.",
        "SharedTokens.",
        "MacOnlyTokens.",
    )
    assert resolve_token_prefixes(cfg, "harmony") == (
        "ScenaTokens.",
        "ClavigerSpace",
        "LegacyPrefix.",
        "SharedTokens.",
        "HarmonyTokens.",
    )
    assert cfg["max_suppressions"] == 7


def test_load_faber_yaml_config_supports_top_level_max_suppressions_zero(tmp_path: Path) -> None:
    (tmp_path / "faber.yaml").write_text(
        "version: 1\nmaxSuppressions: 0\n",
        encoding="utf-8",
    )
    cfg = load_faber_yaml_config(tmp_path)
    assert cfg["max_suppressions"] == 0


def test_all_seven_analyzers_honor_extra_token_prefixes(tmp_path: Path) -> None:
    # 1. Swift (including a declared *Metrics. prefix, local *Size binding, and token arithmetic guard)
    swift_src = """
import SwiftUI
struct StudioMetrics {
    static let pad: CGFloat = 12
}
struct DemoView: View {
    var body: some View {
        let cardSize: CGFloat = ScenaTokens.Size.card
        VStack(spacing: ScenaTokens.Space.md) {
            Text("Hi").padding(StudioMetrics.pad).frame(width: cardSize)
        }
    }
}
"""
    assert [f for f in analyze_swift(tmp_path / "DemoView.swift", swift_src) if f.rule_id == "TOK-001"]
    assert not [
        f
        for f in analyze_swift(
            tmp_path / "DemoView.swift",
            swift_src,
            extra_token_prefixes=("ScenaTokens", "StudioMetrics."),
        )
        if f.rule_id == "TOK-001"
    ]
    swift_arith = "import SwiftUI\nstruct V: View { var body: some View { Text(\"x\").padding(ScenaTokens.Space.md + 4) } }\n"
    assert [
        f
        for f in analyze_swift(tmp_path / "Arith.swift", swift_arith, extra_token_prefixes=("ScenaTokens",))
        if f.rule_id == "TOK-001"
    ]

    # 2. Kotlin
    kt_src = "import androidx.compose.foundation.layout.padding\n@Composable fun C() { Modifier.padding(ClavigerTokens.spaceMd) }\n"
    assert [f for f in analyze_kotlin(tmp_path / "C.kt", kt_src, extra_token_prefixes=("ClavigerTokens.",)) if f.rule_id == "TOK-001"] == []
    kt_arith = "import androidx.compose.foundation.layout.padding\n@Composable fun C() { Modifier.padding(ClavigerTokens.spaceMd + 4.dp) }\n"
    assert [f for f in analyze_kotlin(tmp_path / "CA.kt", kt_arith, extra_token_prefixes=("ClavigerTokens.",)) if f.rule_id == "TOK-001"]

    # 3. Rust
    rs_src = "fn build() { widget.margin_top(claviger_tokens::SPACE_MD); }\n"
    assert not [f for f in analyze_rust(tmp_path / "ui.rs", rs_src, extra_token_prefixes=("claviger_tokens::",)) if f.rule_id == "TOK-001"]
    rs_arith = "fn build() { widget.margin_top(claviger_tokens::SPACE_MD + 4); }\n"
    assert [f for f in analyze_rust(tmp_path / "uia.rs", rs_arith, extra_token_prefixes=("claviger_tokens::",)) if f.rule_id == "TOK-001"]

    # 4. ArkTS
    ets_src = "@Component struct P { build() { Column({ space: ClavigerTokens.spaceMd }) {} } }\n"
    assert not [f for f in analyze_arkts(tmp_path / "P.ets", ets_src, extra_token_prefixes=("ClavigerTokens.",)) if f.rule_id == "TOK-001"]
    ets_arith = "@Component struct P { build() { Column({ space: ClavigerTokens.spaceMd + 4 }) {} } }\n"
    assert [f for f in analyze_arkts(tmp_path / "PA.ets", ets_arith, extra_token_prefixes=("ClavigerTokens.",)) if f.rule_id == "TOK-001"]

    # 5. XAML (ClavigerSpace* tokens via StaticResource, ThemeResource, or direct key; fail without prefix or with raw padding)
    xaml_src = """<Page xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
  <StackPanel Padding="{StaticResource ClavigerSpaceMd}" Margin="{ThemeResource ClavigerSpaceSm}" Spacing="ClavigerSpaceXs" Background="ClavigerSpace#112233" />
</Page>"""
    assert [f for f in analyze_xaml(tmp_path / "View.xaml", xaml_src) if f.rule_id == "TOK-002"]
    assert not analyze_xaml(tmp_path / "View.xaml", xaml_src, extra_token_prefixes=("ClavigerSpace",))
    xaml_raw = """<Page xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
  <StackPanel Padding="12" />
</Page>"""
    assert [f for f in analyze_xaml(tmp_path / "Raw.xaml", xaml_raw, extra_token_prefixes=("ClavigerSpace",)) if f.rule_id == "TOK-001"]

    # 6. C# (declared token callee passes while failing without prefix; conditional Color.FromArgb still fails!)
    cs_src = "class V { object c = ClavigerTokens.Color.FromArgb(255, 10, 20, 30); }"
    assert [f for f in analyze_csharp(tmp_path / "V.cs", cs_src) if f.rule_id == "TOK-002"]
    assert not [f for f in analyze_csharp(tmp_path / "V.cs", cs_src, extra_token_prefixes=("ClavigerTokens.",)) if f.rule_id == "TOK-002"]
    cs_cond = "class V { object c = ClavigerTokens.IsDark ? Color.FromArgb(255, 10, 20, 30) : Colors.White; }"
    assert [f for f in analyze_csharp(tmp_path / "Cond.cs", cs_cond, extra_token_prefixes=("ClavigerTokens.",)) if f.rule_id == "TOK-002"]
    cs_raw = "class V { object c = Color.FromArgb(255, 10, 20, 30); }"
    assert [f for f in analyze_csharp(tmp_path / "Raw.cs", cs_raw, extra_token_prefixes=("ClavigerTokens.",)) if f.rule_id == "TOK-002"]

    # 7. Web (CSS + TSX) & Rust embedded GTK CSS (non-root custom property requires declared token prefix)
    css_src = '.panel { --claviger-bg: #111111; } .card { padding: var(--claviger-space-md); }'
    assert [f for f in analyze_css(tmp_path / "app.css", css_src) if f.rule_id == "TOK-002"]
    assert not analyze_css(tmp_path / "app.css", css_src, extra_token_prefixes=("--claviger-",))
    css_mixed = ".card { padding: 12px var(--claviger-space-md); }"
    assert [f for f in analyze_css(tmp_path / "mixed.css", css_mixed, extra_token_prefixes=("--claviger-",)) if f.rule_id == "TOK-001"]
    tsx_src = "const StudioMetrics = { pad: 8 };\nexport const C = () => <div style={{ padding: ClavigerTokens.md }}>Hi</div>;"
    assert [f for f in analyze_ts_html(tmp_path / "C.tsx", tsx_src) if f.rule_id == "TOK-001"]
    assert not [
        f
        for f in analyze_ts_html(
            tmp_path / "C.tsx",
            tsx_src,
            extra_token_prefixes=("StudioMetrics.", "ClavigerTokens."),
        )
        if f.rule_id == "TOK-001"
    ]
    rs_gtk = 'fn setup() { provider.load_from_data(".box { --claviger-bg: #112233; }"); }'
    assert [f for f in analyze_rust(tmp_path / "gtk.rs", rs_gtk) if "named-colors" in f.rule_id]
    assert not [f for f in analyze_rust(tmp_path / "gtk.rs", rs_gtk, extra_token_prefixes=("--claviger-",)) if "named-colors" in f.rule_id]


def test_audit_and_gate_thread_faber_yaml_token_prefixes(tmp_path: Path) -> None:
    (tmp_path / "faber.yaml").write_text(
        """
version: 1
project: { id: scena-mini, name: ScenaMini }
token_prefixes:
  - "ScenaTokens"
targets:
  macos:
    platform: macos
""",
        encoding="utf-8",
    )
    src = tmp_path / "Sample.swift"
    src.write_text(
        "import SwiftUI\nstruct S: View { var body: some View { VStack(spacing: ScenaTokens.Space.md) { Text(\"Hi\") } } }\n",
        encoding="utf-8",
    )
    audit_receipt = run_unified_audit(target_path=tmp_path, platform="macos", static=True, live=False, strict=True)
    assert audit_receipt["verdict"] == "PASS", audit_receipt["findings"]
    assert audit_receipt["exitCode"] == 0

    gate_receipt = run_gate(tmp_path, platform="macos", strict=True)
    assert gate_receipt["verdict"] == "PASS", gate_receipt["findings"]


def test_audit_emits_coverage_honesty_and_suppression_budget(tmp_path: Path, capsys) -> None:
    src = tmp_path / "Divs.swift"
    src.write_text(
        """import SwiftUI
struct Divs: View {
    var body: some View {
        VStack {
            Divider() // faber-allow: semantic-separator
            Divider() // faber-allow: semantic-separator
        }
    }
}
""",
        encoding="utf-8",
    )
    receipt = run_unified_audit(target_path=tmp_path, platform="macos", static=True, live=False, strict=True)
    assert receipt["verdict"] == "PASS"
    assert receipt["exitCode"] == 0
    assert receipt["coverageStatus"] == "STATIC_ONLY_PARTIAL"
    assert "runtime" in receipt["unmeasuredTiers"]
    assert "assets" in receipt["unmeasuredTiers"]
    assert receipt["coverage"]["skippedRuntimeRuleCount"] > 0
    assert receipt["coverage"]["totalPlatformRules"] > receipt["coverage"]["checkedRuleCount"]
    budget = receipt["suppressionBudget"]
    assert budget["inlineCount"] == 2
    assert budget["allowlistCount"] == 0
    assert budget["totalSuppressed"] == 2
    assert budget["maxAllowed"] is None
    assert budget["exceeded"] is False
    assert budget["byRule"] == {"semantic-separator": 2}

    # --max-suppressions breach forces FAIL with AUD-SUPPRESSION-BUDGET
    breach = run_unified_audit(
        target_path=tmp_path,
        platform="macos",
        static=True,
        live=False,
        strict=True,
        max_suppressions=1,
    )
    assert breach["verdict"] == "FAIL"
    assert breach["exitCode"] == 1
    assert breach["suppressionBudget"]["exceeded"] is True
    assert any(f["ruleId"] == "AUD-SUPPRESSION-BUDGET" for f in breach["findings"])

    # Exact budget passes
    exact = run_unified_audit(
        target_path=tmp_path,
        platform="macos",
        static=True,
        live=False,
        strict=True,
        max_suppressions=2,
    )
    assert exact["verdict"] == "PASS"
    assert exact["exitCode"] == 0
    assert exact["suppressionBudget"]["exceeded"] is False

    # faber.yaml audit.max_suppressions is enforced automatically
    (tmp_path / "faber.yaml").write_text("version: 1\naudit:\n  max_suppressions: 1\n", encoding="utf-8")
    yaml_breach = run_unified_audit(target_path=tmp_path, platform="macos", static=True, live=False, strict=True)
    assert yaml_breach["verdict"] == "FAIL"
    assert yaml_breach["suppressionBudget"]["maxAllowed"] == 1
    assert yaml_breach["suppressionBudget"]["exceeded"] is True

    # --require-full fails when coverageStatus != FULL
    incomplete = run_unified_audit(
        target_path=tmp_path,
        platform="macos",
        static=True,
        live=False,
        strict=True,
        max_suppressions=5,
        require_full=True,
    )
    assert incomplete["verdict"] == "FAIL"
    assert incomplete["exitCode"] == 1
    assert any(f["ruleId"] == "AUD-INCOMPLETE-COVERAGE" for f in incomplete["findings"])

    # Human CLI output loudly warns about partial coverage and active suppressions
    rc = audit_main(["--static", "--platform", "macos", "--target", str(tmp_path), "--max-suppressions", "5"])
    out = capsys.readouterr().out
    assert rc == 0
    assert "WARNING: STATIC_ONLY_PARTIAL" in out
    assert "UNMEASURED" in out
    assert "2 faber-allow suppressions active" in out


def test_audit_zero_files_and_live_only_yaml_budget(tmp_path: Path) -> None:
    empty_dir = tmp_path / "empty"
    empty_dir.mkdir()
    receipt = run_unified_audit(
        target_path=empty_dir,
        platform="macos",
        static=True,
        live=False,
        strict=True,
        require_full=True,
    )
    assert receipt["verdict"] == "FAIL"
    assert receipt["exitCode"] == 1
    assert receipt["coverageStatus"] == "UNMEASURED"
    assert "static" in receipt["unmeasuredTiers"]
    assert "runtime" in receipt["unmeasuredTiers"]
    assert any(f["ruleId"] == "AUD-INCOMPLETE-COVERAGE" for f in receipt["findings"])

    # Static=True + Live=True with 0 static files must NOT claim FULL.
    inspect_payload = {
        "platform": "web",
        "snapshot": "s1",
        "settle": "stable",
        "consistency": "instrumented",
        "viewport": {"x": 0, "y": 0, "width": 800, "height": 600},
        "nodes": [
            {
                "ref": "@e1",
                "name": "OK",
                "role": "button",
                "interactive": True,
                "bounds": {"x": 10, "y": 10, "width": 60, "height": 44},
                "hit": {"x": 10, "y": 10, "width": 60, "height": 44},
                "fgColor": "#111111",
                "bgColor": "#FFFFFF",
            }
        ],
    }
    mixed_empty = run_unified_audit(
        target_path=empty_dir,
        inspect_payload=inspect_payload,
        platform="web",
        static=True,
        live=True,
        strict=True,
        require_full=True,
    )
    assert mixed_empty["verdict"] == "FAIL"
    assert mixed_empty["coverageStatus"] == "LIVE_ONLY_PARTIAL"
    assert "static" in mixed_empty["unmeasuredTiers"]

    # Live-only audit with target_path must load faber.yaml audit.max_suppressions.
    live_dir = tmp_path / "live_proj"
    live_dir.mkdir()
    (live_dir / "faber.yaml").write_text("version: 1\naudit:\n  max_suppressions: 0\n", encoding="utf-8")
    live_payload = json.loads(json.dumps(inspect_payload))
    live_payload["nodes"][0]["bounds"] = {"x": 10, "y": 10, "width": 16, "height": 16}
    live_payload["nodes"][0]["hit"] = {"x": 10, "y": 10, "width": 16, "height": 16}
    live_payload["faberAllow"] = [{"rule": "web.target.hit-area", "reason": "legacy"}]
    live_breach = run_unified_audit(
        target_path=live_dir,
        inspect_payload=live_payload,
        platform="web",
        static=False,
        live=True,
        strict=True,
    )
    assert live_breach["verdict"] == "FAIL"
    assert live_breach["suppressionBudget"]["maxAllowed"] == 0
    assert live_breach["suppressionBudget"]["totalSuppressed"] == 1
    assert live_breach["suppressionBudget"]["exceeded"] is True
    assert any(f["ruleId"] == "AUD-SUPPRESSION-BUDGET" for f in live_breach["findings"])
