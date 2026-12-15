import CryptoKit
import FaberSpecRegistry
import Foundation

/// Deterministic emitted design-system file artifact with SHA-256 provenance lock hashes.
public struct EmittedTokenArtifact: Codable, Hashable, Sendable {
    public let ecosystem: TokenEcosystem
    public let fileName: String
    public let content: String
    /// SHA-256 hex digest of `content` (UTF-8).
    public let sha256: String
    /// Canonical SHA-256 hex digest of the resolved `tokens.json` input.
    public let sourceTokensSHA256: String

    public init(
        ecosystem: TokenEcosystem,
        fileName: String,
        content: String,
        sha256: String,
        sourceTokensSHA256: String
    ) {
        self.ecosystem = ecosystem
        self.fileName = fileName
        self.content = content
        self.sha256 = sha256
        self.sourceTokensSHA256 = sourceTokensSHA256
    }
}

/// Deterministic SHA-256 lock hash generator for resolved tokens and emitted DS artifacts.
public enum TokenLockHash {
    public static func sha256Hex(of string: String) -> String {
        sha256Hex(of: Data(string.utf8))
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Computes a deterministic canonical SHA-256 over the sorted resolved token set.
    public static func canonicalTokensHash(for tokens: ResolvedTokenSet) -> String {
        var lines: [String] = []
        lines.reserveCapacity(tokens.tokens.count)
        for token in tokens.tokens.sorted(by: { $0.path < $1.path }) {
            lines.append("\(token.path)|\(token.type.rawValue)|\(canonicalValueString(token.value))")
        }
        return sha256Hex(of: lines.joined(separator: "\n"))
    }

    private static func canonicalValueString(_ value: ResolvedTokenValue) -> String {
        switch value {
        case .color(let c):
            return c.hexString
        case .dimension(let d):
            return "\(formatNumber(d.value))\(d.unit.rawValue)"
        case .fontFamily(let f):
            return f.joined(separator: ",")
        case .fontWeight(let w):
            return "\(w)"
        case .durationMs(let ms):
            return "\(formatNumber(ms))ms"
        case .cubicBezier(let b):
            return b.map(formatNumber).joined(separator: ",")
        case .number(let n):
            return formatNumber(n)
        case .typography(let t):
            return "\(t.fontFamily.joined(separator: ","))|\(formatNumber(t.fontSize.value))\(t.fontSize.unit.rawValue)|\(t.fontWeight)|\(formatNumber(t.lineHeight))"
        case .string(let s):
            return s
        }
    }

    fileprivate static func formatNumber(_ value: Double) -> String {
        if abs(value.rounded() - value) < 1e-9 {
            return String(Int64(value.rounded()))
        }
        var formatted = String(format: "%.4f", value)
        while formatted.contains(".") && formatted.hasSuffix("0") {
            formatted.removeLast()
        }
        if formatted.hasSuffix(".") {
            formatted.removeLast()
        }
        return formatted
    }
}

/// Emits deterministic, zero-Faber-runtime design-system token files across all 6 ecosystems.
public struct TokenEmitter: Sendable {
    public init() {}

    /// Emits a deterministic DS token artifact for a single ecosystem.
    public func emit(
        tokens: ResolvedTokenSet,
        ecosystem: TokenEcosystem
    ) -> EmittedTokenArtifact {
        let sourceHash = TokenLockHash.canonicalTokensHash(for: tokens)
        let content: String
        switch ecosystem {
        case .swift:
            content = emitSwift(tokens: tokens, sourceHash: sourceHash)
        case .css:
            content = emitCSS(tokens: tokens, sourceHash: sourceHash)
        case .kotlin:
            content = emitKotlin(tokens: tokens, sourceHash: sourceHash)
        case .xaml:
            content = emitXAML(tokens: tokens, sourceHash: sourceHash)
        case .rust:
            content = emitRust(tokens: tokens, sourceHash: sourceHash)
        case .arkts:
            content = emitArkTS(tokens: tokens, sourceHash: sourceHash)
        }
        let artifactHash = TokenLockHash.sha256Hex(of: content)
        return EmittedTokenArtifact(
            ecosystem: ecosystem,
            fileName: ecosystem.fileName,
            content: content,
            sha256: artifactHash,
            sourceTokensSHA256: sourceHash
        )
    }

    /// Emits deterministic DS token artifacts for all 6 ecosystems.
    public func emitAll(tokens: ResolvedTokenSet) -> [TokenEcosystem: EmittedTokenArtifact] {
        var result: [TokenEcosystem: EmittedTokenArtifact] = [:]
        for eco in TokenEcosystem.allCases {
            result[eco] = emit(tokens: tokens, ecosystem: eco)
        }
        return result
    }

    // MARK: - 1. SwiftUI (`DS.swift`)

    private func emitSwift(tokens: ResolvedTokenSet, sourceHash: String) -> String {
        var lines: [String] = [
            "// Generated by FaberTokens — DO NOT EDIT MANUALLY.",
            "// provenance-sha256: \(sourceHash)",
            "import SwiftUI",
            "",
            "public enum DS: Sendable {",
            "    public static let provenanceSHA256: String = \"\(sourceHash)\"",
            "",
            "    public enum ColorToken: Sendable {",
        ]

        for token in tokens.tokens {
            if case .color(let c) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append(String(
                    format: "        public static let %@ = Color(.sRGB, red: %.6f, green: %.6f, blue: %.6f, opacity: %.6f)",
                    id, c.r, c.g, c.b, c.a
                ))
            }
        }
        lines.append("    }")
        lines.append("")
        lines.append("    public enum DimensionToken: Sendable {")
        for token in tokens.tokens {
            if case .dimension(let d) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append("        public static let \(id): CGFloat = \(TokenLockHash.formatNumber(d.logicalPoints))")
            }
        }
        lines.append("    }")
        lines.append("")
        lines.append("    public enum TypographyToken: Sendable {")
        for token in tokens.tokens {
            if case .typography(let t) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append("        public static let \(id)Size: CGFloat = \(TokenLockHash.formatNumber(t.fontSize.logicalPoints))")
                lines.append("        public static let \(id)LineHeight: CGFloat = \(TokenLockHash.formatNumber(t.lineHeight))")
                lines.append("        public static let \(id)Weight: Int = \(t.fontWeight)")
            }
        }
        lines.append("    }")
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - 2. Web CSS (`tokens.css`)

    private func emitCSS(tokens: ResolvedTokenSet, sourceHash: String) -> String {
        var lines: [String] = [
            "/* Generated by FaberTokens — DO NOT EDIT MANUALLY. */",
            "/* provenance-sha256: \(sourceHash) */",
            ":root {",
            "  --ds-provenance-sha256: \"\(sourceHash)\";",
        ]
        for token in tokens.tokens {
            let varName = "--ds-\(Self.kebabCaseIdentifier(token.path))"
            switch token.value {
            case .color(let c):
                lines.append("  \(varName): \(c.hexString);")
            case .dimension(let d):
                let cssUnit = Self.cssUnit(for: d.unit)
                lines.append("  \(varName): \(TokenLockHash.formatNumber(d.value))\(cssUnit);")
            case .fontFamily(let f):
                lines.append("  \(varName): \(f.map { "\"\($0)\"" }.joined(separator: ", "));")
            case .fontWeight(let w):
                lines.append("  \(varName): \(w);")
            case .durationMs(let ms):
                lines.append("  \(varName): \(TokenLockHash.formatNumber(ms))ms;")
            case .cubicBezier(let b):
                lines.append("  \(varName): cubic-bezier(\(b.map(TokenLockHash.formatNumber).joined(separator: ", ")));")
            case .number(let n):
                lines.append("  \(varName): \(TokenLockHash.formatNumber(n));")
            case .typography(let t):
                let cssUnit = Self.cssUnit(for: t.fontSize.unit)
                lines.append("  \(varName)-size: \(TokenLockHash.formatNumber(t.fontSize.value))\(cssUnit);")
                lines.append("  \(varName)-weight: \(t.fontWeight);")
                lines.append("  \(varName)-line-height: \(TokenLockHash.formatNumber(t.lineHeight));")
            case .string(let s):
                lines.append("  \(varName): \"\(s)\";")
            }
        }
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - 3. Android Compose Kotlin (`DSTokens.kt`)

    private func emitKotlin(tokens: ResolvedTokenSet, sourceHash: String) -> String {
        var lines: [String] = [
            "// Generated by FaberTokens — DO NOT EDIT MANUALLY.",
            "// provenance-sha256: \(sourceHash)",
            "package com.faber.generated",
            "",
            "import androidx.compose.ui.graphics.Color",
            "import androidx.compose.ui.unit.Dp",
            "import androidx.compose.ui.unit.TextUnit",
            "import androidx.compose.ui.unit.dp",
            "import androidx.compose.ui.unit.sp",
            "",
            "object DSTokens {",
            "    const val PROVENANCE_SHA256: String = \"\(sourceHash)\"",
            "",
            "    object Colors {",
        ]
        for token in tokens.tokens {
            if case .color(let c) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append("        val \(id): Color = Color(\(c.argbHexLiteral))")
            }
        }
        lines.append("    }")
        lines.append("")
        lines.append("    object Dimensions {")
        for token in tokens.tokens {
            if case .dimension(let d) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append("        val \(id): Dp = \(TokenLockHash.formatNumber(d.logicalPoints)).dp")
            }
        }
        lines.append("    }")
        lines.append("")
        lines.append("    object Typography {")
        for token in tokens.tokens {
            if case .typography(let t) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append("        val \(id)Size: TextUnit = \(TokenLockHash.formatNumber(t.fontSize.logicalPoints)).sp")
                lines.append("        const val \(id)LineHeightRatio: Float = \(TokenLockHash.formatNumber(t.lineHeight))f")
                lines.append("        const val \(id)Weight: Int = \(t.fontWeight)")
            }
        }
        lines.append("    }")
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - 4. Windows WinUI 3 XAML (`DSResources.xaml`)

    private func emitXAML(tokens: ResolvedTokenSet, sourceHash: String) -> String {
        var lines: [String] = [
            "<!-- Generated by FaberTokens — DO NOT EDIT MANUALLY. -->",
            "<!-- provenance-sha256: \(sourceHash) -->",
            "<ResourceDictionary",
            "    xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"",
            "    xmlns:x=\"http://schemas.microsoft.com/winfx/2006/xaml\">",
            "    <x:String x:Key=\"DSProvenanceSHA256\">\(sourceHash)</x:String>",
        ]
        for token in tokens.tokens {
            let key = "DS\(Self.pascalCaseIdentifier(token.path))"
            switch token.value {
            case .color(let c):
                lines.append("    <Color x:Key=\"\(key)\">\(c.xamlHexString)</Color>")
            case .dimension(let d):
                let num = TokenLockHash.formatNumber(d.logicalPoints)
                if token.path.lowercased().contains("radius") {
                    lines.append("    <CornerRadius x:Key=\"\(key)\">\(num)</CornerRadius>")
                } else {
                    lines.append("    <x:Double x:Key=\"\(key)\">\(num)</x:Double>")
                }
            case .typography(let t):
                lines.append("    <x:Double x:Key=\"\(key)Size\">\(TokenLockHash.formatNumber(t.fontSize.logicalPoints))</x:Double>")
                lines.append("    <x:Double x:Key=\"\(key)LineHeight\">\(TokenLockHash.formatNumber(t.lineHeight))</x:Double>")
            default:
                break
            }
        }
        lines.append("</ResourceDictionary>")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - 5. Linux GTK4 / Libadwaita Rust (`ds_tokens.rs`)

    private func emitRust(tokens: ResolvedTokenSet, sourceHash: String) -> String {
        var lines: [String] = [
            "// Generated by FaberTokens — DO NOT EDIT MANUALLY.",
            "// provenance-sha256: \(sourceHash)",
            "#![allow(dead_code)]",
            "",
            "pub const PROVENANCE_SHA256: &str = \"\(sourceHash)\";",
            "",
            "pub mod colors {",
        ]
        for token in tokens.tokens {
            if case .color(let c) = token.value {
                let id = Self.screamingSnakeIdentifier(token.path)
                lines.append("    pub const \(id): &str = \"\(c.hexString)\";")
            }
        }
        lines.append("}")
        lines.append("")
        lines.append("pub mod dimensions {")
        for token in tokens.tokens {
            if case .dimension(let d) = token.value {
                let id = Self.screamingSnakeIdentifier(token.path)
                lines.append("    pub const \(id): f64 = \(Self.rustFloatLiteral(d.logicalPoints));")
            }
        }
        lines.append("}")
        lines.append("")
        lines.append("pub mod typography {")
        for token in tokens.tokens {
            if case .typography(let t) = token.value {
                let id = Self.screamingSnakeIdentifier(token.path)
                lines.append("    pub const \(id)_SIZE: f64 = \(Self.rustFloatLiteral(t.fontSize.logicalPoints));")
                lines.append("    pub const \(id)_LINE_HEIGHT: f64 = \(Self.rustFloatLiteral(t.lineHeight));")
                lines.append("    pub const \(id)_WEIGHT: i32 = \(t.fontWeight);")
            }
        }
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - 6. HarmonyOS NEXT ArkTS (`DSTokens.ets`)

    private func emitArkTS(tokens: ResolvedTokenSet, sourceHash: String) -> String {
        var lines: [String] = [
            "// Generated by FaberTokens — DO NOT EDIT MANUALLY.",
            "// provenance-sha256: \(sourceHash)",
            "export const PROVENANCE_SHA256: string = '\(sourceHash)';",
            "",
            "export const DSColors = {",
        ]
        for token in tokens.tokens {
            if case .color(let c) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append("  \(id): '\(c.hexString)',")
            }
        }
        lines.append("} as const;")
        lines.append("")
        lines.append("export const DSDimensions = {")
        for token in tokens.tokens {
            if case .dimension(let d) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append("  \(id): \(TokenLockHash.formatNumber(d.logicalPoints)),")
            }
        }
        lines.append("} as const;")
        lines.append("")
        lines.append("export const DSTypography = {")
        for token in tokens.tokens {
            if case .typography(let t) = token.value {
                let id = Self.camelCaseIdentifier(token.path)
                lines.append("  \(id)Size: \(TokenLockHash.formatNumber(t.fontSize.logicalPoints)),")
                lines.append("  \(id)LineHeight: \(TokenLockHash.formatNumber(t.lineHeight)),")
                lines.append("  \(id)Weight: \(t.fontWeight),")
            }
        }
        lines.append("} as const;")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Identifier Helpers

    private static func tokenSegments(_ path: String) -> [String] {
        path.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
    }

    private static func camelCaseIdentifier(_ path: String) -> String {
        let parts = tokenSegments(path)
        guard let first = parts.first else { return "token" }
        let head = first.lowercased()
        let tail = parts.dropFirst().map { seg -> String in
            guard let c = seg.first else { return "" }
            return c.uppercased() + seg.dropFirst().lowercased()
        }
        let joined = ([head] + tail).joined()
        if joined.first?.isNumber == true {
            return "t\(joined)"
        }
        return joined
    }

    private static func pascalCaseIdentifier(_ path: String) -> String {
        let parts = tokenSegments(path)
        let joined = parts.map { seg -> String in
            guard let c = seg.first else { return "" }
            return c.uppercased() + seg.dropFirst().lowercased()
        }.joined()
        return joined.isEmpty ? "Token" : joined
    }

    private static func kebabCaseIdentifier(_ path: String) -> String {
        tokenSegments(path).map { $0.lowercased() }.joined(separator: "-")
    }

    private static func screamingSnakeIdentifier(_ path: String) -> String {
        let raw = tokenSegments(path).map { $0.uppercased() }.joined(separator: "_")
        if raw.first?.isNumber == true {
            return "T_\(raw)"
        }
        return raw.isEmpty ? "TOKEN" : raw
    }

    private static func cssUnit(for unit: DimensionUnit) -> String {
        switch unit {
        case .rem: "rem"
        case .em: "em"
        case .px, .pt, .dp, .sp, .vp, .fp: "px"
        }
    }

    private static func rustFloatLiteral(_ value: Double) -> String {
        let formatted = TokenLockHash.formatNumber(value)
        return formatted.contains(".") ? formatted : "\(formatted).0"
    }
}
