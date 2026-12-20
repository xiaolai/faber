import FaberProtocol
import Foundation
import Testing
@testable import FaberRuntime

@Suite("Wave 1A Runtime P0/P1 Regressions")
struct Wave1ARegressionTests {
    @Test("Defect 1 (P0): LinuxPreviewGuest readiness and console probes require verify_shell() and fail closed")
    func linuxPreviewGuestReadinessAndConsoleRequireVerifyShell() {
        for script in [LinuxPreviewGuest.readiness, LinuxPreviewGuest.console] {
            #expect(script.contains("require_shell()"))
            #expect(script.contains("def verify_shell():"))
            #expect(script.contains(#"run("systemctl", "--user", "is-active", "--quiet", "faber-shell.service")"#))
            #expect(script.contains("Native desktop unavailable. Inspect faber-shell.service in the guest."))
        }
    }

    @Test("Defect 11: LinuxPreviewGuest pointerSetup uses set -eu and race-resilient startup")
    func linuxPreviewGuestPointerSetupHardened() {
        #expect(LinuxPreviewGuest.pointerSetup.contains("set -eu"))
        #expect(LinuxPreviewGuest.pointerSetup.contains("until active_pointer && has_pointer; do"))
        #expect(LinuxPreviewGuest.pointerSetup.contains("|| :"))
        #expect(LinuxPreviewGuest.pointerSetup.contains(#"test "$(systemctl --user show faber-sway.service -p MainPID --value)" = "$pid""#))
    }

    @Test("Defect 11: LinuxPreviewGuest console sanitizes Python OSError")
    func linuxPreviewGuestConsoleSanitizesOSError() {
        #expect(LinuxPreviewGuest.console.contains("evidence(console=True)"))
        #expect(LinuxPreviewGuest.console.contains("except OSError:"))
        #expect(LinuxPreviewGuest.console.contains("except (OSError, subprocess.SubprocessError, ValueError):"))
    }

    @Test("Defect 11: Unprovisioned Windows throws LiveRuntimeError.unavailable (not invalidInput)")
    func unprovisionedWindowsThrowsUnavailable() {
        let vmRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: vmRoot) }
        let executor = MockCommandExecutor { _ in RuntimeCommandOutput(exitCode: 1) }
        let adapter = WindowsLiveAdapter(executor: executor)
        let options = LiveStartOptions(
            device: "faber-missing-win-\(UUID().uuidString.prefix(8))"
        )
        do {
            _ = try adapter.start(options: options)
            Issue.record("Expected unprovisioned Windows start to throw")
        } catch let error as LiveRuntimeError {
            guard case .unavailable(let message) = error else {
                Issue.record("Expected LiveRuntimeError.unavailable, got \(error)")
                return
            }
            #expect(message.contains("No local Windows 11 ARM64 VM provisioned"))
        } catch {
            Issue.record("Expected LiveRuntimeError.unavailable, got \(error)")
        }
    }

    @Test("Defect 11: provisionLinux refuses running legacy VZ / unmanaged VM without QEMU+HVF display")
    func provisionLinuxRefusesLegacyVZOrUnmanagedVM() throws {
        let vmRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: vmRoot) }
        let desktop = LinuxDesktop.gnome
        let executor = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments == ["list", "--json", desktop.defaultDevice] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: #"{"name":"\#(desktop.defaultDevice)","status":"Running"}"#)
            }
            if spec.executable == "limactl", spec.arguments.contains("shell") {
                if spec.arguments.contains(LinuxPreviewGuest.identity) {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "gnome\n")
                }
                if spec.arguments.contains(LinuxPreviewGuest.readiness) {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "gnome-shell\n")
                }
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let provisioner = TargetProvisioner(
            executor: executor,
            vmRoot: vmRoot,
            sourceRoot: repoRoot,
            availableBytes: { .max }
        )
        let receipt = provisioner.provision(platform: "linux", name: desktop.defaultDevice, execute: true)
        #expect(receipt.status == "failed")
        #expect(receipt.exitCode == 1)
        #expect(receipt.remediation?.contains("QEMU + HVF") == true)
    }
}
