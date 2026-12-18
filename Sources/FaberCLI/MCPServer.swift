import FaberCore
import FaberRuntime
import Foundation

// MARK: - MCP JSON-RPC 2.0 Stdio Server

enum MCPServer {
    static let protocolVersion = "2025-03-26"

    private static let toolQueue = DispatchQueue(label: "com.lixiaolai.faber.mcp.tools", qos: .userInitiated)

    /// Runs the JSON-RPC 2.0 stdio loop until EOF on stdin.
    /// Fast protocol methods (`initialize`, `ping`, `tools/list`) respond immediately on the reader loop,
    /// while `tools/call` executes asynchronously on a dedicated serial worker queue so slow calls never
    /// block `ping` and pipelined tool calls execute in deterministic FIFO order.
    static func runStdio(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput
    ) {
        var buffer = Data()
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
                toolQueue.async {
                    defer { group.leave() }
                    if let responseData = handleMessageData(frame.payload) {
                        send(responseData, frame.usedContentLength)
                    }
                }
            } else {
                if let responseData = handleMessageData(frame.payload) {
                    send(responseData, frame.usedContentLength)
                }
            }
        }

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
                dispatchFrame(frame)
            }
        }

        // Flush any trailing unterminated newline-delimited JSON message at EOF.
        let trimmed = trimWhitespace(buffer)
        if !trimmed.isEmpty {
            dispatchFrame(ExtractedFrame(payload: trimmed, usedContentLength: false))
        }

        group.wait()
    }

    private static func isToolCallFrame(_ data: Data) -> Bool {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              let request = rawObject as? [String: Any],
              let method = request["method"] as? String
        else {
            return false
        }
        return method == "tools/call"
    }

    struct ExtractedFrame {
        let payload: Data
        let usedContentLength: Bool
    }

    static func extractNextFrame(from buffer: inout Data) -> ExtractedFrame? {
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
        "faber_icon", "faber_spec",
    ]

    private static let allPlatforms = ["macos", "ios", "android", "windows", "linux", "harmony", "harmonyos", "web"]
    private static let doctorPlatforms = ["all", "macos", "ios", "android", "windows", "linux", "harmony", "web"]
    private static let postures = ["phone", "tablet", "desktop", "folded", "half-open", "unfolded"]

    static func toolDefinitions() -> [[String: Any]] {
        [
            tool(
                "faber_status",
                "Report unified control-plane mode (daemon or local), daemon health, and active sessions/targets.",
                [:],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_doctor",
                "Verify isolated runtime capabilities and report failures by operation.",
                [
                    "platform": enumProp(doctorPlatforms, "Target platform or 'all'.", defaultValue: "all"),
                    "deep": boolProp("Bypass cached proof.", defaultValue: false),
                    "fix": boolProp("Create the local artifact directory.", defaultValue: false),
                ],
                annotations: annotations(readOnly: false, idempotent: true, destructive: false)
            ),
            tool(
                "faber_target",
                "Manage a target, including snapshot, restore, suspend, resume, provision, and import.",
                [
                    "op": enumProp(["list", "up", "down", "set", "snapshot", "restore", "suspend", "resume", "provision", "import"], "Target operation."),
                    "name": stringProp("Device name for provision or import."),
                    "path": stringProp("Local image for import. Omit for a HarmonyOS rescan."),
                    "sha256": stringProp("Published SHA-256 digest of the mobile image to import."),
                    "channel": stringProp("Release channel for provision.", defaultValue: "stable"),
                    "dryRun": boolProp("Plan provision or import without installing or launching anything.", defaultValue: false),
                    "id": stringProp("Target id."),
                    "target": stringProp("Alias for target id."),
                    "url": stringProp("Page URL for up."),
                    "platform": enumProp(allPlatforms, "Target platform."),
                    "device": stringProp("Managed VM, simulator, avd:<name> or emulator-<port> for up."),
                    "bundleId": stringProp("Native application identifier for up."),
                    "posture": enumProp(postures, "Device posture for up or set."),
                    "manifest": stringProp("Path to faber.yaml for up."),
                    "route": stringProp("Route id for set."),
                    "routeId": stringProp("Alias for route id."),
                    "background": boolProp("Allow pressure eviction while idle."),
                    "priority": intProp("Lower numbers are evicted first.", min: -1000, max: 1000),
                    "width": intProp("Viewport width in logical pixels.", min: 100, max: 7680),
                    "height": intProp("Viewport height in logical pixels.", min: 100, max: 4320),
                    "theme": enumProp(["light", "dark"], "Appearance theme."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_app",
                "Launch, kill, or route a target through the runtime driver.",
                [
                    "op": enumProp(["launch", "kill", "route"], "App runtime operation."),
                    "target": stringProp("Target id."),
                    "manifest": stringProp("Path to faber.yaml."),
                    "url": stringProp("Explicit URL."),
                    "route": stringProp("Route path such as /inbox."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_inspect",
                "Bind @e refs, frames, and a redacted log cursor for a target.",
                [
                    "target": stringProp("Target id."),
                    "som": boolProp("Render the Set-of-Mark frame.", defaultValue: false),
                    "logs": boolProp("Include the redacted log cursor.", defaultValue: false),
                    "after": intProp("Return log lines after this sequence.", min: 0),
                    "limit": intProp("Maximum number of log lines.", min: 1, max: 200, defaultValue: 50),
                    "depth": intProp("Accessibility tree depth.", min: 1, max: 64),
                    "interactive": boolProp("Request an interactive inspection.", defaultValue: false),
                ],
                required: ["target"],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_act",
                "Dispatch one action against the latest or explicit snapshot. Never replays a lost reply.",
                [
                    "target": stringProp("Target id."),
                    "op": enumProp(["tap", "type", "key", "swipe", "scroll", "back", "wait"], "Action operation."),
                    "ref": stringProp("@eN ref from the bound snapshot."),
                    "element": stringProp("Semantic element name."),
                    "text": stringProp("Text for type."),
                    "key": stringProp("Key name."),
                    "xy": stringProp("x,y logical point."),
                    "end": stringProp("Swipe end x,y."),
                    "delta": stringProp("Scroll delta x,y."),
                    "norm": stringProp("Normalized x,y in 0...1."),
                    "durationMs": intProp("Wait or swipe duration in milliseconds.", min: 0, max: 60_000),
                    "timeoutMs": intProp("Time budget for dispatch and settling in milliseconds.", min: 100, max: 600_000, defaultValue: 5_000),
                    "snapshot": stringProp("Explicit snapshot id."),
                    "epoch": intProp("Explicit epoch.", min: 0),
                    "actionId": stringProp("Idempotency key."),
                    "expectRoute": stringProp("Route that must be observed."),
                    "thenInspect": boolProp("Inspect again after a settled action.", defaultValue: false),
                ],
                required: ["target", "op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_matrix",
                "Run declared faber.yaml matrix cells on isolated web contexts.",
                [
                    "manifest": stringProp("Path to faber.yaml."),
                    "scenarios": arrayProp("Scenario ids."),
                    "targets": arrayProp("Target ids."),
                ],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_diff",
                "Compare two PNGs with perceptual SSIM and fail closed on a fully masked frame.",
                [
                    "before": stringProp("Baseline PNG or directory."),
                    "after": stringProp("Candidate PNG or directory."),
                    "threshold": numberProp("Maximum pixel diff ratio.", min: 0.0, max: 1.0, defaultValue: 0.01),
                    "minSsim": numberProp("Minimum SSIM.", min: 0.0, max: 1.0, defaultValue: 0.95),
                    "heatmap": stringProp("Heatmap PNG path."),
                    "out": stringProp("Contact sheet PNG path."),
                    "ignore": arrayProp("Ignore regions as x,y,width,height."),
                ],
                required: ["before", "after"],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_baseline",
                "Save, check, or list a canonical visual baseline.",
                [
                    "op": enumProp(["save", "check", "list"], "Baseline operation."),
                    "image": stringProp("PNG path for save or check."),
                    "platform": enumProp(allPlatforms, "Platform name."),
                    "name": stringProp("Screen name."),
                    "theme": enumProp(["light", "dark"], "Theme variant.", defaultValue: "light"),
                    "posture": enumProp(postures, "Device posture."),
                    "dir": stringProp("Baseline store directory."),
                    "threshold": numberProp("Maximum pixel diff ratio.", min: 0.0, max: 1.0),
                    "minSsim": numberProp("Minimum SSIM.", min: 0.0, max: 1.0),
                    "heatmap": stringProp("Heatmap PNG path."),
                    "out": stringProp("Contact sheet PNG path."),
                    "ignore": arrayProp("Ignore regions as x,y,width,height."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_audit",
                "Run the executable HIG audit (requires explicit scope: target, path, manifest, bundle, inspectJson, assets: true, or rubric: true).",
                [
                    "platform": enumProp(allPlatforms, "Platform id. Defaults to web unless assets is true.", defaultValue: "web"),
                    "target": stringProp("Source path or active target id."),
                    "path": stringProp("Source path or asset directory for the icon gate."),
                    "targetPath": stringProp("Alias for source path."),
                    "manifest": stringProp("Path to faber.yaml."),
                    "assets": boolProp("Measure Dock, tray, Windows, Android, HarmonyOS, Linux, and web icons.", defaultValue: false),
                    "static": boolProp("Run static rules.", defaultValue: false),
                    "live": boolProp("Grade a live observation.", defaultValue: false),
                    "rubric": boolProp("Prepare advisory prompts for up to 12 screens.", defaultValue: false),
                    "bundle": stringProp("EvidenceBundle directory."),
                    "inspectJson": stringProp("Inspect observation JSON file."),
                    "geometryJson": stringProp("Alias for inspectJson."),
                    "image": stringProp("Matching clean PNG capture."),
                    "includeInferred": boolProp("Include non-blocking inferred findings.", defaultValue: false),
                    "strict": boolProp("Fail on measured violations.", defaultValue: false),
                    "changedOnly": boolProp("Limit to changed files.", defaultValue: false),
                    "baseline": stringProp("Ratchet baseline file."),
                    "timeoutMs": intProp("Maximum audit execution time in milliseconds.", min: 1_000, max: 120_000, defaultValue: 30_000),
                ],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_hig",
                "List, fetch, crosswalk, search, brief, learn, or promote HIG guidelines.",
                [
                    "op": enumProp(["list", "rule", "crosswalk", "search", "brief", "learn", "promote"], "HIG operation."),
                    "id": stringProp("Rule id, legacy alias, or scar id."),
                    "pattern": stringProp("Crosswalk pattern id."),
                    "query": stringProp("Search text."),
                    "platform": enumProp(allPlatforms, "Platform filter or brief/flywheel platform."),
                    "surface": stringProp("Comma-separated surface ids for brief (e.g. dock-icon,tray-icon,window-shell)."),
                    "guidelines": stringProp("Guidelines directory override for brief."),
                    "stacks": stringProp("Stacks directory override for brief."),
                    "limit": intProp("Maximum rules returned by list or search.", min: 1, max: 500, defaultValue: 50),
                    "offset": intProp("Zero-based offset for list or search pagination.", min: 0, defaultValue: 0),
                    "compact": boolProp("Return compact rule summaries (default true for list/search).", defaultValue: true),
                    "full": boolProp("Return full guideline records instead of compact summaries.", defaultValue: false),
                    "inbox": stringProp("Scar inbox directory for learn or promote."),
                    "note": stringProp("Scar description note for learn or promote."),
                    "tier": enumProp(["assets", "static"], "Rule enforcement tier for learn or promote.", defaultValue: "assets"),
                    "ruleId": stringProp("Candidate rule id for learn or promote."),
                    "bad": stringProp("Path to failing sample asset/file for learn or promote."),
                    "good": stringProp("Path to passing sample asset/file for learn or promote."),
                    "clean": stringProp("Path to clean control sample for learn or promote."),
                    "title": stringProp("Rule title for learn or promote."),
                    "citation": stringProp("Official HIG citation URL/key for learn or promote."),
                    "citationSha256": stringProp("Pinned SHA-256 of citation for learn or promote."),
                    "observedSha256": stringProp("Observed SHA-256 of citation for learn or promote."),
                    "threshold": stringProp("Numeric threshold expression for learn or promote."),
                    "since": stringProp("Minimum OS version for learn or promote."),
                    "nativeFix": stringProp("Native remediation guidance for learn or promote."),
                    "golden": stringProp("Golden example reference for learn or promote."),
                    "detect": stringProp("Detection expression for learn or promote."),
                    "confidence": enumProp(["measured", "inferred", "advisory"], "Rule confidence level for learn or promote.", defaultValue: "measured"),
                    "apply": boolProp("Write promoted rule into --rules file (promote only).", defaultValue: false),
                    "rules": stringProp("Caller-supplied rules file path for promote --apply."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_pins",
                "List, add, verify, resolve, or export Smart Pins.",
                [
                    "op": enumProp(["list", "add", "verify", "resolve", "export"], "Smart Pin operation."),
                    "project": stringProp("Project id."),
                    "session": stringProp("Session id."),
                    "target": stringProp("Target id."),
                    "platform": enumProp(allPlatforms, "Platform."),
                    "device": enumProp(["desktop", "phone"], "Device class.", defaultValue: "desktop"),
                    "screen": stringProp("Screen id."),
                    "nx": numberProp("Normalized x coordinate.", min: 0.0, max: 1.0),
                    "ny": numberProp("Normalized y coordinate.", min: 0.0, max: 1.0),
                    "note": stringProp("One-line pin note."),
                    "role": stringProp("Accessibility role for local pin node."),
                    "name": stringProp("Accessibility name for local pin node."),
                    "id": stringProp("Pin id."),
                    "state": enumProp(["still-failing", "cleared", "needs-a-look"], "Verification state."),
                    "sha": stringProp("Resolution git commit SHA."),
                    "format": enumProp(["agent-brief", "json", "markdown"], "Export format.", defaultValue: "agent-brief"),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_icon",
                "Icon Smith operations: list targets, initialize, validate, build, import-foreground, or sample-background.",
                [
                    "op": enumProp(["targets", "init", "validate", "build", "import-foreground", "sample-background"], "Icon Smith operation."),
                    "dir": stringProp("Project directory for init."),
                    "input": stringProp("Input project.json, .icon bundle, or image path."),
                    "out": stringProp("Output directory (build) or output PNG path (import-foreground/sample-background)."),
                    "name": stringProp("Display app name for init."),
                    "appId": stringProp("Bundle / application identifier for init or build."),
                    "material": enumProp(["editorial", "glass", "obsidian", "emerald", "white"], "Background preset for init.", defaultValue: "editorial"),
                    "targets": arrayProp("Export targets for build (apple, android, windows, linux, harmony, web, or all)."),
                    "appearances": arrayProp("Optional Apple appearance renders (light, dark, clear, tinted, all)."),
                    "size": intProp("Square output pixel size for import-foreground or sample-background.", min: 16, max: 4096, defaultValue: 1024),
                    "grain": numberProp("Micro-grain strength for sample-background.", min: 0.0, max: 5.0, defaultValue: 1.0),
                    "noVision": boolProp("Skip Apple Vision cutout and use deterministic flood fill.", defaultValue: false),
                    "force": boolProp("Overwrite existing files in init.", defaultValue: false),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_spec",
                "Inspect the Living Spec Registry, check SDK freshness, inspect/lock project eras, or run radar refresh.",
                [
                    "op": enumProp(["list", "inspect", "status", "lock", "check-freshness", "refresh"], "Spec operation."),
                    "platform": enumProp(allPlatforms, "Platform for spec inspect."),
                    "project": stringProp("Project directory for spec status or lock."),
                    "minMacosSdk": numberProp("Minimum macOS SDK version for check-freshness.", min: 10.0, max: 100.0, defaultValue: 26.0),
                    "due": boolProp("Only run radar refresh if interval elapsed.", defaultValue: false),
                    "force": boolProp("Force radar refresh even if interval has not elapsed.", defaultValue: false),
                    "autoPromoteSafe": boolProp("Report safe promotion candidates (report-only).", defaultValue: false),
                    "compact": boolProp("Emit compact summary for refresh (default true).", defaultValue: true),
                    "full": boolProp("Emit unbounded refresh report.", defaultValue: false),
                    "limit": intProp("Maximum list items in compact refresh output.", min: 0, max: 500, defaultValue: 20),
                    "guidelines": stringProp("Guidelines directory override for refresh."),
                    "state": stringProp("Radar state JSON path override for refresh."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
        ]
    }

    private static func callTool(name: String, arguments: [String: Any]) -> [String: Any] {
        var cliArgs: [String] = []
        switch name {
        case "faber_status":
            cliArgs = ["status", "--json"]

        case "faber_doctor":
            cliArgs = ["doctor", "--json"]
            append(&cliArgs, "--platform", arguments["platform"])
            if (arguments["deep"] as? Bool) == true { cliArgs.append("--deep") }
            if (arguments["fix"] as? Bool) == true { cliArgs.append("--fix") }

        case "faber_target":
            guard let op = arguments["op"] as? String, !op.isEmpty else {
                return mcpToolError("Missing target op.", code: "USAGE_ERROR", hint: "Provide 'op' (list, up, down, set, snapshot, restore, suspend, resume, provision, import).")
            }
            if op == "provision" || op == "import" {
                guard let platform = arguments["platform"] as? String, !platform.isEmpty else {
                    return mcpToolError("A platform is required for target \(op).", code: "USAGE_ERROR", hint: "Provide 'platform' (e.g. web, macos, linux, windows, ios, android, harmony).")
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
            guard let op = arguments["op"] as? String, !op.isEmpty else {
                return mcpToolError("Missing app op.", code: "USAGE_ERROR", hint: "Provide 'op': launch, kill, or route.")
            }
            guard ["launch", "kill", "route"].contains(op) else {
                return mcpToolError(
                    "Unsupported app op '\(op)'.",
                    code: "UNSUPPORTED_OPERATION",
                    hint: "Valid faber_app ops are: launch, kill, route. Use faber_icon(op='build') for icon artifacts."
                )
            }
            cliArgs = ["app", op, "--json"]
            append(&cliArgs, "--target", arguments["target"])
            append(&cliArgs, "--manifest", arguments["manifest"])
            append(&cliArgs, "--url", arguments["url"])
            append(&cliArgs, "--route", arguments["route"])

        case "faber_inspect":
            guard let target = arguments["target"] as? String, !target.isEmpty else {
                return mcpToolError("Missing target.", code: "USAGE_ERROR", hint: "Provide 'target' id from faber_target(op='list').")
            }
            cliArgs = ["inspect", "--target", target, "--json"]
            if (arguments["som"] as? Bool) == true { cliArgs.append("--som") }
            if (arguments["logs"] as? Bool) == true { cliArgs.append("--logs") }
            if (arguments["interactive"] as? Bool) == true { cliArgs.append("--interactive") }
            if let after = intArg(arguments["after"]) { cliArgs.append(contentsOf: ["--after", String(after)]) }
            if let limit = intArg(arguments["limit"]) { cliArgs.append(contentsOf: ["--limit", String(limit)]) }
            if let depth = intArg(arguments["depth"]) { cliArgs.append(contentsOf: ["--depth", String(depth)]) }

        case "faber_act":
            guard let target = arguments["target"] as? String, !target.isEmpty,
                  let op = arguments["op"] as? String, !op.isEmpty
            else {
                return mcpToolError("Missing target or op.", code: "USAGE_ERROR", hint: "Provide 'target' and 'op' (tap, type, key, swipe, scroll, back, wait).")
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
            guard let before = arguments["before"] as? String, !before.isEmpty,
                  let after = arguments["after"] as? String, !after.isEmpty
            else {
                return mcpToolError("Missing before and after.", code: "USAGE_ERROR", hint: "Provide both 'before' and 'after' PNG paths.")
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
            guard let op = arguments["op"] as? String, !op.isEmpty else {
                return mcpToolError("Missing baseline op.", code: "USAGE_ERROR", hint: "Provide 'op': save, check, or list.")
            }
            switch op {
            case "save", "check":
                guard let image = arguments["image"] as? String, !image.isEmpty,
                      let platform = arguments["platform"] as? String, !platform.isEmpty,
                      let bName = arguments["name"] as? String, !bName.isEmpty
                else {
                    return mcpToolError("Baseline \(op) needs image, platform, and name.", code: "USAGE_ERROR", hint: "Provide 'image', 'platform', and 'name'.")
                }
                cliArgs = ["baseline", op, image, "--platform", platform, "--name", bName, "--json"]
            case "list":
                cliArgs = ["baseline", "list", "--json"]
            default:
                return mcpToolError("Unknown baseline op '\(op)'.", code: "USAGE_ERROR", hint: "Valid ops: save, check, list.")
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
            let isAssets = (arguments["assets"] as? Bool) == true
            let isRubric = (arguments["rubric"] as? Bool) == true
            let hasExplicitScope =
                nonEmptyString(arguments["path"]) != nil ||
                nonEmptyString(arguments["targetPath"]) != nil ||
                nonEmptyString(arguments["target"]) != nil ||
                nonEmptyString(arguments["manifest"]) != nil ||
                nonEmptyString(arguments["bundle"]) != nil ||
                nonEmptyString(arguments["inspectJson"]) != nil ||
                nonEmptyString(arguments["geometryJson"]) != nil ||
                nonEmptyString(arguments["image"]) != nil

            guard isAssets || isRubric || hasExplicitScope else {
                return mcpToolError(
                    "faber_audit requires an explicit scope to prevent unbounded workspace scans.",
                    code: "USAGE_ERROR",
                    hint: "Provide at least one of: path, target, manifest, bundle, inspectJson, or set assets: true / rubric: true.",
                    retryable: false,
                    exitCode: 2
                )
            }

            if isAssets {
                guard let assetPath = nonEmptyString(arguments["path"] ?? arguments["targetPath"] ?? arguments["target"]) else {
                    return mcpToolError(
                        "faber_audit(assets: true) requires 'path'.",
                        code: "USAGE_ERROR",
                        hint: "Provide 'path' pointing to the icon/asset directory to audit."
                    )
                }
                cliArgs = ["audit", "--assets", "--json", "--path", assetPath]
                append(&cliArgs, "--platform", arguments["platform"])
            } else {
                cliArgs = ["audit", "--json"]
                if (arguments["static"] as? Bool) == true { cliArgs.append("--static") }
                if (arguments["live"] as? Bool) == true { cliArgs.append("--live") }
                if isRubric { cliArgs.append("--rubric") }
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
            let timeoutMs = min(120_000, max(1_000, intArg(arguments["timeoutMs"]) ?? 30_000))
            return runBoundedCLI(arguments: cliArgs, timeoutMs: timeoutMs, toolName: name)

        case "faber_hig":
            guard let op = arguments["op"] as? String, !op.isEmpty else {
                return mcpToolError("Missing hig op.", code: "USAGE_ERROR", hint: "Provide 'op': list, rule, crosswalk, search, brief, learn, or promote.")
            }
            switch op {
            case "brief":
                cliArgs = ["hig", "brief", "--json"]
                append(&cliArgs, "--platform", arguments["platform"])
                append(&cliArgs, "--surface", arguments["surface"])
                append(&cliArgs, "--guidelines", arguments["guidelines"])
                append(&cliArgs, "--stacks", arguments["stacks"])
            case "learn", "promote":
                cliArgs = ["hig", op, "--json"]
                append(&cliArgs, "--id", arguments["id"])
                append(&cliArgs, "--inbox", arguments["inbox"])
                append(&cliArgs, "--platform", arguments["platform"])
                append(&cliArgs, "--note", arguments["note"])
                append(&cliArgs, "--tier", arguments["tier"])
                append(&cliArgs, "--rule-id", arguments["ruleId"])
                append(&cliArgs, "--bad", arguments["bad"])
                append(&cliArgs, "--good", arguments["good"])
                append(&cliArgs, "--clean", arguments["clean"])
                append(&cliArgs, "--title", arguments["title"])
                append(&cliArgs, "--citation", arguments["citation"])
                append(&cliArgs, "--citation-sha256", arguments["citationSha256"])
                append(&cliArgs, "--observed-sha256", arguments["observedSha256"])
                append(&cliArgs, "--threshold", arguments["threshold"])
                append(&cliArgs, "--since", arguments["since"])
                append(&cliArgs, "--native-fix", arguments["nativeFix"])
                append(&cliArgs, "--golden", arguments["golden"])
                append(&cliArgs, "--detect", arguments["detect"])
                append(&cliArgs, "--confidence", arguments["confidence"])
                if op == "promote" {
                    if (arguments["apply"] as? Bool) == true { cliArgs.append("--apply") }
                    append(&cliArgs, "--rules", arguments["rules"])
                }
            case "list", "search":
                cliArgs = ["hig", op, "--json"]
                if op == "search", let query = arguments["query"] as? String { cliArgs.append(query) }
                append(&cliArgs, "--platform", arguments["platform"])
                if let limit = intArg(arguments["limit"]) { cliArgs.append(contentsOf: ["--limit", String(limit)]) }
                if let offset = intArg(arguments["offset"]) { cliArgs.append(contentsOf: ["--offset", String(offset)]) }
                if (arguments["full"] as? Bool) == true || (arguments["compact"] as? Bool) == false {
                    cliArgs.append("--full")
                } else {
                    cliArgs.append("--compact")
                }
            case "rule":
                cliArgs = ["hig", "rule", "--json"]
                if let id = arguments["id"] as? String { cliArgs.append(id) }
                append(&cliArgs, "--platform", arguments["platform"])
            case "crosswalk":
                cliArgs = ["hig", "crosswalk", "--json"]
                if let pattern = arguments["pattern"] as? String { cliArgs.append(pattern) }
            default:
                return mcpToolError("Unknown hig op '\(op)'.", code: "USAGE_ERROR", hint: "Valid ops: list, rule, crosswalk, search, brief, learn, promote.")
            }

        case "faber_pins":
            guard let op = arguments["op"] as? String, !op.isEmpty else {
                return mcpToolError("Missing pins op.", code: "USAGE_ERROR", hint: "Provide 'op': list, add, verify, resolve, or export.")
            }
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

        case "faber_icon":
            guard let op = arguments["op"] as? String, !op.isEmpty else {
                return mcpToolError("Missing icon op.", code: "USAGE_ERROR", hint: "Provide 'op': targets, init, validate, build, import-foreground, or sample-background.")
            }
            switch op {
            case "targets":
                cliArgs = ["targets", "--json"]
            case "init":
                guard let dir = nonEmptyString(arguments["dir"] ?? arguments["out"]) else {
                    return mcpToolError("faber_icon(op='init') requires 'dir'.", code: "USAGE_ERROR", hint: "Provide 'dir' for the new icon project directory.")
                }
                cliArgs = ["init", dir, "--json"]
                append(&cliArgs, "--name", arguments["name"])
                append(&cliArgs, "--material", arguments["material"])
                append(&cliArgs, "--app-id", arguments["appId"])
                if (arguments["force"] as? Bool) == true { cliArgs.append("--force") }
            case "validate":
                guard let input = nonEmptyString(arguments["input"]) else {
                    return mcpToolError("faber_icon(op='validate') requires 'input'.", code: "USAGE_ERROR", hint: "Provide 'input' path to faber.json or .icon bundle.")
                }
                cliArgs = ["validate", input, "--json"]
            case "build":
                guard let input = nonEmptyString(arguments["input"]),
                      let out = nonEmptyString(arguments["out"])
                else {
                    return mcpToolError("faber_icon(op='build') requires 'input' and 'out'.", code: "USAGE_ERROR", hint: "Provide 'input' (project.json/.icon) and 'out' directory.")
                }
                cliArgs = ["build", input, "--out", out, "--json"]
                if let targets = arguments["targets"] as? [String], !targets.isEmpty {
                    cliArgs.append(contentsOf: ["--targets", targets.joined(separator: ",")])
                }
                if let appearances = arguments["appearances"] as? [String], !appearances.isEmpty {
                    cliArgs.append(contentsOf: ["--appearance", appearances.joined(separator: ",")])
                }
                append(&cliArgs, "--app-id", arguments["appId"])
            case "import-foreground":
                guard let input = nonEmptyString(arguments["input"]),
                      let out = nonEmptyString(arguments["out"])
                else {
                    return mcpToolError("faber_icon(op='import-foreground') requires 'input' and 'out'.", code: "USAGE_ERROR", hint: "Provide 'input' image path and 'out' PNG path.")
                }
                cliArgs = ["import-foreground", input, "--out", out, "--json"]
                if let size = intArg(arguments["size"]) { cliArgs.append(contentsOf: ["--size", String(size)]) }
                if (arguments["noVision"] as? Bool) == true { cliArgs.append("--no-vision") }
            case "sample-background":
                guard let input = nonEmptyString(arguments["input"]),
                      let out = nonEmptyString(arguments["out"])
                else {
                    return mcpToolError("faber_icon(op='sample-background') requires 'input' and 'out'.", code: "USAGE_ERROR", hint: "Provide 'input' image path and 'out' PNG path.")
                }
                cliArgs = ["sample-background", input, "--out", out, "--json"]
                if let size = intArg(arguments["size"]) { cliArgs.append(contentsOf: ["--size", String(size)]) }
                if let grain = numberArg(arguments["grain"]) { cliArgs.append(contentsOf: ["--grain", String(grain)]) }
            default:
                return mcpToolError("Unknown icon op '\(op)'.", code: "USAGE_ERROR", hint: "Valid ops: targets, init, validate, build, import-foreground, sample-background.")
            }

        case "faber_spec":
            guard let op = arguments["op"] as? String, !op.isEmpty else {
                return mcpToolError("Missing spec op.", code: "USAGE_ERROR", hint: "Provide 'op': list, inspect, status, lock, check-freshness, or refresh.")
            }
            switch op {
            case "list":
                cliArgs = ["spec", "list", "--json"]
            case "inspect":
                guard let platform = nonEmptyString(arguments["platform"]) else {
                    return mcpToolError("faber_spec(op='inspect') requires 'platform'.", code: "USAGE_ERROR", hint: "Provide 'platform' (macos, ios, android, windows, linux, harmony, web).")
                }
                cliArgs = ["spec", "inspect", platform, "--json"]
            case "status", "lock":
                cliArgs = ["spec", op, "--json"]
                append(&cliArgs, "--project", arguments["project"])
            case "check-freshness":
                cliArgs = ["spec", "check-freshness", "--json"]
                if let minSDK = numberArg(arguments["minMacosSdk"]) {
                    cliArgs.append(contentsOf: ["--min-macos-sdk", String(minSDK)])
                }
            case "refresh":
                cliArgs = ["spec", "refresh", "--json"]
                if (arguments["due"] as? Bool) == true { cliArgs.append("--due") }
                if (arguments["force"] as? Bool) == true { cliArgs.append("--force") }
                if (arguments["autoPromoteSafe"] as? Bool) == true { cliArgs.append("--auto-promote-safe") }
                if (arguments["full"] as? Bool) == true || (arguments["compact"] as? Bool) == false {
                    cliArgs.append("--full")
                } else {
                    cliArgs.append("--compact")
                }
                if let limit = intArg(arguments["limit"]) { cliArgs.append(contentsOf: ["--limit", String(limit)]) }
                append(&cliArgs, "--guidelines", arguments["guidelines"])
                append(&cliArgs, "--state", arguments["state"])
            default:
                return mcpToolError("Unknown spec op '\(op)'.", code: "USAGE_ERROR", hint: "Valid ops: list, inspect, status, lock, check-freshness, refresh.")
            }

        default:
            return mcpToolError(
                "Unknown tool '\(name)'.",
                code: "UNKNOWN_TOOL",
                hint: "Call tools/list to inspect the \(orthogonalToolNames.count) available Faber MCP tools."
            )
        }
        return toolResult(CLIRunner.run(arguments: cliArgs))
    }

    private static func runBoundedCLI(arguments: [String], timeoutMs: Int, toolName: String) -> [String: Any] {
        let semaphore = DispatchSemaphore(value: 0)
        final class OutputBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: CLIOutput?
            func set(_ output: CLIOutput) { lock.lock(); value = output; lock.unlock() }
            func get() -> CLIOutput? { lock.lock(); defer { lock.unlock() }; return value }
        }
        let box = OutputBox()
        DispatchQueue.global(qos: .userInitiated).async {
            box.set(CLIRunner.run(arguments: arguments))
            semaphore.signal()
        }
        let waitResult = semaphore.wait(timeout: .now() + .milliseconds(timeoutMs))
        if waitResult == .timedOut {
            return mcpToolError(
                "\(toolName) timed out after \(timeoutMs)ms.",
                code: "TIMEOUT",
                hint: "Narrow the audit scope with a specific path/file, enable changedOnly: true, or increase timeoutMs.",
                retryable: true,
                exitCode: 3
            )
        }
        guard let output = box.get() else {
            return mcpToolError("\(toolName) produced no output.", code: "RUNTIME_ERROR", retryable: true, exitCode: 1)
        }
        return toolResult(output)
    }

    private static func toolResult(_ output: CLIOutput) -> [String: Any] {
        let text = !output.stdout.isEmpty ? output.stdout.trimmingCharacters(in: .newlines) : output.stderr.trimmingCharacters(in: .newlines)
        if output.exitCode != 0 {
            if let data = text.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) is [String: Any]
            {
                return [
                    "content": [["type": "text", "text": text]],
                    "isError": true,
                ]
            }
            return mcpToolError(
                text.isEmpty ? "Command exited with status \(output.exitCode)." : text,
                code: output.exitCode == 2 ? "USAGE_ERROR" : (output.exitCode == 3 ? "INFRA_UNAVAILABLE" : "RUNTIME_ERROR"),
                retryable: output.exitCode == 3,
                exitCode: output.exitCode
            )
        }
        return [
            "content": [["type": "text", "text": text]],
            "isError": false,
        ]
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func append(_ args: inout [String], _ flag: String, _ value: Any?) {
        guard let text = value as? String, !text.isEmpty else { return }
        args.append(contentsOf: [flag, text])
    }

    private static func tool(
        _ name: String,
        _ description: String,
        _ properties: [String: Any],
        required: [String] = [],
        annotations: [String: Any]
    ) -> [String: Any] {
        var schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "additionalProperties": false,
        ]
        if !required.isEmpty { schema["required"] = required }
        return [
            "name": name,
            "description": description,
            "inputSchema": schema,
            "annotations": annotations,
        ]
    }

    private static func annotations(
        readOnly: Bool,
        idempotent: Bool,
        destructive: Bool,
        openWorld: Bool = false
    ) -> [String: Any] {
        [
            "readOnlyHint": readOnly,
            "idempotentHint": idempotent,
            "destructiveHint": destructive,
            "openWorldHint": openWorld,
        ]
    }

    private static func stringProp(_ description: String, defaultValue: String? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "string", "description": description]
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func enumProp(_ values: [String], _ description: String, defaultValue: String? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "string", "enum": values, "description": description]
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func boolProp(_ description: String, defaultValue: Bool? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "boolean", "description": description]
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func intProp(_ description: String, min: Int? = nil, max: Int? = nil, defaultValue: Int? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "integer", "description": description]
        if let min { prop["minimum"] = min }
        if let max { prop["maximum"] = max }
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func numberProp(_ description: String, min: Double? = nil, max: Double? = nil, defaultValue: Double? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "number", "description": description]
        if let min { prop["minimum"] = min }
        if let max { prop["maximum"] = max }
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func arrayProp(_ description: String) -> [String: Any] {
        ["type": "array", "items": ["type": "string"], "description": description]
    }

    private static func mcpToolError(
        _ message: String,
        code: String = "USAGE_ERROR",
        hint: String? = nil,
        retryable: Bool = false,
        exitCode: Int32 = 2
    ) -> [String: Any] {
        let receipt = CLIErrorReceipt.make(
            message: message,
            exitCode: exitCode,
            code: code,
            hint: hint,
            retryable: retryable
        )
        let text = (try? CLIRunner.encodeJSON(receipt)) ?? #"{"ok":false,"error":{"code":"RUNTIME_ERROR","message":"Encoding failed","hint":"Retry","retryable":false},"exitCode":1}"#
        return [
            "content": [
                [
                    "type": "text",
                    "text": text,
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
