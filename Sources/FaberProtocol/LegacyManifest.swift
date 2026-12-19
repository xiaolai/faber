import Foundation

extension FaberManifest {
    /// Accepts FaberRuntime.RouteManifest without introducing an upward module
    /// dependency. Files and in-memory callers share the same decoding path.
    public init(legacy: some Encodable) throws {
        try self.init(legacyJSON: JSONEncoder().encode(legacy))
    }

    public init(legacyJSON data: Data) throws {
        let old = try JSONDecoder().decode(LegacyManifest.self, from: data)
        guard old.version == "1.0" else { throw ManifestError("Unknown legacy version \(old.version)") }
        var targets = [String: Target]()
        var routes = [String: Route]()
        var fixtures = [String: [String: Fixture]]()
        var flows = [String: [FlowStep]]()

        for route in old.routes {
            guard routes[route.id] == nil else { throw ManifestError("Duplicate legacy route \(route.id)") }
            var bindings = [String: Binding]()
            for platform in route.platforms {
                let id = platform.rawValue
                targets[id] = Target(platform: platform, desktop: nil, toolkit: nil,
                                     app: old.appIdentifier(platform), sourcePaths: nil,
                                     posture: nil, viewport: nil, build: nil, install: nil, launchArgs: nil)

                var options = [String: RouteFixtureOptions]()
                for fixture in route.fixtures {
                    guard options[fixture.name] == nil else { throw ManifestError("Duplicate legacy fixture \(fixture.name)") }
                    fixtures[fixture.name, default: [:]][id] = Fixture(ready: nil, seed: nil)
                    options[fixture.name] = fixture.options
                }
                let path: String
                if platform == .web {
                    path = route.webOpen
                } else if route.deepLink.hasPrefix("/") {
                    path = "\(old.deepLinkScheme)://\(route.deepLink.dropFirst())"
                } else {
                    path = route.deepLink
                }
                bindings[id] = Binding(open: path, ready: nil, fixtures: options)
            }
            routes[route.id] = Route(title: route.title, targets: bindings)
        }
        for flow in old.flows {
            guard flows[flow.id] == nil else { throw ManifestError("Duplicate legacy flow \(flow.id)") }
            flows[flow.id] = try flow.steps.map { step in
                var fields = step.action
                fields["op"] = fields.removeValue(forKey: "kind")
                let action = try JSONDecoder().decode(FlowAction.self, from: JSONEncoder().encode(fields))
                let expect = FlowExpectation(route: step.toRoute, assertions: step.assertions)
                return FlowStep(from: step.fromRoute, action: action, to: step.toRoute, expect: expect)
            }
        }
        self.init(version: Self.currentVersion, project: Project(id: old.deepLinkScheme, name: old.app),
                  platforms: nil, tokenPrefixes: nil, exclude: nil, tokenFiles: nil, targets: targets, fixtures: fixtures, routes: routes, flows: flows, matrix: [:], diff: nil)
        try validate()
    }
}

/// Only the wire fields needed for conversion are mirrored here. In particular,
/// archived seed data remains data, never a synthesized shell command.
private struct LegacyManifest: Decodable {
    let version: String
    let app: String
    let deepLinkScheme: String
    let webBaseURL: String?
    let macOSBundleID: String?
    let targets: [String: String]?
    let routes: [Route]
    let flows: [Flow]

    struct Route: Decodable {
        let id: String
        let title: String
        let deepLink: String
        let webPath: String?
        let fixtures: [Fixture]
        let platforms: [FaberPlatform]

        /// Keep the URL relative so a caller can still override the base URL.
        var webOpen: String {
            let link = LegacyManifest.cleaned(webPath) ?? deepLink.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = link.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || link.hasPrefix("/") { return link }
            let relative = link.range(of: "://").map { String(link[$0.upperBound...]) } ?? link
            return relative.hasPrefix("/") ? relative : "/" + relative
        }
    }

    struct Fixture: Decodable {
        let name: String
        let options: FaberManifest.RouteFixtureOptions

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let compact = try? c.decode(String.self) {
                name = compact
                options = .init(description: nil, queryParams: nil, seedData: nil, theme: nil)
            } else {
                var data = try c.decode([String: JSONValue].self)
                guard case .string(let name) = data.removeValue(forKey: "name") else {
                    throw ManifestError("Legacy fixture requires a name")
                }
                self.name = name
                options = try JSONDecoder().decode(FaberManifest.RouteFixtureOptions.self, from: JSONEncoder().encode(data))
            }
        }
    }

    struct Flow: Decodable {
        let id: String
        let steps: [Step]
    }

    struct Step: Decodable {
        let fromRoute: String
        let toRoute: String
        let action: [String: JSONValue]
        let assertions: [String]?
    }

    static func cleaned(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    func appIdentifier(_ platform: FaberPlatform) -> String? {
        let cleaned = Self.cleaned
        switch platform {
        case .web:
            guard let url = cleaned(webBaseURL) ?? cleaned(targets?["webBaseURL"]) else { return nil }
            if url.contains("://") { return url }
            let lower = url.lowercased()
            if lower.hasPrefix("localhost") || lower.hasPrefix("127.0.0.1") || lower.hasPrefix("[::1]") {
                return "http://" + url
            }
            return url.contains(".") || url.contains(":") ? "https://" + url : url
        case .macos: return cleaned(macOSBundleID) ?? cleaned(targets?["macOSBundleID"])
        case .ios: return cleaned(targets?["iosBundleID"])
        case .android: return cleaned(targets?["androidPackage"])
        case .harmony: return cleaned(targets?["harmonyBundleID"])
        case .windows: return cleaned(targets?["windowsProcess"])
        case .linux: return nil
        }
    }
}
