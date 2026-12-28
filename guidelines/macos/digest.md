# macOS 26 and 27 · SwiftUI

Use a resizable `WindowGroup` or `DocumentGroup` with a `NavigationSplitView` and system toolbar. The sidebar changes destinations. An inspector follows the selected item. Put app-wide preferences in the Settings scene and keep Command-comma available.

## Source review

Run `faber audit . --platform macos --static --json`. Keep traffic lights, dragging and toolbar ownership with the system. Group custom glass siblings in a `GlassEffectContainer`. Bind `List(selection:)` with `.tag(...)` rows in `.listStyle(.sidebar)` rather than pairing `.buttonStyle(.plain)` with `.listRowBackground(...)`. Give a scrolling sheet a usable minimum and ideal size and size anchored popovers to their content. Use semantic colors, spacing tokens, named symbol buttons and a steady menu-bar template image.

## Measured review

Faber uses the [Apple default control size](https://developer.apple.com/design/human-interface-guidelines/accessibility) of 28 by 28 pt as its working floor. Measure the hit region independently of the symbol. Declare toolbar rows so the grader can check vertical centers within 1 pt. Inspect light and dark appearances, a narrow window with the inspector open, a populated list and a CJK input session. Check that Return commits a candidate without prematurely sending it.

Run `faber audit . --platform macos --assets --json` for Dock, menu-bar, and Mach-O SDK compatibility checks. The Dock background fills the canvas and the system adds the mask. Check that the foreground still reads at a small size, the tray image survives at 18 pt, and built macOS executables record `LC_BUILD_VERSION sdk >= 26.0` when `faber.yaml` declares `platforms.macos.targetOS >= 26.0` (older SDK stamps disable Liquid Glass).

## Advisory review

Use `--rubric` on the captured workspace. Cite the bounds where a sidebar competes with the document or overlapping materials obscure a command. These judgments stay advisory under strict mode. See the [patterns](patterns.yaml) and [source notes](citations.json).
