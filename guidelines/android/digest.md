# Android · Jetpack Compose and Material 3

Use the current window size and folding features to select a navigation bar, rail or multi-pane scaffold. Keep the selected destination in one navigation state across the cover display, phone, unfolded and tabletop postures. A separating hinge can divide a wide window into two narrow panes.

## Source review

Run `faber audit . --platform android --static --json`. Use Material color and type roles, stable lazy-list keys and a localized description on each icon action. Apply the scaffold padding once, consume it and add IME padding where the keyboard affects the composer. A raw Enter event can still belong to an input method.

## Measured review

Check the [effective Compose touch region](https://developer.android.com/develop/ui/compose/accessibility/api-defaults) at 48 by 48 dp. Compose may expand it beyond the drawn icon, so capture the hit rectangle. Test TalkBack, large text, dynamic color and its fallback, a scrolled list and an open sheet. Report hinge and keyboard bounds in the same coordinate space as the actions.

Run `faber audit . --platform android --assets --json` for adaptive launcher artwork. Check the foreground against its safe circle and preview the monochrome layer under themed icons.

## Advisory review

Use `--rubric` to assess the pane split and the emphasis of Material actions. Quote the region where a fold separates related controls or several actions compete for attention. See the [patterns](patterns.yaml) and [source notes](citations.json).
