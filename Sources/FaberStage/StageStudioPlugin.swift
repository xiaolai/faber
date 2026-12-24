import CryptoKit
import FaberProtocol
import Foundation

/// Tier-2 plugin contract for `FaberStage` (`faber.stage-mock`).
///
/// Dogfoods the exact `FaberPlugin` + `BladeManifestV1` (`uiTier: tier2_native`) contract,
/// matching `conformance/blades/stage_mock/blade.json` byte-for-byte on `id`, `uiTier`,
/// `inspectorSchema`, and `actions`. Strictly isolated from `FaberDaemonCore`, `FaberRuntime`,
/// `SQLiteLedger`, `FaberPluginIconStudio`, `FaberPluginConformance`, and `FaberPluginUICraft`.
public struct StageStudioPlugin: FaberPlugin {
    public static let pluginID = "faber.stage-mock"
    public static let lensID = "stage"

    public let manifest: BladeManifestV1

    public init() {
        self.manifest = Self.canonicalManifest
    }

    public static let canonicalManifest = BladeManifestV1(
        schemaVersion: "1.0",
        id: pluginID,
        version: "1.0.0",
        displayName: "Stage Mocks",
        transport: .init(
            kind: "stdio-jsonrpc",
            command: ["python3", "conformance/blades/stage_mock/blade.py"],
            timeoutMs: 10_000
        ),
        match: .init(
            extensions: [".json", ".yaml", ".yml"],
            mediaTypes: ["application/vnd.faber.stage-mock+json"],
            magicBytes: [],
            priority: 90
        ),
        anchorSchemes: [ReviewAnchorScheme.ui.rawValue],
        capabilities: .init(
            inspect: true,
            renderIR: "review-view.v1",
            diff: [],
            edit: false,
            scar: true,
            stream: false
        ),
        quotaPolicy: .init(
            maxArtifactBytes: 1_048_576,
            maxFolderBytes: 67_108_864
        ),
        permissions: .init(fs: "read-packet-only", network: false, exec: false),
        conformanceProfiles: ["stage-mock-v1", "native-swiftui", "strict-tokens"],
        uiTier: .tier2Native,
        inspectorSchema: BladeInspectorSchema(
            schemaVersion: "1.0",
            title: "Stage Mock Properties",
            sections: [
                BladeInspectorSection(
                    id: "stage",
                    title: "Screen & Variant",
                    fields: [
                        BladeInspectorField(key: "variant", label: "Active Variant", kind: "enum", readOnly: false, options: ["A", "B", "C"]),
                        BladeInspectorField(key: "theme", label: "Theme", kind: "enum", readOnly: false, options: ["light", "dark"]),
                        BladeInspectorField(key: "locale", label: "Locale", kind: "enum", readOnly: false, options: ["en", "zh", "ja"]),
                        BladeInspectorField(key: "schemaCode", label: "Kernel Code", kind: "number", readOnly: true, min: 0),
                    ]
                ),
            ]
        ),
        actions: [
            BladeActionDescriptor(
                id: "stage.validate",
                label: "Validate Mock Schema",
                hook: "inspect",
                description: "Validate stage.mock.v1 bounds, node kinds, and variant IDs through the proved stage_mock kernel.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "stage.variants",
                label: "List Screen Variants",
                hook: "render",
                description: "Enumerate declared A/B/C UX variants with node counts and max depth.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "stage.export",
                label: "Preview SwiftUI Export",
                hook: "inspect",
                description: "Generate deterministic, token-clean SwiftUI source in dry-run mode without mutating files.",
                dryRunDefault: true,
                destructive: false
            ),
        ]
    )

    public var cliCommands: [FaberPluginCommandSpec] {
        [
            .init(name: "stage validate", summary: "Validate stage.mock.v1 schema via proved Rust kernel", usage: "faber stage validate <file.mock.json|yaml> [--json]"),
            .init(name: "stage variants", summary: "List A/B/C variants, node counts, and depth", usage: "faber stage variants <file.mock.json|yaml> [--locale en|zh|ja] [--json]"),
            .init(name: "stage export", summary: "Export deterministic compilable SwiftUI code", usage: "faber stage export <file.mock.json|yaml> [--variant A] [--out <View.swift>] [--json]"),
            .init(name: "stage render", summary: "Render native SwiftUI mock PNGs headlessly", usage: "faber stage render <file.mock.json|yaml> --out <dir> [--variant all] [--theme all] [--json]"),
            .init(name: "stage demo", summary: "Materialize built-in 3-variant native Liquid Glass demo", usage: "faber stage demo [--out <dir>] [--json]"),
            .init(name: "stage hot-swap", summary: "Validate, compile, and render standalone SwiftUI View.swift", usage: "faber stage hot-swap <View.swift> --trust-local-swift [--out <png>] [--json]"),
        ]
    }

    public func match(path: URL) -> FaberPluginMatchResult {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path.path),
              let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeRegular else {
            return .noMatch
        }
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard fileSize > 0, fileSize <= StageDocumentLoader.maxDocumentBytes else {
            return .noMatch
        }
        let ext = path.pathExtension.lowercased()
        guard ext == "json" || ext == "yaml" || ext == "yml" else {
            return .noMatch
        }
        guard let fh = try? FileHandle(forReadingFrom: path) else { return .noMatch }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 4096), !head.isEmpty else {
            return .noMatch
        }
        let lower = String(decoding: head, as: UTF8.self).lowercased()
        guard !lower.contains("<script"), !lower.contains("<html") else {
            return .noMatch
        }
        guard lower.contains("stage.mock.v1") else {
            return .noMatch
        }
        return FaberPluginMatchResult(
            matches: true,
            confidence: 95,
            mediaType: "application/vnd.faber.stage-mock+json"
        )
    }

    public func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2 {
        let url = request.sourceURL
        let pathDigest = Self.sha256Hex(Data(url.path.utf8))
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .skipped,
                blocking: 0,
                advisory: 0,
                digest: pathDigest,
                summary: "Stage mock source missing."
            )
        }
        if let fileType = attrs[.type] as? FileAttributeType, fileType != .typeRegular {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: pathDigest,
                summary: "Rejected fail-closed: stage mock source must be a regular file."
            )
        }
        let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        if fileSize == 0 || fileSize > StageDocumentLoader.maxDocumentBytes {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: pathDigest,
                summary: "Rejected fail-closed: stage mock size (\(fileSize) bytes) must be within 1...\(StageDocumentLoader.maxDocumentBytes) bytes."
            )
        }
        guard match(path: url).matches else {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: pathDigest,
                summary: "Rejected fail-closed: not a valid stage.mock.v1 document."
            )
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .skipped,
                blocking: 0,
                advisory: 0,
                digest: pathDigest,
                summary: "Stage mock source missing."
            )
        }
        let digest = Self.sha256Hex(data)
        do {
            let doc = try StageDocumentLoader.load(from: url)
            let report = StageDocumentLoader.validate(doc)
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: report.ok ? .pass : .fail,
                blocking: report.ok ? 0 : report.errors.count,
                advisory: 0,
                digest: digest,
                summary: report.ok
                    ? "stage.mock.v1 valid (\(report.variantStats.count) variants, active=\(report.activeVariantID ?? "A"))"
                    : report.errors.joined(separator: "; ")
            )
        } catch {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: digest,
                summary: error.localizedDescription
            )
        }
    }

    public func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt {
        switch actionID {
        case "stage.validate":
            guard let url = context.sourceURL else {
                return .failure("invalidTarget", "Action 'stage.validate' requires a sourceURL.")
            }
            let receipt = try await inspect(request: .init(sourceURL: url))
            return ReviewV2Receipt(
                ok: receipt.status == .pass,
                code: receipt.status == .pass ? "ok" : "stageValidationFailed",
                message: receipt.summary ?? receipt.status.rawValue
            )
        case "stage.variants":
            let doc: StageMockDocument
            if let url = context.sourceURL {
                doc = try StageDocumentLoader.load(from: url)
            } else {
                doc = FaberStageDemoCatalog.healthStudioDocument()
            }
            let report = StageDocumentLoader.validate(doc)
            let labels = report.variantStats.map { "\($0.id): \($0.label) (\($0.nodeCount) nodes)" }.joined(separator: ", ")
            return ReviewV2Receipt(
                ok: report.ok,
                code: report.ok ? "ok" : "stageValidationFailed",
                message: labels
            )
        case "stage.export":
            let doc: StageMockDocument
            let baseDigest: String
            if let url = context.sourceURL {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                if let fileType = attrs[.type] as? FileAttributeType, fileType != .typeRegular {
                    return .failure("stageExportDenied", "Rejected fail-closed: stage mock source must be a regular file.")
                }
                let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                if fileSize == 0 || fileSize > StageDocumentLoader.maxDocumentBytes {
                    return .failure("stageExportDenied", "Rejected fail-closed: stage mock size (\(fileSize) bytes) must be within 1...\(StageDocumentLoader.maxDocumentBytes) bytes.")
                }
                guard match(path: url).matches else {
                    return .failure("stageExportDenied", "Rejected fail-closed: not a valid stage.mock.v1 document.")
                }
                let raw = try Data(contentsOf: url)
                doc = try StageDocumentLoader.load(from: url)
                baseDigest = Self.sha256Hex(raw)
            } else {
                doc = FaberStageDemoCatalog.healthStudioDocument()
                baseDigest = Self.sha256Hex(try StageDocumentLoader.encode(doc))
            }
            let variantID: String?
            if case .string(let v)? = params["variant"], !v.isEmpty { variantID = v } else { variantID = nil }
            let locale: StageLocale?
            if case .string(let l)? = params["locale"] { locale = StageLocale(rawValue: l) } else { locale = nil }
            let result = FaberStageSwiftUICodegen.export(
                document: doc,
                variantID: variantID,
                locale: locale,
                sourceMutated: false
            )
            guard result.ok else {
                return .failure("stageExportDenied", result.error ?? "Export blocked by stage_export_purity_guard.")
            }
            let candidateDigest = Self.sha256Hex(Data(result.source.utf8))
            return ReviewV2Receipt(
                ok: true,
                code: "ok",
                message: "Generated \(result.structName) (\(result.source.utf8.count) B, purity=0, dryRun=true)",
                patch: ReviewPatchRecord(
                    patchId: "patch_\(candidateDigest.prefix(12))",
                    outputId: "out_local",
                    baseRevisionId: "rev_1",
                    baseDigest: baseDigest,
                    candidateDigest: candidateDigest,
                    anchorUri: "ui:stage:\(result.variantID)@0.0,0.0,1.0,1.0",
                    opName: actionID,
                    dryRun: true,
                    committed: false,
                    mutatedSource: false,
                    previewSummary: "Exported \(result.structName) for variant \(result.variantID) (\(result.locale)) without mutating source.",
                    beforeSnippet: nil,
                    afterSnippet: String(result.source.prefix(2048))
                )
            )
        default:
            return .failure("editUnsupported", "Stage Mocks plugin is dry-run/read-only for '\(actionID)'.")
        }
    }

    public func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord? {
        nil
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
