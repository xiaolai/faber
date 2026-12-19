# Project target rules

Run the diagnostic CLI with one target per line.

```sh
printf '7 3 0 0\n' | cargo run --manifest-path core/Cargo.toml --frozen -q -p faber-project -- --json
```

Each row contains four unsigned numbers separated by whitespace.

| Field | Values |
|---|---|
| Platform | 1 macOS, 2 iOS, 3 Android, 4 Windows, 5 Linux, 6 Harmony, 7 Web |
| Posture | 0 omitted, 1 desktop, 2 phone, 3 tablet, 4 folded, 5 unfolded, 6 half-open |
| Any flow contains a folding posture | 0 no, 1 yes |
| Linux desktop profile present | 0 no, 1 yes |

The result contains the posture validity flag, foldable disclosure flag, canonical platform rank, viewport kind, default width and default height. Kinds are generic desktop (0), phone (1) and Linux profile (2). A web tablet yields `[1, 0, 6, 1, 390, 844]`. Callers must reject invalid postures and validate profile applicability before using defaults. An explicit validated viewport takes precedence.

The verification driver may append three fields for operation class (0 tap, 1 swipe, 2 payload, 3 no arguments, 4 unknown), start point present and payload present. In this mode the two independent flag columns also supply selector and end point presence. The seventh result is action eligibility. Four-field rows retain the original six results. Append the literal token `probe` to a seven-field row to include discovery priority, recipe eligibility and the era attention flag.
