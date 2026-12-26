import FaberCore
@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberCLI

@Suite("Wave 4A Unified Parity Smoke & 18-Path Fault-Injection Suite")
struct SmokeFaultMatrixTests {
    @Test("CLI and MCP parse faber smoke --parity --fault-matrix --json identically")
    func cliAndMCPParityForSmokeMatrix() throws {
        let topLevel = try CLIParser.parse(["smoke", "--parity", "--fault-matrix", "--json"])
        let viaTarget = try CLIParser.parseTarget(["smoke", "--parity", "--fault-matrix", "--json"])
        let viaMCP = try MCPServer.buildTargetCommand(["op": "smoke", "parity": true, "faultMatrix": true])

        #expect(topLevel == .target(.smokeMatrix(parity: true, faultMatrix: true)))
        #expect(viaTarget == topLevel)
        #expect(viaMCP == topLevel)

        let bpTop = try CLIParser.parse(["smoke", "--behavioral-parity", "--json"])
        let bpTarget = try CLIParser.parseTarget(["smoke", "--behavioral-parity", "--json"])
        let bpMCP = try MCPServer.buildTargetCommand(["op": "smoke", "behavioralParity": true])
        #expect(bpTop == .target(.smokeMatrix(parity: false, faultMatrix: false, behavioralParity: true)))
        #expect(bpTarget == bpTop)
        #expect(bpMCP == bpTop)
        #expect(MCPServer.toolDefinitions().count == 19)
    }

    @Test("faber smoke --behavioral-parity --json reports 10/10 pilots, 5/5 FAIL, 5/5 INCONCLUSIVE while keeping 20-registered / 19-enabled MCP lock")
    func behavioralParityCLIGate() throws {
        let output = CLIRunner.run(arguments: ["smoke", "--behavioral-parity", "--json"])
        #expect(output.exitCode == 0, "Expected exit 0, got \(output.exitCode): \(output.stdout)\n\(output.stderr)")

        let report = try JSONDecoder().decode(SmokeFaultMatrix.Report.self, from: Data(output.stdout.utf8))
        #expect(report.ok == true)
        #expect(report.verdict == .pass)
        #expect(report.behavioralParityRequested == true)
        let bp = try #require(report.behavioralParity)
        #expect(bp.ok == true)
        #expect(bp.pilotPassedCount == 10)
        #expect(bp.pilotTotalRuns == 10)
        #expect(bp.appFaultFailCount == 5)
        #expect(bp.appFaultTotal == 5)
        #expect(bp.infraFaultInconclusiveCount == 5)
        #expect(bp.infraFaultTotal == 5)
        #expect(bp.exactClassificationCount == 10)
        #expect(bp.falseGreenCount == 0)
        #expect(bp.misclassifiedInfraCount == 0)
        #expect(MCPTransport.toolResult(output)["isError"] as? Bool == false)
    }

    @Test("faber smoke --parity --fault-matrix --json executes full parity chain, 6 taxonomy gates, 18 fault paths, and 14 runtime faults")
    func fullParityAnd18PathFaultMatrix() throws {
        let output = CLIRunner.run(arguments: ["smoke", "--parity", "--fault-matrix", "--json"])
        #expect(output.exitCode == 0, "Expected exit 0, got \(output.exitCode): \(output.stdout)\n\(output.stderr)")

        let report = try JSONDecoder().decode(SmokeFaultMatrix.Report.self, from: Data(output.stdout.utf8))
        #expect(report.ok == true)
        #expect(report.verdict == .pass)
        #expect(report.failedCount == 0, "Failed cases: \(report.errorCodes)")

        // Full 16-stage parity happy path (isolated real faberd Unix sockets + in-memory web driver)
        #expect(report.parityTransport == "daemon-unix-socket-in-memory-web")
        let parity = try #require(report.parityHappyPath)
        #expect(parity.ok == true)
        #expect(parity.verdict == .pass)
        #expect(parity.leakedResources.isEmpty)
        let parityMethods = Set(parity.steps.filter(\.ok).map(\.method))
        for required in [
            "session.start", "media.subscribe", "media.preview",
            "preview.input.mouse", "preview.input.keyboard",
            "target.set", "inspect", "audit.run",
            "overlay.activate", "annotation.create", "overlay.dismiss",
            "target.mutate", "re-inspect", "disconnect", "reconnect",
            "session.stop", "resource.verify",
        ] {
            #expect(parityMethods.contains(required), "Missing required parity stage: \(required)")
        }

        // Honest status taxonomy (anti-fake-green)
        #expect(report.statusTaxonomyChecks.count == 6)
        for check in report.statusTaxonomyChecks {
            #expect(check.ok, "Taxonomy check failed: \(check.id) — \(check.detail)")
        }

        // All 18 fault-injection scenarios
        #expect(report.faultScenarios.count == 18)
        for scenario in report.faultScenarios {
            #expect(scenario.ok, "Fault scenario #\(scenario.index) (\(scenario.id)) failed: \(scenario.detail)")
            #expect(scenario.verdict == .pass)
        }

        // All 14 extended runtime fault checks
        #expect(report.runtimeFaultChecks.count == 14)
        for check in report.runtimeFaultChecks {
            #expect(check.ok, "Runtime fault check \(check.id) failed: \(check.detail)")
        }

        // MCP transport reflects pass cleanly
        #expect(MCPTransport.toolResult(output)["isError"] as? Bool == false)
    }

    @Test("GUI runtime errors in LiveWallStateStore propagate to daemon.health and fail smoke verdict (zero fake-green)")
    func guiErrorsPropagateToDaemonHealthAndSmoke() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-gui-error-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = DaemonPaths(rootURL: dir)
        let wall = LiveWallStateStore(fileURL: dir.appendingPathComponent("live-wall-state.json"))
        _ = try wall.update { state in
            state.lastErrorMessage = "GUI preview stream disconnected"
        }

        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let health = try router.handle("daemon.health", nil)
        guard case .object(let fields) = health else {
            Issue.record("Expected object from daemon.health")
            return
        }
        #expect(fields["healthStatus"] == JSONValue.string("FAIL"))
        #expect(fields["verified"] == JSONValue.bool(false))
        #expect(fields["guiActiveErrorCount"] == JSONValue.integer(1))
        if case .array(let runtimeErrors) = fields["runtimeErrors"] {
            #expect(runtimeErrors.contains {
                if case .string(let s) = $0 { return s.contains("GUI preview stream disconnected") }
                return false
            })
        } else {
            Issue.record("Expected runtimeErrors array in daemon.health")
        }

        // Smoke verdict MUST fail when GUI runtime error is present, even if trace steps all passed
        let verdict = WorkbenchSmoke.classifyVerdict(
            traceOK: true,
            scope: .targetSmoke,
            steps: [WorkbenchSmoke.Step(method: "session.start", routeId: nil, ok: true, detail: "ok", nextAction: nil)],
            guiErrorCount: 1,
            runtimeErrors: ["gui.banner: GUI preview stream disconnected"]
        )
        #expect(verdict == .fail)
    }
}
