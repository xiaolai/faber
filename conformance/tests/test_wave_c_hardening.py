"""Wave C hardening tests: protocol lockstep, AST/quote parsing, multi-OS analyzers, waivers, critique, semantic diff, detectors & asset gate."""

from __future__ import annotations

import io
import json
import re
import struct
from pathlib import Path
from unittest import mock

import pytest
from PIL import Image

from conformance import (
    asset_gate,
    audit,
    core_adapter,
    critique,
    live_visual_detectors,
    native_web_audit,
    semantic_tree,
)
from conformance.analyzers import (
    arkts_ast,
    common,
    csharp_ast,
    kotlin_ast,
    rust_ast,
    swift_ast,
    ts_backend,
    web_ast,
    xaml_ast,
)
from conformance.guidelines import validate_rule_registry

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_protocol_lockstep_between_python_and_rust() -> None:
    main_rs = (REPO_ROOT / "core/conformance/src/main.rs").read_text(encoding="utf-8")
    m = re.search(r'"protocol"\s*:\s*(\d+)', main_rs)
    assert m is not None
    assert int(m.group(1)) == core_adapter._PROTOCOL
    check_swift = (REPO_ROOT / "Sources/FaberCLI/CheckCommands.swift").read_text(encoding="utf-8")
    ms = re.search(r"static let expectedConformanceProtocol\s*=\s*(\d+)", check_swift)
    assert ms is not None
    assert int(ms.group(1)) == core_adapter._PROTOCOL


def test_ts_backend_ast_callee_and_language_aware_quotes() -> None:
    class _FakeNode:
        def __init__(self, ntype: str, text_bytes: bytes, start: int, end: int, line: int, fields=None, children=None):
            self.type = ntype
            self._start = start
            self._end = end
            self.start_byte = start
            self.end_byte = end
            self.start_point = (line - 1, 0)
            self.end_point = (line - 1, end - start)
            self._fields = fields or {}
            self.children = list(children or [])

        def child_by_field_name(self, name: str):
            return self._fields.get(name)

    src = b'Text("hi").padding(12)'
    field_node = _FakeNode("identifier", src, 11, 18, 1)
    func_node = _FakeNode("field_expression", src, 0, 18, 1, fields={"field": field_node})
    args_node = _FakeNode("arguments", src, 18, 22, 1)
    call_node = _FakeNode("call_expression", src, 0, 22, 1, fields={"function": func_node, "arguments": args_node}, children=[func_node, args_node])
    root = _FakeNode("source_file", src, 0, len(src), 1, children=[call_node])

    calls = ts_backend.extract_calls_from_tree(root, src, {".padding"}, {"call_expression"}, language="rust")
    assert len(calls) == 1
    assert calls[0].callee == ".padding"
    assert calls[0].args_text == "12"

    # Fallback scanner with Swift raw/multiline strings and no single-quote strings
    p_open, p_close = ts_backend._find_top_level_call_parens('foo(#"a(b)c"#).padding(12)', "swift")
    assert 'foo(#"a(b)c"#).padding(12)'[p_open + 1 : p_close] == "12"

    # Rust lifetime `'a` must not open a string literal
    p_open, p_close = ts_backend._find_top_level_call_parens("bar(&'a x).padding(8)", "rust")
    assert "bar(&'a x).padding(8)"[p_open + 1 : p_close] == "8"


def test_common_sha256_constants_lang_comments_yaml_arith_fold_placeholders(tmp_path: Path) -> None:
    assert "0x428a2f98" in common._NON_COLOR_HEX
    assert "0xc67178f2" in common._NON_COLOR_HEX
    assert "0x7fffffff" in common._NON_COLOR_HEX
    assert "0xffffffff" in common._NON_COLOR_HEX

    # Rust lifetime `'a` must not swallow following `// comment`
    rust_src = "fn f<'a>(x: &'a str) -> i32 { // drop me\n  1\n}\n"
    stripped_rs = common.strip_c_comments(rust_src, language="rust")
    assert "drop me" not in stripped_rs
    assert "fn f<'a>" in stripped_rs

    # HTML apostrophe `Don't` must not swallow following comment
    html_src = "<p>Don't break</p> // drop\n<div>ok</div>\n"
    stripped_html = common.strip_c_comments(html_src, language="html")
    assert "drop" not in stripped_html
    assert "<div>ok</div>" in stripped_html

    # sourcePaths honored by load_faber_yaml_config
    (tmp_path / "faber.yaml").write_text(
        "version: 1\ntargets:\n  macos:\n    platform: macos\n    sourcePaths:\n      - Sources/UI\n",
        encoding="utf-8",
    )
    cfg = common.load_faber_yaml_config(tmp_path)
    assert cfg["source_paths_by_platform"]["macos"] == ["Sources/UI"]

    # Token + token arithmetic
    assert common.has_token_arithmetic("DS.Space.md + DS.Space.sm", ("DS.",)) is True
    assert common.has_token_arithmetic("var(--ds-space-md)", ("--ds-",)) is False

    # Small/large Rust integer suffixes
    assert common.try_fold_numeric_expr("4u8") == 4.0
    assert common.try_fold_numeric_expr("8_i16") == 8.0
    assert common.try_fold_numeric_expr("12u16") == 12.0
    assert common.try_fold_numeric_expr("16_i128") == 16.0
    assert common.try_fold_numeric_expr("20u128") == 20.0
    assert common.try_fold_numeric_expr("2i8") == 2.0

    # Multiline Swift strings & JS template literals in find_placeholders
    hits_swift = common.find_placeholders('let x = """\nLorem ipsum dolor\n"""\n')
    assert len(hits_swift) == 1
    hits_js = common.find_placeholders("const t = `Placeholder text`;\n")
    assert len(hits_js) == 1


def test_swift_ast_wave_c_fixes() -> None:
    # 1. String literals masked before chrome/HIG/Color(hex:) regexes
    doc_src = '''
import SwiftUI
struct DocsView: View {
    let items = ["NSWindow(", "NSHostingView(", "window.toolbar =", ".windowStyle(.hiddenTitleBar)"]
    let md = """
    Never use Color(hex: rawValue) directly.
    """
    var body: some View { Text(items.joined()) }
}
'''
    f_doc = swift_ast.analyze_swift(Path("DocsView.swift"), doc_src, platform="macos")
    assert not [f for f in f_doc if f.rule_id in {"SDK-001", "SDK-003", "TOK-002"}]

    # 2. Commands & case .divider: exempt from TOK-003
    cmd_src = '''
import SwiftUI
struct AppCommands: Commands {
    var body: some Commands {
        CommandMenu("Edit") {
            Divider()
        }
    }
}
enum Row { case divider, item }
func build(_ r: Row) -> some View {
    switch r {
    case .divider:
        Divider()
    case .item:
        Text("Item")
    }
}
'''
    f_cmd = swift_ast.analyze_swift(Path("AppCommands.swift"), cmd_src, platform="macos")
    assert not [f for f in f_cmd if f.rule_id == "TOK-003"]

    # 3. Unified .sheet check: width+height, no duplicate SDK-003, NavigationStack unwrap
    sheet_src = '''
import SwiftUI
struct SheetChild: View {
    var body: some View {
        ScrollView { Text("Child") }
    }
}
struct UnrelatedChild: View {
    var body: some View { Text("Unrelated") }
}
struct Host: View {
    @State var show = false
    var body: some View {
        Text("Host")
            .sheet(isPresented: $show) {
                NavigationStack {
                    SheetChild()
                }
            }
    }
}
'''
    f_sheet = swift_ast.analyze_swift(Path("Host.swift"), sheet_src, platform="macos")
    sheet_hits = [f for f in f_sheet if "sheet" in f.message.lower()]
    assert len(sheet_hits) == 1
    assert sheet_hits[0].rule_id == "SWIFT-SHEET-FRAME"
    assert "SheetChild" in sheet_hits[0].message

    # 4. Multiline .glassEffect nesting caught; sibling buttons allowed; braces in strings safe
    glass_src = '''
import SwiftUI
struct GlassBad: View {
    var body: some View {
        VStack {
            Text("{").glassEffect()
        }
        .glassEffect()
    }
}
struct GlassGood: View {
    var body: some View {
        GlassEffectContainer {
            Button("A") {}.glassEffect()
            Button("B") {}.glassEffect()
        }
    }
}
'''
    f_glass = swift_ast.analyze_swift(Path("Glass.swift"), glass_src, platform="macos")
    glass_hits = [f for f in f_glass if ".glassEffect" in f.message]
    assert len(glass_hits) == 1

    # 5. TOK-004 Button { } label: { } caught without sibling 240-char leak
    btn_src = '''
import SwiftUI
struct BtnView: View {
    var body: some View {
        HStack {
            Button {
                doThing()
            } label: {
                Image(systemName: "plus")
            }
            Button("OK") {}.accessibilityLabel("Sibling")
        }
    }
}
'''
    f_btn = swift_ast.analyze_swift(Path("BtnView.swift"), btn_src, platform="macos")
    assert len([f for f in f_btn if f.rule_id == "TOK-004"]) == 1

    # 6. Button(role:) { action } without label: ignored by SWIFT-ICON-BUTTON-HELP
    role_src = '''
import SwiftUI
struct RoleBtn: View {
    var body: some View {
        Button(role: .destructive) {
            let _ = Image(systemName: "trash")
        }
    }
}
'''
    f_role = swift_ast.analyze_swift(Path("RoleBtn.swift"), role_src, platform="macos")
    assert not [f for f in f_role if f.rule_id == "SWIFT-ICON-BUTTON-HELP"]

    # 7. Flush stack spacing: 0 exempted while spacing: 8 flagged; per-type constant scoping
    stack_src = '''
import SwiftUI
struct TypeA: View {
    let myPad: CGFloat = 12
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                LazyVStack(spacing: 0) {
                    LazyHStack(spacing: 0) {
                        Text("Flush")
                    }
                }
            }
        }
    }
}
struct TypeB: View {
    var body: some View {
        VStack(spacing: 8) {
            Text("Gap").padding(myPad)
        }
    }
}
'''
    f_stack = swift_ast.analyze_swift(Path("Stacks.swift"), stack_src, platform="macos")
    tok_hits = [f for f in f_stack if f.rule_id == "TOK-001"]
    assert all("spacing: 0" not in f.snippet for f in tok_hits)
    assert any("spacing: 8" in f.snippet for f in tok_hits)
    # `myPad` from TypeA must NOT fold into TypeB
    assert not any("myPad" in f.snippet for f in tok_hits)

    # 8. Raw `allow-toolbar-hijack` no longer bypasses without faber-allow:
    hijack_src = '''
import SwiftUI
struct Hijack: View {
    var body: some View { Text("X") }
    func attach(window: AnyObject, tb: AnyObject) {
        // allow-toolbar-hijack legacy
        window.toolbar = tb
    }
}
'''
    f_hijack = swift_ast.analyze_swift(Path("Hijack.swift"), hijack_src, platform="macos")
    assert any(f.rule_id == "SDK-001" for f in f_hijack)


def test_audit_waiver_allowlist_string_masking_and_web_extensions(tmp_path: Path) -> None:
    assert {".js", ".mjs", ".cjs", ".vue", ".svelte"} <= audit.PLATFORM_EXTENSIONS["web"]

    # String containing `// faber-allow:` must not waive real finding; non-waivable/unknown tag ignored.
    swift_file = tmp_path / "Bypass.swift"
    swift_file.write_text(
        'import SwiftUI\n'
        'struct Bypass: View {\n'
        '    let s = "// faber-allow: TOK-001 fake"\n'
        '    var body: some View { Text("x").padding(12) }\n'
        '}\n',
        encoding="utf-8",
    )
    res = audit.run_unified_audit(target_path=swift_file, platform="macos", static=True)
    assert res["summary"]["suppressedCount"] == 0
    assert any(f["ruleId"] == "macos.layout.tokens" for f in res["findings"])

    # Unknown waiver tag must not be recorded in suppressionBudget.
    bad_waiver = tmp_path / "Unknown.swift"
    bad_waiver.write_text(
        "// faber-allow: not-a-real-rule reason\nstruct A {}\n",
        encoding="utf-8",
    )
    res_bad = audit.run_unified_audit(target_path=bad_waiver, platform="macos", static=True)
    assert res_bad["summary"]["suppressedCount"] == 0


def test_web_csharp_kotlin_arkts_xaml_rust_hardening(tmp_path: Path) -> None:
    # Web CSS
    css = (
        '.a { content: "a /* b"; padding: var(--sp, var(--sp-fallback)); background: url("data:image/svg+xml;utf8,<svg/>"); '
        "transition: none; user-select: none !important; }\n"
        "body { user-select: none !important; }\n"
        ":focus { box-shadow: 0 0 0 0px transparent; }\n"
    )
    f_css = web_ast.analyze_css(Path("app.css"), css)
    assert not any(f.rule_id == "web.motion.reduced-motion" for f in f_css)
    assert not any(f.rule_id == "TOK-001" for f in f_css)
    assert not any(f.rule_id == "TOK-002" and "box-shadow" in f.snippet for f in f_css)
    assert any(f.rule_id == "web.typography.user-select-none" for f in f_css)

    # Web TSX
    tsx = (
        'function handleKeyDown(e) { if (e.key === "Enter") submit(); }\n'
        'function handleOk(e) { if (e.keyCode === 229) return; if (e.key === "Enter") submit(); }\n'
        'const v = (\n'
        '  <div onClick={() => go()} style={{ backgroundColor: "rgba(1, 2, 3, 0.5)", padding: 12 }}>\n'
        '    <img onLoad={() => {}} src="a.png" />\n'
        '    <button data-aria-label="Close"><svg /></button>\n'
        '  </div>\n'
        ');\n'
        'const c = ["#ff5f56", "#ffbd2e", "#27c93f"];\n'
    )
    f_tsx = web_ast.analyze_ts_html(Path("App.tsx"), tsx)
    assert len([f for f in f_tsx if f.rule_id == "STA-001"]) == 1
    assert any(f.rule_id == "web.a11y.div-click" for f in f_tsx)
    assert any(f.rule_id == "web.a11y.img-no-alt" for f in f_tsx)
    assert any(f.rule_id == "TOK-004" for f in f_tsx)
    assert any(f.rule_id == "TOK-001" and "padding" in f.snippet for f in f_tsx)
    traffic = [f for f in f_tsx if f.rule_id == "web.chrome.no-fake-traffic-lights"]
    assert traffic and traffic[0].line == 9

    # C#: bare 229 ignored, multiple KeyDown handlers reported
    cs_src = (
        "class View {\n"
        "  const int port = 229;\n"
        "  void OnKeyDown(object s, KeyRoutedEventArgs e) {}\n"
        "  void OnPreviewKeyDown(object s, KeyRoutedEventArgs e) {}\n"
        "}\n"
    )
    f_cs = csharp_ast.analyze_csharp(Path("View.cs"), cs_src)
    assert len([f for f in f_cs if f.rule_id == "STA-001"]) == 2
    cs_ok = "class View { void OnKeyDown(object s, KeyRoutedEventArgs e) { if (e.Key == (VirtualKey)229) return; } }\n"
    assert not [f for f in csharp_ast.analyze_csharp(Path("View.cs"), cs_ok) if f.rule_id == "STA-001"]

    # Kotlin: Color.Red flagged, balanced IconButton & @Composable Dock, \bComposing\b, == arg, test guard
    kt_src = (
        "val tint = Color.Red\n"
        "val ok = Color.Transparent\n"
        "IconButton(onClick = { doWork() }) { Icon(Icons.Add, contentDescription = null) }\n"
        "@Composable fun ChatDock(onSend: () -> Unit) { Box {} }\n"
        "Modifier.onKeyEvent { val NonComposing = false; if (it.key == Key.Enter) true else false }\n"
    )
    f_kt = kotlin_ast.analyze_kotlin(Path("Ui.kt"), kt_src)
    assert any(f.rule_id == "TOK-002" and "Color.Red" in f.snippet for f in f_kt)
    assert not any("Color.Transparent" in f.snippet for f in f_kt)
    assert any(f.rule_id == "TOK-004" for f in f_kt)
    assert any(f.rule_id == "XPL-002" for f in f_kt)
    assert any(f.rule_id == "STA-001" for f in f_kt)
    assert kotlin_ast._split_named_arg("a == b") == (None, "a == b")
    assert not [f for f in kotlin_ast.analyze_kotlin(Path("UiTest.kt"), 'val s = "Lorem ipsum"') if f.rule_id == "OPT-003"]

    # ArkTS: action == 2 laundered metric, Color.Red & Color.rgb, balanced onKeyEvent, ternary-safe colon
    ets_src = (
        "Column({ space: LocalMetrics.gap })\n"
        "Row({ space: flag ? DS.sm : DS.md })\n"
        "const a = Color.Red\n"
        "const b = Color.rgb(1, 2, 3)\n"
        "Text('hi').onKeyEvent((e: KeyEvent) => { if (e.keyCode == KEYCODE_ENTER) {} })\n"
    )
    f_ets = arkts_ast.analyze_arkts(Path("Page.ets"), ets_src)
    assert any(f.rule_id == "TOK-001" and "LocalMetrics.gap" in f.snippet for f in f_ets)
    assert any(f.rule_id == "TOK-002" and "Color.Red" in f.snippet for f in f_ets)
    assert any(f.rule_id == "TOK-002" and "Color.rgb" in f.snippet for f in f_ets)
    assert any(f.rule_id == "STA-001" for f in f_ets)
    assert arkts_ast._split_object_entry("space: flag ? DS.sm : DS.md") == ("space", "flag ? DS.sm : DS.md")
    assert not [f for f in arkts_ast.analyze_arkts(Path("PageTest.ets"), 'const s = "Lorem ipsum"') if f.rule_id == "OPT-003"]

    # XAML: IDS/2026 not DS token, descendant WebView2 inside Grid, malformed XML -> XAML-PARSE-ERROR
    xaml_src = (
        '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">'
        '<Window.SystemBackdrop><MicaBackdrop/></Window.SystemBackdrop>'
        '<Grid><WebView2/><TextBlock Text="IDS/2026"/></Grid>'
        "</Window>"
    )
    f_xaml = xaml_ast.analyze_xaml(Path("Main.xaml"), xaml_src)
    assert any(f.rule_id == "SDK-004" for f in f_xaml)
    assert not xaml_ast._is_resource_ref("IDS/2026")
    bad_xaml = xaml_ast.analyze_xaml(Path("Broken.xaml"), "<Window><Grid></Window>")
    assert bad_xaml and bad_xaml[0].rule_id == "XAML-PARSE-ERROR"

    # Rust: MAX_RETRIES in mod layout ignored, delete-account destructive, nested fn isolated, case-insensitive response
    rs_src = (
        "mod layout { pub const MAX_RETRIES: usize = 3; }\n"
        "fn outer() {\n"
        '  let win = adw::ApplicationWindow::builder().build();\n'
        "  fn inner() {\n"
        '    let btn = gtk4::Button::new();\n'
        '    btn.set_action_name(Some("app.delete-account"));\n'
        '    dialog.set_response_appearance("Delete", adw::ResponseAppearance::Suggested);\n'
        "  }\n"
        "}\n"
    )
    f_rs = rust_ast.analyze_rust(Path("main.rs"), rs_src)
    assert not [f for f in f_rs if f.rule_id == "TOK-001"]
    assert len([f for f in f_rs if f.rule_id == "linux.actions.single-suggested"]) >= 2


def test_linux_rules_synced_and_severity_aligned() -> None:
    assert validate_rule_registry()["ok"] is True
    src_yaml = (REPO_ROOT / "guidelines/linux/rules.yaml").read_text(encoding="utf-8")
    bundled_yaml = (REPO_ROOT / "Sources/FaberSpecRegistry/Bundled/linux.yaml").read_text(encoding="utf-8")
    assert src_yaml == bundled_yaml
    m = re.search(r"id:\s*linux\.layout\.semantic-separator[\s\S]*?severity:\s*(\w+)", src_yaml)
    assert m and m.group(1) == "error"


def test_critique_no_default_author_empty_panels_and_agy_disambiguation() -> None:
    with pytest.raises(ValueError, match="author_family"):
        critique.run_critique(platform="macos", panels=[{"panelId": "p1"}])

    res = critique.run_critique(platform="macos", panels=[], author_family="google", require_critique=False)
    assert res["status"] == "UNMEASURED"
    assert "NO_PANELS" in res["reason"]

    assert critique._declared_cmd_family(["agy", "--model", "claude-opus-5-5-high"]) == "anthropic"
    assert critique._declared_cmd_family(["agy", "--model", "gemini-4-neon-high"]) == "google"
    assert critique._declared_cmd_family(["agy"]) == "unknown"


def test_semantic_tree_lcs_dedup_states_and_input_types() -> None:
    base = {"children": [{"role": "button", "id": "b1", "name": "One"}, {"role": "button", "id": "b2", "name": "Two"}]}
    curr = {
        "children": [
            {"role": "button", "id": "b0", "name": "Zero"},
            {"role": "button", "id": "b1", "name": "One"},
            {"role": "button", "id": "b2", "name": "Two"},
        ]
    }
    diff = semantic_tree.diff_semantic_trees(base, curr)
    assert diff["entryCount"] == 1
    assert diff["entries"][0]["kind"] == "added"

    # Guard duplicate embedded children
    child = {"ref": "c1", "parentRef": "p1", "role": "button", "name": "OK"}
    parent = {"ref": "p1", "role": "group", "children": [child]}
    roots = semantic_tree._reconstruct_parent_ref_hierarchy([parent, child])
    assert len(roots) == 1
    assert len(roots[0]["children"]) == 1

    # Preserve pressed/active/focused/level & map input[type]
    doc = semantic_tree.normalize_semantic_tree(
        [
            {"tag": "h2", "role": "heading", "name": "Title", "pressed": True, "active": True, "focused": True},
            {"tag": "input", "type": "checkbox", "name": "Agree"},
            {"tag": "input", "type": "radio", "name": "Choice"},
            {"tag": "input", "type": "search", "name": "Find"},
            {"tag": "input", "type": "range", "name": "Vol"},
            {"tag": "input", "type": "submit", "name": "Go"},
        ],
        platform="web",
    )
    h2 = doc["children"][0]
    assert h2["level"] == 2
    assert {"pressed", "active", "focused"} <= set(h2["state"])
    assert [n["role"] for n in doc["children"][1:]] == ["checkbox", "radio", "searchbox", "slider", "button"]


def test_detectors_and_asset_gate_wave_c(tmp_path: Path) -> None:
    # Mixed CJK + common English UI word flagged; allowlisted acronyms & proper nouns skipped
    zh_f, _ = live_visual_detectors.detect_untranslated_zh(
        {
            "locale": "zh-Hans",
            "elements": [
                {"id": "m1", "role": "button", "name": "Save 保存"},
                {"id": "m2", "role": "button", "name": "导出 PDF"},
                {"id": "m3", "role": "text", "name": "John Smith"},
            ],
        }
    )
    assert [f.metrics["text"] for f in zh_f] == ["Save 保存"]

    # Icon vs thumbnail separated in detect_icon_geometry
    ico_f, ico_m = live_visual_detectors.detect_icon_geometry(
        {
            "elements": [
                {"id": "p", "role": "group", "children": [
                    {"id": "i1", "role": "icon", "rect": {"x": 0, "y": 0, "width": 20, "height": 20}},
                    {"id": "i2", "role": "icon", "rect": {"x": 24, "y": 0, "width": 20, "height": 20}},
                    {"id": "t1", "role": "thumbnail", "rect": {"x": 0, "y": 30, "width": 120, "height": 120}},
                    {"id": "t2", "role": "thumbnail", "rect": {"x": 130, "y": 30, "width": 120, "height": 120}},
                ]}
            ]
        }
    )
    assert ico_f == []
    assert ico_m["status"] == "PASS"

    # svg_is_plated ignores <defs>/<clipPath>/<mask> and fill="none"
    clean_svg = (
        '<svg viewBox="0 0 100 100">'
        '<defs><clipPath id="c"><rect width="100" height="100" rx="20"/></clipPath></defs>'
        '<rect width="100" height="100" fill="none"/>'
        '<circle cx="50" cy="50" r="25" fill="#123456"/>'
        "</svg>"
    )
    assert asset_gate.svg_is_plated(clean_svg) is False

    # BMP DIB Windows .ico supported
    img = Image.new("RGBA", (32, 32), (0, 0, 0, 0))
    for y in range(8, 24):
        for x in range(8, 24):
            img.putpixel((x, y), (20, 80, 200, 255))
    ico_path = tmp_path / "bmp.ico"
    img.save(ico_path, format="ICO", sizes=[(32, 32)], bitmap_format="bmp")
    decoded = asset_gate._ico_frame(ico_path)
    assert decoded.size == (32, 32)
    assert asset_gate.corners_are_transparent(decoded) is True

    # Hidden & translated .icon layers
    bundle = tmp_path / "App.icon"
    (bundle / "Assets").mkdir(parents=True)
    fg = Image.new("RGBA", (64, 64), (0, 0, 0, 0))
    for y in range(4, 60):
        for x in range(4, 60):
            fg.putpixel((x, y), (0, 0, 0, 255))
    fg.save(bundle / "Assets" / "fg.png")
    icon_json = bundle / "icon.json"
    icon_json.write_text(
        json.dumps({
            "groups": [
                {"name": "Hidden", "hidden": True, "layers": [{"image-name": "missing.png"}]},
                {"name": "Main", "layers": [{"image-name": "fg.png", "position": {"scale": 1.0, "translation": [4, 0]}}]},
            ]
        }),
        encoding="utf-8",
    )
    checks = []
    asset_gate._audit_icon_bundle(icon_json, checks, "macos", "APPLE-DOCK-INK")
    assert checks and "non-zero translation" in checks[0]["detail"]


def test_codex_r1_all_24_regressions(tmp_path: Path) -> None:
    import subprocess
    import sys

    # P0 #1: protocol bumped to 19
    assert core_adapter._PROTOCOL == 19

    # P0 #2: string literals can NEVER satisfy has_allow_comment or suppress analyzer findings
    assert common.has_allow_comment(['let s = "// faber-allow: TOK-001 fake"'], 1, "TOK-001") is False
    tsx_str_bypass = 'const s = "// faber-allow: TOK-003";\nconst v = <hr />;\n'
    assert any(f.rule_id == "TOK-003" for f in web_ast.analyze_ts_html(Path("Bypass.tsx"), tsx_str_bypass))
    # Multiline block comment waiver still works
    ml_lines = common.comment_only_lines("/*\n  faber-allow: TOK-003 intentional\n*/\n<hr />\n", ext=".tsx")
    assert common.has_allow_comment(ml_lines, 3, "TOK-003") is True
    # Note: line 3 is `*/`, line 2 has `faber-allow: TOK-003`, line 4 is `<hr />` -> check line 2..3
    ml_lines2 = common.comment_only_lines("/*\n  faber-allow: TOK-003 intentional */\n<hr />\n", ext=".tsx")
    assert common.has_allow_comment(ml_lines2, 3, "TOK-003") is True

    # P0 #3: XAML attribute text cannot waive WebView2; waived 1st WebView2 cannot hide unwaived 2nd
    xaml_attr_waive = (
        '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">'
        '<Window.SystemBackdrop><MicaBackdrop/></Window.SystemBackdrop>'
        '<Grid><TextBlock Text="faber-allow: sidecar-webview docs"/><WebView2/></Grid>'
        "</Window>"
    )
    assert any(f.rule_id == "SDK-004" for f in xaml_ast.analyze_xaml(Path("W1.xaml"), xaml_attr_waive))
    xaml_two_wv = (
        '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">\n'
        '<Window.SystemBackdrop><MicaBackdrop/></Window.SystemBackdrop>\n'
        '<Grid>\n'
        '<!-- faber-allow: sidecar-webview preview pane -->\n'
        '<WebView2/>\n'
        '<WebView2/>\n'
        '</Grid>\n'
        '</Window>\n'
    )
    wv_hits = [f for f in xaml_ast.analyze_xaml(Path("W2.xaml"), xaml_two_wv) if f.rule_id == "SDK-004"]
    assert len(wv_hits) == 1 and wv_hits[0].line == 6

    # P1 #7: masked string initializer must not swallow next line's `let gap: CGFloat = 12`
    swift_next_line = (
        "import SwiftUI\n"
        "struct NextLine: View {\n"
        '    let title = "Profile"\n'
        "    let gap: CGFloat = 12\n"
        "    var body: some View { Text(title).padding(gap) }\n"
        "}\n"
    )
    f_nl = swift_ast.analyze_swift(Path("NextLine.swift"), swift_next_line, platform="macos")
    assert any(f.rule_id == "TOK-001" and "gap" in f.snippet for f in f_nl)

    # P1 #8: quoted hex traffic lights inside Color(hex:) still trigger SDK-001
    swift_quoted_lights = (
        "import SwiftUI\n"
        "struct Dots: View {\n"
        "    var body: some View {\n"
        "        HStack {\n"
        '            Circle().fill(Color(hex: "#FF5F56"))\n'
        '            Circle().fill(Color(hex: "#FFBD2E"))\n'
        '            Circle().fill(Color(hex: "#27C93F"))\n'
        "        }\n"
        "    }\n"
        "}\n"
    )
    assert any(f.rule_id == "SDK-001" for f in swift_ast.analyze_swift(Path("Dots.swift"), swift_quoted_lights, platform="macos"))

    # P1 #9: sibling .sheet closure .glassEffect() must NOT trigger nested SDK-003
    swift_sheet_glass = (
        "import SwiftUI\n"
        "struct SheetGlass: View {\n"
        "    @State var show = false\n"
        "    var body: some View {\n"
        '        VStack { Text("Hello").glassEffect() }\n'
        "            .sheet(isPresented: $show) {\n"
        '                Text("Other").glassEffect().frame(minWidth: 300, idealWidth: 400, minHeight: 200, idealHeight: 300)\n'
        "            }\n"
        "    }\n"
        "}\n"
    )
    f_sg = swift_ast.analyze_swift(Path("SheetGlass.swift"), swift_sheet_glass, platform="macos")
    assert not any(f.rule_id == "SDK-003" and ".glassEffect" in f.message for f in f_sg)

    # P1 #10: sheet root with frame only inside nested .toolbar closure still flagged
    swift_toolbar_frame = (
        "import SwiftUI\n"
        "struct ToolbarFrameSheet: View {\n"
        "    @State var show = false\n"
        "    var body: some View {\n"
        '        Text("Host")\n'
        "            .sheet(isPresented: $show) {\n"
        "                VStack { ScrollView { Text(\"Body\") } }\n"
        '                    .toolbar { Button("Save") {}.frame(width: 80, height: 24) }\n'
        "            }\n"
        "    }\n"
        "}\n"
    )
    assert any(f.rule_id == "SWIFT-SHEET-FRAME" for f in swift_ast.analyze_swift(Path("ToolbarFrameSheet.swift"), swift_toolbar_frame, platform="macos"))

    # P1 #11: HTML single-quoted URL preserved while apostrophe doesn't swallow comment
    html_url = "<img src='https://cdn.example.com/logo.png' alt='logo'>\n"
    assert "https://cdn.example.com/logo.png" in common.strip_c_comments(html_url, language="html")
    assert "drop" not in common.strip_c_comments("<p>Don't break</p> // drop\n<div/>", language="html")

    # P1 #12: self-closing JSX <button /> never steals sibling's <svg />
    jsx_self_close = "<button />\n<span><svg /></span></button>\n"
    assert not any(f.rule_id == "TOK-004" for f in web_ast.analyze_ts_html(Path("SelfClose.tsx"), jsx_self_close))

    # P1 #13: CaptureService.cs Win32 bitflags produce 0 windows.color.semantic findings
    cap_cs = REPO_ROOT / "tools/faber-win-agent/CaptureService.cs"
    cap_res = audit.run_unified_audit(target_path=cap_cs, platform="windows", static=True)
    assert not any(f["ruleId"] == "windows.color.semantic" for f in cap_res["findings"])

    # P1 #14: C# IME guard is per-handler (guarded OnKeyDown does NOT excuse unguarded OnPreviewKeyDown)
    cs_mixed = (
        "class View {\n"
        "  void OnKeyDown(object s, KeyRoutedEventArgs e) { if (e.Key == (VirtualKey)229) return; }\n"
        "  void OnPreviewKeyDown(object s, KeyRoutedEventArgs e) { Submit(); }\n"
        "}\n"
    )
    cs_ime = [f for f in csharp_ast.analyze_csharp(Path("Mixed.cs"), cs_mixed) if f.rule_id == "STA-001"]
    assert len(cs_ime) == 1 and cs_ime[0].snippet == "OnPreviewKeyDown"

    # P1 #15: expression-bodied Kotlin @Composable fun ChatDock() = Row(Modifier.imePadding().navigationBarsPadding()) { ... }
    kt_expr = (
        "@Composable\n"
        "fun ChatDock() = Row(Modifier.imePadding().navigationBarsPadding()) {\n"
        '    Text("Send")\n'
        "}\n"
    )
    assert not any(f.rule_id == "XPL-002" for f in kotlin_ast.analyze_kotlin(Path("Dock.kt"), kt_expr))
    # Negative control: unpadded expression-bodied Kotlin dock MUST emit XPL-002
    kt_expr_unpadded = (
        "@Composable\n"
        "fun ChatDock() = Row {\n"
        '    Text("Send")\n'
        "}\n"
    )
    assert any(f.rule_id == "XPL-002" for f in kotlin_ast.analyze_kotlin(Path("DockUnpadded.kt"), kt_expr_unpadded))

    # P1 #16: audit.py --critique --json without author-family emits structured JSON receipt with exit 2 (no traceback)
    env_clean = {k: v for k, v in __import__("os").environ.items() if k != "FABER_AUTHOR_FAMILY"}
    proc = subprocess.run(
        [sys.executable, str(REPO_ROOT / "conformance/audit.py"), "--target", str(tmp_path), "--platform", "macos", "--critique", "--json"],
        capture_output=True,
        text=True,
        env=env_clean,
        check=False,
    )
    assert proc.returncode == 2
    assert "Traceback" not in proc.stderr
    err_json = json.loads(proc.stdout)
    assert err_json["exitCode"] == 2 and "author_family" in err_json["reason"]

    # P1 #17: hidden group/layer image-name excluded from _first_png fallback
    hidden_bundle = tmp_path / "HiddenOnly.icon"
    (hidden_bundle / "Assets").mkdir(parents=True)
    secret = Image.new("RGBA", (64, 64), (0, 0, 0, 255))
    secret.save(hidden_bundle / "Assets" / "secret_hidden.png")
    hidden_json = hidden_bundle / "icon.json"
    hidden_json.write_text(
        json.dumps({"groups": [{"name": "Hidden", "hidden": True, "layers": [{"image-name": "secret_hidden.png"}]}]}),
        encoding="utf-8",
    )
    hidden_checks = []
    asset_gate._audit_icon_bundle(hidden_json, hidden_checks, "macos", "APPLE-DOCK-INK")
    assert hidden_checks and hidden_checks[0]["status"] == "FAIL"
    assert "no visible foreground" in hidden_checks[0]["detail"]

    # P1 #18: flat Save button with parentRef attaches to canonical retained embedded row
    row_embedded = {"ref": "row-1", "role": "row", "name": "Row 1", "children": []}
    panel_node = {"ref": "panel-1", "role": "group", "children": [row_embedded]}
    row_dup = {"ref": "row-1", "parentRef": "panel-1", "role": "row", "name": "Row 1"}
    save_btn = {"ref": "btn-save", "parentRef": "row-1", "role": "button", "name": "Save"}
    tree = semantic_tree.normalize_semantic_tree([panel_node, row_dup, save_btn], platform="macos")
    rows = tree["children"][0]["children"]
    assert len(rows) == 1
    assert [c["name"] for c in rows[0]["children"]] == ["Save"]

    # P1 #19: explicit role="switch" preserved on <input type="checkbox">
    sw_doc = semantic_tree.normalize_semantic_tree(
        [{"tag": "input", "type": "checkbox", "role": "switch", "name": "Dark Mode"}],
        platform="web",
    )
    assert sw_doc["children"][0]["role"] == "switch"

    # P1 #20: svg_is_plated ignores fill-opacity="0" and opacity="0", NOT stroke-opacity="0"
    assert asset_gate.svg_is_plated('<svg viewBox="0 0 100 100"><rect width="100" height="100" rx="20" fill-opacity="0"/></svg>') is False
    assert asset_gate.svg_is_plated('<svg viewBox="0 0 100 100"><rect width="100" height="100" rx="20" opacity="0"/></svg>') is False
    assert asset_gate.svg_is_plated('<svg viewBox="0 0 100 100"><rect width="100" height="100" rx="20" fill="#123456" stroke-opacity="0"/></svg>') is True


def test_wave_c_codex_r2_fixes() -> None:
    # R2 #1: Swift multiline numeric initializer folds while masked string initializer cannot cross newline
    swift_multiline_num = (
        "import SwiftUI\n"
        "struct MultiLine: View {\n"
        "    let gap =\n"
        "        14\n"
        "    var body: some View { Text(\"Hi\").padding(gap) }\n"
        "}\n"
    )
    f_ml = swift_ast.analyze_swift(Path("MultiLine.swift"), swift_multiline_num, platform="macos")
    assert any(f.rule_id == "TOK-001" and "gap" in f.snippet for f in f_ml)

    swift_masked_str = (
        "import SwiftUI\n"
        "struct MaskedStr: View {\n"
        '    let title = "     "\n'
        "    let gap = 12\n"
        "    var body: some View { Text(title).padding(gap) }\n"
        "}\n"
    )
    f_ms = swift_ast.analyze_swift(Path("MaskedStr.swift"), swift_masked_str, platform="macos")
    assert any(f.rule_id == "TOK-001" and "gap" in f.snippet for f in f_ms)

    # R2 #2: Swift fake traffic lights ignore symbolic colors inside string literals, keep hex literal checks
    swift_id_strings = (
        "import SwiftUI\n"
        "struct StatusDots: View {\n"
        "    var body: some View {\n"
        "        HStack {\n"
        '            Circle().accessibilityIdentifier("status.red")\n'
        '            Circle().accessibilityIdentifier("status.yellow")\n'
        '            Circle().accessibilityIdentifier("status.green")\n'
        "        }\n"
        "    }\n"
        "}\n"
    )
    assert not any(f.rule_id == "SDK-001" for f in swift_ast.analyze_swift(Path("StatusDots.swift"), swift_id_strings, platform="macos"))

    swift_hex_lights = (
        "import SwiftUI\n"
        "struct HexDots: View {\n"
        "    var body: some View {\n"
        "        HStack {\n"
        '            Circle().fill(Color(hex: "#FF5F56"))\n'
        '            Circle().fill(Color(hex: "#FFBD2E"))\n'
        '            Circle().fill(Color(hex: "#27C93F"))\n'
        "        }\n"
        "    }\n"
        "}\n"
    )
    assert any(f.rule_id == "SDK-001" for f in swift_ast.analyze_swift(Path("HexDots.swift"), swift_hex_lights, platform="macos"))

    # R2 #3: HTML/Vue/Svelte <script> scanned in JS mode (no fake waiver in strings, no // URL truncation)
    html_script_bypass = "<script>console.log('// faber-allow: TOK-003');</script>\n<hr />\n"
    c_lines = common.comment_only_lines(html_script_bypass, ext=".html")
    assert common.has_allow_comment(c_lines, 2, "TOK-003") is False
    assert any(f.rule_id == "TOK-003" for f in web_ast.analyze_ts_html(Path("Bypass.html"), html_script_bypass))
    assert any(f.rule_id == "TOK-003" for f in web_ast.analyze_ts_html(Path("Bypass.vue"), html_script_bypass))
    assert any(f.rule_id == "TOK-003" for f in web_ast.analyze_ts_html(Path("Bypass.svelte"), html_script_bypass))

    html_script_url = "<script>fetch('https://cdn.example.com/a')</script>\n"
    assert "https://cdn.example.com/a" in common.strip_c_comments(html_script_url, language="html")
    assert "https://cdn.example.com/a" in common.strip_c_comments(html_script_url, language="vue")

    # R2 #4: TSX/JSX prose apostrophe cannot swallow subsequent // faber-allow comment
    tsx_apostrophe = "<p>Don't panic</p>\n// faber-allow: TOK-003 intentional divider\n<hr />\n"
    tsx_comments = common.comment_only_lines(tsx_apostrophe, ext=".tsx")
    assert common.has_allow_comment(tsx_comments, 3, "TOK-003") is True
    assert not any(f.rule_id == "TOK-003" for f in web_ast.analyze_ts_html(Path("Apostrophe.tsx"), tsx_apostrophe))

    # R2 #5: XAML trailing inline waiver applies ONLY to line L, never line L+1
    xaml_inline_waive = (
        '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">\n'
        "<Window.SystemBackdrop><MicaBackdrop/></Window.SystemBackdrop>\n"
        "<Grid>\n"
        "<WebView2/> <!-- faber-allow: sidecar-webview preview -->\n"
        "<WebView2/>\n"
        "</Grid>\n"
        "</Window>\n"
    )
    wv_inline_hits = [f for f in xaml_ast.analyze_xaml(Path("Inline.xaml"), xaml_inline_waive) if f.rule_id == "SDK-004"]
    assert len(wv_inline_hits) == 1 and wv_inline_hits[0].line == 5

    # R2 #6: XAML secondary pane WebView2 allowed; sole primary surface WebView2 rejected
    xaml_split_pane = (
        '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">\n'
        "<Window.SystemBackdrop><MicaBackdrop/></Window.SystemBackdrop>\n"
        "<SplitView>\n"
        "<SplitView.Pane><WebView2/></SplitView.Pane>\n"
        "<SplitView.Content><TextBlock Text=\"Native\"/></SplitView.Content>\n"
        "</SplitView>\n"
        "</Window>\n"
    )
    assert not any(f.rule_id == "SDK-004" for f in xaml_ast.analyze_xaml(Path("Split.xaml"), xaml_split_pane))

    xaml_nav_secondary = (
        '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">\n'
        "<Window.SystemBackdrop><MicaBackdrop/></Window.SystemBackdrop>\n"
        "<NavigationView>\n"
        '<NavigationView.MenuItems><NavigationViewItem Content="Home"/></NavigationView.MenuItems>\n'
        "<Grid>\n"
        '<TextBlock Text="Native List"/>\n'
        "<WebView2/>\n"
        "</Grid>\n"
        "</NavigationView>\n"
        "</Window>\n"
    )
    assert not any(f.rule_id == "SDK-004" for f in xaml_ast.analyze_xaml(Path("NavSecondary.xaml"), xaml_nav_secondary))

    xaml_nav_primary = (
        '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">\n'
        "<Window.SystemBackdrop><MicaBackdrop/></Window.SystemBackdrop>\n"
        "<NavigationView>\n"
        "<WebView2/>\n"
        "</NavigationView>\n"
        "</Window>\n"
    )
    assert any(f.rule_id == "SDK-004" for f in xaml_ast.analyze_xaml(Path("NavPrimary.xaml"), xaml_nav_primary))

    # Property elements (<Grid.RowDefinitions>, <Grid.ColumnDefinitions>, <Grid.Resources>) must NOT count as native siblings
    xaml_nav_prop_elems = (
        '<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">\n'
        "<Window.SystemBackdrop><MicaBackdrop/></Window.SystemBackdrop>\n"
        "<NavigationView>\n"
        '<NavigationView.MenuItems><NavigationViewItem Content="Home"/></NavigationView.MenuItems>\n'
        "<Grid>\n"
        "<Grid.RowDefinitions><RowDefinition/></Grid.RowDefinitions>\n"
        "<Grid.ColumnDefinitions><ColumnDefinition/></Grid.ColumnDefinitions>\n"
        "<Grid.Resources/>\n"
        "<WebView2/>\n"
        "</Grid>\n"
        "</NavigationView>\n"
        "</Window>\n"
    )
    assert any(f.rule_id == "SDK-004" for f in xaml_ast.analyze_xaml(Path("NavPropElems.xaml"), xaml_nav_prop_elems))

    # R2 #7: C# dot-prefixed method calls (base./this.) are not KeyDown handler declarations
    cs_calls = (
        "class Child : Base {\n"
        "  void Forward(KeyRoutedEventArgs e) {\n"
        "    base.OnKeyDown(e);\n"
        "    this.OnKeyDown(e);\n"
        "  }\n"
        "}\n"
    )
    assert not any(f.rule_id == "STA-001" for f in csharp_ast.analyze_csharp(Path("Child.cs"), cs_calls))
    cs_decl = "class Child { void OnKeyDown(object s, KeyRoutedEventArgs e) { Submit(); } }\n"
    assert any(f.rule_id == "STA-001" for f in csharp_ast.analyze_csharp(Path("Decl.cs"), cs_decl))

    # R2 #8: Rust VIEWPORT_WIDTH not excluded by PORT substring; MAX_RETRIES and API_PORT stay excluded
    rust_viewport = (
        "mod layout {\n"
        "    pub const VIEWPORT_WIDTH: i32 = 800;\n"
        "}\n"
    )
    assert any(
        f.rule_id == "TOK-001" and "mod layout" in f.snippet
        for f in rust_ast.analyze_rust(Path("layout.rs"), rust_viewport)
    )
    rust_non_layout = (
        "mod layout {\n"
        "    pub const MAX_RETRIES: i32 = 5;\n"
        "    pub const API_PORT: i32 = 8080;\n"
        "    pub const PORT_SIZE: i32 = 8080;\n"
        "}\n"
    )
    assert not any(f.rule_id == "TOK-001" for f in rust_ast.analyze_rust(Path("layout_ok.rs"), rust_non_layout))

    # R2 #9: Rust _mask_literals ignores faber-allow inside string literals for color checks
    rust_fake_allow = (
        "fn draw() {\n"
        '    let note = "// faber-allow: linux.tokens.named-colors fake";\n'
        '    let c = "#112233";\n'
        "}\n"
    )
    assert any(f.rule_id == "linux.tokens.named-colors" for f in rust_ast.analyze_rust(Path("color.rs"), rust_fake_allow))
    rust_real_allow = (
        "fn draw() {\n"
        "    // faber-allow: linux.tokens.named-colors brand swatch\n"
        '    let c = "#112233";\n'
        "}\n"
    )
    assert not any(f.rule_id == "linux.tokens.named-colors" for f in rust_ast.analyze_rust(Path("color_ok.rs"), rust_real_allow))

    # R2 #10 & #11: semantic_tree discards phantom children of duplicate flat row AND keeps distinct @e2/@e4 sharing nativeId
    row_emb = {"ref": "row-1", "role": "row", "name": "Row 1", "children": []}
    panel_emb = {"ref": "panel-1", "role": "group", "children": [row_emb]}
    row_dup_phantom = {
        "ref": "row-1",
        "parentRef": "panel-1",
        "role": "row",
        "name": "Row 1",
        "children": [{"ref": "phantom-1", "role": "button", "name": "Phantom"}],
    }
    child_under_phantom = {"ref": "ghost-1", "parentRef": "phantom-1", "role": "text", "name": "Ghost"}
    save_under_row = {"ref": "save-1", "parentRef": "row-1", "role": "button", "name": "Save"}
    tree_phantom = semantic_tree.normalize_semantic_tree(
        [panel_emb, row_dup_phantom, child_under_phantom, save_under_row],
        platform="macos",
    )

    def _walk(nodes):
        for n in nodes:
            yield n
            yield from _walk(n.get("children") or [])

    all_names = [n.get("name") for n in _walk(tree_phantom["children"])]
    assert "Phantom" not in all_names
    # Ghost has no registered parent because phantom-1 was never added from discarded duplicate;
    # Save attaches to the canonical retained row-1.
    canonical_rows = tree_phantom["children"][0]["children"]
    assert len(canonical_rows) == 1
    assert [c.get("name") for c in canonical_rows[0]["children"]] == ["Save"]
    assert all(n.get("id") != "phantom-1" for n in _walk(tree_phantom["children"]))

    # Reversed input order: flat duplicate appears BEFORE its embedding container
    tree_rev = semantic_tree.normalize_semantic_tree(
        [row_dup_phantom, panel_emb, child_under_phantom, save_under_row],
        platform="macos",
    )
    rev_names = [n.get("name") for n in _walk(tree_rev["children"])]
    assert "Phantom" not in rev_names
    assert all(n.get("id") != "phantom-1" for n in _walk(tree_rev["children"]))
    rev_panel = next(n for n in tree_rev["children"] if n.get("id") == "panel-1")
    assert len(rev_panel["children"]) == 1
    assert [c.get("name") for c in rev_panel["children"][0]["children"]] == ["Save"]

    # Distinct refs @e2 and @e4 sharing nativeId="delete" (both across rows and under same parent) must BOTH be retained
    row_a = {"ref": "row-a", "role": "row", "children": [{"ref": "@e2", "nativeId": "delete", "role": "button", "name": "Delete A"}]}
    row_b = {"ref": "row-b", "role": "row", "children": [{"ref": "@e4", "nativeId": "delete", "role": "button", "name": "Delete B"}]}
    flat_b_dup = {"ref": "@e4", "parentRef": "row-b", "nativeId": "delete", "role": "button", "name": "Delete B"}
    panel_rows = {"ref": "tbl", "role": "table", "children": [row_a, row_b]}
    tree_refs = semantic_tree.normalize_semantic_tree([panel_rows, flat_b_dup], platform="macos")
    all_btn_names = [n.get("name") for n in _walk(tree_refs["children"]) if n.get("role") == "button"]
    assert all_btn_names == ["Delete A", "Delete B"]

    # Even under the SAME parent, flat @e4 sharing nativeId="delete" with embedded @e2 is retained
    same_parent = {"ref": "row-same", "role": "row", "children": [{"ref": "@e2", "nativeId": "delete", "role": "button", "name": "Delete 1"}]}
    flat_same_parent_other_ref = {"ref": "@e4", "parentRef": "row-same", "nativeId": "delete", "role": "button", "name": "Delete 2"}
    tree_same = semantic_tree.normalize_semantic_tree([same_parent, flat_same_parent_other_ref], platform="macos")
    same_btn_names = [n.get("name") for n in _walk(tree_same["children"]) if n.get("role") == "button"]
    assert same_btn_names == ["Delete 1", "Delete 2"]


