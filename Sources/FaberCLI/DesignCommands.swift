import FaberDaemonCore
import FaberProtocol
import Foundation

struct DesignCommand: Equatable, Sendable {
    let request: DesignRequest
    let json: Bool
}

enum DesignCommands {
    /// Test-only hook for injecting stdin bytes when exercising `--request -` without spawning a subprocess.
    @TaskLocal static var stdinOverride: Data?
    /// Test-only hook for injecting a `DesignJobCoordinator` and optional async job executor.
    @TaskLocal static var coordinatorOverride: DesignJobCoordinator?
    @TaskLocal static var asyncJobExecutorOverride: DesignJobCoordinator.JobExecutor?

    // MARK: - CLI Argument Parsing

    static func parse(_ arguments: [String]) throws -> CLICommand {
        guard let first = arguments.first else {
            throw CLIError.usage(helpText())
        }
        if first == "-h" || first == "--help" || first == "help" {
            return .help(subcommand: "design")
        }

        let rest = Array(arguments.dropFirst())
        if rest.contains("-h") || rest.contains("--help") {
            return .help(subcommand: "design")
        }

        guard let parsedOp = DesignOp(rawValue: first) else {
            let valid = DesignOp.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIError.usage("Unknown design operation '\(first)'. Valid operations: \(valid).")
        }

        var wantsJSON = false
        var requestSource: String?
        var projectId: String?
        var operationId: String?
        var session: String?
        var targetId: String?
        var ownerId: String?
        var writerId: String?
        var epoch: Int64?
        var leaseGeneration: Int64?
        var baseRevision: Int64?
        var ttlMs: Int64?
        var sceneDigest: String?
        var sourceDigest: String?
        var buildId: String?
        var frameDigest: String?
        var receiptDigest: String?
        var evidenceId: String?
        var evidenceKind: DesignEvidenceKind?
        var jobId: String?
        var targetOperationId: String?
        var binding: String?
        var points: Int?
        var suite: String?
        var baseline: String?
        var candidate: String?
        var dryRun: Bool?
        var limit: Int?
        var offset: Int?
        var profile: DesignBuildProfile?

        var i = 0
        func nextValue(_ flag: String) throws -> String {
            i += 1
            guard i < rest.count else {
                throw CLIError.usage("Missing value for \(flag).")
            }
            return rest[i]
        }

        while i < rest.count {
            let arg = rest[i]
            switch arg {
            case "--json":
                wantsJSON = true
            case "--request":
                requestSource = try nextValue("--request")
            case "--project", "--project-id":
                projectId = try nextValue(arg)
            case "--operation-id":
                operationId = try nextValue(arg)
            case "--session":
                session = try nextValue(arg)
            case "--target", "--target-id":
                targetId = try nextValue(arg)
            case "--owner", "--owner-id":
                ownerId = try nextValue(arg)
            case "--writer", "--writer-id":
                writerId = try nextValue(arg)
            case "--epoch":
                let raw = try nextValue(arg)
                guard let v = Int64(raw) else { throw CLIError.usage("Invalid --epoch '\(raw)': expected integer.") }
                epoch = v
            case "--lease-generation":
                let raw = try nextValue(arg)
                guard let v = Int64(raw) else { throw CLIError.usage("Invalid --lease-generation '\(raw)': expected integer.") }
                leaseGeneration = v
            case "--base-revision":
                let raw = try nextValue(arg)
                guard let v = Int64(raw) else { throw CLIError.usage("Invalid --base-revision '\(raw)': expected integer.") }
                baseRevision = v
            case "--ttl-ms":
                let raw = try nextValue(arg)
                guard let v = Int64(raw) else { throw CLIError.usage("Invalid --ttl-ms '\(raw)': expected integer.") }
                ttlMs = v
            case "--scene-digest":
                sceneDigest = try nextValue(arg)
            case "--source-digest":
                sourceDigest = try nextValue(arg)
            case "--build-id":
                buildId = try nextValue(arg)
            case "--frame-digest":
                frameDigest = try nextValue(arg)
            case "--receipt-digest":
                receiptDigest = try nextValue(arg)
            case "--evidence-id":
                evidenceId = try nextValue(arg)
            case "--kind":
                let raw = try nextValue(arg)
                guard let parsed = DesignEvidenceKind(rawValue: raw) else {
                    throw CLIError.usage("Invalid --kind '\(raw)': expected preview, warm, or cold.")
                }
                evidenceKind = parsed
            case "--job-id":
                jobId = try nextValue(arg)
            case "--target-operation-id":
                targetOperationId = try nextValue(arg)
            case "--binding":
                binding = try nextValue(arg)
            case "--points":
                let raw = try nextValue(arg)
                guard let v = Int(raw) else { throw CLIError.usage("Invalid --points '\(raw)': expected integer.") }
                points = v
            case "--suite":
                suite = try nextValue(arg)
            case "--baseline":
                baseline = try nextValue(arg)
            case "--candidate":
                candidate = try nextValue(arg)
            case "--dry-run":
                dryRun = true
            case "--limit":
                let raw = try nextValue(arg)
                guard let v = Int(raw) else { throw CLIError.usage("Invalid --limit '\(raw)': expected integer.") }
                limit = v
            case "--offset":
                let raw = try nextValue(arg)
                guard let v = Int(raw) else { throw CLIError.usage("Invalid --offset '\(raw)': expected integer.") }
                offset = v
            case "--profile":
                let raw = try nextValue(arg)
                guard let parsed = DesignBuildProfile(rawValue: raw) else {
                    throw CLIError.usage("Invalid --profile '\(raw)'.")
                }
                profile = parsed
            default:
                throw CLIError.usage("Unknown option '\(arg)' for 'faber design \(parsedOp.rawValue)'.")
            }
            i += 1
        }

        if let requestSource {
            let data: Data
            if requestSource == "-" {
                if let override = stdinOverride {
                    data = override
                } else {
                    data = FileHandle.standardInput.readDataToEndOfFile()
                }
            } else {
                let url = URL(fileURLWithPath: requestSource)
                do {
                    data = try Data(contentsOf: url)
                } catch {
                    throw CLIError.usage("Could not read --request file '\(requestSource)': \(error.localizedDescription)")
                }
            }
            let decoded = try decodeRequestJSON(data, expectedOp: parsedOp)
            return .design(DesignCommand(request: decoded, json: wantsJSON))
        }

        do {
            let request = try DesignRequest(
                version: DesignContract.version,
                op: parsedOp,
                projectId: projectId,
                operationId: operationId,
                session: session,
                targetId: targetId,
                ownerId: ownerId,
                writerId: writerId,
                epoch: epoch,
                leaseGeneration: leaseGeneration,
                baseRevision: baseRevision,
                ttlMs: ttlMs,
                sceneDigest: sceneDigest,
                sourceDigest: sourceDigest,
                buildId: buildId,
                frameDigest: frameDigest,
                receiptDigest: receiptDigest,
                evidenceId: evidenceId,
                evidenceKind: evidenceKind,
                jobId: jobId,
                targetOperationId: targetOperationId,
                binding: binding,
                points: points,
                suite: suite,
                baseline: baseline,
                candidate: candidate,
                dryRun: dryRun,
                limit: limit,
                offset: offset,
                profile: profile
            )
            return .design(DesignCommand(request: request, json: wantsJSON))
        } catch let error as DesignContractError {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    static func decodeRequestJSON(_ data: Data, expectedOp: DesignOp? = nil) throws -> DesignRequest {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              var dict = rawObject as? [String: Any]
        else {
            throw CLIError.usage("Invalid JSON payload for design request: expected a JSON object.")
        }
        if let expectedOp {
            if let rawOp = dict["op"] as? String {
                guard rawOp == expectedOp.rawValue else {
                    throw CLIError.usage("Request JSON op '\(rawOp)' does not match CLI subcommand '\(expectedOp.rawValue)'.")
                }
            } else if dict["op"] == nil {
                dict["op"] = expectedOp.rawValue
            }
        }
        let normalizedData = try JSONSerialization.data(withJSONObject: dict)
        do {
            return try JSONDecoder().decode(DesignRequest.self, from: normalizedData)
        } catch let error as DesignContractError {
            throw CLIError.usage(error.localizedDescription)
        } catch {
            throw CLIError.usage("Invalid design request JSON: \(error.localizedDescription)")
        }
    }

    static func buildRequestFromMCP(
        toolName: String,
        expectedGroup: DesignToolGroup,
        arguments: [String: Any]
    ) throws -> DesignCommand {
        guard let rawOp = MCPTransport.nonEmptyString(arguments["op"]),
              let parsedOp = DesignOp(rawValue: rawOp)
        else {
            throw MCPServer.MCPDispatchError(
                "Missing or unknown design op for \(toolName).",
                code: DesignFailureCode.invalidInput.rawValue,
                exitCode: DesignFailureCode.invalidInput.exitCode
            )
        }
        guard parsedOp.toolGroup == expectedGroup else {
            throw MCPServer.MCPDispatchError(
                "Operation '\(parsedOp.rawValue)' belongs to '\(parsedOp.toolGroup.rawValue)', not '\(toolName)'.",
                code: DesignFailureCode.invalidInput.rawValue,
                exitCode: DesignFailureCode.invalidInput.exitCode
            )
        }

        // Strict integer validation for pagination/counter fields before JSON decoding.
        for key in ["version", "limit", "offset", "points", "epoch", "leaseGeneration", "baseRevision", "ttlMs"] {
            if let raw = arguments[key] {
                _ = try MCPTransport.strictInt64Arg(raw, name: key)
            }
        }

        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: arguments)
        } catch {
            throw MCPServer.MCPDispatchError(
                "Invalid JSON arguments for \(toolName): \(error.localizedDescription)",
                code: DesignFailureCode.invalidInput.rawValue,
                exitCode: DesignFailureCode.invalidInput.exitCode
            )
        }

        let request: DesignRequest
        do {
            request = try JSONDecoder().decode(DesignRequest.self, from: data)
        } catch let error as DesignContractError {
            throw MCPServer.MCPDispatchError(
                error.localizedDescription,
                code: error.code.rawValue,
                exitCode: error.exitCode
            )
        } catch {
            throw MCPServer.MCPDispatchError(
                "Invalid \(toolName) arguments: \(error.localizedDescription)",
                code: DesignFailureCode.invalidInput.rawValue,
                exitCode: DesignFailureCode.invalidInput.exitCode
            )
        }
        return DesignCommand(request: request, json: true)
    }

    // MARK: - Execution

    static func run(_ command: DesignCommand) -> CLIOutput {
        let receipt = executeReceipt(command.request)
        if command.json {
            let encoded = (try? CLIRunner.encodeJSON(receipt))
                ?? #"{"version":1,"op":"status","status":"error","verified":false,"exitCode":5,"code":"OUTCOME_UNKNOWN","retry":"reconcile"}"#
            return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: receipt.exitCode)
        }
        if receipt.exitCode != 0 {
            let code = receipt.code?.rawValue ?? "RUNTIME_ERROR"
            let message = receipt.message ?? receipt.status
            return CLIOutput(stdout: "", stderr: "\(CLIConstants.toolName) design \(receipt.op.rawValue): \(code) \(message)\n", exitCode: receipt.exitCode)
        }
        let encoded = (try? CLIRunner.encodeJSON(receipt)) ?? receipt.status
        return CLIOutput(stdout: encoded + "\n", stderr: "", exitCode: 0)
    }

    static func executeReceipt(_ request: DesignRequest) -> DesignReceipt {
        if request.op == .describe {
            let profile = request.profile ?? .macDesignEnabled
            var webSuite: DesignWebSuiteDescriptor?
            if let suite = request.suite {
                let normalized = suite.trimmingCharacters(in: .whitespacesAndNewlines)
                guard normalized == DesignWebSuiteDescriptor.webDesktop.suite else {
                    return DesignReceipt(
                        op: .describe,
                        status: "error",
                        verified: false,
                        exitCode: DesignFailureCode.invalidInput.exitCode,
                        code: .invalidInput,
                        retry: .never,
                        message: "Unknown design suite '\(normalized)'. Supported suites: web-desktop.",
                        hint: "Run `faber design describe --suite web-desktop --json` to inspect the frozen 3-browser desktop suite."
                    )
                }
                webSuite = .webDesktop
            }
            return DesignReceipt(
                op: .describe,
                status: "ok",
                verified: false,
                exitCode: 0,
                operations: DesignOp.descriptors(for: profile),
                profile: profile,
                supportedMCPProtocolVersions: DesignContract.supportedMCPProtocolVersions,
                webSuite: webSuite
            )
        }

        do {
            let coordinator = try resolveCoordinator()
            let ledger = coordinator.ledger

            switch request.op {
            case .describe:
                unreachable()
            case .status:
                return try ledger.designStatus(request)
            case .result:
                return try ledger.designResult(request)
            case .evidence:
                return try ledger.designEvidence(request)
            case .open:
                return try ledger.openDesignSession(request)
            case .capture:
                return try ledger.captureDesignEvidence(request)
            case .renew:
                return try ledger.renewDesignLease(request)
            case .close:
                return try ledger.closeDesignSession(request)
            case .cancel:
                return try ledger.requestDesignCancel(request)
            case .verify, .plan:
                if let executor = asyncJobExecutorOverride {
                    return try coordinator.submit(request, executor: executor)
                }
                throw DesignContractError.domain(
                    code: .unsupported,
                    message: "Operation '\(request.op.rawValue)' is declared for stage '\(request.op.stage)' and is not yet enabled in WI-002.",
                    hint: "Inspect enabled operations with 'faber design describe --json'.",
                    operationId: request.operationId,
                    session: request.session,
                    epoch: request.epoch
                )
            case .restore, .preview, .compare, .discard, .apply, .revert:
                throw DesignContractError.domain(
                    code: .unsupported,
                    message: "Operation '\(request.op.rawValue)' is declared for stage '\(request.op.stage)' and is not yet enabled in WI-002.",
                    hint: "Inspect enabled operations with 'faber design describe --json'.",
                    operationId: request.operationId,
                    session: request.session,
                    epoch: request.epoch
                )
            }
        } catch let error as DesignContractError {
            return error.toReceipt(op: request.op)
        } catch {
            return DesignReceipt(
                op: request.op,
                status: "error",
                verified: false,
                exitCode: 5,
                operationId: request.operationId,
                session: request.session,
                epoch: request.epoch,
                code: .outcomeUnknown,
                retry: .reconcile,
                message: error.localizedDescription
            )
        }
    }

    private static func resolveCoordinator() throws -> DesignJobCoordinator {
        if let override = coordinatorOverride {
            return override
        }
        let ledgerURL = defaultLedgerURL()
        let ledger = try SQLiteLedger(url: ledgerURL)
        return DesignJobCoordinator(ledger: ledger)
    }

    static func defaultLedgerURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base: URL
        if let home = environment["FABER_HOME"], !home.isEmpty {
            base = URL(fileURLWithPath: home, isDirectory: true)
        } else {
            base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".faber", isDirectory: true)
        }
        return base.appendingPathComponent("state/faber.db")
    }

    private static func unreachable() -> Never {
        fatalError("Unreachable branch in DesignCommands")
    }

    static func helpText() -> String {
        """
        USAGE:
          faber design <op> [options] [--request -] --json

        READ OPERATIONS (faber_design_read):
          describe   Discover contract version, staged operations, and MCP protocol versions
          status     Inspect current design session lease, revision, and active job state
          result     Retrieve operation receipt or job state by --job-id or --operation-id
          evidence   Retrieve immutable design evidence by --evidence-id or paginated --session

        RUN OPERATIONS (faber_design_run):
          open       Open a short-connection-safe design session lease
          capture    Append immutable evidence at --base-revision
          renew      Extend an active session lease (increments leaseGeneration)
          close      Close a session lease while preserving idempotency dedup records
          cancel     Request cooperative cancellation of a queued or running job

        STAGED OPERATIONS (declared in describe, enabled in later stages):
          restore, preview, compare, discard, plan, verify (faber_design_run)
          apply, revert (faber_design_source)

        EXIT CODES:
          0  Success or async job accepted (verified=false)
          1  Check failed or state conflict (STALE_BASE, ID_CONFLICT, BUSY, EXPIRED_LEASE)
          2  Input / schema error
          3  Missing evidence, not found, or unsupported staged operation
          5  Runtime error, OUTCOME_UNKNOWN, or SESSION_FROZEN
        """
    }
}
