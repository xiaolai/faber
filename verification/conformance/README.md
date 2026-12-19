# Conformance reference model

Run on the [verification host](../rattle/README.md) with the pinned toolchain.

```sh
out=$(mktemp -d)
bash verification/conformance/prove.sh "$RATTLE_SOURCE" "$out/model"
cargo build --manifest-path core/Cargo.toml --frozen --release -p faber-conformance -p faber-policy
python3 verification/conformance/check.py --model "$out/model" --rust core/target/release/faber-conformance
```

243 total functions and 1,462 postconditions cover blocking, evidence
precedence, desktop exits, seven toolchain readiness rules, harvest and
rule selection, baseline drift and grading. The Android negative control
reverses the emulator condition. A generic compiler failure is rejected.

The comparison exercises 8,192 original rows and 64 combinations across
seven stack outcomes, six receipt decisions, five grading decisions and six
rule-catalog, analyzer and helper synchronization decisions. Seven further
decisions cover citations, promotion, radar timing and rubric evidence. Nine more
cover registry validation, analyzer exemptions and surface briefs. Four cover generated files,
hotkey context, placeholders and diagnostic suppression. Five cover pack
assets, reserved codes, legacy aliases, key bindings and rule identity. Six cover
rubric sources, visibility, radar alerts and clean-corpus selection. Five cover
WinUI controls, mobile dimensions and keyboard insets. Six cover
fixture filters, preflight, results, exit codes and evidence completeness. Six cover
project traversal, pin integrity, registry selection and contrast eligibility. Six cover
source and binary findings plus Linux desktop scope. Eight cover version, archive,
release and update lifecycle decisions via the sibling faber-policy binary. Nine cover
contrast evidence and target geometry decisions. Nine cover visual evidence selection,
summary eligibility, suppression priority, and grader exits. Six cover provenance lockfiles,
schema restrictions, generated tokens and scan exclusions. Six cover
SwiftUI, GTK and CSS control and layout policies. Eight cover SDK harvest, report
destinations, evidence requirements, baseline suppression, and promotion.
Seven cover asset selection, icon measurements and audit outcomes. Eight
cover target selection, posture, platform tools, and icon discovery. Six cover audit runner
leases, phase transitions, capture validation and evidence publication. Six cover
native control labels, visibility, large text, overflow and row eligibility. Nine cover
CLI pin authority, baseline matching and aggregate verdicts. Seven cover repository initialization,
Apple fallback, web packages, scheme selection, token prefixes and Linux eras.
Eleven cover evidence gaps, scope, confidence caps, SDK coverage and digest adoption.
Ten cover DOM fallback, CSS cascade, Swift font literals and GTK responses.
Eight cover project discovery, source ordering and shared Apple findings.
Eleven cover analyzer scope, typed container checks, waivers and web semantics.
Thirteen cover CLI project setup, skill installs, VM launch and diagnostics.
Six cover cached records, VM options, skill destinations, starter palette and session listing.
Six cover baseline source selection, waiver multiplicity and evidence ranking.
Four cover CLI inventory, daemon health and MCP tool rejection.
Two cover daemon session states, refresh failures and recent errors.
Proofs cover the model. Rust comparisons check bounded inputs. Host fact
collection, color arithmetic and ABI translation need independent tests.
The installed stack and evidence adapters use the signed Rust helper
without invoking Cargo or Rattle.
