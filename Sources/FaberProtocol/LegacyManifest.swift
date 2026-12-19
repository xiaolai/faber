import Foundation

extension FaberManifest {
    /// Accepts FaberRuntime.RouteManifest without introducing an upward module
    /// dependency. Files and in-memory callers share the same decoding path.
    public init(legacy: some Encodable) throws {
        try self.init(legacyJSON: JSONEncoder().encode(legacy))
    }

    public init(legacyJSON data: Data) throws {
        let old = try JSONDecoder().decode(LegacyManifest.self, from: data)
        let data = try JSONEncoder().encode(old)
        let wire = String(decoding: data, as: UTF8.self).precomposedStringWithCanonicalMapping
        let upgraded = try ParsedDocument().read(wire, upgrading: true)
        self = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(upgraded))
    }
}

/// Only the wire fields needed for conversion are mirrored here. In particular,
/// archived seed data remains data, never a synthesized shell command.
private struct LegacyManifest: Codable {
    let version: String
    let app: String
    let deepLinkScheme: String
    let webBaseURL: String?
    let macOSBundleID: String?
    let targets: [String: String]?
    let routes: [Route]
    let flows: [Flow]

    struct Route: Codable {
        let id: String
        let title: String
        let deepLink: String
        let webPath: String?
        let fixtures: [Fixture]
        let platforms: [FaberPlatform]

    }

    struct Fixture: Codable {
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

    struct Flow: Codable {
        let id: String
        let steps: [Step]
    }

    struct Step: Codable {
        let fromRoute: String
        let toRoute: String
        let action: [String: JSONValue]
        let assertions: [String]?
    }
}
