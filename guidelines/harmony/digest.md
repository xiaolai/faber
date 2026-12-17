# HarmonyOS NEXT · ArkUI and ArkTS

Use `Navigation` with one `NavPathStack` and registered destinations. Let the current window determine whether the layout uses a stack or split view. Select `GridCol` spans from the active `GridRow` breakpoint and keep the selected destination when the device folds.

## Source review

Run `faber audit . --platform harmony --static --json`. Keep layout metrics in vp and type in scalable fp. Choose system or app resources for foregrounds, surfaces and spacing. Use `UIContext.setKeyboardAvoidMode` for the active UI context. Keep the editor's preview text intact until the input method commits it.

## Measured review

Faber sets a 48 by 48 vp floor for the effective [response region](https://developer.huawei.com/consumer/en/doc/harmonyos-references/ts-universal-attributes-touch-target/). Name actions with `accessibilityText` and check that adjacent regions remain distinct. Capture a populated list, an open sheet and enlarged mixed Chinese and Latin text in light and dark mode. Supply hinge and keyboard bounds when present.

Use `faber audit . --platform harmony --assets --json` to check layered launcher resources. Keep the foreground and background independently addressable.

## Advisory review

Use `--rubric` to check whether the title, navigation and actions remain clear across the cover display and expanded layout. Quote the affected pane. Huawei documentation requires manual review when its content changes. A new SDK alone establishes no new design rule. See the [patterns](patterns.yaml) and [source notes](citations.json).
