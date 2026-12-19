import FaberProtocol
import Testing

@Suite("Manifest posture matrix")
struct ProjectTargetPolicyTests {
    @Test func allPlatformAndPosturePairs() throws {
        let combinations: [(FaberPlatform, Set<FaberPosture>)] = [
            (.macos, [.desktop]), (.ios, [.phone, .tablet]),
            (.android, [.phone, .tablet, .folded, .halfOpen, .unfolded]),
            (.windows, [.desktop]), (.linux, [.desktop]),
            (.harmony, [.phone, .tablet, .folded, .halfOpen, .unfolded]),
            (.web, [.desktop, .phone, .tablet]),
        ]
        for (platform, legal) in combinations {
            for posture in FaberPosture.allCases {
                let yaml = """
                version: 1
                project: {id: demo, name: Demo}
                targets:
                  test: {platform: \(platform.rawValue), posture: \(posture.rawValue)}
                """
                if legal.contains(posture) {
                    _ = try FaberManifest.parse(yaml: yaml)
                } else {
                    #expect(throws: ManifestError.self) { try FaberManifest.parse(yaml: yaml) }
                }
            }
            #expect(ProjectTargetPolicy(platform: platform, posture: nil).validPosture)
        }
    }
}
