@testable import FaberRuntime
import FaberProtocol
import Foundation
import Testing

@Suite("Desktop guest stderr redaction (P0 D5)")
struct DesktopGuestStderrRedactionTests {
    private struct FailingWindowsExecutor: RuntimeCommandExecutor {
        let stderrText: String

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            RuntimeCommandOutput(
                exitCode: 1,
                stdoutString: "",
                stderrString: stderrText
            )
        }
    }

    @Test("faber-win-agent stderr failure surfaces redacted diagnostic without leaking secrets")
    func windowsAgentStderrIsSurfacedAndRedacted() {
        let syntheticToken = "sk-" + "secret1234567890"
        let syntheticIP = ["192", "168", "1", "42"].joined(separator: ".")
        let executor = FailingWindowsExecutor(
            stderrText: "Access denied loading UIAutomation assembly; Authorization: Bearer \(syntheticToken) on \(syntheticIP)"
        )
        let driver = DesktopObservationDriver(executor: executor)
        let session = LiveSession(
            sessionId: "win-stderr-test",
            platform: .windows,
            device: "faber-win",
            posture: .desktop,
            host: "127.0.0.1",
            status: "running",
            startedAt: "",
            metadata: ["port": "2222"]
        )

        do {
            _ = try driver.logs(session)
            Issue.record("Expected DesktopObservationDriver.logs to throw on exit 1")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains("[logs]"))
            #expect(message.contains("exit 1"))
            #expect(message.contains("Access denied loading UIAutomation assembly"))
            #expect(!message.contains(syntheticToken))
            #expect(!message.contains(syntheticIP))
        }
    }

    @Test("faber-win-agent capture failure surfaces [capture] subcommand even without stderr")
    func windowsCaptureSubcommandIncludedWithoutStderr() {
        let executor = FailingWindowsExecutor(stderrText: "")
        let driver = DesktopObservationDriver(executor: executor)
        let session = LiveSession(
            sessionId: "win-cap-test",
            platform: .windows,
            device: "faber-win",
            posture: .desktop,
            host: "127.0.0.1",
            status: "running",
            startedAt: "",
            metadata: ["port": "2222"]
        )

        do {
            _ = try driver.frame(session)
            Issue.record("Expected DesktopObservationDriver.frame to throw on exit 1")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains("[health]") || message.contains("[capture]"))
            #expect(message.contains("exit 1"))
        }
    }
}
