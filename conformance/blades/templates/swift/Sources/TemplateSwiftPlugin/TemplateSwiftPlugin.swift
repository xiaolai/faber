import CryptoKit
import FaberProtocol
import Foundation

/// Compile-time Tier-2 Swift plugin skeleton conforming to `FaberPlugin`.
/// Registers cleanly in `FaberPluginUIRegistry` (when providing a native UI lens)
/// via `FaberPluginUI`) without touching `SQLiteLedger` or sibling plugins.
public struct TemplateSwiftPlugin: FaberPlugin, Sendable {
    public static let pluginID = "template.swift"
    private static let magicHeader = Data("FABER-PLUGIN-V1".utf8)
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    public static let canonicalManifest = BladeManifestV1(
        id: pluginID,
        version: "1.0.0",
        displayName: "Template Swift Plugin",
        transport: .init(kind: "builtin", timeoutMs: 10_000),
        match: .init(extensions: [".custom"], mediaTypes: ["application/x-faber-custom"], priority: 70),
        anchorSchemes: ["ext"],
        capabilities: .init(
            inspect: true,
            renderIR: "review-view.v1",
            diff: ["structural"],
            edit: true,
            scar: true,
            stream: false
        ),
        quotaPolicy: .init(maxArtifactBytes: 16_777_216, maxFolderBytes: 268_435_456),
        permissions: .init(fs: "read-packet-only", network: false, exec: false),
        conformanceProfiles: ["custom-v1"],
        uiTier: .tier2Native,
        inspectorSchema: BladeInspectorSchema(
            title: "Swift Custom Artifact",
            sections: [
                BladeInspectorSection(
                    id: "summary",
                    title: "Summary",
                    fields: [
                        BladeInspectorField(key: "lineCount", label: "Lines", kind: "number", readOnly: true, min: 0),
                        BladeInspectorField(key: "status", label: "Status", kind: "badge", readOnly: true),
                    ]
                ),
            ]
        ),
        actions: [
            BladeActionDescriptor(
                id: "template.swift.append-note",
                label: "Append Review Note",
                hook: "edit",
                description: "Preview adding a note without mutating disk until confirmed.",
                dryRunDefault: true,
                destructive: false
            ),
        ]
    )

    public let manifest: BladeManifestV1 = Self.canonicalManifest

    public init() {}

    public func match(path: URL) -> FaberPluginMatchResult {
        guard !path.pathComponents.contains(".."),
              let handle = try? FileHandle(forReadingFrom: path)
        else {
            return .noMatch
        }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 512)) ?? Data()
        guard !head.isEmpty,
              !head.contains(0),
              head.starts(with: Self.magicHeader),
              head.prefix(128).range(of: Data("%PDF-".utf8)) == nil,
              head.prefix(128).range(of: Self.pngSignature) == nil
        else {
            return .noMatch
        }
        return FaberPluginMatchResult(
            matches: true,
            confidence: 96,
            mediaType: "application/x-faber-custom"
        )
    }

    public func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2 {
        guard FileManager.default.fileExists(atPath: request.sourceURL.path) else {
            return ReviewCheckReceiptV2(
                source: id,
                status: .skipped,
                blocking: 0,
                advisory: 0,
                digest: Self.sha256Hex(Data("SKIPPED".utf8)),
                findings: []
            )
        }
        let matchResult = match(path: request.sourceURL)
        guard matchResult.matches else {
            return ReviewCheckReceiptV2(
                source: id,
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: Self.sha256Hex(Data("MAGIC-REJECTED".utf8)),
                findings: []
            )
        }
        let data = try Data(contentsOf: request.sourceURL)
        let text = String(decoding: data, as: UTF8.self)
        let hasBlocker = text.contains("TODO:BLOCK") || text.contains("SCAR_FAIL")
        return ReviewCheckReceiptV2(
            source: id,
            status: hasBlocker ? .fail : .pass,
            blocking: hasBlocker ? 1 : 0,
            advisory: 0,
            digest: Self.sha256Hex(data),
            findings: []
        )
    }

    public func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt {
        guard actionID == "template.swift.append-note",
              let sourceURL = context.sourceURL
        else {
            return .failure("invalidAction", "Unsupported action or missing source URL.")
        }
        let bytes = try Data(contentsOf: sourceURL)
        let actualDigest = Self.sha256Hex(bytes)
        if let expected = context.baseDigest, !expected.isEmpty, expected != actualDigest {
            return .failure("conflict", "Stale baseDigest.")
        }
        guard context.dryRun && !context.writeInPlace else {
            return .failure("applyRequiresHostCAS", "Commit edits through host CAS review.patch.")
        }
        let note: String
        if case .string(let s) = params["note"] { note = s } else { note = "Reviewed by Faber" }
        let before = String(decoding: bytes, as: UTF8.self)
        let after = before + "\n# \(note)\n"
        let patch = ReviewPatchRecord(
            patchId: "patch_\(UUID().uuidString.prefix(8))",
            outputId: "preview",
            baseRevisionId: "rev_preview",
            baseDigest: actualDigest,
            candidateDigest: Self.sha256Hex(Data(after.utf8)),
            anchorUri: "ext:\(id):eof",
            opName: "appendNote",
            dryRun: true,
            committed: false,
            mutatedSource: false,
            previewSummary: "Dry-run append note preview",
            afterSnippet: after
        )
        return ReviewV2Receipt(message: "Dry-run patch preview ready.", patch: patch)
    }

    public func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord? {
        let token = "SCAR_FAIL"
        let badHit = Self.containsToken(token, at: request.badCorpusURL)
        let goodHit = Self.containsToken(token, at: request.goodCorpusURL)
        let cleanHit = Self.containsToken(token, at: request.cleanCorpusURL)
        let promoted = badHit && !goodHit && !cleanHit
        return ReviewScarRecord(
            scarId: request.scarId,
            outputId: "scar",
            bladeId: id,
            issueId: request.scarId,
            ruleTier: request.ruleTier,
            ruleId: request.ruleId,
            status: promoted ? "PROMOTABLE" : "REJECTED",
            detail: promoted ? "Stage B passed." : "Stage B rejected.",
            appliedTo: nil
        )
    }

    private static func containsToken(_ token: String, at url: URL) -> Bool {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        return text.contains(token)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
