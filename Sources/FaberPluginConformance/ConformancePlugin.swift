import CryptoKit
import FaberConformance
import FaberProtocol
import Foundation

/// Plugin #2a: VM-free `FaberPluginConformance` (`faber.conformance`).
///
/// Houses the portable conformance rule runner and Stage B Scar Promoter with **zero**
/// QEMU, RFB, VM, LiveWall, `FaberRuntime`, `FaberDaemonCore`, or SQLite dependencies so
/// Doc, Code, Icon, Music, and Video blades can reuse conformance rules cleanly.
public struct ConformancePlugin: FaberPlugin {
    public static let pluginID = "faber.conformance"

    public let manifest: BladeManifestV1
    private let scarPromoter: ScarPromoterService

    public init(scarPromoter: ScarPromoterService = ScarPromoterService()) {
        self.manifest = Self.canonicalManifest
        self.scarPromoter = scarPromoter
    }

    public static let canonicalManifest = BladeManifestV1(
        schemaVersion: "1.0",
        id: pluginID,
        version: "1.0.0",
        displayName: "Conformance & Scar Promoter",
        transport: .init(
            kind: "in-process",
            command: nil,
            timeoutMs: 15_000
        ),
        match: .init(
            extensions: [".swift", ".py", ".yaml", ".yml", ".kt", ".ets", ".c", ".h", ".tsx", ".ts"],
            mediaTypes: ["text/plain", "application/x-yaml"],
            filenamePatterns: ["faber.yaml", "faber-review.yaml", "pins.lock.json"],
            priority: 60
        ),
        anchorSchemes: [
            ReviewAnchorScheme.ui.rawValue,
            ReviewAnchorScheme.code.rawValue,
            ReviewAnchorScheme.docV1.rawValue,
            ReviewAnchorScheme.asset.rawValue,
        ],
        capabilities: .init(
            inspect: true,
            renderIR: "review-view.v1",
            diff: ["ratchet"],
            edit: false,
            scar: true,
            stream: false
        ),
        quotaPolicy: .init(
            maxArtifactBytes: 33_554_432,
            maxFolderBytes: 1_073_741_824
        ),
        permissions: .init(fs: "read-packet-only", network: false, exec: false),
        conformanceProfiles: [
            "static-ast",
            "apple-hig",
            "scar-stage-b",
            "spec-freshness",
        ],
        uiTier: .tier0IR,
        inspectorSchema: BladeInspectorSchema(
            schemaVersion: "1.0",
            title: "Conformance Rule Report",
            sections: [
                BladeInspectorSection(
                    id: "verdict",
                    title: "Verdict",
                    fields: [
                        BladeInspectorField(key: "status", label: "Status", kind: "enum", readOnly: true, options: ["PASS", "FAIL", "SKIPPED"]),
                        BladeInspectorField(key: "blocking", label: "Blocking", kind: "number", readOnly: true, min: 0),
                        BladeInspectorField(key: "advisory", label: "Advisory", kind: "number", readOnly: true, min: 0),
                    ]
                ),
            ]
        ),
        actions: [
            BladeActionDescriptor(
                id: "conformance.audit",
                label: "Run Static Conformance Audit",
                hook: "inspect",
                description: "Run VM-free static AST & HIG conformance checks over a project or file.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "conformance.scar.promote",
                label: "Promote Scar (Stage B)",
                hook: "scar",
                description: "Verify candidate rule against bad/good/clean corpora before promotion.",
                dryRunDefault: true,
                destructive: false
            ),
        ]
    )

    public var cliCommands: [FaberPluginCommandSpec] {
        [
            .init(name: "gate", summary: "Run conformance scar gate", usage: "faber gate <path> [--platform <os>] [--json]"),
            .init(name: "audit", summary: "Run unified static & asset conformance audit", usage: "faber audit <path> [--json]"),
            .init(name: "hig", summary: "Inspect HIG rules and surface briefs", usage: "faber hig <brief|check> [--json]"),
            .init(name: "pins", summary: "Inspect stack lock pins", usage: "faber pins [--platform <os>] [--json]"),
            .init(name: "spec", summary: "Check SDK/spec freshness", usage: "faber spec [--check] [--json]"),
        ]
    }

    public func match(path: URL) -> FaberPluginMatchResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDir) else {
            return .noMatch
        }
        if isDir.boolValue {
            let markers = ["faber.yaml", "faber-review.yaml", "Package.swift", "Cargo.toml", "package.json"]
            if markers.contains(where: { FileManager.default.fileExists(atPath: path.appendingPathComponent($0).path) }) {
                return FaberPluginMatchResult(matches: true, confidence: 65, mediaType: "application/x-faber-project")
            }
            return .noMatch
        }
        let ext = path.pathExtension.lowercased()
        let allowed: Set<String> = ["swift", "py", "yaml", "yml", "kt", "ets", "c", "h", "tsx", "ts"]
        guard allowed.contains(ext) else { return .noMatch }
        return FaberPluginMatchResult(matches: true, confidence: 55, mediaType: "text/plain")
    }

    public func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2 {
        let url = request.sourceURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .skipped,
                blocking: 0,
                advisory: 0,
                digest: Self.sha256Hex(Data(url.path.utf8)),
                summary: "Source path missing; skipped fail-honestly."
            )
        }
        let rootDir = isDir.boolValue ? url : url.deletingLastPathComponent()
        let platform: FaberPlatform
        if let raw = request.platform?.lowercased(), let parsed = FaberPlatform(rawValue: raw) {
            platform = parsed
        } else {
            platform = .macos
        }
        let digest: String
        if !isDir.boolValue, let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            digest = Self.sha256Hex(data)
        } else {
            digest = Self.sha256Hex(Data(rootDir.path.utf8))
        }

        let result = try InProcessStaticAuditor().auditProject(at: rootDir, platform: platform)
        let blocking = result.receipt.findings.filter { $0.severity == .error }.count
        let advisory = result.receipt.findings.count - blocking
        let status: ReviewCheckStatus = switch result.receipt.status {
        case .pass: .pass
        case .fail: .fail
        case .skipped: .skipped
        }
        let scanned = result.sourceFilesScanned + result.assetFilesScanned
        return ReviewCheckReceiptV2(
            source: Self.pluginID,
            status: status,
            blocking: blocking,
            advisory: advisory,
            digest: digest,
            summary: "\(scanned) file(s) scanned, \(blocking) blocking, \(advisory) advisory."
        )
    }

    public func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt {
        switch actionID {
        case "conformance.audit":
            guard let sourceURL = context.sourceURL else {
                return .failure("invalidTarget", "Conformance audit requires a sourceURL.")
            }
            var platform: String?
            if case .string(let p)? = params["platform"] { platform = p }
            let receipt = try await inspect(request: .init(sourceURL: sourceURL, platform: platform))
            return ReviewV2Receipt(
                ok: receipt.status == .pass,
                code: receipt.status == .pass ? "ok" : "conformanceFailed",
                message: receipt.summary ?? receipt.status.rawValue
            )
        default:
            return .failure("editUnsupported", "FaberPluginConformance is read-only for source artifacts.")
        }
    }

    public func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord? {
        try scarPromoter.promote(request: request)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
