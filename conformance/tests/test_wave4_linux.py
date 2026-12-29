"""Golden pairs for the pinned GNOME 47 / GTK 4.16 / Libadwaita 1.6 pack."""

from pathlib import Path

import pytest

from conformance.analyzers.rust_ast import analyze_gtk_css, analyze_rust, analyze_rust_with_meta
from conformance.audit import run_unified_audit
from conformance.guidelines import load_platform_citations, load_platform_patterns, load_platform_rules

# Each test applies one narrow repair. The corrected code must be clean even
# under strict mode. Keep coverage bound to the executable pack, not a count.
PAIRS = [
    (
        "linux.adw.window",
        "use gtk4::ApplicationWindow as Shell; let w = Shell::builder().build();",
        "let w = adw::ApplicationWindow::builder().build(); let header = adw::HeaderBar::new();",
    ),
    ("linux.chrome.no-fake-traffic-lights", "window.set_decorated(false);", "window.set_decorated(true);"),
    (
        "linux.prefs.adw",
        'let prefs = gtk4::Window::builder().title("Preferences").build();',
        "let prefs = adw::PreferencesDialog::new(); let page = adw::PreferencesPage::new(); "
        "page.add(&adw::PreferencesGroup::new()); prefs.add(&page);",
    ),
    (
        "linux.nav.no-bottom-tabs-desktop",
        "let tabs = gtk::StackSwitcher::new(); let bar = gtk::ActionBar::new(); bar.set_center_widget(Some(&tabs));",
        "let split = adw::NavigationSplitView::new(); let bar = gtk::ActionBar::new(); bar.pack_start(&action);",
    ),
    (
        "linux.dialog.adw-alert",
        "use gtk4::{Button, MessageDialog}; let question = MessageDialog::builder().build();",
        "let question = adw::AlertDialog::builder().build(); question.present(Some(&window));",
    ),
    (
        "linux.actions.single-suggested",
        'save.add_css_class("suggested-action"); discard.add_css_class("suggested-action");',
        'save.add_css_class("suggested-action"); discard.add_css_class("destructive-action");',
    ),
    (
        "linux.tokens.named-colors",
        'let style = ".editor { color: #334455; }";',
        'let style = ".editor { color: var(--window-fg-color); }";',
    ),
    (
        "linux.css.no-global-widget-override",
        'provider.load_from_data("headerbar, button:hover { padding: 0; }");',
        'provider.load_from_data(".editor headerbar, .editor button:hover { padding: 0; }");',
    ),
    (
        "linux.font.system-cjk-safe",
        'let css = r#".editor { font-family: "SF Pro Display"; }"#;',
        'let css = r#".editor { font-family: "Inter", "Noto Sans CJK SC", sans-serif; }"#;',
    ),
    (
        "linux.shell.no-root-webview",
        "let preview = webkit6::WebView::new(); let window = adw::ApplicationWindow::builder().content(&preview).build();",
        "let preview = webkit6::WebView::new(); let pane = adw::ToolbarView::new(); pane.set_content(Some(&preview)); "
        "let window = adw::ApplicationWindow::builder().content(&pane).build();",
    ),
    (
        "linux.a11y.icon-button-name",
        'let b = gtk::Button::from_icon_name("edit-copy-symbolic"); b.set_tooltip_text(Some("Copy"));',
        'let b = gtk::Button::from_icon_name("edit-copy-symbolic"); b.set_tooltip_text(Some("Copy")); '
        'b.update_property(&[gtk::accessible::Property::Label("Copy")]);',
    ),
    (
        "linux.list.no-tree-view",
        "let list = gtk4::TreeView::with_model(&model);",
        "let list = gtk4::ColumnView::new(Some(selection));",
    ),
    (
        "linux.style.no-prefer-dark",
        "settings.set_gtk_application_prefer_dark_theme(true);",
        "adw::StyleManager::default().set_color_scheme(adw::ColorScheme::Default);",
    ),
    (
        "TOK-003",
        "let sep = gtk4::Separator::new(gtk4::Orientation::Vertical);",
        "// faber-allow: semantic-separator separates independent action groups\n"
        "let sep = gtk4::Separator::new(gtk4::Orientation::Vertical);",
    ),
    (
        "linux.css.button-min-height",
        'let css = ".editor button { min-height: 23px; }";',
        'let css = ".editor button { min-height: 24px; }";',
    ),
    (
        "TOK-001",
        "let bar = gtk4::Box::builder().spacing(12).build();",
        "let bar = gtk4::Box::builder().spacing(ds_tokens::SPACE_MD).build();",
    ),
    (
        "OPT-003",
        'let title = gtk::Label::new(Some("Lorem ipsum"));',
        'let title = gtk::Label::new(Some("No documents"));',
    ),
]


def test_linux_pack_covers_all_static_and_runtime_patterns():
    rules = load_platform_rules("linux")
    citations = load_platform_citations("linux")
    patterns = load_platform_patterns("linux")
    assert len(patterns) == 9
    assert {r["id"] for r in rules} == {rid for pattern in patterns for rid in pattern["rule_ids"]}
    assert {r.get("engine_id", r["id"]) for r in rules if r["tier"] == "static"} == {p[0] for p in PAIRS}
    assert all(r["since"] == "4.16" and r["official_citation"] in citations for r in rules)
    assert all(c["url"].startswith("https://") and c["summary"] for c in citations.values())
    assert {r["id"] for r in rules if r["confidence"] == "advisory"} == {
        "linux.rubric.header-clutter",
        "linux.rubric.foreign-controls",
        "linux.rubric.sidebar-density",
    }


@pytest.mark.parametrize("rule,bad,repair", PAIRS, ids=[case[0] for case in PAIRS])
def test_linux_measured_pairs(rule, bad, repair):
    path = Path("src/main.rs")
    rows = analyze_rust(path, "fn build() {\n" + bad + "\n}")
    assert [f.rule_id for f in rows] == [rule]
    assert rows[0].confidence == "measured" and rows[0].line == 2
    expected = next(r for r in load_platform_rules("linux") if r.get("engine_id", r["id"]) == rule)
    assert rows[0].severity == expected["severity"]
    assert not analyze_rust(path, "fn build() {\n" + repair + "\n}")


@pytest.mark.parametrize(
    "snippet,rule",
    [
        ("let window = gtk4::ApplicationWindow::new(app);", "linux.adw.window"),
        ("let dialog = gtk::Dialog::with_buttons(None, None, flags, &[]);", "linux.dialog.adw-alert"),
        ('let theme = "#ff5f56";', "linux.chrome.no-fake-traffic-lights"),
        (
            "let chrome = adw::ApplicationWindow::builder().decorated(false).build();",
            "linux.chrome.no-fake-traffic-lights",
        ),
        ('let w = gtk::Window::new(); w.set_title(Some("Settings"));', "linux.prefs.adw"),
        ('let control = gtk::Button::builder().action_name("win.delete").build();', "linux.actions.single-suggested"),
        (
            'alert.set_response_appearance("delete", adw::ResponseAppearance::Suggested);',
            "linux.actions.single-suggested",
        ),
        (
            "let w = adw::ApplicationWindow::new(&app); w.set_content(Some(&webkit6::WebView::new()));",
            "linux.shell.no-root-webview",
        ),
        ('let b = gtk4::Button::builder().icon_name("save-symbolic").build();', "linux.a11y.icon-button-name"),
        ('let b = gtk4::Button::new(); b.set_icon_name("save-symbolic");', "linux.a11y.icon-button-name"),
        (
            'let bar = gtk::ActionBar::builder().css_classes(["bottom-tabs"]).build();',
            "linux.nav.no-bottom-tabs-desktop",
        ),
        ('settings.set_property("gtk-application-prefer-dark-theme", false);', "linux.style.no-prefer-dark"),
    ],
)
def test_linux_builders_and_setters(snippet, rule):
    assert [f.rule_id for f in analyze_rust(Path("main.rs"), snippet)] == [rule]


def test_native_css_and_rust_styles_have_identical_rules_and_line_numbers():
    css = """/* entry { color: #abcdef; } */
.editor button {
  min-height: 16px;
  color: #224466;
  font-family: "Segoe UI";
}
entry { background: var(--window-bg-color); }"""
    external = analyze_gtk_css(Path("theme.css"), css)
    inline = analyze_rust(Path("main.rs"), 'const CSS: &str = r#"' + css + '"#;')
    expected = [
        ("linux.css.button-min-height", 3),
        ("linux.tokens.named-colors", 4),
        ("linux.font.system-cjk-safe", 5),
        ("linux.css.no-global-widget-override", 7),
    ]
    assert [(f.rule_id, f.line) for f in external] == expected
    assert [(f.rule_id, f.line) for f in inline] == expected
    assert not analyze_gtk_css(Path("Generated/gtk-tokens.css"), css)
    assert not analyze_gtk_css(Path("theme.css"), '#cafe { background: url("icons.svg#abc"); }')


def test_action_budget_is_per_window_and_deduplicates_the_same_button():
    source = """
    fn build() {
        let first = adw::ApplicationWindow::new(app);
        let second = adw::ApplicationWindow::new(app);
        let save = gtk::Button::with_label("Save");
        let send = gtk::Button::with_label("Send");
        save.add_css_class("suggested-action");
        save.add_css_class("suggested-action");
        send.add_css_class("suggested-action");
        first.set_content(Some(&save));
        second.set_content(Some(&send));
    }
    fn unrelated() { save.add_css_class("suggested-action"); }
    """
    assert not analyze_rust(Path("main.rs"), source)
    nested = source.replace("first.set_content(Some(&save));", "first.set_content(Some(&group)); group.append(&save);")
    nested = nested.replace("second.set_content(Some(&send));", "group.append(&send);")
    assert [f.rule_id for f in analyze_rust(Path("main.rs"), nested)] == ["linux.actions.single-suggested"]


def test_examples_test_modules_and_scoped_exceptions_are_not_production_calls():
    code = """
    // gtk4::MessageDialog::new()
    /* Outer /* gtk4::ApplicationWindow::new() */ comment */
    let example = r#"gtk4::Dialog::new(); window.set_decorated(false); b.set_spacing(10);"#;
    let my_dialog = other::Dialog::new();
    let walk = "Wait until the traffic light is green";
    #[cfg(test)] mod tests { fn example() { let b = gtk::Button::from_icon_name("test"); } }
    // faber-allow: raw-gtk-window parent is supplied by the host
    let sheet = gtk4::ApplicationWindow::new(app);
    let toolbar = adw::ToolbarView::builder().content(&webkit6::WebView::new()).build();
    let win = adw::ApplicationWindow::builder().content(&toolbar).build();
    """
    assert not analyze_rust(Path("main.rs"), code)


def test_layout_chain_and_single_call_are_both_checked():
    code = """fn build(b: &gtk4::Box) {
        b.set_spacing(12);
        let c = gtk4::Box::builder()
            .margin_top(8)
            .margin_bottom(4)
            .build();
    }"""
    findings, meta = analyze_rust_with_meta(Path("main.rs"), code)
    assert meta["parser_backend"] in {"tree-sitter", "fallback"}
    assert [(f.rule_id, f.line) for f in findings] == [("TOK-001", 2), ("TOK-001", 4), ("TOK-001", 5)]


@pytest.mark.parametrize(
    "source,expected",
    [
        ('let ok = r#"fn sample() { let traffic_lights = mock(); }"#;', []),
        (
            'let status = "faber-allow: raw-gtk-window reason"; let a = gtk::ApplicationWindow::new(app);',
            ["linux.adw.window"],
        ),
        ("let bar = gtk4::HeaderBar::new(); let win = adw::ApplicationWindow::new(app);", ["linux.adw.window"]),
        (
            "let w = adw::ApplicationWindow::builder().content(&adw::ToolbarView::builder()"
            ".content(&webkit6::WebView::new()).build()).build();",
            [],
        ),
        (
            'let b = gtk::Button::builder().icon_name("copy-symbolic").label("").tooltip_text("").build();',
            ["linux.a11y.icon-button-name"],
        ),
        (
            'let b = gtk::Button::from_icon_name("copy-symbolic"); b.set_tooltip_text(Some("")); '
            'b.update_property(&[gtk::accessible::Property::Label("Copy")]);',
            ["linux.a11y.icon-button-name"],
        ),
        ('settings.set_gtk_font_name(Some("Inter 12"));', ["linux.font.system-cjk-safe"]),
        ("let bottom_tabs = gtk4::ActionBar::new();", ["linux.nav.no-bottom-tabs-desktop"]),
        ("fn build(label: &'static str) { /* gtk::Dialog::new() */ }", []),
        ('let css = r#"/* button { color: #ff0000; } */ .preview { color: var(--accent-color); }"#;', []),
    ],
)
def test_linux_structural_boundaries(source, expected):
    assert [f.rule_id for f in analyze_rust(Path("src/view.rs"), source)] == expected


def test_no_silent_loss_of_populated_runtime_contracts():
    for rule in load_platform_rules("linux"):
        if rule["confidence"] == "measured":
            assert rule["threshold"] and rule["golden_snippet"]


def test_unified_linux_audit_routes_gtk_css_and_maps_legacy_warning(tmp_path):
    source, style = tmp_path / "main.rs", tmp_path / "theme.css"
    source.write_text("let rule = gtk4::Separator::new(gtk4::Orientation::Vertical);")
    style.write_text(".editor button { min-height: 20px; }")
    report = run_unified_audit(platform="linux", target_path=tmp_path, strict=False)
    assert report["exitCode"] == 1
    by_id = {f["ruleId"]: f for f in report["findings"]}
    assert set(by_id) == {
        "linux.layout.semantic-separator",
        "linux.css.button-min-height",
    }
    assert by_id["linux.layout.semantic-separator"]["severity"] == "error"
    assert by_id["linux.css.button-min-height"]["severity"] == "warning"
    assert all(f["officialCitation"] and f["nativeFix"] for f in report["findings"])
    source.write_text("// faber-allow: semantic-separator distinct actions\n" + source.read_text())
    assert run_unified_audit(platform="linux", target_path=tmp_path, strict=False)["exitCode"] == 0
    assert run_unified_audit(platform="linux", target_path=tmp_path, strict=True)["exitCode"] == 1
    style.write_text(".editor button { color: var(--window-fg-color); }")
    repaired = run_unified_audit(platform="linux", target_path=tmp_path, strict=True)
    assert repaired["exitCode"] == 0 and not repaired["findings"]
    assert repaired["suppressed"][0]["reason"] == "distinct actions"
