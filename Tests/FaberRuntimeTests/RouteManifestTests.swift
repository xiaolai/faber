import FaberRuntime
import Foundation
import Testing

@Suite("RouteManifest & RouteValidator Tests")
struct RouteManifestTests {
    @Test func loopbackAndQueryBoundaries() throws {
        #expect(RouteManifest.normalizedWebBaseURL("localhost.example") == "https://localhost.example")
        #expect(RouteManifest.normalizedWebBaseURL("localhost:8000") == "http://localhost:8000")
        let manifest = RouteManifest.starter(app: "demo")
        let route = try #require(manifest.routes.first)
        let url = manifest.resolveDeepLink(for: route, fixture: "x&theme=dark#section")
        #expect(url.contains("fixture=x%26theme%3Ddark%23section"))
        #expect(!url.contains("&theme="))
    }

    @Test("Starter manifest round-trips JSON and passes strict validation")
    func starterManifestValid() throws {
        let manifest = RouteManifest.starter(app: "Gravitas", deepLinkScheme: "gravitas")
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-routes-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fileURL = RouteManifest.manifestURL(inRepo: tmp)
        try manifest.save(to: fileURL)

        let reloaded = try RouteManifest.load(fromRepo: tmp)
        #expect(reloaded == manifest)

        let validation = RouteValidator.validate(reloaded, manifestPath: fileURL.path)
        #expect(validation.valid)
        #expect(validation.errorCount == 0)
        #expect(validation.routeCount == 3)
        #expect(validation.flowCount == 2)
    }

    @Test("Supports both string and structured object fixtures in JSON")
    func mixedFixtureDecoding() throws {
        let rawJSON = """
        {
          "version": "1.0",
          "app": "Mochie",
          "deepLinkScheme": "mochie",
          "routes": [
            {
              "id": "feed",
              "title": "Feed",
              "group": "Main",
              "deepLink": "mochie://feed",
              "fixtures": [
                "Light",
                {
                  "name": "Populated",
                  "description": "20 items with images",
                  "queryParams": { "count": "20", "mode": "rich" },
                  "theme": "dark"
                }
              ],
              "platforms": ["web", "ios", "android"]
            }
          ],
          "flows": []
        }
        """
        let manifest = try JSONDecoder().decode(RouteManifest.self, from: Data(rawJSON.utf8))
        #expect(manifest.routes.count == 1)
        #expect(manifest.routes[0].fixtures.count == 2)
        #expect(manifest.routes[0].fixtures[0].name == "Light")
        #expect(manifest.routes[0].fixtures[1].queryParams?["count"] == "20")

        let resolved = manifest.resolveDeepLink(
            for: manifest.routes[0],
            fixture: "Populated",
            theme: .dark
        )
        #expect(resolved == "mochie://feed?fixture=Populated&count=20&mode=rich&theme=dark")
    }

    @Test("Validator catches duplicate route IDs, missing fixtures, invalid deep-link templates, and broken flow edges")
    func validatorCatchesAllDefectClasses() {
        let badManifest = RouteManifest(
            version: "1.0",
            app: "BrokenApp",
            deepLinkScheme: "broken",
            routes: [
                RouteDefinition(
                    id: "home",
                    title: "Home",
                    group: "Main",
                    deepLink: "broken://home/{unclosed",
                    fixtures: [],
                    platforms: [.web]
                ),
                RouteDefinition(
                    id: "home",
                    title: "Duplicate Home",
                    group: "Main",
                    deepLink: "other://home",
                    fixtures: [RouteFixture(name: "Light"), RouteFixture(name: "light")],
                    platforms: [.ios]
                ),
            ],
            flows: [
                RouteFlow(
                    id: "broken-flow",
                    title: "Broken Flow",
                    steps: [
                        RouteFlowStep(
                            fromRoute: "home",
                            action: RouteFlowAction(kind: .tap),
                            toRoute: "ghost-route",
                            assertions: []
                        ),
                        RouteFlowStep(
                            fromRoute: "another-ghost",
                            action: RouteFlowAction(kind: .type, text: ""),
                            toRoute: "home",
                            assertions: []
                        ),
                    ]
                ),
            ]
        )

        let result = RouteValidator.validate(badManifest)
        #expect(!result.valid)
        let codes = Set(result.diagnostics.map(\.code))
        #expect(codes.contains("DUPLICATE_ROUTE_ID"))
        #expect(codes.contains("MISSING_FIXTURES"))
        #expect(codes.contains("DUPLICATE_FIXTURE"))
        #expect(codes.contains("INVALID_DEEPLINK_TEMPLATE"))
        #expect(codes.contains("DEEPLINK_SCHEME_MISMATCH"))
        #expect(codes.contains("BROKEN_FLOW_EDGE"))
        #expect(codes.contains("DISCONTINUOUS_FLOW_EDGE"))
        #expect(codes.contains("INVALID_FLOW_ACTION"))
    }

    @Test("Resolves custom-scheme routes against HTTPS webBaseURL and decodes optional manifest targets")
    func webBaseURLResolutionAndOptionalTargets() throws {
        let rawJSON = """
        {
          "version": "1.0",
          "app": "Mochie",
          "deepLinkScheme": "mochie",
          "webBaseURL": "https://app.mochie.cn",
          "macOSBundleID": "im.mochie.app",
          "targets": {
            "windowsProcess": "Mochie"
          },
          "routes": [
            {
              "id": "auth",
              "title": "Auth",
              "group": "Onboarding",
              "deepLink": "mochie://route/auth",
              "fixtures": ["Light", "Populated"],
              "platforms": ["macos", "windows", "web"]
            },
            {
              "id": "daemon",
              "title": "Local Daemon",
              "group": "Desktop",
              "deepLink": "mochie://route/settings?section=daemon",
              "webPath": "/settings?section=daemon",
              "fixtures": ["Light", "Populated"],
              "platforms": ["macos", "windows", "web"]
            }
          ],
          "flows": []
        }
        """
        let manifest = try JSONDecoder().decode(RouteManifest.self, from: Data(rawJSON.utf8))
        #expect(manifest.effectiveDefaultWebBaseURL == "https://app.mochie.cn")
        #expect(manifest.effectiveDefaultMacOSBundleID == "im.mochie.app")
        #expect(manifest.defaultBundleID(for: .macos) == "im.mochie.app")
        #expect(manifest.defaultBundleID(for: .windows) == "Mochie")

        let authURL = manifest.resolveDeepLink(
            for: manifest.routes[0],
            fixture: "Populated",
            theme: .light,
            baseURL: "https://app.mochie.cn"
        )
        #expect(authURL == "https://app.mochie.cn/route/auth?fixture=Populated&theme=light")

        let daemonURL = manifest.resolveDeepLink(
            for: manifest.routes[1],
            fixture: "Populated",
            theme: .dark,
            baseURL: "https://app.mochie.cn/?demo=1"
        )
        #expect(daemonURL == "https://app.mochie.cn/settings?demo=1&section=daemon&fixture=Populated&theme=dark")

        let nativeURL = manifest.resolveDeepLink(
            for: manifest.routes[0],
            fixture: "Populated",
            theme: .light,
            baseURL: nil
        )
        #expect(nativeURL == "mochie://route/auth?fixture=Populated&theme=light")
    }

    @Test("resolveDeepLink deduplicates and replaces existing fixture and theme query parameters")
    func deduplicatesFixtureAndThemeQueryParams() {
        let route = RouteDefinition(
            id: "vault",
            title: "Vault",
            group: "Primary",
            deepLink: "claviger://vault?fixture=populated&mode=list&theme=dark#top",
            fixtures: [
                RouteFixture(name: "typical", queryParams: ["fixture": "typical", "density": "compact"]),
            ],
            platforms: [.macos, .web]
        )
        let manifest = RouteManifest(app: "Claviger", deepLinkScheme: "claviger", routes: [route])

        let replaced = manifest.resolveDeepLink(for: route, fixture: "typical", theme: .light, baseURL: nil)
        #expect(replaced == "claviger://vault?fixture=typical&mode=list&theme=light&density=compact#top")
        #expect(replaced.components(separatedBy: "fixture=").count == 2)
        #expect(replaced.components(separatedBy: "theme=").count == 2)

        let kept = manifest.resolveDeepLink(for: route, fixture: nil, theme: nil, baseURL: nil)
        #expect(kept == "claviger://vault?fixture=populated&mode=list&theme=dark#top")
    }
}
