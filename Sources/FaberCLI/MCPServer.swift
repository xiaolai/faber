import FaberCore
import FaberRuntime
import Foundation

// MARK: - MCP JSON-RPC 2.0 Stdio Server

enum MCPServer {
    static let protocolVersion = "2024-11-05"

    /// Runs the blocking JSON-RPC 2.0 stdio loop until EOF on stdin.
    /// Supports both newline-delimited JSON-RPC (MCP stdio spec) and LSP-style `Content-Length` framing.
    static func runStdio(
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

            while let frame = extractNextFrame(from: &buffer) {
                if let responseData = handleMessageData(frame.payload) {
                    writeFrame(responseData, framedWithContentLength: frame.usedContentLength, to: output)
                }
            }
        }

        // Flush any trailing unterminated newline-delimited JSON message at EOF.
        let trimmed = trimWhitespace(buffer)
        if !trimmed.isEmpty {
            if let responseData = handleMessageData(trimmed) {
                writeFrame(responseData, framedWithContentLength: false, to: output)
            }
        }
    }

    struct ExtractedFrame {
        let payload: Data
        let usedContentLength: Bool
    }

    static func extractNextFrame(from buffer: inout Data) -> ExtractedFrame? {
        // Skip leading CR/LF/spaces.
        while let first = buffer.first, first == 0x0A || first == 0x0D || first == 0x20 || first == 0x09 {
            buffer.removeFirst()
        }
        guard !buffer.isEmpty else { return nil }

        // Check for Content-Length header framing.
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
                return nil
            }
            var contentLength: Int?
            for line in headerStr.split(whereSeparator: { $0 == "\r" || $0 == "\n" }) {
                let parts = line.split(separator: ":", maxSplits: 1)
                if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                    contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces))
                }
            }
            guard let length = contentLength, length >= 0 else {
                buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)
                return nil
            }
            let bodyStart = headerEnd.upperBound
            let bodyEnd = bodyStart + length
            guard buffer.count >= bodyEnd - buffer.startIndex else {
                return nil
            }
            let payload = buffer.subdata(in: bodyStart..<bodyEnd)
            buffer.removeSubrange(buffer.startIndex..<bodyEnd)
            return ExtractedFrame(payload: payload, usedContentLength: true)
        }

        // Otherwise newline-delimited JSON-RPC 2.0 (standard MCP stdio transport).
        guard let nlIndex = buffer.firstIndex(of: 0x0A) else {
            return nil
        }
        let lineData = buffer.subdata(in: buffer.startIndex..<nlIndex)
        buffer.removeSubrange(buffer.startIndex...nlIndex)
        let cleaned = trimWhitespace(lineData)
        if cleaned.isEmpty {
            return extractNextFrame(from: &buffer)
        }
        return ExtractedFrame(payload: cleaned, usedContentLength: false)
    }

    private static func writeFrame(_ data: Data, framedWithContentLength: Bool, to output: FileHandle) {
        if framedWithContentLength {
            let header = Data("Content-Length: \(data.count)\r\n\r\n".utf8)
            try? output.write(contentsOf: header)
            try? output.write(contentsOf: data)
        } else {
            try? output.write(contentsOf: data)
            try? output.write(contentsOf: Data([0x0A]))
        }
    }

    private static func trimWhitespace(_ data: Data) -> Data {
        guard let str = String(data: data, encoding: .utf8) else { return data }
        return Data(str.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    }

    // MARK: - Message Dispatch

    /// Handles a single JSON-RPC 2.0 request/notification payload and returns serialized response JSON,
    /// or `nil` for notifications (requests without an `id`).
    static func handleMessageData(_ data: Data) -> Data? {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              let request = rawObject as? [String: Any]
        else {
            return serializeError(id: NSNull(), code: -32700, message: "Parse error: invalid JSON payload")
        }

        let id = request["id"]
        let isNotification = (id == nil)

        guard let method = request["method"] as? String else {
            if isNotification { return nil }
            return serializeError(id: id ?? NSNull(), code: -32600, message: "Invalid Request: missing 'method'")
        }

        let params = request["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let clientVersion = params["protocolVersion"] as? String
            let negotiatedVersion = (clientVersion?.isEmpty == false) ? clientVersion! : protocolVersion
            let result: [String: Any] = [
                "protocolVersion": negotiatedVersion,
                "capabilities": [
                    "tools": [
                        "listChanged": false,
                    ],
                ],
                "serverInfo": [
                    "name": CLIConstants.toolName,
                    "version": CLIConstants.version,
                ],
            ]
            return isNotification ? nil : serializeResult(id: id!, result: result)

        case "notifications/initialized", "initialized":
            return nil

        case "ping":
            return isNotification ? nil : serializeResult(id: id!, result: [:])

        case "tools/list":
            let result: [String: Any] = [
                "tools": toolDefinitions(),
            ]
            return isNotification ? nil : serializeResult(id: id!, result: result)

        case "tools/call":
            guard let toolName = params["name"] as? String, !toolName.isEmpty else {
                return isNotification ? nil : serializeError(id: id!, code: -32602, message: "Invalid params: missing tool 'name'")
            }
            let toolArgs = params["arguments"] as? [String: Any] ?? [:]
            let toolResult = callTool(name: toolName, arguments: toolArgs)
            return isNotification ? nil : serializeResult(id: id!, result: toolResult)

        default:
            if isNotification { return nil }
            return serializeError(id: id!, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Tool Registry

    static func toolDefinitions() -> [[String: Any]] {
        [
            [
                "name": "faber_live_status",
                "description": "Probe local/remote live runtime availability across Faber's 7 platforms (web, ios, android, macos, windows, linux, harmony).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "fast": ["type": "boolean", "description": "Skip slow runtime probes for instant cached status."],
                        "platforms": ["type": "array", "items": ["type": "string"], "description": "Optional subset of platforms to probe."],
                        "host": ["type": "string", "description": "Optional remote SSH host override."],
                    ],
                ],
            ],
            [
                "name": "faber_live_state",
                "description": "Read the persisted live-wall-state.json snapshot (sessions, last captured frames, active errors, pinned issues).",
                "inputSchema": [
                    "type": "object",
                    "properties": [:],
                ],
            ],
            [
                "name": "faber_live_navigate",
                "description": "Navigate a live platform session to a route ID defined in a route manifest.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "platform": ["type": "string", "description": "Target platform (web, ios, android, macos, windows, linux, harmony)."],
                        "routeId": ["type": "string", "description": "Route ID to navigate to."],
                        "repo": ["type": "string", "description": "Repository path containing faber.routes.json."],
                        "theme": ["type": "string", "description": "Optional theme (light or dark)."],
                        "fixture": ["type": "string", "description": "Optional fixture name."],
                    ],
                    "required": ["platform", "routeId"],
                ],
            ],
            [
                "name": "faber_live_snapshot",
                "description": "Capture a live PNG screenshot on a target platform.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "platform": ["type": "string", "description": "Target platform (web, ios, android, macos, windows, linux, harmony)."],
                        "out": ["type": "string", "description": "Optional output PNG path."],
                        "device": ["type": "string", "description": "Optional device/simulator/emulator identifier."],
                        "host": ["type": "string", "description": "Optional remote SSH host."],
                    ],
                    "required": ["platform"],
                ],
            ],
            [
                "name": "faber_live_ax_tree",
                "description": "Dump the semantic accessibility / DOM tree on a live platform session.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "platform": ["type": "string", "description": "Target platform (web, ios, android, macos, windows, linux, harmony)."],
                        "device": ["type": "string", "description": "Optional device identifier."],
                        "host": ["type": "string", "description": "Optional remote SSH host."],
                    ],
                    "required": ["platform"],
                ],
            ],
            [
                "name": "faber_diff",
                "description": "Compare two PNG screenshots (or audit directories) using perceptual SSIM, pixel diff ratio, dHash distance, and optional diff heatmap / 3-panel contact sheet.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "before": ["type": "string", "description": "Path to baseline/before PNG or directory."],
                        "after": ["type": "string", "description": "Path to candidate/after PNG or directory."],
                        "threshold": ["type": "number", "description": "Maximum allowed pixel diff ratio in 0.0...1.0 (default 0.01)."],
                        "minSsim": ["type": "number", "description": "Minimum required perceptual SSIM score in 0.0...1.0 (default 0.95)."],
                        "heatmap": ["type": "string", "description": "Optional output path for standalone diff heatmap PNG."],
                        "out": ["type": "string", "description": "Optional output path for 3-panel Before|After|Heatmap contact sheet PNG."],
                        "ignore": ["type": "array", "items": ["type": "string"], "description": "Optional ignore regions as 'x,y,width,height'."],
                    ],
                    "required": ["before", "after"],
                ],
            ],
            [
                "name": "faber_baseline_save",
                "description": "Save or promote a canonical visual baseline PNG with SHA-256, dHash, and metadata.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "image": ["type": "string", "description": "Path to PNG image to save as canonical baseline."],
                        "platform": ["type": "string", "description": "Platform name (macos, ios, android, web, linux, windows, harmony)."],
                        "name": ["type": "string", "description": "Screen/route baseline name."],
                        "theme": ["type": "string", "description": "Theme variant (default: light)."],
                        "posture": ["type": "string", "description": "Device posture (default: default)."],
                        "dir": ["type": "string", "description": "Optional baselines store root directory."],
                        "ignore": ["type": "array", "items": ["type": "string"], "description": "Optional ignore regions as 'x,y,width,height'."],
                    ],
                    "required": ["image", "platform", "name"],
                ],
            ],
            [
                "name": "faber_baseline_check",
                "description": "Verify a candidate PNG against its canonical baseline using SSIM and pixel diff thresholds.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "image": ["type": "string", "description": "Path to candidate PNG image."],
                        "platform": ["type": "string", "description": "Platform name."],
                        "name": ["type": "string", "description": "Screen/route baseline name."],
                        "theme": ["type": "string", "description": "Theme variant (default: light)."],
                        "posture": ["type": "string", "description": "Device posture (default: default)."],
                        "dir": ["type": "string", "description": "Optional baselines store root directory."],
                        "threshold": ["type": "number", "description": "Maximum pixel diff ratio (default: 0.01)."],
                        "minSsim": ["type": "number", "description": "Minimum perceptual SSIM score (default: 0.95)."],
                        "heatmap": ["type": "string", "description": "Optional output path for diff heatmap PNG."],
                        "out": ["type": "string", "description": "Optional output path for 3-panel contact sheet PNG."],
                    ],
                    "required": ["image", "platform", "name"],
                ],
            ],
            [
                "name": "faber_baseline_list",
                "description": "List canonical baselines stored in the baseline registry.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "platform": ["type": "string", "description": "Optional platform filter."],
                        "dir": ["type": "string", "description": "Optional baselines store root directory."],
                    ],
                ],
            ],
            [
                "name": "faber_contact_sheet",
                "description": "Render a labeled multi-platform grid contact sheet PNG from screenshot paths or a directory.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "inputs": ["type": "array", "items": ["type": "string"], "description": "List of 'label=path.png' or 'path.png' entries."],
                        "dir": ["type": "string", "description": "Optional directory to scan for PNG screenshots."],
                        "fromLiveState": ["type": "boolean", "description": "Collect latest frames from live-wall-state.json."],
                        "out": ["type": "string", "description": "Output PNG file path."],
                        "columns": ["type": "integer", "description": "Optional grid column count."],
                        "title": ["type": "string", "description": "Optional contact sheet title banner."],
                    ],
                    "required": ["out"],
                ],
            ],
        ]
    }

    // MARK: - Tool Execution

    private static func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        var cliArgs: [String] = []

        switch name {
        case "faber_live_status":
            cliArgs = ["live", "status", "--json"]
            if (arguments["fast"] as? Bool) == true {
                cliArgs.append("--fast")
            }
            if let platforms = arguments["platforms"] as? [String], !platforms.isEmpty {
                cliArgs.append(contentsOf: ["--platforms", platforms.joined(separator: ",")])
            }
            if let host = arguments["host"] as? String, !host.isEmpty {
                cliArgs.append(contentsOf: ["--host", host])
            }

        case "faber_live_state":
            cliArgs = ["live", "state", "--json"]

        case "faber_live_navigate":
            guard let platform = arguments["platform"] as? String,
                  let routeId = arguments["routeId"] as? String
            else {
                return mcpToolError("Missing required arguments 'platform' and 'routeId'.")
            }
            cliArgs = ["live", "route", routeId, "--platform", platform, "--json"]
            if let repo = arguments["repo"] as? String, !repo.isEmpty {
                cliArgs.append(contentsOf: ["--repo", repo])
            }
            if let theme = arguments["theme"] as? String, !theme.isEmpty {
                cliArgs.append(contentsOf: ["--theme", theme])
            }
            if let fixture = arguments["fixture"] as? String, !fixture.isEmpty {
                cliArgs.append(contentsOf: ["--fixture", fixture])
            }

        case "faber_live_snapshot":
            guard let platform = arguments["platform"] as? String else {
                return mcpToolError("Missing required argument 'platform'.")
            }
            let outPath = (arguments["out"] as? String)?.isEmpty == false
                ? (arguments["out"] as! String)
                : FileManager.default.temporaryDirectory
                    .appendingPathComponent("faber-mcp-snapshot-\(platform)-\(UUID().uuidString).png").path
            cliArgs = ["live", "snapshot", "--platform", platform, "--out", outPath, "--json"]
            if let url = arguments["url"] as? String, !url.isEmpty {
                cliArgs.append(contentsOf: ["--url", url])
            }
            if let repo = arguments["repo"] as? String, !repo.isEmpty {
                cliArgs.append(contentsOf: ["--repo", repo])
            }
            if let device = arguments["device"] as? String, !device.isEmpty {
                cliArgs.append(contentsOf: ["--device", device])
            }
            if let host = arguments["host"] as? String, !host.isEmpty {
                cliArgs.append(contentsOf: ["--host", host])
            }

        case "faber_live_ax_tree":
            guard let platform = arguments["platform"] as? String else {
                return mcpToolError("Missing required argument 'platform'.")
            }
            cliArgs = ["live", "ax-tree", "--platform", platform, "--json"]
            if let device = arguments["device"] as? String, !device.isEmpty {
                cliArgs.append(contentsOf: ["--device", device])
            }
            if let host = arguments["host"] as? String, !host.isEmpty {
                cliArgs.append(contentsOf: ["--host", host])
            }

        case "faber_diff":
            guard let before = arguments["before"] as? String,
                  let after = arguments["after"] as? String
            else {
                return mcpToolError("Missing required arguments 'before' and 'after'.")
            }
            cliArgs = ["diff", before, after, "--json"]
            if let threshold = numberArg(arguments["threshold"]) {
                cliArgs.append(contentsOf: ["--threshold", String(threshold)])
            }
            if let minSsim = numberArg(arguments["minSsim"]) {
                cliArgs.append(contentsOf: ["--min-ssim", String(minSsim)])
            }
            if let heatmap = arguments["heatmap"] as? String, !heatmap.isEmpty {
                cliArgs.append(contentsOf: ["--heatmap", heatmap])
            }
            if let out = arguments["out"] as? String, !out.isEmpty {
                cliArgs.append(contentsOf: ["--out", out])
            }
            if let ignores = arguments["ignore"] as? [String] {
                for region in ignores {
                    cliArgs.append(contentsOf: ["--ignore", region])
                }
            }

        case "faber_baseline_save":
            guard let image = arguments["image"] as? String,
                  let platform = arguments["platform"] as? String,
                  let bName = arguments["name"] as? String
            else {
                return mcpToolError("Missing required arguments 'image', 'platform', and 'name'.")
            }
            cliArgs = ["baseline", "save", image, "--platform", platform, "--name", bName, "--json"]
            if let theme = arguments["theme"] as? String, !theme.isEmpty {
                cliArgs.append(contentsOf: ["--theme", theme])
            }
            if let posture = arguments["posture"] as? String, !posture.isEmpty {
                cliArgs.append(contentsOf: ["--posture", posture])
            }
            if let dir = arguments["dir"] as? String, !dir.isEmpty {
                cliArgs.append(contentsOf: ["--dir", dir])
            }
            if let ignores = arguments["ignore"] as? [String] {
                for region in ignores {
                    cliArgs.append(contentsOf: ["--ignore", region])
                }
            }

        case "faber_baseline_check":
            guard let image = arguments["image"] as? String,
                  let platform = arguments["platform"] as? String,
                  let bName = arguments["name"] as? String
            else {
                return mcpToolError("Missing required arguments 'image', 'platform', and 'name'.")
            }
            cliArgs = ["baseline", "check", image, "--platform", platform, "--name", bName, "--json"]
            if let theme = arguments["theme"] as? String, !theme.isEmpty {
                cliArgs.append(contentsOf: ["--theme", theme])
            }
            if let posture = arguments["posture"] as? String, !posture.isEmpty {
                cliArgs.append(contentsOf: ["--posture", posture])
            }
            if let dir = arguments["dir"] as? String, !dir.isEmpty {
                cliArgs.append(contentsOf: ["--dir", dir])
            }
            if let threshold = numberArg(arguments["threshold"]) {
                cliArgs.append(contentsOf: ["--threshold", String(threshold)])
            }
            if let minSsim = numberArg(arguments["minSsim"]) {
                cliArgs.append(contentsOf: ["--min-ssim", String(minSsim)])
            }
            if let heatmap = arguments["heatmap"] as? String, !heatmap.isEmpty {
                cliArgs.append(contentsOf: ["--heatmap", heatmap])
            }
            if let out = arguments["out"] as? String, !out.isEmpty {
                cliArgs.append(contentsOf: ["--out", out])
            }

        case "faber_baseline_list":
            cliArgs = ["baseline", "list", "--json"]
            if let platform = arguments["platform"] as? String, !platform.isEmpty {
                cliArgs.append(contentsOf: ["--platform", platform])
            }
            if let dir = arguments["dir"] as? String, !dir.isEmpty {
                cliArgs.append(contentsOf: ["--dir", dir])
            }

        case "faber_contact_sheet":
            guard let out = arguments["out"] as? String, !out.isEmpty else {
                return mcpToolError("Missing required argument 'out'.")
            }
            cliArgs = ["contact-sheet", "--out", out, "--json"]
            if let inputs = arguments["inputs"] as? [String] {
                cliArgs.append(contentsOf: inputs)
            }
            if let dir = arguments["dir"] as? String, !dir.isEmpty {
                cliArgs.append(contentsOf: ["--dir", dir])
            }
            if (arguments["fromLiveState"] as? Bool) == true {
                cliArgs.append("--from-live-state")
            }
            if let cols = intArg(arguments["columns"]) {
                cliArgs.append(contentsOf: ["--columns", String(cols)])
            }
            if let title = arguments["title"] as? String, !title.isEmpty {
                cliArgs.append(contentsOf: ["--title", title])
            }

        default:
            return mcpToolError("Unknown tool '\(name)'.")
        }

        let output = CLIRunner.run(arguments: cliArgs)
        let text = !output.stdout.isEmpty ? output.stdout.trimmingCharacters(in: .newlines)
            : output.stderr.trimmingCharacters(in: .newlines)
        return [
            "content": [
                [
                    "type": "text",
                    "text": text,
                ],
            ],
            "isError": output.exitCode != 0,
        ]
    }

    private static func mcpToolError(_ message: String) -> [String: Any] {
        [
            "content": [
                [
                    "type": "text",
                    "text": message,
                ],
            ],
            "isError": true,
        ]
    }

    private static func numberArg(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    private static func intArg(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func serializeResult(id: Any, result: [String: Any]) -> Data? {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result,
        ]
        return try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
    }

    private static func serializeError(id: Any, code: Int, message: String) -> Data? {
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
}
