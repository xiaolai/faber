# Python Plugin Template (`stdio-jsonrpc`)

Implements Faber's 5 universal plugin hooks with zero third-party dependencies:

1. **`match`** — Magic-byte header check (`FABER-PLUGIN-V1`) rejecting spoofed, empty, binary, and polyglot files (`INV_CAPABILITY_FAIL_CLOSED`).
2. **`inspect`** — Honest `audit-receipt.v2` (`PASS=0`, `FAIL=1`, `SKIPPED=3`) bound with SHA-256 digest.
3. **`render`** — Declarative `review-view.v1` IR payload.
4. **`edit`** — Dry-run-first `ReviewPatch` preview with `baseDigest` conflict rejection (`INV_ZERO_SILENT_MUTATION`).
5. **`scar`** — Stage B verification (`bad` fails, `good` passes, `clean` 0 FP).

## Verify
```bash
faber plugin check . --sample sample.custom --json
```

## Trust Pinning
Pin the SHA-256 digest reported by `faber plugin check` under `~/.faber/trusted-blades.json` before installing in `~/.config/faber/blades/<id>/`.
