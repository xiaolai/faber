# iOS and iPadOS 26 and 27 · SwiftUI

Use a `TabView` for top-level sections, a `NavigationStack` for each path and a `NavigationSplitView` for list-detail workflows when space permits. Keep the selected item and scroll position through rotation, multitasking and compact-width transitions.

## Source review

Run `faber audit . --platform ios --static --json`. Use system bar placements, native grouped forms and standard sheet detents. Attach the composer with `safeAreaInset` and let the keyboard edit marked text before handling Return. Give icon-only actions localized labels and avoid nested glass effects.

## Measured review

Faber uses the [Apple default control size](https://developer.apple.com/design/human-interface-guidelines/accessibility) of 44 by 44 pt as its hit-area floor. Pad the button label before defining its content shape. Check the resulting hit region against the home indicator, keyboard and neighboring controls. Increase Dynamic Type, switch appearance and exercise long CJK labels with a sheet open.

For Home Screen assets, use `faber audit . --platform ios --assets --json`. Keep a full-bleed background and let the system mask the icon. Check tinted and dark variants alongside the default.

## Advisory review

Use `--rubric` to compare the navigation path on phone and tablet captures. Quote the affected bar or sheet region when a back action becomes hard to locate or floating controls compete with the content. See the [patterns](patterns.yaml) and [source notes](citations.json).
