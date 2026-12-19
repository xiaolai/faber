import FaberRust

extension FaberManifest {
    package var hasFoldableFlow: Bool {
        flows.values.contains { steps in
            steps.contains { ProjectTargetPolicy.isFoldable($0.action.posture) }
        }
    }
}

/// Target classification is independent of any display. Explicit manifest viewports always win.
package struct ProjectTargetPolicy: Sendable {
    package let validPosture: Bool
    package let isPhone: Bool
    package let disclosedPostures: [FaberPosture]
    package let defaultViewport: [Int]

    fileprivate static func platformID(_ value: FaberPlatform) -> UInt8 {
        switch value {
        case .macos: 1
        case .ios: 2
        case .android: 3
        case .windows: 4
        case .linux: 5
        case .harmony: 6
        case .web: 7
        }
    }

    private static func postureID(_ value: FaberPosture?) -> UInt8 {
        switch value {
        case nil: 0
        case .desktop: 1
        case .phone: 2
        case .tablet: 3
        case .folded: 4
        case .unfolded: 5
        case .halfOpen: 6
        }
    }

    fileprivate static func isFoldable(_ posture: FaberPosture?) -> Bool {
        switch posture {
        case .folded, .halfOpen, .unfolded: true
        default: false
        }
    }

    package static func rank(_ platform: FaberPlatform) -> Int {
        Int(faber_project_rank_v1(platformID(platform)))
    }

    package init(platform: FaberPlatform, posture: FaberPosture?,
                 profiled: Bool = false, foldableFlow: Bool = false) {
        let p = Self.platformID(platform)
        let s = Self.postureID(posture)
        validPosture = faber_project_posture_v1(p, s) == 1
        let foldable = faber_project_foldable_v1(p, s, foldableFlow ? 1 : 0) == 1
        let kind = faber_project_kind_v1(p, s, profiled ? 1 : 0)
        isPhone = kind == 1
        defaultViewport = [Int(faber_project_dimension_v1(kind, 0)), Int(faber_project_dimension_v1(kind, 1))]
        disclosedPostures = foldable ? [.phone, .tablet, .folded, .halfOpen, .unfolded, .desktop] : []
    }
}

/// Facts from a single bounded source probe. The host is responsible for file access.
package struct ProjectProbe {
    private let bits: UInt32
    package init(_ path: String, contents: String = "") {
        bits = path.utf8CString.withUnsafeBufferPointer { p in
            contents.utf8CString.withUnsafeBufferPointer { body in
                faber_project_probe_v1(
                    UnsafeRawPointer(p.baseAddress!).assumingMemoryBound(to: UInt8.self), p.count - 1,
                    UnsafeRawPointer(body.baseAddress!).assumingMemoryBound(to: UInt8.self), body.count - 1)
            }
        }
    }
    package var priority: Int { Int(bits >> 16) }
    package var apple: Bool { bits & 128 != 0 }
    package var next: Bool { bits & 256 != 0 }
    package var tokens: Bool { bits & 512 != 0 }
    package var needsText: Bool { bits & 1024 != 0 }
    package var platforms: [FaberPlatform] {
        FaberPlatform.allCases.filter { bits & (1 << (ProjectTargetPolicy.platformID($0) - 1)) != 0 }
    }
    package static func recipe(shared: Bool, build: Bool, entry: Bool, demo: Bool) -> UInt8 {
        faber_project_recipe_v1(shared, build, entry, demo)
    }
}
