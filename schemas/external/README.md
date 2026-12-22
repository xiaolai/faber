# External Peer Schema Snapshots

Faber pins upstream interchange schemas verbatim with SHA-256 provenance so blades never silently guess unpinned fields.

| File | Upstream Source | Provenance |
| --- | --- | --- |
| `ludus-score-v1.bundle.schema.json` | `ludus-music/v2/schema/score-v1/bundle.schema.json` | SHA-256 `09cc9c253211ed9927de165ded4e6249eb8b6bc9ff148b2f538f1080d0a4e80e`, pinned verbatim from local peer repo (`https://8puzi.cn/schema/score-v1/bundle.schema.json`). |

## Unpinned Upstream Contracts (Provisional Local Adapters)

1. **`doc.v1` Document Interchange** (`conformance/blades/doc_v1/blade.py`): No standalone `doc.v1` JSON schema exists yet in `mochie` / `vmark`; Faber ships a minimal content-hashed AST node adapter (`doc.v1:<node_id>#<hash>`) for Markdown, Mermaid, PDF metadata, and structured `.doc.json` bundles until upstream publishes a frozen schema file.
2. **Mochie Canvas Bridge** (`Sources/FaberDaemonCore/ReviewServeServer.swift`): Local authenticated loopback HTTP/SSE bridge (`127.0.0.1`, 256-bit bearer token, `MochieAnchorChip` event payloads) + `faberd` UDS handoff contract (`review.v2.*`).
3. **OpenTimelineIO (`.otio`)** (`conformance/blades/video_timeline/blade.py`): Parses standard `Timeline.1` / `Stack.1` / `Track.1` / `Clip.1` / `Gap.1` / `RationalTime.1` / `TimeRange.1` JSON structures plus declarative `.scene.json` graphs without guessing non-standard extensions.
