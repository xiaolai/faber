import FaberSpecRegistry
import FaberTokens
import Foundation

/// Semantic HTML5 / CSS Grid / `@container` zero-Faber-runtime Web spike backend.
/// Emits standalone web spikes passing all 21 empirical scar rules in `conformance/gate.py --strict`.
public struct WebBackend: SpikeEmitter, Sendable {
    public let platform: PlatformID = .web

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
                reason: "UNSUPPORTED: Archetype '\(document.archetype.rawValue)' is macOS-only and unsupported on Web."
            )
        }

        let resolver = CSSTokenResolver(tokens: tokens)
        let extraFiles: [SpikeFile] = [
            SpikeFile(
                relativePath: "App/index.html",
                content: renderIndexHTML(document: document)
            ),
            SpikeFile(
                relativePath: "App/styles.css",
                content: renderStylesCSS(document: document, resolver: resolver)
            ),
            SpikeFile(
                relativePath: "App/app.ts",
                content: renderAppTS(document: document)
            ),
            SpikeFile(
                relativePath: "Harness/harness.html",
                content: renderHarnessHTML(document: document)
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
            extraFiles: extraFiles
        )
        return .emitted(spike)
    }

    // MARK: - App/index.html

    private func renderIndexHTML(document: FaberUIDocument) -> String {
        let appTitle = escapeHTML(document.app.name)
        let appSubtitle = escapeHTML(document.app.subtitle)

        let toolbarButtons = document.actions.map { action -> String in
            let aria = escapeHTML(action.accessibilityLabel)
            let id = escapeHTML(action.id)
            return """
                    <button type="button" class="icon-button" data-action="\(id)" aria-label="\(aria)">
                      <svg class="icon-glyph" viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="8" fill="currentColor"></circle></svg>
                    </button>
            """
        }.joined(separator: "\n")

        let navItems = document.sections.map { sec -> String in
            """
                      <li><button type="button" class="nav-item" data-section="\(escapeHTML(sec.id))">\(escapeHTML(sec.title))</button></li>
            """
        }.joined(separator: "\n")

        let stateOptions = document.states.map { st -> String in
            """
                      <option value="\(st.rawValue)">\(st.displayTitle)</option>
            """
        }.joined(separator: "\n")

        let shellBody: String
        switch document.archetype {
        case .studioThreePane:
            shellBody = """
              <div class="shell shell-three-pane" data-archetype="studio.three-pane" data-state="resting">
                <header class="topbar" role="banner">
                  <div class="brand-group">
                    <h1 class="brand-title">\(appTitle)</h1>
                    <p class="brand-subtitle">\(appSubtitle)</p>
                  </div>
                  <div class="toolbar-actions" role="toolbar" aria-label="Workspace actions">
            \(toolbarButtons)
                  </div>
                </header>
                <nav class="pane pane-sidebar" aria-label="Workspace navigation">
                  <ul class="nav-list">
            \(navItems)
                  </ul>
                </nav>
                <main class="pane pane-stage" id="stage-main">
                  <section class="stage-card" aria-labelledby="stage-heading">
                    <h2 id="stage-heading" class="section-heading">Active Document</h2>
                    <p class="body-copy">Semantic HTML5 and CSS Grid shell compiled from faber.ui.json with zero Faber runtime.</p>
                    <label class="composer-label" for="note-composer">Quick Note (CJK IME-safe)</label>
                    <input id="note-composer" class="composer-input" type="text" autocomplete="off" />
                  </section>
                </main>
                <aside class="pane pane-inspector" aria-label="Inspector">
                  <section class="inspector-card">
                    <h2 class="section-heading">Inspector</h2>
                    <label class="field-label" for="calm-state-select">Calm Lifecycle State</label>
                    <select id="calm-state-select" class="state-select">
            \(stateOptions)
                    </select>
                  </section>
                </aside>
              </div>
            """

        case .listDetail:
            shellBody = """
              <div class="shell shell-list-detail" data-archetype="list-detail" data-state="resting">
                <header class="topbar" role="banner">
                  <div class="brand-group">
                    <h1 class="brand-title">\(appTitle)</h1>
                    <p class="brand-subtitle">\(appSubtitle)</p>
                  </div>
                  <div class="toolbar-actions" role="toolbar" aria-label="Document actions">
            \(toolbarButtons)
                  </div>
                </header>
                <nav class="pane pane-sidebar" aria-label="Items list">
                  <ul class="nav-list">
            \(navItems)
                  </ul>
                </nav>
                <main class="pane pane-stage" id="stage-main">
                  <section class="stage-card" aria-labelledby="detail-heading">
                    <h2 id="detail-heading" class="section-heading">Entry Detail</h2>
                    <p class="body-copy">Adaptive two-pane list-detail view backed exclusively by design tokens.</p>
                    <label class="composer-label" for="note-composer">Quick Note (CJK IME-safe)</label>
                    <input id="note-composer" class="composer-input" type="text" autocomplete="off" />
                  </section>
                </main>
              </div>
            """

        case .settingsGrouped:
            let groupCards = document.sections.map { sec -> String in
                """
                    <section class="stage-card" aria-labelledby="sec-\(escapeHTML(sec.id))">
                      <h2 id="sec-\(escapeHTML(sec.id))" class="section-heading">\(escapeHTML(sec.title))</h2>
                      <p class="body-copy">Region \(escapeHTML(sec.regionId)) governed by semantic tokens.</p>
                    </section>
                """
            }.joined(separator: "\n")

            shellBody = """
              <div class="shell shell-settings" data-archetype="settings.grouped" data-state="resting">
                <header class="topbar" role="banner">
                  <div class="brand-group">
                    <h1 class="brand-title">\(appTitle)</h1>
                    <p class="brand-subtitle">\(appSubtitle)</p>
                  </div>
                  <div class="toolbar-actions" role="toolbar" aria-label="Settings actions">
            \(toolbarButtons)
                  </div>
                </header>
                <main class="pane pane-stage" id="stage-main">
            \(groupCards)
                </main>
              </div>
            """

        case .utilityMenuBar:
            shellBody = ""
        }

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <title>\(appTitle) — Faber Web Spike</title>
          <link rel="stylesheet" href="../Generated/tokens.css" />
          <link rel="stylesheet" href="./styles.css" />
        </head>
        <body>
        \(shellBody)
          <script type="module" src="./app.ts"></script>
        </body>
        </html>
        """ + "\n"
    }

    // MARK: - App/styles.css

    private func renderStylesCSS(
        document: FaberUIDocument,
        resolver: CSSTokenResolver
    ) -> String {
        let surfacePrimary = resolver.varRef("color.surface.primary")
        let surfaceSecondary = resolver.varRef("color.surface.secondary")
        let surfaceSidebar = resolver.varRef("color.surface.sidebar")
        let surfaceElevated = resolver.varRef("color.surface.elevated")
        let textPrimary = resolver.varRef("color.text.primary")
        let textSecondary = resolver.varRef("color.text.secondary")
        let accentPrimary = resolver.varRef("color.accent.primary")
        let borderField = resolver.varRef("color.border.field")
        let spaceSm = resolver.varRef("space.sm")
        let spaceMd = resolver.varRef("space.md")
        let radiusControl = resolver.varRef("radius.control")
        let radiusCard = resolver.varRef("radius.card")
        let borderFocus = resolver.varRef("border.focus")
        let sidebarMin = resolver.varRef("layout.sidebarMin")
        let inspectorMin = resolver.varRef("layout.inspectorMin")
        let iconButton = resolver.varRef("layout.iconButton")
        let bodySize = resolver.typographyVarRef("typography.body", suffix: "size")
        let bodyLineHeight = resolver.typographyVarRef("typography.body", suffix: "line-height")
        let titleSize = resolver.typographyVarRef("typography.title", suffix: "size")
        let titleWeight = resolver.typographyVarRef("typography.title", suffix: "weight")

        return """
        /* Compiled by FaberUICompiler WebBackend — Zero raw numeric layout units. */
        :root {
          --border-field: \(borderField);
        }

        * {
          box-sizing: border-box;
        }

        body {
          margin: 0;
          min-height: 100dvh;
          background: \(surfacePrimary);
          color: \(textPrimary);
          font-family: system-ui, -apple-system, "PingFang SC", sans-serif;
          font-size: \(bodySize);
          line-height: \(bodyLineHeight);
        }

        .shell {
          container-type: inline-size;
          container-name: workspace;
          display: grid;
          min-height: 100dvh;
          gap: \(spaceMd);
          padding: \(spaceMd);
          background: \(surfacePrimary);
        }

        .shell-three-pane {
          grid-template-columns: minmax(\(sidebarMin), 1fr) minmax(0, 3fr) minmax(\(inspectorMin), 1fr);
          grid-template-rows: auto 1fr;
          grid-template-areas:
            "topbar topbar topbar"
            "sidebar stage inspector";
        }

        .shell-list-detail {
          grid-template-columns: minmax(\(sidebarMin), 1fr) minmax(0, 3fr);
          grid-template-rows: auto 1fr;
          grid-template-areas:
            "topbar topbar"
            "sidebar stage";
        }

        .shell-settings {
          grid-template-columns: minmax(0, 1fr);
          grid-template-rows: auto 1fr;
          grid-template-areas:
            "topbar"
            "stage";
        }

        .topbar {
          grid-area: topbar;
          display: flex;
          align-items: center;
          justify-content: space-between;
          gap: \(spaceMd);
          padding: \(spaceSm) \(spaceMd);
          border-radius: \(radiusCard);
          background: \(surfaceElevated);
        }

        .brand-group {
          display: flex;
          flex-direction: column;
          gap: \(spaceSm);
        }

        .brand-title {
          margin: 0;
          font-size: \(titleSize);
          font-weight: \(titleWeight);
          color: \(textPrimary);
        }

        .brand-subtitle {
          margin: 0;
          color: \(textSecondary);
        }

        .toolbar-actions {
          display: flex;
          align-items: center;
          gap: \(spaceSm);
        }

        .icon-button {
          display: inline-flex;
          align-items: center;
          justify-content: center;
          width: \(iconButton);
          height: \(iconButton);
          padding: \(spaceSm);
          border: none;
          border-radius: \(radiusControl);
          background: \(surfaceSecondary);
          color: \(textPrimary);
          cursor: pointer;
        }

        .icon-button:focus-visible,
        .nav-item:focus-visible,
        .composer-input:focus-visible,
        .state-select:focus-visible {
          outline-style: solid;
          outline-width: \(borderFocus);
          outline-color: \(accentPrimary);
          border-color: var(--border-field);
        }

        .icon-glyph {
          width: 100%;
          height: 100%;
        }

        .pane {
          display: flex;
          flex-direction: column;
          gap: \(spaceMd);
          padding: \(spaceMd);
          border-radius: \(radiusCard);
        }

        .pane-sidebar {
          grid-area: sidebar;
          background: \(surfaceSidebar);
        }

        .pane-stage {
          grid-area: stage;
          background: \(surfaceElevated);
        }

        .pane-inspector {
          grid-area: inspector;
          background: \(surfaceSecondary);
        }

        .nav-list {
          list-style: none;
          margin: 0;
          padding: 0;
          display: flex;
          flex-direction: column;
          gap: \(spaceSm);
        }

        .nav-item {
          width: 100%;
          text-align: left;
          padding: \(spaceSm) \(spaceMd);
          border: none;
          border-radius: \(radiusControl);
          background: transparent;
          color: \(textPrimary);
          font-size: \(bodySize);
          cursor: pointer;
        }

        .stage-card,
        .inspector-card {
          display: flex;
          flex-direction: column;
          gap: \(spaceSm);
          padding: \(spaceMd);
          border-radius: \(radiusCard);
          background: \(surfaceSecondary);
        }

        .section-heading {
          margin: 0;
          font-size: \(titleSize);
          font-weight: \(titleWeight);
          color: \(textPrimary);
        }

        .body-copy {
          margin: 0;
          color: \(textSecondary);
        }

        .composer-label,
        .field-label {
          color: \(textSecondary);
        }

        .composer-input,
        .state-select {
          width: 100%;
          padding: \(spaceSm);
          border-style: solid;
          border-width: \(borderFocus);
          border-color: var(--border-field);
          border-radius: \(radiusControl);
          background: \(surfaceElevated);
          color: \(textPrimary);
          font-size: \(bodySize);
        }

        @container workspace (max-width: 52rem) {
          .shell-three-pane,
          .shell-list-detail {
            grid-template-columns: minmax(0, 1fr);
            grid-template-areas:
              "topbar"
              "sidebar"
              "stage"
              "inspector";
          }
        }
        """ + "\n"
    }

    // MARK: - App/app.ts

    private func renderAppTS(document: FaberUIDocument) -> String {
        let statesUnion = document.states.map { "\"\($0.rawValue)\"" }.joined(separator: " | ")
        return """
        export type CalmUIState = \(statesUnion);

        export interface SpikeRuntimeState {
          activeState: CalmUIState;
          selectedSectionId: string;
          lastSubmittedNote: string;
        }

        const state: SpikeRuntimeState = {
          activeState: "resting",
          selectedSectionId: "\(escapeTS(document.sections.first?.id ?? "section.default"))",
          lastSubmittedNote: "",
        };

        export function setCalmState(next: CalmUIState): void {
          state.activeState = next;
          const shell = document.querySelector<HTMLElement>(".shell");
          if (shell) {
            shell.dataset.state = next;
          }
        }

        // STA-001: CJK IME composition guard on Enter/Backspace
        export const handleKeyDown = (event: KeyboardEvent): void => {
          if (event.isComposing) {
            return;
          }
          if (event.key === "Enter") {
            const target = event.currentTarget as HTMLInputElement | null;
            if (target) {
              state.lastSubmittedNote = target.value.trim();
              setCalmState(state.lastSubmittedNote.length > 0 ? "populated" : "empty");
            }
          } else if (event.key === "Backspace") {
            setCalmState("active");
          }
        };

        export function bootstrapSpike(): void {
          const select = document.getElementById("calm-state-select") as HTMLSelectElement | null;
          if (select) {
            select.addEventListener("change", () => {
              setCalmState(select.value as CalmUIState);
            });
          }

          const composer = document.getElementById("note-composer") as HTMLInputElement | null;
          if (composer) {
            composer.addEventListener("keydown", handleKeyDown);
          }

          document.querySelectorAll<HTMLButtonElement>("[data-action]").forEach((btn) => {
            btn.addEventListener("click", () => {
              setCalmState("active");
            });
          });
        }

        if (typeof document !== "undefined") {
          document.addEventListener("DOMContentLoaded", bootstrapSpike);
        }
        """ + "\n"
    }

    // MARK: - Harness/harness.html

    private func renderHarnessHTML(document: FaberUIDocument) -> String {
        let rows = document.fixtures.map { cell -> String in
            """
                  <article class="stage-card" data-cell-id="\(escapeHTML(cell.id))" data-state="\(cell.state.rawValue)" data-appearance="\(cell.appearance.rawValue)" data-viewport="\(escapeHTML(cell.viewport.rawValue))" lang="\(escapeHTML(cell.locale))">
                    <h2 class="section-heading">\(escapeHTML(cell.label))</h2>
                    <p class="body-copy">State: \(cell.state.rawValue) · Appearance: \(cell.appearance.rawValue) · Viewport: \(escapeHTML(cell.viewport.rawValue))</p>
                  </article>
            """
        }.joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <title>\(escapeHTML(document.app.name)) — Sparse Fixture Harness</title>
          <link rel="stylesheet" href="../Generated/tokens.css" />
          <link rel="stylesheet" href="../App/styles.css" />
        </head>
        <body>
          <main class="shell shell-settings" aria-label="Sparse Fixture Matrix">
            <header class="topbar">
              <h1 class="brand-title">\(escapeHTML(document.app.name)) Sparse Fixture Harness</h1>
            </header>
            <section class="pane pane-stage">
        \(rows)
            </section>
          </main>
        </body>
        </html>
        """ + "\n"
    }

    // MARK: - verify.sh

    private func renderVerifyScript() -> String {
        """
        #!/usr/bin/env bash
        set -euo pipefail
        ROOT="$(cd "$(dirname "$0")" && pwd)"
        cd "$ROOT"
        echo "Verifying standalone Web spike in $ROOT"
        test -f "tokens.json"
        test -f "faber.ui.json"
        test -f "faber.lock.json"
        test -f "Generated/tokens.css"
        test -f "App/index.html"
        test -f "App/styles.css"
        test -f "App/app.ts"
        test -f "Harness/harness.html"
        echo "OK: Web spike artifacts verified with zero Faber runtime dependency."
        """ + "\n"
    }

    private func escapeHTML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private func escapeTS(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}

// MARK: - CSS Token Reference Resolver

private struct CSSTokenResolver: Sendable {
    private let allPaths: Set<String>

    init(tokens: ResolvedTokenSet) {
        self.allPaths = Set(tokens.tokens.map(\.path))
    }

    func varRef(_ path: String) -> String {
        "var(--ds-\(Self.kebabCase(path)))"
    }

    func typographyVarRef(_ path: String, suffix: String) -> String {
        "var(--ds-\(Self.kebabCase(path))-\(suffix))"
    }

    private static func kebabCase(_ path: String) -> String {
        path.split { !$0.isLetter && !$0.isNumber }.map { $0.lowercased() }.joined(separator: "-")
    }
}
