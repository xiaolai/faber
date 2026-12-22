# Swift Plugin Template (`FaberPlugin`, Tier 2 Native)

First-party compile-time SwiftPM plugin skeleton conforming to `FaberPlugin` (`Sources/FaberProtocol/FaberPlugin.swift`), with zero `SQLiteLedger` or sibling-plugin imports.

## Verify Manifest & Hook Signatures
```bash
faber plugin check . --sample sample.custom --json
```

Third-party plugins MUST ship out-of-process `stdio-jsonrpc` (`python` or `rust` templates) to preserve Hardened Runtime notarization.
