#if FABER_RUST_CORE
import FaberRust
#endif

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

    #if FABER_RUST_CORE
    private static func platformID(_ value: FaberPlatform) -> UInt8 {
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
    #endif

    fileprivate static func isFoldable(_ posture: FaberPosture?) -> Bool {
        switch posture {
        case .folded, .halfOpen, .unfolded: true
        default: false
        }
    }

    package static func rank(_ platform: FaberPlatform) -> Int {
        #if FABER_RUST_CORE
        Int(faber_project_rank_v1(platformID(platform)))
        #else
        switch platform {
        case .macos: 0
        case .ios: 1
        case .android: 2
        case .harmony: 3
        case .windows: 4
        case .linux: 5
        case .web: 6
        }
        #endif
    }

    package init(platform: FaberPlatform, posture: FaberPosture?,
                 profiled: Bool = false, foldableFlow: Bool = false) {
        #if FABER_RUST_CORE
        let p = Self.platformID(platform)
        let s = Self.postureID(posture)
        validPosture = faber_project_posture_v1(p, s) == 1
        let foldable = faber_project_foldable_v1(p, s, foldableFlow ? 1 : 0) == 1
        let kind = faber_project_kind_v1(p, s, profiled ? 1 : 0)
        isPhone = kind == 1
        defaultViewport = [Int(faber_project_dimension_v1(kind, 0)), Int(faber_project_dimension_v1(kind, 1))]
        #else
        let foldable = (platform == .android || platform == .harmony) && (Self.isFoldable(posture) || foldableFlow)
        switch platform {
        case .macos, .windows, .linux:
            validPosture = posture == nil || posture == .desktop
            isPhone = false
        case .ios:
            validPosture = posture == nil || posture == .phone || posture == .tablet
            isPhone = true
        case .android, .harmony:
            validPosture = posture != .desktop
            isPhone = true
        case .web:
            validPosture = !Self.isFoldable(posture)
            isPhone = posture != nil && posture != .desktop
        }
        defaultViewport = platform == .linux && profiled ? [1120, 740] : isPhone ? [390, 844] : [1440, 900]
        #endif
        disclosedPostures = foldable ? [.phone, .tablet, .folded, .halfOpen, .unfolded, .desktop] : []
    }
}
