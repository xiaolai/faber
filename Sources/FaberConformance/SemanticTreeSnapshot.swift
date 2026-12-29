import FaberPortableCore
import Foundation

// MARK: - Canonical Cross-OS Semantic Tree Snapshot Models

public struct SemanticTreeNode: Codable, Equatable, Hashable, Sendable {
    public let role: String
    public let name: String?
    public let id: String?
    public let state: [String]?
    public let boundsBucket: String?
    public let children: [SemanticTreeNode]?

    public init(
        role: String,
        name: String? = nil,
        id: String? = nil,
        state: [String]? = nil,
        boundsBucket: String? = nil,
        children: [SemanticTreeNode]? = nil
    ) {
        self.role = SemanticTreeSnapshot.normalizeRole(role)
        let cleanName = name.map { SemanticTreeSnapshot.collapseWhitespace($0) }
        self.name = (cleanName?.isEmpty == false) ? cleanName : nil
        let cleanID = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cleanID, !cleanID.isEmpty, !SemanticTreeSnapshot.isVolatileRef(cleanID) {
            self.id = cleanID
        } else {
            self.id = nil
        }
        let normalizedState = SemanticTreeSnapshot.normalizeStates(state ?? [])
        self.state = normalizedState.isEmpty ? nil : normalizedState
        let cleanBounds = boundsBucket?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.boundsBucket = (cleanBounds?.isEmpty == false) ? cleanBounds : nil
        self.children = (children?.isEmpty == false) ? children : nil
    }
}

public struct SemanticTreeDocument: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: String
    public let platform: String
    public let route: String?
    public let state: String?
    public let children: [SemanticTreeNode]

    public init(
        schemaVersion: String = "1.0",
        platform: String,
        route: String? = nil,
        state: String? = nil,
        children: [SemanticTreeNode]
    ) {
        self.schemaVersion = schemaVersion
        self.platform = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanRoute = route?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.route = (cleanRoute?.isEmpty == false) ? cleanRoute : nil
        let cleanState = state?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.state = (cleanState?.isEmpty == false) ? cleanState : nil
        self.children = children
    }
}

public struct SemanticTreeDiffEntry: Codable, Equatable, Hashable, Sendable {
    public let kind: String // "missing" | "added" | "changed"
    public let path: String
    public let field: String?
    public let expected: String?
    public let actual: String?

    public init(kind: String, path: String, field: String? = nil, expected: String? = nil, actual: String? = nil) {
        self.kind = kind
        self.path = path
        self.field = field
        self.expected = expected
        self.actual = actual
    }
}

public struct SemanticTreeDiffResult: Codable, Equatable, Hashable, Sendable {
    public let matched: Bool
    public let entryCount: Int
    public let entries: [SemanticTreeDiffEntry]

    public init(entries: [SemanticTreeDiffEntry]) {
        self.matched = entries.isEmpty
        self.entryCount = entries.count
        self.entries = entries
    }
}

public enum SemanticTreeSnapshot {
    public static let canonicalStates: [String] = ["selected", "disabled", "expanded", "checked", "unknown"]

    private static let roleAliases: [String: String] = [
        "axapplication": "application",
        "axwindow": "window",
        "axgroup": "group",
        "axsplitgroup": "group",
        "axscrollarea": "region",
        "axtoolbar": "toolbar",
        "axbutton": "button",
        "axcheckbox": "checkbox",
        "axradiobutton": "radio",
        "axstatictext": "text",
        "axheading": "heading",
        "axtextfield": "textbox",
        "axtextarea": "textbox",
        "axsearchfield": "searchbox",
        "axcombobox": "combobox",
        "axpopupbutton": "combobox",
        "axlist": "list",
        "axoutline": "tree",
        "axtable": "table",
        "axrow": "row",
        "axcell": "cell",
        "axcolumn": "columnheader",
        "axlink": "link",
        "aximage": "image",
        "axtabgroup": "tablist",
        "axtab": "tab",
        "axmenu": "menu",
        "axmenubar": "menubar",
        "axmenuitem": "menuitem",
        "axpopover": "dialog",
        "axsheet": "dialog",
        "axdialog": "dialog",
        "axslider": "slider",
        "axprogressbar": "progressbar",
        "axbusyindicator": "progressbar",
        "axsplitter": "separator",
        "axdisclosuretriangle": "button",
        "axunknown": "generic",
        "axwebarea": "document",
        "a": "link",
        "h1": "heading",
        "h2": "heading",
        "h3": "heading",
        "h4": "heading",
        "h5": "heading",
        "h6": "heading",
        "nav": "navigation",
        "aside": "complementary",
        "header": "banner",
        "footer": "contentinfo",
        "ul": "list",
        "ol": "list",
        "li": "listitem",
        "p": "paragraph",
        "img": "image",
        "input": "textbox",
        "textarea": "textbox",
        "select": "combobox",
        "div": "generic",
        "span": "text",
        "section": "region",
        "label": "text",
        "statictext": "text",
    ]

    public static let noiseRoles: Set<String> = [
        "axscrollbar",
        "scrollbar",
        "axvalueindicator",
        "axgrowarea",
        "axmatte",
        "axlayoutarea",
        "axlayoutitem",
    ]

    private static let yamlReserved: Set<String> = [
        "null", "Null", "NULL", "true", "True", "TRUE", "false", "False", "FALSE", "~",
    ]

    public static func normalizeRole(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return "generic" }
        return roleAliases[lower] ?? lower
    }

    public static func normalizeStates(_ raw: [String]) -> [String] {
        let lowered = Set(raw.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return canonicalStates.filter { lowered.contains($0) }
    }

    public static func collapseWhitespace(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static func isVolatileRef(_ id: String) -> Bool {
        id.range(of: #"^(?:e|ref|ax)[-_]?\d+$"#, options: .regularExpression) != nil
    }

    public static func boundsBucket(x: Double, y: Double, width: Double, height: Double, bucketPx: Double = 32) -> String? {
        guard bucketPx > 0, x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else {
            return nil
        }
        let bx = Int((x / bucketPx).rounded())
        let by = Int((y / bucketPx).rounded())
        let bw = max(1, Int((width / bucketPx).rounded()))
        let bh = max(1, Int((height / bucketPx).rounded()))
        return "x\(bx)_y\(by)_w\(bw)_h\(bh)"
    }

    public static func snapshotURL(projectRoot: URL, platform: String, route: String, state: String) -> URL {
        let plat = sanitizeSegment(platform.lowercased(), fallback: "web")
        let rt = sanitizeSegment(route, fallback: "home")
        let st = sanitizeSegment(state, fallback: "default")
        return projectRoot
            .appendingPathComponent(".faber", isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent(plat, isDirectory: true)
            .appendingPathComponent(rt, isDirectory: true)
            .appendingPathComponent("\(st).tree.yaml")
    }

    public static func sanitizeSegment(_ raw: String, fallback: String) -> String {
        let replaced = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[^A-Za-z0-9._-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return replaced.isEmpty ? fallback : replaced
    }

    public static func diff(
        expected: SemanticTreeDocument,
        actual: SemanticTreeDocument,
        ignoreBounds: Bool = false
    ) -> SemanticTreeDiffResult {
        var entries: [SemanticTreeDiffEntry] = []

        func walk(_ expList: [SemanticTreeNode], _ actList: [SemanticTreeNode], prefix: String) {
            let shared = min(expList.count, actList.count)
            for idx in 0..<shared {
                let expNode = expList[idx]
                let actNode = actList[idx]
                let path = "\(prefix)[\(idx)]/\(expNode.role)"

                if expNode.role != actNode.role {
                    entries.append(SemanticTreeDiffEntry(kind: "changed", path: path, field: "role", expected: expNode.role, actual: actNode.role))
                }
                if expNode.name != actNode.name {
                    entries.append(SemanticTreeDiffEntry(kind: "changed", path: path, field: "name", expected: expNode.name, actual: actNode.name))
                }
                if expNode.id != actNode.id {
                    entries.append(SemanticTreeDiffEntry(kind: "changed", path: path, field: "id", expected: expNode.id, actual: actNode.id))
                }
                let expState = expNode.state ?? []
                let actState = actNode.state ?? []
                if expState != actState {
                    entries.append(SemanticTreeDiffEntry(
                        kind: "changed",
                        path: path,
                        field: "state",
                        expected: "[\(expState.joined(separator: ", "))]",
                        actual: "[\(actState.joined(separator: ", "))]"
                    ))
                }
                if !ignoreBounds && expNode.boundsBucket != actNode.boundsBucket {
                    entries.append(SemanticTreeDiffEntry(kind: "changed", path: path, field: "boundsBucket", expected: expNode.boundsBucket, actual: actNode.boundsBucket))
                }
                walk(expNode.children ?? [], actNode.children ?? [], prefix: "\(path)/children")
            }

            if expList.count > shared {
                for idx in shared..<expList.count {
                    entries.append(SemanticTreeDiffEntry(kind: "missing", path: "\(prefix)[\(idx)]/\(expList[idx].role)", expected: expList[idx].role, actual: nil))
                }
            }
            if actList.count > shared {
                for idx in shared..<actList.count {
                    entries.append(SemanticTreeDiffEntry(kind: "added", path: "\(prefix)[\(idx)]/\(actList[idx].role)", expected: nil, actual: actList[idx].role))
                }
            }
        }

        walk(expected.children, actual.children, prefix: "root")
        return SemanticTreeDiffResult(entries: entries)
    }

    public static func loadYAML(from url: URL) throws -> SemanticTreeDocument {
        let text = try String(contentsOf: url, encoding: .utf8)
        let parsed = try PortableYAMLParser.parse(text, path: url.path)
        guard let map = parsed.mapValue else {
            throw NSError(
                domain: "SemanticTreeSnapshot",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Expected YAML mapping in \(url.path)"]
            )
        }
        func decodeNode(_ value: PortableYAMLValue) -> SemanticTreeNode? {
            guard let nm = value.mapValue, let role = nm["role"]?.stringValue else { return nil }
            let state = (nm["state"]?.arrayValue ?? []).compactMap(\.stringValue)
            let children = (nm["children"]?.arrayValue ?? []).compactMap(decodeNode)
            return SemanticTreeNode(
                role: role,
                name: nm["name"]?.stringValue,
                id: nm["id"]?.stringValue,
                state: state.isEmpty ? nil : state,
                boundsBucket: nm["boundsBucket"]?.stringValue,
                children: children.isEmpty ? nil : children
            )
        }
        let children = (map["children"]?.arrayValue ?? []).compactMap(decodeNode)
        return SemanticTreeDocument(
            schemaVersion: map["schemaVersion"]?.stringValue ?? "1.0",
            platform: map["platform"]?.stringValue ?? "macos",
            route: map["route"]?.stringValue,
            state: map["state"]?.stringValue,
            children: children
        )
    }

    public static func emitYAML(_ doc: SemanticTreeDocument) -> String {
        var lines: [String] = [
            "schemaVersion: \(formatScalar(doc.schemaVersion))",
            "platform: \(formatScalar(doc.platform))",
        ]
        if let route = doc.route {
            lines.append("route: \(formatScalar(route))")
        }
        if let state = doc.state {
            lines.append("state: \(formatScalar(state))")
        }
        if doc.children.isEmpty {
            lines.append("children: []")
        } else {
            lines.append("children:")
            for child in doc.children {
                emitNode(child, indent: 2, into: &lines)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func emitNode(_ node: SemanticTreeNode, indent: Int, into lines: inout [String]) {
        let pad = String(repeating: " ", count: indent)
        let keyPad = String(repeating: " ", count: indent + 2)
        lines.append("\(pad)- role: \(formatScalar(node.role))")
        if let name = node.name {
            lines.append("\(keyPad)name: \(formatScalar(name))")
        }
        if let id = node.id {
            lines.append("\(keyPad)id: \(formatScalar(id))")
        }
        if let state = node.state, !state.isEmpty {
            lines.append("\(keyPad)state: [\(state.map(formatScalar).joined(separator: ", "))]")
        }
        if let boundsBucket = node.boundsBucket {
            lines.append("\(keyPad)boundsBucket: \(formatScalar(boundsBucket))")
        }
        if let children = node.children, !children.isEmpty {
            lines.append("\(keyPad)children:")
            for child in children {
                emitNode(child, indent: indent + 4, into: &lines)
            }
        }
    }

    private static func formatScalar(_ value: String) -> String {
        guard !value.isEmpty,
              !yamlReserved.contains(value),
              value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              value.range(of: #"^[A-Za-z0-9_./:-]+$"#, options: .regularExpression) != nil,
              value.range(of: #"^[+-]?(?:\d+|\d+\.\d*|\.\d+)(?:[eE][+-]?\d+)?$"#, options: .regularExpression) == nil
        else {
            if let encoded = try? JSONEncoder().encode(value),
               let jsonString = String(data: encoded, encoding: .utf8) {
                return jsonString
            }
            return "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
        }
        return value
    }

    public static func toFindings(
        _ diff: SemanticTreeDiffResult,
        cellId: String,
        snapshotPath: URL?,
        source: String
    ) -> [UnifiedAuditFinding] {
        guard !diff.matched else { return [] }
        let preview = diff.entries.prefix(3).map { entry -> String in
            if entry.kind == "changed", let field = entry.field {
                return "\(entry.path).\(field): \(entry.expected ?? "nil") -> \(entry.actual ?? "nil")"
            }
            return "\(entry.kind) \(entry.path)"
        }
        let suffix = diff.entryCount > 3 ? " (+\(diff.entryCount - 3) more)" : ""
        return [
            UnifiedAuditFinding(
                ruleId: "SEM-TREE-DIFF",
                source: source,
                tier: "runtime",
                severity: "error",
                confidence: "measured",
                message: "Semantic tree snapshot drifted (\(diff.entryCount) diff(s)): \(preview.joined(separator: "; "))\(suffix).",
                path: snapshotPath?.path ?? "",
                line: 0,
                elementId: diff.entries.first?.path ?? "",
                cellId: cellId
            ),
        ]
    }
}
