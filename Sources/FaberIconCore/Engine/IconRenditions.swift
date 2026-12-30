import FaberRust

/// Type and string conversion for the portable icon catalog.
/// Pixel count zero is the end marker. All label pointers reference static data.
enum IconRenditions: UInt8 {
    case android, harmony, linux, symbolic, favicon, faviconPNG, web, mask
    case windows, tray, fluent, badge, msix, mac, ios, ipad, menu

    struct Slot {
        let filename, size, scale, osType: String
        let pixels, legacy, notify, percent: Int

        init(_ slot: FaberIconRendition) {
            pixels = Int(slot.pixels)
            legacy = Int(slot.legacy)
            notify = Int(slot.notify)
            percent = Int(slot.scale)
            filename = String(cString: slot.filename)
            size = String(cString: slot.label)
            scale = "\(slot.scale)x"
            osType = String(cString: slot.chunk)
        }
    }

    var slots: [Slot] {
        var result: [Slot] = []
        while true {
            let raw = faber_icon_rendition_v1(rawValue, result.count)
            guard raw.pixels != 0 else { return result }
            result.append(Slot(raw))
        }
    }

    var sizes: [Int] { slots.map(\.pixels) }
    var assets: [(filename: String, size: Int)] { slots.map { ($0.filename, $0.pixels) } }

    enum Fit: UInt8 {
        case adaptiveRatio, android, harmony, favicon, maskable, notification, freeform, maskMinimum, maskMaximum
        case linuxApp, linuxSymbolic
        func scale(_ weight: Double = 1, source: Double = 1) -> Double {
            faber_icon_fit_v1(rawValue, weight, source)
        }
    }
}
