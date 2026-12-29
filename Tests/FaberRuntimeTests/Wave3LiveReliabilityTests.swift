import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("Wave 3: ticking settle stability, SpringBoard Open alert, and remote tap reconciliation")
struct Wave3LiveReliabilityTests {
    private final class MockExecutor: RuntimeCommandExecutor, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var specs: [RuntimeCommandSpec] = []
        private let handler: (RuntimeCommandSpec, Int) throws -> RuntimeCommandOutput

        init(handler: @escaping (RuntimeCommandSpec, Int) throws -> RuntimeCommandOutput) {
            self.handler = handler
        }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            let index: Int = lock.withLock {
                let idx = specs.count
                specs.append(spec)
                return idx
            }
            return try handler(spec, index)
        }
    }

    private static func solidRGBA(width: Int, height: Int, r: UInt8 = 240, g: UInt8 = 240, b: UInt8 = 240) -> [UInt8] {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = 255
        }
        return bytes
    }

    private static func paintRect(
        _ rgba: inout [UInt8],
        width: Int,
        x0: Int,
        y0: Int,
        w: Int,
        h: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8
    ) {
        for y in y0..<(y0 + h) {
            for x in x0..<(x0 + w) {
                let offset = (y * width + x) * 4
                rgba[offset] = r
                rgba[offset + 1] = g
                rgba[offset + 2] = b
                rgba[offset + 3] = 255
            }
        }
    }

    private static func axJSON(name: String, focused: Bool = false) -> String {
        """
        {
          "automationId": "root",
          "name": "Window",
          "controlType": "window",
          "bounds": {"x": 0, "y": 0, "width": 800, "height": 600},
          "isEnabled": true,
          "hasKeyboardFocus": false,
          "children": [
            {
              "automationId": "primary-btn",
              "name": "\(name)",
              "controlType": "button",
              "bounds": {"x": 40, "y": 40, "width": 120, "height": 40},
              "isEnabled": true,
              "hasKeyboardFocus": \(focused ? "true" : "false"),
              "children": []
            }
          ]
        }
        """
    }

    @Test("SettleStabilityEvaluator supports ignore regions, localized ticking fallback, and rejects large diffs")
    func tickingSettleStability() {
        let w = 100, h = 100
        let before = Self.solidRGBA(width: w, height: h)
        var afterTick = before
        // Small 8x8 ticking badge (64 / 10000 = 0.64% pixels, 0.64% bbox area)
        Self.paintRect(&afterTick, width: w, x0: 10, y0: 10, w: 8, h: 8, r: 20, g: 20, b: 20)

        // With explicit settleIgnoreRegions -> stable within ignore region
        let parsed = SettleStabilityEvaluator.parseIgnoreRegions(
            from: #"[{"x": 8, "y": 8, "width": 12, "height": 12}]"#
        )
        #expect(parsed == [SettleIgnoreRegion(x: 8, y: 8, width: 12, height: 12)])
        let ignoredVerdict = SettleStabilityEvaluator.evaluateRGBA(
            beforeRGBA: before,
            afterRGBA: afterTick,
            width: w,
            height: h,
            ignoreRegions: parsed,
            structuralStable: false
        )
        #expect(ignoredVerdict.isStable)
        #expect(ignoredVerdict == .withinIgnoreRegions(changedRatio: 0.0))

        // Without ignore regions, structural AX equivalence enables localized tick fallback
        let fallbackVerdict = SettleStabilityEvaluator.evaluateRGBA(
            beforeRGBA: before,
            afterRGBA: afterTick,
            width: w,
            height: h,
            structuralStable: true
        )
        #expect(fallbackVerdict.isStable)
        #expect(fallbackVerdict.usedTickFallback)
        if case .localizedTickFallback(let ratio, let boxRatio) = fallbackVerdict {
            #expect(ratio < 0.02)
            #expect(boxRatio < 0.05)
        } else {
            Issue.record("Expected localizedTickFallback, got \(fallbackVerdict)")
        }

        // Large layout change (30x30 = 9%) still fails to settle even when structuralStable == true
        var afterLarge = before
        Self.paintRect(&afterLarge, width: w, x0: 10, y0: 10, w: 30, h: 30, r: 20, g: 20, b: 20)
        let largeVerdict = SettleStabilityEvaluator.evaluateRGBA(
            beforeRGBA: before,
            afterRGBA: afterLarge,
            width: w,
            height: h,
            structuralStable: true
        )
        #expect(!largeVerdict.isStable)

        // Fully masked frame fails closed
        let maskedVerdict = SettleStabilityEvaluator.evaluateRGBA(
            beforeRGBA: before,
            afterRGBA: before,
            width: w,
            height: h,
            ignoreRegions: [SettleIgnoreRegion(x: 0, y: 0, width: w, height: h)],
            structuralStable: true
        )
        #expect(!maskedVerdict.isStable)

        // Structural equivalence allows ticking non-interactive leaf text while rejecting interactive change
        let oldTree = [
            RawAccessibilityNode(role: "text", name: "01:23", nativeId: "timer", x: 10, y: 10, width: 40, height: 16, interactive: false, enabled: true),
            RawAccessibilityNode(role: "button", name: "Play", nativeId: "play", x: 10, y: 40, width: 80, height: 32, interactive: true, enabled: true),
        ]
        let tickedTree = [
            RawAccessibilityNode(role: "text", name: "01:24", nativeId: "timer", x: 10, y: 10, width: 40, height: 16, interactive: false, enabled: true),
            RawAccessibilityNode(role: "button", name: "Play", nativeId: "play", x: 10, y: 40, width: 80, height: 32, interactive: true, enabled: true),
        ]
        let changedButtonTree = [
            RawAccessibilityNode(role: "text", name: "01:24", nativeId: "timer", x: 10, y: 10, width: 40, height: 16, interactive: false, enabled: true),
            RawAccessibilityNode(role: "button", name: "Pause", nativeId: "play", x: 10, y: 40, width: 80, height: 32, interactive: true, enabled: true),
        ]
        #expect(SettleStabilityEvaluator.isStructurallyEquivalent(oldTree, tickedTree))
        #expect(!SettleStabilityEvaluator.isStructurallyEquivalent(oldTree, changedButtonTree))
    }

    @Test("IOSLiveAdapter detects and auto-taps SpringBoard Open confirmation alert via idb during navigate")
    func iosSpringBoardOpenInAutoTapViaIDB() throws {
        #expect(IOSLiveAdapter.isSpringBoardOpenInAlert(#"Open in "Tonus"?"#))
        #expect(!IOSLiveAdapter.isSpringBoardOpenInAlert(#"Allow "Tonus" to use microphone?"#))

        let alertAXJSON = """
        [
          {
            "type": "Alert",
            "AXLabel": "Open in \\"Tonus\\"?",
            "frame": {"x": 40, "y": 300, "width": 310, "height": 150},
            "enabled": true,
            "children": [
              {
                "type": "Button",
                "AXLabel": "Cancel",
                "frame": {"x": 50, "y": 400, "width": 130, "height": 40},
                "enabled": true
              },
              {
                "type": "Button",
                "AXLabel": "Open",
                "frame": {"x": 200, "y": 400, "width": 130, "height": 40},
                "enabled": true
              }
            ]
          }
        ]
        """
        let executor = MockExecutor { spec, _ in
            let cmd = spec.displayString
            if cmd.contains("simctl list devices") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"devices":{"iOS-26":[{"udid":"SIM-1","name":"iPhone 17","state":"Booted","isAvailable":true}]}}"#)
            }
            if cmd.contains("simctl openurl") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            if cmd.contains("which idb") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/homebrew/bin/idb\n")
            }
            if cmd.contains("idb --version") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "idb 1.1.0\n")
            }
            if cmd.contains("ui describe-all") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: alertAXJSON)
            }
            if cmd.contains("ui tap") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
        }

        let adapter = IOSLiveAdapter(executor: executor, alertPollAttempts: 2, alertPollIntervalMilliseconds: 0)
        let session = LiveSession(
            sessionId: "ios-test-1",
            platform: .ios,
            device: "SIM-1",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "2026-12-29T00:00:00Z",
            metadata: ["simulator": "SIM-1"]
        )
        let route = RouteDefinition(
            id: "player",
            title: "Player",
            group: "core",
            deepLink: "tonus://player",
            fixtures: [],
            platforms: [.ios]
        )
        let receipt = try adapter.navigate(
            route: route,
            deepLink: "tonus://player",
            fixture: nil,
            theme: nil,
            session: session
        )
        #expect(receipt.ok)
        #expect(receipt.detail.contains("accepted SpringBoard confirmation alert"))
        #expect(receipt.commands.contains { $0.contains("ui tap 265 420") })
    }

    @Test("PostActionReconciler classifies VERIFIED_EFFECT, NO_EFFECT, and OUTCOME_UNKNOWN honestly")
    func postActionReconciliationOutcomes() throws {
        let before = LiveAXNode(
            automationId: "root",
            name: "Window",
            controlType: "window",
            bounds: LiveAXBounds(x: 0, y: 0, width: 800, height: 600),
            isEnabled: true,
            hasKeyboardFocus: false,
            children: [
                LiveAXNode(
                    automationId: "play-btn",
                    name: "Play",
                    controlType: "button",
                    bounds: LiveAXBounds(x: 40, y: 40, width: 100, height: 40),
                    isEnabled: true,
                    hasKeyboardFocus: false
                ),
            ]
        )
        let afterChanged = LiveAXNode(
            automationId: "root",
            name: "Window",
            controlType: "window",
            bounds: LiveAXBounds(x: 0, y: 0, width: 800, height: 600),
            isEnabled: true,
            hasKeyboardFocus: false,
            children: [
                LiveAXNode(
                    automationId: "play-btn",
                    name: "Pause",
                    controlType: "button",
                    bounds: LiveAXBounds(x: 40, y: 40, width: 100, height: 40),
                    isEnabled: true,
                    hasKeyboardFocus: true
                ),
            ]
        )

        var step = 0
        let verified = PostActionReconciler.reconcile(
            before: before,
            observeAfter: {
                step += 1
                return step == 1 ? before : afterChanged
            },
            maxRetries: 2,
            retryDelayMilliseconds: 0,
            sleep: { _ in }
        )
        #expect(verified.outcome == .verifiedEffect)
        #expect(verified.attempts == 3)

        // Single transient diff that reverts back MUST NOT return VERIFIED_EFFECT (R2 #11).
        var flickerStep = 0
        let transient = PostActionReconciler.reconcile(
            before: before,
            observeAfter: {
                flickerStep += 1
                return flickerStep == 2 ? afterChanged : before
            },
            maxRetries: 2,
            retryDelayMilliseconds: 0,
            sleep: { _ in }
        )
        #expect(transient.outcome != .verifiedEffect)

        let noEffect = PostActionReconciler.reconcile(
            before: before,
            observeAfter: { before },
            maxRetries: 2,
            retryDelayMilliseconds: 0,
            sleep: { _ in }
        )
        #expect(noEffect.outcome == .noEffect)
        #expect(noEffect.attempts == 3)

        let unknown = PostActionReconciler.reconcile(
            before: before,
            observeAfter: { throw LiveRuntimeError.ioFailed("ssh reset") },
            maxRetries: 2,
            retryDelayMilliseconds: 0,
            sleep: { _ in }
        )
        #expect(unknown.outcome == .outcomeUnknown)
        #expect(unknown.attempts == 3)

        // Single unchanged observation followed by errors MUST return OUTCOME_UNKNOWN (finding #17).
        var flakyAttempt = 0
        let flaky = PostActionReconciler.reconcile(
            before: before,
            observeAfter: {
                flakyAttempt += 1
                if flakyAttempt == 1 { return before }
                throw LiveRuntimeError.ioFailed("connection lost")
            },
            maxRetries: 2,
            retryDelayMilliseconds: 0,
            sleep: { _ in }
        )
        #expect(flaky.outcome == .outcomeUnknown)

        // Pure unrelated clock/countdown tick MUST NOT classify as VERIFIED_EFFECT (finding #16).
        let clockBefore = LiveAXNode(
            automationId: "timer",
            name: "29s",
            controlType: "text",
            bounds: LiveAXBounds(x: 10, y: 10, width: 40, height: 16),
            isEnabled: true,
            hasKeyboardFocus: false,
            isInteractive: false
        )
        let clockAfter = LiveAXNode(
            automationId: "timer",
            name: "28s",
            controlType: "text",
            bounds: LiveAXBounds(x: 10, y: 10, width: 40, height: 16),
            isEnabled: true,
            hasKeyboardFocus: false,
            isInteractive: false
        )
        #expect(!PostActionReconciler.hasSemanticDifference(before: clockBefore, after: clockAfter))
        let clockTickResult = PostActionReconciler.reconcile(
            before: clockBefore,
            observeAfter: { clockAfter },
            maxRetries: 2,
            retryDelayMilliseconds: 0,
            sleep: { _ in }
        )
        #expect(clockTickResult.outcome == .noEffect)
    }

    @Test("LiveSessionStore.checkedReceipt preserves effectOutcome and missing pre-action AX yields OUTCOME_UNKNOWN")
    func checkedReceiptAndMissingBaselineAX() throws {
        // Finding #15: checkedReceipt must preserve effectOutcome for standalone `faber live tap --json`.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave3-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let registry = RunnerProfileRegistry(configURL: tempDir.appendingPathComponent("runners.json"))
        let store = LiveSessionStore(
            sessionsFileURL: tempDir.appendingPathComponent("sessions.json"),
            runnerRegistry: registry
        )
        let session = LiveSession(
            sessionId: "mac-s1",
            platform: .macos,
            device: "remote",
            posture: .desktop,
            host: "remote-mac",
            status: "running",
            startedAt: "2026-12-29T00:00:00Z"
        )
        let rawReceipt = LiveActionReceipt(
            ok: true,
            platform: .macos,
            sessionId: "mac-s1",
            action: "tap",
            detail: "tapped",
            effectOutcome: PostActionEffectOutcome.verifiedEffect.rawValue
        )
        let checked = try store.checkedReceipt(rawReceipt, for: session)
        #expect(checked.effectOutcome == PostActionEffectOutcome.verifiedEffect.rawValue)

        // Finding #18: failed pre-action AX baseline while tap succeeds -> OUTCOME_UNKNOWN (not nil).
        let failingAXExec = MockExecutor { spec, _ in
            if spec.displayString.contains("cliclick") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "ax unavailable")
        }
        let macAdapter = MacOSLiveAdapter(executor: failingAXExec)
        let macReceipt = try macAdapter.input(action: .tap(x: 40, y: 40, target: nil), session: session)
        #expect(macReceipt.effectOutcome == PostActionEffectOutcome.outcomeUnknown.rawValue)

        let linuxSession = LiveSession(
            sessionId: "linux-s1",
            platform: .linux,
            device: "gnome",
            posture: .desktop,
            host: "remote-linux",
            status: "running",
            startedAt: "2026-12-29T00:00:00Z",
            metadata: ["transport": "bare-metal-ssh"]
        )
        let linuxFailingAXExec = MockExecutor { spec, _ in
            if spec.displayString.contains("ydotool") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "atspi unavailable")
        }
        let linuxAdapter = LinuxLiveAdapter(executor: linuxFailingAXExec)
        let linuxReceipt = try linuxAdapter.input(action: .tap(x: 40, y: 40, target: nil), session: linuxSession)
        #expect(linuxReceipt.effectOutcome == PostActionEffectOutcome.outcomeUnknown.rawValue)

        // Finding #20: LiveStartOptions carries settleIgnoreRegions and settleAllowLocalizedTick.
        let opts = LiveStartOptions(
            device: "remote",
            settleIgnoreRegions: [SettleIgnoreRegion(x: 1, y: 2, width: 30, height: 12)],
            settleAllowLocalizedTick: true
        )
        #expect(opts.settleIgnoreRegions == [SettleIgnoreRegion(x: 1, y: 2, width: 30, height: 12)])
        #expect(opts.settleAllowLocalizedTick == true)
    }

    @Test("MacOSLiveAdapter and LinuxLiveAdapter reconcile remote taps honestly")
    func remoteMacOSAndLinuxTapReconciliation() throws {
        // macOS remote tap: delta on second post-action AX query -> VERIFIED_EFFECT
        var macAXCalls = 0
        let macExec = MockExecutor { spec, _ in
            if spec.displayString.contains("cliclick") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            macAXCalls += 1
            return RuntimeCommandOutput(
                exitCode: 0,
                stdoutString: macAXCalls >= 3 ? Self.axJSON(name: "Active", focused: true) : Self.axJSON(name: "Idle")
            )
        }
        let macAdapter = MacOSLiveAdapter(executor: macExec)
        let macSession = LiveSession(
            sessionId: "mac-rem-1",
            platform: .macos,
            device: "remote",
            posture: .desktop,
            host: "remote-mac",
            status: "running",
            startedAt: "2026-12-29T00:00:00Z",
            metadata: ["bundleId": "com.example.demo"]
        )
        let macReceipt = try macAdapter.input(action: .tap(x: 80, y: 60, target: nil), session: macSession)
        #expect(macReceipt.effectOutcome == PostActionEffectOutcome.verifiedEffect.rawValue)
        #expect(macReceipt.detail.contains("VERIFIED_EFFECT"))

        // Linux bare-metal SSH remote tap: identical settled tree -> NO_EFFECT (not OUTCOME_UNKNOWN)
        let linuxExec = MockExecutor { spec, _ in
            if spec.displayString.contains("ydotool") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: Self.axJSON(name: "Idle"))
        }
        let linuxAdapter = LinuxLiveAdapter(executor: linuxExec)
        let linuxSession = LiveSession(
            sessionId: "linux-rem-1",
            platform: .linux,
            device: "gnome",
            posture: .desktop,
            host: "remote-linux",
            status: "running",
            startedAt: "2026-12-29T00:00:00Z",
            metadata: ["transport": "bare-metal-ssh"]
        )
        let linuxReceipt = try linuxAdapter.input(action: .tap(x: 80, y: 60, target: nil), session: linuxSession)
        #expect(linuxReceipt.effectOutcome == PostActionEffectOutcome.noEffect.rawValue)
        #expect(linuxReceipt.detail.contains("NO_EFFECT"))
    }
}
