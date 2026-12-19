# Optical craft decisions

Use `cargo run --manifest-path core/Cargo.toml --frozen -p faber-policy -- --json`.
Each input line has six space-separated decimal measurements.

```text
coverage16 survival18 androidOverflow pwaOverflow lightContrast darkContrast
```

The first four are ratios from zero through one. Contrasts are between one and
21 inclusive, with zero reserved for an unavailable background. Each output
line contains a JSON object with a numeric `warnings` mask. Bits 0 through 5
follow the input order. For example, `0.35 1 0.03 0 0 1.1` gives
`{"warnings":36}` for Android clipping and low dark contrast.

The host computes the measurements and maps the flags to localized descriptions.
The Rust library owns the thresholds. The scalar C API expects the same valid
measurement ranges as the CLI.
