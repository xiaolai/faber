import FaberProtocol
import Foundation

/// Pixel-space rectangle excluded from frame-settle stability comparisons
/// (for example playback timers, blinking cursors, or activity spinners).
public struct SettleIgnoreRegion: Codable, Equatable, Hashable, Sendable {
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public func contains(x px: Int, y py: Int) -> Bool {
        width > 0 && height > 0
            && px >= x && px < x + width
            && py >= y && py < y + height
    }
}

public enum SettleStabilityVerdict: Equatable, Sendable {
    case exact
    case withinIgnoreRegions(changedRatio: Double)
    case localizedTickFallback(changedRatio: Double, boxAreaRatio: Double)
    case unstable(changedRatio: Double, boxAreaRatio: Double)

    public var isStable: Bool {
        switch self {
        case .exact, .withinIgnoreRegions, .localizedTickFallback:
            return true
        case .unstable:
            return false
        }
    }

    public var usedTickFallback: Bool {
        switch self {
        case .withinIgnoreRegions, .localizedTickFallback:
            return true
        case .exact, .unstable:
            return false
        }
    }
}

/// Evaluates frame settle stability with explicit ignore rects and a bounded
/// structural AX/DOM stability fallback for localized ticking regions.
public enum SettleStabilityEvaluator {
    public static let defaultChannelTolerance = 4
    public static let defaultMaxLocalizedTickRatio = 0.02
    public static let defaultMaxLocalizedBoxAreaRatio = 0.05

    private static let protectedIdentityIDs: Set<String> = [
        "faber.route",
        "route.observed",
        "faber.fixture",
        "export.subtitle",
    ]

    public static func parseIgnoreRegions(from metadataJSON: String?) -> [SettleIgnoreRegion] {
        guard let raw = metadataJSON?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let data = raw.data(using: .utf8) else {
            return []
        }
        if let decoded = try? JSONDecoder().decode([SettleIgnoreRegion].self, from: data) {
            return decoded.filter { $0.width > 0 && $0.height > 0 }
        }
        if let tuples = try? JSONDecoder().decode([[Int]].self, from: data) {
            return tuples.compactMap { arr in
                guard arr.count == 4, arr[2] > 0, arr[3] > 0 else { return nil }
                return SettleIgnoreRegion(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
            }
        }
        return []
    }

    public static func evaluateRGBA(
        beforeRGBA: [UInt8],
        afterRGBA: [UInt8],
        width: Int,
        height: Int,
        ignoreRegions: [SettleIgnoreRegion] = [],
        structuralStable: Bool = false,
        channelTolerance: Int = defaultChannelTolerance,
        maxLocalizedTickRatio: Double = defaultMaxLocalizedTickRatio,
        maxLocalizedBoxAreaRatio: Double = defaultMaxLocalizedBoxAreaRatio
    ) -> SettleStabilityVerdict {
        guard width > 0, height > 0,
              let expectedBytes = width.checkedMultiplied(by: height)?.checkedMultiplied(by: 4),
              beforeRGBA.count == expectedBytes,
              afterRGBA.count == expectedBytes else {
            return .unstable(changedRatio: 1.0, boxAreaRatio: 1.0)
        }

        let activeIgnores = ignoreRegions.filter { $0.width > 0 && $0.height > 0 }
        var evaluatedCount = 0
        var changedCount = 0
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1

        for y in 0..<height {
            let rowBase = y * width
            for x in 0..<width {
                if activeIgnores.contains(where: { $0.contains(x: x, y: y) }) {
                    continue
                }
                evaluatedCount += 1
                let offset = (rowBase + x) * 4
                let dr = abs(Int(beforeRGBA[offset]) - Int(afterRGBA[offset]))
                let dg = abs(Int(beforeRGBA[offset + 1]) - Int(afterRGBA[offset + 1]))
                let db = abs(Int(beforeRGBA[offset + 2]) - Int(afterRGBA[offset + 2]))
                let da = abs(Int(beforeRGBA[offset + 3]) - Int(afterRGBA[offset + 3]))
                if dr > channelTolerance || dg > channelTolerance || db > channelTolerance || da > channelTolerance {
                    changedCount += 1
                    if x < minX { minX = x }
                    if y < minY { minY = y }
                    if x > maxX { maxX = x }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard evaluatedCount > 0 else {
            return .unstable(changedRatio: 1.0, boxAreaRatio: 1.0)
        }
        if changedCount == 0 {
            return activeIgnores.isEmpty ? .exact : .withinIgnoreRegions(changedRatio: 0.0)
        }

        let changedRatio = Double(changedCount) / Double(evaluatedCount)
        let boxWidth = max(0, maxX - minX + 1)
        let boxHeight = max(0, maxY - minY + 1)
        let boxAreaRatio = Double(boxWidth * boxHeight) / Double(width * height)

        if structuralStable && changedRatio <= maxLocalizedTickRatio && boxAreaRatio <= maxLocalizedBoxAreaRatio {
            return .localizedTickFallback(changedRatio: changedRatio, boxAreaRatio: boxAreaRatio)
        }
        return .unstable(changedRatio: changedRatio, boxAreaRatio: boxAreaRatio)
    }

    public static func isStructurallyEquivalent(
        _ lhs: [RawAccessibilityNode],
        _ rhs: [RawAccessibilityNode],
        boundsTolerance: Double = 2.0
    ) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for (old, now) in zip(lhs, rhs) {
            if old.role != now.role
                || old.interactive != now.interactive
                || old.enabled != now.enabled
                || old.visible != now.visible
                || old.toggleState != now.toggleState
                || abs(old.x - now.x) > boundsTolerance
                || abs(old.y - now.y) > boundsTolerance
                || abs(old.width - now.width) > boundsTolerance
                || abs(old.height - now.height) > boundsTolerance {
                return false
            }
            let oldID = old.nativeId ?? ""
            let newID = now.nativeId ?? ""
            if oldID != newID {
                return false
            }
            if protectedIdentityIDs.contains(oldID) && old.name != now.name {
                return false
            }
            // Interactive controls and containers must keep identical visible text.
            if (old.interactive || !old.children.isEmpty || !now.children.isEmpty) && old.name != now.name {
                return false
            }
            if !isStructurallyEquivalent(old.children, now.children, boundsTolerance: boundsTolerance) {
                return false
            }
        }
        return true
    }
}

public enum PostActionEffectOutcome: String, Codable, Equatable, Sendable {
    case verifiedEffect = "VERIFIED_EFFECT"
    case noEffect = "NO_EFFECT"
    case outcomeUnknown = "OUTCOME_UNKNOWN"
}

public struct PostActionReconciliationResult: Equatable, Sendable {
    public let outcome: PostActionEffectOutcome
    public let attempts: Int
    public let detail: String

    public init(outcome: PostActionEffectOutcome, attempts: Int, detail: String) {
        self.outcome = outcome
        self.attempts = attempts
        self.detail = detail
    }
}

/// Bounded post-action AX/DOM reconciliation classifying dispatched remote taps honestly.
public enum PostActionReconciler {
    private static let protectedIdentityIDs: Set<String> = [
        "faber.route",
        "route.observed",
        "faber.fixture",
        "export.subtitle",
    ]

    public static func isClockOrCountdownTickText(_ oldText: String, _ newText: String) -> Bool {
        guard oldText != newText else { return false }
        let patterns = [
            #/^\s*\d{1,2}:\d{2}(?::\d{2})?(?:\s*[APap][Mm])?\s*$/#,
            #/(?i)^\s*\d{1,3}\s*(?:s|sec|secs)\s*$/#,
            #/(?i)^\s*(?:expires?|refreshes?|resets?|valid for|next code)\s+(?:in\s+)?\d{1,3}\s*(?:s|sec|secs)\s*$/#,
            #/^\s*(?:\d{3}\s\d{3}|\d{4}\s\d{4}|\d{6}|\d{8})\s*$/#,
        ]
        return patterns.contains { pattern in
            oldText.wholeMatch(of: pattern) != nil && newText.wholeMatch(of: pattern) != nil
        }
    }

    public static func hasSemanticDifference(
        before: LiveAXNode,
        after: LiveAXNode,
        boundsTolerance: Int = 2
    ) -> Bool {
        if before.controlType != after.controlType
            || before.isEnabled != after.isEnabled
            || before.hasKeyboardFocus != after.hasKeyboardFocus
            || before.isOffscreen != after.isOffscreen
            || before.toggleState != after.toggleState
            || abs(before.bounds.x - after.bounds.x) > boundsTolerance
            || abs(before.bounds.y - after.bounds.y) > boundsTolerance
            || abs(before.bounds.width - after.bounds.width) > boundsTolerance
            || abs(before.bounds.height - after.bounds.height) > boundsTolerance
            || before.children.count != after.children.count {
            return true
        }
        let isNonInteractiveLeaf = before.isInteractive != true
            && after.isInteractive != true
            && before.children.isEmpty
            && after.children.isEmpty
            && !protectedIdentityIDs.contains(before.automationId)
            && !protectedIdentityIDs.contains(after.automationId)
        if before.automationId != after.automationId {
            // WDA falls back to element name as automationId on non-interactive labels.
            let isTickingFallbackID = isNonInteractiveLeaf
                && before.automationId == before.name
                && after.automationId == after.name
                && isClockOrCountdownTickText(before.automationId, after.automationId)
            if !isTickingFallbackID {
                return true
            }
        }
        if before.name != after.name {
            if !(isNonInteractiveLeaf && isClockOrCountdownTickText(before.name, after.name)) {
                return true
            }
        }
        for (oldChild, newChild) in zip(before.children, after.children) {
            if hasSemanticDifference(before: oldChild, after: newChild, boundsTolerance: boundsTolerance) {
                return true
            }
        }
        return false
    }

    public static func reconcile(
        before: LiveAXNode,
        observeAfter: () throws -> LiveAXNode,
        maxRetries: Int = 2,
        retryDelayMilliseconds: Int = 150,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) -> PostActionReconciliationResult {
        let totalAttempts = max(1, 1 + max(0, maxRetries))
        let requiredConsistent = min(2, totalAttempts)
        var unchangedCount = 0
        var lastChangedSnapshot: LiveAXNode?
        var changedStreak = 0
        var sawError = false
        var lastError: String?

        for attempt in 1...totalAttempts {
            do {
                let after = try observeAfter()
                if hasSemanticDifference(before: before, after: after) {
                    if let priorChanged = lastChangedSnapshot, !hasSemanticDifference(before: priorChanged, after: after) {
                        changedStreak += 1
                    } else {
                        lastChangedSnapshot = after
                        changedStreak = 1
                    }
                    if changedStreak >= requiredConsistent {
                        return PostActionReconciliationResult(
                            outcome: .verifiedEffect,
                            attempts: attempt,
                            detail: "AX state change persisted across \(changedStreak) consecutive observation(s)."
                        )
                    }
                } else {
                    lastChangedSnapshot = nil
                    changedStreak = 0
                    unchangedCount += 1
                }
            } catch {
                lastChangedSnapshot = nil
                changedStreak = 0
                sawError = true
                lastError = error.localizedDescription
            }
            if attempt < totalAttempts && retryDelayMilliseconds > 0 {
                sleep(Double(retryDelayMilliseconds) / 1000.0)
            }
        }

        if unchangedCount >= requiredConsistent && !sawError {
            return PostActionReconciliationResult(
                outcome: .noEffect,
                attempts: totalAttempts,
                detail: "Settled AX tree matched pre-action snapshot across \(unchangedCount) consistent observation(s)."
            )
        }
        if sawError {
            return PostActionReconciliationResult(
                outcome: .outcomeUnknown,
                attempts: totalAttempts,
                detail: "Post-action observation errored (unchanged=\(unchangedCount)/\(totalAttempts)): \(lastError ?? "unknown error")."
            )
        }
        return PostActionReconciliationResult(
            outcome: .outcomeUnknown,
            attempts: totalAttempts,
            detail: "Post-action state did not persist consistently across \(requiredConsistent) consecutive observation(s)."
        )
    }
}

private extension Int {
    func checkedMultiplied(by other: Int) -> Int? {
        let (value, overflow) = multipliedReportingOverflow(by: other)
        return overflow ? nil : value
    }
}
