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

    static let orthogonalToolNames = [
        "faber_status", "faber_doctor", "faber_target", "faber_app", "faber_inspect", "faber_act",
        "faber_matrix", "faber_diff", "faber_baseline", "faber_audit", "faber_hig", "faber_pins",
    ]

    static func toolDefinitions() -> [[String: Any]] {
        [
            tool("faber_status", "Report daemon health or local transport and active targets.", [:]),
            tool("faber_doctor", "Verify isolated runtime capabilities and report failures by operation.", [
                "platform": stringProp("all or one platform."),
                "deep": boolProp("Bypass cached proof."),
                "fix": boolProp("Create the local artifact directory."),
            ]),
            tool("faber_target", "Manage a target, including snapshot, restore, suspend and resume.", [
                "op": stringProp("list, up, down, set, snapshot, restore, suspend, resume, provision, or import."),
                "name": stringProp("Device name for provision or import."),
                "path": stringProp("Local image for import. Omit for a HarmonyOS rescan."),
                "sha256": stringProp("Published digest of the mobile image to import."),
                "channel": stringProp("Release channel for provision. Defaults to stable."),
                "dryRun": boolProp("Plan provision or import without installing or launching anything."),
                "id": stringProp("Target id."),
                "url": stringProp("Page URL for up."),
                "platform": stringProp("Target platform."),
                "device": stringProp("Managed VM, simulator, avd:<name> or emulator-<port> for up."),
                "bundleId": stringProp("Native application identifier for up."),
                "posture": stringProp("Device posture for up or set, including folded, half-open and unfolded."),
                "manifest": stringProp("Path to faber.yaml for up."),
                "route": stringProp("Route id for set."),
                "background": boolProp("Allow pressure eviction while idle."),
                "priority": intProp("Lower numbers are evicted first."),
                "width": intProp("Viewport width."),
                "height": intProp("Viewport height."),
                "theme": stringProp("light or dark."),
            ], required: ["op"]),
            tool("faber_app", "Build, install, launch, kill, seed, or route a target through the web driver.", [
                "op": stringProp("build, install, launch, kill, seed, or route."),
                "target": stringProp("Target id."),
                "manifest": stringProp("Path to faber.yaml."),
                "url": stringProp("Explicit URL."),
                "route": stringProp("Route path such as /inbox."),
            ], required: ["op"]),
            tool("faber_inspect", "Bind @e refs, frames, and a redacted log cursor for a target.", [
                "target": stringProp("Target id."),
                "som": boolProp("Render the Set-of-Mark frame."),
                "logs": boolProp("Include the redacted log cursor."),
                "after": intProp("Return log lines after this sequence."),
                "limit": intProp("Maximum number of log lines, from 1 to 200."),
                "depth": intProp("Accessibility tree depth."),
                "interactive": boolProp("Request an interactive inspection."),
            ], required: ["target"]),
            tool("faber_act", "Dispatch one action against the latest or explicit snapshot. Never replays a lost reply.", [
                "target": stringProp("Target id."),
                "op": stringProp("tap, type, key, swipe, scroll, back, or wait."),
                "ref": stringProp("@eN ref from the bound snapshot."),
                "element": stringProp("Semantic element name."),
                "text": stringProp("Text for type."),
                "key": stringProp("Key name."),
                "xy": stringProp("x,y logical point."),
                "end": stringProp("Swipe end x,y."),
                "delta": stringProp("Scroll delta x,y."),
                "norm": stringProp("Normalized x,y in 0...1."),
                "durationMs": intProp("Wait or swipe duration."),
                "timeoutMs": intProp("Time budget for dispatch and settling in milliseconds."),
                "snapshot": stringProp("Explicit snapshot id."),
                "epoch": intProp("Explicit epoch."),
                "actionId": stringProp("Idempotency key."),
                "expectRoute": stringProp("Route that must be observed."),
                "thenInspect": boolProp("Inspect again after a settled action."),
            ], required: ["target", "op"]),
            tool("faber_matrix", "Run declared faber.yaml matrix cells on isolated web contexts.", [
                "manifest": stringProp("Path to faber.yaml."),
                "scenarios": arrayProp("Scenario ids."),
                "targets": arrayProp("Target ids."),
            ]),
            tool("faber_diff", "Compare two PNGs with perceptual SSIM and fail closed on a fully masked frame.", [
                "before": stringProp("Baseline PNG or directory."),
                "after": stringProp("Candidate PNG or directory."),
                "threshold": numberProp("Maximum pixel diff ratio."),
                "minSsim": numberProp("Minimum SSIM."),
                "heatmap": stringProp("Heatmap PNG path."),
                "out": stringProp("Contact sheet PNG path."),
                "ignore": arrayProp("Ignore regions as x,y,width,height."),
            ], required: ["before", "after"]),
            tool("faber_baseline", "Save, check, or list a canonical visual baseline.", [
                "op": stringProp("save, check, or list."),
                "image": stringProp("PNG path for save or check."),
                "platform": stringProp("Platform name."),
                "name": stringProp("Screen name."),
                "theme": stringProp("Theme variant."),
                "posture": stringProp("Device posture."),
                "dir": stringProp("Baseline store."),
                "threshold": numberProp("Maximum pixel diff ratio."),
                "minSsim": numberProp("Minimum SSIM."),
                "heatmap": stringProp("Heatmap PNG path."),
                "out": stringProp("Contact sheet PNG path."),
                "ignore": arrayProp("Ignore regions as x,y,width,height."),
            ], required: ["op"]),
            tool("faber_audit", "Run the executable HIG audit, or the 7-OS icon asset gate when assets is true.", [
                "platform": stringProp("Platform id. Defaults to web unless assets is true."),
                "target": stringProp("Source path."),
                "path": stringProp("Asset directory for the icon gate."),
                "assets": boolProp("Measure Dock, tray, Windows, Android, HarmonyOS, Linux, and web icons."),
                "static": boolProp("Run static rules."),
                "live": boolProp("Grade a live observation."),
                "rubric": boolProp("Prepare advisory prompts for up to 12 screens."),
                "bundle": stringProp("EvidenceBundle directory."),
                "inspectJson": stringProp("Inspect observation JSON file."),
                "image": stringProp("Matching clean PNG capture."),
                "includeInferred": boolProp("Include non-blocking inferred findings."),
                "strict": boolProp("Fail on measured violations."),
                "changedOnly": boolProp("Limit to changed files."),
                "baseline": stringProp("Ratchet baseline file."),
            ]),
            tool("faber_hig", "List, fetch, crosswalk, search, brief, learn, or promote guidelines.", [
                "op": stringProp("list, rule, crosswalk, search, brief, learn, or promote."),
                "id": stringProp("Rule id, legacy alias, or scar id."),
                "pattern": stringProp("Crosswalk pattern id."),
                "query": stringProp("Search text."),
                "platform": stringProp("Platform filter or brief platform."),
                "surface": stringProp("Comma-separated surface ids for brief."),
                "inbox": stringProp("Scar inbox directory for learn or promote."),
            ], required: ["op"]),
            tool("faber_pins", "List, add, verify, resolve, or export Smart Pins.", [
                "op": stringProp("list, add, verify, resolve, or export."),
                "project": stringProp("Project id."),
                "session": stringProp("Session id."),
                "target": stringProp("Target id."),
                "platform": stringProp("Platform."),
                "device": stringProp("desktop or phone."),
                "screen": stringProp("Screen id."),
                "nx": numberProp("Normalized x."),
                "ny": numberProp("Normalized y."),
                "note": stringProp("One-line note."),
                "id": stringProp("Pin id."),
                "state": stringProp("still-failing, cleared, or needs-a-look."),
                "sha": stringProp("Resolution git sha."),
                "format": stringProp("agent-brief, json, or markdown."),
            ], required: ["op"]),
        ]
    }

    private static func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        if ControlRouter.mode() == "daemon", name == "faber_status" {
            return forwardHealthTool()
        }
        var cliArgs: [String] = []
        switch name {
        case "faber_status":
            cliArgs = ["target", "list", "--json"]
        case "faber_doctor":
            cliArgs = ["doctor", "--json"]
            append(&cliArgs, "--platform", arguments["platform"])
            if (arguments["deep"] as? Bool) == true { cliArgs.append("--deep") }
            if (arguments["fix"] as? Bool) == true { cliArgs.append("--fix") }
        case "faber_target":
            guard let op = arguments["op"] as? String, !op.isEmpty else { return mcpToolError("Missing target op.") }
            if op == "provision" || op == "import" {
                guard let platform = arguments["platform"] as? String, !platform.isEmpty else {
                    return mcpToolError("A platform is required for target \(op).")
                }
                cliArgs = ["target", op, platform]
                if op == "import" {
                    if let path = arguments["path"] as? String, !path.isEmpty { cliArgs.append(path) }
                    append(&cliArgs, "--sha256", arguments["sha256"])
                } else {
                    append(&cliArgs, "--channel", arguments["channel"])
                }
                append(&cliArgs, "--name", arguments["name"])
                if arguments["dryRun"] as? Bool == true { cliArgs.append("--dry-run") }
                cliArgs.append("--json")
                break
            }
            cliArgs = ["target", op, "--json"]
            if let background = arguments["background"] as? Bool { cliArgs.append(background ? "--background" : "--foreground") }
            if let priority = intArg(arguments["priority"]) { cliArgs.append(contentsOf: ["--priority", String(priority)]) }
            append(&cliArgs, "--id", arguments["id"] ?? arguments["target"])
            append(&cliArgs, "--device", arguments["device"])
            append(&cliArgs, "--bundle-id", arguments["bundleId"])
            append(&cliArgs, "--url", arguments["url"])
            append(&cliArgs, "--platform", arguments["platform"])
            append(&cliArgs, "--theme", arguments["theme"])
            append(&cliArgs, "--route", arguments["route"] ?? arguments["routeId"])
            append(&cliArgs, "--posture", arguments["posture"])
            append(&cliArgs, "--manifest", arguments["manifest"])
            if let width = intArg(arguments["width"]) { cliArgs.append(contentsOf: ["--width", String(width)]) }
            if let height = intArg(arguments["height"]) { cliArgs.append(contentsOf: ["--height", String(height)]) }
        case "faber_app":
            guard let op = arguments["op"] as? String, !op.isEmpty else { return mcpToolError("Missing app op.") }
            cliArgs = ["app", op, "--json"]
            append(&cliArgs, "--target", arguments["target"])
            append(&cliArgs, "--manifest", arguments["manifest"])
            append(&cliArgs, "--url", arguments["url"])
            append(&cliArgs, "--route", arguments["route"])
        case "faber_inspect":
            guard let target = arguments["target"] as? String, !target.isEmpty else { return mcpToolError("Missing target.") }
            cliArgs = ["inspect", "--target", target, "--json"]
            if (arguments["som"] as? Bool) == true { cliArgs.append("--som") }
            if (arguments["logs"] as? Bool) == true { cliArgs.append("--logs") }
            if (arguments["interactive"] as? Bool) == true { cliArgs.append("--interactive") }
            if let after = intArg(arguments["after"]) { cliArgs.append(contentsOf: ["--after", String(after)]) }
            if let limit = intArg(arguments["limit"]) { cliArgs.append(contentsOf: ["--limit", String(limit)]) }
            if let depth = intArg(arguments["depth"]) { cliArgs.append(contentsOf: ["--depth", String(depth)]) }
        case "faber_act":
            guard let target = arguments["target"] as? String, let op = arguments["op"] as? String else {
                return mcpToolError("Missing target or op.")
            }
            cliArgs = ["act", "--target", target, op, "--json"]
            append(&cliArgs, "--ref", arguments["ref"])
            append(&cliArgs, "--element", arguments["element"])
            append(&cliArgs, "--text", arguments["text"])
            append(&cliArgs, "--key", arguments["key"])
            append(&cliArgs, "--xy", arguments["xy"])
            append(&cliArgs, "--end", arguments["end"])
            append(&cliArgs, "--delta", arguments["delta"])
            append(&cliArgs, "--norm", arguments["norm"])
            append(&cliArgs, "--snapshot", arguments["snapshot"])
            append(&cliArgs, "--action-id", arguments["actionId"])
            append(&cliArgs, "--expect-route", arguments["expectRoute"])
            if let duration = intArg(arguments["durationMs"]) { cliArgs.append(contentsOf: ["--duration-ms", String(duration)]) }
            if let timeout = intArg(arguments["timeoutMs"]) { cliArgs.append(contentsOf: ["--timeout-ms", String(timeout)]) }
            if let epoch = intArg(arguments["epoch"]) { cliArgs.append(contentsOf: ["--epoch", String(epoch)]) }
            if (arguments["thenInspect"] as? Bool) == true { cliArgs.append("--then-inspect") }
        case "faber_matrix":
            cliArgs = ["matrix", "--json"]
            append(&cliArgs, "--manifest", arguments["manifest"])
            if let scenarios = arguments["scenarios"] as? [String], !scenarios.isEmpty {
                cliArgs.append(contentsOf: ["--scenarios", scenarios.joined(separator: ",")])
            }
            if let targets = arguments["targets"] as? [String], !targets.isEmpty {
                cliArgs.append(contentsOf: ["--targets", targets.joined(separator: ",")])
            }
        case "faber_diff":
            guard let before = arguments["before"] as? String, let after = arguments["after"] as? String else {
                return mcpToolError("Missing before and after.")
            }
            cliArgs = ["diff", before, after, "--json"]
            if let threshold = numberArg(arguments["threshold"]) { cliArgs.append(contentsOf: ["--threshold", String(threshold)]) }
            if let minSsim = numberArg(arguments["minSsim"]) { cliArgs.append(contentsOf: ["--min-ssim", String(minSsim)]) }
            append(&cliArgs, "--heatmap", arguments["heatmap"])
            append(&cliArgs, "--out", arguments["out"])
            if let ignores = arguments["ignore"] as? [String] {
                for region in ignores { cliArgs.append(contentsOf: ["--ignore", region]) }
            }
        case "faber_baseline":
            guard let op = arguments["op"] as? String, !op.isEmpty else { return mcpToolError("Missing baseline op.") }
            switch op {
            case "save", "check":
                guard let image = arguments["image"] as? String, let platform = arguments["platform"] as? String, let bName = arguments["name"] as? String else {
                    return mcpToolError("Baseline \(op) needs image, platform, and name.")
                }
                cliArgs = ["baseline", op, image, "--platform", platform, "--name", bName, "--json"]
            case "list":
                cliArgs = ["baseline", "list", "--json"]
            default:
                return mcpToolError("Unknown baseline op '\(op)'.")
            }
            append(&cliArgs, "--theme", arguments["theme"])
            append(&cliArgs, "--posture", arguments["posture"])
            append(&cliArgs, "--dir", arguments["dir"])
            append(&cliArgs, "--heatmap", arguments["heatmap"])
            append(&cliArgs, "--out", arguments["out"])
            if let threshold = numberArg(arguments["threshold"]) { cliArgs.append(contentsOf: ["--threshold", String(threshold)]) }
            if let minSsim = numberArg(arguments["minSsim"]) { cliArgs.append(contentsOf: ["--min-ssim", String(minSsim)]) }
            if let ignores = arguments["ignore"] as? [String] {
                for region in ignores { cliArgs.append(contentsOf: ["--ignore", region]) }
            }
        case "faber_audit":
            if (arguments["assets"] as? Bool) == true {
                cliArgs = ["audit", "--assets", "--json"]
                append(&cliArgs, "--path", arguments["path"] ?? arguments["targetPath"] ?? arguments["target"])
                append(&cliArgs, "--platform", arguments["platform"])
            } else {
                cliArgs = ["audit", "--json"]
                if (arguments["static"] as? Bool) == true { cliArgs.append("--static") }
                if (arguments["live"] as? Bool) == true { cliArgs.append("--live") }
                // The CLI infers live mode for supplied evidence and static
                // mode for source paths. Keep that decision in one place.
                if (arguments["rubric"] as? Bool) == true { cliArgs.append("--rubric") }
                if (arguments["includeInferred"] as? Bool) == true { cliArgs.append("--include-inferred") }
                append(&cliArgs, "--bundle", arguments["bundle"])
                append(&cliArgs, "--image", arguments["image"])
                if (arguments["strict"] as? Bool) == true { cliArgs.append("--strict") }
                if (arguments["changedOnly"] as? Bool) == true { cliArgs.append("--changed-only") }
                append(&cliArgs, "--platform", arguments["platform"] ?? "web")
                append(&cliArgs, "--path", arguments["path"] ?? arguments["targetPath"])
                append(&cliArgs, "--manifest", arguments["manifest"])
                append(&cliArgs, "--target", arguments["target"])
                append(&cliArgs, "--geometry-json", arguments["geometryJson"] ?? arguments["inspectJson"])
                append(&cliArgs, "--baseline", arguments["baseline"])
            }
        case "faber_hig":
            guard let op = arguments["op"] as? String, !op.isEmpty else { return mcpToolError("Missing hig op.") }
            if op == "brief" || op == "learn" || op == "promote" {
                cliArgs = ["hig", op, "--json"]
                append(&cliArgs, "--platform", arguments["platform"])
                append(&cliArgs, "--surface", arguments["surface"])
                append(&cliArgs, "--id", arguments["id"])
                append(&cliArgs, "--inbox", arguments["inbox"])
            } else {
                cliArgs = ["hig", op, "--json"]
                if let id = arguments["id"] as? String, op == "rule" { cliArgs.append(id) }
                if let pattern = arguments["pattern"] as? String, op == "crosswalk" { cliArgs.append(pattern) }
                if let query = arguments["query"] as? String, op == "search" { cliArgs.append(query) }
                append(&cliArgs, "--platform", arguments["platform"])
            }
        case "faber_pins":
            guard let op = arguments["op"] as? String, !op.isEmpty else { return mcpToolError("Missing pins op.") }
            cliArgs = ["pins", op, "--json"]
            append(&cliArgs, "--project", arguments["project"])
            append(&cliArgs, "--session", arguments["session"])
            append(&cliArgs, "--target", arguments["target"])
            append(&cliArgs, "--platform", arguments["platform"])
            append(&cliArgs, "--device", arguments["device"])
            append(&cliArgs, "--screen", arguments["screen"])
            append(&cliArgs, "--note", arguments["note"])
            append(&cliArgs, "--role", arguments["role"])
            append(&cliArgs, "--name", arguments["name"])
            append(&cliArgs, "--id", arguments["id"])
            append(&cliArgs, "--state", arguments["state"])
            append(&cliArgs, "--sha", arguments["sha"])
            append(&cliArgs, "--format", arguments["format"])
            if let nx = numberArg(arguments["nx"]) { cliArgs.append(contentsOf: ["--nx", String(nx)]) }
            if let ny = numberArg(arguments["ny"]) { cliArgs.append(contentsOf: ["--ny", String(ny)]) }
        default:
            return mcpToolError("Unknown tool '\(name)'.")
        }
        return toolResult(CLIRunner.run(arguments: cliArgs))
    }

    private static func forwardHealthTool() -> [String: Any] {
        do {
            let (data, exit) = try ControlRouter.callResult(method: "daemon.health", params: [:])
            let text = String(decoding: data, as: UTF8.self)
            return [
                "content": [["type": "text", "text": text]],
                "isError": exit != 0,
            ]
        } catch {
            return mcpToolError(error.localizedDescription)
        }
    }

    private static func toolResult(_ output: CLIOutput) -> [String: Any] {
        let text = !output.stdout.isEmpty ? output.stdout.trimmingCharacters(in: .newlines) : output.stderr.trimmingCharacters(in: .newlines)
        return [
            "content": [["type": "text", "text": text]],
            "isError": output.exitCode != 0,
        ]
    }

    private static func append(_ args: inout [String], _ flag: String, _ value: Any?) {
        guard let text = value as? String, !text.isEmpty else { return }
        args.append(contentsOf: [flag, text])
    }

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any], required: [String] = []) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "description": description, "inputSchema": schema]
    }

    private static func stringProp(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    private static func boolProp(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }
    private static func intProp(_ description: String) -> [String: Any] { ["type": "integer", "description": description] }
    private static func numberProp(_ description: String) -> [String: Any] { ["type": "number", "description": description] }
    private static func arrayProp(_ description: String) -> [String: Any] { ["type": "array", "items": ["type": "string"], "description": description] }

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
