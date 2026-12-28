import FaberRust
import Darwin
import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation

// MARK: - MCP JSON-RPC 2.0 Stdio Transport & Framing

enum MCPTargetLanes {
    private enum PendingItem {
        case lane(key: String, work: @Sendable () -> Void)
        case barrier(work: @Sendable () -> Void)
    }

    private static let lock = NSLock()
    private static let globalBarrierQueue = DispatchQueue(label: "review.faber.mcp.global-barrier", qos: .userInitiated)
    private nonisolated(unsafe) static var lanes: [String: (queue: DispatchQueue, lock: NSLock, users: Int)] = [:]
    private nonisolated(unsafe) static var pending: [PendingItem] = []
    private nonisolated(unsafe) static var activeLaneCount = 0
    private nonisolated(unsafe) static var activeBarrier = false

    private static func isBarrierKey(_ key: String) -> Bool {
        key == "global:mutating" || key == "target:__default__"
    }

    /// Serializes synchronous calls targeting the same lane key while allowing unrelated targets to run concurrently.
    static func withLane<T>(_ key: String?, _ body: () -> T) -> T {
        guard let key else { return body() }
        let laneLock: NSLock = lock.withLock {
            var entry = lanes[key] ?? (
                queue: DispatchQueue(label: "review.faber.mcp.lane.\(key)", qos: .userInitiated),
                lock: NSLock(),
                users: 0
            )
            entry.users += 1
            lanes[key] = entry
            return entry.lock
        }
        defer {
            lock.withLock {
                lanes[key]?.users -= 1
                if lanes[key]?.users == 0 { lanes[key] = nil }
            }
        }
        return laneLock.withLock(body)
    }

    /// Dispatches work strictly FIFO within `key` (preserving read-after-write ordering for bursts on one target/store)
    /// while executing distinct target lanes concurrently on `concurrentQueue`.
    /// When `key == "global:mutating"` or `"target:__default__"`, acts as a full FIFO barrier:
    /// waits for in-flight lanes to drain, blocks newly arriving per-target calls until the barrier finishes,
    /// and serializes multiple barriers cleanly.
    static func enqueue(lane key: String?, on concurrentQueue: DispatchQueue, _ work: @escaping @Sendable () -> Void) {
        guard let key else {
            concurrentQueue.async(execute: work)
            return
        }
        lock.withLock {
            if isBarrierKey(key) {
                pending.append(.barrier(work: work))
            } else {
                pending.append(.lane(key: key, work: work))
            }
            drainLocked()
        }
    }

    /// Must be called with `lock` held.
    private static func drainLocked() {
        while let next = pending.first {
            switch next {
            case .barrier(let work):
                guard !activeBarrier, activeLaneCount == 0 else { return }
                pending.removeFirst()
                activeBarrier = true
                globalBarrierQueue.async {
                    defer {
                        lock.withLock {
                            activeBarrier = false
                            drainLocked()
                        }
                    }
                    work()
                }
                return
            case .lane(let key, let work):
                guard !activeBarrier else { return }
                pending.removeFirst()
                var entry = lanes[key] ?? (
                    queue: DispatchQueue(label: "review.faber.mcp.lane.\(key)", qos: .userInitiated),
                    lock: NSLock(),
                    users: 0
                )
                entry.users += 1
                lanes[key] = entry
                let laneQueue = entry.queue
                activeLaneCount += 1
                laneQueue.async {
                    defer {
                        lock.withLock {
                            activeLaneCount -= 1
                            lanes[key]?.users -= 1
                            if lanes[key]?.users == 0 { lanes[key] = nil }
                            drainLocked()
                        }
                    }
                    work()
                }
            }
        }
    }

    /// Computes a per-target/per-store lock lane key from an MCP `tools/call` JSON-RPC frame, or `nil`
    /// only for explicitly stateless / read-only tools that can execute completely in parallel.
    static func laneKey(forToolCall data: Data) -> String? {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              let request = rawObject as? [String: Any],
              request["method"] as? String == "tools/call",
              let params = request["params"] as? [String: Any],
              let name = params["name"] as? String
        else {
            return nil
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        func canonicalTarget(_ raw: String) -> String {
            if let cached = MCPSessionCache.shared.get(targetOrSession: raw) {
                return "target:\(cached.targetId)"
            }
            return "target:\(raw)"
        }
        switch name {
        case "faber_status", "faber_doctor", "faber_hig", "faber_spec", "faber_diff", "faber_design_read", "faber_review_read":
            return nil
        case "faber_audit":
            if (args["live"] as? Bool) == true,
               let target = (args["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
                return canonicalTarget(target)
            }
            return nil
        case "faber_act", "faber_inspect", "faber_target", "faber_app":
            if let target = (args["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
                return canonicalTarget(target)
            }
            if let id = (args["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                return canonicalTarget(id)
            }
            if let session = (args["session"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !session.isEmpty {
                return canonicalTarget(session)
            }
            return "target:__default__"
        case "faber_pins":
            let project = (args["project"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return "pins:\(project?.isEmpty == false ? project! : "default")"
        case "faber_baseline":
            let dir = (args["dir"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return "baseline:\(dir?.isEmpty == false ? dir! : "default")"
        case "faber_icon":
            if let op = args["op"] as? String, ["init", "edit", "build", "import-foreground", "sample-background"].contains(op),
               let path = (args["input"] ?? args["dir"] ?? args["out"]) as? String, !path.isEmpty {
                return "icon:\(path)"
            }
            return nil
        case "faber_matrix", "faber_design_run", "faber_design_source", "faber_review_run":
            return "global:mutating"
        default:
            return "global:mutating"
        }
    }
}

enum MCPTransport {
    private static let toolQueue = DispatchQueue(label: "review.faber.mcp.tools", qos: .userInitiated, attributes: .concurrent)
    private static let controlQueue = DispatchQueue(label: "review.faber.mcp.control", qos: .userInitiated, attributes: .concurrent)

    struct ExtractedFrame: Sendable {
        let payload: Data
        let usedContentLength: Bool
    }

    /// Runs the JSON-RPC 2.0 stdio loop until EOF on stdin.
    /// Fast protocol methods (`initialize`, `ping`, `tools/list`) respond immediately on the reader loop.
    /// `tools/call` executes concurrently across distinct targets while preserving strict FIFO order
    /// within each target/store lane (`MCPTargetLanes`), mirroring `DaemonRouter.lanes`.
    static func runStdio(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput,
        handler: @escaping @Sendable (Data) -> Data?
    ) {
        var buffer = Data()
        var framingAborted = false
        let writeLock = NSLock()
        let group = DispatchGroup()

        let send: @Sendable (Data, Bool) -> Void = { data, contentLength in
            writeLock.lock()
            writeFrame(data, framedWithContentLength: contentLength, to: output)
            writeLock.unlock()
        }

        func dispatchFrame(_ frame: ExtractedFrame) {
            if isToolCallFrame(frame.payload) {
                group.enter()
                let isControl = isFastControlToolCallFrame(frame.payload)
                let targetQueue = isControl ? controlQueue : toolQueue
                let lane = isControl ? nil : MCPTargetLanes.laneKey(forToolCall: frame.payload)
                MCPTargetLanes.enqueue(lane: lane, on: targetQueue) {
                    defer { group.leave() }
                    if let responseData = handler(frame.payload) {
                        send(responseData, frame.usedContentLength)
                    }
                }
            } else {
                if let responseData = handler(frame.payload) {
                    send(responseData, frame.usedContentLength)
                }
            }
        }

        // FileHandle.read(upToCount:) can wait for the entire buffer or EOF
        // on a pipe. A persistent client waits for initialize before sending more.
        var bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = bytes.withUnsafeMutableBytes { raw in
                Darwin.read(input.fileDescriptor, raw.baseAddress, raw.count)
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            if framingAborted { continue }
            buffer.append(contentsOf: bytes.prefix(count))

            while !framingAborted, let frame = extractNextFrame(from: &buffer, framingAborted: &framingAborted) {
                dispatchFrame(frame)
            }
            if framingAborted {
                buffer.removeAll()
            }
        }

        // Flush any trailing unterminated newline-delimited JSON message at EOF only if framing stayed intact.
        if !framingAborted {
            let trimmed = trimWhitespace(buffer)
            if !trimmed.isEmpty {
                dispatchFrame(ExtractedFrame(payload: trimmed, usedContentLength: false))
            }
        }

        group.wait()
    }

    static func isToolCallFrame(_ data: Data) -> Bool {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              let request = rawObject as? [String: Any],
              let method = request["method"] as? String
        else {
            return false
        }
        return method == "tools/call"
    }

    /// Identifies short control-plane tool calls that must never block behind slow mutating/build calls.
    static func isFastControlToolCallFrame(_ data: Data) -> Bool {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              let request = rawObject as? [String: Any],
              request["method"] as? String == "tools/call",
              let params = request["params"] as? [String: Any],
              let name = params["name"] as? String
        else {
            return false
        }
        if name == "faber_design_read" || name == "faber_review_read" || name == "faber_status" {
            return true
        }
        if name == "faber_review_run",
           let args = params["arguments"] as? [String: Any],
           let op = args["op"] as? String,
           ["renew", "release", "stop", "unfollow"].contains(op) {
            return true
        }
        if name == "faber_design_run",
           let args = params["arguments"] as? [String: Any],
           let op = args["op"] as? String,
           op == "cancel"
        {
            return true
        }
        return false
    }

    static let maxContentLength = 16 * 1024 * 1024

    static func extractNextFrame(from buffer: inout Data) -> ExtractedFrame? {
        var framingAborted = false
        return extractNextFrame(from: &buffer, framingAborted: &framingAborted)
    }

    static func extractNextFrame(from buffer: inout Data, framingAborted: inout Bool) -> ExtractedFrame? {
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
            guard let headerEnd = sepRange else {
                return nil
            }
            let headerData = buffer.subdata(in: buffer.startIndex..<headerEnd.lowerBound)
            guard let headerStr = String(data: headerData, encoding: .utf8) else {
                buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)
                framingAborted = true
                return nil
            }
            var contentLength: Int?
            for line in headerStr.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                    let raw = parts[1].trimmingCharacters(in: .whitespaces)
                    guard !raw.isEmpty,
                          raw.allSatisfy({ $0 >= "0" && $0 <= "9" }),
                          let parsed = Int(raw),
                          parsed >= 0,
                          parsed <= maxContentLength
                    else {
                        contentLength = nil
                        break
                    }
                    if let existing = contentLength, existing != parsed {
                        contentLength = nil
                        break
                    }
                    contentLength = parsed
                }
            }
            guard let length = contentLength else {
                buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)
                framingAborted = true
                return nil
            }
            let bodyStart = headerEnd.upperBound
            let headerBytes = bodyStart - buffer.startIndex
            let available = buffer.count - headerBytes
            guard length <= available else {
                return nil
            }
            let bodyEnd = bodyStart + length
            let payload = buffer.subdata(in: bodyStart..<bodyEnd)
            buffer.removeSubrange(buffer.startIndex..<bodyEnd)
            return ExtractedFrame(payload: payload, usedContentLength: true)
        }

        guard let nlIndex = buffer.firstIndex(of: 0x0A) else {
            return nil
        }
        let lineData = buffer.subdata(in: buffer.startIndex..<nlIndex)
        buffer.removeSubrange(buffer.startIndex...nlIndex)
        let cleaned = trimWhitespace(lineData)
        if cleaned.isEmpty {
            return extractNextFrame(from: &buffer, framingAborted: &framingAborted)
        }
        return ExtractedFrame(payload: cleaned, usedContentLength: false)
    }

    static func writeFrame(_ data: Data, framedWithContentLength: Bool, to output: FileHandle) {
        if framedWithContentLength {
            let header = Data("Content-Length: \(data.count)\r\n\r\n".utf8)
            try? output.write(contentsOf: header)
            try? output.write(contentsOf: data)
        } else {
            try? output.write(contentsOf: data)
            try? output.write(contentsOf: Data([0x0A]))
        }
    }

    static func trimWhitespace(_ data: Data) -> Data {
        guard let str = String(data: data, encoding: .utf8) else { return data }
        return Data(str.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }

    // MARK: - Result & Error Envelopes

    /// Executes a typed `CLICommand` with a structured Swift-concurrency timeout.
    static func executeBoundedAsync(_ command: CLICommand, timeoutMs: Int, toolName: String) async -> [String: Any] {
        let output: CLIOutput? = await withTaskGroup(of: CLIOutput?.self) { group in
            group.addTask {
                CLIRunner.execute(command, wantsJSON: true)
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(timeoutMs))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let output else {
            return mcpToolError(
                "\(toolName) timed out after \(timeoutMs)ms.",
                code: "TIMEOUT",
                hint: "Narrow the audit scope with a specific path/file, enable changedOnly: true, or increase timeoutMs.",
                retryable: true,
                exitCode: 3
            )
        }
        return toolResult(output)
    }

    static func toolResult(
        _ output: CLIOutput,
        includeStructuredContent: Bool = false
    ) -> [String: Any] {
        let text = !output.stdout.isEmpty
            ? output.stdout.trimmingCharacters(in: .newlines)
            : output.stderr.trimmingCharacters(in: .newlines)
        let parsedObject: [String: Any]? = text.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }

        // A legacy process exit may describe a successful inventory read
        // even when the receipt explicitly reports an unavailable operation.
        let labels = ["status", "verdict", "overallVerdict"].compactMap { parsedObject?[$0] as? String }
        let failed = faber_cmd_mcp_error_v1(
            output.exitCode != 0, parsedObject?["ok"] as? Bool == false,
            labels.contains { $0.utf8.contains(0) || faber_cmd_rejected_v1($0) },
            (parsedObject?["exitCode"] as? Int ?? 0) != 0
        )
        if failed {
            if let parsedObject {
                var result: [String: Any] = [
                    "content": [["type": "text", "text": text]],
                    "isError": true,
                ]
                if includeStructuredContent {
                    result["structuredContent"] = parsedObject
                }
                return result
            }
            return mcpToolError(
                text.isEmpty ? "Command exited with status \(output.exitCode)." : text,
                code: output.exitCode == 2 ? "USAGE_ERROR" : (output.exitCode == 3 ? "INFRA_UNAVAILABLE" : "RUNTIME_ERROR"),
                retryable: output.exitCode == 3,
                exitCode: output.exitCode,
                includeStructuredContent: includeStructuredContent
            )
        }
        var result: [String: Any] = [
            "content": [["type": "text", "text": text]],
            "isError": false,
        ]
        if includeStructuredContent, let parsedObject {
            result["structuredContent"] = parsedObject
        }
        return result
    }

    static func mcpDesignToolError(
        op: DesignOp,
        code: DesignFailureCode,
        message: String,
        hint: String? = nil,
        includeStructuredContent: Bool = false
    ) -> [String: Any] {
        let receipt = DesignReceipt(
            version: DesignContract.version,
            op: op,
            status: "error",
            verified: false,
            exitCode: code.exitCode,
            code: code,
            retry: code.retryPolicy,
            message: message,
            hint: hint
        )
        let text = (try? CLIRunner.encodeJSON(receipt))
            ?? #"{"version":1,"op":"describe","status":"error","verified":false,"exitCode":2,"code":"INVALID_INPUT","retry":"never"}"#
        var result: [String: Any] = [
            "content": [["type": "text", "text": text]],
            "isError": true,
        ]
        if includeStructuredContent,
           let data = text.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            result["structuredContent"] = parsed
        }
        return result
    }

    static func mcpToolError(
        _ message: String,
        code: String = "USAGE_ERROR",
        hint: String? = nil,
        retryable: Bool = false,
        exitCode: Int32 = 2,
        includeStructuredContent: Bool = false
    ) -> [String: Any] {
        let receipt = CLIErrorReceipt.make(
            message: message,
            exitCode: exitCode,
            code: code,
            hint: hint,
            retryable: retryable
        )
        let text = (try? CLIRunner.encodeJSON(receipt))
            ?? #"{"ok":false,"error":{"code":"RUNTIME_ERROR","message":"Encoding failed","hint":"Retry","retryable":false},"exitCode":1}"#
        var result: [String: Any] = [
            "content": [["type": "text", "text": text]],
            "isError": true,
        ]
        if includeStructuredContent,
           let data = text.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            result["structuredContent"] = parsed
        }
        return result
    }

    static func serializeResult(id: Any, result: [String: Any]) -> Data? {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result,
        ]
        return try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
    }

    static func serializeError(id: Any, code: Int, message: String) -> Data? {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message,
            ],
        ]
        return try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
    }

    // MARK: - Typed Argument Extractors

    static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func isFloatingPoint(_ number: NSNumber) -> Bool {
        let objCType = String(cString: number.objCType)
        return objCType == "d" || objCType == "f"
    }

    private static func isUnsignedInteger(_ number: NSNumber) -> Bool {
        let objCType = String(cString: number.objCType)
        return objCType == "Q" || objCType == "L" || objCType == "I" || objCType == "S" || objCType == "C"
    }

    static func numberArg(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, !isBoolean(n) else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    static func intArg(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, !isBoolean(n), !isFloatingPoint(n) else { return nil }
        if isUnsignedInteger(n) {
            return Int(exactly: n.uint64Value)
        }
        return Int(exactly: n.int64Value)
    }

    static func strictNumberArg(_ value: Any?, name: String) throws -> Double? {
        guard let value else { return nil }
        if value is NSNull {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a number (got null).")
        }
        if value is String {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a number, not a string.")
        }
        guard let number = value as? NSNumber else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a number.")
        }
        if isBoolean(number) {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a number, not a boolean.")
        }
        let d = number.doubleValue
        guard d.isFinite else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a finite number.")
        }
        return d
    }

    static func strictBoolArg(_ value: Any?, name: String) throws -> Bool? {
        guard let value else { return nil }
        if value is NSNull {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a boolean (got null).")
        }
        guard let number = value as? NSNumber, isBoolean(number) else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a boolean.")
        }
        return number.boolValue
    }

    static func strictOptionalStringArg(_ value: Any?, name: String) throws -> String? {
        guard let value else { return nil }
        if value is NSNull {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a string (got null).")
        }
        guard let text = value as? String else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a string.")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a non-empty string.")
        }
        return trimmed
    }

    /// Strict integer extractor: rejects booleans, floats, numeric strings, nulls, and out-of-range values.
    static func strictIntArg(_ value: Any?, name: String) throws -> Int? {
        guard let value else { return nil }
        if value is NSNull {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer (got null).")
        }
        if value is String {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer, not a string.")
        }
        guard let number = value as? NSNumber else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer.")
        }
        if isBoolean(number) {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer, not a boolean.")
        }
        if isFloatingPoint(number) {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer, not a floating-point number.")
        }
        let exact: Int? = isUnsignedInteger(number) ? Int(exactly: number.uint64Value) : Int(exactly: number.int64Value)
        guard let exact else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' is out of range for an integer.")
        }
        return exact
    }

    static func strictInt64Arg(_ value: Any?, name: String) throws -> Int64? {
        guard let value else { return nil }
        if value is NSNull {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer (got null).")
        }
        if value is String {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer, not a string.")
        }
        guard let number = value as? NSNumber else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer.")
        }
        if isBoolean(number) {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer, not a boolean.")
        }
        if isFloatingPoint(number) {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an integer, not a floating-point number.")
        }
        let exact: Int64? = isUnsignedInteger(number) ? Int64(exactly: number.uint64Value) : number.int64Value
        guard let exact else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' is out of range for a 64-bit integer.")
        }
        return exact
    }

    static func strictUIntArg(_ value: Any?, name: String) throws -> UInt? {
        guard let n = try strictIntArg(value, name: name) else { return nil }
        guard n >= 0 else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a non-negative integer.")
        }
        return UInt(n)
    }

    static func strictUInt64Arg(_ value: Any?, name: String) throws -> UInt64? {
        guard let value else { return nil }
        if value is NSNull {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a non-negative integer (got null).")
        }
        if value is String {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a non-negative integer, not a string.")
        }
        guard let number = value as? NSNumber else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a non-negative integer.")
        }
        if isBoolean(number) {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a non-negative integer, not a boolean.")
        }
        if isFloatingPoint(number) {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a non-negative integer, not a floating-point number.")
        }
        if isUnsignedInteger(number) {
            return number.uint64Value
        }
        let signed = number.int64Value
        guard signed >= 0 else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be a non-negative integer.")
        }
        return UInt64(signed)
    }

    static func stringArrayArg(_ value: Any?, name: String) throws -> [String]? {
        guard let value else { return nil }
        if value is NSNull {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an array of strings (got null).")
        }
        guard let rawArray = value as? [Any] else {
            throw MCPServer.MCPDispatchError("Argument '\(name)' must be an array of strings.")
        }
        var result: [String] = []
        result.reserveCapacity(rawArray.count)
        for entry in rawArray {
            guard let text = entry as? String else {
                throw MCPServer.MCPDispatchError("Argument '\(name)' entries must be strings.")
            }
            result.append(text)
        }
        return result
    }

    static func uintArg(_ value: Any?) -> UInt? {
        guard let n = intArg(value), n >= 0 else { return nil }
        return UInt(n)
    }

    static func uint64Arg(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, !isBoolean(number), !isFloatingPoint(number) else { return nil }
        if isUnsignedInteger(number) {
            return number.uint64Value
        }
        let signed = number.int64Value
        return signed >= 0 ? UInt64(signed) : nil
    }

    static func parseIgnoreRegions(_ value: Any?) throws -> [IgnoreRegion] {
        guard let rawRegions = try stringArrayArg(value, name: "ignore") else { return [] }
        return try rawRegions.map { try IgnoreRegion.parse($0) }
    }
}
