import CryptoKit
import Foundation
@testable import FaberRuntime
import Testing

@Suite("Qualified desktop drivers and target provisioning")
struct QualifiedDesktopAndProvisionTests {
    private final class RecordingExecutor: RuntimeCommandExecutor, @unchecked Sendable {
        var commands: [RuntimeCommandSpec] = []
        var handler: (RuntimeCommandSpec) -> RuntimeCommandOutput = { _ in
            RuntimeCommandOutput(exitCode: 0)
        }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            commands.append(spec)
            return handler(spec)
        }
    }

    private func packageRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeProvisioner(
        executor: RecordingExecutor = RecordingExecutor(),
        vmRoot: URL,
        downloads: URL,
        runners: URL,
        available: Int64 = .max
    ) -> TargetProvisioner {
        var provisioner = TargetProvisioner(
            executor: executor,
            vmRoot: vmRoot,
            sourceRoot: packageRoot(),
            downloadsDirectory: downloads,
            runnersConfigURL: runners,
            availableBytes: { available },
            clock: { "2026-12-17T00:00:00Z" },
            playwrightCacheDirectories: [vmRoot.appendingPathComponent("empty-ms-playwright")]
        )
        provisioner.resolveOfficialISO = { throw LiveRuntimeError.ioFailed("offline") }
        provisioner.loadESDCatalog = { throw LiveRuntimeError.ioFailed("offline") }
        return provisioner
    }

    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("faber-provision-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Desktop qualifications name Tart, Lima, and QEMU owners and refuse the host desktop")
    func qualifiedDrivers() throws {
        let all = try QualifiedDesktopDrivers.qualifyAll()
        #expect(all.map(\.platform) == ["macos", "linux", "windows"])
        #expect(all.allSatisfy { $0.qualified && $0.refusesHostDesktop && $0.captureKind == "continuousVideo" && $0.gaps.isEmpty })
        let mac = try #require(all.first { $0.platform == "macos" })
        #expect(mac.vmOwner == "tart")
        #expect(mac.captureBackend == "ScreenCaptureKit")
        #expect(mac.semanticTree == "AXUIElement")
        #expect(mac.captureCommand.contains("tart exec"))
        #expect(mac.captureCommand.contains("screencapturekit"))
        #expect(!mac.captureCommand.contains("screencapture "))
        let linux = try #require(all.first { $0.platform == "linux" })
        #expect(linux.vmOwner == "lima")
        #expect(linux.semanticTree == "AT-SPI2")
        #expect(linux.captureCommand.contains("grim"))
        #expect(linux.captureCommand.contains("faber-sway"))
        #expect(linux.semanticCommand.contains("Atspi"))
        let windows = try #require(all.first { $0.platform == "windows" })
        #expect(windows.vmOwner == "qemu-hvf")
        #expect(windows.captureBackend == "WGC")
        #expect(windows.semanticTree == "UIAutomation")
        #expect(windows.captureCommand.contains("--backend"))
        #expect(windows.captureCommand.contains("wgc"))
        #expect(windows.semanticCommand.contains("ax-tree"))
        #expect(windows.shutdown.contains("kill(pid, 0)"))
        #expect(QualifiedDesktopDrivers.sigtermBudgetSeconds == 5.0)
        #expect(QualifiedDesktopDrivers.sigkillBudgetSeconds == 1.0)
    }

    @Test("ESD catalog accepts only official Microsoft hosts")
    func esdHostAllowlist() {
        let good = """
        <File><Architecture>ARM64</Architecture><FileName>Win11_ARM64.esd</FileName>
        <Uri>https://dl.delivery.mp.microsoft.com/filestreamingservice/files/aa/Win11_ARM64.esd</Uri></File>
        """
        let selected = MicrosoftESDCatalog.selectARM64(xml: good)
        #expect(selected.accepted)
        #expect(selected.links.first?.host == "dl.delivery.mp.microsoft.com")

        let prss = """
        <File><Architecture>ARM64</Architecture><FileName>Win11.iso</FileName>
        <Uri>https://software.download.prss.microsoft.com/dbazure/Win11_ARM64.iso</Uri></File>
        """
        #expect(MicrosoftESDCatalog.selectARM64(xml: prss).accepted)

        let evil = """
        <File><Architecture>ARM64</Architecture><FileName>Win11_ARM64.esd</FileName>
        <Uri>https://mirror.example.com/Win11_ARM64.esd</Uri></File>
        <File><Architecture>ARM64</Architecture>
        <Uri>https://dl.delivery.mp.microsoft.com/ok.esd</Uri></File>
        """
        let rejected = MicrosoftESDCatalog.selectARM64(xml: evil)
        #expect(rejected.rejectedHost == "mirror.example.com")
        #expect(rejected.links.isEmpty)
    }

    @Test("Headroom saturates for oversized inventories and ignores negative clone counts")
    func headroomBoundaries() {
        #expect(TargetProvisioner.requiredHeadroomBytes(platform: "windows", activeHeavyClones: .max) == Int64.max)
        #expect(TargetProvisioner.requiredHeadroomBytes(platform: "linux", activeHeavyClones: -1) ==
                TargetProvisioner.requiredHeadroomBytes(platform: "linux", activeHeavyClones: 0))
    }

    @Test("Named Linux guests reject templates that only install Sway", arguments: ["gnome", "kde"])
    func requiresDesktopShell(_ desktop: String) throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = RecordingExecutor()
        var provisioner = makeProvisioner(executor: executor, vmRoot: root.appending(path: "vms"),
            downloads: root.appending(path: "Downloads"), runners: root.appending(path: "runners.json"))
        let asset = "stacks/linux/faber-linux-desktop.yaml"
        let yaml = try String(contentsOf: packageRoot().appending(path: asset), encoding: .utf8)
        let altered = root.appending(path: asset)
        try FileManager.default.createDirectory(at: altered.deletingLastPathComponent(), withIntermediateDirectories: true)
        let command = desktop == "gnome" ? "/usr/bin/gnome-shell" : "/usr/bin/kwin_wayland"
        try yaml.replacingOccurrences(of: command, with: "/usr/bin/sway").write(to: altered, atomically: true, encoding: .utf8)
        provisioner.sourceRoot = root
        let plan = provisioner.provision(platform: "linux", name: "faber-linux-" + desktop)
        #expect(plan.exitCode == 3)
        #expect(executor.commands.isEmpty)
    }

    @Test("Web, Linux, and macOS plans stay pinned and do not launch tools during dry-run")
    func desktopAndWebPlans() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = RecordingExecutor()
        let provisioner = makeProvisioner(
            executor: executor,
            vmRoot: root.appendingPathComponent("vms"),
            downloads: root.appendingPathComponent("Downloads"),
            runners: root.appendingPathComponent("runners.json")
        )
        let web = provisioner.provision(platform: "web")
        #expect(web.exitCode == 0 && web.status == "planned" && web.source == "pins")
        #expect(web.steps.contains { $0.command?.contains("playwright@1.50") == true && $0.command?.contains("chromium") == true && $0.command?.contains("webkit") == true })

        let linux = provisioner.provision(platform: "linux", name: "faber-linux")
        #expect(linux.exitCode == 0 && linux.source == "lima-simplestreams")
        #expect(linux.steps.contains { $0.detail.contains("sway") && $0.detail.contains("fonts-noto-cjk") })
        #expect(linux.steps.contains { $0.command?.contains("limactl create") == true && $0.command?.contains("faber-linux.yaml") == true })

        let mac = provisioner.provision(platform: "macos")
        #expect(mac.exitCode == 0 && mac.source == "tart-oci")
        #expect(mac.steps.contains { $0.command?.contains("tart clone \(QualifiedDesktopDrivers.pinnedMacOSImage)") == true })
        #expect(mac.steps.contains { $0.id == "guest-compile" && $0.detail.contains("ScreenCaptureKit") && $0.state == "deferred" })
        #expect(executor.commands.isEmpty)

        let mobile = provisioner.provision(platform: "harmony")
        #expect(mobile.exitCode == 0 && mobile.status == "planned")
        #expect(mobile.steps.contains { $0.id == "cli-proof" })
        #expect(executor.commands.isEmpty)
        let usage = provisioner.provision(platform: "beos")
        #expect(usage.exitCode == 2)
    }

    @Test("Provisioning macOS returns actionable 'Tart is not installed' remediation when tart is missing")
    func missingTartRemediation() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceRoot = root.appendingPathComponent("src")
        let guestDir = sourceRoot.appendingPathComponent("tools/faber-macos-guest")
        try FileManager.default.createDirectory(at: guestDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sourceRoot.appendingPathComponent("stacks/web"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: sourceRoot.appendingPathComponent("stacks/web/pins.lock.json"))
        try Data("// swift".utf8).write(to: guestDir.appendingPathComponent("faber-macos-guest.swift"))
        try Data("// header".utf8).write(to: guestDir.appendingPathComponent("GuestPolicy.h"))
        try Data("obj".utf8).write(to: guestDir.appendingPathComponent("GuestPolicy.o"))

        let executor = RecordingExecutor()
        executor.handler = { spec in
            if spec.executable == "which", spec.arguments == ["tart"] {
                return RuntimeCommandOutput(exitCode: 1, stdout: Data(), stderr: Data())
            }
            Issue.record("Unexpected command when tart is missing: \(spec.displayString)")
            return RuntimeCommandOutput(exitCode: 1)
        }
        var provisioner = makeProvisioner(
            executor: executor,
            vmRoot: root.appendingPathComponent("vms"),
            downloads: root.appendingPathComponent("Downloads"),
            runners: root.appendingPathComponent("runners.json")
        )
        provisioner.sourceRoot = sourceRoot
        let receipt = provisioner.provision(platform: "macos", execute: true)
        #expect(receipt.status == "infra")
        #expect(receipt.exitCode == 3)
        #expect(receipt.remediation?.contains("Tart is not installed") == true)
        #expect(receipt.remediation?.contains("brew install cirruslabs/cli/tart") == true)
    }

    @Test("The disk gate refuses provisioning below 16 GiB plus the heavy clone reservation")
    func diskGate() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let provisioner = makeProvisioner(
            vmRoot: root,
            downloads: root,
            runners: root.appendingPathComponent("missing.json"),
            available: 1
        )
        let receipt = provisioner.provision(platform: "windows")
        #expect(receipt.exitCode == 3 && receipt.source == "disk-gate")
        let required = TargetProvisioner.requiredHeadroomBytes(platform: "windows", activeHeavyClones: 0)
        #expect(required == TargetProvisioner.baselineHeadroomBytes + TargetProvisioner.heavyCloneBytes)
        #expect(receipt.remediation?.contains("\(required)") == true)
    }

    @Test("Windows waterfall prefers a verified local golden image over Downloads and rejects a bad digest")
    func windowsGoldenWaterfall() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let windows = root.appendingPathComponent("vms/windows", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: windows, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let golden = windows.appendingPathComponent(QualifiedDesktopDrivers.goldenImageName)
        let payload = Data("golden-arm64".utf8)
        try payload.write(to: golden)
        try (TargetProvisioner.sha256File(golden) + "\n").write(to: URL(fileURLWithPath: golden.path + ".sha256"), atomically: true, encoding: .utf8)
        try Data("iso".utf8).write(to: downloads.appendingPathComponent("Win11_ARM64.iso"))

        let provisioner = makeProvisioner(vmRoot: root.appendingPathComponent("vms"), downloads: downloads, runners: root.appendingPathComponent("none.json"))
        let planned = provisioner.provision(platform: "windows", name: "faber-windows")
        #expect(planned.exitCode == 0 && planned.source == "local-golden" && planned.status == "planned")
        #expect(planned.sha256 == SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined())
        #expect(planned.steps.contains { $0.id == "unpack-golden" && $0.command?.contains("zstd") == true })
        #expect(!planned.steps.contains { $0.command?.contains("hdiutil") == true })

        try "0000000000000000000000000000000000000000000000000000000000000000\n".write(
            to: URL(fileURLWithPath: golden.path + ".sha256"), atomically: true, encoding: .utf8
        )
        try FileManager.default.createDirectory(at: root.appendingPathComponent("vms/windows/virtio-win-arm64"), withIntermediateDirectories: true)
        try Data("driver".utf8).write(to: root.appendingPathComponent("vms/windows/virtio-win-arm64/viostor.inf"))
        let fallback = provisioner.provision(platform: "windows")
        #expect(fallback.source == "downloads")
        #expect(fallback.rejections.contains { $0.contains("SHA-256 mismatch") })
        #expect(fallback.steps.contains { $0.id == "autounattend" })
        #expect(fallback.steps.contains { $0.command?.contains("hdiutil") == true && $0.command?.contains("FABER_UNATTEND") == true })
        #expect(fallback.steps.contains { $0.id == "golden-seal" && $0.state == "deferred" })
    }

    @Test("Official ESD links must stay on the Microsoft allowlist and download with curl -C -")
    func officialESDDownload() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let virtio = root.appendingPathComponent("vms/windows/virtio-win-arm64", isDirectory: true)
        try FileManager.default.createDirectory(at: virtio, withIntermediateDirectories: true)
        try Data("driver".utf8).write(to: virtio.appendingPathComponent("viostor.inf"))
        let executor = RecordingExecutor()
        executor.handler = { spec in
            if spec.executable == "/usr/bin/hdiutil", let index = spec.arguments.firstIndex(of: "-o") {
                FileManager.default.createFile(atPath: spec.arguments[index + 1], contents: Data("media".utf8))
            }
            if spec.executable == "/usr/bin/curl", let index = spec.arguments.firstIndex(of: "-o"), index + 1 < spec.arguments.count {
                let dest = URL(fileURLWithPath: spec.arguments[index + 1])
                try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: dest.path, contents: Data("esd".utf8))
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        var provisioner = makeProvisioner(
            executor: executor,
            vmRoot: root.appendingPathComponent("vms"),
            downloads: root.appendingPathComponent("Downloads"),
            runners: root.appendingPathComponent("none.json")
        )
        let evil = """
        <File><Architecture>ARM64</Architecture><FileName>Win11_ARM64.esd</FileName>
        <Uri>https://mirror.example.com/Win11_ARM64.esd</Uri></File>
        """
        provisioner.loadESDCatalog = { evil }
        let rejected = provisioner.provision(platform: "windows", execute: true)
        #expect(rejected.exitCode == 3)
        #expect(rejected.rejections.contains { $0.contains("mirror.example.com") })
        #expect(executor.commands.isEmpty)

        let good = """
        <File><Architecture>ARM64</Architecture><FileName>Win11_ARM64.esd</FileName>
        <Uri>https://dl.delivery.mp.microsoft.com/filestreamingservice/files/aa/Win11_ARM64.esd</Uri></File>
        """
        provisioner.loadESDCatalog = { good }
        let accepted = provisioner.provision(platform: "windows", execute: true)
        #expect(!accepted.ok && accepted.exitCode == 3 && accepted.source == "microsoft-esd" && accepted.status == "staged")
        let curl = try #require(executor.commands.first { $0.executable == "/usr/bin/curl" })
        #expect(curl.arguments.contains("-C"))
        #expect(curl.arguments.contains("-"))
        #expect(curl.arguments.contains("https://dl.delivery.mp.microsoft.com/filestreamingservice/files/aa/Win11_ARM64.esd"))
        let staged = root.appendingPathComponent("vms/windows/faber-windows/unattend/Autounattend.xml")
        #expect(FileManager.default.fileExists(atPath: staged.path))
        let unattend = try String(contentsOf: staged, encoding: .utf8)
        #expect(unattend.contains("BypassTPMCheck"))
        #expect(unattend.contains(">faber<"))
        let agent = root.appendingPathComponent("vms/windows/faber-windows/unattend/faber-win-agent/faber-win-agent.ps1")
        #expect(try Data(contentsOf: agent) == Data(contentsOf: packageRoot().appendingPathComponent("tools/faber-win-agent-ps/faber-win-agent.ps1")))
        #expect(accepted.artifact?.hasSuffix("faber-unattend.iso") == true)
        let medium = try #require(accepted.artifact)
        #expect(try accepted.sha256 == TargetProvisioner.sha256File(URL(fileURLWithPath: medium)))
        #expect(accepted.remediation?.contains("OpenSSH") == true)
    }

    @Test("LAN golden cache is selected only for the requested host")
    func lanGoldenCache() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let image = cache.appendingPathComponent(QualifiedDesktopDrivers.goldenImageName)
        try Data("lan-golden".utf8).write(to: image)
        let digest = try TargetProvisioner.sha256File(image)
        let runners = root.appendingPathComponent("runners.json")
        let document: [String: Any] = [
            "schemaVersion": "1.0",
            "runners": [
                "windows": [
                    "transport": "vm",
                    "host": "mac-mini-002",
                    "goldenCache": image.path,
                    "goldenSHA256": digest,
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: document).write(to: runners)
        let provisioner = makeProvisioner(vmRoot: root.appendingPathComponent("vms"), downloads: root.appendingPathComponent("Downloads"), runners: runners)
        let matched = provisioner.provision(platform: "windows", fromLan: "mac-mini-002")
        #expect(matched.source == "lan-golden" && matched.sha256 == digest)
        let missed = provisioner.provision(platform: "windows", fromLan: "other-host")
        #expect(missed.source != "lan-golden")
        #expect(missed.rejections.contains { $0.contains("other-host") })
    }

    @Test("Windows import validates ARM64 images and refuses symlinks and x64 media")
    func windowsImport() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let provisioner = makeProvisioner(vmRoot: root.appendingPathComponent("vms"), downloads: root.appendingPathComponent("Downloads"), runners: root.appendingPathComponent("none.json"))

        let intel = root.appendingPathComponent("Win11_X64.iso")
        try Data("nope".utf8).write(to: intel)
        let rejected = provisioner.importImage(platform: "windows", path: intel.path, execute: false)
        #expect(rejected.exitCode == 5 && rejected.status == "incompatible")

        let link = root.appendingPathComponent("Win11_ARM64.iso")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: intel)
        let symlink = provisioner.importImage(platform: "windows", path: link.path)
        #expect(symlink.exitCode == 5)
        #expect(symlink.remediation?.contains("symlink") == true)

        let qcow = root.appendingPathComponent("Win11_ARM64.qcow2")
        try Data([0x51, 0x46, 0x49, 0xFB, 0x00, 0x01]).write(to: qcow)
        let imported = provisioner.importImage(platform: "windows", path: qcow.path, name: "faber-windows", execute: true)
        #expect(imported.exitCode == 0 && imported.status == "imported")
        let staged = root.appendingPathComponent("vms/windows/faber-windows/Win11_ARM64.qcow2")
        let expected = try Data(contentsOf: qcow)
        for source in [staged, qcow] {
            let repeated = provisioner.importImage(platform: "windows", path: source.path, name: "faber-windows", execute: true)
            #expect(repeated.exitCode == 0)
            #expect(try Data(contentsOf: staged) == expected)
        }

        let harmony = provisioner.importImage(platform: "harmony", path: root.appending(path: "missing.dmg").path)
        #expect(harmony.exitCode == 3)
        #expect(harmony.remediation?.contains("not found") == true)
        #expect(harmony.steps.isEmpty)
    }

    @Test("discoverSourceRoot falls back to profile share dir and app Resources when launchd CWD is /")
    func discoverSourceRootFallback() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        func seedStacks(at base: URL) throws {
            let unattend = base.appendingPathComponent("stacks/windows/Autounattend.xml")
            try fm.createDirectory(at: unattend.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("<unattend/>".utf8).write(to: unattend)
        }

        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let stableShare = fakeHome.appendingPathComponent(".local/share/faber", isDirectory: true)
        let devShare = fakeHome.appendingPathComponent(".local/share/faber-dev", isDirectory: true)
        try seedStacks(at: stableShare)
        try seedStacks(at: devShare)

        // 1. launchd CWD=/ with no FABER_SOURCE_ROOT -> resolves profile share dir (stable vs dev)
        let stableResolved = TargetProvisioner.discoverSourceRoot(
            startingAt: URL(fileURLWithPath: "/"),
            environment: [:],
            homeDirectory: fakeHome,
            profile: .stable,
            bundleResourceURL: nil,
            executableURL: nil
        )
        #expect(stableResolved == stableShare.standardizedFileURL)

        let devResolved = TargetProvisioner.discoverSourceRoot(
            startingAt: URL(fileURLWithPath: "/"),
            environment: [:],
            homeDirectory: fakeHome,
            profile: .dev,
            bundleResourceURL: nil,
            executableURL: nil
        )
        #expect(devResolved == devShare.standardizedFileURL)

        // 2. Invalid FABER_SOURCE_ROOT falls through to share dir; valid FABER_SOURCE_ROOT wins
        let invalidEnvResolved = TargetProvisioner.discoverSourceRoot(
            startingAt: URL(fileURLWithPath: "/"),
            environment: ["FABER_SOURCE_ROOT": root.appendingPathComponent("does-not-exist").path],
            homeDirectory: fakeHome,
            profile: .stable,
            bundleResourceURL: nil,
            executableURL: nil
        )
        #expect(invalidEnvResolved == stableShare.standardizedFileURL)

        let envRoot = root.appendingPathComponent("env-checkout", isDirectory: true)
        try seedStacks(at: envRoot)
        let validEnvResolved = TargetProvisioner.discoverSourceRoot(
            startingAt: URL(fileURLWithPath: "/"),
            environment: ["FABER_SOURCE_ROOT": envRoot.path],
            homeDirectory: fakeHome,
            profile: .stable,
            bundleResourceURL: nil,
            executableURL: nil
        )
        #expect(validEnvResolved == envRoot.standardizedFileURL)

        // 3. When share dir is absent, falls back to executable ../Resources (e.g. Faber.app/Contents/Helpers/faberd)
        let emptyHome = root.appendingPathComponent("empty-home", isDirectory: true)
        let appContents = root.appendingPathComponent("Faber.app/Contents", isDirectory: true)
        let appResources = appContents.appendingPathComponent("Resources", isDirectory: true)
        let helperExe = appContents.appendingPathComponent("Helpers/faberd")
        try seedStacks(at: appResources)
        try fm.createDirectory(at: helperExe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: helperExe)

        let exeResolved = TargetProvisioner.discoverSourceRoot(
            startingAt: URL(fileURLWithPath: "/"),
            environment: [:],
            homeDirectory: emptyHome,
            profile: .stable,
            bundleResourceURL: nil,
            executableURL: helperExe
        )
        #expect(exeResolved?.resolvingSymlinksInPath() == appResources.resolvingSymlinksInPath())
    }

    @Test("P1-12: LimaBackend.setup verifies existing desktop guest vmType when caller omitted requireBackend")
    func limaSetupReverifiesExistingDesktopBackendWhenNil() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        func makeBackend(vmType: String) -> (LimaBackend, RecordingExecutor) {
            let executor = RecordingExecutor()
            executor.handler = { spec in
                if spec.executable == "which", spec.arguments == ["limactl"] {
                    return .init(exitCode: 0, stdoutString: "/opt/homebrew/bin/limactl\n")
                }
                if spec.executable.hasSuffix("limactl"), spec.arguments.first == "--version" {
                    return .init(exitCode: 0, stdoutString: "limactl version 1.0.0")
                }
                if spec.executable.hasSuffix("limactl"), spec.arguments.prefix(2) == ["list", "--json"] {
                    let row = #"{"name":"faber-linux-gnome","status":"running","vmType":"\#(vmType)","memory":4294967296}"#
                    return .init(exitCode: 0, stdoutString: row + "\n")
                }
                if spec.executable.hasSuffix("limactl"), spec.arguments.first == "shell" {
                    return .init(exitCode: 0, stdoutString: "gnome\n")
                }
                return .init(exitCode: 0)
            }
            return (LimaBackend(executor: executor, vmRootDirectory: root), executor)
        }
        var metaWrites = 0
        let writeMeta: (URL, String, LivePlatform, String, UInt64, [String: String]?) throws -> Void = { _, _, _, _, _, _ in
            metaWrites += 1
        }
        let (qemuBackend, qemuExec) = makeBackend(vmType: "qemu")
        let receipt = try qemuBackend.setup(
            vmName: "faber-linux-gnome",
            image: nil,
            cpus: 4,
            memoryGiB: 4,
            diskGiB: 30,
            checkpointable: false,
            existing: VMInventoryGuest(state: "running", memoryBytes: 4 << 30, vmType: nil),
            reservedRAM: 4 << 30,
            writeMetadata: writeMeta
        )
        #expect(receipt.ok)
        #expect(metaWrites == 1)
        #expect(qemuExec.commands.contains { $0.displayString.contains("limactl list --json faber-linux-gnome") })

        let (vzBackend, _) = makeBackend(vmType: "vz")
        #expect(throws: LiveRuntimeError.self) {
            _ = try vzBackend.setup(
                vmName: "faber-linux-gnome",
                image: nil,
                cpus: 4,
                memoryGiB: 4,
                diskGiB: 30,
                checkpointable: false,
                existing: VMInventoryGuest(state: "running", memoryBytes: 4 << 30, vmType: nil),
                reservedRAM: 4 << 30,
                writeMetadata: writeMeta
            )
        }
    }

    @Test("P1-17: Linux desktop stack resolves seatd dynamically instead of hardcoding /usr/sbin/seatd")
    func linuxDesktopTemplateResolvesSeatdBinary() throws {
        let yaml = try String(contentsOf: packageRoot().appending(path: "stacks/linux/faber-linux-desktop.yaml"), encoding: .utf8)
        #expect(!yaml.contains("ExecStart=/usr/sbin/seatd"))
        #expect(yaml.contains("command -v seatd"))
        #expect(yaml.contains("/usr/bin/seatd"))
    }
}
