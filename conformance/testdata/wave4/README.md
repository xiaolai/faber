# Seven-platform audit corpus

Run `pytest -q conformance/tests/test_wave4_7os_corpus.py` from the repository root. Run `swift test --filter Wave4AuditParityTests` for the equivalent CLI and MCP source checks. Neither suite needs network access.

[corpus.json](corpus.json) records a commit, source path, line range, file and excerpt SHA-256 hashes, and one controlled replacement per platform. To check provenance, retrieve the linked file at its pinned commit, hash the original bytes, then hash the selected lines with their original line endings. For the offline test, trim the excerpt, apply the replacement only to the opposite side, and add the recorded context. Labels refer to Faber policy in that fragment. They make no claim about the entire upstream app.

| Platform | Pinned source | Original side | Expected defect |
| --- | --- | --- | --- |
| macos | [xiaolai/claviger · QuickAccessView.swift](https://github.com/xiaolai/claviger/blob/7069235b5f7c1e6e692f64cb4a2eef964f643dbd/apps/apple/Claviger/QuickAccessView.swift#L360) | repaired | `macos.layout.tokens` |
| ios | [xiaolai/claviger · MobileVault.swift](https://github.com/xiaolai/claviger/blob/7069235b5f7c1e6e692f64cb4a2eef964f643dbd/apps/apple/Mobile/MobileVault.swift#L2031) | repaired | `ios.layout.tokens` |
| windows | [microsoft/WinUI-Gallery · SettingsPage.xaml](https://github.com/microsoft/WinUI-Gallery/blob/8ead97498abe4dceed7d37f32133c6e8bfad8155/WinUIGallery/Pages/SettingsPage.xaml#L92) | bad | `windows.layout.tokens` |
| android | [xiaolai/claviger · AdaptiveVaultScreen.kt](https://github.com/xiaolai/claviger/blob/7069235b5f7c1e6e692f64cb4a2eef964f643dbd/apps/android/app/src/main/kotlin/dev/claviger/android/AdaptiveVaultScreen.kt#L808) | repaired | `android.layout.tokens` |
| harmony | [xiaolai/claviger · SettingsPage.ets](https://github.com/xiaolai/claviger/blob/7069235b5f7c1e6e692f64cb4a2eef964f643dbd/apps/harmonyos/entry/src/main/ets/pages/SettingsPage.ets#L500-L504) | repaired | `harmony.layout.tokens` |
| linux | [SeaDve/Kooha · mod.rs](https://github.com/SeaDve/Kooha/blob/17bc7efd87d242396c2097de7182da4c5ff89113/src/window/mod.rs#L207-L212) | repaired | `linux.dialog.adw-alert` |
| web | [xiaolai/claviger · index.html](https://github.com/xiaolai/claviger/blob/7069235b5f7c1e6e692f64cb4a2eef964f643dbd/apps/site/index.html#L445) | repaired | `web.a11y.div-click` |

The separate geometry test supplies a named button with explicit bounds and a hit rectangle, first 16×16 and then 52×52 in logical units. Each failing case must emit exactly one expected measured rule. Each repair must produce zero findings without suppressions. The rubric test verifies that review alone cannot turn these measurements into a failure.

## Compared with the previous engine

On the same 28 inputs, `df2d71cc6f2e` detected six of seven source defects and one of seven geometry defects. The new engine detected all 14. Both engines produced zero findings on the 14 repaired cases. Five legacy `TOK-001` results now carry platform-specific IDs. The new detections are the GTK dialog and the six native hit-area cases. No previous detection was lost.

This is a bounded regression corpus. The generated observations and the small synthetic PNGs in the separate clean-spike fixture do not establish end-to-end build or device qualification. That requires revision-bound capture pairs and a separate verification receipt.
