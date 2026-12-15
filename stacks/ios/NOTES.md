# iOS / iPadOS Stack Cartridge (`stacks/ios`)

## 1. Platform Baseline & Design System
- **SDK Baseline:** iOS / iPadOS 26.0+ (`Xcode 26`, `swift-6.2`)
- **Design System:** Apple Liquid Glass HIG (pure declarative SwiftUI; zero UIKit window chrome hacks)
- **Token File:** `Generated/DS.swift`
- **Supported Archetypes:** `studio.three-pane`, `list-detail`, `settings.grouped`
- **Unsupported Archetypes:** `utility.menu-bar` (returns explicit `UNSUPPORTED` at compile/gate time)

## 2. Adaptive Layout & Size Classes (`XPL-001` / `XPL-002`)
- **Compact (`phone-portrait`, `cover`):** Single-pane `NavigationStack` or collapsing `NavigationSplitView` with bottom `TabView` / floating Liquid Glass tab bar; respects `.safeAreaInset(edge: .bottom)` and keyboard avoidance.
- **Compact Height (`phone-landscape`, `duo-foldable`):** Adaptive compact rail / two-pane split; never clips toolbars or top safe area.
- **Regular (`unfolded-tablet`, `desktop` / iPadOS Stage Manager):** Multi-column `NavigationSplitView` (sidebar + content + inspector) with native `.inspector(isPresented:)` and `.toolbar` Liquid Glass materials.
- **CJK IME Guard (`STA-001`):** Text composers must guard marked/composing text (`hasMarkedText()` / native SwiftUI `TextField` / `TextEditor` submission handling) so Enter confirms IME candidates instead of premature send.

## 3. Capture Harness (`stacks/ios/capture.py`)
- **Transport:** `xcrun simctl` + `xcodebuild test` (XCUITest) on an idle macOS ARM64 host (never runs GUI/Simulator on Caesar's active workstation).
- **Lifecycle:** `PREFLIGHT -> BOOT_SIM -> BUILD -> INSTALL -> DRIVE (XCUITest) -> SETTLE -> CAPTURE (simctl io screenshot) -> COLLECT -> SHUTDOWN`.
- **Honest `SKIPPED` Policy:** If the host is non-Darwin, `xcodebuild` / `simctl` is missing, or no available iOS simulator runtime is installed (`xcrun simctl list runtimes --json`), `capture.py` emits a canonical JSON receipt with `"verdict": "SKIPPED"` and `"status": "UNSUPPORTED_ENV"`. It never fabricates a `PASS`.

## 4. Compile Probe (`stacks/ios/probes/`)
- `SwiftUIProbe.swift` verifies that iOS 26 SwiftUI APIs (`NavigationSplitView`, `horizontalSizeClass`, `.safeAreaInset`, `GlassEffect` / native materials, Dynamic Type) compile cleanly against the pinned `iphonesimulator` SDK.
