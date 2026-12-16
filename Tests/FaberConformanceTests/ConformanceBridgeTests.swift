import FaberConformance
import FaberSpecRegistry
import FaberTokens
import FaberUICompiler
import Foundation
import Testing

@Suite("FaberConformance Swift Bridge Tests")
struct ConformanceBridgeTests {

    private static var repoRootURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var conformanceDirURL: URL {
        repoRootURL.appendingPathComponent("conformance")
    }

    @Test("GateBridge executes conformance/gate.py --strict and decodes PASS receipt")
    func gateBridgeDecodesPassReceipt() throws {
        let doc = try FaberUIDocument.starter(archetype: .studioThreePane, targets: [.macos])
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let result = try SpikeCompilerRegistry.default.compile(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON,
            target: .macos
        )
        let spike = try #require(result.emittedSpike)

        let spikeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bridge-pass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: spikeDir) }
        try spike.write(to: spikeDir)

        let bridge = GateBridge(conformanceDirectory: Self.conformanceDirURL)
        let receipt = try bridge.run(targetURL: spikeDir, options: GateOptions(strict: true))

        #expect(receipt.verdict == .pass)
        #expect(receipt.passed)
        #expect(receipt.strict)
        #expect(receipt.filesScanned > 0)
        #expect(receipt.tiers["tier0"] == "PASS")
        #expect(receipt.tiers["tier1"] == "PASS")
        #expect(receipt.provenance.lockfileFound)
        #expect(receipt.provenance.uiIRFound)
        #expect(receipt.provenance.verifiedFiles["Generated/DS.swift"]?.match == true)
        #expect(receipt.findings.isEmpty)
    }

    @Test("GateBridge decodes FAIL receipt when Generated/DS.swift is tampered")
    func gateBridgeDecodesFailReceiptOnTamper() throws {
        let doc = try FaberUIDocument.starter(archetype: .listDetail, targets: [.ios])
        let tokens = try FaberStarterTokens.defaultResolvedTokens()
        let result = try SpikeCompilerRegistry.default.compile(
            document: doc,
            tokens: tokens,
            rawTokensJSON: FaberStarterTokens.defaultJSON,
            target: .ios
        )
        let spike = try #require(result.emittedSpike)

        let spikeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bridge-fail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: spikeDir) }
        try spike.write(to: spikeDir)

        let dsURL = spikeDir.appendingPathComponent("Generated/DS.swift")
        let original = try String(contentsOf: dsURL, encoding: .utf8)
        try (original + "\n// tampered\n").write(to: dsURL, atomically: true, encoding: .utf8)

        let bridge = GateBridge(conformanceDirectory: Self.conformanceDirURL)
        let receipt = try bridge.run(targetURL: spikeDir)

        #expect(receipt.verdict == .fail)
        #expect(!receipt.passed)
        #expect(receipt.tiers["tier0"] == "FAIL")
        #expect(receipt.findings.contains { $0.ruleID == "PROV-001" })
    }

    @Test("SpecHarvesterBridge executes conformance/harvest.py and decodes HarvestReport without mutating lockfiles")
    func specHarvesterBridgeDecodesReport() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-harvest-bridge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let swiftInterfaceURL = tempDir.appendingPathComponent("SwiftUI.swiftinterface")
        let fixtureContent = """
        @available(macOS 26.4, iOS 26.4, *)
        public struct NavigationSplitView {}

        @available(macOS, deprecated: 26.0)
        public struct LegacyNavigationView {}
        """
        try fixtureContent.write(to: swiftInterfaceURL, atomically: true, encoding: .utf8)

        let bridge = SpecHarvesterBridge(conformanceDirectory: Self.conformanceDirURL)
        let report = try bridge.run(
            options: HarvestOptions(
                stacksDirectory: Self.repoRootURL.appendingPathComponent("stacks"),
                swiftinterfaceURLs: [swiftInterfaceURL]
            )
        )

        #expect(report.schemaVersion == "1.0")
        #expect(report.mode == "PROPOSED_DIFF_ONLY")
        #expect(report.mutatedLockfiles.isEmpty)
        #expect(!report.pinsChecked.isEmpty)
        #expect(report.proposalCount == report.proposals.count)
        #expect(report.proposals.contains { $0.kind == "deprecation-notice" && $0.field == "deprecatedSymbols" })
    }

    @Test("AuditRunnerBridge executes conformance/runner.py and returns honest SKIPPED for macOS without --remote")
    func auditRunnerBridgeDecodesSkippedReceiptWithoutRemote() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-audit-bridge-\(UUID().uuidString)")
        let spikeDir = tempDir.appendingPathComponent("spike")
        let outDir = tempDir.appendingPathComponent("evidence")
        try FileManager.default.createDirectory(at: spikeDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bridge = AuditRunnerBridge(conformanceDirectory: Self.conformanceDirURL)
        let receipt = try bridge.run(
            spikeDirectory: spikeDir,
            options: AuditOptions(
                target: .macos,
                outputDirectory: outDir,
                remoteHost: nil
            )
        )

        #expect(receipt.verdict == .skipped)
        #expect(receipt.reason == "REMOTE_HOST_REQUIRED")
        #expect(receipt.target == "macos")
        #expect(receipt.lifecycle.count == 10)
        #expect(receipt.lifecycle.first?.phase == "LEASE")
        #expect(receipt.lifecycle.last?.phase == "RESET")
        #expect(!receipt.bundleDigestSHA256.isEmpty)
    }

    @Test("GateBridge enforces Windows WinUI 3 and Linux GTK4/Libadwaita pure-native scar rules")
    func gateBridgeEnforcesWindowsAndLinuxNativeScars() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-win-linux-scars-\(UUID().uuidString)")
        let winDir = tempDir.appendingPathComponent("windows-bad")
        let linuxDir = tempDir.appendingPathComponent("linux-bad")
        try FileManager.default.createDirectory(at: winDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linuxDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Bad Windows: missing MicaBackdrop, WebView2 as root window shell, hardcoded SolidColorBrush, C# Color.FromArgb + UseWPF
        try """
        <Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
            <WebView2 Source="http://localhost:3000" />
        </Window>
        """.write(to: winDir.appendingPathComponent("MainWindow.xaml"), atomically: true, encoding: .utf8)
        try """
        <ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation">
            <SolidColorBrush Color="#F8F9FA" />
        </ResourceDictionary>
        """.write(to: winDir.appendingPathComponent("BadTheme.xaml"), atomically: true, encoding: .utf8)
        try """
        <Project Sdk="Microsoft.NET.Sdk"><PropertyGroup><UseWPF>true</UseWPF></PropertyGroup></Project>
        """.write(to: winDir.appendingPathComponent("Bad.csproj"), atomically: true, encoding: .utf8)
        try """
        public class BadView {
            public void OnKeyDown() { var c = Color.FromArgb(255, 255, 255, 255); }
        }
        """.write(to: winDir.appendingPathComponent("BadView.cs"), atomically: true, encoding: .utf8)

        // Bad Linux: tauri in Cargo.toml, raw gtk4::ApplicationWindow, fake traffic lights, raw hex in GTK @define-color
        try """
        [package]
        name = "bad_linux"
        [dependencies]
        tauri = "2"
        """.write(to: linuxDir.appendingPathComponent("Cargo.toml"), atomically: true, encoding: .utf8)
        try """
        fn main() {
            let _win = gtk4::ApplicationWindow::new(&app);
            let _traffic_lights = "#FF5F56";
        }
        """.write(to: linuxDir.appendingPathComponent("main.rs"), atomically: true, encoding: .utf8)
        try """
        @define-color bad_bg #FFFFFF;
        """.write(to: linuxDir.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)

        let bridge = GateBridge(conformanceDirectory: Self.conformanceDirURL)

        let winReceipt = try bridge.run(targetURL: winDir, options: GateOptions(strict: true))
        #expect(winReceipt.verdict == .fail)
        let winRuleIDs = Set(winReceipt.findings.map(\.ruleID))
        #expect(winRuleIDs.contains("SDK-001"))
        #expect(winRuleIDs.contains("SDK-004"))
        #expect(winRuleIDs.contains("TOK-002"))
        #expect(winRuleIDs.contains("STA-001"))

        let linuxReceipt = try bridge.run(targetURL: linuxDir, options: GateOptions(strict: true))
        #expect(linuxReceipt.verdict == .fail)
        let linuxRuleIDs = Set(linuxReceipt.findings.map(\.ruleID))
        #expect(linuxRuleIDs.contains("SDK-001"))
        #expect(linuxRuleIDs.contains("SDK-004"))
        #expect(linuxRuleIDs.contains("TOK-002"))
    }

    @Test("GraderBridge grades captured PNGs via conformance/grader.py and ConformanceProcessRunner resolves out-of-repo directories")
    func graderBridgeAndOutOfRepoResolution() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-grader-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Copy conformance/ + stacks/ into isolated out-of-repo directory and confirm runner resolves scripts cleanly.
        let copiedRoot = tempDir.appendingPathComponent("portable", isDirectory: true)
        let copiedConformance = copiedRoot.appendingPathComponent("conformance", isDirectory: true)
        let copiedStacks = copiedRoot.appendingPathComponent("stacks", isDirectory: true)
        try FileManager.default.createDirectory(at: copiedRoot, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.conformanceDirURL, to: copiedConformance)
        try FileManager.default.copyItem(
            at: Self.conformanceDirURL.deletingLastPathComponent().appendingPathComponent("stacks"),
            to: copiedStacks
        )

        let runner = ConformanceProcessRunner(conformanceDirectory: copiedConformance)
        let resolvedGrader = try runner.resolveScript(named: "grader.py")
        #expect(resolvedGrader.standardizedFileURL.path == copiedConformance.appendingPathComponent("grader.py").standardizedFileURL.path)

        // 2. Write two 64x64 PNGs using Python/zlib or ImageIO: blank white (entropy 0 -> FAIL) and checkerboard (high entropy -> PASS).
        let blankPNG = tempDir.appendingPathComponent("blank.png")
        let richPNG = tempDir.appendingPathComponent("rich.png")
        let genScript = """
        import struct, zlib, sys
        from pathlib import Path

        def write_png(path, rows):
            h = len(rows)
            w = len(rows[0]) // 4
            raw = b''.join(b'\\x00' + r for r in rows)
            def chunk(tag, data):
                return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag + data) & 0xffffffff)
            ihdr = struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0)
            png = b'\\x89PNG\\r\\n\\x1a\\n' + chunk(b'IHDR', ihdr) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b'')
            Path(path).write_bytes(png)

        blank_row = b'\\xff\\xff\\xff\\xff' * 64
        write_png(sys.argv[1], [blank_row] * 64)

        rich_rows = []
        for y in range(64):
            row = bytearray()
            for x in range(64):
                row.extend([(x * 4) % 256, (y * 4) % 256, ((x + y) * 7) % 256, 255])
            rich_rows.append(bytes(row))
        write_png(sys.argv[2], rich_rows)
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", "-c", genScript, blankPNG.path, richPNG.path]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let bridge = GraderBridge(conformanceDirectory: copiedConformance)
        let blankReceipt = try bridge.gradeCapture(imageURL: blankPNG, platform: "web", cellId: "blank-cell")
        #expect(blankReceipt.failed == true)
        #expect(blankReceipt.verdict == "FAIL")

        let richReceipt = try bridge.gradeCapture(imageURL: richPNG, platform: "web", cellId: "rich-cell")
        #expect(richReceipt.passed == true)
        #expect(richReceipt.verdict == "PASS")
    }
}
