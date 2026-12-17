# Windows 11 · WinUI 3

Use the [Windows title bar](https://learn.microsoft.com/en-us/windows/apps/design/basics/titlebar-design) with its native caption buttons, Snap Layouts and a usable drag region. Start a multi-section workspace with `NavigationView`, a primary Mica backdrop and a `CommandBar` that can move secondary actions into overflow. Keep WebView2 content inside a native page.

## Source review

Run `faber audit . --platform windows --static --json` for XAML and C#. Prefer `ThemeResource` brushes and shared dimensions. Name icon actions with `AutomationProperties.Name`. Track IME composition from `TextCompositionStarted` to `TextCompositionEnded` before handling Enter as a shortcut.

## Measured review

Faber checks a 28 by 28 DIP compact pointer floor and a 40 by 40 DIP floor when the observation declares `inputMode: touch`. See [Microsoft's targeting guidance](https://learn.microsoft.com/en-us/windows/apps/develop/input/guidelines-for-targeting). Report logical geometry separately from screenshot pixels. Test at 100%, 150% and 200% scaling, including a contrast theme and long localized text. Keep keyboard focus visible when opening and dismissing a ContentDialog.

Use `faber audit . --platform windows --assets --json` to check unplated artwork. Inspect the small taskbar mark on both light and dark backgrounds.

## Advisory review

Use `--rubric` to check whether app commands crowd the caption or extra panes hide the active selection. Cite a specific region of the relevant capture. See the [patterns](patterns.yaml) and [source notes](citations.json).
