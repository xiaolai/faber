import FaberRust
import FaberProtocol
import Foundation

/// One manifest-bound target. Both native interaction and smoke checks use this
/// path, including the posture, binding, route and viewport gates.
package struct WorkbenchRequests {
    package enum Failure: LocalizedError {
        case unknown(String), route, contrast, viewport
        package var errorDescription: String? {
            switch self {
            case .unknown(let id): "Unknown target \(id)"
            case .route: "Choose a screen declared for this target."
            case .contrast: "Choose Light or Dark for this Linux preview."
            case .viewport: "Choose a preview size from 320 × 240 to 1440 × 900."
            }
        }
    }

    package struct Selection {
        package let theme, contrast, locale: String
        package let fixture: String?
        package let textScale: Double
        package let posture: FaberPosture?
        package let scope: WorkbenchWorkflow.RequestScope

        package init(theme: String = "light", fixture: String? = "typical", contrast: String = "normal",
                     locale: String = "en-US", textScale: Double = 1, posture: FaberPosture? = nil,
                     scope: WorkbenchWorkflow.RequestScope = .focus) {
            self.theme = theme
            self.fixture = fixture?.lowercased()
            self.contrast = contrast
            self.locale = locale
            self.textScale = textScale
            self.posture = posture
            self.scope = scope
        }
    }

    package let target: FaberManifest.Target
    package let routes: [String: FaberManifest.Binding]
    package let start: WorkbenchWorkflow.Start
    private let declared: Bool
    private let postureScope: WorkbenchPolicy.Scope

    package init(manifest: FaberManifest, id: String, path: String?, viewport: [Int]? = nil,
                 posture: FaberPosture? = nil) throws {
        guard let spec = manifest.targets[id] else { throw Failure.unknown(id) }
        target = spec
        let current = posture ?? spec.posture
        let policy = ProjectTargetPolicy(platform: spec.platform, posture: current, profiled: spec.desktop != nil,
                                         foldableFlow: manifest.hasFoldableFlow)
        let source = faber_project_scope_v1(false, false, viewport != nil, spec.viewport != nil)
        let size = (source == 3 ? viewport : spec.viewport) ?? policy.defaultViewport
        let binding = faber_project_scope_v1(spec.platform == .web, spec.desktop != nil, false, false)
        guard faber_project_selection_v1(spec.platform == .web, spec.desktop != nil, false,
                                         WorkbenchWorkflow.validViewport(size)) != 0 else { throw Failure.viewport }
        postureScope = WorkbenchPolicy.scope(platform: spec.platform, declared: policy.disclosedPostures.count)
        declared = !manifest.routes.isEmpty
        let ids = WorkbenchWorkflow.routes(manifest, targets: [id], desktops: spec.desktop == nil ? [] : [id]).ids
        routes = Dictionary(uniqueKeysWithValues: ids.compactMap { route in
            manifest.routes[route]?.targets[id].map { (route, $0) }
        })
        start = .init(targetId: id, platform: spec.platform, manifestPath: path, posture: current, viewport: size,
                      baseURL: binding == 1 ? spec.app : nil,
                      bundleId: binding == 0 ? spec.app : nil,
                      device: spec.desktop?.defaultDevice)
    }

    package func change(session: String, route: String, selection: Selection = .init()) throws -> WorkbenchWorkflow.ChangeRequest {
        let layout = faber_project_selection_v1(target.platform == .web, target.desktop != nil,
                                                !route.isEmpty, start.viewport.map(WorkbenchWorkflow.validViewport) ?? false)
        guard layout != 0 else { throw Failure.viewport }
        let desktop = layout == 1 || layout == 2
        let routeID = layout == 1 || layout == 3 ? route : nil
        let size = desktop ? start.viewport : nil
        switch WorkbenchWorkflow.scenario(populated: true, declared: declared, bound: routes[route] != nil,
                                         viewport: size, contrast: selection.contrast == "increased") {
        case .unavailable: throw Failure.route
        case .contrast: throw Failure.contrast
        case .viewport: throw Failure.viewport
        case .dispatch: break
        }
        let posture = WorkbenchPolicy.broadcast(scope: postureScope, selected: selection.posture ?? start.posture ?? .phone,
                                                current: start.posture)
        let routeHasExplicitFixture: Bool = {
            guard let open = routes[route]?.open,
                  let query = open.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first?
                    .split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first else {
                return false
            }
            return query.split(separator: "&").contains { pair in
                let rawKey = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                return (rawKey.removingPercentEncoding ?? rawKey).lowercased() == "fixture"
            }
        }()
        let resolvedFixture: String?
        if desktop {
            resolvedFixture = nil
        } else if let candidate = selection.fixture?.trimmingCharacters(in: .whitespacesAndNewlines), !candidate.isEmpty {
            resolvedFixture = (routeHasExplicitFixture && candidate.lowercased() == "typical") ? nil : candidate
        } else {
            resolvedFixture = nil
        }
        return .init(session: session, routeId: routeID, fixture: resolvedFixture,
                     theme: selection.theme, contrast: desktop ? nil : selection.contrast,
                     textScale: desktop ? nil : selection.textScale, locale: desktop ? nil : selection.locale,
                     posture: posture, viewport: size, scope: selection.scope.wireName)
    }
}
