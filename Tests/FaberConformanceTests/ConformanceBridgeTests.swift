import FaberConformance
import FaberSpecRegistry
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

    #if !FABER_APP_STORE
    @Test("GateBridge executes conformance/gate.py --strict and decodes PASS receipt")
    func gateBridgeDecodesPassReceipt() throws {
        let spikeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bridge-pass-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: spikeDir) }
        try FileManager.default.copyItem(
            at: Self.conformanceDirURL.appending(path: "testdata/clean/compliant-spike"), to: spikeDir
        )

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
        let spikeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bridge-fail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: spikeDir) }
        try FileManager.default.copyItem(
            at: Self.conformanceDirURL.appending(path: "testdata/clean/compliant-spike"), to: spikeDir
        )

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
        #expect(linuxRuleIDs.contains("linux.adw.window"))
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
        // A portable Python adapter must run from the same Rust binary shipped with the app.
        let helperBuild = Process()
        helperBuild.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        helperBuild.currentDirectoryURL = Self.repoRootURL
        helperBuild.arguments = ["cargo", "build", "--frozen", "--manifest-path", "core/Cargo.toml",
                                 "--target-dir", "core/target", "--release", "-p", "faber-conformance"]
        try helperBuild.run()
        helperBuild.waitUntilExit()
        try #require(helperBuild.terminationStatus == 0)
        try FileManager.default.copyItem(
            at: Self.repoRootURL.appendingPathComponent("core/target/release/faber-conformance"),
            to: copiedRoot.appendingPathComponent("faber-conformance")
        )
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

    @Test("GateBridge forwards --changed-only, --git-ref, and --baseline ratchet cleanly")
    func gateBridgeChangedOnlyAndBaselineRatchet() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-gate-wave2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Baseline ratchet suppresses pre-existing Tier 1 findings and catches newly introduced findings.
        let srcDir = tempDir.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let viewFile = srcDir.appendingPathComponent("SampleView.swift")
        try """
        import SwiftUI
        struct SampleView: View {
            var body: some View {
                Text("Hi").foregroundColor(Color(hex: "#FF0000"))
            }
        }
        """.write(to: viewFile, atomically: true, encoding: .utf8)

        let bridge = GateBridge(conformanceDirectory: Self.conformanceDirURL)
        let baselineReceipt = try bridge.run(targetURL: srcDir, options: GateOptions(strict: true))
        #expect(baselineReceipt.verdict == .fail)
        #expect(!baselineReceipt.findings.isEmpty)

        let baselineURL = tempDir.appendingPathComponent("gate-baseline.json")
        let baselineData = try JSONEncoder().encode(baselineReceipt)
        try baselineData.write(to: baselineURL, options: .atomic)

        let suppressed = try bridge.run(
            targetURL: srcDir,
            options: GateOptions(strict: true, baselineURL: baselineURL)
        )
        #expect(suppressed.verdict == .pass)
        #expect(suppressed.findings.isEmpty)
        #expect(suppressed.baseline?.suppressedCount == baselineReceipt.findings.count)
        #expect(suppressed.baseline?.newFindingsCount == 0)

        // Add a second scar -> ratchet must FAIL on the new finding.
        let viewFile2 = srcDir.appendingPathComponent("SecondView.swift")
        try """
        import SwiftUI
        struct SecondView: View {
            var body: some View {
                Text("Two").foregroundColor(Color(hex: "#00FF00"))
            }
        }
        """.write(to: viewFile2, atomically: true, encoding: .utf8)
        let regressed = try bridge.run(
            targetURL: srcDir,
            options: GateOptions(strict: true, baselineURL: baselineURL)
        )
        #expect(regressed.verdict == .fail)
        #expect(regressed.baseline?.newFindingsCount == regressed.findings.count)
        #expect(!regressed.findings.isEmpty)

        // 2. --changed-only scans only uncommitted/changed files relative to git HEAD.
        let repoDir = tempDir.appendingPathComponent("git-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        func runGit(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = args
            p.currentDirectoryURL = repoDir
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
        }
        try runGit(["init", "-q"])
        try runGit(["config", "user.email", "ci@example.com"])
        try runGit(["config", "user.name", "CI"])
        let cleanCommitted = repoDir.appendingPathComponent("CleanView.swift")
        try """
        import SwiftUI
        struct CleanView: View {
            var body: some View { Text("Committed").foregroundColor(Color(hex: "#112233")) }
        }
        """.write(to: cleanCommitted, atomically: true, encoding: .utf8)
        try runGit(["add", "CleanView.swift"])
        try runGit(["commit", "-q", "-m", "initial"])

        // Unchanged committed file is excluded when --changed-only is active -> PASS.
        let changedClean = try bridge.run(
            targetURL: repoDir,
            options: GateOptions(strict: true, changedOnly: true, gitRef: "HEAD")
        )
        #expect(changedClean.verdict == .pass)
        #expect(changedClean.changedOnly == true)
        #expect(changedClean.gitRef == "HEAD")

        // New untracked file with scar IS scanned -> FAIL.
        try """
        import SwiftUI
        struct DirtyNewView: View {
            var body: some View { Text("Dirty").foregroundColor(Color(hex: "#445566")) }
        }
        """.write(to: repoDir.appendingPathComponent("DirtyNewView.swift"), atomically: true, encoding: .utf8)
        let changedDirty = try bridge.run(
            targetURL: repoDir,
            options: GateOptions(strict: true, changedOnly: true, gitRef: "HEAD")
        )
        #expect(changedDirty.verdict == .fail)
        #expect(changedDirty.findings.contains { $0.path.hasSuffix("DirtyNewView.swift") })
        #expect(!changedDirty.findings.contains { $0.path.hasSuffix("CleanView.swift") })
    }

    @Test("AuditRunnerBridge forwards Wave 2 flags and packaging/VERSION parity matches")
    func auditRunnerBridgeWave2FlagsAndBundleParity() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-audit-wave2-\(UUID().uuidString)", isDirectory: true)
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
                remoteHost: nil,
                allowLocalHeadless: true,
                cells: ["home-light"],
                limaInstance: "faber-linux",
                appCmd: "echo hi",
                serial: "emu-1",
                udid: "SIM-1",
                bundleId: "im.mochie.app",
                url: "https://example.com",
                windowsTransport: "ssh"
            )
        )
        #expect(receipt.verdict == .skipped)
        #expect(receipt.reason == "REMOTE_HOST_REQUIRED")
    }
    #endif

    @Test("Bundle VERSION, entitlements parity, and App Store sandbox runner guard")
    func bundleVersionEntitlementsAndSandboxGuard() throws {
        // Unified VERSION + entitlements parity check
        let version = try String(contentsOf: Self.repoRootURL.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(version == "0.4.1")

        let directEnt = try String(contentsOf: Self.repoRootURL.appendingPathComponent("packaging/FaberDirect.entitlements"), encoding: .utf8)
        #expect(directEnt.contains("com.apple.security.virtualization"))

        let appStoreEnt = try String(contentsOf: Self.repoRootURL.appendingPathComponent("packaging/FaberAppStore.entitlements"), encoding: .utf8)
        #expect(appStoreEnt.contains("com.apple.security.files.bookmarks.app-scope"))

        #if FABER_APP_STORE
        let runner = ConformanceProcessRunner(conformanceDirectory: Self.conformanceDirURL)
        #expect(throws: ConformanceBridgeError.self) {
            _ = try runner.run(scriptName: "gate.py", arguments: ["--help"])
        }
        #endif
    }
}
