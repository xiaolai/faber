import FaberRust
import FaberProtocol
import Foundation

/// Layout hints only. Browser rasterization and font anti-aliasing differ even
/// when all CSS boxes agree. Compare visible, unambiguous DOM keys in CSS pixels.
enum ParityComparison {
    private struct Difference {
        let property: String
        let values: [String]
    }

    private enum Hint: UInt32 { case none, clipped, restored, absent, compare }

    private static let parityLimits = faber_parity_compare_v2(
        FaberParityCompareInput(op: 6, b0: false, b1: false, b2: false, b3: false, b4: false, b5: false, count: 0, value: 0)
    )

    private static func hint(history: Bool, prior: Bool, clipped: Bool, missing: Bool,
                             control: Bool, sameTag: Bool) -> Hint {
        let code = faber_parity_compare_v2(FaberParityCompareInput(
            op: 0, b0: history, b1: prior, b2: clipped, b3: missing, b4: control, b5: sameTag, count: 0, value: 0
        )).code
        return Hint(rawValue: code) ?? .none
    }

    private static func group(digest: Bool, warned: Bool, url: Bool, aligned: Bool,
                              maxCount: Int, present: Bool) -> UInt32 {
        faber_parity_compare_v2(FaberParityCompareInput(
            op: 1, b0: digest, b1: warned, b2: url, b3: aligned, b4: present, b5: false, count: maxCount, value: 0
        )).code
    }

    private static func shouldIncludeDifference(prior: Bool, changed: Bool) -> Bool {
        faber_parity_compare_v2(FaberParityCompareInput(
            op: 2, b0: prior, b1: changed, b2: false, b3: false, b4: false, b5: false, count: 0, value: 0
        )).flag
    }

    private static func geometryChanged(_ spread: Double) -> Bool {
        faber_parity_compare_v2(FaberParityCompareInput(
            op: 3, b0: false, b1: false, b2: false, b3: false, b4: false, b5: false, count: 0, value: spread
        )).flag
    }

    static func findings(_ columns: [ParityColumn], previous: [ParityColumn]) -> [String] {
        var hints: [String] = []
        var updates: [String] = []
        let available = columns.filter { group(digest: $0.digest != nil, warned: !$0.warnings.isEmpty, url: true, aligned: true, maxCount: 1, present: true) == 3 }
        for current in available {
            guard let old = previous.first(where: { $0.browser == current.browser }),
                  comparable(old, current) else { continue }
            let before = elementsByKey(old), after = elementsByKey(current)
            for key in before.keys.sorted() where hints.count < parityLimits.limit_history_hints {
                let oldItems = before[key] ?? []
                let nextItems = after[key] ?? []
                guard group(digest: true, warned: false, url: true, aligned: true, maxCount: max(oldItems.count, nextItems.count),
                            present: !oldItems.isEmpty) == 3, let item = oldItems.first else { continue }
                let name = "\(current.title) · \(short(key, limit: 64))"
                let next = nextItems.first
                let decision = hint(history: true, prior: item.clipped, clipped: next?.clipped ?? false,
                                    missing: next == nil, control: isControl(item), sameTag: next?.tag == item.tag)
                switch decision {
                case .clipped: hints.append("\(name) now clipped")
                case .restored: hints.append("\(name) no longer clipped")
                case .absent: hints.append("\(name) left the visible sample")
                case .compare:
                    guard let next, updates.count < parityLimits.limit_history_hints else { continue }
                    let changes = differences([item, next]).map { change in
                        "\(change.property) \(change.values.joined(separator: " → "))"
                    }
                    if !changes.isEmpty {
                        updates.append("\(name) · \(changes.joined(separator: " · "))")
                    }
                case .none: break
                }
            }
        }
        hints.append(contentsOf: updates.prefix(max(0, parityLimits.limit_history_hints - hints.count)))
        guard let base = available.first else { return hints }
        if available.contains(where: { !comparable(base, $0) }) {
            hints.append("Align the URL and scroll position to compare layout.")
            return hints
        }
        let maps = available.map(elementsByKey)
        let keys = Set(maps.flatMap(\.keys))
        for key in keys.sorted() where hints.count < parityLimits.limit_compare_hints {
            let groups = maps.map { $0[key] ?? [] }
            let items = groups.compactMap(\.first)
            guard group(digest: true, warned: false, url: true, aligned: true, maxCount: groups.map(\.count).max() ?? 0,
                        present: !items.isEmpty) == 3, let first = items.first else { continue }
            let name = short(key, limit: 64)
            let clipped = available.indices.compactMap { groups[$0].first?.clipped == true ? available[$0].title : nil }
            let decision = hint(history: false, prior: false, clipped: !clipped.isEmpty,
                                missing: items.count != available.count, control: isControl(first),
                                sameTag: items.allSatisfy { $0.tag == first.tag })
            switch decision {
            case .clipped:
                hints.append("\(name) may be clipped in \(clipped.joined(separator: ", "))")
            case .absent:
                let absent = available.indices.compactMap { groups[$0].isEmpty ? available[$0].title : nil }
                hints.append("\(name) outside visible sample in \(absent.joined(separator: ", "))")
            case .none, .restored: break
            case .compare:
                let changes = differences(items).map { change in
                    let readings = zip(available, change.values).map { column, value in
                        "\(column.title) \(value)"
                    }
                    return "\(change.property) \(readings.joined(separator: ", "))"
                }
                if !changes.isEmpty {
                    hints.append("\(name) · \(changes.joined(separator: " · "))")
                }
            }
        }
        return hints
    }

    private static func differences(_ items: [ParityElement]) -> [Difference] {
        let geometry: [(String, KeyPath<ParityElement, Double>)] = [
            ("x", \.x), ("y", \.y), ("width", \.width), ("height", \.height),
        ]
        var changes: [Difference] = []
        // Give both geometry and style a chance to appear without listing every changed property.
        for (property, path) in geometry {
            let values = items.map { $0[keyPath: path] }
            guard let low = values.min(), let high = values.max() else { continue }
            guard shouldIncludeDifference(prior: !changes.isEmpty, changed: geometryChanged(high - low)) else { continue }
            changes.append(.init(property: property, values: values.map(cssPixels)))
        }
        let geometryCount = changes.count
        let names = Set(items.flatMap { $0.styles.keys })
        for property in names.sorted() {
            let values = items.map { $0.styles[property] }
            guard shouldIncludeDifference(prior: changes.count > geometryCount, changed: styleDiffers(values)) else { continue }
            changes.append(.init(property: short(property, limit: 24),
                                 values: values.map { $0.map { short($0, limit: 32) } ?? "unavailable" }))
        }
        return changes
    }

    private static func styleDiffers(_ values: [String?]) -> Bool {
        var bytes: [UInt8] = []
        let sizes = values.map { value in
            let start = bytes.count
            bytes.append(value == nil ? 0 : 1)
            if let value { bytes.append(contentsOf: value.precomposedStringWithCanonicalMapping.utf8) }
            return bytes.count - start
        }
        return faber_parity_css_v1(bytes, bytes.count, sizes, sizes.count)
    }

    private static func cssPixels(_ value: Double) -> String {
        let text = value.formatted(.number.precision(.fractionLength(0...2))
            .grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
        return "\(text) CSS px"
    }

    private static func short(_ text: String, limit: Int) -> String {
        let separators = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        let singleLine = text.components(separatedBy: separators).filter { !$0.isEmpty }.joined(separator: " ")
        return singleLine.count > limit ? String(singleLine.prefix(limit)) + "…" : singleLine
    }

    private static func elementsByKey(_ column: ParityColumn) -> [String: [ParityElement]] {
        Dictionary(grouping: column.elements, by: \.key)
    }

    static func scrollAligned(_ lhs: Double, _ rhs: Double) -> Bool {
        // Match the preview driver's inclusive 1% tolerance after floating-point subtraction.
        faber_parity_compare_v2(FaberParityCompareInput(
            op: 5, b0: false, b1: false, b2: false, b3: false, b4: false, b5: false, count: 0, value: lhs - rhs
        )).flag
    }

    private static func comparable(_ lhs: ParityColumn, _ rhs: ParityColumn) -> Bool {
        group(digest: lhs.digest != nil, warned: !lhs.warnings.isEmpty, url: lhs.url == rhs.url,
              aligned: scrollAligned(lhs.scroll, rhs.scroll), maxCount: 1, present: true) == 3
    }

    private static func isControl(_ item: ParityElement) -> Bool {
        let tag = Array(item.tag.utf8)
        return faber_parity_control_v1(tag, tag.count)
    }
}
