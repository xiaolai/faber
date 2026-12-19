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

    public var shape: ParityShape {
        let settings = ["width", "height", "theme", "locale"]
        switch self {
        case .describe, .list: return .init(op: self, required: [])
        case .open: return .init(op: self, required: ["url", "operationId"], optional: ["mode"] + settings)
        case .status, .capture, .notes, .close: return .init(op: self, required: ["id"])
        case .navigate: return .init(op: self, required: ["id"], optional: ["url", "browser"] + settings)
        case .scroll: return .init(op: self, required: ["id", "scroll"], optional: ["browser"])
        case .reload: return .init(op: self, required: ["id"], optional: ["browser"])
        case .frame: return .init(op: self, required: ["id", "browser", "revision"])
        case .mark: return .init(op: self, required: ["id", "browser", "revision", "x", "y", "note", "operationId"])
        }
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
    public static let viewportWidths = 320...2560
    public static let viewportHeights = 240...2160
    public static let themes = ["system", "light", "dark"]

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
        guard value.utf8.count <= 4096, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URLComponents(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.url != nil else { return false }
        return true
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
            guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, key.utf8.count <= 128,
                  key.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw ReviewValidationError("Use an identifier of 1–128 bytes.")
            }
        }
        if let url, !Self.validURL(url) { throw ReviewValidationError("Enter an HTTP or HTTPS URL without credentials.") }
        guard (width == nil) == (height == nil),
              Self.viewportWidths.contains(width ?? Self.viewportWidths.lowerBound),
              Self.viewportHeights.contains(height ?? Self.viewportHeights.lowerBound) else {
            let widths = Self.viewportWidths
            let heights = Self.viewportHeights
            throw ReviewValidationError("Supply both CSS dimensions, width \(widths.lowerBound)–\(widths.upperBound) and height \(heights.lowerBound)–\(heights.upperBound).")
        }
        if let theme, !Self.themes.contains(theme) {
            throw ReviewValidationError("Use system, light or dark for theme.")
        }
        if let locale, locale != "system", locale.wholeMatch(of: /[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,3}/) == nil {
            throw ReviewValidationError("Use system or a locale such as en-US.")
        }
        let changesViewingConditions = width != nil || theme != nil || locale != nil
        if op == .navigate, url == nil && !changesViewingConditions {
            throw ReviewValidationError("Supply a URL or a change of viewing conditions.")
        }
        if op == .navigate, browser != nil && changesViewingConditions {
            throw ReviewValidationError("Viewport, theme and locale apply to all three columns.")
        }
        if let note, note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || note.utf8.count > 4096 || note.contains("\0") {
            throw ReviewValidationError("Provide a note of 1–4096 bytes.")
        }
        if [x, y, scroll].compactMap({ $0 }).contains(where: { !(0...1).contains($0) }) {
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
