import FaberProtocol
import Foundation

/// Executes multi-step `faber_act(steps: [...])` macro sequences in ONE MCP tool call.
/// Reuses resolved target/session state, chains epoch & snapshot IDs across steps,
/// keeps intermediate snapshots strictly in memory when `returnOnlyFinal: true`,
/// and never retries an `OUTCOME_UNKNOWN` action.
enum MCPBatchRunner {
    static let validStepOps: Set<String> = [
        "tap", "type", "key", "swipe", "scroll", "back", "wait", "wait_for", "assert", "inspect",
    ]

    typealias StepExecutor = @Sendable (_ toolName: String, _ arguments: [String: Any]) -> [String: Any]

    static func run(
        target: String,
        steps: [[String: Any]],
        mode: String,
        returnOnlyFinal: Bool,
        extract: [String],
        stopOnError: Bool,
        includeStructuredContent: Bool,
        executeTool: StepExecutor = { name, args in
            MCPServer.callTool(name: name, arguments: args, includeStructuredContent: false)
        }
    ) -> [String: Any] {
        guard !steps.isEmpty else {
            return MCPTransport.mcpToolError(
                "faber_act 'steps' must contain at least one step.",
                code: "USAGE_ERROR",
                hint: "Provide an array of step objects, each with an 'op' field.",
                exitCode: 2,
                includeStructuredContent: includeStructuredContent
            )
        }
        guard steps.count <= 64 else {
            return MCPTransport.mcpToolError(
                "faber_act 'steps' exceeds maximum of 64 steps per batch.",
                code: "USAGE_ERROR",
                hint: "Split long flows into batches of <= 64 steps.",
                exitCode: 2,
                includeStructuredContent: includeStructuredContent
            )
        }

        // Invalidate stale cached reads immediately since a batch may mutate UI state.
        MCPReadCache.shared.invalidate(scope: "inspect:\(target)")

        var currentEpoch: UInt64?
        var currentSnapshot: String?
        var lastObservation: [String: Any]?
        var summaries: [[String: Any]] = []
        var allOK = true
        var haltedReason: String?
        let batchStart = ContinuousClock.now

        for (index, step) in steps.enumerated() {
            guard let op = MCPTransport.nonEmptyString(step["op"]) else {
                let errMsg = "Step \(index) is missing 'op'."
                summaries.append(["index": index, "op": "unknown", "ok": false, "error": errMsg])
                allOK = false
                haltedReason = errMsg
                if stopOnError { break }
                continue
            }
            guard validStepOps.contains(op) else {
                let errMsg = "Step \(index) has unsupported op '\(op)'."
                summaries.append(["index": index, "op": op, "ok": false, "error": errMsg])
                allOK = false
                haltedReason = errMsg
                if stopOnError { break }
                continue
            }

            let stepStart = ContinuousClock.now
            let stepMode = MCPTransport.nonEmptyString(step["mode"]) ?? mode

            if op == "inspect" {
                var args: [String: Any] = [
                    "target": target,
                    "mode": stepMode,
                    "includeImage": (step["includeImage"] as? Bool) ?? false,
                    "cacheTtlMs": 0,
                ]
                for key in ["som", "logs", "after", "depth", "limit", "interactive", "sinceSnapshot", "imageFormat", "scale", "roi"] {
                    if let val = step[key] { args[key] = val }
                }
                let result = executeTool("faber_inspect", args)
                let parsed = parseJSONPayload(from: result)
                let isError = (result["isError"] as? Bool) == true
                if !isError, let parsed {
                    if let e = (parsed["epoch"] as? NSNumber)?.uint64Value { currentEpoch = e }
                    if let s = parsed["snapshot"] as? String { currentSnapshot = s }
                    lastObservation = parsed
                }
                var summary: [String: Any] = [
                    "index": index,
                    "op": op,
                    "ok": !isError,
                    "durationMs": elapsedMs(since: stepStart),
                ]
                if let route = parsed?["routeObserved"] as? String { summary["routeObserved"] = route }
                if let snap = parsed?["snapshot"] as? String { summary["snapshot"] = snap }
                if isError {
                    summary["error"] = errorMessage(from: parsed, fallback: "inspect failed")
                    allOK = false
                    haltedReason = summary["error"] as? String
                }
                if !returnOnlyFinal, let parsed {
                    summary["observation"] = parsed
                }
                summaries.append(summary)
                if isError && stopOnError { break }
                continue
            }

            if op == "wait_for" {
                let hasPredicate = ["expectRoute", "ref", "element", "text"].contains { MCPTransport.nonEmptyString(step[$0]) != nil }
                guard hasPredicate else {
                    let msg = "wait_for step \(index) requires at least one of: expectRoute, ref, element, text."
                    summaries.append(["index": index, "op": op, "ok": false, "error": msg, "durationMs": elapsedMs(since: stepStart)])
                    allOK = false
                    haltedReason = msg
                    if stopOnError { break }
                    continue
                }
                let timeoutMs = min(60_000, max(100, MCPTransport.intArg(step["timeoutMs"]) ?? 5_000))
                let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
                var matched = false
                var lastErr: String?
                while true {
                    let result = executeTool("faber_inspect", [
                        "target": target,
                        "mode": "fast",
                        "includeImage": false,
                        "cacheTtlMs": 0,
                    ])
                    let parsed = parseJSONPayload(from: result)
                    if (result["isError"] as? Bool) == true {
                        lastErr = errorMessage(from: parsed, fallback: "wait_for inspect failed")
                    } else if let parsed {
                        // Clear prior transient errors once a live probe succeeds.
                        lastErr = nil
                        if let e = (parsed["epoch"] as? NSNumber)?.uint64Value { currentEpoch = e }
                        if let s = parsed["snapshot"] as? String { currentSnapshot = s }
                        lastObservation = parsed
                        if matchesWaitPredicate(step: step, observation: parsed) {
                            matched = true
                            break
                        }
                    }
                    let remaining = ContinuousClock.now.duration(to: deadline)
                    if remaining <= .zero { break }
                    Thread.sleep(forTimeInterval: 0.05)
                }
                var summary: [String: Any] = [
                    "index": index,
                    "op": op,
                    "ok": matched,
                    "durationMs": elapsedMs(since: stepStart),
                ]
                if let route = lastObservation?["routeObserved"] as? String { summary["routeObserved"] = route }
                if !matched {
                    let msg = lastErr ?? "wait_for condition timed out after \(timeoutMs)ms."
                    summary["error"] = msg
                    allOK = false
                    haltedReason = msg
                }
                summaries.append(summary)
                if !matched && stopOnError { break }
                continue
            }

            if op == "assert" {
                if lastObservation == nil {
                    let res = executeTool("faber_inspect", [
                        "target": target,
                        "mode": "fast",
                        "includeImage": false,
                        "cacheTtlMs": 0,
                    ])
                    let parsed = parseJSONPayload(from: res)
                    if (res["isError"] as? Bool) != true, let parsed {
                        if let e = (parsed["epoch"] as? NSNumber)?.uint64Value { currentEpoch = e }
                        if let s = parsed["snapshot"] as? String { currentSnapshot = s }
                        lastObservation = parsed
                    }
                }
                let assertion = evaluateAssertion(step: step, observation: lastObservation)
                var summary: [String: Any] = [
                    "index": index,
                    "op": op,
                    "ok": assertion.passed,
                    "detail": assertion.detail,
                    "durationMs": elapsedMs(since: stepStart),
                ]
                if !assertion.passed {
                    summary["error"] = assertion.detail
                    allOK = false
                    haltedReason = assertion.detail
                }
                summaries.append(summary)
                if !assertion.passed && stopOnError { break }
                continue
            }

            // Action step (tap, type, key, swipe, scroll, back, wait)
            var args: [String: Any] = [
                "target": target,
                "op": op,
                "mode": stepMode,
            ]
            for key in ["ref", "element", "text", "key", "xy", "end", "delta", "norm", "durationMs", "timeoutMs", "expectRoute"] {
                if let val = step[key] { args[key] = val }
            }
            if let snap = MCPTransport.nonEmptyString(step["snapshot"]) ?? currentSnapshot {
                args["snapshot"] = snap
            }
            if let epoch = MCPTransport.uint64Arg(step["epoch"]) ?? currentEpoch {
                args["epoch"] = epoch
            }
            if let actionId = MCPTransport.nonEmptyString(step["actionId"]) {
                args["actionId"] = actionId
            }
            let isLastStep = (index == steps.count - 1)
            let wantsThenInspect = (step["thenInspect"] as? Bool) ?? (isLastStep && stepMode == "evidence")
            if wantsThenInspect {
                args["thenInspect"] = true
            }

            let result = executeTool("faber_act", args)
            let parsed = parseJSONPayload(from: result)
            let isError = (result["isError"] as? Bool) == true
            var summary: [String: Any] = [
                "index": index,
                "op": op,
                "ok": !isError,
                "durationMs": elapsedMs(since: stepStart),
            ]
            if let parsed {
                if let effect = parsed["effect"] as? String { summary["effect"] = effect }
                if let settle = parsed["settle"] as? String { summary["settle"] = settle }
                if let route = parsed["routeObserved"] as? String { summary["routeObserved"] = route }
                if let obs = parsed["observation"] as? [String: Any] {
                    if let e = (obs["epoch"] as? NSNumber)?.uint64Value { currentEpoch = e }
                    if let s = obs["snapshot"] as? String { currentSnapshot = s }
                    lastObservation = obs
                    if !returnOnlyFinal {
                        summary["observation"] = obs
                    }
                } else {
                    // Action mutated the UI without returning a fresh observation: clear prior snapshot/observation
                    // so subsequent assert/tap/final never operate on pre-action state.
                    currentSnapshot = nil
                    currentEpoch = nil
                    lastObservation = nil
                }
                if let code = parsed["code"] as? String {
                    summary["code"] = code
                    if code == "STALE_REF" {
                        currentSnapshot = nil
                        currentEpoch = nil
                        lastObservation = nil
                        MCPSessionCache.shared.invalidate(targetOrSession: target)
                    }
                }
            }
            if isError {
                let errText = errorMessage(from: parsed, fallback: "action failed")
                summary["error"] = errText
                if errText.contains("Unknown session") || errText.contains("Session stopped") || errText.contains("No active daemon session") {
                    currentSnapshot = nil
                    currentEpoch = nil
                    lastObservation = nil
                    MCPSessionCache.shared.invalidate(targetOrSession: target)
                }
                allOK = false
                haltedReason = errText
            }
            summaries.append(summary)
            if isError && stopOnError { break }
            // Never continue automatically after OUTCOME_UNKNOWN.
            if (parsed?["code"] as? String) == "OUTCOME_UNKNOWN" { break }
        }

        // Invalidate cached reads after batch finishes so subsequent inspect sees latest state.
        MCPReadCache.shared.invalidate(scope: "inspect:\(target)")

        var payload: [String: Any] = [
            "ok": allOK,
            "mode": mode,
            "target": target,
            "stepCount": steps.count,
            "executedCount": summaries.count,
            "returnOnlyFinal": returnOnlyFinal,
            "durationMs": elapsedMs(since: batchStart),
            "steps": summaries,
        ]
        if let haltedReason {
            payload["error"] = stopOnError ? haltedReason : "One or more batch steps failed: \(haltedReason)"
        }
        if let currentSnapshot {
            payload["snapshot"] = currentSnapshot
        }
        if let currentEpoch {
            payload["epoch"] = currentEpoch
        }
        if !extract.isEmpty {
            payload["extracted"] = project(extract: extract, observation: lastObservation)
        } else if let lastObservation {
            payload["final"] = lastObservation
        }

        let jsonData = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
        let text = String(decoding: jsonData, as: UTF8.self)
        var envelope: [String: Any] = [
            "content": [["type": "text", "text": text]],
            "isError": !allOK,
        ]
        if includeStructuredContent {
            envelope["structuredContent"] = payload
        }
        return envelope
    }

    static func matchesWaitPredicate(step: [String: Any], observation: [String: Any]) -> Bool {
        if let expectRoute = MCPTransport.nonEmptyString(step["expectRoute"]) {
            guard let observed = observation["routeObserved"] as? String, observed == expectRoute else {
                return false
            }
        }
        let nodes = (observation["nodes"] as? [[String: Any]]) ?? []
        if let ref = MCPTransport.nonEmptyString(step["ref"]) {
            guard nodes.contains(where: { ($0["ref"] as? String) == ref && ($0["visible"] as? Bool) != false }) else {
                return false
            }
        }
        if let element = MCPTransport.nonEmptyString(step["element"]) {
            let lower = element.lowercased()
            guard nodes.contains(where: { node in
                let name = (node["name"] as? String ?? "").lowercased()
                let nativeId = (node["nativeId"] as? String ?? "").lowercased()
                return (name == lower || nativeId == lower) && (node["visible"] as? Bool) != false
            }) else {
                return false
            }
        }
        if let text = MCPTransport.nonEmptyString(step["text"]) {
            let lower = text.lowercased()
            guard nodes.contains(where: { node in
                let nodeText = (node["text"] as? String ?? "").lowercased()
                let name = (node["name"] as? String ?? "").lowercased()
                return (nodeText.contains(lower) || name.contains(lower)) && (node["visible"] as? Bool) != false
            }) else {
                return false
            }
        }
        return true
    }

    static func evaluateAssertion(step: [String: Any], observation: [String: Any]?) -> (passed: Bool, detail: String) {
        guard let observation else {
            return (false, "No observation available for assertion.")
        }
        if let expectRoute = MCPTransport.nonEmptyString(step["expectRoute"]) {
            let actual = observation["routeObserved"] as? String
            let ok = actual == expectRoute
            return (ok, ok ? "route == '\(expectRoute)'" : "Expected route '\(expectRoute)', got '\(actual ?? "nil")'.")
        }
        guard let expr = MCPTransport.nonEmptyString(step["expression"]) else {
            let matched = matchesWaitPredicate(step: step, observation: observation)
            return (matched, matched ? "Predicate matched." : "Predicate did not match observation.")
        }
        if expr.hasPrefix("route==") || expr.hasPrefix("route ==") {
            let rhs = expr.components(separatedBy: "==").dropFirst().joined(separator: "==").trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            let actual = observation["routeObserved"] as? String
            let ok = actual == rhs
            return (ok, ok ? "\(expr) passed" : "Expected route '\(rhs)', got '\(actual ?? "nil")'.")
        }
        if expr.hasPrefix("contains:") {
            let needle = String(expr.dropFirst("contains:".count)).trimmingCharacters(in: .whitespaces).lowercased()
            let nodes = (observation["nodes"] as? [[String: Any]]) ?? []
            let found = nodes.contains {
                (($0["text"] as? String ?? "").lowercased().contains(needle)) ||
                (($0["name"] as? String ?? "").lowercased().contains(needle))
            }
            return (found, found ? "Found text '\(needle)'." : "Text '\(needle)' not present in observation.")
        }
        if expr.hasPrefix("visible:") {
            let target = String(expr.dropFirst("visible:".count)).trimmingCharacters(in: .whitespaces)
            let ok = matchesWaitPredicate(step: ["ref": target], observation: observation) ||
                matchesWaitPredicate(step: ["element": target], observation: observation)
            return (ok, ok ? "'\(target)' is visible." : "'\(target)' is not visible.")
        }
        let ok = matchesWaitPredicate(step: ["text": expr], observation: observation)
        return (ok, ok ? "Matched '\(expr)'." : "Assertion '\(expr)' did not match observation.")
    }

    static func project(extract: [String], observation: [String: Any]?) -> [String: Any] {
        guard let observation else { return [:] }
        var out: [String: Any] = [:]
        let nodes = (observation["nodes"] as? [[String: Any]]) ?? []
        for selector in extract {
            if selector == "route" {
                out["routeObserved"] = observation["routeObserved"] ?? NSNull()
            } else if selector == "snapshot" {
                out["snapshot"] = observation["snapshot"] ?? NSNull()
            } else if selector == "refs" {
                out["refs"] = nodes.compactMap { node -> [String: Any]? in
                    guard let ref = node["ref"] as? String else { return nil }
                    return [
                        "ref": ref,
                        "role": node["role"] as? String ?? "",
                        "name": node["name"] as? String ?? "",
                    ]
                }
            } else if selector == "text" {
                out["text"] = nodes.compactMap { node -> String? in
                    let t = (node["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (t?.isEmpty == false) ? t : nil
                }
            } else if selector.hasPrefix("node:") {
                let ref = String(selector.dropFirst("node:".count))
                if let found = nodes.first(where: { ($0["ref"] as? String) == ref }) {
                    out[selector] = found
                }
            } else if let direct = observation[selector] {
                out[selector] = direct
            }
        }
        return out
    }

    private static func parseJSONPayload(from result: [String: Any]) -> [String: Any]? {
        guard let content = result["content"] as? [[String: Any]],
              let text = content.first?["text"] as? String,
              let data = text.data(using: .utf8)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func errorMessage(from parsed: [String: Any]?, fallback: String) -> String {
        if let msg = parsed?["message"] as? String, !msg.isEmpty { return msg }
        if let err = parsed?["error"] as? [String: Any], let msg = err["message"] as? String, !msg.isEmpty { return msg }
        if let err = parsed?["error"] as? String, !err.isEmpty { return err }
        return fallback
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = start.duration(to: .now)
        return max(0, Int(d.components.seconds * 1000) + Int(d.components.attoseconds / 1_000_000_000_000_000))
    }
}
