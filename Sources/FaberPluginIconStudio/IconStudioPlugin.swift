import FaberIconCore
import CryptoKit
import FaberCore
import FaberProtocol
import FaberRust
import Foundation

/// Reference Plugin #1: `FaberPluginIconStudio` (`faber.icon-asset`).
///
/// Dogfoods the exact `FaberPlugin` headless contract alongside `BladeManifestV1` (`uiTier: tier2_native`).
/// Strictly isolated from `FaberDaemonCore`, `SQLiteLedger`, `FaberRuntime`, and sibling plugins.
public struct IconStudioPlugin: FaberPlugin {
    public static let pluginID = "faber.icon-asset"
    public static let lensID = "icon"

    public let manifest: BladeManifestV1

    public init() {
        self.manifest = Self.canonicalManifest
    }

    public static let canonicalManifest = BladeManifestV1(
        schemaVersion: "1.0",
        id: pluginID,
        version: "1.0.0",
        displayName: "Icon & Asset",
        transport: .init(
            kind: "stdio-jsonrpc",
            command: ["python3", "conformance/blades/icon_asset/blade.py"],
            timeoutMs: 15000
        ),
        match: .init(
            extensions: [".icon", ".icns", ".ico", ".appiconset"],
            mediaTypes: ["application/vnd.faber.icon+json", "application/vnd.apple.icon"],
            filenamePatterns: ["icon.json", "faber.json"],
            priority: 120
        ),
        anchorSchemes: [ReviewAnchorScheme.asset.rawValue],
        capabilities: .init(
            inspect: true,
            renderIR: "review-view.v1",
            diff: ["structural", "optical-ink", "mask-wipe"],
            edit: true,
            scar: true,
            stream: true
        ),
        quotaPolicy: .init(
            maxArtifactBytes: 67_108_864,
            maxFolderBytes: 2_147_483_648
        ),
        permissions: .init(fs: "read-packet-only", network: false, exec: false),
        conformanceProfiles: [
            "apple-dock-ink",
            "android-safe-circle",
            "windows-unplated",
            "linux-hicolor-svg",
        ],
        uiTier: .tier2Native,
        inspectorSchema: BladeInspectorSchema(
            schemaVersion: "1.0",
            title: "Icon Layer Properties",
            sections: [
                BladeInspectorSection(
                    id: "transform",
                    title: "Transform",
                    fields: [
                        BladeInspectorField(key: "scale", label: "Scale", kind: "number", readOnly: false, min: 0.2, max: 1.5),
                        BladeInspectorField(key: "offsetX", label: "Offset X", kind: "number", readOnly: false, unit: "px", min: -512, max: 512),
                        BladeInspectorField(key: "offsetY", label: "Offset Y", kind: "number", readOnly: false, unit: "px", min: -512, max: 512),
                        BladeInspectorField(key: "rotationDegrees", label: "Rotation", kind: "number", readOnly: false, unit: "deg", min: -180, max: 180),
                        BladeInspectorField(key: "opacity", label: "Opacity", kind: "number", readOnly: false, min: 0.0, max: 1.0),
                    ]
                ),
                BladeInspectorSection(
                    id: "surface",
                    title: "Surface & Texture",
                    fields: [
                        BladeInspectorField(
                            key: "backgroundTexture.kind",
                            label: "Texture",
                            kind: "enum",
                            readOnly: false,
                            options: ["paper-grain", "frosted-ceramic", "brushed-titanium", "custom-image"]
                        ),
                        BladeInspectorField(key: "backgroundTexture.intensity", label: "Intensity", kind: "number", readOnly: false, min: 0.0, max: 1.0),
                    ]
                ),
            ]
        ),
        actions: [
            BladeActionDescriptor(
                id: "icon.transform",
                label: "Transform Layer",
                hook: "edit",
                description: "Adjust scale, offset, rotation, or opacity on a foreground layer (dry-run by default).",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "icon.set-scale",
                label: "Set Layer Scale",
                hook: "edit",
                description: "Set scale for a named or indexed foreground layer via the Icon Studio engine.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "icon.set-opacity",
                label: "Set Layer Opacity",
                hook: "edit",
                description: "Set opacity for a named or indexed foreground layer via the Icon Studio engine.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "icon.background-texture",
                label: "Configure Background Texture",
                hook: "edit",
                description: "Enable, configure, or disable procedural or custom background texture overlays.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "icon.export",
                label: "Export All Platforms",
                hook: "render",
                shortcut: "cmd+e",
                description: "Compile Apple .icon/Assets.car/.icns, Android, Windows, Linux, HarmonyOS, and Web icon outputs.",
                dryRunDefault: true,
                destructive: false
            ),
            BladeActionDescriptor(
                id: "icon.validate",
                label: "Validate Icon Project",
                hook: "inspect",
                description: "Validate icon project metadata, layers, optical metrics, and platform constraints.",
                dryRunDefault: true,
                destructive: false
            ),
        ]
    )

    public var cliCommands: [FaberPluginCommandSpec] {
        [
            .init(name: "init", summary: "Create a new universal icon project", usage: "faber init <dir> --name <name> [--material <preset>] [--app-id <id>]"),
            .init(name: "import-foreground", summary: "Trim and center foreground subject artwork", usage: "faber import-foreground <image> --out <png>"),
            .init(name: "sample-background", summary: "Normalize full-bleed background texture", usage: "faber sample-background <image> --out <png>"),
            .init(name: "validate", summary: "Validate an icon project or .icon bundle", usage: "faber validate <project.json|.icon> [--json]"),
            .init(name: "build", summary: "Compile all-platform icon outputs", usage: "faber build <project.json|.icon> --out <dir> [--targets <list>]"),
            .init(name: "icon-edit", summary: "Apply deterministic layer/texture edit via Rust icon kernel", usage: "faber icon-edit <project.json|.icon> <op-json> [--write]"),
            .init(name: "icon-compare", summary: "Manage multi-icon comparison board", usage: "faber icon-compare <list|add|snapshot|move|select|pin|remove|layout|clear>"),
        ]
    }

    public func match(path: URL) -> FaberPluginMatchResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path.path, isDirectory: &isDir) else {
            return .noMatch
        }
        if isDir.boolValue {
            let iconJSON = path.appendingPathComponent("icon.json")
            if fm.fileExists(atPath: iconJSON.path),
               (try? AppleIconBundleCodec.read(from: path)) != nil {
                return FaberPluginMatchResult(matches: true, confidence: 100, mediaType: "application/vnd.apple.icon")
            }
            let faberJSON = path.appendingPathComponent("faber.json")
            if fm.fileExists(atPath: faberJSON.path),
               let data = try? Data(contentsOf: faberJSON),
               (try? JSONDecoder().decode(IconProject.self, from: data)) != nil {
                return FaberPluginMatchResult(matches: true, confidence: 95, mediaType: "application/vnd.faber.icon+json")
            }
            let contentsJSON = path.appendingPathComponent("Contents.json")
            if path.pathExtension.lowercased() == "appiconset", fm.fileExists(atPath: contentsJSON.path),
               let data = try? Data(contentsOf: contentsJSON),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               obj["images"] is [Any] {
                return FaberPluginMatchResult(matches: true, confidence: 98, mediaType: "application/vnd.apple.appiconset")
            }
            return .noMatch
        }

        let ext = path.pathExtension.lowercased()
        let name = path.lastPathComponent.lowercased()
        if let data = try? Data(contentsOf: path, options: .mappedIfSafe) {
            let headBytes = Array(data.prefix(4096))
            let gatePacked: UInt32 = headBytes.withUnsafeBufferPointer { ptr in
                faber_blade_magic_gate_v2(ptr.baseAddress, ptr.count, 0, 2, 1, 1)
            }
            let magic = gatePacked >> 8
            let decision = gatePacked & 0xFF
            // Reject polyglots, invalid tiers/trust, and executable headers fail-closed via Rust gate.
            let isExec = headBytes.starts(with: [0x7F, 0x45, 0x4C, 0x46])
                || headBytes.starts(with: [0xFE, 0xED, 0xFA, 0xCE])
                || headBytes.starts(with: [0xFE, 0xED, 0xFA, 0xCF])
                || headBytes.starts(with: [0xCF, 0xFA, 0xED, 0xFE])
                || headBytes.starts(with: [0xCA, 0xFE, 0xBA, 0xBE])
                || headBytes.starts(with: [0x4D, 0x5A])
                || headBytes.starts(with: [0x23, 0x21])
            guard magic != 255, !isExec, (decision == 5 || decision == 0) else {
                return .noMatch
            }
            if name == "faber.json", (try? JSONDecoder().decode(IconProject.self, from: data)) != nil {
                return FaberPluginMatchResult(matches: true, confidence: 96, mediaType: "application/vnd.faber.icon+json")
            }
            if name == "icon.json",
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               obj["groups"] is [Any] || obj["fill"] != nil || obj["fill-specializations"] != nil {
                return FaberPluginMatchResult(matches: true, confidence: 96, mediaType: "application/vnd.apple.icon")
            }
            if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
                guard magic == 1, decision == 5 else { return .noMatch }
                return FaberPluginMatchResult(matches: true, confidence: 88, mediaType: "image/png")
            }
            if data.starts(with: Array("icns".utf8)), data.count >= 8 {
                return FaberPluginMatchResult(matches: true, confidence: 92, mediaType: "image/icns")
            }
            if data.starts(with: [0x00, 0x00, 0x01, 0x00]), data.count >= 22 {
                return FaberPluginMatchResult(matches: true, confidence: 92, mediaType: "image/vnd.microsoft.icon")
            }
            if ext == "svg" && SafeFileIO.isValidSVGData(data) {
                return FaberPluginMatchResult(matches: true, confidence: 92, mediaType: "image/svg+xml")
            }
        }
        return .noMatch
    }

    public func inspect(request: FaberPluginInspectRequest) async throws -> ReviewCheckReceiptV2 {
        let url = request.sourceURL
        let rawDigest: String
        if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            rawDigest = Self.sha256Hex(data)
        } else {
            rawDigest = Self.sha256Hex(Data(url.path.utf8))
        }

        let matchResult = match(path: url)
        guard matchResult.matches else {
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: .fail,
                blocking: 1,
                advisory: 0,
                digest: rawDigest,
                summary: "Rejected fail-closed: target does not pass Icon Studio magic-byte/structural check."
            )
        }

        if url.lastPathComponent.lowercased() == "faber.json",
           let data = try? Data(contentsOf: url),
           let project = try? JSONDecoder().decode(IconProject.self, from: data) {
            let issues = project.validate()
            return ReviewCheckReceiptV2(
                source: Self.pluginID,
                status: issues.isEmpty ? .pass : .fail,
                blocking: issues.count,
                advisory: 0,
                digest: rawDigest,
                summary: issues.isEmpty ? "IconProject valid." : issues.joined(separator: "; ")
            )
        }

        if url.pathExtension.lowercased() == "icon" {
            do {
                _ = try AppleIconBundleCodec.read(from: url)
                return ReviewCheckReceiptV2(
                    source: Self.pluginID,
                    status: .pass,
                    blocking: 0,
                    advisory: 0,
                    digest: rawDigest,
                    summary: "Apple .icon bundle decoded cleanly."
                )
            } catch {
                return ReviewCheckReceiptV2(
                    source: Self.pluginID,
                    status: .fail,
                    blocking: 1,
                    advisory: 0,
                    digest: rawDigest,
                    summary: error.localizedDescription
                )
            }
        }

        return ReviewCheckReceiptV2(
            source: Self.pluginID,
            status: .pass,
            blocking: 0,
            advisory: 0,
            digest: rawDigest,
            summary: "Matched \(matchResult.mediaType)."
        )
    }

    public func executeAction(
        _ actionID: String,
        params: [String: JSONValue],
        context: FaberPluginActionContext
    ) async throws -> ReviewV2Receipt {
        guard let sourceURL = context.sourceURL else {
            return .failure("invalidTarget", "Icon Studio action '\(actionID)' requires a sourceURL.")
        }
        let opPayload: [String: Any]
        switch actionID {
        case "icon.set-scale", "setScale":
            guard case .number(let scale)? = params["value"] ?? params["scale"] else {
                return .failure("invalidRequest", "Missing numeric 'value'/'scale' parameter.")
            }
            var dict: [String: Any] = ["op": "transform", "scale": scale]
            if case .string(let id)? = params["id"] ?? params["layerId"] { dict["id"] = id }
            if case .string(let name)? = params["layerName"] { dict["layerName"] = name }
            if case .string(let plat)? = params["platform"] { dict["platform"] = plat }
            opPayload = dict
        case "icon.set-opacity", "setOpacity":
            guard case .number(let opacity)? = params["value"] ?? params["opacity"] else {
                return .failure("invalidRequest", "Missing numeric 'value'/'opacity' parameter.")
            }
            var dict: [String: Any] = ["op": "transform", "opacity": opacity]
            if case .string(let id)? = params["id"] ?? params["layerId"] { dict["id"] = id }
            if case .string(let name)? = params["layerName"] { dict["layerName"] = name }
            opPayload = dict
        case "icon.validate":
            let receipt = try await inspect(request: .init(sourceURL: sourceURL))
            return ReviewV2Receipt(
                ok: receipt.status == .pass,
                code: receipt.status == .pass ? "ok" : "validationFailed",
                message: receipt.summary ?? receipt.status.rawValue
            )
        default:
            return .failure("unsupportedAction", "Unsupported Icon Studio action '\(actionID)'.")
        }

        let opData = try JSONSerialization.data(withJSONObject: opPayload)
        guard let opJSON = String(data: opData, encoding: .utf8) else {
            return .failure("invalidRequest", "Failed to encode edit payload.")
        }
        let result = try IconStudioEditEngine.apply(
            path: sourceURL.path,
            operationJSON: opJSON,
            write: context.writeInPlace && !context.dryRun,
            expectedBaseDigest: context.baseDigest
        )
        return ReviewV2Receipt(
            ok: true,
            code: "ok",
            message: result.summary,
            patch: ReviewPatchRecord(
                patchId: "patch_\(result.candidateDigest.prefix(12))",
                outputId: "out_local",
                baseRevisionId: "rev_1",
                baseDigest: result.baseDigest,
                candidateDigest: result.candidateDigest,
                anchorUri: "asset:macos:default@0.0,0.0,1.0,1.0",
                opName: actionID,
                dryRun: !result.mutatedSource,
                committed: result.mutatedSource,
                mutatedSource: result.mutatedSource,
                previewSummary: result.summary,
                beforeSnippet: result.beforeText,
                afterSnippet: result.afterText
            )
        )
    }

    public func promoteScar(request: FaberPluginScarRequest) async throws -> ReviewScarRecord? {
        nil
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
