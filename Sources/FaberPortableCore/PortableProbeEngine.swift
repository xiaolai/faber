import FaberRust
import FaberSpecEngine
import FaberSpecRegistry
import Foundation

// MARK: - Portable CLI Output & Error Receipt

public struct PortableCLIOutput: Equatable, Sendable {
    public let stdout: String
    public let stderr: String
    public let exitCode: Int32

    public init(stdout: String, stderr: String, exitCode: Int32) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }
}

public struct PortableCLIErrorDetail: Codable, Equatable, Sendable {
    public let code: String
    public let message: String
    public let hint: String?
    public let retryable: Bool

    public init(code: String, message: String, hint: String? = nil, retryable: Bool = false) {
        self.code = code
        self.message = message
        self.hint = hint
        self.retryable = retryable
    }
}

public struct PortableCLIErrorReceipt: Codable, Equatable, Sendable {
    public let ok: Bool
    public let error: PortableCLIErrorDetail
    public let exitCode: Int32

    public init(code: String, message: String, hint: String? = nil, retryable: Bool = false, exitCode: Int32) {
        self.ok = false
        self.error = PortableCLIErrorDetail(code: code, message: message, hint: hint, retryable: retryable)
        self.exitCode = exitCode
    }
}

// MARK: - Portable Offline Read-Only CLI

private enum OfflineCommands {
    static func names(_ group: UInt8) -> [String] {
        (0..<2).map { String(cString: faber_portable_catalog_v1(group, $0)) }
    }
    static let cli = names(8)
    static let tools = names(9)
    static let verbs = names(10)
    static func accepts(_ verb: String, design: Bool) -> Bool {
        faber_portable_dispatch_v1(design, verb == verbs[0], verb == verbs[1]) != 0
    }
}

public enum PortableProbeCLI {
    public static let toolName = "faber"
    public static let version = FaberVersion.current

    public static func encodeJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    public static func run(
        arguments: [String],
        store: PortableGuidelinesStore = PortableGuidelinesStore(),
        environment: HostEnvironment = .currentPortable
    ) -> PortableCLIOutput {
        let wantsJSON = arguments.contains("--json")
        guard let first = arguments.first else {
            return usageError(
                "Missing command. Supported offline commands: 'hig list', 'design describe', 'mcp'.",
                json: wantsJSON
            )
        }

        if first == "-h" || first == "--help" || first == "help" {
            return PortableCLIOutput(stdout: helpText, stderr: "", exitCode: 0)
        }
        if first == "--version" || first == "-v" {
            return PortableCLIOutput(stdout: "\(toolName) \(version) (portable-probe)\n", stderr: "", exitCode: 0)
        }

        let rest = Array(arguments.dropFirst())
        switch first {
        case OfflineCommands.cli[0]:
            return runHIG(rest, store: store, wantsJSON: wantsJSON)
        case OfflineCommands.cli[1]:
            return runDesign(rest, store: store, environment: environment, wantsJSON: wantsJSON)
        default:
            return usageError(
                "Unsupported command '\(first)' in offline portable probe. Supported commands: hig list, design describe, mcp.",
                code: "UNSUPPORTED_OPERATION",
                json: wantsJSON
            )
        }
    }

    private static func runHIG(
        _ args: [String],
        store: PortableGuidelinesStore,
        wantsJSON: Bool
    ) -> PortableCLIOutput {
        guard let verb = args.first else {
            return usageError("Usage: faber hig list [--platform <p>] [--limit <1..500>] [--offset <>=0>] [--compact|--full] [--json]", json: wantsJSON)
        }
        if verb == "-h" || verb == "--help" {
            return PortableCLIOutput(stdout: helpText, stderr: "", exitCode: 0)
        }
        guard OfflineCommands.accepts(verb, design: false) else {
            return usageError(
                "Unsupported hig verb '\(verb)' in offline portable probe. Only 'hig list' is supported.",
                code: "UNSUPPORTED_OPERATION",
                json: wantsJSON
            )
        }

        var platformRaw: String?
        var limit: Int?
        var offset: Int?
        var compact = true
        var json = wantsJSON
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--compact" || arg == "--full" {
                compact = !faber_portable_full_v1(true, !compact, true, arg == "--compact")
                i += 1
                continue
            }
            if arg == "-h" || arg == "--help" {
                return PortableCLIOutput(stdout: helpText, stderr: "", exitCode: 0)
            }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--platform":
                    guard let val = consumeValue(inline: inline, args: args, index: &i) else {
                        return usageError("Option '--platform' requires a value.", json: json)
                    }
                    platformRaw = val
                case "--limit":
                    guard let val = consumeValue(inline: inline, args: args, index: &i) else {
                        return usageError("Option '--limit' requires an integer value in 1...500.", json: json)
                    }
                    guard let parsed = parsePageValue(val, limit: true) else {
                        return usageError("Option '--limit' must be an integer in 1...500 (got '\(val)').", json: json)
                    }
                    limit = parsed
                case "--offset":
                    guard let val = consumeValue(inline: inline, args: args, index: &i) else {
                        return usageError("Option '--offset' requires an integer value >= 0.", json: json)
                    }
                    guard let parsed = parsePageValue(val, limit: false) else {
                        return usageError("Option '--offset' must be an integer >= 0 (got '\(val)').", json: json)
                    }
                    offset = parsed
                default:
                    return usageError("Unknown option '\(flag)' for 'hig list'.", json: json)
                }
            } else {
                return usageError("Unexpected positional argument '\(arg)' for 'hig list'.", json: json)
            }
        }

        do {
            let platform = try platformRaw.map { try PortableGuidelinesStore.parsePlatform($0) }
            if compact {
                let receipt = try store.listCompact(platform: platform, limit: limit, offset: offset)
                if json {
                    return PortableCLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
                }
                return PortableCLIOutput(stdout: "\(receipt.count)/\(receipt.total) rule(s)\n", stderr: "", exitCode: 0)
            } else {
                let receipt = try store.listFull(platform: platform, limit: limit, offset: offset)
                if json {
                    return PortableCLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
                }
                return PortableCLIOutput(stdout: "\(receipt.count)/\(receipt.total) rule(s)\n", stderr: "", exitCode: 0)
            }
        } catch let error as PortableGuidelinesError {
            return usageError(error.localizedDescription, json: json)
        } catch {
            return runtimeError(error.localizedDescription, json: json)
        }
    }

    private static func runDesign(
        _ args: [String],
        store: PortableGuidelinesStore,
        environment: HostEnvironment,
        wantsJSON: Bool
    ) -> PortableCLIOutput {
        guard let verb = args.first else {
            return usageError("Usage: faber design describe [--target <t>] [--product <p>] [--operation <op>] [--json]", json: wantsJSON)
        }
        if verb == "-h" || verb == "--help" {
            return PortableCLIOutput(stdout: helpText, stderr: "", exitCode: 0)
        }
        guard OfflineCommands.accepts(verb, design: true) else {
            return usageError(
                "Unsupported design verb '\(verb)' in offline portable probe. Only 'design describe' is supported.",
                code: "UNSUPPORTED_OPERATION",
                json: wantsJSON
            )
        }

        var target: String?
        var product: String?
        var operation: String?
        var json = wantsJSON
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "-h" || arg == "--help" {
                return PortableCLIOutput(stdout: helpText, stderr: "", exitCode: 0)
            }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--target":
                    guard let val = consumeValue(inline: inline, args: args, index: &i) else {
                        return usageError("Option '--target' requires a value.", json: json)
                    }
                    target = val
                case "--product":
                    guard let val = consumeValue(inline: inline, args: args, index: &i) else {
                        return usageError("Option '--product' requires a value.", json: json)
                    }
                    product = val
                case "--operation":
                    guard let val = consumeValue(inline: inline, args: args, index: &i) else {
                        return usageError("Option '--operation' requires a value.", json: json)
                    }
                    operation = val
                default:
                    return usageError("Unknown option '\(flag)' for 'design describe'.", json: json)
                }
            } else {
                return usageError("Unexpected positional argument '\(arg)' for 'design describe'.", json: json)
            }
        }

        let receipt = HostCapabilityEvaluator.describe(
            environment: environment,
            registry: store.registry,
            target: target,
            product: product,
            operation: operation
        )
        do {
            if json {
                return PortableCLIOutput(stdout: try encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            let summary = receipt.capabilities
                .map { "\($0.operation) [\($0.target)/\($0.product)]: \($0.availability.rawValue)" }
                .joined(separator: "\n")
            return PortableCLIOutput(stdout: summary + "\n", stderr: "", exitCode: 0)
        } catch {
            return runtimeError(error.localizedDescription, json: json)
        }
    }

    private static func splitFlag(_ arg: String) -> (String, String?)? {
        guard arg.hasPrefix("--") else { return nil }
        if let eq = arg.firstIndex(of: "=") {
            return (String(arg[..<eq]), String(arg[arg.index(after: eq)...]))
        }
        return (arg, nil)
    }

    private static func consumeValue(inline: String?, args: [String], index: inout Int) -> String? {
        if let inline {
            index += 1
            return inline
        }
        guard index + 1 < args.count else { return nil }
        let value = args[index + 1]
        index += 2
        return value
    }

    private static func parsePageValue(_ raw: String, limit: Bool) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let digits = trimmed.hasPrefix("-") ? trimmed.dropFirst() : trimmed[...]
        guard !digits.isEmpty, digits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        guard let value = Int(trimmed),
              faber_portable_page_v1(limit, limit ? Int64(value) : 0, limit ? 0 : Int64(value), 0).status == 0
        else { return nil }
        return value
    }

    private static func usageError(_ message: String, code: String = "USAGE_ERROR", json: Bool) -> PortableCLIOutput {
        if json {
            let receipt = PortableCLIErrorReceipt(code: code, message: message, exitCode: 2)
            let encoded = (try? encodeJSON(receipt)) ?? #"{"ok":false,"error":{"code":"USAGE_ERROR","message":"Usage error","retryable":false},"exitCode":2}"#
            return PortableCLIOutput(stdout: encoded + "\n", stderr: "", exitCode: 2)
        }
        return PortableCLIOutput(stdout: "", stderr: "\(toolName): \(message)\n", exitCode: 2)
    }

    private static func runtimeError(_ message: String, json: Bool) -> PortableCLIOutput {
        if json {
            let receipt = PortableCLIErrorReceipt(code: "RUNTIME_ERROR", message: message, exitCode: 1)
            let encoded = (try? encodeJSON(receipt)) ?? #"{"ok":false,"error":{"code":"RUNTIME_ERROR","message":"Runtime error","retryable":false},"exitCode":1}"#
            return PortableCLIOutput(stdout: encoded + "\n", stderr: "", exitCode: 1)
        }
        return PortableCLIOutput(stdout: "", stderr: "\(toolName): \(message)\n", exitCode: 1)
    }

    private static let helpText = """
    faber \(version) (portable-probe) — Offline Read-Only HIG & Host Capability Probe

    USAGE:
      faber hig list [--platform <macos|ios|android|windows|linux|harmony|web>] [--limit <1..500>] [--offset <>=0>] [--compact|--full] [--json]
      faber design describe [--target <target>] [--product <product>] [--operation <op>] [--json]
      faber mcp
    """
}

// MARK: - Portable Minimal Stdio MCP Server

public struct PortableMCPServer: Sendable {
    public static let supportedProtocolVersions = ["2025-06-18", "2025-03-26"]
    public static let defaultProtocolVersion = "2025-06-18"
    public static let exposedToolNames = OfflineCommands.tools

    public struct ExtractedFrame: Equatable, Sendable {
        public let payload: Data
        public let usedContentLength: Bool

        public init(payload: Data, usedContentLength: Bool) {
            self.payload = payload
            self.usedContentLength = usedContentLength
        }
    }

    private final class ProtocolSessionState: @unchecked Sendable {
        private let lock = NSLock()
        private var currentVersion: String

        init(initialVersion: String) {
            self.currentVersion = initialVersion
        }

        var protocolVersion: String {
            lock.lock()
            defer { lock.unlock() }
            return currentVersion
        }

        func setProtocolVersion(_ version: String) {
            lock.lock()
            defer { lock.unlock() }
            currentVersion = version
        }
    }

    public static func supportsStructuredOutput(for protocolVersion: String) -> Bool {
        protocolVersion >= "2025-06-18"
    }

    public let store: PortableGuidelinesStore
    public let environment: HostEnvironment
    private let sessionState: ProtocolSessionState

    public var negotiatedProtocolVersion: String {
        sessionState.protocolVersion
    }

    public init(
        store: PortableGuidelinesStore = PortableGuidelinesStore(),
        environment: HostEnvironment = .currentPortable,
        initialProtocolVersion: String = PortableMCPServer.defaultProtocolVersion
    ) {
        self.store = store
        self.environment = environment
        self.sessionState = ProtocolSessionState(initialVersion: initialProtocolVersion)
    }

    public func runStdio(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput
    ) {
        var buffer = Data()
        while true {
            let chunk: Data
            do {
                if let next = try input.read(upToCount: 65_536), !next.isEmpty {
                    chunk = next
                } else {
                    break
                }
            } catch {
                break
            }
            buffer.append(chunk)
            while let frame = Self.extractNextFrame(from: &buffer) {
                if let response = handleMessageData(frame.payload) {
                    Self.writeFrame(response, framedWithContentLength: frame.usedContentLength, to: output)
                }
            }
        }
        let trailing = Self.trimWhitespace(buffer)
        if !trailing.isEmpty, let response = handleMessageData(trailing) {
            Self.writeFrame(response, framedWithContentLength: false, to: output)
        }
    }

    public func handleMessageData(_ data: Data) -> Data? {
        let parsed: PortableJSONValue
        do {
            parsed = try PortableJSONValue.parse(data)
        } catch {
            return Self.errorResponse(id: .null, code: -32700, message: "Parse error: invalid JSON payload").serialize()
        }

        guard case .object(let request) = parsed else {
            return Self.errorResponse(id: .null, code: -32600, message: "Invalid Request: expected JSON object").serialize()
        }

        let id = request["id"]
        let isNotification = (id == nil)

        guard let method = request["method"]?.stringValue else {
            if isNotification { return nil }
            return Self.errorResponse(id: id ?? .null, code: -32600, message: "Invalid Request: missing 'method'").serialize()
        }

        let params = request["params"]?.objectValue ?? [:]

        switch method {
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue
            let negotiated = (requested != nil && Self.supportedProtocolVersions.contains(requested!))
                ? requested!
                : Self.defaultProtocolVersion
            sessionState.setProtocolVersion(negotiated)
            let result: PortableJSONValue = .object([
                "protocolVersion": .string(negotiated),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(false)]),
                ]),
                "serverInfo": .object([
                    "name": .string(PortableProbeCLI.toolName),
                    "version": .string(PortableProbeCLI.version),
                ]),
            ])
            return isNotification ? nil : Self.resultResponse(id: id!, result: result).serialize()

        case "notifications/initialized", "initialized":
            return nil

        case "ping":
            return isNotification ? nil : Self.resultResponse(id: id!, result: .object([:])).serialize()

        case "tools/list":
            let result: PortableJSONValue = .object([
                "tools": .array(Self.toolDefinitions(protocolVersion: sessionState.protocolVersion)),
            ])
            return isNotification ? nil : Self.resultResponse(id: id!, result: result).serialize()

        case "tools/call":
            guard let toolName = params["name"]?.stringValue, !toolName.isEmpty else {
                return isNotification ? nil : Self.errorResponse(id: id!, code: -32602, message: "Invalid params: missing tool 'name'").serialize()
            }
            let rawArgs = params["arguments"]
            let arguments: [String: PortableJSONValue]
            if let rawArgs {
                guard case .object(let dict) = rawArgs else {
                    return isNotification ? nil : Self.errorResponse(id: id!, code: -32602, message: "Invalid params: 'arguments' must be an object").serialize()
                }
                arguments = dict
            } else {
                arguments = [:]
            }
            let result = callTool(name: toolName, arguments: arguments)
            return isNotification ? nil : Self.resultResponse(id: id!, result: result).serialize()

        default:
            if isNotification { return nil }
            return Self.errorResponse(id: id!, code: -32601, message: "Method not found: \(method)").serialize()
        }
    }

    public func callTool(name: String, arguments: [String: PortableJSONValue]) -> PortableJSONValue {
        switch name {
        case Self.exposedToolNames[0]:
            return handleHIGTool(arguments)
        case Self.exposedToolNames[1]:
            return handleDesignReadTool(arguments)
        default:
            return toolError(
                "Unknown tool '\(name)'.",
                code: "UNKNOWN_TOOL",
                hint: "Call tools/list to inspect the \(Self.exposedToolNames.count) available offline portable tools.",
                exitCode: 2
            )
        }
    }

    private static func keys(_ group: UInt8) -> Set<String> {
        var result: Set<String> = []
        var index = 0
        while let key = faber_portable_catalog_v1(group, index) {
            result.insert(String(cString: key))
            index += 1
        }
        return result
    }

    private func handleHIGTool(_ arguments: [String: PortableJSONValue]) -> PortableJSONValue {
        let allowedKeys = Self.keys(6)
        let unknown = Set(arguments.keys).subtracting(allowedKeys)
        if !unknown.isEmpty {
            return toolError("Unknown argument(s) for faber_hig: \(unknown.sorted().joined(separator: ", ")).", exitCode: 2)
        }

        guard let op = arguments["op"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !op.isEmpty else {
            return toolError("Missing hig op. Provide 'op': 'list'.", exitCode: 2)
        }
        guard OfflineCommands.accepts(op, design: false) else {
            return toolError(
                "Unsupported faber_hig op '\(op)' in offline portable probe. Only 'list' is supported.",
                code: "UNSUPPORTED_OPERATION",
                exitCode: 2
            )
        }

        var platform: PlatformID?
        if let rawPlatform = arguments["platform"] {
            guard let platformStr = rawPlatform.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !platformStr.isEmpty else {
                return toolError("Argument 'platform' must be a non-empty string.", exitCode: 2)
            }
            do {
                platform = try PortableGuidelinesStore.parsePlatform(platformStr)
            } catch {
                return toolError(error.localizedDescription, exitCode: 2)
            }
        }

        let limit: Int?
        if let rawLimit = arguments["limit"] {
            guard let parsed = rawLimit.intValue else {
                return toolError("Argument 'limit' must be an integer in 1...500 (booleans, floats, and strings are rejected).", exitCode: 2)
            }
            limit = parsed
        } else {
            limit = nil
        }

        let offset: Int?
        if let rawOffset = arguments["offset"] {
            guard let parsed = rawOffset.intValue else {
                return toolError("Argument 'offset' must be an integer >= 0 (booleans, floats, and strings are rejected).", exitCode: 2)
            }
            offset = parsed
        } else {
            offset = nil
        }

        var full = false
        if let rawFull = arguments["full"] {
            guard let b = rawFull.boolValue else {
                return toolError("Argument 'full' must be a boolean.", exitCode: 2)
            }
            full = b
        }
        if let rawCompact = arguments["compact"] {
            guard let b = rawCompact.boolValue else {
                return toolError("Argument 'compact' must be a boolean.", exitCode: 2)
            }
            full = faber_portable_full_v1(false, full, true, b)
        }

        do {
            let text: String
            if full {
                let receipt = try store.listFull(platform: platform, limit: limit, offset: offset)
                text = try PortableProbeCLI.encodeJSON(receipt)
            } else {
                let receipt = try store.listCompact(platform: platform, limit: limit, offset: offset)
                text = try PortableProbeCLI.encodeJSON(receipt)
            }
            var payload: [String: PortableJSONValue] = [
                "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
                "isError": .bool(false),
            ]
            if Self.supportsStructuredOutput(for: sessionState.protocolVersion) {
                payload["structuredContent"] = try PortableJSONValue.parse(Data(text.utf8))
            }
            return .object(payload)
        } catch let error as PortableGuidelinesError {
            return toolError(error.localizedDescription, exitCode: 2)
        } catch {
            return toolError(error.localizedDescription, code: "RUNTIME_ERROR", exitCode: 1)
        }
    }

    private func handleDesignReadTool(_ arguments: [String: PortableJSONValue]) -> PortableJSONValue {
        let allowedKeys = Self.keys(7)
        let unknown = Set(arguments.keys).subtracting(allowedKeys)
        if !unknown.isEmpty {
            return toolError("Unknown argument(s) for faber_design_read: \(unknown.sorted().joined(separator: ", ")).", exitCode: 2)
        }

        guard let op = arguments["op"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !op.isEmpty else {
            return toolError("Missing design read op. Provide 'op': 'describe'.", exitCode: 2)
        }
        guard OfflineCommands.accepts(op, design: true) else {
            return toolError(
                "Unsupported faber_design_read op '\(op)' in offline portable probe. Only 'describe' is supported.",
                code: "UNSUPPORTED_OPERATION",
                exitCode: 2
            )
        }

        func optionalString(_ key: String) -> Result<String?, PortableJSONError> {
            guard let raw = arguments[key] else { return .success(nil) }
            guard let s = raw.stringValue else {
                return .failure(.invalidJSON("Argument '\(key)' must be a string."))
            }
            return .success(s)
        }

        let target: String?
        let product: String?
        let operation: String?
        switch optionalString("target") {
        case .success(let v): target = v
        case .failure(let e): return toolError(e.localizedDescription, exitCode: 2)
        }
        switch optionalString("product") {
        case .success(let v): product = v
        case .failure(let e): return toolError(e.localizedDescription, exitCode: 2)
        }
        switch optionalString("operation") {
        case .success(let v): operation = v
        case .failure(let e): return toolError(e.localizedDescription, exitCode: 2)
        }

        let receipt = HostCapabilityEvaluator.describe(
            environment: environment,
            registry: store.registry,
            target: target,
            product: product,
            operation: operation
        )
        do {
            let text = try PortableProbeCLI.encodeJSON(receipt)
            var payload: [String: PortableJSONValue] = [
                "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
                "isError": .bool(false),
            ]
            if Self.supportsStructuredOutput(for: sessionState.protocolVersion) {
                payload["structuredContent"] = try PortableJSONValue.parse(Data(text.utf8))
            }
            return .object(payload)
        } catch {
            return toolError(error.localizedDescription, code: "RUNTIME_ERROR", exitCode: 1)
        }
    }

    private func toolError(
        _ message: String,
        code: String = "USAGE_ERROR",
        hint: String? = nil,
        retryable: Bool = false,
        exitCode: Int32 = 2
    ) -> PortableJSONValue {
        let receipt = PortableCLIErrorReceipt(
            code: code,
            message: message,
            hint: hint,
            retryable: retryable,
            exitCode: exitCode
        )
        let text = (try? PortableProbeCLI.encodeJSON(receipt))
            ?? #"{"ok":false,"error":{"code":"RUNTIME_ERROR","message":"Encoding failed","retryable":false},"exitCode":1}"#
        var payload: [String: PortableJSONValue] = [
            "content": .array([.object(["type": .string("text"), "text": .string(text)])]),
            "isError": .bool(true),
        ]
        if Self.supportsStructuredOutput(for: sessionState.protocolVersion),
           let structured = try? PortableJSONValue.parse(Data(text.utf8)) {
            payload["structuredContent"] = structured
        }
        return .object(payload)
    }

    private static var errorOutputBranchSchema: PortableJSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "ok": .object(["type": .string("boolean"), "const": .bool(false)]),
                "error": .object([
                    "type": .string("object"),
                    "properties": .object([
                        "code": .object(["type": .string("string")]),
                        "message": .object(["type": .string("string")]),
                        "hint": .object(["type": .string("string")]),
                        "retryable": .object(["type": .string("boolean")]),
                    ]),
                    "required": .array([.string("code"), .string("message"), .string("retryable")]),
                    "additionalProperties": .bool(false),
                ]),
                "exitCode": .object(["type": .string("integer")]),
            ]),
            "required": .array([.string("ok"), .string("error"), .string("exitCode")]),
            "additionalProperties": .bool(false),
        ])
    }

    public static func toolDefinitions(protocolVersion: String = defaultProtocolVersion) -> [PortableJSONValue] {
        let includeOutputSchema = supportsStructuredOutput(for: protocolVersion)
        let platforms: [PortableJSONValue] = ["macos", "ios", "android", "windows", "linux", "harmony", "harmonyos", "web"].map { .string($0) }

        var higTool: [String: PortableJSONValue] = [
            "name": .string(Self.exposedToolNames[0]),
            "description": .string("List verified offline HIG guidelines in-process without a host daemon."),
            "inputSchema": .object([
                "type": .string("object"),
                "additionalProperties": .bool(false),
                "required": .array([.string("op")]),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([.string(OfflineCommands.verbs[0])]),
                        "description": .string("Offline portable HIG operation ('list' only)."),
                    ]),
                    "platform": .object([
                        "type": .string("string"),
                        "enum": .array(platforms),
                        "description": .string("Optional platform filter."),
                    ]),
                    "limit": .object([
                        "type": .string("integer"),
                        "minimum": .int(1),
                        "maximum": .int(500),
                        "default": .int(50),
                        "description": .string("Maximum rules returned (1...500)."),
                    ]),
                    "offset": .object([
                        "type": .string("integer"),
                        "minimum": .int(0),
                        "default": .int(0),
                        "description": .string("Zero-based pagination offset (>= 0)."),
                    ]),
                    "compact": .object([
                        "type": .string("boolean"),
                        "default": .bool(true),
                        "description": .string("Return compact rule summaries."),
                    ]),
                    "full": .object([
                        "type": .string("boolean"),
                        "default": .bool(false),
                        "description": .string("Return full guideline records."),
                    ]),
                ]),
            ]),
            "annotations": .object([
                "readOnlyHint": .bool(true),
                "idempotentHint": .bool(true),
                "destructiveHint": .bool(false),
                "openWorldHint": .bool(false),
            ]),
        ]

        if includeOutputSchema {
            higTool["outputSchema"] = .object([
                "type": .string("object"),
                "required": .array([.string("ok")]),
                "oneOf": .array([
                    .object([
                        "type": .string("object"),
                        "properties": .object([
                            "ok": .object(["type": .string("boolean"), "const": .bool(true)]),
                            "mode": .object(["type": .string("string")]),
                            "total": .object(["type": .string("integer")]),
                            "count": .object(["type": .string("integer")]),
                            "offset": .object(["type": .string("integer")]),
                            "limit": .object(["type": .string("integer")]),
                            "truncated": .object(["type": .string("boolean")]),
                            "compact": .object(["type": .string("boolean")]),
                            "rules": .object(["type": .string("array")]),
                        ]),
                        "required": .array([
                            .string("ok"), .string("mode"), .string("total"), .string("count"),
                            .string("offset"), .string("limit"), .string("truncated"), .string("compact"), .string("rules"),
                        ]),
                        "additionalProperties": .bool(true),
                    ]),
                    errorOutputBranchSchema,
                ]),
            ])
        }

        var designReadTool: [String: PortableJSONValue] = [
            "name": .string(Self.exposedToolNames[1]),
            "description": .string("Describe controller, executor, and target capabilities offline without launching host services."),
            "inputSchema": .object([
                "type": .string("object"),
                "additionalProperties": .bool(false),
                "required": .array([.string("op")]),
                "properties": .object([
                    "op": .object([
                        "type": .string("string"),
                        "enum": .array([.string(OfflineCommands.verbs[1])]),
                        "description": .string("Offline read-only design operation ('describe' only)."),
                    ]),
                    "target": .object([
                        "type": .string("string"),
                        "description": .string("Optional target identifier to evaluate."),
                    ]),
                    "product": .object([
                        "type": .string("string"),
                        "description": .string("Optional product identifier (e.g. safari, chrome, firefox, macos-native)."),
                    ]),
                    "operation": .object([
                        "type": .string("string"),
                        "description": .string("Optional operation name to evaluate."),
                    ]),
                ]),
            ]),
            "annotations": .object([
                "readOnlyHint": .bool(true),
                "idempotentHint": .bool(true),
                "destructiveHint": .bool(false),
                "openWorldHint": .bool(false),
            ]),
        ]

        if includeOutputSchema {
            designReadTool["outputSchema"] = .object([
                "type": .string("object"),
                "required": .array([.string("ok")]),
                "oneOf": .array([
                    .object([
                        "type": .string("object"),
                        "properties": .object([
                            "ok": .object(["type": .string("boolean"), "const": .bool(true)]),
                            "mode": .object(["type": .string("string")]),
                            "controllerOS": .object(["type": .string("string")]),
                            "controllerArch": .object(["type": .string("string")]),
                            "executorOS": .object(["type": .string("string")]),
                            "isolation": .object(["type": .string("string")]),
                            "guidelinesRelease": .object(["type": .string("string")]),
                            "guidelinesSHA256": .object(["type": .string("string")]),
                            "supportedOperations": .object(["type": .string("array")]),
                            "capabilities": .object(["type": .string("array")]),
                            "observed": .object(["type": .string("array")]),
                        ]),
                        "required": .array([
                            .string("ok"), .string("mode"), .string("controllerOS"), .string("controllerArch"),
                            .string("executorOS"), .string("isolation"), .string("guidelinesRelease"),
                            .string("guidelinesSHA256"), .string("supportedOperations"), .string("capabilities"), .string("observed"),
                        ]),
                        "additionalProperties": .bool(true),
                    ]),
                    errorOutputBranchSchema,
                ]),
            ])
        }

        return [.object(higTool), .object(designReadTool)]
    }

    private static func resultResponse(id: PortableJSONValue, result: PortableJSONValue) -> PortableJSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result,
        ])
    }

    private static func errorResponse(id: PortableJSONValue, code: Int, message: String) -> PortableJSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(Int64(code)),
                "message": .string(message),
            ]),
        ])
    }

    public static func extractNextFrame(from buffer: inout Data) -> ExtractedFrame? {
        while let first = buffer.first, first == 0x0A || first == 0x0D || first == 0x20 || first == 0x09 {
            buffer.removeFirst()
        }
        guard !buffer.isEmpty else { return nil }

        if let prefix = String(data: buffer.prefix(15), encoding: .utf8),
           prefix.lowercased().hasPrefix("content-length:")
        {
            let separatorCRLF = Data("\r\n\r\n".utf8)
            let separatorLF = Data("\n\n".utf8)
            let sepRange = buffer.range(of: separatorCRLF) ?? buffer.range(of: separatorLF)
            guard let headerEnd = sepRange else { return nil }
            let headerData = buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound)
            guard let headerStr = String(data: headerData, encoding: .utf8) else {
                buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)
                return nil
            }
            var contentLength: Int?
            for line in headerStr.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                    contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces))
                }
            }
            let bodyStart = headerEnd.upperBound
            let length = contentLength ?? -1
            switch faber_portable_frame_v1(Int64(length), buffer.endIndex - bodyStart) {
            case 2: break
            case 1: return nil
            default:
                buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)
                return nil
            }
            let bodyEnd = bodyStart + length
            let payload = buffer.subdata(in: bodyStart..<bodyEnd)
            buffer.removeSubrange(buffer.startIndex..<bodyEnd)
            return ExtractedFrame(payload: payload, usedContentLength: true)
        }

        guard let nlIndex = buffer.firstIndex(of: 0x0A) else { return nil }
        let lineData = buffer.subdata(in: buffer.startIndex..<nlIndex)
        buffer.removeSubrange(buffer.startIndex...nlIndex)
        let cleaned = trimWhitespace(lineData)
        if cleaned.isEmpty {
            return extractNextFrame(from: &buffer)
        }
        return ExtractedFrame(payload: cleaned, usedContentLength: false)
    }

    public static func writeFrame(_ data: Data, framedWithContentLength: Bool, to output: FileHandle) {
        if framedWithContentLength {
            let header = Data("Content-Length: \(data.count)\r\n\r\n".utf8)
            try? output.write(contentsOf: header)
            try? output.write(contentsOf: data)
        } else {
            try? output.write(contentsOf: data)
            try? output.write(contentsOf: Data([0x0A]))
        }
    }

    public static func trimWhitespace(_ data: Data) -> Data {
        guard let str = String(data: data, encoding: .utf8) else { return data }
        return Data(str.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }
}
