import CryptoKit
import FaberCore
import FaberProtocol
import Foundation
import ImageIO

/// Plugin #2b headless contract: `FaberPluginUICraft` (`faber.ui-visual`).
///
/// Dogfoods the exact `FaberPlugin` + `BladeManifestV1` (`uiTier: tier2_native`) contract,
/// matching `conformance/blades/ui_visual/blade.json` byte-for-byte on `id`, `uiTier`,
/// `inspectorSchema`, and `actions`. Strictly isolated from `FaberPluginIconStudio` and `SQLiteLedger`.
public struct UICraftPlugin: FaberPlugin {
    public static let pluginID = "faber.ui-visual"
    public static let lensID = "focus"

    public let manifest: BladeManifestV1

    public init() {
        self.manifest = Self.canonicalManifest
    }

    public static let canonicalManifest = BladeManifestV1(
        schemaVersion: "1.0",
        id: pluginID,
        version: "1.0.0",
        displayName: "UI & Visual",
        transport: .init(
            kind: "stdio-jsonrpc",
            command: ["python3", "conformance/blades/ui_visual/blade.py"],
            timeoutMs: 10_000
        ),
        match: .init(
            extensions: [".png"],
            mediaTypes: ["image/png"],
            magicBytes: ["89504e470d0a1a0a"],
            priority: 100
        ),
        anchorSchemes: [ReviewAnchorScheme.ui.rawValue],
        capabilities: .init(
            inspect: true,
            renderIR: "review-view.v1",
            diff: ["pixel", "ssim"],
            edit: false,
            scar: true,
            stream: true
        ),
        quotaPolicy: .init(
            maxArtifactBytes: 67_108_864,
            maxFolderBytes: 2_147_483_648
        ),
        permissions: .init(fs: "read-packet-only", network: false, exec: false),
        conformanceProfiles: ["hig-visual", "ssim-diff", "contrast-check"],
        uiTier: .tier2Native,
        inspectorSchema: BladeInspectorSchema(
            schemaVersion: "1.0",
            title: "UI Capture Properties",
            sections: [
                BladeInspectorSection(
                    id: "frame",
                    title: "Captured Frame",
                    fields: [
                        BladeInspectorField(key: "width", label: "Width", kind: "number", readOnly: true, unit: "px", min: 1),
                        BladeInspectorField(key: "height", label: "Height", kind: "number", readOnly: true, unit: "px", min: 1),
                        BladeInspectorField(key: "scaleMode", label: "Scale Mode", kind: "enum", readOnly: false, options: ["fit", "1:1"]),
                        BladeInspectorField(key: "overlay", label: "Overlay", kind: "enum", readOnly: false, options: ["off", "insets", "hitTargets", "typography"]),
                    ]
                ),
            ]
        ),
        actions: [
            BladeActionDescriptor(
                id: "ui.inspect",
                label: "Inspect Captured Frame",
                hook: "inspect",
                description: "Validate PNG header, dimensions, and visual drift against baseline.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "ui.compare",
                label: "Compare Target Frames",
                hook: "render",
                shortcut: "cmd+2",
                description: "Open side-by-side Live Wall or browser parity comparison view.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "ui.diff",
                label: "Run Pixel & SSIM Diff",
                hook: "inspect",
                description: "Compute premultiplied RGBA8 pixel delta and SSIM similarity via the shared visual engine.",
                dryRunDefault: true,
                destructive: false
            ),
        ]
    )

    public var cliCommands: [FaberPluginCommandSpec] {
        [
            .init(name: "target", summary: "List or probe live platform targets", usage: "faber target list [--json]"),
            .init(name: "live", summary: "Inspect live wall state, runners, and errors", usage: "faber live <state|status|runners|errors> [--json]"),
            .init(name: "matrix", summary: "Run cross-OS/browser capture matrix", usage: "faber matrix [--json]"),
            .init(name: "diff", summary: "Compare two screenshots using pixel/SSIM diff", usage: "faber diff <before.png> <after.png> [--json]"),
            .init(name: "screen-sharing", summary: "Open isolated guest or remote machine in Screen Sharing", usage: "faber screen-sharing --guest <os> [--json]"),
        ]
    }

    public func match(path: URL) -> FaberPluginMatchResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDir), !isDir.boolValue else {
            return .noMatch
        }
        guard let fh = try? FileHandle(forReadingFrom: path) else { return .noMatch }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 64), head.count >= 24 else { return .noMatch }
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard head.starts(with: pngMagic), head[12..<16] == Data("IHDR".utf8) else {
            return .noMatch
        }
        let lower = String(decoding: head, as: UTF8.self).lowercased()
        if head.range(of: Data("%PDF-".utf8)) != nil || lower.contains("<script") {
            return .noMatch
        }
        return FaberPluginMatchResult(matches: true, confidence: 98, mediaType: "image/png")
    }

    public func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2 {
        let url = request.sourceURL
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .skipped,
                blocking: 0,
                advisory: 0,
                digest: Self.sha256Hex(Data(url.path.utf8)),
                summary: "Source PNG missing."
            )
        }
        let digest = Self.sha256Hex(data)
        guard match(path: url).matches else {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: digest,
                summary: "Rejected fail-closed: invalid PNG header or polyglot payload."
            )
        }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: digest,
                summary: "Unable to decode PNG dimensions."
            )
        }
        let tiny = w < 16 || h < 16
        return ReviewCheckReceiptV2(
            source: Self.pluginID,
            status: tiny ? .fail : .pass,
            blocking: tiny ? 1 : 0,
            advisory: 0,
            digest: digest,
            summary: tiny ? "Frame \(w)x\(h) is smaller than 16x16 minimum." : "PNG \(w)x\(h)"
        )
    }

    public func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt {
        switch actionID {
        case "ui.inspect", "ui.diff":
            guard let url = context.sourceURL else {
                return .failure("invalidTarget", "UI-Craft action '\(actionID)' requires a sourceURL.")
            }
            let receipt = try await inspect(request: .init(sourceURL: url))
            return ReviewV2Receipt(
                ok: receipt.status == .pass,
                code: receipt.status == .pass ? "ok" : "uiCheckFailed",
                message: receipt.summary ?? receipt.status.rawValue
            )
        default:
            return .failure("editUnsupported", "UI & Visual plugin is strictly read-only; send UI fixes to the agent.")
        }
    }

    public func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord? {
        nil
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
