#if !FABER_APP_STORE
#if FABER_RUST_CORE
import FaberRust
#endif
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

    private static func hint(history: Bool, prior: Bool, clipped: Bool, missing: Bool,
                             control: Bool, sameTag: Bool) -> Hint {
        #if FABER_RUST_CORE
        return Hint(rawValue: faber_parity_hint_v1(history, prior, clipped, missing, control, sameTag)) ?? .none
        #else
        if !history && clipped { return .clipped }
        if missing { return control ? .absent : .none }
        if history && prior != clipped { return clipped ? .clipped : .restored }
        return !clipped && sameTag ? .compare : .none
        #endif
    }

    static func findings(_ columns: [ParityColumn], previous: [ParityColumn]) -> [String] {
        var hints: [String] = []
        var updates: [String] = []
        let available = columns.filter { $0.digest != nil && $0.warnings.isEmpty }
        for current in available {
            guard let old = previous.first(where: { $0.browser == current.browser }),
                  old.digest != nil, old.warnings.isEmpty, comparable(old, current) else { continue }
            let before = elementsByKey(old), after = elementsByKey(current)
            for key in before.keys.sorted() where hints.count < 8 {
                guard let oldItems = before[key], oldItems.count == 1, let item = oldItems.first else { continue }
                let nextItems = after[key] ?? []
                guard nextItems.count <= 1 else { continue }
                let name = "\(current.title) · \(short(key, limit: 64))"
                let next = nextItems.first
                let decision = hint(history: true, prior: item.clipped, clipped: next?.clipped ?? false,
                                    missing: next == nil, control: isControl(item), sameTag: next?.tag == item.tag)
                switch decision {
                case .clipped: hints.append("\(name) now clipped")
                case .restored: hints.append("\(name) no longer clipped")
                case .absent: hints.append("\(name) left the visible sample")
                case .compare:
                    guard let next, updates.count < 8 else { continue }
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
        hints.append(contentsOf: updates.prefix(8 - hints.count))
        guard let base = available.first else { return hints }
        if available.contains(where: { !comparable(base, $0) }) {
            hints.append("Align the URL and scroll position to compare layout.")
            return hints
        }
        let maps = available.map(elementsByKey)
        let keys = Set(maps.flatMap(\.keys))
        for key in keys.sorted() where hints.count < 24 {
            let groups = maps.map { $0[key] ?? [] }
            guard groups.allSatisfy({ $0.count <= 1 }) else { continue }
            let items = groups.compactMap(\.first)
            guard let first = items.first else { continue }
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
            #if FABER_RUST_CORE
            guard faber_parity_geometry_v1(high - low) else { continue }
            #else
            guard high - low > 2 else { continue }
            #endif
            changes.append(.init(property: property, values: values.map(cssPixels)))
            break
        }
        let names = Set(items.flatMap { $0.styles.keys })
        for property in names.sorted() {
            let values = items.map { $0.styles[property] }
            guard styleDiffers(values) else { continue }
            changes.append(.init(property: short(property, limit: 24),
                                 values: values.map { $0.map { short($0, limit: 32) } ?? "unavailable" }))
            break
        }
        return changes
    }

    private static func styleDiffers(_ values: [String?]) -> Bool {
        guard Set(values).count > 1 else { return false }
        // Computed styles can serialize the same CSS length at different precision.
        let pixels = values.compactMap { (value: String?) -> Double? in
            guard let value, value.hasSuffix("px"),
                  let number = Double(value.dropLast(2)), number.isFinite else { return nil }
            return number
        }
        guard pixels.count == values.count, let low = pixels.min(), let high = pixels.max() else { return true }
        #if FABER_RUST_CORE
        return faber_parity_style_v1(high - low)
        #else
        return high - low > 0.01
        #endif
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
        #if FABER_RUST_CORE
        return faber_parity_scroll_v1(lhs - rhs)
        #else
        return abs(lhs - rhs) <= 0.01 + Double.ulpOfOne
        #endif
    }

    private static func comparable(_ lhs: ParityColumn, _ rhs: ParityColumn) -> Bool {
        lhs.url == rhs.url && scrollAligned(lhs.scroll, rhs.scroll)
    }

    private static func isControl(_ item: ParityElement) -> Bool {
        ["button", "input", "a", "select", "textarea"].contains(item.tag)
    }
}
#endif
