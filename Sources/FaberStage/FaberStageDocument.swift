import Darwin
import FaberRust
import Foundation

// MARK: - Canonical `stage.mock.v1` Schema Types

public enum StageTheme: String, Codable, CaseIterable, Sendable {
    case light
    case dark

    public var kernelCode: UInt64 {
        switch self {
        case .light: return 0
        case .dark: return 1
        }
    }
}

public enum StageLocale: String, Codable, CaseIterable, Sendable {
    case en
    case zh
    case ja

    public var kernelCode: UInt64 {
        switch self {
        case .en: return 0
        case .zh: return 1
        case .ja: return 2
        }
    }

    public var foundationIdentifier: String {
        switch self {
        case .en: return "en_US"
        case .zh: return "zh_Hans_CN"
        case .ja: return "ja_JP"
        }
    }
}

public enum StageNodeKind: String, Codable, CaseIterable, Sendable {
    case navigationSplit
    case sidebar
    case detail
    case inspector
    case toolbar
    case list
    case form
    case section
    case card
    case glassGroup
    case metric
    case button
    case toggle
    case picker
    case badge
    case emptyState
    case banner
    case vstack
    case hstack
    case scroll
    case spacer
    case text

    public var kernelID: UInt64 {
        switch self {
        case .navigationSplit: return 0
        case .sidebar: return 1
        case .detail: return 2
        case .inspector: return 3
        case .toolbar: return 4
        case .list: return 5
        case .form: return 6
        case .section: return 7
        case .card: return 8
        case .glassGroup: return 9
        case .metric: return 10
        case .button: return 11
        case .toggle: return 12
        case .picker: return 13
        case .badge: return 14
        case .emptyState: return 15
        case .banner: return 16
        case .vstack: return 17
        case .hstack: return 18
        case .scroll: return 19
        case .spacer: return 20
        case .text: return 21
        }
    }

    public var isContainer: Bool {
        switch self {
        case .navigationSplit, .sidebar, .detail, .inspector, .toolbar,
             .list, .form, .section, .card, .glassGroup, .banner,
             .vstack, .hstack, .scroll:
            return true
        case .metric, .button, .toggle, .picker, .badge, .emptyState, .spacer, .text:
            return false
        }
    }
}

public enum StageTone: String, Codable, Sendable {
    case neutral
    case accent
    case success
    case warning
    case error
    case info
}

public enum StageButtonVariant: String, Codable, Sendable {
    case bordered
    case borderedProminent
    case glass
    case glassProminent
    case plain
}

public enum StageTextRole: String, Codable, Sendable {
    case largeTitle
    case title
    case title2
    case title3
    case headline
    case body
    case callout
    case subheadline
    case footnote
    case caption
}

public struct StageWindowSpec: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var scale: Int

    public init(width: Int = 1120, height: Int = 720, scale: Int = 2) {
        self.width = width
        self.height = height
        self.scale = scale
    }
}

public struct StageNode: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var rawKind: String
    public var title: String?
    public var subtitle: String?
    public var value: String?
    public var delta: String?
    public var symbol: String?
    public var tone: StageTone?
    public var buttonStyle: StageButtonVariant?
    public var textRole: StageTextRole?
    public var isOn: Bool?
    public var selected: Bool?
    public var options: [String]?
    public var selectedOption: Int?
    public var pickerStyle: String?
    public var spacing: String?
    public var localizedTitle: [String: String]?
    public var localizedSubtitle: [String: String]?
    public var localizedValue: [String: String]?
    public var localizedOptions: [String: [String]]?
    public var children: [StageNode]?

    enum CodingKeys: String, CodingKey {
        case id
        case rawKind = "kind"
        case title
        case subtitle
        case value
        case delta
        case symbol
        case tone
        case buttonStyle
        case textRole
        case isOn
        case selected
        case options
        case selectedOption
        case pickerStyle
        case spacing
        case localizedTitle
        case localizedSubtitle
        case localizedValue
        case localizedOptions
        case children
    }

    public init(
        id: String,
        kind: StageNodeKind,
        title: String? = nil,
        subtitle: String? = nil,
        value: String? = nil,
        delta: String? = nil,
        symbol: String? = nil,
        tone: StageTone? = nil,
        buttonStyle: StageButtonVariant? = nil,
        textRole: StageTextRole? = nil,
        isOn: Bool? = nil,
        selected: Bool? = nil,
        options: [String]? = nil,
        selectedOption: Int? = nil,
        pickerStyle: String? = nil,
        spacing: String? = nil,
        localizedTitle: [String: String]? = nil,
        localizedSubtitle: [String: String]? = nil,
        localizedValue: [String: String]? = nil,
        localizedOptions: [String: [String]]? = nil,
        children: [StageNode]? = nil
    ) {
        self.id = id
        self.rawKind = kind.rawValue
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.delta = delta
        self.symbol = symbol
        self.tone = tone
        self.buttonStyle = buttonStyle
        self.textRole = textRole
        self.isOn = isOn
        self.selected = selected
        self.options = options
        self.selectedOption = selectedOption
        self.pickerStyle = pickerStyle
        self.spacing = spacing
        self.localizedTitle = localizedTitle
        self.localizedSubtitle = localizedSubtitle
        self.localizedValue = localizedValue
        self.localizedOptions = localizedOptions
        self.children = children
    }

    public var kind: StageNodeKind? {
        StageNodeKind(rawValue: rawKind)
    }

    public func resolvedTitle(for locale: StageLocale) -> String? {
        if let localized = localizedTitle?[locale.rawValue], !localized.isEmpty {
            return localized
        }
        return title
    }

    public func resolvedSubtitle(for locale: StageLocale) -> String? {
        if let localized = localizedSubtitle?[locale.rawValue], !localized.isEmpty {
            return localized
        }
        return subtitle
    }

    public func resolvedValue(for locale: StageLocale) -> String? {
        if let localized = localizedValue?[locale.rawValue], !localized.isEmpty {
            return localized
        }
        return value
    }

    public func resolvedOptions(for locale: StageLocale) -> [String] {
        if let localized = localizedOptions?[locale.rawValue], !localized.isEmpty {
            return localized
        }
        return options ?? []
    }
}

public struct StageVariant: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var summary: String
    public var localizedLabels: [String: String]?
    public var localizedSummaries: [String: String]?
    public var root: StageNode

    public init(
        id: String,
        label: String,
        summary: String,
        localizedLabels: [String: String]? = nil,
        localizedSummaries: [String: String]? = nil,
        root: StageNode
    ) {
        self.id = id
        self.label = label
        self.summary = summary
        self.localizedLabels = localizedLabels
        self.localizedSummaries = localizedSummaries
        self.root = root
    }

    public func resolvedLabel(for locale: StageLocale) -> String {
        if let localized = localizedLabels?[locale.rawValue], !localized.isEmpty {
            return localized
        }
        return label
    }

    public func resolvedSummary(for locale: StageLocale) -> String {
        if let localized = localizedSummaries?[locale.rawValue], !localized.isEmpty {
            return localized
        }
        return summary
    }
}

public struct StageMockDocument: Codable, Equatable, Sendable {
    public var schema: String
    public var id: String
    public var title: String
    public var localizedTitles: [String: String]?
    public var epoch: Int
    public var activeVariant: String
    public var theme: String
    public var locale: String
    public var window: StageWindowSpec
    public var variants: [StageVariant]

    public init(
        schema: String = "stage.mock.v1",
        id: String,
        title: String,
        localizedTitles: [String: String]? = nil,
        epoch: Int = 1,
        activeVariant: String,
        theme: StageTheme = .light,
        locale: StageLocale = .en,
        window: StageWindowSpec = StageWindowSpec(),
        variants: [StageVariant]
    ) {
        self.schema = schema
        self.id = id
        self.title = title
        self.localizedTitles = localizedTitles
        self.epoch = epoch
        self.activeVariant = activeVariant
        self.theme = theme.rawValue
        self.locale = locale.rawValue
        self.window = window
        self.variants = variants
    }

    public func resolvedTitle(for locale: StageLocale) -> String {
        if let localized = localizedTitles?[locale.rawValue], !localized.isEmpty {
            return localized
        }
        return title
    }
}

// MARK: - Rust Kernel C-ABI Bridge (1 coarse op: `faber_stage_mock_eval_v1`)

public enum StageKernelBridge {
    public static let maxChildrenPerContainer: UInt64 = 64
    public static let maxHotSwapBytes: UInt64 = 262_144

    public static func schemaCheck(
        schemaVersion: UInt64,
        rootPresent: Bool,
        unknownKindCount: UInt64,
        maxDepth: UInt64,
        nodeCount: UInt64,
        variantCount: UInt64,
        duplicateVariantCount: UInt64,
        epochValid: Bool
    ) -> UInt64 {
        faber_stage_mock_eval_v1(FaberStageMockInput(
            op: 0,
            a0: schemaVersion,
            a1: rootPresent ? 1 : 0,
            a2: unknownKindCount,
            a3: maxDepth,
            a4: nodeCount,
            a5: variantCount,
            a6: duplicateVariantCount,
            a7: epochValid ? 1 : 0
        ))
    }

    public static func nodeKindCheck(
        kind: UInt64,
        isContainer: Bool,
        childCount: UInt64,
        maxChildren: UInt64 = maxChildrenPerContainer
    ) -> UInt64 {
        faber_stage_mock_eval_v1(FaberStageMockInput(
            op: 1,
            a0: kind,
            a1: isContainer ? 1 : 0,
            a2: childCount,
            a3: maxChildren,
            a4: 0, a5: 0, a6: 0, a7: 0
        ))
    }

    public static func variantResolve(
        accepted: Bool,
        variantCount: UInt64,
        requestedIndex: UInt64,
        fallbackIndex: UInt64 = 0
    ) -> UInt64 {
        faber_stage_mock_eval_v1(FaberStageMockInput(
            op: 2,
            a0: accepted ? 1 : 0,
            a1: variantCount,
            a2: requestedIndex,
            a3: fallbackIndex,
            a4: 0, a5: 0, a6: 0, a7: 0
        ))
    }

    public static func generationFence(
        currentGen: UInt64,
        incomingGen: UInt64,
        sourceEpochOK: Bool,
        sameScreen: Bool
    ) -> UInt64 {
        faber_stage_mock_eval_v1(FaberStageMockInput(
            op: 3,
            a0: currentGen,
            a1: incomingGen,
            a2: sourceEpochOK ? 1 : 0,
            a3: sameScreen ? 1 : 0,
            a4: 0, a5: 0, a6: 0, a7: 0
        ))
    }

    public static func themeLocaleCheck(
        theme: UInt64,
        locale: UInt64,
        scaleX10: UInt64,
        width: UInt64,
        height: UInt64
    ) -> UInt64 {
        faber_stage_mock_eval_v1(FaberStageMockInput(
            op: 4,
            a0: theme,
            a1: locale,
            a2: scaleX10,
            a3: width,
            a4: height,
            a5: 0, a6: 0, a7: 0
        ))
    }

    public static func exportPurityGuard(
        accepted: Bool,
        sourceMutated: Bool,
        deterministicAST: Bool,
        containsHTML: Bool,
        containsMagicNumber: Bool,
        hasUnguardedGlass: Bool
    ) -> UInt64 {
        faber_stage_mock_eval_v1(FaberStageMockInput(
            op: 5,
            a0: accepted ? 1 : 0,
            a1: sourceMutated ? 1 : 0,
            a2: deterministicAST ? 1 : 0,
            a3: containsHTML ? 1 : 0,
            a4: containsMagicNumber ? 1 : 0,
            a5: hasUnguardedGlass ? 1 : 0,
            a6: 0, a7: 0
        ))
    }

    public static func hotSwapGate(
        extIsSwift: Bool,
        hasImportSwiftUI: Bool,
        hasForbiddenCall: Bool,
        fileBytes: UInt64,
        maxBytes: UInt64 = maxHotSwapBytes,
        compileOK: Bool
    ) -> UInt64 {
        faber_stage_mock_eval_v1(FaberStageMockInput(
            op: 6,
            a0: extIsSwift ? 1 : 0,
            a1: hasImportSwiftUI ? 1 : 0,
            a2: hasForbiddenCall ? 1 : 0,
            a3: fileBytes,
            a4: maxBytes,
            a5: compileOK ? 1 : 0,
            a6: 0, a7: 0
        ))
    }
}

// MARK: - Monotonic Generation Tracker

public struct StageGenerationTracker: Sendable {
    public private(set) var screenID: String
    public private(set) var currentGeneration: UInt64

    public init(screenID: String, initialGeneration: UInt64 = 0) {
        self.screenID = screenID
        self.currentGeneration = initialGeneration
    }

    public enum Decision: String, Sendable {
        case badEpoch
        case wrongScreen
        case staleFrame
        case duplicateFrame
        case acceptAdvance
    }

    public mutating func evaluate(
        incomingScreenID: String,
        incomingGeneration: UInt64,
        sourceEpochOK: Bool
    ) -> Decision {
        let code = StageKernelBridge.generationFence(
            currentGen: currentGeneration,
            incomingGen: incomingGeneration,
            sourceEpochOK: sourceEpochOK,
            sameScreen: incomingScreenID == screenID
        )
        switch code {
        case 0: return .badEpoch
        case 1: return .wrongScreen
        case 2: return .staleFrame
        case 3: return .duplicateFrame
        case 4:
            currentGeneration = incomingGeneration
            return .acceptAdvance
        default:
            return .badEpoch
        }
    }
}

// MARK: - Validation Report & Loader

public struct StageVariantStats: Codable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let summary: String
    public let nodeCount: Int
    public let maxDepth: Int
    public let unknownKindCount: Int
    public let nodeErrors: [String]
}

public struct StageValidationReport: Codable, Equatable, Sendable {
    public let ok: Bool
    public let schemaCode: UInt64
    public let themeLocaleCode: UInt64
    public let activeVariantIndex: Int?
    public let activeVariantID: String?
    public let variantStats: [StageVariantStats]
    public let errors: [String]
}

public enum StageDocumentError: Error, LocalizedError, Sendable {
    case unreadable(String)
    case decodeFailed(String)
    case yamlConversionFailed(String)
    case validationFailed([String])

    public var errorDescription: String? {
        switch self {
        case .unreadable(let msg), .decodeFailed(let msg), .yamlConversionFailed(let msg):
            return msg
        case .validationFailed(let errs):
            return errs.joined(separator: "; ")
        }
    }
}

public enum StageDocumentLoader {
    public static let maxDocumentBytes: UInt64 = 1_048_576
    private static let maxYAMLOutputBytes: Int = 4 * 1_048_576
    private static let yamlTimeoutSeconds: TimeInterval = 10
    private static let maxRecursionDepth: Int = 12

    public static func load(from url: URL) throws -> StageMockDocument {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let fileType = attrs[.type] as? FileAttributeType, fileType != .typeRegular {
                throw StageDocumentError.unreadable("Stage mock path '\(url.path)' must be a regular file.")
            }
            let fileSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            if fileSize == 0 || fileSize > maxDocumentBytes {
                throw StageDocumentError.unreadable("Stage mock file '\(url.lastPathComponent)' size (\(fileSize) bytes) must be within 1...\(maxDocumentBytes) bytes.")
            }
        } catch let err as StageDocumentError {
            throw err
        } catch {
            throw StageDocumentError.unreadable("Failed to stat '\(url.path)': \(error.localizedDescription)")
        }

        let ext = url.pathExtension.lowercased()
        let jsonData: Data
        if ext == "yaml" || ext == "yml" {
            jsonData = try convertYAMLToJSON(url: url)
        } else {
            do {
                jsonData = try Data(contentsOf: url)
            } catch {
                throw StageDocumentError.unreadable("Failed to read '\(url.path)': \(error.localizedDescription)")
            }
        }
        do {
            return try JSONDecoder().decode(StageMockDocument.self, from: jsonData)
        } catch {
            throw StageDocumentError.decodeFailed("Invalid stage.mock.v1 document '\(url.lastPathComponent)': \(error.localizedDescription)")
        }
    }

    public static func isSafeIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        guard !value.hasPrefix("."),
              !value.contains(".."),
              !value.contains("/"),
              !value.contains("\\"),
              !value.contains("\0") else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) || // 0-9
            (scalar.value >= 0x41 && scalar.value <= 0x5A) || // A-Z
            (scalar.value >= 0x61 && scalar.value <= 0x7A) || // a-z
            scalar.value == 0x2E || // .
            scalar.value == 0x5F || // _
            scalar.value == 0x2D    // -
        }
    }

    public static func encode(_ document: StageMockDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }

    public static func validate(
        _ document: StageMockDocument,
        requestedVariantID: String? = nil,
        overrideTheme: StageTheme? = nil,
        overrideLocale: StageLocale? = nil
    ) -> StageValidationReport {
        var errors: [String] = []
        if !Self.isSafeIdentifier(document.id) {
            errors.append("Document id '\(document.id)' must contain only [A-Za-z0-9._-], must not start with '.', and must not contain '..', '/', '\\\\', or NUL.")
        }
        var seenIDs: Set<String> = []
        var dupCount: UInt64 = 0
        var variantStats: [StageVariantStats] = []
        var globalMaxDepth = 0
        var globalMaxNodes = 0
        var totalUnknownKinds = 0

        for variant in document.variants {
            let trimmedVariantID = variant.id.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedVariantID.isEmpty {
                dupCount += 1
                errors.append("Variant id must not be empty.")
            } else {
                if !Self.isSafeIdentifier(variant.id) {
                    errors.append("Variant id '\(variant.id)' must contain only [A-Za-z0-9._-], must not start with '.', and must not contain '..', '/', '\\\\', or NUL.")
                }
                if !seenIDs.insert(trimmedVariantID).inserted {
                    dupCount += 1
                    errors.append("Duplicate variant id '\(variant.id)'.")
                }
            }
            var nodeCount = 0
            var maxDepth = 0
            var unknownKinds = 0
            var nodeErrors: [String] = []
            var seenNodeIDs: Set<String> = []

            func walk(_ node: StageNode, depth: Int) {
                nodeCount += 1
                if depth > maxDepth { maxDepth = depth }
                if node.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    nodeErrors.append("Node id must not be empty (kind '\(node.rawKind)').")
                } else if !seenNodeIDs.insert(node.id).inserted {
                    nodeErrors.append("Duplicate node id '\(node.id)' in variant '\(variant.id)'.")
                }
                let childCount = node.children?.count ?? 0
                if let known = node.kind {
                    let nodeCode = StageKernelBridge.nodeKindCheck(
                        kind: known.kernelID,
                        isContainer: known.isContainer,
                        childCount: UInt64(max(0, childCount))
                    )
                    if nodeCode != 0 {
                        nodeErrors.append(describeNodeCode(nodeCode, nodeID: node.id, kind: node.rawKind, childCount: childCount))
                    }
                } else {
                    unknownKinds += 1
                    let _ = StageKernelBridge.nodeKindCheck(kind: 99, isContainer: false, childCount: 0)
                    nodeErrors.append("Node '\(node.id)' uses unknown kind '\(node.rawKind)'.")
                }
                // Cap recursion right past max allowed depth (12) so deep crafted inputs cannot blow the stack.
                guard depth <= maxRecursionDepth else { return }
                if let children = node.children {
                    for child in children {
                        walk(child, depth: depth + 1)
                    }
                }
            }
            walk(variant.root, depth: 0)

            if maxDepth > globalMaxDepth { globalMaxDepth = maxDepth }
            if nodeCount > globalMaxNodes { globalMaxNodes = nodeCount }
            totalUnknownKinds += unknownKinds
            errors.append(contentsOf: nodeErrors)

            variantStats.append(StageVariantStats(
                id: variant.id,
                label: variant.label,
                summary: variant.summary,
                nodeCount: nodeCount,
                maxDepth: maxDepth,
                unknownKindCount: unknownKinds,
                nodeErrors: nodeErrors
            ))
        }

        let schemaVersion: UInt64 = document.schema == "stage.mock.v1" ? 1 : 0
        let rootPresent = !document.variants.isEmpty
        let epochValid = document.epoch >= 1
        let schemaCode = StageKernelBridge.schemaCheck(
            schemaVersion: schemaVersion,
            rootPresent: rootPresent,
            unknownKindCount: UInt64(totalUnknownKinds),
            maxDepth: UInt64(max(0, globalMaxDepth)),
            nodeCount: UInt64(max(0, globalMaxNodes)),
            variantCount: UInt64(document.variants.count),
            duplicateVariantCount: dupCount,
            epochValid: epochValid
        )
        if schemaCode != 0 {
            errors.insert(describeSchemaCode(schemaCode), at: 0)
        }

        let resolvedTheme: UInt64
        if let overrideTheme {
            resolvedTheme = overrideTheme.kernelCode
        } else if let parsed = StageTheme(rawValue: document.theme) {
            resolvedTheme = parsed.kernelCode
        } else {
            resolvedTheme = 99
        }

        let resolvedLocale: UInt64
        if let overrideLocale {
            resolvedLocale = overrideLocale.kernelCode
        } else if let parsed = StageLocale(rawValue: document.locale) {
            resolvedLocale = parsed.kernelCode
        } else {
            resolvedLocale = 99
        }

        let scaleX10: UInt64
        if (1...3).contains(document.window.scale) {
            let (product, overflow) = document.window.scale.multipliedReportingOverflow(by: 10)
            scaleX10 = overflow ? 0 : UInt64(product)
        } else {
            scaleX10 = 0
        }
        let themeLocaleCode = StageKernelBridge.themeLocaleCheck(
            theme: resolvedTheme,
            locale: resolvedLocale,
            scaleX10: scaleX10,
            width: UInt64(max(0, document.window.width)),
            height: UInt64(max(0, document.window.height))
        )
        if themeLocaleCode != 0 {
            errors.append(describeThemeLocaleCode(themeLocaleCode))
        }

        let hasNodeErrors = variantStats.contains { !$0.nodeErrors.isEmpty }
        let accepted = schemaCode == 0 && themeLocaleCode == 0 && !hasNodeErrors && errors.isEmpty

        let wantedID = requestedVariantID ?? document.activeVariant
        let reqIdx = document.variants.firstIndex { $0.id == wantedID }.map(UInt64.init) ?? UInt64(document.variants.count)
        let fallbackIdx = document.variants.firstIndex { $0.id == document.activeVariant }.map(UInt64.init) ?? 0
        let resolvedIdx = StageKernelBridge.variantResolve(
            accepted: accepted,
            variantCount: UInt64(document.variants.count),
            requestedIndex: reqIdx,
            fallbackIndex: fallbackIdx
        )

        let activeIndex = resolvedIdx == 255 ? nil : Int(resolvedIdx)
        let activeID = activeIndex.flatMap { document.variants.indices.contains($0) ? document.variants[$0].id : nil }

        return StageValidationReport(
            ok: accepted && activeIndex != nil,
            schemaCode: schemaCode,
            themeLocaleCode: themeLocaleCode,
            activeVariantIndex: activeIndex,
            activeVariantID: activeID,
            variantStats: variantStats,
            errors: errors
        )
    }

    private static func describeSchemaCode(_ code: UInt64) -> String {
        switch code {
        case 1: return "Unsupported schema version (expected 'stage.mock.v1')."
        case 2: return "Document must contain at least one root variant."
        case 3: return "Document contains unknown native node kind(s)."
        case 4: return "Node tree depth exceeds maximum limit of 12."
        case 5: return "Node count must be between 1 and 256 per variant."
        case 6: return "Variants must number between 1 and 8 with unique IDs."
        case 7: return "Document epoch must be >= 1."
        default: return "Schema rejected by stage_mock kernel (code \(code))."
        }
    }

    private static func describeNodeCode(_ code: UInt64, nodeID: String, kind: String, childCount: Int) -> String {
        switch code {
        case 1: return "Node '\(nodeID)' uses unknown kind '\(kind)'."
        case 2: return "Leaf node '\(nodeID)' (\(kind)) cannot contain \(childCount) child node(s)."
        case 3: return "Node '\(nodeID)' child limit is outside 1...64."
        case 4: return "Container node '\(nodeID)' exceeds 64 children (\(childCount))."
        default: return "Node '\(nodeID)' rejected by stage_mock kernel (code \(code))."
        }
    }

    private static func describeThemeLocaleCode(_ code: UInt64) -> String {
        switch code {
        case 1: return "Theme must be 'light' or 'dark'."
        case 2: return "Locale must be 'en', 'zh', or 'ja'."
        case 3: return "Window scale must be 1, 2, or 3."
        case 4: return "Window dimensions must be within 320...3840 x 240...2160."
        default: return "Theme/locale/viewport rejected by stage_mock kernel (code \(code))."
        }
    }

    private static func convertYAMLToJSON(url: URL) throws -> Data {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
        proc.arguments = [
            "-ryaml", "-rjson", "-e",
            "puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))",
            url.path,
        ]
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }

        do {
            try proc.run()
        } catch {
            try? out.fileHandleForReading.close()
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForReading.close()
            try? err.fileHandleForWriting.close()
            throw StageDocumentError.yamlConversionFailed("Failed to invoke ruby YAML parser: \(error.localizedDescription)")
        }

        // Close parent's pipe write-ends immediately post-run() so EOF triggers reliably when child exits.
        try? out.fileHandleForWriting.close()
        try? err.fileHandleForWriting.close()

        // Drain stdout and stderr concurrently before waiting so payloads >64 KB never deadlock.
        let group = DispatchGroup()
        final class LockedBuffer: @unchecked Sendable {
            private let lock = NSLock()
            private var storage = Data()
            private var overflowed = false
            let limit: Int
            init(limit: Int) { self.limit = limit }
            func append(_ chunk: Data) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if storage.count + chunk.count > limit {
                    overflowed = true
                    return false
                }
                storage.append(chunk)
                return true
            }
            var snapshot: (data: Data, exceeded: Bool) {
                lock.lock()
                defer { lock.unlock() }
                return (storage, overflowed)
            }
        }
        let outBuf = LockedBuffer(limit: maxYAMLOutputBytes)
        let errBuf = LockedBuffer(limit: 65_536)

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = out.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if !outBuf.append(chunk) {
                    proc.terminate()
                    break
                }
            }
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let handle = err.fileHandleForReading
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if !errBuf.append(chunk) { break }
            }
            group.leave()
        }

        let waitResult = done.wait(timeout: .now() + yamlTimeoutSeconds)
        if waitResult == .timedOut {
            proc.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut {
                kill(proc.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 1)
            }
            group.wait()
            try? out.fileHandleForReading.close()
            try? err.fileHandleForReading.close()
            throw StageDocumentError.yamlConversionFailed("YAML parse timed out after \(Int(yamlTimeoutSeconds))s.")
        }
        group.wait()
        try? out.fileHandleForReading.close()
        try? err.fileHandleForReading.close()

        let outSnapshot = outBuf.snapshot
        if outSnapshot.exceeded {
            throw StageDocumentError.yamlConversionFailed("Expanded YAML output exceeds \(maxYAMLOutputBytes) bytes.")
        }
        guard proc.terminationStatus == 0 else {
            let stderr = String(data: errBuf.snapshot.data, encoding: .utf8) ?? ""
            throw StageDocumentError.yamlConversionFailed("YAML parse failed: \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return outSnapshot.data
    }
}
