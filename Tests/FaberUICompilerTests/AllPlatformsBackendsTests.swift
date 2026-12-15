import FaberSpecRegistry
import FaberTokens
import Foundation
import Testing
@testable import FaberUICompiler

@Suite("All 7 Platforms Backends & Zero-Violation Gate Tests")
struct AllPlatformsBackendsTests {

    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private struct RawGateReceipt: Decodable {
        let verdict: String
        let strict: Bool
        let files_scanned: Int
        let tiers: [String: String]
        let findings: [RawGateFinding]
    }

    private struct RawGateFinding: Decodable {
        let rule_id: String
        let tier: String
        let severity: String
        let message: String
        let path: String
        let line: Int
    }

    private func runGateStrict(on spikeDirectory: URL) throws -> (exitCode: Int32, receipt: RawGateReceipt, rawOutput: String) {
        let gateScript = Self.repoRootURL.appendingPathComponent("conformance/gate.py").path
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", gateScript, spikeDirectory.path, "--strict", "--json"]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        try proc.run()
        proc.waitUntilExit()

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let outStr = String(data: outData, encoding: .utf8) ?? ""
        let errStr = String(data: errData, encoding: .utf8) ?? ""

        let receipt = try JSONDecoder().decode(RawGateReceipt.self, from: outData)
        return (proc.terminationStatus, receipt, outStr + (errStr.isEmpty ? "" : "\nSTDERR:\n\(errStr)"))
    }

    @Test("Default SpikeCompilerRegistry registers all 7 target platforms")
    func registryContainsAllSevenPlatforms() {
        let registry = SpikeCompilerRegistry.default
        let expected = Set(PlatformID.allCases)
        let actual = Set(registry.registeredPlatforms)
        #expect(actual == expected)
        #expect(actual.count == 7)
    }

    @Test("utility.menu-bar returns explicit UNSUPPORTED on all 6 non-macOS targets")
    func menuBarUnsupportedOnAllSixNonMacOSTargets() throws {
        let doc = try FaberUIDocument.starter(archetype: .utilityMenuBar, targets: [.macos])
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let registry = SpikeCompilerRegistry.default

        let nonMacPlatforms = PlatformID.allCases.filter { $0 != .macos }
        #expect(nonMacPlatforms.count == 6)

        for target in nonMacPlatforms {
            let result = try registry.compile(
                document: doc,
                tokens: tokens,
                rawTokensJSON: FaberStarterTokens.defaultJSON,
                target: target
            )
            guard case .unsupported(let platform, let archetype, let reason) = result else {
                Issue.record("Expected .unsupported for utility.menu-bar on \(target.rawValue)")
                continue
            }
            #expect(platform == target)
            #expect(archetype == .utilityMenuBar)
            #expect(reason.contains("UNSUPPORTED"))

            // Direct backend emit() must also return explicit UNSUPPORTED
            let backend = try #require(registry.emitter(for: target))
            let directResult = try backend.emit(
                document: doc,
                tokens: tokens,
                rawTokensJSON: FaberStarterTokens.defaultJSON
            )
            #expect(directResult.isUnsupported)
        }

        // macOS emits cleanly
        let macResult = try registry.compile(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON,
            target: .macos
        )
        #expect(macResult.emittedSpike != nil)
    }

    @Test("One unchanged faber.ui.json + tokens.json emits all 7 platform spikes and passes gate.py --strict with 0 violations")
    func singleUnchangedIRPassesGateAcrossAllSevenPlatforms() throws {
        let allPlatforms = PlatformID.allCases
        let sharedDoc = try FaberUIDocument.starter(
            archetype: .studioThreePane,
            targets: allPlatforms
        )
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let rawTokens = FaberStarterTokens.defaultJSON
        let registry = SpikeCompilerRegistry.default

        let results = try registry.compileAll(
            document: sharedDoc,
            tokens: tokens,
            rawTokensJSON: rawTokens
        )
        #expect(results.count == 7)

        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-all7-gate-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBase) }

        for platform in allPlatforms {
            let spike = try #require(results[platform]?.emittedSpike, "Missing emitted spike for \(platform.rawValue)")

            // Verify canonical Generated/DS.* path matches platform ecosystem
            let expectedDSPath = "Generated/\(platform.primaryTokenEcosystem.fileName)"
            #expect(spike.file(at: expectedDSPath) != nil, "Missing \(expectedDSPath) for \(platform.rawValue)")
            #expect(spike.file(at: "tokens.json") != nil)
            #expect(spike.file(at: "faber.ui.json") != nil)
            #expect(spike.file(at: "faber.lock.json") != nil)
            #expect(spike.file(at: "verify.sh") != nil)

            let outDir = tempBase.appendingPathComponent(platform.rawValue)
            try spike.write(to: outDir)

            let (exitCode, receipt, raw) = try runGateStrict(on: outDir)
            #expect(exitCode == 0, "gate.py --strict failed for \(platform.rawValue):\n\(raw)")
            #expect(receipt.verdict == "PASS", "Expected PASS for \(platform.rawValue), findings: \(receipt.findings)")
            #expect(receipt.tiers["tier0"] == "PASS")
            #expect(receipt.tiers["tier1"] == "PASS")
            #expect(receipt.findings.isEmpty, "Unexpected findings for \(platform.rawValue): \(receipt.findings)")
            #expect(receipt.files_scanned > 0, "Expected gate.py to scan emitted source files for \(platform.rawValue)")
        }
    }

    @Test("All 3 cross-platform archetypes pass gate.py --strict across all 5 newly added native backends")
    func allCrossPlatformArchetypesPassGateOnFiveNewBackends() throws {
        let newBackends: [PlatformID] = [.ios, .android, .linux, .windows, .harmonyos]
        let archetypes: [UIArchetype] = [.studioThreePane, .listDetail, .settingsGrouped]
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let rawTokens = FaberStarterTokens.defaultJSON
        let registry = SpikeCompilerRegistry.default

        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-5backends-matrix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempBase) }

        for archetype in archetypes {
            let doc = try FaberUIDocument.starter(archetype: archetype, targets: newBackends)
            for platform in newBackends {
                let result = try registry.compile(
                    document: doc,
                    tokens: tokens,
                    rawTokensJSON: rawTokens,
                    target: platform
                )
                let spike = try #require(result.emittedSpike)
                let outDir = tempBase
                    .appendingPathComponent(archetype.rawValue)
                    .appendingPathComponent(platform.rawValue)
                try spike.write(to: outDir)

                let (exitCode, receipt, raw) = try runGateStrict(on: outDir)
                #expect(exitCode == 0, "gate.py failed for \(platform.rawValue)/\(archetype.rawValue):\n\(raw)")
                #expect(receipt.verdict == "PASS", "Expected PASS for \(platform.rawValue)/\(archetype.rawValue), findings: \(receipt.findings)")
                #expect(receipt.findings.isEmpty)
            }
        }
    }

    @Test("Emitted spikes contain required platform-native adaptive & accessibility constructs")
    func verifyPlatformNativeConstructs() throws {
        let doc = try FaberUIDocument.starter(archetype: .studioThreePane, targets: PlatformID.allCases)
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let results = try SpikeCompilerRegistry.default.compileAll(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON
        )

        // iOS: horizontalSizeClass + FoldablePosture + DS.swift
        let iosView = try #require(results[.ios]?.emittedSpike?.file(at: "App/SpikeRootView.swift")?.content)
        #expect(iosView.contains("horizontalSizeClass"))
        #expect(iosView.contains("FoldablePosture"))
        #expect(iosView.contains("DS.DimensionToken."))

        // Android: FoldingFeature + imePadding() + DSTokens.kt
        let androidActivity = try #require(results[.android]?.emittedSpike?.file(at: "App/SpikeActivity.kt")?.content)
        let androidScreen = try #require(results[.android]?.emittedSpike?.file(at: "App/SpikeScreen.kt")?.content)
        #expect(androidActivity.contains("FoldingFeature"))
        #expect(androidScreen.contains("imePadding()"))
        #expect(androidScreen.contains("DSTokens.Dimensions."))

        // Linux: gtk4 + libadwaita + ds_tokens.rs + gtk-tokens.css
        let linuxSpike = try #require(results[.linux]?.emittedSpike)
        let linuxWindow = try #require(linuxSpike.file(at: "App/window.rs")?.content)
        let linuxGTKCSS = try #require(linuxSpike.file(at: "Generated/gtk-tokens.css")?.content)
        #expect(linuxWindow.contains("adw::NavigationSplitView"))
        #expect(linuxWindow.contains("ds_tokens::dimensions::"))
        #expect(linuxWindow.contains("gtk4::CssProvider::new()"))
        #expect(linuxWindow.contains("Generated/gtk-tokens.css"))
        #expect(linuxGTKCSS.contains("@define-color "))
        #expect(linuxSpike.lockfile.generated["Generated/gtk-tokens.css"] != nil)

        // Windows: WinUI 3 WASDK 1.8 TitleBar + MicaBackdrop + ThemeDictionaries + AutomationProperties.Name
        let winSpike = try #require(results[.windows]?.emittedSpike)
        let winCsproj = try #require(winSpike.file(at: "Spike.csproj")?.content)
        let winXAML = try #require(winSpike.file(at: "App/MainWindow.xaml")?.content)
        let winCS = try #require(winSpike.file(at: "App/MainWindow.xaml.cs")?.content)
        let winDS = try #require(winSpike.file(at: "Generated/DSResources.xaml")?.content)
        #expect(winCsproj.contains("Microsoft.WindowsAppSDK\" Version=\"1.8."))
        #expect(winXAML.contains("MicaBackdrop"))
        #expect(winXAML.contains("<TitleBar"))
        #expect(winXAML.contains("AutomationProperties.Name"))
        #expect(winXAML.contains("{StaticResource DS"))
        #expect(winCS.contains("SetTitleBar(this.AppTitleBar)"))
        #expect(winDS.contains("<ResourceDictionary.ThemeDictionaries>"))

        // HarmonyOS: ArkUI $r('sys.*) + DSTokens.ets
        let ohosIndex = try #require(results[.harmonyos]?.emittedSpike?.file(at: "App/Index.ets")?.content)
        #expect(ohosIndex.contains("$r('sys."))
        #expect(ohosIndex.contains("DSTokens.DSDimensions."))
    }

    @Test("Determinism: consecutive exports across all 7 platforms are byte-identical")
    func determinismAcrossAllSevenPlatforms() throws {
        let doc = try FaberUIDocument.starter(archetype: .studioThreePane, targets: PlatformID.allCases)
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let registry = SpikeCompilerRegistry.default

        let first = try registry.compileAll(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON
        )
        let second = try registry.compileAll(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON
        )

        #expect(first == second)
    }
}
