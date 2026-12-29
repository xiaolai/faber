"""Regression tests for Faber self-dogfood fixes (#3546)."""

from pathlib import Path

from conformance.analyzers.swift_ast import analyze_swift


def test_hidden_titlebar_ignores_string_literals_and_catches_real_code(tmp_path: Path) -> None:
    target = tmp_path / "Sample.swift"

    safe_src = '''
import SwiftUI

struct Docs {
    static let singleLine = "never use .windowStyle(.hiddenTitleBar) in SwiftUI"
    static let multiLine = """
    1. No custom traffic lights or .windowStyle(.hiddenTitleBar) hacks.
    2. Use native WindowGroup chrome.
    """
    static let rawMulti = #"""
    Do not emit .windowStyle(.hiddenTitleBar)
    """#
}
'''
    safe_findings = analyze_swift(target, safe_src, platform="macos")
    assert not [f for f in safe_findings if f.rule_id == "SDK-001"]

    bad_src = '''
import SwiftUI

@main
struct DemoApp: App {
    var body: some Scene {
        WindowGroup {
            Text("Demo")
        }
        .windowStyle(.hiddenTitleBar)
    }
}
'''
    bad_findings = analyze_swift(target, bad_src, platform="macos")
    hits = [f for f in bad_findings if f.rule_id == "SDK-001" and "hiddenTitleBar" in f.message]
    assert len(hits) == 1
    assert hits[0].line == 10

    mixed_src = '''
import SwiftUI

struct MixedView: View {
    let hint = "avoid .windowStyle(.hiddenTitleBar)"
    var body: some View {
        Text(hint)
            .windowStyle(.hiddenTitleBar)
    }
}
'''
    mixed_findings = analyze_swift(target, mixed_src, platform="macos")
    mixed_hits = [f for f in mixed_findings if f.rule_id == "SDK-001" and "hiddenTitleBar" in f.message]
    assert len(mixed_hits) == 1
    assert mixed_hits[0].line == 8


def test_sheet_frame_recognizes_bare_computed_property_root_modifier(tmp_path: Path) -> None:
    target = tmp_path / "SheetHost.swift"

    sized_src = '''
import SwiftUI

struct SheetHost: View {
    @State private var show = false
    var body: some View {
        Text("Host")
            .sheet(isPresented: $show) {
                patchPreviewSheet
                    .frame(
                        minWidth: 520,
                        idealWidth: 600,
                        minHeight: 380,
                        idealHeight: 440
                    )
            }
    }
    private var patchPreviewSheet: some View {
        ScrollView { Text("Patch") }
    }
}
'''
    sized_findings = analyze_swift(target, sized_src, platform="macos")
    assert not [f for f in sized_findings if f.rule_id == "SWIFT-SHEET-FRAME"]

    width_only_src = '''
import SwiftUI

struct SheetHost: View {
    @State private var show = false
    var body: some View {
        Text("Host")
            .sheet(isPresented: $show) {
                pinEditor
                    .frame(width: 360)
            }
    }
    private var pinEditor: some View {
        VStack { Text("Note") }
    }
}
'''
    width_only_findings = analyze_swift(target, width_only_src, platform="macos")
    assert len([f for f in width_only_findings if f.rule_id == "SWIFT-SHEET-FRAME"]) == 1

    nested_only_src = '''
import SwiftUI

struct SheetHost: View {
    @State private var show = false
    var body: some View {
        Text("Host")
            .sheet(isPresented: $show) {
                ScrollView {
                    Text("Inner")
                        .frame(minHeight: 120)
                }
            }
    }
}
'''
    nested_findings = analyze_swift(target, nested_only_src, platform="macos")
    assert len([f for f in nested_findings if f.rule_id == "SWIFT-SHEET-FRAME"]) == 1


def test_walk_files_respects_explicit_target_inside_excluded_ancestor(tmp_path: Path) -> None:
    from conformance.analyzers.common import walk_files

    (tmp_path / "faber.yaml").write_text("version: 1\nexclude:\n  - testdata\n", encoding="utf-8")
    keep_file = tmp_path / "src" / "Main.swift"
    keep_file.parent.mkdir(parents=True)
    keep_file.write_text("let ok = 1\n", encoding="utf-8")
    fixture_file = tmp_path / "testdata" / "case1" / "Bad.swift"
    fixture_file.parent.mkdir(parents=True)
    fixture_file.write_text("let bad = 1\n", encoding="utf-8")

    # Scanning repo root excludes testdata
    root_files = walk_files(tmp_path, extra_excludes=["testdata"], manifest_dir=tmp_path)
    assert keep_file.resolve() in root_files
    assert fixture_file.resolve() not in root_files

    # Explicitly targeting a directory inside testdata still scans its files
    targeted_files = walk_files(tmp_path / "testdata" / "case1", extra_excludes=["testdata"], manifest_dir=tmp_path)
    assert targeted_files == [fixture_file.resolve()]
