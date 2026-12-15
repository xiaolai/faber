import Foundation

/// Rule specifying a concentric corner-radius relationship: `R_inner = max(0, R_outer - inset)`.
public struct ConcentricRadiusRule: Codable, Hashable, Sendable {
    public let outerRadiusToken: String
    public let innerRadiusToken: String
    public let insetToken: String
    public let tolerancePt: Double

    public init(
        outerRadiusToken: String,
        innerRadiusToken: String,
        insetToken: String,
        tolerancePt: Double = 0.5
    ) {
        self.outerRadiusToken = outerRadiusToken
        self.innerRadiusToken = innerRadiusToken
        self.insetToken = insetToken
        self.tolerancePt = tolerancePt
    }
}

/// Violation emitted by `TypographyCraftValidator`.
public struct CraftViolation: Codable, Hashable, Sendable, Identifiable {
    public var id: String { "\(code):\(tokenPath)" }
    public let code: String
    public let tokenPath: String
    public let message: String

    public init(code: String, tokenPath: String, message: String) {
        self.code = code
        self.tokenPath = tokenPath
        self.message = message
    }
}

/// Result of typography & concentric geometry validation.
public struct CraftValidationReport: Codable, Hashable, Sendable {
    public let violations: [CraftViolation]

    public var passed: Bool { violations.isEmpty }

    public init(violations: [CraftViolation]) {
        self.violations = violations
    }
}

/// Enforces Faber typography & geometry craft invariants:
/// 1. Forbids raw `px` units on body/text typography sizes.
/// 2. Enforces `1.5×–1.7×` CJK+Latin body leading.
/// 3. Validates concentric radii `R_inner = max(0, R_outer - inset)`.
public struct TypographyCraftValidator: Sendable {
    public let minCJKLeading: Double
    public let maxCJKLeading: Double

    public init(minCJKLeading: Double = 1.5, maxCJKLeading: Double = 1.7) {
        self.minCJKLeading = minCJKLeading
        self.maxCJKLeading = maxCJKLeading
    }

    public func validate(
        tokens: ResolvedTokenSet,
        concentricRules: [ConcentricRadiusRule] = []
    ) -> CraftValidationReport {
        var violations: [CraftViolation] = []

        // 1 & 2. Typography checks (composite typography tokens & dimension fontSize tokens)
        for token in tokens.tokens {
            let lowerPath = token.path.lowercased()
            let isBodyToken = lowerPath.contains("body")
                || token.extensions["com.faber.role"]?.lowercased() == "body"

            switch token.value {
            case .typography(let typo):
                if isBodyToken && typo.fontSize.unit == .px {
                    violations.append(CraftViolation(
                        code: "TYPO-RAW-PX",
                        tokenPath: token.path,
                        message: "Body typography token '\(token.path)' uses raw 'px' (\(typo.fontSize.value)px); use scalable logical units (rem/pt/sp/fp)."
                    ))
                }
                if isBodyToken && (typo.lineHeight < minCJKLeading || typo.lineHeight > maxCJKLeading) {
                    violations.append(CraftViolation(
                        code: "TYPO-CJK-LEADING",
                        tokenPath: token.path,
                        message: "Body typography token '\(token.path)' has lineHeight \(typo.lineHeight); CJK+Latin discipline requires \(minCJKLeading)–\(maxCJKLeading)."
                    ))
                }
            case .dimension(let dim):
                if isBodyToken && (lowerPath.contains("font") || lowerPath.contains("size") || lowerPath.contains("text")) && dim.unit == .px {
                    violations.append(CraftViolation(
                        code: "TYPO-RAW-PX",
                        tokenPath: token.path,
                        message: "Body font size token '\(token.path)' uses raw 'px' (\(dim.value)px); use scalable logical units (rem/pt/sp/fp)."
                    ))
                }
            default:
                break
            }
        }

        // 3. Concentric radii checks (explicit + extension-declared)
        var allRules = concentricRules
        for token in tokens.tokens where token.type == .dimension {
            if let parent = token.extensions["com.faber.concentricParent"],
               let inset = token.extensions["com.faber.concentricInset"] {
                allRules.append(ConcentricRadiusRule(
                    outerRadiusToken: parent,
                    innerRadiusToken: token.path,
                    insetToken: inset
                ))
            }
        }

        for rule in allRules {
            guard let outer = tokens.dimension(at: rule.outerRadiusToken) else {
                violations.append(CraftViolation(
                    code: "GEO-CONCENTRIC-MISSING",
                    tokenPath: rule.outerRadiusToken,
                    message: "Concentric radius rule missing outer radius token '\(rule.outerRadiusToken)'."
                ))
                continue
            }
            guard let inner = tokens.dimension(at: rule.innerRadiusToken) else {
                violations.append(CraftViolation(
                    code: "GEO-CONCENTRIC-MISSING",
                    tokenPath: rule.innerRadiusToken,
                    message: "Concentric radius rule missing inner radius token '\(rule.innerRadiusToken)'."
                ))
                continue
            }
            guard let inset = tokens.dimension(at: rule.insetToken) else {
                violations.append(CraftViolation(
                    code: "GEO-CONCENTRIC-MISSING",
                    tokenPath: rule.insetToken,
                    message: "Concentric radius rule missing inset token '\(rule.insetToken)'."
                ))
                continue
            }

            let expectedInner = max(0.0, outer.logicalPoints - inset.logicalPoints)
            let actualInner = inner.logicalPoints
            if abs(actualInner - expectedInner) > rule.tolerancePt {
                violations.append(CraftViolation(
                    code: "GEO-CONCENTRIC-MISMATCH",
                    tokenPath: rule.innerRadiusToken,
                    message: "Concentric radius '\(rule.innerRadiusToken)' is \(actualInner)pt, expected max(0, \(outer.logicalPoints) - \(inset.logicalPoints)) = \(expectedInner)pt (tolerance ±\(rule.tolerancePt)pt)."
                ))
            }
        }

        return CraftValidationReport(violations: violations)
    }
}
