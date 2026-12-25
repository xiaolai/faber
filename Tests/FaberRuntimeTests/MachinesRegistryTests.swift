import Darwin
import FaberProtocol
import Foundation
import Testing
@testable import FaberRuntime

@Suite("Centralized machines.json Registry Tests (#3037)")
struct MachinesRegistryTests {
    private struct StubExecutor: RuntimeCommandExecutor {
        let handler: @Sendable (RuntimeCommandSpec) throws -> RuntimeCommandOutput

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            try handler(spec)
        }
    }

    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-machines-tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Auto-migrates legacy runners.json into machines.json (0600) preserving entries without data loss")
    func migratesLegacyRunnersJSON() throws {
        let dir = try makeTempDir("migrate")
        defer { try? FileManager.default.removeItem(at: dir) }

        let legacyURL = dir.appendingPathComponent("runners.json")
        let machinesURL = dir.appendingPathComponent("machines.json")
        let fakeSHA = String(repeating: "a", count: 64)
        let legacyDoc = RunnerProfilesDocument(
            schemaVersion: "1.0",
            runners: [
                "macos": RunnerProfileEntry(
                    transport: .ssh,
                    host: "mac-runner.example.com",
                    enabled: true,
                    notes: "Synthetic macOS runner",
                    lastPairedAt: "2026-12-01T00:00:00Z",
                    remoteOS: "Darwin",
                    helperVersion: "1.0"
                ),
                "windows": RunnerProfileEntry(
                    transport: .ssh,
                    host: "win-runner.example.com",
                    vmName: "faber-win11-test",
                    enabled: true,
                    notes: "Synthetic Windows 11 runner",
                    goldenCache: "/cache/win11.qcow2.zst",
                    goldenSHA256: fakeSHA
                ),
                "linux": RunnerProfileEntry(
                    transport: .vm,
                    vmName: "faber-linux",
                    enabled: true,
                    notes: "Local Linux VM"
                ),
                "ios": RunnerProfileEntry(
                    transport: .local,
                    device: "sim-device-1",
                    enabled: true
                ),
                "android": RunnerProfileEntry(transport: .local, enabled: true),
                "harmony": RunnerProfileEntry(transport: .local, enabled: true),
                "web": RunnerProfileEntry(transport: .local, enabled: true),
            ]
        )
        let encoded = try JSONEncoder().encode(legacyDoc)
        try encoded.write(to: legacyURL, options: .atomic)

        let registry = try MachinesRegistry.load(from: machinesURL, legacyRunnersURLs: [legacyURL])
        #expect(registry.configExists == true)
        #expect(registry.source == "migrated")
        #expect(registry.migratedFrom == legacyURL.path)
        #expect(registry.document.schemaVersion == 1)

        // Verify file permissions are strictly 0o600.
        var st = stat()
        #expect(stat(machinesURL.path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        // Verify macOS & Windows migrated cleanly as lan_ssh using RFC 2606 aliases.
        let macCfg = registry.document.platformConfig(for: .macos)
        #expect(macCfg.activeMode == .lanSSH)
        #expect(registry.document.resolvedSSHHost(for: .macos) == "mac-runner.example.com")
        let macMachine = try #require(registry.document.selectedMachine(for: .macos))
        #expect(macMachine.warmHelperInstalled == true)
        #expect(macMachine.helperVersion == "1.0")
        #expect(macMachine.remoteOS == "Darwin")

        let winCfg = registry.document.platformConfig(for: .windows)
        #expect(winCfg.activeMode == .lanSSH)
        #expect(registry.document.resolvedSSHHost(for: .windows) == "win-runner.example.com")
        #expect(winCfg.provision.vmName == "faber-win11-test")
        #expect(winCfg.provision.goldenCacheHost == "win-runner.example.com")
        #expect(winCfg.provision.goldenCachePath == "/cache/win11.qcow2.zst")
        #expect(winCfg.provision.goldenSHA256 == fakeSHA)

        // Verify linux stayed local_vm, ios preserved device, legacy file left intact.
        #expect(registry.document.platformConfig(for: .linux).activeMode == .localVM)
        #expect(registry.document.platformConfig(for: .ios).activeMode == .localNative)
        #expect(registry.document.platformConfig(for: .ios).device == "sim-device-1")
        #expect(FileManager.default.fileExists(atPath: legacyURL.path))

        // Second load reads directly from machines.json without re-migrating.
        let reloaded = try MachinesRegistry.load(from: machinesURL, legacyRunnersURLs: [legacyURL])
        #expect(reloaded.source == "file")
        #expect(reloaded.migratedFrom == nil)
        #expect(reloaded.document.resolvedSSHHost(for: .macos) == "mac-runner.example.com")

        // Projection into RunnerProfileRegistry matches 1:1.
        let projected = reloaded.toRunnerProfileRegistry()
        #expect(try projected.resolvedHost(for: .macos, explicitHost: nil) == "mac-runner.example.com")
        #expect(try projected.resolvedHost(for: .windows, explicitHost: nil) == "win-runner.example.com")
        #expect(projected.profile(for: .linux).transport == .vm)
    }

    @Test("Mode switching, add/remove, safety guards, and provision settings round-trip")
    func modeSwitchProvisionAndSafetyGuards() throws {
        let dir = try makeTempDir("modes")
        defer { try? FileManager.default.removeItem(at: dir) }
        let machinesURL = dir.appendingPathComponent("machines.json")

        // Defaults respect Decision #254 (never host_window_opt_in).
        let initial = try MachinesRegistry.load(from: machinesURL, legacyRunnersURLs: [])
        #expect(initial.configExists == false)
        #expect(initial.document.platformConfig(for: .macos).activeMode == .localVM)
        #expect(initial.document.platformConfig(for: .windows).activeMode == .localVM)
        #expect(initial.document.platformConfig(for: .web).activeMode == .localNative)

        // Switching non-macOS to host_window_opt_in MUST fail.
        #expect(throws: (any Error).self) {
            try MachinesRegistry.usePlatformMode(platform: .windows, mode: .hostWindowOptIn, at: machinesURL)
        }

        // Add LAN machine with Keychain ref (never plaintext password) and activate.
        let entry = MachineEntry(
            id: "lab-win11",
            name: "Lab Windows 11",
            kind: .lanSSH,
            platforms: [.windows, .harmony],
            host: "win11-lab.example.test",
            vncPort: 5900,
            vncKeychainRef: "faber.vnc.win11-lab",
            notes: "Synthetic RFC 2606 entry"
        )
        let afterAdd = try MachinesRegistry.addMachine(entry, setActiveForPlatforms: true, at: machinesURL)
        #expect(afterAdd.document.platformConfig(for: .windows).activeMode == .lanSSH)
        #expect(afterAdd.document.resolvedSSHHost(for: .windows) == "win11-lab.example.test")
        #expect(afterAdd.document.platformConfig(for: .harmony).activeMode == .lanSSH)

        // Switch windows back to local_vm while keeping lab-win11 saved for instant toggle-back.
        let afterLocal = try MachinesRegistry.usePlatformMode(
            platform: .windows,
            mode: .localVM,
            vmName: "win11-local-vm",
            at: machinesURL
        )
        #expect(afterLocal.document.platformConfig(for: .windows).activeMode == .localVM)
        #expect(afterLocal.document.platformConfig(for: .windows).provision.vmName == "win11-local-vm")
        #expect(afterLocal.document.machine(id: "lab-win11") != nil)

        // Toggle back to lan_ssh without re-specifying host (reuses saved lab-win11!).
        let afterBack = try MachinesRegistry.usePlatformMode(platform: .windows, mode: .lanSSH, at: machinesURL)
        #expect(afterBack.document.platformConfig(for: .windows).activeMode == .lanSSH)
        #expect(afterBack.document.resolvedSSHHost(for: .windows) == "win11-lab.example.test")

        // Provision settings round-trip + validation.
        let validSHA = String(repeating: "f", count: 64)
        let afterProv = try MachinesRegistry.updateProvision(
            platform: .windows,
            patch: MachineProvisionPatch(
                imageRef: "https://example.test/win11-arm64.iso",
                goldenCacheHost: "cache.example.test",
                goldenCachePath: "/golden/win11.qcow2.zst",
                goldenSHA256: validSHA,
                virtioDriversPath: "/drivers/virtio-win-arm64.iso",
                cpuCores: 6,
                memoryGB: 12,
                diskGB: 80,
                autoPullFromLAN: true
            ),
            at: machinesURL
        )
        let wp = afterProv.document.platformConfig(for: .windows).provision
        #expect(wp.imageRef == "https://example.test/win11-arm64.iso")
        #expect(wp.goldenCacheHost == "cache.example.test")
        #expect(wp.goldenSHA256 == validSHA)
        #expect(wp.virtioDriversPath == "/drivers/virtio-win-arm64.iso")
        #expect(wp.cpuCores == 6 && wp.memoryGB == 12 && wp.diskGB == 80 && wp.autoPullFromLAN == true)

        // Reject invalid SHA-256 and invalid Keychain ref with whitespace.
        #expect(throws: (any Error).self) {
            try MachinesRegistry.updateProvision(
                platform: .windows,
                patch: MachineProvisionPatch(goldenSHA256: "not-a-sha"),
                at: machinesURL
            )
        }
        #expect(throws: (any Error).self) {
            try MachinesRegistry.addMachine(
                MachineEntry(id: "bad-ref", name: "Bad", kind: .lanSSH, platforms: [.macos], host: "m.example.test", vncKeychainRef: "secret with space"),
                at: machinesURL
            )
        }

        // Test target persists lastTestedAt & lastTestStatus.
        let stub = StubExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdout: Data("FABER_OK\n".utf8), stderr: Data())
        }
        let testReport = try MachinesRegistry.testTarget("lab-win11", at: machinesURL, executor: stub)
        #expect(testReport.ok == true)
        #expect(testReport.status == "reachable")
        let afterTest = try MachinesRegistry.load(from: machinesURL)
        #expect(afterTest.document.machine(id: "lab-win11")?.lastTestStatus == "reachable")
        #expect(afterTest.document.machine(id: "lab-win11")?.lastTestedAt != nil)

        // Removing selected machine resets affected platforms safely to local defaults.
        let afterRemove = try MachinesRegistry.removeMachine(id: "lab-win11", at: machinesURL)
        #expect(afterRemove.document.machine(id: "lab-win11") == nil)
        #expect(afterRemove.document.platformConfig(for: .windows).activeMode == .localVM)
        #expect(afterRemove.document.platformConfig(for: .harmony).activeMode == .localNative)

        // Zero plaintext password key in serialized JSON.
        let raw = try String(contentsOf: machinesURL, encoding: .utf8)
        #expect(!raw.lowercased().contains("vncpassword"))
        #expect(!raw.lowercased().contains("\"password\""))
    }

    @Test("Bug #3: macOS SSH probe flags loginwindow console as login_screen_locked while iOS stays reachable")
    func macOSLoginWindowDetectedHonestly() throws {
        let dir = try makeTempDir("loginwindow")
        defer { try? FileManager.default.removeItem(at: dir) }
        let machinesURL = dir.appendingPathComponent("machines.json")

        let entry = MachineEntry(
            id: "login-mac",
            name: "Login Screen Mac",
            kind: .lanSSH,
            platforms: [.macos, .ios],
            host: "mac-login.example.test"
        )
        _ = try MachinesRegistry.addMachine(entry, setActiveForPlatforms: true, at: machinesURL)

        let loginStub = StubExecutor { spec in
            #expect(spec.arguments.joined(separator: " ").contains("stat -f '%Su' /dev/console"))
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "FABER_OK\nCONSOLE_USER=root\n")
        }
        let macReport = try MachinesRegistry.testTarget("macos", at: machinesURL, executor: loginStub)
        #expect(macReport.ok == false)
        #expect(macReport.status == "login_screen_locked")
        #expect(macReport.detail.contains("loginwindow"))
        #expect(macReport.detail.contains("mac-login.example.test"))
        #expect(macReport.remediation?.contains("desktop user session") == true)

        let byIdReport = try MachinesRegistry.testTarget("login-mac", at: machinesURL, executor: loginStub)
        #expect(byIdReport.ok == false)
        #expect(byIdReport.status == "login_screen_locked")

        // iOS simulator tooling does not require a macOS desktop console user.
        let iosStub = StubExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: "FABER_OK\n")
        }
        let iosReport = try MachinesRegistry.testTarget("ios", at: machinesURL, executor: iosStub)
        #expect(iosReport.ok == true)
        #expect(iosReport.status == "reachable")

        // Missing or unknown CONSOLE_USER on macOS must NOT report reachable.
        let missingConsoleStub = StubExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: "FABER_OK\n")
        }
        let missingReport = try MachinesRegistry.testTarget("macos", at: machinesURL, executor: missingConsoleStub)
        #expect(missingReport.ok == false)
        #expect(missingReport.status == "console_unknown")

        let unknownConsoleStub = StubExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: "FABER_OK\nCONSOLE_USER=unknown\n")
        }
        let unknownReport = try MachinesRegistry.testTarget("macos", at: machinesURL, executor: unknownConsoleStub)
        #expect(unknownReport.ok == false)
        #expect(unknownReport.status == "console_unknown")

        // Logged-in non-root desktop user passes cleanly.
        let activeStub = StubExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: "FABER_OK\nCONSOLE_USER=builder\n")
        }
        let activeReport = try MachinesRegistry.testTarget("macos", at: machinesURL, executor: activeStub)
        #expect(activeReport.ok == true)
        #expect(activeReport.status == "reachable")
    }
}
