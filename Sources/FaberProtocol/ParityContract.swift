import FaberRust
import Foundation

public enum ParityMode: String, CaseIterable, Codable, Sendable {
    case preview, verify
}

/// Column keys stay stable across modes. Only verify may use a product name.
public enum ParityBrowser: String, CaseIterable, Codable, Sendable {
    case webkit, chromium, firefox

    public func title(in mode: ParityMode) -> String {
        switch self {
        case .webkit: mode == .verify ? "Safari" : "WebKit"
        case .chromium: mode == .verify ? "Chrome" : "Chromium"
        case .firefox: mode == .verify ? "Firefox" : "Firefox Preview"
        }
    }
}

public enum ParityOp: String, CaseIterable, Codable, Sendable {
    case describe, list, open, status, navigate, reload, scroll, capture, frame, mark, notes, close

    package var tag: UInt8 {
        switch self {
        case .describe: 0
        case .list: 1
        case .open: 2
        case .status: 3
        case .navigate: 4
        case .reload: 5
        case .scroll: 6
        case .capture: 7
        case .frame: 8
        case .mark: 9
        case .notes: 10
        case .close: 11
        }
    }

    public var shape: ParityShape {
        let names = ["id", "url", "browser", "revision", "x", "y", "note", "operationId",
                     "mode", "width", "height", "theme", "locale", "scroll"]
        var shape = ParityShape(op: self, required: [])
        for (index, name) in names.enumerated() {
            switch faber_parity_field_v1(tag, UInt8(index)) {
            case 1: shape.optional.append(name)
            case 2: shape.required.append(name)
            default: break
            }
        }
        return shape
    }
}

public struct ParityShape: Codable, Equatable, Sendable {
    public var op: ParityOp
    public var required: [String]
    public var optional: [String]

    public init(
        op: ParityOp, required: [String], optional: [String] = []
    ) {
        self.op = op
        self.required = required
        self.optional = optional
    }
}

public struct ParityRequest: Codable, Equatable, Sendable {
    private static let bounds = faber_parity_bounds_v1()
    public static let viewportWidths = Int(bounds.min_width)...Int(bounds.max_width)
    public static let viewportHeights = Int(bounds.min_height)...Int(bounds.max_height)
    public static let themes: [String] = {
        var names = [String]()
        while let name = faber_parity_theme_v1(names.count) { names.append(String(cString: name)) }
        return names
    }()

    public var op: ParityOp
    public var id: String?
    public var mode: ParityMode?
    public var url: String?
    public var width: Int?
    public var height: Int?
    public var theme: String?
    public var locale: String?
    public var browser: ParityBrowser?
    public var scroll: Double?
    public var revision: String?
    public var x: Double?
    public var y: Double?
    public var note: String?
    public var operationId: String?

    public init(
        op: ParityOp, id: String? = nil, mode: ParityMode? = nil, url: String? = nil, width: Int? = nil,
        height: Int? = nil, theme: String? = nil, locale: String? = nil, browser: ParityBrowser? = nil,
        scroll: Double? = nil, revision: String? = nil, x: Double? = nil, y: Double? = nil,
        note: String? = nil, operationId: String? = nil
    ) {
        self.op = op
        self.id = id
        self.mode = mode
        self.url = url
        self.width = width
        self.height = height
        self.theme = theme
        self.locale = locale
        self.browser = browser
        self.scroll = scroll
        self.revision = revision
        self.x = x
        self.y = y
        self.note = note
        self.operationId = operationId
    }

    private enum CodingKeys: String, CodingKey {
        case op, id, mode, url, width, height, theme, locale, browser, scroll, revision, x, y, note, operationId
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.strictFields(CodingKeys.self)
        op = try values.decode(ParityOp.self, forKey: .op)
        id = try values.decodeIfPresent(String.self, forKey: .id)
        mode = try values.decodeIfPresent(ParityMode.self, forKey: .mode)
        url = try values.decodeIfPresent(String.self, forKey: .url)
        width = try values.decodeIfPresent(Int.self, forKey: .width)
        height = try values.decodeIfPresent(Int.self, forKey: .height)
        theme = try values.decodeIfPresent(String.self, forKey: .theme)
        locale = try values.decodeIfPresent(String.self, forKey: .locale)
        browser = try values.decodeIfPresent(ParityBrowser.self, forKey: .browser)
        scroll = try values.decodeIfPresent(Double.self, forKey: .scroll)
        revision = try values.decodeIfPresent(String.self, forKey: .revision)
        x = try values.decodeIfPresent(Double.self, forKey: .x)
        y = try values.decodeIfPresent(Double.self, forKey: .y)
        note = try values.decodeIfPresent(String.self, forKey: .note)
        operationId = try values.decodeIfPresent(String.self, forKey: .operationId)
        try validate(fields: Set(values.allKeys.map(\.rawValue)).subtracting(["op"]))
    }

    public static func validURL(_ value: String) -> Bool {
        let url = URLComponents(string: value)
        let scheme = url?.scheme?.lowercased()
        return faber_parity_address_v1(value.utf8.count, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
                                       scheme == "http" || scheme == "https", url?.host?.isEmpty == false,
                                       url?.user == nil && url?.password == nil, url?.url != nil)
    }

    public func validate() throws {
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] ?? [:]
        try validate(fields: Set(body.keys).subtracting(["op"]))
    }

    private func validate(fields: Set<String>) throws {
        let shape = op.shape
        if let missing = Set(shape.required).subtracting(fields).min() {
            throw ReviewValidationError("Missing \(missing) for \(op.rawValue).")
        }
        if let extra = fields.subtracting(shape.required + shape.optional).min() {
            throw ReviewValidationError("Unexpected \(extra) for \(op.rawValue).")
        }
        for key in [id, operationId, revision].compactMap({ $0 }) {
            guard faber_review_text_v1(0, key.utf8.count, key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                       key.rangeOfCharacter(from: .controlCharacters) != nil,
                                       key.utf8.contains(0), key.hasPrefix("/")) else {
                throw ReviewValidationError("Use an identifier of 1–128 bytes.")
            }
        }
        if let url, !Self.validURL(url) { throw ReviewValidationError("Enter an HTTP or HTTPS URL without credentials.") }
        guard faber_parity_viewport_v1(width != nil, height != nil, Int64(width ?? 0), Int64(height ?? 0)) else {
            let widths = Self.viewportWidths
            let heights = Self.viewportHeights
            throw ReviewValidationError("Supply both CSS dimensions, width \(widths.lowerBound)–\(widths.upperBound) and height \(heights.lowerBound)–\(heights.upperBound).")
        }
        if let theme, !Self.themes.contains(theme) {
            throw ReviewValidationError("Use system, light or dark for theme.")
        }
        if let locale {
            let bytes = Array(locale.utf8)
            guard faber_parity_locale_v1(bytes, bytes.count) else {
                throw ReviewValidationError("Use system or a locale such as en-US.")
            }
        }
        switch faber_parity_navigation_v1(op == .navigate, url != nil, browser != nil,
                                          width != nil || theme != nil || locale != nil) {
        case 1: throw ReviewValidationError("Supply a URL or a change of viewing conditions.")
        case 2: throw ReviewValidationError("Viewport, theme and locale apply to all three columns.")
        default: break
        }
        if let note, !faber_parity_note_v1(note.utf8.count, note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                           note.utf8.contains(0)) {
            throw ReviewValidationError("Provide a note of 1–4096 bytes.")
        }
        if !faber_parity_position_v1(x ?? 0, y ?? 0, scroll ?? 0) {
            throw ReviewValidationError("Use normalized coordinates and scroll in the range 0–1.")
        }
    }
}

public struct ParityElement: Codable, Equatable, Sendable {
    public var key: String
    public var tag: String
    public var text: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var styles: ParityStyles
    public var href: String?
    public var clipped: Bool

    public init(
        key: String, tag: String, text: String, x: Double, y: Double, width: Double, height: Double,
        styles: ParityStyles = [:], href: String? = nil, clipped: Bool = false
    ) {
        self.key = key
        self.tag = tag
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.styles = styles
        self.href = href
        self.clipped = clipped
    }
}

public typealias ParityStyles = [String: String]

public enum ParityAction: String, Codable, Sendable {
    case open, navigate, reload, scroll, capture, close
}

public struct ParityCommand: Codable, Equatable, Sendable {
    public var session: String
    public var browser: ParityBrowser
    public var action: ParityAction
    public var url: String
    public var width: Int
    public var height: Int
    public var theme: String
    public var locale: String
    public var scroll: Double?

    public init(
        session: String, browser: ParityBrowser, action: ParityAction, url: String, width: Int, height: Int,
        theme: String, locale: String, scroll: Double? = nil
    ) {
        self.session = session
        self.browser = browser
        self.action = action
        self.url = url
        self.width = width
        self.height = height
        self.theme = theme
        self.locale = locale
        self.scroll = scroll
    }
}

public struct ParitySurface: Codable, Equatable, Sendable {
    public var png: Data
    public var version: String
    public var url: String
    public var width: Int
    public var height: Int
    public var scroll: Double
    public var elements: [ParityElement]
    public var warnings: [String]

    public init(
        png: Data, version: String, url: String, width: Int, height: Int, scroll: Double = 0,
        elements: [ParityElement] = [], warnings: [String] = []
    ) {
        self.png = png
        self.version = version
        self.url = url
        self.width = width
        self.height = height
        self.scroll = scroll
        self.elements = elements
        self.warnings = warnings
    }
}

public struct ParityColumn: Codable, Equatable, Sendable {
    public var browser: ParityBrowser
    public var title: String
    public var url: String
    public var version: String?
    public var digest: String?
    public var scroll: Double
    public var elements: [ParityElement]
    public var warnings: [String]
    public var problem: String?

    public init(
        browser: ParityBrowser, title: String, url: String, version: String? = nil, digest: String? = nil,
        scroll: Double = 0, elements: [ParityElement] = [], warnings: [String] = [], problem: String? = nil
    ) {
        self.browser = browser
        self.title = title
        self.url = url
        self.version = version
        self.digest = digest
        self.scroll = scroll
        self.elements = elements
        self.warnings = warnings
        self.problem = problem
    }
}

public struct ParityNote: Codable, Equatable, Sendable {
    public var id: String
    public var browser: ParityBrowser
    public var revision: String
    public var x: Double
    public var y: Double
    public var note: String
    public var columns: [ParityColumn]
    public var mode: ParityMode = .preview
    public var width: Int = 1280
    public var height: Int = 800
    public var theme: String = "system"
    public var locale: String = "system"

    public init(
        id: String, browser: ParityBrowser, revision: String, x: Double, y: Double, note: String,
        columns: [ParityColumn]
    ) {
        self.id = id
        self.browser = browser
        self.revision = revision
        self.x = x
        self.y = y
        self.note = note
        self.columns = columns
    }
}

public struct ParityBoardInfo: Codable, Equatable, Sendable {
    public var archived: Bool = false
    public var id: String
    public var mode: ParityMode
    public var url: String

    public init(
        id: String, mode: ParityMode, url: String
    ) {
        self.id = id
        self.mode = mode
        self.url = url
    }
}

public struct ParityReceipt: Codable, Equatable, Sendable {
    public var archived: Bool = false
    public var ok: Bool
    public var code: String
    public var message: String
    public var id: String?
    public var mode: ParityMode
    public var revision: String?
    public var columns: [ParityColumn]
    public var notes: [ParityNote]
    public var data: Data?
    public var findings: [String]
    public var width: Int
    public var height: Int
    public var theme: String
    public var locale: String
    public var boards: [ParityBoardInfo]
    public var operations: [ParityShape]?
    public var schema: String

    public init(
        ok: Bool = true, code: String = "ok", message: String = "", id: String? = nil,
        mode: ParityMode = .preview, revision: String? = nil, columns: [ParityColumn] = [],
        notes: [ParityNote] = [], data: Data? = nil, findings: [String] = [], width: Int = 1280,
        height: Int = 800, theme: String = "system", locale: String = "system",
        boards: [ParityBoardInfo] = [], operations: [ParityShape]? = nil, schema: String = "parity.v1"
    ) {
        self.ok = ok
        self.code = code
        self.message = message
        self.id = id
        self.mode = mode
        self.revision = revision
        self.columns = columns
        self.notes = notes
        self.data = data
        self.findings = findings
        self.width = width
        self.height = height
        self.theme = theme
        self.locale = locale
        self.boards = boards
        self.operations = operations
        self.schema = schema
    }

    public static var discovery: Self {
        Self(message: "Open a preview or verify board. Each column has its own version and evidence. Use capture for current state, reload for static content and frame for a revision's PNG.", operations: ParityOp.allCases.map(\.shape))
    }
}
