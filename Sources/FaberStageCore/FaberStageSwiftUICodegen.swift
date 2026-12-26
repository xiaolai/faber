import Foundation

/// Deterministic, pure SwiftUI code generator gated by the proved Rust
/// `stage_export_purity_guard` kernel (`op = 5`).
public struct StageExportResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let purityCode: UInt64
    public let variantID: String
    public let locale: String
    public let structName: String
    public let source: String
    public let error: String?
}

public enum FaberStageSwiftUICodegen {
    public static func export(
        document: StageMockDocument,
        variantID: String? = nil,
        locale: StageLocale? = nil,
        sourceMutated: Bool = false
    ) -> StageExportResult {
        let effectiveLocale = locale ?? StageLocale(rawValue: document.locale) ?? .en
        let validation = StageDocumentLoader.validate(
            document,
            requestedVariantID: variantID,
            overrideLocale: effectiveLocale
        )
        let structName = makeStructName(documentID: document.id, variantID: validation.activeVariantID ?? document.activeVariant)

        guard validation.ok,
              let idx = validation.activeVariantIndex,
              document.variants.indices.contains(idx) else {
            let code = StageKernelBridge.exportPurityGuard(
                accepted: false,
                sourceMutated: sourceMutated,
                deterministicAST: true,
                containsHTML: false,
                containsMagicNumber: false,
                hasUnguardedGlass: false
            )
            return StageExportResult(
                ok: false,
                purityCode: code,
                variantID: variantID ?? document.activeVariant,
                locale: effectiveLocale.rawValue,
                structName: structName,
                source: "",
                error: validation.errors.joined(separator: "; ")
            )
        }

        let variant = document.variants[idx]
        let source = generateSwiftUI(
            document: document,
            variant: variant,
            locale: effectiveLocale,
            structName: structName
        )

        let containsHTML = detectHTML(source)
        let containsMagicNumber = detectMagicNumberOutsideTokens(source)
        let hasUnguardedGlass = detectUnguardedGlass(source)

        let code = StageKernelBridge.exportPurityGuard(
            accepted: true,
            sourceMutated: sourceMutated,
            deterministicAST: true,
            containsHTML: containsHTML,
            containsMagicNumber: containsMagicNumber,
            hasUnguardedGlass: hasUnguardedGlass
        )

        guard code == 0 else {
            return StageExportResult(
                ok: false,
                purityCode: code,
                variantID: variant.id,
                locale: effectiveLocale.rawValue,
                structName: structName,
                source: "",
                error: "Export blocked by stage_export_purity_guard (code \(code))."
            )
        }

        return StageExportResult(
            ok: true,
            purityCode: 0,
            variantID: variant.id,
            locale: effectiveLocale.rawValue,
            structName: structName,
            source: source,
            error: nil
        )
    }

    private static func makeStructName(documentID: String, variantID: String) -> String {
        let parts = (documentID + " " + variantID)
            .split { !$0.isLetter && !$0.isNumber }
            .map { part in
                part.prefix(1).uppercased() + part.dropFirst().lowercased()
            }
        let joined = parts.joined()
        if joined.isEmpty { return "FaberStageMockView" }
        if joined.first?.isNumber == true { return "Mock" + joined + "View" }
        return joined + "View"
    }

    private static func sanitizeComment(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F {
                result.append(" ")
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    private static func swiftString(_ value: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": escaped.append("\\\\")
            case "\"": escaped.append("\\\"")
            case "\n": escaped.append("\\n")
            case "\r": escaped.append("\\r")
            case "\t": escaped.append("\\t")
            case "\0": escaped.append("\\0")
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    escaped.append(String(format: "\\u{%X}", scalar.value))
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"\(escaped)\""
    }

    private static func generateSwiftUI(
        document: StageMockDocument,
        variant: StageVariant,
        locale: StageLocale,
        structName: String
    ) -> String {
        let tokensName = structName + "Tokens"
        let safeDocID = sanitizeComment(document.id)
        let safeVariantID = sanitizeComment(variant.id)
        let safeVariantLabel = sanitizeComment(variant.resolvedLabel(for: locale))
        var lines: [String] = []
        lines.append("import SwiftUI")
        lines.append("")
        lines.append("// Generated deterministically by Faber Stage (`stage.mock.v1`).")
        lines.append("// Screen: \(safeDocID) | Variant: \(safeVariantID) (\(safeVariantLabel)) | Locale: \(locale.rawValue)")
        lines.append("")
        lines.append("enum \(tokensName) {")
        lines.append("    static let spaceSM: CGFloat = 8")
        lines.append("    static let spaceMD: CGFloat = 12")
        lines.append("    static let spaceLG: CGFloat = 16")
        lines.append("    static let radiusMD: CGFloat = 12")
        lines.append("    static let radiusLG: CGFloat = 16")
        lines.append("    static let sidebarWidth: CGFloat = 216")
        lines.append("    static let inspectorWidth: CGFloat = 276")
        lines.append("    static let strokeOpacity: Double = 0.14")
        lines.append("    static let strokeWidth: CGFloat = 1")
        lines.append("}")
        lines.append("")
        lines.append("struct \(structName): View {")
        lines.append("    @State private var toggleStates: [String: Bool] = [:]")
        lines.append("    @State private var pickerStates: [String: Int] = [:]")
        lines.append("")
        lines.append("    var body: some View {")
        lines.append(contentsOf: emitNode(variant.root, locale: locale, structName: structName, tokens: tokensName, indent: "        "))
        lines.append("    }")
        lines.append("")
        lines.append("    private func toggleBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {")
        lines.append("        Binding(")
        lines.append("            get: { toggleStates[key] ?? defaultValue },")
        lines.append("            set: { toggleStates[key] = $0 }")
        lines.append("        )")
        lines.append("    }")
        lines.append("")
        lines.append("    private func pickerBinding(_ key: String, defaultValue: Int) -> Binding<Int> {")
        lines.append("        Binding(")
        lines.append("            get: { pickerStates[key] ?? defaultValue },")
        lines.append("            set: { pickerStates[key] = $0 }")
        lines.append("        )")
        lines.append("    }")
        lines.append("}")
        lines.append("")
        lines.append("private struct \(structName)CardSurface: ViewModifier {")
        lines.append("    func body(content: Content) -> some View {")
        lines.append("        content")
        lines.append("            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: \(tokensName).radiusMD))")
        lines.append("            .overlay(RoundedRectangle(cornerRadius: \(tokensName).radiusMD).stroke(Color.primary.opacity(\(tokensName).strokeOpacity), lineWidth: \(tokensName).strokeWidth))")
        lines.append("    }")
        lines.append("}")
        lines.append("")
        lines.append("#Preview {")
        lines.append("    \(structName)()")
        lines.append("}")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private static func emitNode(_ node: StageNode, locale: StageLocale, structName: String, tokens: String, indent: String) -> [String] {
        guard let kind = node.kind else {
            return ["\(indent)EmptyView()"]
        }
        let children = node.children ?? []
        let nextIndent = indent + "    "
        var out: [String] = []

        switch kind {
        case .navigationSplit:
            let sidebar = children.first { $0.kind == .sidebar }
            let detail = children.first { $0.kind == .detail }
            let inspector = children.first { $0.kind == .inspector }
            out.append("\(indent)NavigationSplitView {")
            if let sidebar {
                out.append(contentsOf: emitNode(sidebar, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            } else {
                out.append("\(nextIndent)List {}")
            }
            out.append("\(indent)} detail: {")
            if let detail {
                out.append(contentsOf: emitNode(detail, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            } else {
                out.append("\(nextIndent)VStack {}")
            }
            out.append("\(indent)}")
            if let inspector {
                out.append("\(indent).inspector(isPresented: .constant(true)) {")
                out.append(contentsOf: emitNode(inspector, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
                out.append("\(indent)}")
            }
        case .sidebar:
            out.append("\(indent)List {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
            out.append("\(indent).listStyle(.sidebar)")
            out.append("\(indent).navigationSplitViewColumnWidth(ideal: \(tokens).sidebarWidth)")
        case .detail:
            out.append("\(indent)ScrollView {")
            out.append("\(nextIndent)VStack(alignment: .leading, spacing: \(tokens).spaceLG) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent + "    "))
            }
            out.append("\(nextIndent)}")
            out.append("\(nextIndent).padding(\(tokens).spaceLG)")
            out.append("\(indent)}")
            out.append("\(indent).background(Color(nsColor: .windowBackgroundColor))")
        case .inspector:
            out.append("\(indent)ScrollView {")
            out.append("\(nextIndent)VStack(alignment: .leading, spacing: \(tokens).spaceMD) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent + "    "))
            }
            out.append("\(nextIndent)}")
            out.append("\(nextIndent).padding(\(tokens).spaceLG)")
            out.append("\(indent)}")
            out.append("\(indent).frame(idealWidth: \(tokens).inspectorWidth)")
        case .toolbar:
            out.append("\(indent)HStack(spacing: \(tokens).spaceSM) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
            out.append("\(indent).padding(.horizontal, \(tokens).spaceLG)")
            out.append("\(indent).padding(.vertical, \(tokens).spaceSM)")
        case .list:
            out.append("\(indent)VStack(alignment: .leading, spacing: \(tokens).spaceSM) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
        case .form:
            out.append("\(indent)Form {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
            out.append("\(indent).formStyle(.grouped)")
        case .section:
            let header = node.resolvedTitle(for: locale) ?? ""
            if header.isEmpty {
                out.append("\(indent)Section {")
            } else {
                out.append("\(indent)Section(\(swiftString(header))) {")
            }
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
        case .card:
            out.append("\(indent)VStack(alignment: .leading, spacing: \(tokens).spaceMD) {")
            if let title = node.resolvedTitle(for: locale), !title.isEmpty {
                out.append("\(nextIndent)Text(\(swiftString(title))).font(.headline)")
            }
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
            out.append("\(indent).padding(\(tokens).spaceLG)")
            out.append("\(indent).frame(maxWidth: .infinity, alignment: .leading)")
            out.append("\(indent).modifier(\(structName)CardSurface())")
        case .glassGroup:
            out.append("\(indent)if #available(macOS 26, *) {")
            out.append("\(nextIndent)GlassEffectContainer(spacing: \(tokens).spaceSM) {")
            out.append("\(nextIndent)    HStack(spacing: \(tokens).spaceMD) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent + "        "))
            }
            out.append("\(nextIndent)    }")
            out.append("\(nextIndent)    .padding(\(tokens).spaceMD)")
            out.append("\(nextIndent)    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: \(tokens).radiusLG))")
            out.append("\(nextIndent)}")
            out.append("\(indent)} else {")
            out.append("\(nextIndent)HStack(spacing: \(tokens).spaceMD) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent + "    "))
            }
            out.append("\(nextIndent)}")
            out.append("\(nextIndent).padding(\(tokens).spaceMD)")
            out.append("\(nextIndent).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: \(tokens).radiusLG))")
            out.append("\(indent)}")
        case .metric:
            let label = node.resolvedTitle(for: locale) ?? ""
            let value = node.resolvedValue(for: locale) ?? ""
            let symbol = node.symbol ?? "chart.bar.fill"
            out.append("\(indent)VStack(alignment: .leading, spacing: \(tokens).spaceSM) {")
            out.append("\(nextIndent)Label(\(swiftString(label)), systemImage: \(swiftString(symbol)))")
            out.append("\(nextIndent)    .font(.subheadline)")
            out.append("\(nextIndent)    .foregroundStyle(.secondary)")
            out.append("\(nextIndent)Text(\(swiftString(value)))")
            out.append("\(nextIndent)    .font(.title.bold())")
            out.append("\(nextIndent)    .monospacedDigit()")
            if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                out.append("\(nextIndent)Text(\(swiftString(subtitle)))")
                out.append("\(nextIndent)    .font(.caption)")
                out.append("\(nextIndent)    .foregroundStyle(.secondary)")
            }
            out.append("\(indent)}")
            out.append("\(indent).frame(maxWidth: .infinity, alignment: .leading)")
            out.append("\(indent).padding(\(tokens).spaceMD)")
        case .button:
            let label = node.resolvedTitle(for: locale) ?? "Action"
            if let symbol = node.symbol, !symbol.isEmpty {
                out.append("\(indent)Button(\(swiftString(label)), systemImage: \(swiftString(symbol))) {}")
            } else {
                out.append("\(indent)Button(\(swiftString(label))) {}")
            }
            switch node.buttonStyle ?? .bordered {
            case .borderedProminent:
                out.append("\(indent)    .buttonStyle(.borderedProminent)")
            case .glass:
                out.append("\(indent)    .buttonStyle(.bordered)")
            case .glassProminent:
                out.append("\(indent)    .buttonStyle(.borderedProminent)")
            case .plain:
                out.append("\(indent)    .buttonStyle(.plain)")
            case .bordered:
                out.append("\(indent)    .buttonStyle(.bordered)")
            }
        case .toggle:
            let label = node.resolvedTitle(for: locale) ?? ""
            let def = node.isOn ?? false
            out.append("\(indent)Toggle(\(swiftString(label)), isOn: toggleBinding(\(swiftString(node.id)), defaultValue: \(def)))")
        case .picker:
            let label = node.resolvedTitle(for: locale) ?? ""
            let options = node.resolvedOptions(for: locale)
            let def = min(max(0, node.selectedOption ?? 0), max(0, options.count - 1))
            out.append("\(indent)Picker(\(swiftString(label)), selection: pickerBinding(\(swiftString(node.id)), defaultValue: \(def))) {")
            for (index, option) in options.enumerated() {
                out.append("\(nextIndent)Text(\(swiftString(option))).tag(\(index))")
            }
            out.append("\(indent)}")
            if options.count >= 2 && node.pickerStyle == "segmented" {
                out.append("\(indent).pickerStyle(.segmented)")
            }
        case .badge:
            let label = node.resolvedTitle(for: locale) ?? ""
            let symbol = node.symbol ?? "checkmark.circle.fill"
            out.append("\(indent)Label(\(swiftString(label)), systemImage: \(swiftString(symbol)))")
            out.append("\(indent)    .font(.caption.weight(.medium))")
            out.append("\(indent)    .padding(.horizontal, \(tokens).spaceSM)")
            out.append("\(indent)    .padding(.vertical, \(tokens).spaceSM)")
            out.append("\(indent)    .background(Color.accentColor.opacity(\(tokens).strokeOpacity), in: Capsule())")
        case .emptyState:
            let title = node.resolvedTitle(for: locale) ?? ""
            let subtitle = node.resolvedSubtitle(for: locale) ?? ""
            let symbol = node.symbol ?? "tray"
            out.append("\(indent)ContentUnavailableView(\(swiftString(title)), systemImage: \(swiftString(symbol)), description: Text(\(swiftString(subtitle))))")
        case .banner:
            let title = node.resolvedTitle(for: locale) ?? ""
            let subtitle = node.resolvedSubtitle(for: locale) ?? ""
            let symbol = node.symbol ?? "info.circle.fill"
            out.append("\(indent)HStack(alignment: .center, spacing: \(tokens).spaceMD) {")
            out.append("\(nextIndent)Image(systemName: \(swiftString(symbol)))")
            out.append("\(nextIndent)VStack(alignment: .leading, spacing: \(tokens).spaceSM) {")
            out.append("\(nextIndent)    Text(\(swiftString(title))).font(.headline)")
            if !subtitle.isEmpty {
                out.append("\(nextIndent)    Text(\(swiftString(subtitle))).font(.subheadline).foregroundStyle(.secondary)")
            }
            out.append("\(nextIndent)}")
            out.append("\(nextIndent)Spacer()")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
            out.append("\(indent).padding(\(tokens).spaceMD)")
            out.append("\(indent).background(Color.accentColor.opacity(\(tokens).strokeOpacity), in: RoundedRectangle(cornerRadius: \(tokens).radiusMD))")
        case .vstack:
            out.append("\(indent)VStack(alignment: .leading, spacing: \(tokens).spaceMD) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
        case .hstack:
            out.append("\(indent)HStack(alignment: .center, spacing: \(tokens).spaceMD) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent))
            }
            out.append("\(indent)}")
        case .scroll:
            out.append("\(indent)ScrollView {")
            out.append("\(nextIndent)VStack(alignment: .leading, spacing: \(tokens).spaceMD) {")
            for child in children {
                out.append(contentsOf: emitNode(child, locale: locale, structName: structName, tokens: tokens, indent: nextIndent + "    "))
            }
            out.append("\(nextIndent)}")
            out.append("\(indent)}")
        case .spacer:
            out.append("\(indent)Spacer()")
        case .text:
            let content = node.resolvedTitle(for: locale) ?? ""
            out.append("\(indent)Text(\(swiftString(content)))")
            out.append("\(indent)    .font(\(fontModifier(node.textRole ?? .body)))")
        }
        return out
    }

    private static func fontModifier(_ role: StageTextRole) -> String {
        switch role {
        case .largeTitle: return ".largeTitle"
        case .title: return ".title"
        case .title2: return ".title2"
        case .title3: return ".title3"
        case .headline: return ".headline"
        case .body: return ".body"
        case .callout: return ".callout"
        case .subheadline: return ".subheadline"
        case .footnote: return ".footnote"
        case .caption: return ".caption"
        }
    }

    private static func detectHTML(_ source: String) -> Bool {
        let lower = source.lowercased()
        let markers = ["<html", "<div", "<span", "wkwebview", "webview"]
        return markers.contains { lower.contains($0) }
    }

    private static func detectMagicNumberOutsideTokens(_ source: String) -> Bool {
        var insideTokens = false
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("enum ") && trimmed.contains("Tokens {") {
                insideTokens = true
                continue
            }
            if insideTokens {
                if trimmed == "}" { insideTokens = false }
                continue
            }
            if trimmed.hasPrefix("//") || trimmed.hasPrefix("if #available") { continue }
            if trimmed.range(of: #"\.(?:padding|cornerRadius)\(\s*[2-9][0-9]*"#, options: .regularExpression) != nil {
                return true
            }
            if trimmed.range(of: #"\.system\(size:\s*[0-9]+"#, options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func detectUnguardedGlass(_ source: String) -> Bool {
        guard source.contains(".glassEffect(") || source.contains("GlassEffectContainer") else {
            return false
        }
        return !source.contains("#available(macOS 26, *)")
    }
}
