#if !FABER_APP_STORE
import FaberDaemonCore
#endif
import FaberConformance
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

struct HIGAuditCommand: Equatable, Sendable {
    var targetPath: String?
    var targetId: String? = nil
    var manifestPath: String? = nil
    var geometryJSON: String? = nil
    var bundlePath: String? = nil
    var imagePath: String? = nil
    var includeInferred = false
    var platform: String
    var staticAudit: Bool
    var liveAudit: Bool
    var rubric: Bool
    var strict: Bool
    var changedOnly: Bool
    var baseline: String?
    var json: Bool
}

enum HIGVerb: Equatable, Sendable {
    case list(platform: String?, limit: Int? = nil, offset: Int? = nil, compact: Bool = true, json: Bool)
    case rule(id: String, platform: String?, json: Bool)
    case crosswalk(pattern: String, json: Bool)
    case search(query: String, platform: String?, limit: Int? = nil, offset: Int? = nil, compact: Bool = true, json: Bool)
}

extension OrthogonalCommands {
    static func higAudit(_ command: HIGAuditCommand) throws -> CLIOutput {
        // Explicit evidence files belong to the caller, never substitute a daemon's latest frame.
        let suppliedEvidence = command.geometryJSON != nil || command.bundlePath != nil || command.imagePath != nil
        if FaberDaemonClient.controlMode() == "daemon" && !suppliedEvidence {
            var resolvedStaticDir = command.targetPath.map { URL(fileURLWithPath: $0).path }
                ?? command.manifestPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
            if command.staticAudit && resolvedStaticDir == nil {
                if let explicitManifest = resolvedManifestPathIfPresent(explicit: command.manifestPath) {
                    resolvedStaticDir = URL(fileURLWithPath: explicitManifest).deletingLastPathComponent().path
                } else {
                    resolvedStaticDir = FileManager.default.currentDirectoryPath
                }
            }
            var params: [String: Any] = [
                "platform": command.platform,
                "static": command.staticAudit,
                "live": command.liveAudit,
                "rubric": command.rubric,
                "includeInferred": command.includeInferred,
                "strict": command.strict,
                "changedOnly": command.changedOnly,
            ]
            if let resolvedStaticDir { params["targetPath"] = resolvedStaticDir }
            if let baseline = command.baseline { params["baseline"] = URL(fileURLWithPath: baseline).path }
            if command.liveAudit || (command.rubric && command.targetId != nil) {
                let targetHint = command.targetId ?? command.platform
                if let resolved = try? resolveDaemonSession(targetOrSession: targetHint) {
                    params["session"] = resolved.session
                } else {
                    let all = try listDaemonSessions()
                    if command.targetId == nil, let matching = all.last(where: { $0.platform == command.platform }) {
                        params["session"] = matching.session
                    } else if let targetId = command.targetId, command.liveAudit {
                        throw CLIError.infra("No active daemon session found for target '\(targetId)'.")
                    }
                }
            }
            if let forwarded = try forward(method: "audit.run", params: params, timeoutMs: 60_000) { return forwarded }
        }

        var localInspectURL = command.geometryJSON.map { URL(fileURLWithPath: $0) }
        var localImageURL = command.imagePath.map { URL(fileURLWithPath: $0) }
        var tempInspectURL: URL?
        defer { if let tempInspectURL { try? FileManager.default.removeItem(at: tempInspectURL) } }

        if command.liveAudit || command.rubric, !suppliedEvidence, let targetId = command.targetId {
            do {
                let plane = try SharedWebControl.plane()
                let obs = try SyncBridge.wait {
                    try await plane.inspect(targetId: targetId, som: false, depth: nil, logs: nil, timeoutMs: 5_000)
                }
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-live-audit-\(UUID().uuidString).json")
                try JSONEncoder().encode(obs).write(to: tmp)
                tempInspectURL = tmp
                localInspectURL = tmp
                localImageURL = URL(fileURLWithPath: obs.frame.clean.image)
            } catch {
                // An optional rubric can still return its checklist without a capture.
                if command.liveAudit { throw error }
            }
        }

        let resolvedTargetPath: URL? = if let path = command.targetPath {
            URL(fileURLWithPath: path)
        } else if let manifest = command.manifestPath {
            URL(fileURLWithPath: manifest).deletingLastPathComponent()
        } else if command.staticAudit {
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        } else {
            nil
        }

        let bridge = UnifiedAuditBridge()
        let receipt = try bridge.run(options: UnifiedAuditOptions(
            targetPath: resolvedTargetPath,
            inspectJSONURL: localInspectURL,
            bundleDirectory: command.bundlePath.map { URL(fileURLWithPath: $0) },
            imageURL: localImageURL,
            platform: try specPlatform(command.platform),
            staticAudit: command.staticAudit,
            liveAudit: command.liveAudit,
            rubricAudit: command.rubric,
            strict: command.strict,
            includeInferred: command.includeInferred,
            changedOnly: command.changedOnly,
            baselineURL: command.baseline.map { URL(fileURLWithPath: $0) }
        ))
        let exit = Int32(receipt.exitCode)
        var lines = ["\(receipt.verdict.rawValue) exit \(receipt.exitCode)"]
        if let reason = receipt.reason { lines.append(reason) }
        if command.rubric {
            lines += receipt.findings.map { "\($0.ruleId) (\($0.confidence)) \($0.message)" }
            if case .object(let shelf) = receipt.rubric, case .string(let reason) = shelf["reason"] {
                lines.append(reason)
                if case .array(let criteria) = shelf["criteria"] {
                    for case .object(let item) in criteria {
                        if case .string(let prompt) = item["prompt"] { lines.append(prompt) }
                    }
                }
            }
        }
        return emit(receipt, exit: exit, json: command.json, plain: lines.joined(separator: "\n"))
    }

    static func hig(_ verb: HIGVerb) throws -> CLIOutput {
        let registry = GuidelinesRegistry()
        switch verb {
        case .list(let platform, let limit, let offset, let compact, let json):
            let resolvedOffset = max(0, offset ?? 0)
            let resolvedLimit = min(500, max(1, limit ?? 50))
            var params: [String: Any] = [
                "op": "list",
                "limit": resolvedLimit,
                "offset": resolvedOffset,
                "compact": compact,
            ]
            if let platform, !platform.isEmpty { params["platform"] = platform }
            if let forwarded = try forward(method: "hig.query", params: params) { return forwarded }
            let all = try registry.loadRules(platform: try platform.map { try specPlatform($0) })
            return emitPaginatedHIG(all, offset: resolvedOffset, limit: resolvedLimit, compact: compact, json: json, noun: "rule(s)")
        case .rule(let id, let platform, let json):
            var params: [String: Any] = ["op": "rule", "id": id]
            if let platform, !platform.isEmpty { params["platform"] = platform }
            if let forwarded = try forward(method: "hig.query", params: params) { return forwarded }
            guard let rule = try registry.rule(idOrAlias: id, platform: try platform.map { try specPlatform($0) }) else {
                let receipt = CLIErrorReceipt.make(
                    message: "Unknown guideline '\(id)'.",
                    exitCode: 2,
                    code: "NOT_FOUND",
                    hint: "Run 'faber hig search <query> --json' to discover valid guideline IDs.",
                    retryable: false
                )
                return emit(receipt, exit: 2, json: json, plain: receipt.error.message)
            }
            return emit(rule, exit: 0, json: json, plain: "\(rule.id) \(rule.title)")
        case .crosswalk(let pattern, let json):
            if let forwarded = try forward(method: "hig.query", params: ["op": "crosswalk", "pattern": pattern]) { return forwarded }
            guard let row = try registry.crosswalk(patternID: pattern) else {
                let receipt = CLIErrorReceipt.make(
                    message: "Unknown crosswalk pattern '\(pattern)'.",
                    exitCode: 2,
                    code: "NOT_FOUND",
                    hint: "Run 'faber hig list --json' to inspect available patterns.",
                    retryable: false
                )
                return emit(receipt, exit: 2, json: json, plain: receipt.error.message)
            }
            return emit(row, exit: 0, json: json, plain: "\(row.id) \(row.title)")
        case .search(let query, let platform, let limit, let offset, let compact, let json):
            let resolvedOffset = max(0, offset ?? 0)
            let resolvedLimit = min(500, max(1, limit ?? 50))
            var params: [String: Any] = [
                "op": "search",
                "query": query,
                "limit": resolvedLimit,
                "offset": resolvedOffset,
                "compact": compact,
            ]
            if let platform, !platform.isEmpty { params["platform"] = platform }
            if let forwarded = try forward(method: "hig.query", params: params) { return forwarded }
            let all = try registry.searchRules(query: query, platform: try platform.map { try specPlatform($0) })
            return emitPaginatedHIG(all, offset: resolvedOffset, limit: resolvedLimit, compact: compact, json: json, noun: "match(es)")
        }
    }

    private static func emitPaginatedHIG(
        _ all: [GuidelineRule],
        offset: Int,
        limit: Int,
        compact: Bool,
        json: Bool,
        noun: String
    ) -> CLIOutput {
        let sliced = offset < all.count ? Array(all[offset..<min(all.count, offset + limit)]) : []
        let truncated = offset + sliced.count < all.count
        if compact {
            let compactRules = sliced.map {
                CompactHIGRule(id: $0.id, platform: $0.platform, severity: $0.severity, title: $0.title)
            }
            let receipt = CompactHIGListReceipt(
                ok: true,
                mode: "local",
                total: all.count,
                count: compactRules.count,
                offset: offset,
                limit: limit,
                truncated: truncated,
                compact: true,
                rules: compactRules
            )
            return emit(receipt, exit: 0, json: json, plain: "\(compactRules.count)/\(all.count) \(noun)")
        }
        let receipt = HIGListReceipt(
            ok: true,
            mode: "local",
            total: all.count,
            count: sliced.count,
            offset: offset,
            limit: limit,
            truncated: truncated,
            compact: false,
            rules: sliced
        )
        return emit(receipt, exit: 0, json: json, plain: "\(sliced.count)/\(all.count) \(noun)")
    }
}

extension CLIParser {
    static func parseHIGAudit(_ args: [String]) throws -> CLICommand {
        var targetPath: String?
        var targetId: String?
        var manifestPath: String?
        var geometryJSON: String?
        var bundlePath: String?
        var imagePath: String?
        var includeInferred = false
        var platform = "web"
        var staticAudit = false
        var liveAudit = false
        var rubric = false
        var strict = false
        var changedOnly = false
        var baseline: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--static" { staticAudit = true; i += 1; continue }
            if arg == "--live" { liveAudit = true; i += 1; continue }
            if arg == "--include-inferred" { includeInferred = true; i += 1; continue }
            if arg == "--rubric" { rubric = true; i += 1; continue }
            if arg == "--strict" { strict = true; i += 1; continue }
            if arg == "--changed-only" { changedOnly = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "audit") }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--platform": platform = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--baseline": baseline = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--path": targetPath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--manifest": manifestPath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--bundle": bundlePath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--image": imagePath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--geometry-json", "--inspect-json": geometryJSON = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--target":
                    let val = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    if targetPath == nil && FileManager.default.fileExists(atPath: val) {
                        targetPath = val
                    } else {
                        targetId = val
                    }
                default: throw CLIError.usage("Unknown option '\(flag)' for orthogonal 'audit'.")
                }
            } else if targetPath == nil {
                targetPath = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected argument '\(arg)' for orthogonal 'audit'.")
            }
        }
        platform = platform == "harmonyos" ? "harmony" : platform
        _ = try faberPlatform(platform)
        if bundlePath != nil && (geometryJSON != nil || imagePath != nil) {
            throw CLIError.usage("Use either --bundle or a single observation with --inspect-json and --image.")
        }
        if !staticAudit && !liveAudit && !rubric {
            liveAudit = geometryJSON != nil || bundlePath != nil
            staticAudit = !liveAudit
        }
        return .higAudit(HIGAuditCommand(
            targetPath: targetPath,
            targetId: targetId,
            manifestPath: manifestPath,
            geometryJSON: geometryJSON,
            bundlePath: bundlePath,
            imagePath: imagePath,
            includeInferred: includeInferred,
            platform: platform,
            staticAudit: staticAudit,
            liveAudit: liveAudit,
            rubric: rubric,
            strict: strict,
            changedOnly: changedOnly,
            baseline: baseline,
            json: json
        ))
    }

    static func parseHIG(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else { throw CLIError.usage("Usage: faber hig list|rule|crosswalk|search|brief|learn|promote") }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "hig") }
        var platform: String?
        var limit: Int?
        var offset: Int?
        var compact = true
        var json = false
        var positional: [String] = []
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--compact" { compact = true; i += 1; continue }
            if arg == "--full" { compact = false; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "hig") }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--platform": platform = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--limit":
                    let val = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    guard (1...500).contains(val) else { throw CLIError.usage("Option '--limit' must be in 1...500.") }
                    limit = val
                case "--offset":
                    let val = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    guard val >= 0 else { throw CLIError.usage("Option '--offset' must be >= 0.") }
                    offset = val
                default: throw CLIError.usage("Unknown option '\(flag)' for 'hig'.")
                }
            } else {
                positional.append(arg)
                i += 1
            }
        }
        if platform == "harmonyos" { platform = "harmony" }
        if let platform { _ = try faberPlatform(platform) }
        switch verb {
        case "list": return .hig(.list(platform: platform, limit: limit, offset: offset, compact: compact, json: json))
        case "rule":
            guard let id = positional.first else { throw CLIError.usage("hig rule requires an id") }
            return .hig(.rule(id: id, platform: platform, json: json))
        case "crosswalk":
            guard let pattern = positional.first else { throw CLIError.usage("hig crosswalk requires a pattern id") }
            return .hig(.crosswalk(pattern: pattern, json: json))
        case "search":
            guard let query = positional.first else { throw CLIError.usage("hig search requires a query") }
            return .hig(.search(query: query, platform: platform, limit: limit, offset: offset, compact: compact, json: json))
        default: throw CLIError.usage("Unknown hig verb '\(verb)'.")
        }
    }
}

private struct CompactHIGRule: Codable {
    var id: String
    var platform: String
    var severity: String
    var title: String
}

private struct CompactHIGListReceipt: Codable {
    var ok: Bool
    var mode: String
    var total: Int
    var count: Int
    var offset: Int
    var limit: Int
    var truncated: Bool
    var compact: Bool
    var rules: [CompactHIGRule]
}

private struct HIGListReceipt: Codable {
    var ok: Bool
    var mode: String
    var total: Int
    var count: Int
    var offset: Int
    var limit: Int
    var truncated: Bool
    var compact: Bool
    var rules: [GuidelineRule]
}
