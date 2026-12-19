import FaberProtocol
import FaberSpecRegistry
import Foundation
import Testing
@testable import FaberCLI

@Suite("Repo Init & Agent Skill CLI")
struct RepoInitAndSkillCLITests {
    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeText(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - faber init

    @Test("faber init discovers sibling Linux clients and preserves existing route bindings", arguments: [false, true])
    func initDiscoversLinuxDesktopVariants(withLegacy: Bool) throws {
        let tmp = try makeTempDir(prefix: "faber-linux-clients")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try writeText("module example/core", to: tmp.appendingPathComponent("core/go.mod"))
        for desktop in LinuxDesktop.allCases {
            let path = tmp.appendingPathComponent("linux/\(desktop.rawValue)")
            let binary = "mochie-\(desktop.rawValue)"
            try writeText("module example/\(binary)\nreplace example/core => ../../core", to: path.appendingPathComponent("go.mod"))
            try writeText("build: bridge\n\tCGO_ENABLED=0 GOWORK=off go build -o build/\(binary) ./cmd/\(binary)\n",
                          to: path.appendingPathComponent("Makefile"))
            let main = desktop == .gnome ? "main_linux.go" : "main.go"
            try writeText("""
                flag.StringVar(&opts.DemoState, "demo-state", "", "Visual state: populated|empty|error|offline|prefs|narrow")
                flag.StringVar(&opts.ColorScheme, "color-scheme", "", "Theme: system|light|dark")
                """, to: path.appendingPathComponent("cmd/\(binary)/\(main)"))
        }
        if withLegacy {
            try writeText("""
                {
                  "version":"1.0", "app":"Example", "deepLinkScheme":"example", "webBaseURL":"localhost:3000",
                  "routes":[
                    {"id":"chat","title":"Chat","deepLink":"/chat","fixtures":["active"],"platforms":["web"]},
                    {"id":"settings","title":"Settings","deepLink":"/settings","fixtures":[],"platforms":["web"]},
                    {"id":"empty","title":"No items","deepLink":"/empty","fixtures":[],"platforms":["web"]}
                  ],
                  "flows":[{"id":"prefs","steps":[{"fromRoute":"chat","toRoute":"settings","action":{"kind":"tap","target":"settings"}}]}]
                }
                """, to: tmp.appendingPathComponent("contracts/faber.routes.json"))
        }

        let output = CLIRunner.run(arguments: ["init", "--dir", tmp.path, "--json"])
        #expect(output.exitCode == 0, "stderr: \(output.stderr)")
        let report = try JSONDecoder().decode(RepoInitReport.self, from: Data(output.stdout.utf8))
        #expect(!report.wroteFile)
        #expect(report.detectedPlatforms == (withLegacy ? ["linux", "web"] : ["linux"]))
        let manifest = try FaberManifest.parse(yaml: report.generatedYaml)
        _ = try manifest.requirePlatformEras()
        #expect(manifest.targets["linux"] == nil)
        #expect(manifest.matrix.count == (withLegacy ? 13 : 12))
        for desktop in LinuxDesktop.allCases {
            let targetID = "linux-\(desktop.rawValue)"
            let path = "linux/\(desktop.rawValue)"
            let target = try #require(manifest.targets[targetID])
            #expect(target.platform == .linux)
            #expect(target.desktop == desktop)
            #expect(target.toolkit == desktop.toolkit)
            #expect(target.sourcePaths == [path, "core"])
            #expect(target.build?.on == .target)
            #expect(target.build?.argv == ["make", "-C", path, "build"])
            #expect(target.app == "\(path)/build/mochie-\(desktop.rawValue)")
            for state in ["populated", "empty", "error", "offline", "prefs", "narrow"] {
                #expect(manifest.routes[state]?.targets[targetID]?.open == "demo:\(state)")
                #expect(manifest.matrix["\(targetID)-\(state)"]?.target == targetID)
                #expect(manifest.matrix["\(targetID)-\(state)"]?.route == state)
            }
            if withLegacy {
                #expect(manifest.routes["chat"]?.targets[targetID]?.open == "demo:populated")
                #expect(manifest.routes["settings"]?.targets[targetID]?.open == "demo:prefs")
            }
        }
        if withLegacy {
            #expect(manifest.routes["empty"]?.title == "No items")
            #expect(manifest.routes["chat"]?.targets["web"]?.open == "/chat")
            #expect(manifest.fixtures["active"]?["web"] != nil)
            #expect(manifest.flows["prefs"]?.first?.to == "settings")
            #expect(manifest.matrix["default"]?.target == "web")
        } else {
            #expect(manifest.matrix["default"] == nil)
        }
    }

    @Test("Desktop markers alone never invent demo routes, build commands, or executable arguments")
    func linuxDesktopDetectionAvoidsGuessingDemoSupport() throws {
        let tmp = try makeTempDir(prefix: "faber-linux-desktop")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try writeText("[Desktop Entry]\nExec=example %u", to: tmp.appendingPathComponent("linux/kde/packaging/example.desktop"))
        let report = try RepoInitAnalyzer.analyze(directory: tmp.path, write: false, force: false)
        let manifest = try FaberManifest.parse(yaml: report.generatedYaml)
        #expect(manifest.targets.keys.sorted() == ["linux-kde"])
        #expect(manifest.targets["linux-kde"]?.build == nil)
        #expect(manifest.targets["linux-kde"]?.app == nil)
        #expect(manifest.routes.isEmpty)
        #expect(manifest.matrix.isEmpty)
        #expect(try manifest.requirePlatformEras().targetVersion(for: .linux) == "6.6")
    }

    @Test("faber init detects all 7 platforms, token prefixes, deep links, routes file, and round-trips through FaberManifest")
    func initDetectsAllSevenPlatformsAndRoundTrips() throws {
        let tmp = try makeTempDir(prefix: "faber-repo-init-7os")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Apple (macOS + iOS)
        try writeText(
            """
            name: AcmeSuite
            targets:
              AcmeMac:
                platform: macOS
                info:
                  properties:
                    CFBundleURLSchemes:
                      - acme
              AcmeIOS:
                platform: iOS
            """,
            to: tmp.appendingPathComponent("apple/project.yml")
        )
        try writeText(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
              <key>LSMinimumSystemVersion</key><string>15.0</string>
              <key>CFBundleURLTypes</key><array><dict>
                <key>CFBundleURLSchemes</key><array><string>acme-apple</string></array>
              </dict></array>
            </dict></plist>
            """,
            to: tmp.appendingPathComponent("apple/Info.plist")
        )

        // Android
        try writeText("plugins { id(\"com.android.application\") }\n", to: tmp.appendingPathComponent("android/app/build.gradle.kts"))
        try writeText(
            """
            <manifest xmlns:android="http://schemas.android.com/apk/res/android">
              <application><activity><intent-filter>
                <data android:scheme="acme-android" />
                <data android:scheme="https" />
              </intent-filter></activity></application>
            </manifest>
            """,
            to: tmp.appendingPathComponent("android/app/src/main/AndroidManifest.xml")
        )

        // Windows
        try writeText("<Project Sdk=\"Microsoft.NET.Sdk\"></Project>\n", to: tmp.appendingPathComponent("windows/Acme.csproj"))
        try writeText(
            """
            <Package><Applications><Application><Extensions>
              <uap:Extension Category="windows.protocol"><uap:Protocol Name="acme-win" /></uap:Extension>
            </Extensions></Application></Applications></Package>
            """,
            to: tmp.appendingPathComponent("windows/Package.appxmanifest")
        )

        // Linux
        try writeText("[Desktop Entry]\nName=Acme\nType=Application\n", to: tmp.appendingPathComponent("linux/acme.desktop"))
        try writeText("[package]\nname = \"acme-linux\"\n[dependencies]\ngtk4 = \"0.9\"\nlibadwaita = \"0.7\"\n", to: tmp.appendingPathComponent("linux/Cargo.toml"))

        // HarmonyOS
        try writeText("{ \"name\": \"acme-harmony\" }\n", to: tmp.appendingPathComponent("harmony/oh-package.json5"))
        try writeText("{ \"app\": { \"bundleName\": \"com.acme.harmony\" } }\n", to: tmp.appendingPathComponent("harmony/AppScope/app.json5"))

        // Web
        try writeText("export default {};\n", to: tmp.appendingPathComponent("web/vite.config.ts"))
        try writeText("{ \"name\": \"acme-web\", \"scripts\": { \"dev\": \"vite\" } }\n", to: tmp.appendingPathComponent("web/package.json"))

        // Design tokens (CSS + Swift + TS) — includes excluded generic vars (--tw-, --webkit-)
        try writeText(
            """
            :root {
              --acme-surface: #ffffff;
              --acme-ink: #111111;
              --acme-border: #e5e5e5;
              --tw-ring-color: #000000;
              --tw-shadow: none;
              --tw-translate-x: 0;
              --webkit-tap-highlight: transparent;
              --webkit-font-smoothing: antialiased;
              --webkit-text-size-adjust: 100%;
            }
            """,
            to: tmp.appendingPathComponent("packages/acme-tokens/tokens.css")
        )
        try writeText("enum DS { static let spacing = 8 }\nenum AcmeTokens { static let corner = 12 }\n", to: tmp.appendingPathComponent("apple/Sources/Theme/AcmeTokens.swift"))

        // Route manifest
        try writeText(
            """
            {
              "version": "1.0",
              "app": "Acme Suite",
              "deepLinkScheme": "acme",
              "webBaseURL": "http://localhost:5173",
              "routes": []
            }
            """,
            to: tmp.appendingPathComponent("contracts/faber.routes.json")
        )

        let output = CLIRunner.run(arguments: ["init", "--dir", tmp.path, "--json"])
        #expect(output.exitCode == 0, "stderr: \(output.stderr)")

        let report = try JSONDecoder().decode(RepoInitReport.self, from: Data(output.stdout.utf8))
        #expect(report.repoPath == tmp.standardizedFileURL.path)
        #expect(report.appName == "Acme Suite")
        #expect(report.detectedPlatforms == ["macos", "ios", "android", "windows", "linux", "harmony", "web"])
        #expect(report.tokenPrefixes.contains("--acme-"))
        #expect(report.tokenPrefixes.contains("DS."))
        #expect(report.tokenPrefixes.contains("AcmeTokens."))
        #expect(!report.tokenPrefixes.contains("--tw-"))
        #expect(!report.tokenPrefixes.contains("--webkit-"))
        #expect(report.deepLinkSchemes == ["acme", "acme-android", "acme-apple", "acme-win"])
        #expect(report.routesFile == "contracts/faber.routes.json")
        #expect(report.wroteFile == false)
        #expect(!FileManager.default.fileExists(atPath: report.faberYamlPath))

        // Round-trip validation through FaberManifest AND requirePlatformEras()
        let manifest = try FaberManifest.parse(yaml: report.generatedYaml)
        let eras = try manifest.requirePlatformEras()
        #expect(try eras.targetVersion(for: .macos) == "26.0")
        #expect(try eras.targetVersion(for: .web) == "2026")
        #expect(manifest.version == 1)
        #expect(manifest.project.name == "Acme Suite")
        #expect(manifest.project.id == "acme-suite")
        #expect(manifest.tokenPrefixes?.contains("--acme-") == true)
        #expect(manifest.targets.count == 7)
        #expect(manifest.targets["web"]?.app == "http://localhost:5173")
        #expect(manifest.routes["home"]?.targets["macos"]?.open == "acme://home")
        #expect(manifest.routes["home"]?.targets["web"]?.open == "/")
        #expect(manifest.matrix["default"]?.route == "home")
    }

    @Test("faber init --write creates faber.yaml, refuses overwrite without --force, and overwrites with --force")
    func initWriteGuardAndForce() throws {
        let tmp = try makeTempDir(prefix: "faber-repo-init-write")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try writeText("export default {};\n", to: tmp.appendingPathComponent("vite.config.ts"))

        let first = CLIRunner.run(arguments: ["init", "--dir", tmp.path, "--write", "--json"])
        #expect(first.exitCode == 0, "stderr: \(first.stderr)")
        let firstReport = try JSONDecoder().decode(RepoInitReport.self, from: Data(first.stdout.utf8))
        #expect(firstReport.wroteFile == true)
        #expect(FileManager.default.fileExists(atPath: firstReport.faberYamlPath))

        // Second write without --force must fail cleanly
        let second = CLIRunner.run(arguments: ["init", "--dir", tmp.path, "--write", "--json"])
        #expect(second.exitCode == 1)
        let errEnvelope = try JSONDecoder().decode(CLIErrorReceipt.self, from: Data(second.stdout.utf8))
        #expect(errEnvelope.ok == false)
        #expect(errEnvelope.error.message.contains("--force"))

        // Third write with --force must succeed
        let forced = CLIRunner.run(arguments: ["init", "--dir", tmp.path, "--write", "--force", "--json"])
        #expect(forced.exitCode == 0, "stderr: \(forced.stderr)")
        let forcedReport = try JSONDecoder().decode(RepoInitReport.self, from: Data(forced.stdout.utf8))
        #expect(forcedReport.wroteFile == true)

        // Written file parses directly via FaberManifest.load(fromRepo:)
        let loaded = try FaberManifest.load(fromRepo: tmp)
        #expect(loaded.targets["web"]?.platform == .web)
    }

    @Test("faber init on empty directory still produces a valid parseable faber.yaml")
    func initEmptyDirectoryProducesValidManifest() throws {
        let tmp = try makeTempDir(prefix: "faber-repo-init-empty")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let output = CLIRunner.run(arguments: ["init", "--dir", tmp.path, "--json"])
        #expect(output.exitCode == 0, "stderr: \(output.stderr)")
        let report = try JSONDecoder().decode(RepoInitReport.self, from: Data(output.stdout.utf8))
        #expect(report.detectedPlatforms.isEmpty)
        let manifest = try FaberManifest.parse(yaml: report.generatedYaml)
        #expect(manifest.targets.count == 1)
    }

    // MARK: - faber skill

    @Test("Bundled SKILL.md matches repo skills/faber/SKILL.md byte-for-byte and is app-agnostic")
    func bundledSkillParityAndContent() throws {
        let repoSkillURL = Self.repoRootURL.appendingPathComponent("skills/faber/SKILL.md")
        let repoData = try Data(contentsOf: repoSkillURL)
        #expect(SkillCommands.bundledSkillData == repoData)

        let text = SkillCommands.bundledSkillContent
        #expect(text.contains("faber init"))
        #expect(text.contains("faber spec lock --project"))
        #expect(text.contains("faber hig brief"))
        #expect(text.contains("faber hig rule"))
        #expect(text.contains("faber audit --assets --path"))
        #expect(text.contains("faber gate"))
        #expect(text.contains("faber inspect --target"))
        #expect(text.contains("faber live capture"))
        #expect(text.contains("faber hig learn"))
        #expect(text.contains("faber mcp"))
        #expect(text.contains("faber_design_read"))
        #expect(text.contains("faber_design_run"))

        // Regression: no broken / non-existent CLI flags or MCP tools
        #expect(!text.contains("faber hig explain"))
        #expect(!text.contains("faber audit --asset "))
        #expect(!text.contains("faber_design_mutate"))

        // Strict app-agnostic check
        let lowered = text.lowercased()
        #expect(!lowered.contains("mochie"))
        #expect(!lowered.contains("claviger"))
        #expect(!lowered.contains("gravitas"))
    }

    @Test("YAML quoting escapes ASCII control chars and Unicode line breaks")
    func yamlControlCharEscaping() throws {
        let raw = "Acme\u{0007}\u{001B}\u{007F}\u{0085}\u{2028}\u{2029}App"
        let quoted = RepoInitAnalyzer.yamlQuoted(raw)
        #expect(quoted == "\"Acme\\u0007\\u001b\\u007f\\u0085\\u2028\\u2029App\"")

        // Verify YAMLParser + FaberManifest parse a manifest using yamlQuoted cleanly
        let yaml = """
        version: 1
        project:
          id: "acme"
          name: \(quoted)
        targets:
          web:
            platform: web
            posture: desktop
            viewport: [1440, 900]
        """
        let manifest = try FaberManifest.parse(yaml: yaml)
        #expect(manifest.project.name == raw)
    }

    @Test("faber init skips FIFOs, .app/.framework/vendor dirs, prioritizes contracts/faber.routes.json, and tags module.json5 as harmony")
    func initSafetyAndPriorityRegressions() throws {
        let tmp = try makeTempDir(prefix: "faber-repo-init-safety")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Create a real FIFO named Package.swift — must be skipped without hanging
        let fifoPath = tmp.appendingPathComponent("Package.swift").path
        #expect(mkfifo(fifoPath, 0o644) == 0)

        // Ignored dirs that must NOT trigger platform detection
        try writeText("export default {};\n", to: tmp.appendingPathComponent("vendor/vite.config.ts"))
        try writeText("export default {};\n", to: tmp.appendingPathComponent("third_party/vite.config.ts"))
        try writeText("export default {};\n", to: tmp.appendingPathComponent("worktrees/vite.config.ts"))
        try writeText("<plist/>", to: tmp.appendingPathComponent("Demo.app/Contents/Info.plist"))
        try writeText("<plist/>", to: tmp.appendingPathComponent("Lib.framework/Info.plist"))

        // HarmonyOS module.json5 alone must tag .harmony + extract scheme
        try writeText("{ \"module\": { \"abilities\": [{ \"skills\": [{ \"uris\": [{ \"scheme\": \"harmonydemo\" }] }] }] } }\n", to: tmp.appendingPathComponent("entry/src/main/module.json5"))

        // Alphabetically earlier lower-priority routes.json vs higher-priority contracts/faber.routes.json
        try writeText("{ \"app\": \"WrongName\", \"deepLinkScheme\": \"wrong\" }\n", to: tmp.appendingPathComponent("a/routes.json"))
        try writeText("{ \"app\": \"  RightName  \", \"deepLinkScheme\": \"right\" }\n", to: tmp.appendingPathComponent("contracts/faber.routes.json"))

        let report = try RepoInitAnalyzer.analyze(directory: tmp.path, write: false, force: false)
        #expect(report.detectedPlatforms == ["harmony"])
        #expect(report.appName == "RightName")
        #expect(report.routesFile == "contracts/faber.routes.json")
        #expect(report.deepLinkSchemes.contains("harmonydemo"))
        #expect(report.deepLinkSchemes.contains("right"))
    }

    @Test("CLI rejects conflicting --dir + positional dir and whitespace-only --dir")
    func initAndSkillRejectInvalidDirArgs() throws {
        let conflict = CLIRunner.run(arguments: ["init", "--dir", "/tmp", "/var", "--json"])
        #expect(conflict.exitCode == 2)

        let blankInit = CLIRunner.run(arguments: ["init", "--dir", "   ", "--json"])
        #expect(blankInit.exitCode == 2)

        let blankSkill = CLIRunner.run(arguments: ["skill", "install", "--dir", "   ", "--json"])
        #expect(blankSkill.exitCode == 2)
    }

    @Test("faber skill install --target all pre-flights all targets atomically before writing any file")
    func skillInstallAtomicPreFlightAcrossTargets() throws {
        let fakeHome = try makeTempDir(prefix: "faber-skill-atomic")
        defer { try? FileManager.default.removeItem(at: fakeHome) }

        // Place a conflicting file at target #3 (claude)
        let claudeSkill = SkillTarget.claude.skillFileURL(homeDirectory: fakeHome)
        try writeText("custom local edit\n", to: claudeSkill)

        #expect(throws: CLIError.self) {
            _ = try SkillCommands.run(
                .install(targets: SkillTarget.allCases, customDir: nil, force: false, json: true),
                homeDirectory: fakeHome
            )
        }

        // Targets #1 (agy) and #2 (codex) must NOT have been created
        #expect(!FileManager.default.fileExists(atPath: SkillTarget.agy.skillFileURL(homeDirectory: fakeHome).path))
        #expect(!FileManager.default.fileExists(atPath: SkillTarget.codex.skillFileURL(homeDirectory: fakeHome).path))

        // Also test broken symlink rejection
        let brokenHome = try makeTempDir(prefix: "faber-skill-symlink")
        defer { try? FileManager.default.removeItem(at: brokenHome) }
        let codexSkill = SkillTarget.codex.skillFileURL(homeDirectory: brokenHome)
        try FileManager.default.createDirectory(at: codexSkill.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: codexSkill.path, withDestinationPath: "/nonexistent/dangling/SKILL.md")

        #expect(throws: CLIError.self) {
            _ = try SkillCommands.run(
                .install(targets: SkillTarget.allCases, customDir: nil, force: true, json: true),
                homeDirectory: brokenHome
            )
        }
        #expect(!FileManager.default.fileExists(atPath: SkillTarget.agy.skillFileURL(homeDirectory: brokenHome).path))

        // ENOTDIR pre-flight: regular file blocking parent directory on target #3 (claude) must abort before touching target #1/#2
        let blockedHome = try makeTempDir(prefix: "faber-skill-enotdir")
        defer { try? FileManager.default.removeItem(at: blockedHome) }
        try writeText("blocker", to: blockedHome.appendingPathComponent(".claude"))

        #expect(throws: CLIError.self) {
            _ = try SkillCommands.run(
                .install(targets: SkillTarget.allCases, customDir: nil, force: false, json: true),
                homeDirectory: blockedHome
            )
        }
        #expect(!FileManager.default.fileExists(atPath: SkillTarget.agy.skillFileURL(homeDirectory: blockedHome).path))
        #expect(!FileManager.default.fileExists(atPath: SkillTarget.codex.skillFileURL(homeDirectory: blockedHome).path))
    }

    @Test("faber init preserves legacy faber.routes.json routes, fixtures, flows, typed target defaults, matrix, and platform eras")
    func initPreservesLegacyRoutesFixturesFlowsAndTypedTargets() throws {
        let tmp = try makeTempDir(prefix: "faber-repo-init-legacy-preserve")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Multiple CFBundleURLSchemes arrays in Info.plist + inline arrays in project.yml
        try writeText(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict>
              <key>LSMinimumSystemVersion</key><string>15.0</string>
              <key>CFBundleURLTypes</key><array>
                <dict><key>CFBundleURLSchemes</key><array><string>alpha-one</string></array></dict>
                <dict><key>CFBundleURLSchemes</key><array><string>beta-two</string></array></dict>
              </array>
            </dict></plist>
            """,
            to: tmp.appendingPathComponent("apple/Info.plist")
        )
        try writeText(
            """
            name: ZetaApp
            targets:
              Mac:
                platform: macOS
                info:
                  properties:
                    CFBundleURLSchemes: [gamma-three]
              IOS:
                platform: iOS
                info:
                  properties:
                    CFBundleURLSchemes: [delta-four]
            """,
            to: tmp.appendingPathComponent("apple/project.yml")
        )
        try writeText(
            """
            {
              "version": "1.0",
              "app": "Zeta",
              "deepLinkScheme": "zeta",
              "webBaseURL": "localhost:3000",
              "macOSBundleID": "com.zeta.macos",
              "targets": {
                "iosBundleID": "com.zeta.ios",
                "androidPackage": "com.zeta.android",
                "windowsProcess": "Zeta.exe",
                "harmonyBundleID": "com.zeta.harmony"
              },
              "routes": [
                {
                  "id": "inbox",
                  "title": "Inbox",
                  "deepLink": "/inbox",
                  "webPath": "/inbox",
                  "fixtures": [
                    { "name": "populated", "description": "Seeded inbox", "theme": "dark" }
                  ],
                  "platforms": ["macos", "ios", "android", "windows", "harmony", "web"]
                },
                {
                  "id": "settings",
                  "title": "Settings",
                  "deepLink": "/settings",
                  "fixtures": ["empty"],
                  "platforms": ["macos", "web"]
                }
              ],
              "flows": [
                {
                  "id": "openSettings",
                  "steps": [
                    {
                      "fromRoute": "inbox",
                      "toRoute": "settings",
                      "action": { "kind": "tap", "target": "settings-btn" },
                      "assertions": ["settings-visible"]
                    }
                  ]
                }
              ]
            }
            """,
            to: tmp.appendingPathComponent("contracts/faber.routes.json")
        )

        let report = try RepoInitAnalyzer.analyze(directory: tmp.path, write: true, force: false)
        // All CFBundleURLSchemes arrays across Info.plist & project.yml were extracted
        #expect(report.deepLinkSchemes.contains("alpha-one"))
        #expect(report.deepLinkSchemes.contains("beta-two"))
        #expect(report.deepLinkSchemes.contains("gamma-three"))
        #expect(report.deepLinkSchemes.contains("delta-four"))
        #expect(report.deepLinkSchemes.contains("zeta"))

        let manifest = try FaberManifest.load(fromRepo: tmp)
        // Platform eras pass requirePlatformEras()
        _ = try manifest.requirePlatformEras()

        // Typed RouteTargetDefaults preserved
        #expect(manifest.targets["web"]?.app == "http://localhost:3000")
        #expect(manifest.targets["macos"]?.app == "com.zeta.macos")
        #expect(manifest.targets["ios"]?.app == "com.zeta.ios")
        #expect(manifest.targets["android"]?.app == "com.zeta.android")
        #expect(manifest.targets["windows"]?.app == "Zeta.exe")
        #expect(manifest.targets["harmony"]?.app == "com.zeta.harmony")

        // All routes, fixtures, flows, and default matrix preserved
        #expect(manifest.routes.count == 2)
        #expect(manifest.routes["inbox"]?.targets["macos"]?.open == "zeta://inbox")
        #expect(manifest.routes["inbox"]?.targets["web"]?.open == "/inbox")
        #expect(manifest.routes["inbox"]?.targets["macos"]?.fixtures?["populated"]?.theme == .dark)
        #expect(manifest.fixtures["populated"]?["macos"] != nil)
        #expect(manifest.fixtures["empty"]?["web"] != nil)
        #expect(manifest.flows["openSettings"]?.count == 1)
        #expect(manifest.flows["openSettings"]?.first?.action.target == "settings-btn")
        #expect(manifest.matrix["default"] != nil)

        // EraCommands.run with isolated temp objects dir succeeds on generated faber.yaml (never writes to ~/.faber)
        let lockRes = try EraCommands.run(
            project: tmp.path,
            write: true,
            json: true,
            objects: tmp.appendingPathComponent("objects", isDirectory: true)
        )
        #expect(lockRes.exitCode == 0, "stderr: \(lockRes.stderr) stdout: \(lockRes.stdout)")
        // Legacy-imported platforms are also included in detectedPlatforms
        #expect(report.detectedPlatforms == ["macos", "ios", "android", "windows", "harmony", "web"])
    }

    @Test("faber init prefers route manifest scheme over alphabetically earlier plist scheme")
    func initPrefersAuthoritativeRouteManifestScheme() throws {
        let tmp = try makeTempDir(prefix: "faber-repo-init-scheme-prio")
        defer { try? FileManager.default.removeItem(at: tmp) }

        try writeText(
            """
            <plist version="1.0"><dict>
              <key>LSMinimumSystemVersion</key><string>15.0</string>
              <key>CFBundleURLTypes</key><array><dict>
                <key>CFBundleURLSchemes</key><array><string>aaa-aux</string></array>
              </dict></array>
            </dict></plist>
            """,
            to: tmp.appendingPathComponent("Info.plist")
        )
        try writeText("{ \"app\": \"Zeta\", \"deepLinkScheme\": \"zzz-primary\" }\n", to: tmp.appendingPathComponent("contracts/faber.routes.json"))

        let report = try RepoInitAnalyzer.analyze(directory: tmp.path, write: false, force: false)
        let manifest = try FaberManifest.parse(yaml: report.generatedYaml)
        #expect(manifest.routes["home"]?.targets["macos"]?.open == "zzz-primary://home")
    }

    @Test("Legacy positional faber init <dir> (including --json) without repo flags still initializes Icon Smith project")
    func legacyPositionalInitStillCreatesIconProject() throws {
        let tmp = try makeTempDir(prefix: "faber-legacy-positional-init")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let iconDir = tmp.appendingPathComponent("LegacyIconApp", isDirectory: true)
        let res = CLIRunner.run(arguments: ["init", iconDir.path])
        #expect(res.exitCode == 0, "stderr: \(res.stderr)")
        #expect(FileManager.default.fileExists(atPath: iconDir.appendingPathComponent("faber.json").path))
        #expect(FileManager.default.fileExists(atPath: iconDir.appendingPathComponent("Assets/fg_mark.png").path))
        #expect(!FileManager.default.fileExists(atPath: iconDir.appendingPathComponent("faber.yaml").path))

        let iconDirJSON = tmp.appendingPathComponent("LegacyIconAppJSON", isDirectory: true)
        let resJSON = CLIRunner.run(arguments: ["init", iconDirJSON.path, "--json"])
        #expect(resJSON.exitCode == 0, "stderr: \(resJSON.stderr)")
        #expect(FileManager.default.fileExists(atPath: iconDirJSON.appendingPathComponent("faber.json").path))
        #expect(FileManager.default.fileExists(atPath: iconDirJSON.appendingPathComponent("Assets/fg_mark.png").path))
        #expect(!FileManager.default.fileExists(atPath: iconDirJSON.appendingPathComponent("faber.yaml").path))
    }

    @Test("faber init handles >256 KiB faber.routes.json, defaults web app URL, and prefers web route for default matrix")
    func initLargeRoutesManifestDefaultWebAppAndWebMatrixPreference() throws {
        let tmp = try makeTempDir(prefix: "faber-repo-init-large-routes")
        defer { try? FileManager.default.removeItem(at: tmp) }

        try writeText("export default {};\n", to: tmp.appendingPathComponent("web/next.config.mjs"))
        // Pad a valid faber.routes.json past 256 KiB (> 262,144 bytes) with route #1 macos-only and route #2 with web
        let longDescription = String(repeating: "a", count: 300_000)
        let routesJSON = """
        {
          "version": "1.0",
          "app": "BigApp",
          "deepLinkScheme": "bigapp",
          "routes": [
            {
              "id": "aaa-native-only",
              "title": "Native Only",
              "deepLink": "/native",
              "fixtures": [{ "name": "padded", "description": "\(longDescription)" }],
              "platforms": ["macos"]
            },
            {
              "id": "bbb-web-ready",
              "title": "Web Ready",
              "deepLink": "/web",
              "webPath": "/web",
              "fixtures": [],
              "platforms": ["macos", "web"]
            }
          ],
          "flows": []
        }
        """
        #expect(routesJSON.utf8.count > 256 * 1024)
        try writeText(routesJSON, to: tmp.appendingPathComponent("contracts/faber.routes.json"))

        let report = try RepoInitAnalyzer.analyze(directory: tmp.path, write: false, force: false)
        let manifest = try FaberManifest.parse(yaml: report.generatedYaml)
        #expect(manifest.routes.count == 2)
        // Next.js detected without webBaseURL -> defaults to http://127.0.0.1:3000
        #expect(manifest.targets["web"]?.app == "http://127.0.0.1:3000")
        // Default matrix prefers first route with a runnable web binding ("bbb-web-ready"), not "aaa-native-only"
        #expect(manifest.matrix["default"]?.route == "bbb-web-ready")
        #expect(manifest.matrix["default"]?.target == "web")

        // Malformed faber.routes.json must fail explicitly instead of silently shadowing
        let badTmp = try makeTempDir(prefix: "faber-repo-init-bad-routes")
        defer { try? FileManager.default.removeItem(at: badTmp) }
        try writeText("{ broken json", to: badTmp.appendingPathComponent("contracts/faber.routes.json"))
        #expect(throws: CLIError.self) {
            _ = try RepoInitAnalyzer.analyze(directory: badTmp.path, write: false, force: false)
        }
    }

    @Test("faber skill install rejects dangling intermediate symlinks in preflight and deduplicates symlinked roots")
    func skillInstallDanglingIntermediateSymlinkAndSymlinkDeduplication() throws {
        // 1. Dangling intermediate symlink (.claude/skills -> missing) must abort before touching agy or codex
        let danglingHome = try makeTempDir(prefix: "faber-skill-dangling-mid")
        defer { try? FileManager.default.removeItem(at: danglingHome) }
        let claudeDir = danglingHome.appendingPathComponent(".claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: claudeDir.appendingPathComponent("skills").path,
            withDestinationPath: "/nonexistent/dangling/skills-dir"
        )

        #expect(throws: CLIError.self) {
            _ = try SkillCommands.run(
                .install(targets: SkillTarget.allCases, customDir: nil, force: false, json: true),
                homeDirectory: danglingHome
            )
        }
        #expect(!FileManager.default.fileExists(atPath: SkillTarget.agy.skillFileURL(homeDirectory: danglingHome).path))
        #expect(!FileManager.default.fileExists(atPath: SkillTarget.codex.skillFileURL(homeDirectory: danglingHome).path))

        // 2. Two agent roots sharing one physical directory via symlink must succeed without failing .withoutOverwriting
        let sharedHome = try makeTempDir(prefix: "faber-skill-shared-roots")
        defer { try? FileManager.default.removeItem(at: sharedHome) }
        let sharedSkillsDir = sharedHome.appendingPathComponent("shared-skills", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedSkillsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedHome.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sharedHome.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: sharedHome.appendingPathComponent(".codex/skills").path,
            withDestinationPath: sharedSkillsDir.path
        )
        try FileManager.default.createSymbolicLink(
            atPath: sharedHome.appendingPathComponent(".claude/skills").path,
            withDestinationPath: sharedSkillsDir.path
        )

        let res = try SkillCommands.run(
            .install(targets: SkillTarget.allCases, customDir: nil, force: false, json: true),
            homeDirectory: sharedHome
        )
        #expect(res.exitCode == 0)
        let receipt = try JSONDecoder().decode(SkillInstallReceipt.self, from: Data(res.stdout.utf8))
        #expect(receipt.results.count == 4)
        #expect(receipt.results.allSatisfy { $0.status == "installed" })
        #expect(FileManager.default.fileExists(atPath: sharedSkillsDir.appendingPathComponent("faber/SKILL.md").path))
    }

    @Test("Platform-specific schemes, web route extraction, per-dir Apple fallback, route priority, and skill status error")
    func finalAuditRegressions() throws {
        // 1. Platform-specific schemes: iOS alpha:// + Android beta:// + per-dir Apple fallback (mac/Package.swift + ios/Info.plist)
        let tmp = try makeTempDir(prefix: "faber-repo-init-platform-schemes")
        defer { try? FileManager.default.removeItem(at: tmp) }

        try writeText("let package = Package(name: \"MacTool\", platforms: [.macOS(.v15)])\n", to: tmp.appendingPathComponent("mac/Package.swift"))
        try writeText(
            """
            <plist version="1.0"><dict>
              <key>CFBundleURLTypes</key><array><dict>
                <key>CFBundleURLSchemes</key><array><string>alpha</string></array>
              </dict></array>
            </dict></plist>
            """,
            to: tmp.appendingPathComponent("ios/Info.plist")
        )
        try writeText(
            """
            <manifest xmlns:android="http://schemas.android.com/apk/res/android">
              <application><activity><intent-filter>
                <data android:scheme="beta" />
              </intent-filter></activity></application>
            </manifest>
            """,
            to: tmp.appendingPathComponent("android/AndroidManifest.xml")
        )

        let report = try RepoInitAnalyzer.analyze(directory: tmp.path, write: false, force: false)
        #expect(report.detectedPlatforms == ["macos", "ios", "android"])
        let manifest = try FaberManifest.parse(yaml: report.generatedYaml)
        #expect(manifest.routes["home"]?.targets["ios"]?.open == "alpha://home")
        #expect(manifest.routes["home"]?.targets["android"]?.open == "beta://home")

        // 2. Web route extraction from src/routes.ts
        let webTmp = try makeTempDir(prefix: "faber-repo-init-web-routes")
        defer { try? FileManager.default.removeItem(at: webTmp) }
        try writeText("export default {};\n", to: webTmp.appendingPathComponent("vite.config.ts"))
        try writeText(
            """
            export const routes = [
              { path: '/' },
              { path: '/settings' },
              { path: '/docs/intro' },
            ];
            """,
            to: webTmp.appendingPathComponent("src/routes.ts")
        )
        let webReport = try RepoInitAnalyzer.analyze(directory: webTmp.path, write: false, force: false)
        let webManifest = try FaberManifest.parse(yaml: webReport.generatedYaml)
        #expect(webManifest.routes["home"]?.targets["web"]?.open == "/")
        #expect(webManifest.routes["settings"]?.targets["web"]?.open == "/settings")
        #expect(webManifest.routes["docs-intro"]?.targets["web"]?.open == "/docs/intro")

        // 3. Valid contracts/faber.routes.json wins over malformed examples/faber.routes.json
        let prioTmp = try makeTempDir(prefix: "faber-repo-init-route-winner")
        defer { try? FileManager.default.removeItem(at: prioTmp) }
        try writeText("{ broken", to: prioTmp.appendingPathComponent("examples/faber.routes.json"))
        try writeText("{ \"app\": \"Winner\", \"deepLinkScheme\": \"winner\" }\n", to: prioTmp.appendingPathComponent("contracts/faber.routes.json"))
        let prioReport = try RepoInitAnalyzer.analyze(directory: prioTmp.path, write: false, force: false)
        #expect(prioReport.appName == "Winner")
        #expect(prioReport.routesFile == "contracts/faber.routes.json")

        // 4. faber skill status surfaces explicit error when destination is a directory (not ENOENT)
        let statusTmp = try makeTempDir(prefix: "faber-skill-status-err")
        defer { try? FileManager.default.removeItem(at: statusTmp) }
        try FileManager.default.createDirectory(at: statusTmp.appendingPathComponent("faber/SKILL.md"), withIntermediateDirectories: true)
        let statusRes = CLIRunner.run(arguments: ["skill", "status", "--dir", statusTmp.path, "--json"])
        #expect(statusRes.exitCode == 1)
    }

    @Test("faber skill print, status, and install lifecycle works cleanly with --dir")
    func skillPrintInstallStatusLifecycle() throws {
        let tmp = try makeTempDir(prefix: "faber-skill-cli")
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. print --json
        let printRes = CLIRunner.run(arguments: ["skill", "print", "--json"])
        #expect(printRes.exitCode == 0, "stderr: \(printRes.stderr)")
        let printReceipt = try JSONDecoder().decode(SkillPrintReceipt.self, from: Data(printRes.stdout.utf8))
        #expect(printReceipt.name == "faber")
        #expect(printReceipt.sha256 == SkillCommands.bundledSkillSHA256)
        #expect(printReceipt.content == SkillCommands.bundledSkillContent)

        // 2. status before install -> not installed
        let statusBefore = CLIRunner.run(arguments: ["skill", "status", "--dir", tmp.path, "--json"])
        #expect(statusBefore.exitCode == 0)
        let statusBeforeReceipt = try JSONDecoder().decode(SkillStatusReceipt.self, from: Data(statusBefore.stdout.utf8))
        #expect(statusBeforeReceipt.targets.count == 1)
        #expect(statusBeforeReceipt.targets[0].installed == false)
        #expect(statusBeforeReceipt.targets[0].upToDate == false)

        // 3. install -> installed
        let install1 = CLIRunner.run(arguments: ["skill", "install", "--dir", tmp.path, "--json"])
        #expect(install1.exitCode == 0, "stderr: \(install1.stderr)")
        let install1Receipt = try JSONDecoder().decode(SkillInstallReceipt.self, from: Data(install1.stdout.utf8))
        #expect(install1Receipt.results.count == 1)
        #expect(install1Receipt.results[0].status == "installed")
        let installedPath = install1Receipt.results[0].path
        #expect(FileManager.default.fileExists(atPath: installedPath))

        // 4. idempotent re-install -> up_to_date
        let install2 = CLIRunner.run(arguments: ["skill", "install", "--dir", tmp.path, "--json"])
        #expect(install2.exitCode == 0)
        let install2Receipt = try JSONDecoder().decode(SkillInstallReceipt.self, from: Data(install2.stdout.utf8))
        #expect(install2Receipt.results[0].status == "up_to_date")

        // 5. status after install -> installed & upToDate
        let statusAfter = CLIRunner.run(arguments: ["skill", "status", "--dir", tmp.path, "--json"])
        #expect(statusAfter.exitCode == 0)
        let statusAfterReceipt = try JSONDecoder().decode(SkillStatusReceipt.self, from: Data(statusAfter.stdout.utf8))
        #expect(statusAfterReceipt.targets[0].installed == true)
        #expect(statusAfterReceipt.targets[0].upToDate == true)
        #expect(statusAfterReceipt.targets[0].installedSha256 == SkillCommands.bundledSkillSHA256)

        // 6. external modification -> status shows outdated, install without --force fails, --force updates
        try Data("stale skill content\n".utf8).write(to: URL(fileURLWithPath: installedPath))

        let statusOutdated = CLIRunner.run(arguments: ["skill", "status", "--dir", tmp.path, "--json"])
        #expect(statusOutdated.exitCode == 0)
        let outdatedReceipt = try JSONDecoder().decode(SkillStatusReceipt.self, from: Data(statusOutdated.stdout.utf8))
        #expect(outdatedReceipt.targets[0].installed == true)
        #expect(outdatedReceipt.targets[0].upToDate == false)

        let conflictInstall = CLIRunner.run(arguments: ["skill", "install", "--dir", tmp.path, "--json"])
        #expect(conflictInstall.exitCode == 1)
        let errEnvelope = try JSONDecoder().decode(CLIErrorReceipt.self, from: Data(conflictInstall.stdout.utf8))
        #expect(errEnvelope.error.message.contains("--force"))

        let forcedInstall = CLIRunner.run(arguments: ["skill", "install", "--dir", tmp.path, "--force", "--json"])
        #expect(forcedInstall.exitCode == 0)
        let forcedReceipt = try JSONDecoder().decode(SkillInstallReceipt.self, from: Data(forcedInstall.stdout.utf8))
        #expect(forcedReceipt.results[0].status == "updated")
    }
}
