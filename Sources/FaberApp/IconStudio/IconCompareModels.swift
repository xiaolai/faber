import CoreGraphics
import FaberCore
import Foundation

/// Source backing a tile in the Icon Studio multi-icon Compare grid.
enum IconCompareSource: Equatable {
    case liveStudio
    case snapshot(image: CGImage, capturedAt: Date, fileURL: URL? = nil)
    case discoveredProjectIcon(icon: DiscoveredProjectIcon, image: CGImage)
    case importedFile(url: URL, image: CGImage)

    static func == (lhs: IconCompareSource, rhs: IconCompareSource) -> Bool {
        switch (lhs, rhs) {
        case (.liveStudio, .liveStudio):
            return true
        case (.snapshot(_, let lDate, let lURL), .snapshot(_, let rDate, let rURL)):
            return lDate == rDate && lURL == rURL
        case (.discoveredProjectIcon(let lIcon, _), .discoveredProjectIcon(let rIcon, _)):
            return lIcon.id == rIcon.id
        case (.importedFile(let lURL, _), .importedFile(let rURL, _)):
            return lURL.standardizedFileURL == rURL.standardizedFileURL
        default:
            return false
        }
    }

    var isLiveStudio: Bool {
        if case .liveStudio = self { return true }
        return false
    }

    var canOpenInStudio: Bool {
        switch self {
        case .discoveredProjectIcon, .importedFile:
            return true
        case .liveStudio, .snapshot:
            return false
        }
    }

    var staticImage: CGImage? {
        switch self {
        case .liveStudio:
            return nil
        case .snapshot(let image, _, _),
             .discoveredProjectIcon(_, let image),
             .importedFile(_, let image):
            return image
        }
    }

    var sourceURL: URL? {
        switch self {
        case .liveStudio:
            return nil
        case .snapshot(_, _, let url):
            return url
        case .discoveredProjectIcon(let icon, _):
            return icon.url
        case .importedFile(let url, _):
            return url
        }
    }
}

/// A single icon tile in the Icon Studio multi-icon Compare board (supports unlimited tiles).
struct IconCompareItem: Identifiable, Equatable {
    let id: UUID
    var title: String
    var subtitle: String
    var pixelDimensions: String
    var source: IconCompareSource
    var isPinned: Bool

    init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        pixelDimensions: String,
        source: IconCompareSource,
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.pixelDimensions = pixelDimensions
        self.source = source
        self.isPinned = isPinned
    }
}

/// Layout density preset controlling synchronized icon tile size & grid columns in Compare mode.
enum IconCompareLayoutDensity: String, CaseIterable, Identifiable, Sendable {
    case compact
    case comfortable
    case large

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .compact: return "Compact"
        case .comfortable: return "Medium"
        case .large: return "Large"
        }
    }

    var systemImage: String {
        switch self {
        case .compact: return "square.grid.4x3.fill"
        case .comfortable: return "square.grid.3x3.fill"
        case .large: return "square.grid.2x2.fill"
        }
    }

    var iconSize: CGFloat {
        switch self {
        case .compact: return StudioMetrics.compareCompactIconSize
        case .comfortable: return StudioMetrics.compareComfortableIconSize
        case .large: return StudioMetrics.compareLargeIconSize
        }
    }

    var minColumnWidth: CGFloat {
        switch self {
        case .compact: return StudioMetrics.compareCompactMinColumnWidth
        case .comfortable: return StudioMetrics.compareComfortableMinColumnWidth
        case .large: return StudioMetrics.compareLargeMinColumnWidth
        }
    }
}

/// Synchronized backdrop applied behind every icon tile in Compare mode.
enum IconCompareBackdrop: String, CaseIterable, Identifiable, Sendable {
    case checkerboard
    case light
    case dark
    case wallpaper

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .checkerboard: return "Grid"
        case .light: return "Light"
        case .dark: return "Dark"
        case .wallpaper: return "Wallpaper"
        }
    }

    var systemImage: String {
        switch self {
        case .checkerboard: return "checkerboard.rectangle"
        case .light: return "sun.max"
        case .dark: return "moon.fill"
        case .wallpaper: return "photo"
        }
    }
}
