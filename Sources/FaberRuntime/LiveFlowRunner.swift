import FaberProtocol
import FaberRust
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
        // Refuse direct session writes BEFORE running any flow steps while faberd holds writer.lock.
        if source != "studio" {
            try sessionStore.ensureDirectWriteAllowed()
        }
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
                var phase = LiveWorkflow.Phase.start.next(success: true, first: idx == 0)
                if phase == .navigate {
                    let nav = try navigate(
                        manifest, step.fromRoute, platform, theme, nil, host, device,
                        port, proxyJump, nil, repoPath, allowHostWindow, flowSessionId, source
                    )
                    commands.append(contentsOf: nav.commands)
                    phase = phase?.next(success: nav.ok)
                    guard phase == .act else { throw LiveRuntimeError.ioFailed(nav.detail) }
                    flowSessionId = nav.sessionId
                }

                let liveAction = try step.action.toLiveInputAction()
                let actReceipt = try input(
                    platform, liveAction, host, device, port, proxyJump, allowHostWindow, flowSessionId, source
                )
                commands.append(contentsOf: actReceipt.commands)
                phase = phase?.next(success: actReceipt.ok)
                guard phase == .capture else { throw LiveRuntimeError.ioFailed(actReceipt.detail) }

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
                let cap: LiveCaptureReceipt
                if let macAdapter = adapter as? MacOSLiveAdapter {
                    cap = try macAdapter.capture(
                        outputPath: shotURL.path, allowHostWindow: allowHostWindow, session: session
                    )
                } else {
                    cap = try adapter.capture(outputPath: shotURL.path, session: session)
                }
                commands.append(contentsOf: cap.commands)
                phase = phase?.next(success: LiveWorkflow.accepted(cap, on: platform, at: shotURL))
                guard phase == .verify else {
                    throw LiveRuntimeError.ioFailed("Flow step capture on '\(platform.rawValue)' produced an empty frame at '\(shotURL.path)'.")
                }

                let expressions = step.assertions.compactMap(LiveWorkflow.Expression.init)
                let evidence = AdapterWorkflow.flowEvidence(
                    verify: verifyVisual, visual: expressions.contains(where: \.visual),
                    ax: expressions.contains { $0.accessibility && assertionFacts[$0.key] == nil }
                )
                var visualGrade: GraderReceipt?
                if evidence == .grade || evidence == .both {
                    visualGrade = try grader.gradeCapture(
                        imageURL: shotURL, platform: platform.rawValue, cellId: shotName
                    )
                }

                var liveAXTree: LiveAXTreeReceipt?
                if evidence == .tree || evidence == .both {
                    let receipt = try registry.axTree(
                        platform: platform, process: cleanBundleId, host: host, device: device,
                        port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow, sessionId: session.sessionId
                    )
                    guard receipt.ok, receipt.platform == platform else {
                        throw LiveRuntimeError.ioFailed("Flow assertion could not read the selected platform's accessibility tree.")
                    }
                    liveAXTree = receipt
                    commands.append(contentsOf: receipt.commands)
                }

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

                let stepOK = phase?.next(success: stepFailures.isEmpty) == .complete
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

        let completed = faber_live_finish_v1(UInt64(flow.steps.count), UInt64(stepReceipts.count),
                                             UInt64(errors.count), stepReceipts.allSatisfy(\.ok))
        if !completed && errors.isEmpty { errors.append("Flow has no complete steps.") }
        let flowReport = LiveFlowReport(
            ok: completed, flowId: flow.id, flowTitle: flow.title,
            platform: platform, outputDirectory: outputDirectory.path,
            steps: stepReceipts, errors: errors
        )
        if source != "studio" {
            _ = try liveWallStateStore.update { state in
                state.ensurePlatformVisible(platform)
                state.bindManifest(at: repoPath)
                state.selectedFlowId = flow.id
                if let err = errors.first {
                    if !err.hasSuffix(LiveSessionStore.writerLockRefusalMessage) {
                        state.recordError(
                            platform: platform, source: source, action: "flow", message: err,
                            routeId: stepReceipts.last?.observedRoute, theme: theme ?? state.appearance, fixture: state.fixture
                        )
                    }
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

        guard let expression = LiveWorkflow.Expression(expr) else {
            return LiveFlowAssertionResult(expression: expr, passed: false, detail: "Unsupported assertion syntax '\(expr)'.")
        }
        let lhs = expression.key
        let op = expression.op
        let rhs = stripOuterQuotes(expression.rhs)

        guard let actualRaw = resolveAssertionValue(for: lhs, context: context) else {
            return LiveFlowAssertionResult(
                expression: expr, passed: false,
                detail: "Assertion '\(expr)' unverified: unable to verify '\(lhs)' from live runtime or AX state on \(context.platform.rawValue).",
                effect: "unverified"
            )
        }

        let actual = stripOuterQuotes(actualRaw)
        let code = faber_live_compare_v1(expression.code, actual.caseInsensitiveCompare(rhs) == .orderedSame,
                                         actual.localizedCaseInsensitiveContains(rhs), Double(actual) ?? .nan,
                                         Double(rhs) ?? .nan)
        guard code != 2 else {
            return LiveFlowAssertionResult(
                expression: expr, passed: false,
                detail: "Assertion '\(expr)' failed: expected numeric comparison, got '\(actual)' vs '\(rhs)'."
            )
        }
        let passed = code == 1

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
        let field = AdapterWorkflow.tag(.assertion, key)
        if field == 1 { return context.observedRoute }
        if let explicit = context.facts[key] { return explicit }
        switch field {
        case 2: return context.fromRoute
        case 3: return context.toRoute
        case 4: return context.platform.rawValue
        case 5: return context.actionKind.rawValue
        case 6: return context.session.posture?.rawValue
        case 7:
            // Never derive pane layout from requested posture; require real UI observation.
            return context.facts["observedLayout"]
        case 8: return context.theme?.rawValue
        case 9: return String(context.captureBytes)
        case 10: return String(FileManager.default.fileExists(atPath: context.screenshotPath))
        case 11: return String(context.captureBytes > 8)
        case 12: return context.visualGrade?.verdict.lowercased()
        case 13: return context.visualGrade?.minFrameEntropy.map { String($0) }
        case 14: return context.visualGrade?.summary.map { String($0.findingCount) }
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
        let field = AdapterWorkflow.tag(.property, property)
        guard let node = findAXNode(matching: targetId, in: tree) else {
            return field == 1 ? "false" : nil
        }
        switch field {
        case 1: return String(node.bounds.isVisible && node.isOffscreen != true)
        case 2: return String(node.isEnabled)
        case 3: return node.name
        case 4: return node.controlType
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
