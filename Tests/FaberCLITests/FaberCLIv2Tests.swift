#if !FABER_APP_STORE
import Foundation
import Testing

@Suite("Faber v2 CLI End-to-End Tests")
struct FaberCLIv2Tests {
    // MARK: - Helpers

    private struct CLIResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static var packageRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func cliExecutableURL() throws -> URL {
        let fm = FileManager.default
        // Swift Testing may load this suite without registering its bundle
        // in allBundles. Resolve the sibling executable in the same build.
        final class BundleMarker: NSObject {}
        let directory = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent()
        var candidates: [URL] = [directory.appendingPathComponent("faber")]

        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            let dir = bundle.bundleURL.deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("faber"))
        }

        let root = Self.packageRootURL
        candidates.append(root.appendingPathComponent(".build/debug/faber"))
        candidates.append(root.appendingPathComponent(".build/arm64-apple-macosx/debug/faber"))
        candidates.append(root.appendingPathComponent(".build/x86_64-apple-macosx/debug/faber"))
        candidates.append(root.appendingPathComponent(".build/release/faber"))

        for candidate in candidates where fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }

        struct MissingBinaryError: Error, CustomStringConvertible {
            let searched: [String]
            var description: String {
                "Could not locate built faber executable. Searched: \(searched.joined(separator: ", "))"
            }
        }
        throw MissingBinaryError(searched: candidates.map(\.path))
    }

    private func runCLI(_ arguments: [String]) throws -> CLIResult {
        let executable = try cliExecutableURL()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = Self.packageRootURL

        var env = ProcessInfo.processInfo.environment
        env["FABER_CONFORMANCE_DIR"] = Self.packageRootURL.appendingPathComponent("conformance").path
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.wait()
        process.waitUntilExit()

        return CLIResult(
            exitCode: process.terminationStatus,
            stdout: String(data: stdoutBox.data, encoding: .utf8) ?? "",
            stderr: String(data: stderrBox.data, encoding: .utf8) ?? ""
        )
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func parseJSONObject(_ text: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(text.utf8))
        return try #require(obj as? [String: Any])
    }

    // MARK: - Help & Subcommand Discovery

    @Test("v2 help text documents spec, tokens, spike, gate, and audit subcommands")
    func v2HelpText() throws {
        let top = try runCLI(["--help"])
        #expect(top.exitCode == 0)
        #expect(top.stdout.contains("faber spec"))
        #expect(top.stdout.contains("faber tokens"))
        #expect(top.stdout.contains("faber spike"))
        #expect(top.stdout.contains("faber gate"))
        #expect(top.stdout.contains("faber audit"))

        for sub in ["spec", "tokens", "spike", "gate", "audit"] {
            let subHelp = try runCLI([sub, "--help"])
            #expect(subHelp.exitCode == 0, "help failed for \(sub): \(subHelp.stderr)")
            #expect(subHelp.stdout.contains(sub))
        }
    }

    // MARK: - faber spec

    @Test("spec list, inspect, check-freshness, and harvest return valid --json receipts")
    func specSubcommands() throws {
        // 1. spec list
        let listRes = try runCLI(["spec", "list", "--json"])
        #expect(listRes.exitCode == 0, "stderr: \(listRes.stderr)")
        let listJSON = try parseJSONObject(listRes.stdout)
        #expect(listJSON["platformCount"] as? Int == 7)
        let platforms = listJSON["platforms"] as? [[String: Any]] ?? []
        #expect(platforms.count == 7)
        let ids = Set(platforms.compactMap { $0["platform"] as? String })
        #expect(ids == Set(["macos", "ios", "android", "windows", "linux", "harmonyos", "web"]))

        // 2. spec inspect macos & android
        let macRes = try runCLI(["spec", "inspect", "macos", "--json"])
        #expect(macRes.exitCode == 0, "stderr: \(macRes.stderr)")
        let macJSON = try parseJSONObject(macRes.stdout)
        #expect(macJSON["platform"] as? String == "macos")
        let macIcon = macJSON["iconSpec"] as? [String: Any]
        #expect(macIcon?["canvasSizePx"] as? Int == 1024)

        let androidRes = try runCLI(["spec", "inspect", "android", "--json"])
        #expect(androidRes.exitCode == 0, "stderr: \(androidRes.stderr)")
        let androidJSON = try parseJSONObject(androidRes.stdout)
        let androidMasks = androidJSON["masks"] as? [[String: Any]] ?? []
        #expect(androidMasks.count == 6)

        // Unknown platform returns exit 2
        let badSpec = try runCLI(["spec", "inspect", "plan9"])
        #expect(badSpec.exitCode == 2)

        // 3. spec check-freshness
        let freshRes = try runCLI(["spec", "check-freshness", "--json"])
        #expect(freshRes.exitCode == 0, "stderr: \(freshRes.stderr)")
        let freshJSON = try parseJSONObject(freshRes.stdout)
        let status = freshJSON["status"] as? String
        #expect(status == "fresh" || status == "stale" || status == "unavailable")
        #expect((freshJSON["probes"] as? [[String: Any]] ?? []).count == 5)

        // 4. spec harvest (and top-level harvest alias)
        let harvestRes = try runCLI([
            "spec", "harvest",
            "--stacks-dir", Self.packageRootURL.appendingPathComponent("stacks").path,
            "--json",
        ])
        #expect(harvestRes.exitCode == 3, "stderr: \(harvestRes.stderr)")
        let harvestJSON = try parseJSONObject(harvestRes.stdout)
        #expect(harvestJSON["mode"] as? String == "PROPOSED_DIFF_ONLY")
        #expect(harvestJSON["status"] as? String == "UNKNOWN")
        #expect(!(harvestJSON["findings"] as? [String] ?? []).isEmpty)
        #expect((harvestJSON["mutatedLockfiles"] as? [String] ?? ["nonempty"]).isEmpty)
        #expect(!(harvestJSON["pinsChecked"] as? [String: String] ?? [:]).isEmpty)

        let topHarvestRes = try runCLI([
            "harvest",
            "--stacks-dir", Self.packageRootURL.appendingPathComponent("stacks").path,
            "--json",
        ])
        #expect(topHarvestRes.exitCode == 3, "stderr: \(topHarvestRes.stderr)")
        let topHarvestJSON = try parseJSONObject(topHarvestRes.stdout)
        #expect(topHarvestJSON["mode"] as? String == "PROPOSED_DIFF_ONLY")
        #expect(topHarvestJSON["status"] as? String == "UNKNOWN")
    }

    @Test("spec harvest preserves all local SDK facts and propagates clean, drift and unknown checks")
    func specHarvestLocalEvidence() throws {
        let directory = try makeTempDirectory(prefix: "faber-cli-harvest")
        defer { try? FileManager.default.removeItem(at: directory) }

        func write(_ name: String, _ content: String) throws -> String {
            let url = directory.appendingPathComponent(name)
            try content.write(to: url, atomically: true, encoding: .utf8)
            return url.path
        }
        let swift = try write("SwiftUI.swiftinterface", "@available(macOS 99.0, *)\npublic struct Glass {}")
        let gir = try write("Gtk.gir", #"<repository><namespace name="Gtk" version="4.0"/></repository>"#)
        let mdn = try write("bcd.json", #"{"css":{"__compat":{"status":{"deprecated":false}}}}"#)
        let xml = """
        <metadata><groupId>androidx.compose.material3</groupId><artifactId>material3</artifactId>
        <versioning><release>1.4.0</release></versioning></metadata>
        """
        let maven = try write("maven-metadata.xml", xml)
        let other = try write("other.xml", xml.replacingOccurrences(of: "1.4.0", with: "1.5.0"))
        let out = directory.appendingPathComponent("ignored.json")
        let args = ["spec", "harvest", "--source", "local", "--check", "--json",
                    "--swiftinterface", swift, "--gir", gir, "--mdn-bcd", mdn, "--maven", maven,
                    "--out", out.path]
        let clean = try runCLI(args)
        #expect(clean.exitCode == 0, "stderr: \(clean.stderr)")
        let payload = try parseJSONObject(clean.stdout)
        #expect(payload["status"] as? String == "CLEAN")
        #expect(payload["coverage"] as? [String] == ["android", "linux", "macos", "web"])
        #expect((payload["sourceDigests"] as? [String: String])?.count == 4)
        let facts = try #require(payload["harvested"] as? [String: [[String: Any]]])
        #expect(facts["maven"]?.first?["pinKey"] as? String == "material3")
        #expect(facts["gir"]?.count == 1)
        #expect(!FileManager.default.fileExists(atPath: out.path))

        let drift = try runCLI(args + ["--maven", other])
        #expect(drift.exitCode == 2, "stderr: \(drift.stderr)")
        let proposal = try parseJSONObject(drift.stdout)
        #expect(proposal["status"] as? String == "DRIFT")
        #expect(proposal["proposalCount"] as? Int == 1)
        let missing = try runCLI(args + ["--platform", "all"])
        #expect(missing.exitCode == 3, "stderr: \(missing.stderr)")
        let failure = try parseJSONObject(missing.stdout)
        #expect(failure["status"] as? String == "UNKNOWN")
        #expect(!FileManager.default.fileExists(atPath: out.path))
    }

    // MARK: - faber tokens

    @Test("tokens validate passes valid DTCG tokens, rejects bad contrast/raw-px, and tokens compile emits all 6 ecosystems")
    func tokensValidateAndCompile() throws {
        let tmp = try makeTempDirectory(prefix: "faber-cli-v2-tokens")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let validTokens = """
        {
          "color": {
            "$type": "color",
            "surface": { "canvas": { "$value": "#FFFFFF" } },
            "text": { "primary": { "$value": "#111827" } }
          },
          "space": {
            "$type": "dimension",
            "md": { "$value": "16px" }
          },
          "typography": {
            "$type": "typography",
            "body": {
              "$value": {
                "fontFamily": ["SF Pro Text", "PingFang SC", "sans-serif"],
                "fontSize": "1rem",
                "fontWeight": 400,
                "lineHeight": 1.6
              }
            }
          }
        }
        """
        let validURL = tmp.appendingPathComponent("tokens.json")
        try validTokens.write(to: validURL, atomically: true, encoding: .utf8)

        let valRes = try runCLI(["tokens", "validate", validURL.path, "--json"])
        #expect(valRes.exitCode == 0, "stderr: \(valRes.stderr)")
        let valJSON = try parseJSONObject(valRes.stdout)
        #expect(valJSON["valid"] as? Bool == true)
        #expect(valJSON["tokenCount"] as? Int == 4)
        #expect((valJSON["tokensSHA256"] as? String)?.count == 64)

        // Invalid tokens: raw px on body + low contrast
        let invalidTokens = """
        {
          "color": {
            "$type": "color",
            "surface": { "canvas": { "$value": "#FFFFFF" } },
            "text": { "primary": { "$value": "#E5E7EB" } }
          },
          "typography": {
            "$type": "typography",
            "body": {
              "$value": {
                "fontFamily": ["SF Pro Text", "sans-serif"],
                "fontSize": "14px",
                "fontWeight": 400,
                "lineHeight": 1.1
              }
            }
          }
        }
        """
        let invalidURL = tmp.appendingPathComponent("bad-tokens.json")
        try invalidTokens.write(to: invalidURL, atomically: true, encoding: .utf8)

        let badValRes = try runCLI(["tokens", "validate", invalidURL.path, "--json"])
        #expect(badValRes.exitCode == 1)
        let badValJSON = try parseJSONObject(badValRes.stdout)
        #expect(badValJSON["valid"] as? Bool == false)

        // Compile all 7 ecosystems (including GTK4/Libadwaita CSS)
        let compileOut = tmp.appendingPathComponent("compiled-ds", isDirectory: true)
        let compileRes = try runCLI([
            "tokens", "compile", validURL.path,
            "--targets", "swift,css,kotlin,xaml,rust,gtk-css,arkts",
            "--out", compileOut.path,
            "--json",
        ])
        #expect(compileRes.exitCode == 0, "stderr: \(compileRes.stderr)")
        let compileJSON = try parseJSONObject(compileRes.stdout)
        let artifacts = compileJSON["artifacts"] as? [[String: Any]] ?? []
        #expect(artifacts.count == 7)

        let fm = FileManager.default
        for fileName in ["DS.swift", "tokens.css", "DSTokens.kt", "DSResources.xaml", "ds_tokens.rs", "gtk-tokens.css", "DSTokens.ets"] {
            #expect(fm.fileExists(atPath: compileOut.appendingPathComponent(fileName).path), "Missing \(fileName)")
        }
    }

    // MARK: - faber spike init & build + faber gate --strict

    @Test("spike init + spike build emit all 7 targets, enforce utility.menu-bar macOS-only, and pass gate --strict")
    func spikeInitBuildAndGateStrict() throws {
        let tmp = try makeTempDirectory(prefix: "faber-cli-v2-spike")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default

        // 1. spike init studio.three-pane --targets macos,web
        let initOut = tmp.appendingPathComponent("studio-spike", isDirectory: true)
        let initRes = try runCLI([
            "spike", "init", "studio.three-pane",
            "--targets", "macos,web",
            "--out", initOut.path,
            "--name", "Chronicle",
            "--json",
        ])
        #expect(initRes.exitCode == 0, "stderr: \(initRes.stderr)")
        let initJSON = try parseJSONObject(initRes.stdout)
        #expect(initJSON["archetype"] as? String == "studio.three-pane")
        #expect(initJSON["appName"] as? String == "Chronicle")
        #expect(initJSON["emittedCount"] as? Int == 2)
        #expect(initJSON["unsupportedCount"] as? Int == 0)

        #expect(fm.fileExists(atPath: initOut.appendingPathComponent("faber.ui.json").path))
        #expect(fm.fileExists(atPath: initOut.appendingPathComponent("tokens.json").path))
        #expect(fm.fileExists(atPath: initOut.appendingPathComponent("macos/Generated/DS.swift").path))
        #expect(fm.fileExists(atPath: initOut.appendingPathComponent("web/Generated/tokens.css").path))

        // 2. gate --strict on multi-target root AND single-target subdir -> PASS
        let rootGateRes = try runCLI(["gate", initOut.path, "--strict", "--json"])
        #expect(rootGateRes.exitCode == 0, "stdout: \(rootGateRes.stdout)\nstderr: \(rootGateRes.stderr)")
        let rootGateJSON = try parseJSONObject(rootGateRes.stdout)
        #expect(rootGateJSON["verdict"] as? String == "PASS")
        #expect(rootGateJSON["strict"] as? Bool == true)

        let macGateRes = try runCLI(["gate", initOut.appendingPathComponent("macos").path, "--strict", "--json"])
        #expect(macGateRes.exitCode == 0, "stdout: \(macGateRes.stdout)\nstderr: \(macGateRes.stderr)")
        let macGateJSON = try parseJSONObject(macGateRes.stdout)
        #expect(macGateJSON["verdict"] as? String == "PASS")

        // 3. Tamper Generated/DS.swift -> gate --strict fails with exit 1 & PROV-001
        let dsSwiftURL = initOut.appendingPathComponent("macos/Generated/DS.swift")
        let originalDS = try String(contentsOf: dsSwiftURL, encoding: .utf8)
        try (originalDS + "\n// tampered\n").write(to: dsSwiftURL, atomically: true, encoding: .utf8)

        let tamperGateRes = try runCLI(["gate", initOut.appendingPathComponent("macos").path, "--strict", "--json"])
        #expect(tamperGateRes.exitCode == 1)
        let tamperJSON = try parseJSONObject(tamperGateRes.stdout)
        #expect(tamperJSON["verdict"] as? String == "FAIL")
        let findings = tamperJSON["findings"] as? [[String: Any]] ?? []
        #expect(findings.contains { ($0["rule_id"] as? String) == "PROV-001" })

        // 4. spike build from faber.ui.json across ALL 7 platforms
        let buildAllOut = tmp.appendingPathComponent("all-7-platforms", isDirectory: true)
        let buildAllRes = try runCLI([
            "spike", "build", initOut.appendingPathComponent("faber.ui.json").path,
            "--tokens", initOut.appendingPathComponent("tokens.json").path,
            "--targets", "all",
            "--out", buildAllOut.path,
            "--json",
        ])
        #expect(buildAllRes.exitCode == 0, "stderr: \(buildAllRes.stderr)")
        let buildAllJSON = try parseJSONObject(buildAllRes.stdout)
        #expect(buildAllJSON["emittedCount"] as? Int == 7)
        #expect(buildAllJSON["unsupportedCount"] as? Int == 0)

        let all7GateRes = try runCLI(["gate", buildAllOut.path, "--strict", "--json"])
        #expect(all7GateRes.exitCode == 0, "stdout: \(all7GateRes.stdout)\nstderr: \(all7GateRes.stderr)")

        // 5. utility.menu-bar enforces macOS-only (UNSUPPORTED on web)
        let menuBarOut = tmp.appendingPathComponent("menubar-spike", isDirectory: true)
        let menuBarRes = try runCLI([
            "spike", "init", "utility.menu-bar",
            "--targets", "macos,web",
            "--out", menuBarOut.path,
            "--json",
        ])
        #expect(menuBarRes.exitCode == 0, "stderr: \(menuBarRes.stderr)")
        let menuBarJSON = try parseJSONObject(menuBarRes.stdout)
        #expect(menuBarJSON["emittedCount"] as? Int == 1)
        #expect(menuBarJSON["unsupportedCount"] as? Int == 1)
        let targets = menuBarJSON["targets"] as? [[String: Any]] ?? []
        let webEntry = targets.first { ($0["platform"] as? String) == "web" }
        #expect(webEntry?["status"] as? String == "UNSUPPORTED")
    }

    // MARK: - faber audit

    @Test("audit emits structured --json receipt and returns honest SKIPPED for macos without --remote")
    func auditCommandWithoutRemote() throws {
        let tmp = try makeTempDirectory(prefix: "faber-cli-v2-audit")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let spikeDir = tmp.appendingPathComponent("spike", isDirectory: true)
        let initRes = try runCLI([
            "spike", "init", "list-detail",
            "--targets", "macos",
            "--out", spikeDir.path,
        ])
        #expect(initRes.exitCode == 0, "stderr: \(initRes.stderr)")

        let auditOut = tmp.appendingPathComponent("evidence", isDirectory: true)
        let auditRes = try runCLI([
            "audit", spikeDir.path,
            "--targets", "macos",
            "--out", auditOut.path,
            "--json",
        ])
        #expect(auditRes.exitCode == 0, "stderr: \(auditRes.stderr)")
        let auditJSON = try parseJSONObject(auditRes.stdout)
        #expect(auditJSON["overallVerdict"] as? String == "SKIPPED")
        let results = auditJSON["results"] as? [[String: Any]] ?? []
        #expect(results.count == 1)
        #expect(results.first?["target"] as? String == "macos")
        #expect(results.first?["verdict"] as? String == "SKIPPED")
        #expect(results.first?["reason"] as? String == "REMOTE_HOST_REQUIRED")
    }

    @Test("Wave 2 CLI parity: --version, MenuBarIcon + --appearance, spike posture/tokens/--strict, gate --baseline, and audit flags")
    func wave2BuildAppearanceSpikePostureGateBaselineAndAudit() throws {
        let tmp = try makeTempDirectory(prefix: "faber-cli-wave2")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default

        // 1. Unified --version
        let verRes = try runCLI(["--version"])
        #expect(verRes.exitCode == 0)
        #expect(verRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "faber 0.3.0")

        // 2. build --targets apple --appearance light,dark emits MenuBarIcon.imageset + AppIcon-{default-light,dark}.png
        let iconProjectDir = tmp.appendingPathComponent("MenuBarApp", isDirectory: true)
        let initIconRes = try runCLI(["init", iconProjectDir.path, "--name", "MenuBarApp", "--material", "glass"])
        #expect(initIconRes.exitCode == 0, "stderr: \(initIconRes.stderr)")

        let iconOutDir = tmp.appendingPathComponent("icon-out", isDirectory: true)
        let buildRes = try runCLI([
            "build", iconProjectDir.appendingPathComponent("faber.json").path,
            "--targets", "apple",
            "--appearance", "light,dark",
            "--out", iconOutDir.path,
            "--app-id", "com.lixiaolai.menubar",
            "--json",
        ])
        #expect(buildRes.exitCode == 0, "stderr: \(buildRes.stderr)")
        #expect(fm.fileExists(atPath: iconOutDir.appendingPathComponent("apple/MenuBarIcon.imageset/Contents.json").path))
        #expect(fm.fileExists(atPath: iconOutDir.appendingPathComponent("apple/AppIcon-default-light.png").path))
        #expect(fm.fileExists(atPath: iconOutDir.appendingPathComponent("apple/AppIcon-dark.png").path))

        // 3. spike init with custom --tokens and foldable posture policy flags (--cover/--unfolded/--tabletop/--dual-screen)
        let seedSpikeOut = tmp.appendingPathComponent("seed-spike", isDirectory: true)
        let seedRes = try runCLI([
            "spike", "init", "studio.three-pane",
            "--targets", "web",
            "--out", seedSpikeOut.path,
        ])
        #expect(seedRes.exitCode == 0, "stderr: \(seedRes.stderr)")
        let seedTokensData = try Data(contentsOf: seedSpikeOut.appendingPathComponent("tokens.json"))
        var tokensDict = try JSONSerialization.jsonObject(with: seedTokensData) as? [String: Any] ?? [:]
        tokensDict["brand"] = ["customWave2": ["$type": "color", "$value": "#336699"]]
        let tokensURL = tmp.appendingPathComponent("custom-tokens.json")
        try JSONSerialization.data(withJSONObject: tokensDict, options: [.prettyPrinted, .sortedKeys]).write(to: tokensURL)

        let foldableOut = tmp.appendingPathComponent("foldable-spike", isDirectory: true)
        let spikeInitRes = try runCLI([
            "spike", "init", "studio.three-pane",
            "--targets", "android,web",
            "--tokens", tokensURL.path,
            "--cover", "single-pane",
            "--unfolded", "three-pane",
            "--tabletop", "tabletop-controls-bottom",
            "--dual-screen", "hinge-avoidance-split",
            "--out", foldableOut.path,
            "--json",
        ])
        #expect(spikeInitRes.exitCode == 0, "stdout: \(spikeInitRes.stdout)\nstderr: \(spikeInitRes.stderr)")
        let emittedTokensText = try String(contentsOf: foldableOut.appendingPathComponent("tokens.json"), encoding: .utf8)
        #expect(emittedTokensText.contains("#336699"))
        let uiDocText = try String(contentsOf: foldableOut.appendingPathComponent("faber.ui.json"), encoding: .utf8)
        #expect(uiDocText.contains("single-pane"))
        #expect(uiDocText.contains("three-pane"))
        #expect(uiDocText.contains("tabletop-controls-bottom"))
        #expect(uiDocText.contains("hinge-avoidance-split"))

        // 4. spike build --strict returns exit 1 when a target is UNSUPPORTED (utility.menu-bar on web)
        let strictMenuBarDir = tmp.appendingPathComponent("menubar-spec", isDirectory: true)
        _ = try runCLI(["spike", "init", "utility.menu-bar", "--targets", "macos", "--out", strictMenuBarDir.path])
        let strictBuildRes = try runCLI([
            "spike", "build", strictMenuBarDir.appendingPathComponent("faber.ui.json").path,
            "--targets", "macos,web",
            "--out", tmp.appendingPathComponent("strict-out", isDirectory: true).path,
            "--strict",
            "--json",
        ])
        #expect(strictBuildRes.exitCode == 1)
        let strictBuildJSON = try parseJSONObject(strictBuildRes.stdout)
        #expect(strictBuildJSON["unsupportedCount"] as? Int == 1)

        // 5. gate --baseline suppresses recorded finding and fails on newly introduced violation
        let scarredDir = tmp.appendingPathComponent("scarred-swift", isDirectory: true)
        try fm.createDirectory(at: scarredDir, withIntermediateDirectories: true)
        try """
        import SwiftUI
        struct ScarView: View { var body: some View { Text("A").foregroundColor(Color(hex: "#123456")) } }
        """.write(to: scarredDir.appendingPathComponent("ScarView.swift"), atomically: true, encoding: .utf8)

        let firstGate = try runCLI(["gate", scarredDir.path, "--strict", "--json"])
        #expect(firstGate.exitCode == 1)
        let baselineURL = tmp.appendingPathComponent("baseline.json")
        try Data(firstGate.stdout.utf8).write(to: baselineURL)

        let baselinedGate = try runCLI([
            "gate", scarredDir.path, "--strict", "--baseline", baselineURL.path, "--json",
        ])
        #expect(baselinedGate.exitCode == 0, "stdout: \(baselinedGate.stdout)\nstderr: \(baselinedGate.stderr)")
        let baselinedJSON = try parseJSONObject(baselinedGate.stdout)
        #expect(baselinedJSON["verdict"] as? String == "PASS")

        // 6. audit accepts all Wave 2 device/transport flags cleanly
        let auditRes = try runCLI([
            "audit", foldableOut.path,
            "--targets", "macos",
            "--out", tmp.appendingPathComponent("audit-out", isDirectory: true).path,
            "--allow-local-headless",
            "--cells", "home-light",
            "--lima-instance", "faber-linux",
            "--app-cmd", "echo ok",
            "--serial", "emu-1",
            "--udid", "SIM-1",
            "--bundle-id", "im.mochie.app",
            "--url", "https://example.com",
            "--windows-transport", "ssh",
            "--json",
        ])
        #expect(auditRes.exitCode == 0, "stderr: \(auditRes.stderr)")
    }
}
#endif
