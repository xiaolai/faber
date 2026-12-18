import FaberConformance
import Foundation

public struct LiveFlowAssertionResult: Codable, Equatable, Hashable, Sendable {
    public let expression: String
    public let passed: Bool
    public let detail: String
    public let effect: String?

    public init(expression: String, passed: Bool, detail: String, effect: String? = nil) {
        self.effect = effect
        self.expression = expression
        self.passed = passed
        self.detail = detail
    }
}

public struct LiveFlowStepReceipt: Codable, Equatable, Hashable, Sendable {
    public let stepIndex: Int
    public let fromRoute: String
    public let action: String
    public let toRoute: String
    public let assertions: [String]
    public let ok: Bool
    public let detail: String
    public let screenshotPath: String?
    public let commands: [String]
    public let assertionResults: [LiveFlowAssertionResult]?
    public let observedRoute: String?
    public let effect: String?
    public let visualGrade: GraderReceipt?

    public init(
        stepIndex: Int,
        fromRoute: String,
        action: String,
        toRoute: String,
        assertions: [String],
        ok: Bool,
        detail: String,
        screenshotPath: String?,
        commands: [String],
        assertionResults: [LiveFlowAssertionResult]? = nil,
        observedRoute: String? = nil,
        visualGrade: GraderReceipt? = nil
    ) {
        self.stepIndex = stepIndex
        self.fromRoute = fromRoute
        self.action = action
        self.toRoute = toRoute
        self.assertions = assertions
        self.ok = ok
        self.detail = detail
        self.screenshotPath = screenshotPath
        self.commands = commands
        self.assertionResults = assertionResults
        self.observedRoute = observedRoute
        self.effect = assertionResults?.compactMap(\.effect).first
        self.visualGrade = visualGrade
    }
}

public struct LiveFlowReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let flowId: String
    public let flowTitle: String
    public let platform: LivePlatform
    public let outputDirectory: String
    public let steps: [LiveFlowStepReceipt]
    public let errors: [String]

    public init(
        ok: Bool,
        flowId: String,
        flowTitle: String,
        platform: LivePlatform,
        outputDirectory: String,
        steps: [LiveFlowStepReceipt],
        errors: [String]
    ) {
        self.ok = ok
        self.flowId = flowId
        self.flowTitle = flowTitle
        self.platform = platform
        self.outputDirectory = outputDirectory
        self.steps = steps
        self.errors = errors
    }
}

public struct FlowAssertionContext: Sendable {
    public let platform: LivePlatform
    public let fromRoute: String
    public let toRoute: String
    public let actionKind: RouteFlowActionKind
    public let session: LiveSession
    public let theme: LiveTheme?
    public let screenshotPath: String
    public let captureBytes: Int
    public let visualGrade: GraderReceipt?
    public let windowsAXTree: WindowsAXTreeReceipt?
    public let facts: [String: String]

    var observedRoute: String? {
        let value = facts["observedRoute"] ?? session.metadata["observedRoute"]
        guard let route = value?.trimmingCharacters(in: .whitespacesAndNewlines), !route.isEmpty else { return nil }
        return route
    }

    public init(
        platform: LivePlatform,
        fromRoute: String,
        toRoute: String,
        actionKind: RouteFlowActionKind,
        session: LiveSession,
        theme: LiveTheme?,
        screenshotPath: String,
        captureBytes: Int,
        visualGrade: GraderReceipt? = nil,
        windowsAXTree: WindowsAXTreeReceipt? = nil,
        facts: [String: String] = [:]
    ) {
        self.platform = platform
        self.fromRoute = fromRoute
        self.toRoute = toRoute
        self.actionKind = actionKind
        self.session = session
        self.theme = theme
        self.screenshotPath = screenshotPath
        self.captureBytes = captureBytes
        self.visualGrade = visualGrade
        self.windowsAXTree = windowsAXTree
        self.facts = facts
    }
}

/// Executes declarative multi-step `RouteFlowDefinition` runs and evaluates flow assertions.
public struct LiveFlowRunner: Sendable {
    public let registry: LiveRunnerRegistry
    public let sessionStore: LiveSessionStore
    public let liveWallStateStore: LiveWallStateStore
    public let grader: GraderBridge

    public init(
        registry: LiveRunnerRegistry,
        sessionStore: LiveSessionStore,
        liveWallStateStore: LiveWallStateStore,
        grader: GraderBridge
    ) {
        self.registry = registry
        self.sessionStore = sessionStore
        self.liveWallStateStore = liveWallStateStore
        self.grader = grader
    }

    public func runFlow(
        manifest: RouteManifest,
        flowId: String,
        platform: LivePlatform,
        outputDirectory: URL,
        theme: LiveTheme? = nil,
        host: String? = nil,
        device: String? = nil,
        bundleId: String? = nil,
        settleMs: Int? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        repoPath: String? = nil,
        allowHostWindow: Bool = false,
        verifyVisual: Bool = false,
        assertionFacts: [String: String] = [:],
        sessionId: String? = nil,
        source: String = "cli",
        navigate: (RouteManifest, String, LivePlatform, LiveTheme?, String?, String?, String?, Int?, String?, String?, String?, Bool, String?, String) throws -> LiveActionReceipt,
        input: (LivePlatform, LiveInputAction, String?, String?, Int?, String?, Bool, String?, String) throws -> LiveActionReceipt
    ) throws -> LiveFlowReport {
        let cleanBundleId = try LiveSessionStore.normalizedBundleId(bundleId)
        let resolvedSettleMs = try LiveSessionStore.validatedSettleMs(settleMs)

        guard let flow = manifest.flow(id: flowId) else {
            throw LiveRuntimeError.flowNotFound(flowId)
        }
        let adapter = try registry.adapter(for: platform)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        var flowSessionId = sessionId
        var stepReceipts: [LiveFlowStepReceipt] = []
        var errors: [String] = []

        for (idx, step) in flow.steps.enumerated() {
            var commands: [String] = []
            do {
                if idx == 0 {
                    let nav = try navigate(
                        manifest, step.fromRoute, platform, theme, nil, host, device,
                        port, proxyJump, nil, repoPath, allowHostWindow, flowSessionId, source
                    )
                    commands.append(contentsOf: nav.commands)
                    guard nav.ok else { throw LiveRuntimeError.ioFailed(nav.detail) }
                    flowSessionId = nav.sessionId
                }

                let liveAction = try step.action.toLiveInputAction()
                let actReceipt = try input(
                    platform, liveAction, host, device, port, proxyJump, allowHostWindow, flowSessionId, source
                )
                commands.append(contentsOf: actReceipt.commands)
                guard actReceipt.ok else { throw LiveRuntimeError.ioFailed(actReceipt.detail) }

                if resolvedSettleMs > 0 {
                    Thread.sleep(forTimeInterval: Double(resolvedSettleMs) / 1000.0)
                }

                let safeFlow = RuntimeInputSanitizer.sanitizeFilenameComponent(flow.id)
                let safeToRoute = RuntimeInputSanitizer.sanitizeFilenameComponent(step.toRoute)
                let candidateShot = String(format: "%@-step-%02d-%@.png", safeFlow, idx + 1, safeToRoute)
                let shotName = RuntimeInputSanitizer.boundedFilename(
                    candidate: candidateShot,
                    canonicalRawComponents: [flow.id, String(format: "%02d", idx + 1), step.toRoute],
                    fileExtension: "png"
                )
                let shotURL = outputDirectory.appendingPathComponent(shotName, isDirectory: false)
                let (baseSession, _) = try sessionStore.effectiveSession(
                    for: platform, sessionId: flowSessionId, host: host, device: device,
                    port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow
                )
                let session = LiveSessionStore.sessionWithBundleId(baseSession, bundleId: cleanBundleId)
                let cap = try adapter.capture(outputPath: shotURL.path, session: session)
                commands.append(contentsOf: cap.commands)
                guard cap.ok && cap.bytes > 0 else {
                    throw LiveRuntimeError.ioFailed("Flow step capture on '\(platform.rawValue)' produced an empty frame at '\(shotURL.path)'.")
                }

                let needsVisualGrade = verifyVisual || step.assertions.contains { expr in
                    let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return trimmed.hasPrefix("visual.") || trimmed.hasPrefix("entropy")
                }
                var visualGrade: GraderReceipt?
                if needsVisualGrade {
                    visualGrade = try grader.gradeCapture(
                        imageURL: shotURL, platform: platform.rawValue, cellId: shotName
                    )
                }

                let builtinAssertionKeys: Set<String> = [
                    "route", "currentroute", "observedroute", "fromroute", "toroute", "platform",
                    "action", "posture", "layout", "theme", "appearance",
                    "bytes", "capture.bytes", "screenshot.bytes",
                    "screenshot.exists", "capture.exists",
                    "screenshot.nonempty", "capture.nonempty",
                    "visual.verdict", "visual.grade", "visual.entropy", "entropy", "visual.findingcount",
                ]
                let needsAXTree = step.assertions.contains { expr in
                    let lhs = expr
                        .split(whereSeparator: { $0 == "=" || $0 == "!" || $0 == "<" || $0 == ">" })
                        .first?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .components(separatedBy: " contains ")
                        .first?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !lhs.isEmpty else { return false }
                    if assertionFacts[lhs] != nil { return false }
                    return !builtinAssertionKeys.contains(lhs.lowercased())
                }
                let liveAXTree: LiveAXTreeReceipt? = needsAXTree
                    ? (try? registry.axTree(
                        platform: platform, process: cleanBundleId, host: host, device: device,
                        port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow, sessionId: session.sessionId
                    ))
                    : nil

                let effectiveTheme = theme ?? session.metadata["theme"].flatMap(LiveTheme.parse)
                let context = FlowAssertionContext(
                    platform: platform, fromRoute: step.fromRoute, toRoute: step.toRoute,
                    actionKind: step.action.kind, session: session, theme: effectiveTheme,
                    screenshotPath: cap.outputPath, captureBytes: cap.bytes,
                    visualGrade: visualGrade, windowsAXTree: liveAXTree, facts: assertionFacts
                )

                var assertionResults: [LiveFlowAssertionResult] = []
                var stepFailures: [String] = []
                for expr in step.assertions {
                    let evaluated = Self.evaluateFlowAssertion(expr, context: context)
                    assertionResults.append(evaluated)
                    if !evaluated.passed { stepFailures.append(evaluated.detail) }
                }
                if verifyVisual, let visualGrade, visualGrade.failed {
                    let gradeDetail = visualGrade.findings.first?.message ?? "Visual grader returned \(visualGrade.verdict)."
                    stepFailures.append("Visual grade failed: \(gradeDetail)")
                }

                let stepOK = stepFailures.isEmpty
                if !stepOK {
                    for failure in stepFailures {
                        errors.append("Step \(idx) (\(step.fromRoute) -> \(step.toRoute)): \(failure)")
                    }
                }

                stepReceipts.append(LiveFlowStepReceipt(
                    stepIndex: idx, fromRoute: step.fromRoute, action: step.action.kind.rawValue,
                    toRoute: step.toRoute, assertions: step.assertions, ok: stepOK,
                    detail: stepOK ? actReceipt.detail : stepFailures.joined(separator: "; "),
                    screenshotPath: cap.outputPath, commands: commands,
                    assertionResults: assertionResults, observedRoute: context.observedRoute,
                    visualGrade: visualGrade
                ))
                if !stepOK { break }
            } catch {
                errors.append("Step \(idx) (\(step.fromRoute) -> \(step.toRoute)): \(error.localizedDescription)")
                stepReceipts.append(LiveFlowStepReceipt(
                    stepIndex: idx, fromRoute: step.fromRoute, action: step.action.kind.rawValue,
                    toRoute: step.toRoute, assertions: step.assertions, ok: false,
                    detail: error.localizedDescription, screenshotPath: nil,
                    commands: commands, assertionResults: nil, visualGrade: nil
                ))
                break
            }
        }

        let flowReport = LiveFlowReport(
            ok: errors.isEmpty, flowId: flow.id, flowTitle: flow.title,
            platform: platform, outputDirectory: outputDirectory.path,
            steps: stepReceipts, errors: errors
        )
        if source != "studio" {
            _ = try? liveWallStateStore.update { state in
                state.ensurePlatformVisible(platform)
                if let repo = LiveSessionStore.normalizedOptional(repoPath) { state.repoPath = repo }
                state.selectedFlowId = flow.id
                if let err = errors.first {
                    state.recordError(
                        platform: platform, source: source, action: "flow", message: err,
                        routeId: stepReceipts.last?.observedRoute, theme: theme ?? state.appearance, fixture: state.fixture
                    )
                } else if let lastShot = stepReceipts.compactMap(\.screenshotPath).last {
                    state.recordCapturedFrame(
                        LiveWallCapturedFrame(
                            platform: platform, path: lastShot, routeId: stepReceipts.last?.observedRoute,
                            theme: theme ?? state.appearance, fixture: state.fixture,
                            bytes: (try? FileManager.default.attributesOfItem(atPath: lastShot)[.size] as? NSNumber)?.intValue ?? 0,
                            source: source, error: nil
                        ),
                        actionMessage: "Flow '\(flow.id)' passed on \(platform.rawValue)"
                    )
                } else {
                    state.clearPlatformError(platform, actionMessage: "Flow '\(flow.id)' passed on \(platform.rawValue)")
                }
            }
        }
        return flowReport
    }

    // MARK: - Declarative Assertion Evaluation

    public static func evaluateFlowAssertion(
        _ rawExpression: String,
        context: FlowAssertionContext
    ) -> LiveFlowAssertionResult {
        let expr = rawExpression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else {
            return LiveFlowAssertionResult(expression: rawExpression, passed: false, detail: "Empty assertion expression.")
        }

        let operators = ["==", "!=", ">=", "<=", ">", "<", " contains "]
        var matchedOp: String?
        var splitRange: Range<String.Index>?
        for op in operators {
            if let range = expr.range(of: op) {
                matchedOp = op.trimmingCharacters(in: .whitespaces)
                splitRange = range
                break
            }
        }

        guard let op = matchedOp, let range = splitRange else {
            return LiveFlowAssertionResult(expression: expr, passed: false, detail: "Unsupported assertion syntax '\(expr)'.")
        }

        let lhs = expr[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let rawRHS = expr[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let rhs = stripOuterQuotes(rawRHS)

        guard let actualRaw = resolveAssertionValue(for: lhs, context: context) else {
            return LiveFlowAssertionResult(
                expression: expr, passed: false,
                detail: "Assertion '\(expr)' unverified: unable to verify '\(lhs)' from live runtime or AX state on \(context.platform.rawValue).",
                effect: "unverified"
            )
        }

        let actual = stripOuterQuotes(actualRaw)
        let passed: Bool
        switch op {
        case "==": passed = (actual.caseInsensitiveCompare(rhs) == .orderedSame)
        case "!=": passed = (actual.caseInsensitiveCompare(rhs) != .orderedSame)
        case "contains": passed = actual.localizedCaseInsensitiveContains(rhs)
        case ">=", "<=", ">", "<":
            guard let lhsNum = Double(actual), let rhsNum = Double(rhs) else {
                return LiveFlowAssertionResult(
                    expression: expr, passed: false,
                    detail: "Assertion '\(expr)' failed: expected numeric comparison, got '\(actual)' vs '\(rhs)'."
                )
            }
            switch op {
            case ">=": passed = lhsNum >= rhsNum
            case "<=": passed = lhsNum <= rhsNum
            case ">": passed = lhsNum > rhsNum
            case "<": passed = lhsNum < rhsNum
            default: passed = false
            }
        default: passed = false
        }

        let detail = passed
            ? "Assertion '\(expr)' passed (actual='\(actual)')."
            : "Assertion '\(expr)' failed: expected \(op) '\(rhs)', got '\(actual)'."
        return LiveFlowAssertionResult(expression: expr, passed: passed, detail: detail)
    }

    private static func stripOuterQuotes(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2,
           ((trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
            || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'"))) {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func resolveAssertionValue(for key: String, context: FlowAssertionContext) -> String? {
        let lowerKey = key.lowercased()
        if lowerKey == "route" || lowerKey == "currentroute" || lowerKey == "observedroute" {
            return context.observedRoute
        }
        if let explicit = context.facts[key] { return explicit }
        switch lowerKey {
        case "fromroute": return context.fromRoute
        case "toroute": return context.toRoute
        case "platform": return context.platform.rawValue
        case "action": return context.actionKind.rawValue
        case "posture": return context.session.posture?.rawValue
        case "layout":
            guard let posture = context.session.posture else { return nil }
            switch posture {
            case .unfolded, .tablet, .desktop, .halfOpen: return "two-pane"
            case .phone, .folded: return "single-pane"
            }
        case "theme", "appearance": return context.theme?.rawValue
        case "bytes", "capture.bytes", "screenshot.bytes": return String(context.captureBytes)
        case "screenshot.exists", "capture.exists":
            return FileManager.default.fileExists(atPath: context.screenshotPath) ? "true" : "false"
        case "screenshot.nonempty", "capture.nonempty":
            return context.captureBytes > 8 ? "true" : "false"
        case "visual.verdict", "visual.grade": return context.visualGrade?.verdict.lowercased()
        case "visual.entropy", "entropy": return context.visualGrade?.minFrameEntropy.map { String($0) }
        case "visual.findingcount": return context.visualGrade?.summary.map { String($0.findingCount) }
        default:
            if let axTree = context.windowsAXTree { return resolveAXAssertionValue(key: key, tree: axTree.tree) }
            return nil
        }
    }

    private static func resolveAXAssertionValue(key: String, tree: WindowsAXNode) -> String? {
        let components = key.split(separator: ".").map(String.init)
        guard !components.isEmpty else { return nil }
        let targetId: String
        let property: String
        if components.count >= 2 {
            property = components.last!.lowercased()
            targetId = components.dropLast().joined(separator: ".")
        } else {
            targetId = components[0]
            property = "visible"
        }
        guard let node = findAXNode(matching: targetId, in: tree) else {
            return (property == "visible") ? "false" : nil
        }
        switch property {
        case "visible": return (node.bounds.width > 0 && node.bounds.height > 0) ? "true" : "false"
        case "enabled": return node.isEnabled ? "true" : "false"
        case "name", "text", "title": return node.name
        case "controltype", "role": return node.controlType
        default: return nil
        }
    }

    private static func findAXNode(matching target: String, in node: WindowsAXNode) -> WindowsAXNode? {
        let lowerTarget = target.lowercased()
        if node.automationId.lowercased() == lowerTarget || node.name.lowercased() == lowerTarget {
            return node
        }
        for child in node.children {
            if let found = findAXNode(matching: target, in: child) { return found }
        }
        return nil
    }
}
