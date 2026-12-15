import Foundation

/// Semantic role determining dual WCAG 2.2 AA and APCA `Lc` contrast thresholds.
public enum ContrastRole: String, CaseIterable, Codable, Hashable, Sendable {
    case bodyText = "body-text"
    case largeText = "large-text"
    case headline = "headline"
    case uiComponent = "ui-component"

    /// Minimum WCAG 2.2 AA contrast ratio.
    public var defaultMinWCAG: Double {
        switch self {
        case .bodyText: 4.5
        case .largeText, .headline, .uiComponent: 3.0
        }
    }

    /// Minimum APCA absolute `|Lc|` lightness contrast.
    public var defaultMinAPCALc: Double {
        switch self {
        case .bodyText: 75.0
        case .largeText, .headline: 60.0
        case .uiComponent: 45.0
        }
    }
}

/// Specification of a foreground/background token pair to audit.
public struct ContrastPairSpec: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let foregroundToken: String
    public let backgroundToken: String
    public let role: ContrastRole
    public let minWCAGOverride: Double?
    public let minAPCALcOverride: Double?

    public init(
        name: String,
        foregroundToken: String,
        backgroundToken: String,
        role: ContrastRole,
        minWCAGOverride: Double? = nil,
        minAPCALcOverride: Double? = nil
    ) {
        self.name = name
        self.foregroundToken = foregroundToken
        self.backgroundToken = backgroundToken
        self.role = role
        self.minWCAGOverride = minWCAGOverride
        self.minAPCALcOverride = minAPCALcOverride
    }

    public var requiredWCAG: Double { minWCAGOverride ?? role.defaultMinWCAG }
    public var requiredAPCALc: Double { minAPCALcOverride ?? role.defaultMinAPCALc }
}

/// Detailed dual-engine contrast audit result for one foreground/background pair.
public struct ContrastAuditFinding: Codable, Hashable, Sendable, Identifiable {
    public var id: String { pairName }
    public let pairName: String
    public let foregroundToken: String
    public let backgroundToken: String
    public let role: ContrastRole
    public let wcagRatio: Double
    public let wcagRequired: Double
    public let wcagPassed: Bool
    /// Signed APCA `Lc` (positive = dark text on light bg, negative = light text on dark bg).
    public let apcaLc: Double
    public let apcaRequired: Double
    public let apcaPassed: Bool
    public let missingTokenError: String?

    public var passed: Bool {
        missingTokenError == nil && wcagPassed && apcaPassed
    }

    public init(
        pairName: String,
        foregroundToken: String,
        backgroundToken: String,
        role: ContrastRole,
        wcagRatio: Double,
        wcagRequired: Double,
        wcagPassed: Bool,
        apcaLc: Double,
        apcaRequired: Double,
        apcaPassed: Bool,
        missingTokenError: String? = nil
    ) {
        self.pairName = pairName
        self.foregroundToken = foregroundToken
        self.backgroundToken = backgroundToken
        self.role = role
        self.wcagRatio = wcagRatio
        self.wcagRequired = wcagRequired
        self.wcagPassed = wcagPassed
        self.apcaLc = apcaLc
        self.apcaRequired = apcaRequired
        self.apcaPassed = apcaPassed
        self.missingTokenError = missingTokenError
    }
}

/// Aggregated contrast audit report across all checked pairs.
public struct ContrastAuditReport: Codable, Hashable, Sendable {
    public let findings: [ContrastAuditFinding]

    public var passed: Bool {
        findings.allSatisfy(\.passed)
    }

    public var failedFindings: [ContrastAuditFinding] {
        findings.filter { !$0.passed }
    }

    public init(findings: [ContrastAuditFinding]) {
        self.findings = findings
    }
}

/// Dual WCAG 2.2 AA + APCA `Lc` contrast auditor for resolved DTCG token sets.
public struct ContrastAuditor: Sendable {
    public init() {}

    /// Evaluates a single color pair directly against WCAG 2.2 AA and APCA `Lc`.
    public func evaluate(
        name: String,
        foreground: SRGBColor,
        background: SRGBColor,
        role: ContrastRole,
        minWCAG: Double? = nil,
        minAPCALc: Double? = nil
    ) -> ContrastAuditFinding {
        let reqWCAG = minWCAG ?? role.defaultMinWCAG
        let reqAPCA = minAPCALc ?? role.defaultMinAPCALc
        let wcag = SRGBColor.wcagContrastRatio(foreground: foreground, background: background)
        let apca = SRGBColor.apcaContrastLc(text: foreground, background: background)
        return ContrastAuditFinding(
            pairName: name,
            foregroundToken: foreground.hexString,
            backgroundToken: background.hexString,
            role: role,
            wcagRatio: wcag,
            wcagRequired: reqWCAG,
            wcagPassed: wcag >= reqWCAG,
            apcaLc: apca,
            apcaRequired: reqAPCA,
            apcaPassed: abs(apca) >= reqAPCA
        )
    }

    /// Audits explicit pairs plus any pairs declared via `$extensions["com.faber.contrastAgainst"]`.
    public func audit(
        tokens: ResolvedTokenSet,
        pairs: [ContrastPairSpec] = []
    ) -> ContrastAuditReport {
        var allPairs = pairs
        var seenNames = Set(pairs.map(\.name))

        // Auto-discover extension-declared pairs
        for token in tokens.tokens where token.type == .color {
            if let bgPath = token.extensions["com.faber.contrastAgainst"] {
                let roleStr = token.extensions["com.faber.contrastRole"] ?? ContrastRole.bodyText.rawValue
                let role = ContrastRole(rawValue: roleStr) ?? .bodyText
                let name = "\(token.path) on \(bgPath)"
                if !seenNames.contains(name) {
                    seenNames.insert(name)
                    allPairs.append(ContrastPairSpec(
                        name: name,
                        foregroundToken: token.path,
                        backgroundToken: bgPath,
                        role: role
                    ))
                }
            }
        }

        // If no explicit or extension pairs were provided, probe canonical semantic pairs when present
        if allPairs.isEmpty {
            let defaults: [(String, String, ContrastRole)] = [
                ("color.text.primary", "color.surface.canvas", .bodyText),
                ("color.text.secondary", "color.surface.canvas", .bodyText),
                ("color.accent.foreground", "color.accent.primary", .uiComponent),
                ("color.border.subtle", "color.surface.canvas", .uiComponent),
            ]
            for (fg, bg, role) in defaults {
                if tokens.color(at: fg) != nil, tokens.color(at: bg) != nil {
                    allPairs.append(ContrastPairSpec(
                        name: "\(fg) on \(bg)",
                        foregroundToken: fg,
                        backgroundToken: bg,
                        role: role
                    ))
                }
            }
        }

        let findings = allPairs.map { pair -> ContrastAuditFinding in
            guard let fg = tokens.color(at: pair.foregroundToken) else {
                return ContrastAuditFinding(
                    pairName: pair.name,
                    foregroundToken: pair.foregroundToken,
                    backgroundToken: pair.backgroundToken,
                    role: pair.role,
                    wcagRatio: 0,
                    wcagRequired: pair.requiredWCAG,
                    wcagPassed: false,
                    apcaLc: 0,
                    apcaRequired: pair.requiredAPCALc,
                    apcaPassed: false,
                    missingTokenError: "Missing foreground color token '\(pair.foregroundToken)'."
                )
            }
            guard let bg = tokens.color(at: pair.backgroundToken) else {
                return ContrastAuditFinding(
                    pairName: pair.name,
                    foregroundToken: pair.foregroundToken,
                    backgroundToken: pair.backgroundToken,
                    role: pair.role,
                    wcagRatio: 0,
                    wcagRequired: pair.requiredWCAG,
                    wcagPassed: false,
                    apcaLc: 0,
                    apcaRequired: pair.requiredAPCALc,
                    apcaPassed: false,
                    missingTokenError: "Missing background color token '\(pair.backgroundToken)'."
                )
            }
            let wcag = SRGBColor.wcagContrastRatio(foreground: fg, background: bg)
            let apca = SRGBColor.apcaContrastLc(text: fg, background: bg)
            return ContrastAuditFinding(
                pairName: pair.name,
                foregroundToken: pair.foregroundToken,
                backgroundToken: pair.backgroundToken,
                role: pair.role,
                wcagRatio: wcag,
                wcagRequired: pair.requiredWCAG,
                wcagPassed: wcag >= pair.requiredWCAG,
                apcaLc: apca,
                apcaRequired: pair.requiredAPCALc,
                apcaPassed: abs(apca) >= pair.requiredAPCALc
            )
        }

        return ContrastAuditReport(findings: findings)
    }
}
