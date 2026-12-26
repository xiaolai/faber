import FaberCore
import FaberRust
import Foundation

/// CLI command parsing & execution owned by `FaberPluginIconStudio`.
/// `FaberCLI` mounts these commands via a thin forwarding adapter (`IconCommandAdapter.swift`).
public enum IconStudioCLI {
    public enum InitRoute: Equatable, Sendable {
        case iconProject
        case repoInit
        case conflict
    }

    public struct Output: Equatable, Sendable {
        public let stdout: String
        public let stderr: String
        public let exitCode: Int32

        public init(stdout: String, stderr: String, exitCode: Int32) {
            self.stdout = stdout
            self.stderr = stderr
            self.exitCode = exitCode
        }
    }

    public static func classifyInitRoute(_ args: [String]) -> InitRoute {
        let iconFlags: Set<String> = ["--name", "--material", "--app-id"]
        let repoOnlyFlags: Set<String> = ["--dir", "--write"]
        let valueTakingFlags: Set<String> = ["--name", "--material", "--app-id", "--dir"]

        var hasIconFlag = false
        var hasRepoOnlyFlag = false
        var hasPositionalArg = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return .iconProject
            } else if let (flag, inlineValue) = splitFlag(arg) {
                if iconFlags.contains(flag) { hasIconFlag = true }
                if repoOnlyFlags.contains(flag) { hasRepoOnlyFlag = true }
                if valueTakingFlags.contains(flag), inlineValue == nil {
                    i += 2
                } else {
                    i += 1
                }
            } else {
                hasPositionalArg = true
                i += 1
            }
        }

        switch faber_icon_init_route_v1(hasIconFlag, hasRepoOnlyFlag, hasPositionalArg) {
        case 1: return .iconProject
        case 2: return .repoInit
        default: return .conflict
        }
    }

    public static func runIconEdit(
        path: String,
        operation: String,
        write: Bool = false,
        expectedBaseDigest: String? = nil,
        previewEnvelope: Bool = false
    ) throws -> Output {
        guard !(previewEnvelope && write) else {
            throw IconStudioEditError.usage("Cannot combine preview with write; preview is strictly dry-run.")
        }
        let result = try IconStudioEditEngine.apply(
            path: path,
            operationJSON: operation,
            write: write,
            expectedBaseDigest: expectedBaseDigest
        )
        if previewEnvelope {
            let payload: [String: Any] = [
                "ok": result.ok,
                "valid": result.ok,
                "dryRun": result.dryRun,
                "mutatedSource": result.mutatedSource,
                "sourceFormat": result.sourceFormat,
                "baseDigest": result.baseDigest,
                "candidateDigest": result.candidateDigest,
                "forwardPatch": ["afterText": result.afterText, "fullText": result.afterText],
                "inversePatch": ["beforeText": result.beforeText],
                "previewSummary": result.summary,
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            return Output(stdout: String(decoding: data, as: UTF8.self) + "\n", stderr: "", exitCode: 0)
        }
        return Output(stdout: result.afterText, stderr: "", exitCode: 0)
    }

    public struct DiscoveredIconEntry: Codable, Equatable, Sendable {
        public let id: String
        public let path: String
        public let relativePath: String
        public let displayName: String
        public let platform: String
        public let kind: String
        public let isTray: Bool
        public let pixelSize: Int?
        public let priorityScore: Int
        public let detailSubtitle: String

        init(_ icon: DiscoveredProjectIcon) {
            self.id = icon.id
            self.path = icon.url.path
            self.relativePath = icon.relativePath
            self.displayName = icon.displayName
            self.platform = icon.platform.rawValue
            self.kind = icon.kind.rawValue
            self.isTray = icon.isTray
            self.pixelSize = icon.pixelSize
            self.priorityScore = icon.priorityScore
            self.detailSubtitle = icon.detailSubtitle
        }
    }

    public struct IconDiscoveryReceipt: Codable, Equatable, Sendable {
        public let ok: Bool
        public let repoPath: String
        public let primaryAppIcon: DiscoveredIconEntry?
        public let primaryTrayIcon: DiscoveredIconEntry?
        public let count: Int
        public let discoveredIcons: [DiscoveredIconEntry]
    }

    public static func runIconDiscover(directory: String, json: Bool) throws -> Output {
        guard !directory.isEmpty, !directory.utf8.contains(0) else {
            throw IconStudioEditError.usage("Directory path must be non-empty.")
        }
        let repoURL = URL(fileURLWithPath: directory).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: repoURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw IconStudioEditError.notFound("Directory does not exist: '\(directory)'.")
        }
        let result = ProjectIconDiscovery.discover(in: repoURL)
        let entries = result.discoveredIcons.map(DiscoveredIconEntry.init)
        let receipt = IconDiscoveryReceipt(
            ok: true,
            repoPath: result.repoURL.path,
            primaryAppIcon: result.primaryAppIcon.map(DiscoveredIconEntry.init),
            primaryTrayIcon: result.primaryTrayIcon.map(DiscoveredIconEntry.init),
            count: entries.count,
            discoveredIcons: entries
        )
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(receipt)
            return Output(stdout: String(decoding: data, as: UTF8.self) + "\n", stderr: "", exitCode: 0)
        }
        if entries.isEmpty {
            return Output(stdout: "No icons discovered in \(result.repoURL.path)\n", stderr: "", exitCode: 0)
        }
        var lines = ["Discovered \(entries.count) icon(s) in \(result.repoURL.path):"]
        for entry in entries {
            let tag = entry.isTray ? "tray" : "app"
            lines.append("  [\(entry.platform)/\(tag)] \(entry.relativePath) (\(entry.detailSubtitle), score=\(entry.priorityScore))")
        }
        return Output(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    public static func runIconCompare(
        action: String,
        args: [String],
        statePath: String?,
        json: Bool
    ) throws -> Output {
        let stateURL = statePath.map { URL(fileURLWithPath: $0).standardizedFileURL }
            ?? IconComparisonBoard.defaultStateURL
        func edit(_ body: (inout IconCompareBoardState) throws -> Void) throws -> IconCompareBoardState {
            try IconComparisonBoard.update(at: stateURL, change: body)
        }
        let state: IconCompareBoardState
        switch action {
        case "list" where args.isEmpty:
            state = try IconComparisonBoard.loadState(from: stateURL)
        case "add" where !args.isEmpty && args.allSatisfy({ !$0.isEmpty }):
            let urls = args.map { URL(fileURLWithPath: $0).standardizedFileURL }
            state = try edit { board in
                guard !IconComparisonBoard.addFiles(urls, to: &board).isEmpty else {
                    throw IconStudioEditError.validationFailed(["No readable icon files could be added."])
                }
            }
        case "snapshot" where (1...2).contains(args.count) && !args[0].isEmpty:
            let url = URL(fileURLWithPath: args[0]).standardizedFileURL
            guard let image = IconComparisonBoard.decodeImage(from: url) else {
                throw IconStudioEditError.validationFailed(["Could not decode snapshot source: \(args[0])"])
            }
            let label = args.count == 2 ? args[1] : url.deletingPathExtension().lastPathComponent
            state = try edit { board in
                _ = try IconComparisonBoard.snapshot(image, title: label, at: stateURL, in: &board)
            }
        case "move":
            guard args.count == 2, let id = UUID(uuidString: args[0]), let delta = Int(args[1]) else {
                throw IconStudioEditError.usage("Expected 'faber icon-compare move <uuid> <delta>'")
            }
            state = try edit { board in
                guard IconComparisonBoard.move(id, by: delta, in: &board) else {
                    throw IconStudioEditError.validationFailed(["Unknown comparison item ID: \(args[0])"])
                }
            }
        case "select" where args.count == 1 && args[0].lowercased() == "none":
            state = try edit { _ = IconComparisonBoard.select(id: nil, in: &$0) }
        case "select", "pin", "remove":
            guard args.count == 1, let id = UUID(uuidString: args[0]) else {
                throw IconStudioEditError.usage("Expected a UUID for 'icon-compare \(action)'.")
            }
            state = try edit { board in
                let changed = switch action {
                case "select": IconComparisonBoard.select(id: id, in: &board)
                case "pin": IconComparisonBoard.togglePin(id: id, in: &board)
                default: IconComparisonBoard.remove(id: id, from: &board)
                }
                guard changed else {
                    throw IconStudioEditError.validationFailed(["Cannot \(action) comparison item ID: \(args[0])"])
                }
            }
        case "layout":
            guard args.count == 2, let density = IconCompareLayoutDensity(rawValue: args[0]),
                  let backdrop = IconCompareBackdrop(rawValue: args[1]) else {
                throw IconStudioEditError.usage("Expected 'faber icon-compare layout <density> <backdrop>'")
            }
            state = try edit {
                $0.density = density.rawValue
                $0.backdrop = backdrop.rawValue
            }
        case "clear" where args.isEmpty:
            state = try edit { IconComparisonBoard.clearUnpinned(in: &$0) }
        default:
            throw IconStudioEditError.usage("Invalid icon-compare action or arguments. See 'faber icon-compare --help'.")
        }

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let encoded = String(decoding: try encoder.encode(state), as: UTF8.self) + "\n"
            return Output(stdout: encoded, stderr: "", exitCode: 0)
        }
        let ordered = state.orderedItems
        let summary = ordered.isEmpty
            ? "0 icons on comparison board\n"
            : ordered.map { "\($0.isPinned ? "[PIN] " : "")\($0.title) (\($0.pixelDimensions)) [\($0.id.uuidString)]" }.joined(separator: "\n") + "\n"
        return Output(stdout: summary, stderr: "", exitCode: 0)
    }

    private static func splitFlag(_ arg: String) -> (flag: String, inlineValue: String?)? {
        guard arg.hasPrefix("--"), arg.count > 2 else { return nil }
        if let eq = arg.firstIndex(of: "=") {
            return (String(arg[..<eq]), String(arg[arg.index(after: eq)...]))
        }
        return (arg, nil)
    }
}
