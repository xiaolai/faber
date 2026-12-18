import FaberCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

// MARK: - MCP JSON-RPC 2.0 Server (Typed Command Dispatch)

enum MCPServer {
    static let protocolVersion = "2025-03-26"
    static let orthogonalToolNames = MCPToolRegistry.orthogonalToolNames

    typealias ExtractedFrame = MCPTransport.ExtractedFrame

    static func runStdio(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput
    ) {
        MCPTransport.runStdio(input: input, output: output) { payload in
            handleMessageData(payload)
        }
    }

    static func extractNextFrame(from buffer: inout Data) -> ExtractedFrame? {
        MCPTransport.extractNextFrame(from: &buffer)
    }

    static func toolDefinitions() -> [[String: Any]] {
        MCPToolRegistry.toolDefinitions()
    }

    // MARK: - Message Dispatch

    /// Handles a single JSON-RPC 2.0 request/notification payload and returns serialized response JSON,
    /// or `nil` for notifications (requests without an `id`).
    static func handleMessageData(_ data: Data) -> Data? {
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
            let negotiatedVersion = (clientVersion?.isEmpty == false) ? clientVersion! : protocolVersion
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
            return nil

        case "ping":
            return isNotification ? nil : MCPTransport.serializeResult(id: id!, result: [:])

        case "tools/list":
            return isNotification ? nil : MCPTransport.serializeResult(id: id!, result: ["tools": toolDefinitions()])

        case "tools/call":
            guard let toolName = params["name"] as? String, !toolName.isEmpty else {
                return isNotification ? nil : MCPTransport.serializeError(id: id!, code: -32602, message: "Invalid params: missing tool 'name'")
            }
            let toolArgs = params["arguments"] as? [String: Any] ?? [:]
            let result = callTool(name: toolName, arguments: toolArgs)
            return isNotification ? nil : MCPTransport.serializeResult(id: id!, result: result)

        default:
            if isNotification { return nil }
            return MCPTransport.serializeError(id: id!, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Typed Tool Dispatch (Zero Argv Stringification)

    static func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        do {
            let command = try buildCommand(name: name, arguments: arguments)
            return MCPTransport.toolResult(CLIRunner.execute(command, wantsJSON: true))
        } catch let error as MCPDispatchError {
            return MCPTransport.mcpToolError(
                error.message,
                code: error.code,
                hint: error.hint,
                retryable: error.retryable,
                exitCode: error.exitCode
            )
        } catch let error as CLIError {
            return MCPTransport.mcpToolError(
                error.localizedDescription,
                code: error.exitCode == 2 ? "USAGE_ERROR" : (error.exitCode == 3 ? "INFRA_UNAVAILABLE" : "RUNTIME_ERROR"),
                retryable: error.exitCode == 3,
                exitCode: error.exitCode
            )
        } catch {
            return MCPTransport.mcpToolError(error.localizedDescription, code: "USAGE_ERROR", exitCode: 2)
        }
    }

    struct MCPDispatchError: Error {
        let message: String
        let code: String
        let hint: String?
        let retryable: Bool
        let exitCode: Int32

        init(_ message: String, code: String = "USAGE_ERROR", hint: String? = nil, retryable: Bool = false, exitCode: Int32 = 2) {
            self.message = message
            self.code = code
            self.hint = hint
            self.retryable = retryable
            self.exitCode = exitCode
        }
    }

    private static func buildCommand(name: String, arguments: [String: Any]) throws -> CLICommand {
        switch name {
        case "faber_status":
            return .status(json: true)

        case "faber_doctor":
            let platform: FaberPlatform?
            if let raw = MCPTransport.nonEmptyString(arguments["platform"]), raw != "all" {
                guard let parsed = FaberPlatform(rawValue: raw) else {
                    throw MCPDispatchError("Unknown platform '\(raw)'.")
                }
                platform = parsed
            } else {
                platform = nil
            }
            return .doctor(
                platform: platform,
                deep: (arguments["deep"] as? Bool) == true,
                fix: (arguments["fix"] as? Bool) == true,
                json: true
            )

        case "faber_target":
            return try buildTargetCommand(arguments)

        case "faber_app":
            guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
                throw MCPDispatchError("Missing app op.", hint: "Provide 'op': launch, kill, or route.")
            }
            guard ["launch", "kill", "route"].contains(op) else {
                throw MCPDispatchError(
                    "Unsupported app op '\(op)'.",
                    code: "UNSUPPORTED_OPERATION",
                    hint: "Valid faber_app ops are: launch, kill, route. Use faber_icon(op='build') for icon artifacts."
                )
            }
            return .app(.run(
                op: op,
                target: MCPTransport.nonEmptyString(arguments["target"]),
                manifest: MCPTransport.nonEmptyString(arguments["manifest"]),
                route: MCPTransport.nonEmptyString(arguments["route"]),
                url: MCPTransport.nonEmptyString(arguments["url"]),
                json: true
            ))

        case "faber_inspect":
            guard let target = MCPTransport.nonEmptyString(arguments["target"]) else {
                throw MCPDispatchError("Missing target.", hint: "Provide 'target' id from faber_target(op='list').")
            }
            return .inspect(InspectCommand(
                target: target,
                interactive: (arguments["interactive"] as? Bool) == true,
                som: (arguments["som"] as? Bool) == true,
                logs: (arguments["logs"] as? Bool) == true,
                after: MCPTransport.uint64Arg(arguments["after"]),
                depth: MCPTransport.uintArg(arguments["depth"]),
                limit: MCPTransport.intArg(arguments["limit"]) ?? 50,
                json: true
            ))

        case "faber_act":
            guard let target = MCPTransport.nonEmptyString(arguments["target"]),
                  let op = MCPTransport.nonEmptyString(arguments["op"])
            else {
                throw MCPDispatchError("Missing target or op.", hint: "Provide 'target' and 'op' (tap, type, key, swipe, scroll, back, wait).")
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
                json: true
            ))

        case "faber_matrix":
            return .matrix(MatrixCommand(
                manifest: MCPTransport.nonEmptyString(arguments["manifest"]),
                scenarios: arguments["scenarios"] as? [String] ?? [],
                targets: arguments["targets"] as? [String] ?? [],
                json: true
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

        default:
            throw MCPDispatchError(
                "Unknown tool '\(name)'.",
                code: "UNKNOWN_TOOL",
                hint: "Call tools/list to inspect the \(orthogonalToolNames.count) available Faber MCP tools."
            )
        }
    }
}
