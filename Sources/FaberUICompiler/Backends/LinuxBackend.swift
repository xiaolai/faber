import FaberSpecRegistry
import FaberTokens
import Foundation

/// Linux Rust `gtk4-rs` / `libadwaita-rs` zero-Faber-runtime spike backend using `Generated/ds_tokens.rs`.
public struct LinuxBackend: SpikeEmitter, Sendable {
    public let platform: PlatformID = .linux

    public init() {}

    public func emit(
        document: FaberUIDocument,
        tokens: ResolvedTokenSet,
        rawTokensJSON: String
    ) throws -> SpikeCompilationResult {
        guard document.archetype.isSupported(on: platform) else {
            return .unsupported(
                platform: platform,
                archetype: document.archetype,
                reason: "UNSUPPORTED: Archetype '\(document.archetype.rawValue)' is macOS-only and unsupported on Linux."
            )
        }

        let crateName = Self.snakeIdentifier(from: document.app.name) + "_spike"
        let resolver = RustTokenResolver(tokens: tokens)

        let extraFiles: [SpikeFile] = [
            SpikeFile(
                relativePath: "Cargo.toml",
                content: renderCargoToml(crateName: crateName, document: document)
            ),
            SpikeFile(
                relativePath: "App/main.rs",
                content: renderMainRS(document: document)
            ),
            SpikeFile(
                relativePath: "App/window.rs",
                content: renderWindowRS(document: document, resolver: resolver)
            ),
            SpikeFile(
                relativePath: "Harness/harness.rs",
                content: renderHarnessRS(document: document)
            ),
            SpikeFile(
                relativePath: "verify.sh",
                content: renderVerifyScript(),
                executable: true
            ),
        ]

        let spike = try CanonicalSpikeBuilder.assemble(
            platform: platform,
            document: document,
            tokens: tokens,
            rawTokensJSON: rawTokensJSON,
            extraFiles: extraFiles,
            secondaryTokenEcosystems: [.gtkcss]
        )
        return .emitted(spike)
    }

    // MARK: - Cargo.toml

    private func renderCargoToml(crateName: String, document: FaberUIDocument) -> String {
        """
        [package]
        name = "\(crateName)"
        version = "0.1.0"
        edition = "2024"

        [[bin]]
        name = "\(crateName)"
        path = "App/main.rs"

        [dependencies]
        gtk4 = { version = "0.9", features = ["v4_16"] }
        libadwaita = { version = "0.7", features = ["v1_6"] }
        """ + "\n"
    }

    // MARK: - App/main.rs

    private func renderMainRS(document: FaberUIDocument) -> String {
        """
        #[path = "../Generated/ds_tokens.rs"]
        mod ds_tokens;
        mod window;

        use libadwaita as adw;
        use adw::prelude::*;

        fn main() {
            let app = adw::Application::builder()
                .application_id("\(escapeRust(document.app.bundleId))")
                .build();

            app.connect_activate(|app| {
                let win = window::build_window(app);
                win.present();
            });

            app.run();
        }
        """ + "\n"
    }

    // MARK: - App/window.rs

    private func renderWindowRS(
        document: FaberUIDocument,
        resolver: RustTokenResolver
    ) -> String {
        let spaceSm = resolver.dimension("space.sm")
        let spaceMd = resolver.dimension("space.md")
        let sidebarMin = resolver.dimension("layout.sidebarMin")
        let inspectorMin = resolver.dimension("layout.inspectorMin")

        let headerButtons = document.actions.map { action -> String in
            let gtkIcon = document.symbolTable.symbol(for: action.symbolId)?.gtkIcon ?? "document-edit-symbolic"
            let label = escapeRust(action.accessibilityLabel)
            return """
                let btn_\(Self.snakeIdentifier(from: action.id)) = gtk4::Button::builder()
                    .icon_name("\(escapeRust(gtkIcon))")
                    .tooltip_text("\(label)")
                    .build();
                btn_\(Self.snakeIdentifier(from: action.id)).update_property(&[gtk4::accessible::Property::Label("\(label)")]);
                header_bar.pack_end(&btn_\(Self.snakeIdentifier(from: action.id)));
            """
        }.joined(separator: "\n")

        let sectionRows = document.sections.map { sec -> String in
            """
                let sec_label = gtk4::Label::builder()
                    .label("\(escapeRust(sec.title))")
                    .xalign(0.0)
                    .build();
                sidebar_box.append(&sec_label);
            """
        }.joined(separator: "\n")

        let layoutAssembly: String
        switch document.archetype {
        case .studioThreePane:
            layoutAssembly = """
                let inspector_box = gtk4::Box::builder()
                    .orientation(gtk4::Orientation::Vertical)
                    .spacing(\(spaceSm) as i32)
                    .margin_top(\(spaceMd) as i32)
                    .margin_bottom(\(spaceMd) as i32)
                    .margin_start(\(spaceMd) as i32)
                    .margin_end(\(spaceMd) as i32)
                    .width_request(\(inspectorMin) as i32)
                    .build();
                inspector_box.append(&gtk4::Label::new(Some("Inspector")));

                let inner_split = adw::OverlaySplitView::builder()
                    .content(&stage_box)
                    .sidebar(&inspector_box)
                    .sidebar_position(gtk4::PackType::End)
                    .build();

                let content_page = adw::NavigationPage::builder()
                    .title("\(escapeRust(document.app.name))")
                    .child(&inner_split)
                    .build();

                let sidebar_page = adw::NavigationPage::builder()
                    .title("Workspace")
                    .child(&sidebar_box)
                    .build();

                let split_view = adw::NavigationSplitView::builder()
                    .sidebar(&sidebar_page)
                    .content(&content_page)
                    .build();

                toolbar_view.set_content(Some(&split_view));
            """
        case .listDetail:
            layoutAssembly = """
                let content_page = adw::NavigationPage::builder()
                    .title("Detail")
                    .child(&stage_box)
                    .build();

                let sidebar_page = adw::NavigationPage::builder()
                    .title("Items")
                    .child(&sidebar_box)
                    .build();

                let split_view = adw::NavigationSplitView::builder()
                    .sidebar(&sidebar_page)
                    .content(&content_page)
                    .build();

                toolbar_view.set_content(Some(&split_view));
            """
        case .settingsGrouped:
            layoutAssembly = """
                let prefs_page = adw::PreferencesPage::new();
                let prefs_group = adw::PreferencesGroup::builder()
                    .title("\(escapeRust(document.app.name))")
                    .description("\(escapeRust(document.app.subtitle))")
                    .build();
                prefs_group.add(&stage_box);
                prefs_page.add(&prefs_group);
                toolbar_view.set_content(Some(&prefs_page));
            """
        case .utilityMenuBar:
            layoutAssembly = ""
        }

        return """
        use crate::ds_tokens;
        use gtk4::prelude::*;
        use libadwaita as adw;
        use adw::prelude::*;

        pub fn build_window(app: &adw::Application) -> adw::ApplicationWindow {
            let css_provider = gtk4::CssProvider::new();
            css_provider.load_from_string(include_str!("../Generated/gtk-tokens.css"));
            if let Some(display) = gtk4::gdk::Display::default() {
                gtk4::style_context_add_provider_for_display(
                    &display,
                    &css_provider,
                    gtk4::STYLE_PROVIDER_PRIORITY_APPLICATION,
                );
            }

            let header_bar = adw::HeaderBar::new();
        \(headerButtons)

            let sidebar_box = gtk4::Box::builder()
                .orientation(gtk4::Orientation::Vertical)
                .spacing(\(spaceSm) as i32)
                .margin_top(\(spaceMd) as i32)
                .margin_bottom(\(spaceMd) as i32)
                .margin_start(\(spaceMd) as i32)
                .margin_end(\(spaceMd) as i32)
                .width_request(\(sidebarMin) as i32)
                .build();
        \(sectionRows)

            let stage_box = gtk4::Box::builder()
                .orientation(gtk4::Orientation::Vertical)
                .spacing(\(spaceMd) as i32)
                .margin_top(\(spaceMd) as i32)
                .margin_bottom(\(spaceMd) as i32)
                .margin_start(\(spaceMd) as i32)
                .margin_end(\(spaceMd) as i32)
                .css_classes(vec!["card".to_string()])
                .build();

            let title_label = gtk4::Label::builder()
                .label("\(escapeRust(document.app.name))")
                .xalign(0.0)
                .build();
            let subtitle_label = gtk4::Label::builder()
                .label("\(escapeRust(document.app.subtitle))")
                .xalign(0.0)
                .build();
            let provenance_label = gtk4::Label::builder()
                .label(ds_tokens::PROVENANCE_SHA256)
                .xalign(0.0)
                .build();

            stage_box.append(&title_label);
            stage_box.append(&subtitle_label);
            stage_box.append(&provenance_label);

            let toolbar_view = adw::ToolbarView::new();
            toolbar_view.add_top_bar(&header_bar);

        \(layoutAssembly)

            adw::ApplicationWindow::builder()
                .application(app)
                .title("\(escapeRust(document.app.name))")
                .content(&toolbar_view)
                .build()
        }
        """ + "\n"
    }

    // MARK: - Harness/harness.rs

    private func renderHarnessRS(document: FaberUIDocument) -> String {
        let entries = document.fixtures.map { cell -> String in
            """
                HarnessCell {
                    id: "\(escapeRust(cell.id))",
                    label: "\(escapeRust(cell.label))",
                    state: "\(escapeRust(cell.state.rawValue))",
                    appearance: "\(escapeRust(cell.appearance.rawValue))",
                    viewport: "\(escapeRust(cell.viewport.rawValue))",
                    locale: "\(escapeRust(cell.locale))",
                },
            """
        }.joined(separator: "\n")

        return """
        #[allow(dead_code)]
        pub struct HarnessCell {
            pub id: &'static str,
            pub label: &'static str,
            pub state: &'static str,
            pub appearance: &'static str,
            pub viewport: &'static str,
            pub locale: &'static str,
        }

        #[allow(dead_code)]
        pub const SPARSE_CELLS: &[HarnessCell] = &[
        \(entries)
        ];
        """ + "\n"
    }

    // MARK: - verify.sh

    private func renderVerifyScript() -> String {
        """
        #!/usr/bin/env bash
        set -euo pipefail
        ROOT="$(cd "$(dirname "$0")" && pwd)"
        cd "$ROOT"
        echo "Verifying standalone Linux GTK4/Libadwaita Rust spike in $ROOT"
        test -f "tokens.json"
        test -f "faber.ui.json"
        test -f "faber.lock.json"
        test -f "Generated/ds_tokens.rs"
        test -f "Generated/gtk-tokens.css"
        test -f "Cargo.toml"
        test -f "App/main.rs"
        test -f "App/window.rs"
        test -f "Harness/harness.rs"
        echo "OK: Linux GTK4/Libadwaita spike artifacts verified with zero Faber runtime dependency."
        """ + "\n"
    }

    private static func snakeIdentifier(from raw: String) -> String {
        let parts = raw.split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }.filter { !$0.isEmpty }
        let joined = parts.joined(separator: "_")
        if joined.isEmpty { return "faber_app" }
        if joined.first?.isNumber == true { return "app_\(joined)" }
        return joined
    }

    private func escapeRust(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

private struct RustTokenResolver: Sendable {
    private let dimensionPaths: Set<String>
    private let fallbackDimension: String

    init(tokens: ResolvedTokenSet) {
        var dims: Set<String> = []
        for token in tokens.tokens {
            if case .dimension = token.value {
                dims.insert(token.path)
            }
        }
        self.dimensionPaths = dims
        self.fallbackDimension = dims.sorted().first ?? "space.md"
    }

    func dimension(_ path: String) -> String {
        let resolved = dimensionPaths.contains(path) ? path : fallbackDimension
        return "ds_tokens::dimensions::\(Self.screamingSnake(resolved))"
    }

    private static func screamingSnake(_ path: String) -> String {
        let raw = path.split { !$0.isLetter && !$0.isNumber }.map { $0.uppercased() }.joined(separator: "_")
        if raw.first?.isNumber == true { return "T_\(raw)" }
        return raw.isEmpty ? "TOKEN" : raw
    }
}
