import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("Faber project manifest legacy RouteManifest bridge")
struct FaberManifestLegacyTests {
    private static let harness = """
    version: 1
    project: {id: example, name: Example}
    targets:
      webDesktop:
        platform: web
        app: "https://example.com"
        sourcePaths: ["web/src"]
        posture: desktop
        viewport: [1440, 900]
        build: {on: build, argv: ["npm", "run", "build"], cwd: "web", timeoutMs: 120000}
      androidFold:
        platform: android
        app: com.example.demo
        posture: unfolded
        install: {on: target, argv: ["adb", "install", "demo.apk"], timeoutMs: 60000}
        launchArgs: ["--es", "mode", "harness"]
    fixtures:
      populated:
        webDesktop: {ready: inbox-list, seed: {on: target, argv: [node, seed.mjs], timeoutMs: 5000}}
    routes:
      inbox:
        title: Inbox
        webDesktop: {open: /inbox, ready: inbox-list}
        androidFold: {open: "example://inbox", ready: inbox-list}
    flows:
      openSettings:
        - from: inbox
          action: {op: tap, target: settings-button}
          to: settings
          expect: {route: settings}
    matrix:
      dark: {target: webDesktop, route: inbox, fixture: populated, theme: dark, contrast: normal, locale: en-US, textScale: 1.0}
    diff:
      ignoreRegions:
        - {target: androidFold, route: inbox, rect: [0.01, 0, 0.12, 0.03], reason: system clock}
    """

    @Test func legacyDefaultsAndFixtureOptions() throws {
        let fixtures = [RouteFixture(name: "Populated", queryParams: ["count": "20"], seedData: "items", theme: .dark)]
        let routes = [
            RouteDefinition(id: "auth", title: "Auth", group: "Main", deepLink: "demo://route/auth",
                            fixtures: fixtures, platforms: [.macos, .web, .windows]),
            RouteDefinition(id: "info", title: "Info", group: "Main", deepLink: "/details",
                            webPath: "/about?info=1", fixtures: fixtures, platforms: [.macos, .web]),
        ]
        let old = RouteManifest(app: "Demo", deepLinkScheme: "demo", webBaseURL: "example.com/?mode=demo",
                                targets: RouteTargetDefaults(macOSBundleID: "com.example.demo", windowsProcess: "Demo"),
                                routes: routes)
        let manifest = try FaberManifest(legacy: old)
        let base = try #require(manifest.targets["web"]?.app)
        #expect(base == old.effectiveDefaultWebBaseURL)
        #expect(manifest.targets["windows"]?.app == old.defaultBundleID(for: .windows))
        #expect(manifest.targets["macos"]?.app == old.defaultBundleID(for: .macos))
        for route in old.routes {
            let binding = try #require(manifest.routes[route.id]?.targets["web"])
            #expect(RouteManifest.resolveURL(deepLink: binding.open, againstWebBaseURL: base)
                    == old.resolveDeepLink(for: route, baseURL: base))
            #expect(binding.fixtures?["Populated"]?.queryParams == ["count": "20"])
            #expect(binding.fixtures?["Populated"]?.seedData == "items")
            #expect(binding.fixtures?["Populated"]?.theme == .dark)
        }
        #expect(manifest.routes["auth"]?.targets["web"]?.open == "/route/auth")
        #expect(manifest.routes["info"]?.targets["macos"]?.open == "demo://details")
        let sample = try FaberManifest(legacy: RouteManifest.gravitasStarter())
        #expect(sample.targets.count == 7)
        #expect(sample.flows.count == 4)
    }

    @Test func legacyFallbackAndPrecedence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = RouteManifest.starter(app: "My App")
        try legacy.save(to: RouteManifest.manifestURL(inRepo: root))
        let converted = try FaberManifest.load(fromRepo: root)
        let bridged = try FaberManifest(legacy: legacy)
        #expect(converted == bridged)
        #expect(converted.project.name == "My App")
        #expect(converted.routes["home"]?.targets["ios"]?.open == "myapp://home")
        #expect(converted.fixtures["Populated"]?["web"] != nil)
        #expect(converted.flows["home-to-settings"]?.first?.action.target == "settings-button")
        #expect(converted.flows["foldable-posture-check"]?.first?.action.posture == .unfolded)
        let encoded = try JSONEncoder().encode(converted)
        #expect(try JSONDecoder().decode(FaberManifest.self, from: encoded) == converted)

        let yaml = root.appendingPathComponent("faber.yaml")
        try Data(Self.harness.utf8).write(to: yaml)
        #expect(try FaberManifest.load(fromRepo: root).project.id == "example")
        try Data("version: broken".utf8).write(to: yaml)
        #expect(throws: (any Error).self) { try FaberManifest.load(fromRepo: root) }
    }
}
