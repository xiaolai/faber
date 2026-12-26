import FaberRust
import FaberCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

// MARK: - MCP JSON-RPC 2.0 Server (Typed Command Dispatch)

final class MCPServerSession: @unchecked Sendable {
    private let lock = NSLock()
    private var _protocolVersion: String
    private var _initialized: Bool = false
    let profile: DesignBuildProfile

    init(
        protocolVersion: String = DesignContract.legacyMCPProtocolVersion,
        profile: DesignBuildProfile = .macDesignEnabled
    ) {
        self._protocolVersion = protocolVersion
        self.profile = profile
    }

    var protocolVersion: String {
        lock.withLock { _protocolVersion }
    }

    var initialized: Bool {
        lock.withLock { _initialized }
    }

    var supportsStructuredOutput: Bool {
        DesignContract.supportsStructuredOutput(for: protocolVersion)
    }

    @discardableResult
    func negotiate(clientVersion: String?) -> String {
        let negotiated = DesignContract.negotiateMCPProtocolVersion(clientVersion)
        lock.withLock { _protocolVersion = negotiated }
        return negotiated
    }

    func markInitialized() {
        lock.withLock { _initialized = true }
    }
}

enum MCPServer {
    static let protocolVersion = DesignContract.defaultMCPProtocolVersion
    static let supportedProtocolVersions = DesignContract.supportedMCPProtocolVersions
    static let orthogonalToolNames = MCPToolRegistry.orthogonalToolNames

    typealias ExtractedFrame = MCPTransport.ExtractedFrame

    static func runStdio(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput,
        profile: DesignBuildProfile = .macDesignEnabled
    ) {
        MCPSessionCache.shared.setEnabled(true)
        let session = MCPServerSession(profile: profile)
        MCPTransport.runStdio(input: input, output: output) { payload in
            handleMessageData(payload, session: session)
        }
    }

    static func extractNextFrame(from buffer: inout Data) -> ExtractedFrame? {
        MCPTransport.extractNextFrame(from: &buffer)
    }

    static func toolDefinitions(
        profile: DesignBuildProfile = .macDesignEnabled,
        includeOutputSchema: Bool = false
    ) -> [[String: Any]] {
        MCPToolRegistry.toolDefinitions(profile: profile, includeOutputSchema: includeOutputSchema)
    }

    // MARK: - Message Dispatch

    /// Stateless convenience entry point (defaults to legacy `2025-03-26` compatibility when called
    /// directly without an `initialize` handshake).
    static func handleMessageData(_ data: Data) -> Data? {
        handleMessageData(data, session: MCPServerSession())
    }

    /// Handles a single JSON-RPC 2.0 request/notification payload within an `MCPServerSession`
    /// and returns serialized response JSON, or `nil` for notifications (requests without an `id`).
    static func handleMessageData(_ data: Data, session: MCPServerSession) -> Data? {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              let request = rawObject as? [String: Any]
        else {
            return MCPTransport.serializeError(id: NSNull(), code: -32700, message: "Parse error: invalid JSON payload")
        }

        let id = request["id"]
        let isNotification = (id == nil)

        guard let method = request["method"] as? String else {
            if isNotification { return nil }
            return MCPTransport.serializeError(id: id ?? NSNull(), code: -32600, message: "Invalid Request: missing 'method'")
        }

        let params = request["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let clientVersion = params["protocolVersion"] as? String
            let negotiatedVersion = session.negotiate(clientVersion: clientVersion)
            let result: [String: Any] = [
                "protocolVersion": negotiatedVersion,
                "capabilities": [
                    "tools": ["listChanged": false],
                ],
                "serverInfo": [
                    "name": CLIConstants.toolName,
                    "version": CLIConstants.version,
                ],
            ]
            return isNotification ? nil : MCPTransport.serializeResult(id: id!, result: result)

        case "notifications/initialized", "initialized":
            session.markInitialized()
            return nil

        case "ping":
            return isNotification ? nil : MCPTransport.serializeResult(id: id!, result: [:])

        case "tools/list":
            let tools = toolDefinitions(
                profile: session.profile,
                includeOutputSchema: session.supportsStructuredOutput
            )
            return isNotification ? nil : MCPTransport.serializeResult(id: id!, result: ["tools": tools])

        case "tools/call":
            guard let toolName = params["name"] as? String, !toolName.isEmpty else {
                return isNotification ? nil : MCPTransport.serializeError(id: id!, code: -32602, message: "Invalid params: missing tool 'name'")
            }
            let toolArgs = params["arguments"] as? [String: Any] ?? [:]
            let result = callTool(
                name: toolName,
                arguments: toolArgs,
                profile: session.profile,
                includeStructuredContent: session.supportsStructuredOutput
            )
            return isNotification ? nil : MCPTransport.serializeResult(id: id!, result: result)

        default:
            if isNotification { return nil }
            return MCPTransport.serializeError(id: id!, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Typed Tool Dispatch (Zero Argv Stringification)

    static func callTool(
        name: String,
        arguments: [String: Any],
        profile: DesignBuildProfile = .macDesignEnabled,
        includeStructuredContent: Bool = false
    ) -> [String: Any] {
        let isDesignTool = MCPToolRegistry.allDesignToolNames.contains(name)
        let fallbackDesignOp: DesignOp = {
            if let raw = MCPTransport.nonEmptyString(arguments["op"]), let parsed = DesignOp(rawValue: raw) {
                return parsed
            }
            switch name {
            case "faber_design_read": return .describe
            case "faber_design_run": return .open
            case "faber_design_source": return .apply
            default: return .describe
            }
        }()

        do {
            // Single source of truth: enforce session.profile on tool dispatch.
            let allowedTools = Set(MCPToolRegistry.orthogonalToolNames(for: profile))
            let higOp = MCPTransport.nonEmptyString(arguments["op"]) ?? ""
            switch faber_mcp_dispatch_v1(allowedTools.contains(name), MCPToolRegistry.reviewToolNames.contains(name),
                                         isDesignTool, MCPToolRegistry.legacyMacToolNames.contains(name),
                                         profile == .offlinePortable && name == "faber_hig", higOp == "list") {
            case 0: break
            case 1:
                throw ReviewCommands.Failure(.failure("gap", "Review is unavailable in this profile.",
                                                      recovery: "Call tools/list to inspect available tools."))
            case 2:
                return MCPTransport.mcpDesignToolError(
                    op: fallbackDesignOp,
                    code: .unsupported,
                    message: "Tool '\(name)' is disabled under profile '\(profile.rawValue)'.",
                    hint: "Call tools/list to inspect enabled tools for this build profile.",
                    includeStructuredContent: includeStructuredContent
                )
            case 3:
                return MCPTransport.mcpToolError(
                    "Tool '\(name)' is disabled under profile '\(profile.rawValue)'.",
                    code: "UNSUPPORTED",
                    hint: "Call tools/list to inspect enabled tools for this build profile.",
                    exitCode: 3,
                    includeStructuredContent: includeStructuredContent
                )
            case 4:
                return MCPTransport.mcpToolError(
                    "Operation '\(higOp)' is disabled under profile '\(profile.rawValue)'; only 'list' is enabled offline.",
                    code: "UNSUPPORTED",
                    exitCode: 3,
                    includeStructuredContent: includeStructuredContent
                )
            default:
                throw MCPDispatchError("Unknown tool '\(name)'.", code: "UNKNOWN_TOOL",
                                       hint: "Call tools/list to inspect the \(allowedTools.count) available Faber MCP tools.")
            }
            // Batch/macro execution on faber_act (keeps 14/18 MCP tool catalog invariant intact).
            if name == "faber_act", let rawSteps = arguments["steps"] {
                guard let target = MCPTransport.nonEmptyString(arguments["target"]) else {
                    throw MCPDispatchError("Missing target.", hint: "Provide 'target' for batch faber_act.")
                }
                guard let steps = rawSteps as? [[String: Any]] else {
                    throw MCPDispatchError("Argument 'steps' must be an array of step objects.")
                }
                let mode = MCPTransport.nonEmptyString(arguments["mode"]) ?? "fast"
                guard mode == "fast" || mode == "evidence" else {
                    throw MCPDispatchError("Argument 'mode' must be 'fast' or 'evidence'.")
                }
                let returnOnlyFinal = (arguments["returnOnlyFinal"] as? Bool) ?? true
                let extract = arguments["extract"] as? [String] ?? []
                let stopOnError = (arguments["stopOnError"] as? Bool) ?? true
                return MCPBatchRunner.run(
                    target: target,
                    steps: steps,
                    mode: mode,
                    returnOnlyFinal: returnOnlyFinal,
                    extract: extract,
                    stopOnError: stopOnError,
                    includeStructuredContent: includeStructuredContent
                )
            }

            // Short-TTL idempotent read cache for faber_inspect and non-deep faber_doctor.
            let cacheEntry: (key: String, scope: String, ttlMs: Int)? = {
                if name == "faber_inspect", let target = MCPTransport.nonEmptyString(arguments["target"]) {
                    let ttl = MCPTransport.intArg(arguments["cacheTtlMs"]) ?? 2_500
                    if ttl > 0 {
                        return (MCPReadCache.inspectKey(target: target, arguments: arguments), "inspect:\(target)", min(30_000, ttl))
                    }
                } else if name == "faber_doctor",
                          (arguments["deep"] as? Bool) != true,
                          (arguments["fix"] as? Bool) != true,
                          MCPTransport.nonEmptyString(arguments["bundle"]) == nil,
                          (MCPTransport.nonEmptyString(arguments["op"]) ?? "doctor") == "doctor" {
                    return (MCPReadCache.doctorKey(arguments: arguments), "doctor", 5_000)
                }
                return nil
            }()
            if let cacheEntry, let hit = MCPReadCache.shared.get(key: cacheEntry.key) {
                return hit
            }

            // Invalidate caches immediately before any mutating target/app/act dispatch.
            if name == "faber_act", let target = MCPTransport.nonEmptyString(arguments["target"]) {
                MCPReadCache.shared.invalidate(scope: "inspect:\(target)")
            } else if name == "faber_target" {
                let op = MCPTransport.nonEmptyString(arguments["op"]) ?? ""
                if ["up", "down", "set", "input", "console.input", "restore", "suspend", "resume"].contains(op) {
                    if let id = MCPTransport.nonEmptyString(arguments["id"] ?? arguments["target"]) {
                        MCPReadCache.shared.invalidate(scope: "inspect:\(id)")
                        if ["up", "down", "set", "restore", "suspend", "resume"].contains(op) {
                            MCPSessionCache.shared.invalidate(targetOrSession: id)
                        }
                    } else {
                        MCPReadCache.shared.invalidateAll()
                        MCPSessionCache.shared.invalidateAll()
                    }
                }
            } else if name == "faber_app" {
                let op = MCPTransport.nonEmptyString(arguments["op"]) ?? ""
                if ["launch", "kill", "route"].contains(op), let target = MCPTransport.nonEmptyString(arguments["target"]) {
                    MCPReadCache.shared.invalidate(scope: "inspect:\(target)")
                    MCPSessionCache.shared.invalidate(targetOrSession: target)
                }
            }

            let command = try buildCommand(name: name, arguments: arguments, profile: profile)
            let result = MCPTransport.toolResult(
                CLIRunner.execute(command, wantsJSON: true),
                includeStructuredContent: includeStructuredContent
            )
            if (result["isError"] as? Bool) == true,
               let target = MCPTransport.nonEmptyString(arguments["target"] ?? arguments["id"]),
               let content = result["content"] as? [[String: Any]],
               let text = content.first?["text"] as? String,
               (text.contains("STALE_REF") || text.contains("Unknown session") || text.contains("Session stopped") || text.contains("No active daemon session")) {
                MCPSessionCache.shared.invalidate(targetOrSession: target)
                MCPReadCache.shared.invalidate(scope: "inspect:\(target)")
            }
            if let cacheEntry {
                MCPReadCache.shared.set(key: cacheEntry.key, scope: cacheEntry.scope, result: result, ttlMs: cacheEntry.ttlMs)
            }
            return result
        } catch let error as ParityCommands.InvalidRequest {
            return MCPTransport.toolResult(ParityCommands.output(error.receipt), includeStructuredContent: includeStructuredContent)
        } catch let error as ReviewCommands.Failure {
            return MCPTransport.toolResult(ReviewCommands.output(error.receipt), includeStructuredContent: includeStructuredContent)
        } catch let error as DesignContractError {
            return MCPTransport.mcpDesignToolError(
                op: fallbackDesignOp,
                code: error.code,
                message: error.localizedDescription,
                includeStructuredContent: includeStructuredContent
            )
        } catch let error as MCPDispatchError {
            if isDesignTool {
                let code = DesignFailureCode(rawValue: error.code) ?? .invalidInput
                return MCPTransport.mcpDesignToolError(
                    op: fallbackDesignOp,
                    code: code,
                    message: error.message,
                    hint: error.hint,
                    includeStructuredContent: includeStructuredContent
                )
            }
            return MCPTransport.mcpToolError(
                error.message,
                code: error.code,
                hint: error.hint,
                retryable: error.retryable,
                exitCode: error.exitCode,
                includeStructuredContent: includeStructuredContent
            )
        } catch let error as CLIError {
            if isDesignTool {
                let code: DesignFailureCode = error.exitCode == 2 ? .invalidInput : (error.exitCode == 3 ? .unsupported : .outcomeUnknown)
                return MCPTransport.mcpDesignToolError(
                    op: fallbackDesignOp,
                    code: code,
                    message: error.localizedDescription,
                    includeStructuredContent: includeStructuredContent
                )
            }
            return MCPTransport.mcpToolError(
                error.localizedDescription,
                code: error.exitCode == 2 ? "USAGE_ERROR" : (error.exitCode == 3 ? "INFRA_UNAVAILABLE" : "RUNTIME_ERROR"),
                retryable: error.exitCode == 3,
                exitCode: error.exitCode,
                includeStructuredContent: includeStructuredContent
            )
        } catch {
            if isDesignTool {
                return MCPTransport.mcpDesignToolError(
                    op: fallbackDesignOp,
                    code: .invalidInput,
                    message: error.localizedDescription,
                    includeStructuredContent: includeStructuredContent
                )
            }
            return MCPTransport.mcpToolError(
                error.localizedDescription,
                code: "USAGE_ERROR",
                exitCode: 2,
                includeStructuredContent: includeStructuredContent
            )
        }
    }

    struct MCPDispatchError: Error, LocalizedError {
        let message: String
        let code: String
        let hint: String?
        let retryable: Bool
        let exitCode: Int32

        var errorDescription: String? { message }

        init(_ message: String, code: String = "USAGE_ERROR", hint: String? = nil, retryable: Bool = false, exitCode: Int32 = 2) {
            self.message = message
            self.code = code
            self.hint = hint
            self.retryable = retryable
            self.exitCode = exitCode
        }
    }

    private static func buildCommand(
        name: String,
        arguments: [String: Any],
        profile: DesignBuildProfile
    ) throws -> CLICommand {
        switch name {
        case "faber_status":
            let op = MCPTransport.nonEmptyString(arguments["op"]) ?? "status"
            switch op {
            case "status":
                return .status(json: true)
            case "permissions":
                return .permissions(.status(json: true))
            case "update":
                return .update(.status(json: true))
            default:
                throw MCPDispatchError("Unsupported faber_status op '\(op)'.", hint: "Valid ops: status, permissions, update.")
            }

        case "faber_doctor":
            let op = MCPTransport.nonEmptyString(arguments["op"]) ?? "doctor"
            let dir = MCPTransport.nonEmptyString(arguments["dir"])
            let platform: FaberPlatform?
            if let raw = MCPTransport.nonEmptyString(arguments["platform"]), raw != "all" {
                guard let parsed = FaberPlatform(rawValue: raw) else {
                    throw MCPDispatchError("Unknown platform '\(raw)'.")
                }
                platform = parsed
            } else {
                platform = nil
            }
            switch op {
            case "doctor":
                let layer: DoctorLayer
                if let rawLayer = MCPTransport.nonEmptyString(arguments["layer"]) {
                    guard let parsed = DoctorLayer(rawValue: rawLayer) else {
                        throw MCPDispatchError("Unknown layer '\(rawLayer)'.")
                    }
                    layer = parsed
                } else {
                    layer = .all
                }
                return .doctor(DoctorCommandOptions(
                    platform: platform,
                    layer: layer,
                    projectDir: dir,
                    deep: (arguments["deep"] as? Bool) == true,
                    fix: (arguments["fix"] as? Bool) == true,
                    cached: (arguments["cached"] as? Bool) == true,
                    bundlePath: MCPTransport.nonEmptyString(arguments["bundle"]),
                    anonymize: (arguments["anonymize"] as? Bool) == true,
                    includeErrorLimit: MCPTransport.intArg(arguments["includeErrorLimit"]) ?? 20,
                    json: true
                ))
            case "onboard.status":
                return .onboard(.status(dir: dir, json: true))
            case "onboard.scan":
                return .onboard(.scan(
                    dir: dir,
                    lan: (arguments["lan"] as? Bool) ?? true,
                    ai: (arguments["ai"] as? Bool) ?? true,
                    json: true
                ))
            case "onboard.verify":
                return .onboard(.verify(dir: dir, platform: platform, deep: (arguments["deep"] as? Bool) == true, json: true))
            case "onboard.plan":
                return .onboard(.plan(dir: dir, json: true))
            default:
                throw MCPDispatchError("Unsupported faber_doctor op '\(op)'.")
            }

        case "faber_onboard":
            return try buildOnboardCommand(arguments)

        case "faber_target":
            return try buildTargetCommand(arguments)

        case "faber_app":
            guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
                throw MCPDispatchError("Missing app op.", hint: "Provide 'op': launch, kill, route, or open.")
            }
            guard ["launch", "kill", "route", "open"].contains(op) else {
                throw MCPDispatchError(
                    "Unsupported app op '\(op)'.",
                    code: "UNSUPPORTED_OPERATION",
                    hint: "Valid faber_app ops are: launch, kill, route, open. Use faber_icon(op='build') for icon artifacts."
                )
            }
            return .app(.run(
                op: op,
                target: MCPTransport.nonEmptyString(arguments["target"]),
                manifest: MCPTransport.nonEmptyString(arguments["manifest"]),
                route: MCPTransport.nonEmptyString(arguments["route"]),
                url: MCPTransport.nonEmptyString(arguments["url"]),
                workspace: MCPTransport.nonEmptyString(arguments["workspace"]),
                lens: MCPTransport.nonEmptyString(arguments["lens"]),
                source: "mcp",
                json: true
            ))

        case "faber_inspect":
            guard let target = MCPTransport.nonEmptyString(arguments["target"]) else {
                throw MCPDispatchError("Missing target.", hint: "Provide 'target' id from faber_target(op='list').")
            }
            let mode = MCPTransport.nonEmptyString(arguments["mode"])
            if let mode, mode != "fast", mode != "evidence" {
                throw MCPDispatchError("Argument 'mode' must be 'fast' or 'evidence'.")
            }
            let imageFormat = MCPTransport.nonEmptyString(arguments["imageFormat"])
            if let imageFormat, !["png", "jpeg", "webp"].contains(imageFormat) {
                throw MCPDispatchError("Argument 'imageFormat' must be 'png', 'jpeg', or 'webp'.")
            }
            let roi: [Double]?
            if let rawROI = arguments["roi"] {
                guard let arr = rawROI as? [Any], arr.count == 4 else {
                    throw MCPDispatchError("Argument 'roi' must be [x, y, width, height].")
                }
                let nums = try arr.map { elem -> Double in
                    guard let d = MCPTransport.numberArg(elem), d.isFinite else {
                        throw MCPDispatchError("Argument 'roi' entries must be finite numbers.")
                    }
                    return d
                }
                guard nums[2] > 0, nums[3] > 0 else {
                    throw MCPDispatchError("Argument 'roi' width and height must be positive.")
                }
                roi = nums
            } else {
                roi = nil
            }
            return .inspect(InspectCommand(
                target: target,
                interactive: (arguments["interactive"] as? Bool) == true,
                som: (arguments["som"] as? Bool) == true,
                logs: (arguments["logs"] as? Bool) == true,
                after: MCPTransport.uint64Arg(arguments["after"]),
                depth: MCPTransport.uintArg(arguments["depth"]),
                limit: MCPTransport.intArg(arguments["limit"]) ?? 50,
                json: true,
                mode: mode,
                includeImage: arguments["includeImage"] as? Bool,
                imageFormat: imageFormat,
                scale: MCPTransport.numberArg(arguments["scale"]),
                roi: roi,
                sinceSnapshot: MCPTransport.nonEmptyString(arguments["sinceSnapshot"])
            ))

        case "faber_act":
            guard let target = MCPTransport.nonEmptyString(arguments["target"]),
                  let op = MCPTransport.nonEmptyString(arguments["op"])
            else {
                throw MCPDispatchError("Missing target or op.", hint: "Provide 'target' and 'op' (tap, type, key, swipe, scroll, back, wait) or 'steps'.")
            }
            let mode = MCPTransport.nonEmptyString(arguments["mode"])
            if let mode, mode != "fast", mode != "evidence" {
                throw MCPDispatchError("Argument 'mode' must be 'fast' or 'evidence'.")
            }
            return .act(ActCommand(
                target: target,
                op: op,
                ref: MCPTransport.nonEmptyString(arguments["ref"]),
                element: MCPTransport.nonEmptyString(arguments["element"]),
                norm: MCPTransport.nonEmptyString(arguments["norm"]),
                xy: MCPTransport.nonEmptyString(arguments["xy"]),
                endXY: MCPTransport.nonEmptyString(arguments["end"]),
                delta: MCPTransport.nonEmptyString(arguments["delta"]),
                text: arguments["text"] as? String,
                key: MCPTransport.nonEmptyString(arguments["key"]),
                durationMs: MCPTransport.uintArg(arguments["durationMs"]),
                snapshot: MCPTransport.nonEmptyString(arguments["snapshot"]),
                epoch: MCPTransport.uint64Arg(arguments["epoch"]),
                actionId: MCPTransport.nonEmptyString(arguments["actionId"]),
                expectRoute: MCPTransport.nonEmptyString(arguments["expectRoute"]),
                thenInspect: (arguments["thenInspect"] as? Bool) == true,
                timeoutMs: MCPTransport.uintArg(arguments["timeoutMs"]) ?? 5_000,
                json: true,
                mode: mode
            ))

        case "faber_matrix":
            if let parity = arguments["parity"] {
                guard Set(arguments.keys) == ["parity"] else {
                    throw ParityCommands.InvalidRequest("Use parity without other matrix arguments.")
                }
                return .matrix(MatrixCommand(manifest: nil, scenarios: [], targets: [], json: true,
                                             parity: try ParityCommands.decodeObject(parity)))
            }
            return .matrix(MatrixCommand(
                manifest: MCPTransport.nonEmptyString(arguments["manifest"]),
                scenarios: arguments["scenarios"] as? [String] ?? [],
                targets: arguments["targets"] as? [String] ?? [],
                json: true,
                webObserve: MCPTransport.nonEmptyString(arguments["webObserve"]),
                webRun: MCPTransport.nonEmptyString(arguments["webRun"])
            ))

        case "faber_diff":
            guard let before = MCPTransport.nonEmptyString(arguments["before"]),
                  let after = MCPTransport.nonEmptyString(arguments["after"])
            else {
                throw MCPDispatchError("Missing before and after.", hint: "Provide both 'before' and 'after' PNG paths.")
            }
            return .diff(
                beforePath: before,
                afterPath: after,
                outputSheetPath: MCPTransport.nonEmptyString(arguments["out"]),
                heatmapPath: MCPTransport.nonEmptyString(arguments["heatmap"]),
                threshold: MCPTransport.numberArg(arguments["threshold"]) ?? VisualDiffEngine.defaultThreshold,
                minSSIM: MCPTransport.numberArg(arguments["minSsim"]) ?? VisualDiffEngine.defaultSSIMThreshold,
                ignoreRegions: try MCPTransport.parseIgnoreRegions(arguments["ignore"]),
                json: true
            )

        case "faber_baseline":
            return try buildBaselineCommand(arguments)

        case "faber_audit":
            return try buildAuditCommand(arguments)

        case "faber_hig":
            return try buildHIGCommand(arguments)

        case "faber_pins":
            return try buildPinsCommand(arguments)

        case "faber_icon":
            return try buildIconCommand(arguments)

        case "faber_spec":
            return try buildSpecCommand(arguments)

        case "faber_review_read", "faber_review_run":
            if ReviewCommands.isV2Fields(arguments) {
                return .reviewV2(try ReviewCommands.decodeV2(arguments, tool: name))
            }
            return .review(try ReviewCommands.decode(arguments, tool: name))

        case "faber_design_read":
            return .design(try DesignCommands.buildRequestFromMCP(
                toolName: name,
                expectedGroup: .read,
                arguments: arguments,
                profile: profile
            ))

        case "faber_design_run":
            return .design(try DesignCommands.buildRequestFromMCP(
                toolName: name,
                expectedGroup: .run,
                arguments: arguments,
                profile: profile
            ))

        case "faber_design_source":
            return .design(try DesignCommands.buildRequestFromMCP(
                toolName: name,
                expectedGroup: .source,
                arguments: arguments,
                profile: profile
            ))

        default:
            throw MCPDispatchError(
                "Unknown tool '\(name)'.",
                code: "UNKNOWN_TOOL",
                hint: "Call tools/list to inspect the \(orthogonalToolNames.count) available Faber MCP tools."
            )
        }
    }
}
