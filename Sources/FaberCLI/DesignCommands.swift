import FaberRust
import FaberDaemonCore
import FaberProtocol
import Foundation

struct DesignCommand: Equatable, Sendable {
    let request: DesignRequest
    let json: Bool
    let profile: DesignBuildProfile?

    init(request: DesignRequest, json: Bool, profile: DesignBuildProfile? = nil) {
        self.request = request
        self.json = json
        self.profile = profile
    }
}

enum DesignCommands {
    /// Preserves domain errors (e.g. `UNSUPPORTED`, `INVALID_INPUT`) thrown during CLI request construction
    /// so `CLIRunner` emits the exact `DesignReceipt` code and exit code matching MCP.
    struct ParseDomainError: Error, LocalizedError, Sendable {
        let op: DesignOp
        let error: DesignContractError

        var errorDescription: String? {
            error.errorDescription ?? "Invalid design command options for '\(op.rawValue)'."
        }
    }

    /// Test-only hook for injecting stdin bytes when exercising `--request -` without spawning a subprocess.
    @TaskLocal static var stdinOverride: Data?
    /// Test-only hook for injecting an in-process `DesignJobCoordinator`.
    @TaskLocal static var coordinatorOverride: DesignJobCoordinator?
    /// Optional hook for routing design commands to a specific `FaberDaemonClient` (e.g. isolated test `faberd`).
    @TaskLocal static var daemonClientOverride: FaberDaemonClient?
    /// Server/session build profile enforced by CLI and MCP (defaults to `.macDesignEnabled`).
    @TaskLocal static var profileOverride: DesignBuildProfile?

    static var activeProfile: DesignBuildProfile {
        profileOverride ?? .macDesignEnabled
    }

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
        var standalonePayloadFlags: [String] = []
        func nextValue(_ flag: String) throws -> String {
            i += 1
            guard i < rest.count else {
                throw CLIError.usage("Missing value for \(flag).")
            }
            let value = rest[i]
            if value.hasPrefix("--") {
                throw CLIError.usage("Missing value for \(flag) (got option '\(value)').")
            }
            return value
        }

        while i < rest.count {
            let arg = rest[i]
            switch arg {
            case "--json":
                wantsJSON = true
            case "--request":
                requestSource = try nextValue("--request")
            case "--project", "--project-id":
                standalonePayloadFlags.append(arg)
                projectId = try nextValue(arg)
            case "--operation-id":
                standalonePayloadFlags.append(arg)
                operationId = try nextValue(arg)
            case "--session":
                standalonePayloadFlags.append(arg)
                session = try nextValue(arg)
            case "--target", "--target-id":
                standalonePayloadFlags.append(arg)
                targetId = try nextValue(arg)
            case "--owner", "--owner-id":
                standalonePayloadFlags.append(arg)
                ownerId = try nextValue(arg)
            case "--writer", "--writer-id":
                standalonePayloadFlags.append(arg)
                writerId = try nextValue(arg)
            case "--epoch":
                standalonePayloadFlags.append(arg)
                let raw = try nextValue(arg)
                guard let v = Int64(raw) else { throw CLIError.usage("Invalid --epoch '\(raw)': expected integer.") }
                epoch = v
            case "--lease-generation":
                standalonePayloadFlags.append(arg)
                let raw = try nextValue(arg)
                guard let v = Int64(raw) else { throw CLIError.usage("Invalid --lease-generation '\(raw)': expected integer.") }
                leaseGeneration = v
            case "--base-revision":
                standalonePayloadFlags.append(arg)
                let raw = try nextValue(arg)
                guard let v = Int64(raw) else { throw CLIError.usage("Invalid --base-revision '\(raw)': expected integer.") }
                baseRevision = v
            case "--ttl-ms":
                standalonePayloadFlags.append(arg)
                let raw = try nextValue(arg)
                guard let v = Int64(raw) else { throw CLIError.usage("Invalid --ttl-ms '\(raw)': expected integer.") }
                ttlMs = v
            case "--scene-digest":
                standalonePayloadFlags.append(arg)
                sceneDigest = try nextValue(arg)
            case "--source-digest":
                standalonePayloadFlags.append(arg)
                sourceDigest = try nextValue(arg)
            case "--build-id":
                standalonePayloadFlags.append(arg)
                buildId = try nextValue(arg)
            case "--frame-digest":
                standalonePayloadFlags.append(arg)
                frameDigest = try nextValue(arg)
            case "--receipt-digest":
                standalonePayloadFlags.append(arg)
                receiptDigest = try nextValue(arg)
            case "--evidence-id":
                standalonePayloadFlags.append(arg)
                evidenceId = try nextValue(arg)
            case "--kind":
                standalonePayloadFlags.append(arg)
                let raw = try nextValue(arg)
                guard let parsed = DesignEvidenceKind(rawValue: raw) else {
                    throw CLIError.usage("Invalid --kind '\(raw)': expected preview, warm, or cold.")
                }
                evidenceKind = parsed
            case "--job-id":
                standalonePayloadFlags.append(arg)
                jobId = try nextValue(arg)
            case "--target-operation-id":
                standalonePayloadFlags.append(arg)
                targetOperationId = try nextValue(arg)
            case "--binding":
                standalonePayloadFlags.append(arg)
                binding = try nextValue(arg)
            case "--points":
                standalonePayloadFlags.append(arg)
                let raw = try nextValue(arg)
                guard let v = Int(raw) else { throw CLIError.usage("Invalid --points '\(raw)': expected integer.") }
                points = v
            case "--suite":
                standalonePayloadFlags.append(arg)
                suite = try nextValue(arg)
            case "--baseline":
                standalonePayloadFlags.append(arg)
                baseline = try nextValue(arg)
            case "--candidate":
                standalonePayloadFlags.append(arg)
                candidate = try nextValue(arg)
            case "--dry-run":
                dryRun = true
            case "--limit":
                standalonePayloadFlags.append(arg)
                let raw = try nextValue(arg)
                guard let v = Int(raw) else { throw CLIError.usage("Invalid --limit '\(raw)': expected integer.") }
                limit = v
            case "--offset":
                standalonePayloadFlags.append(arg)
                let raw = try nextValue(arg)
                guard let v = Int(raw) else { throw CLIError.usage("Invalid --offset '\(raw)': expected integer.") }
                offset = v
            case "--profile":
                standalonePayloadFlags.append(arg)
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
            if !standalonePayloadFlags.isEmpty {
                throw CLIError.usage(
                    "Cannot mix --request with standalone payload option(s): \(standalonePayloadFlags.joined(separator: ", "))."
                )
            }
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
            let decoded = try decodeRequestJSON(data, expectedOp: parsedOp, dryRunOverride: dryRun)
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
            throw ParseDomainError(op: parsedOp, error: error)
        }
    }

    private static func validateArgumentTypes(_ arguments: [String: Any]) throws {
        // Strict integer validation for pagination/counter fields before JSON decoding.
        for key in ["version", "limit", "offset", "points", "epoch", "leaseGeneration", "baseRevision", "ttlMs"] {
            if let raw = arguments[key] {
                do {
                    _ = try MCPTransport.strictInt64Arg(raw, name: key)
                } catch let err as MCPServer.MCPDispatchError {
                    throw DesignContractError.domain(code: .invalidInput, message: err.message)
                }
            }
        }

        // Strict boolean validation for dryRun.
        if let rawDryRun = arguments["dryRun"] {
            guard let num = rawDryRun as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() else {
                throw DesignContractError.domain(
                    code: .invalidInput,
                    message: "Argument 'dryRun' must be a boolean."
                )
            }
        }
    }

    static func decodeRequestJSON(
        _ data: Data,
        expectedOp: DesignOp? = nil,
        dryRunOverride: Bool? = nil
    ) throws -> DesignRequest {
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
        let resolvedOp = expectedOp ?? (dict["op"] as? String).flatMap(DesignOp.init(rawValue:)) ?? .describe
        do {
            try validateArgumentTypes(dict)
            if dryRunOverride == true { dict["dryRun"] = true }
            let normalizedData = try JSONSerialization.data(withJSONObject: dict)
            return try JSONDecoder().decode(DesignRequest.self, from: normalizedData)
        } catch let error as DesignContractError {
            throw ParseDomainError(op: resolvedOp, error: error)
        } catch {
            throw ParseDomainError(op: resolvedOp, error: .domain(code: .invalidInput, message: "Invalid design request arguments."))
        }
    }

    static func buildRequestFromMCP(
        toolName: String,
        expectedGroup: DesignToolGroup,
        arguments: [String: Any],
        profile: DesignBuildProfile = .macDesignEnabled
    ) throws -> DesignCommand {
        guard let rawOp = MCPTransport.nonEmptyString(arguments["op"]),
              let parsedOp = DesignOp(rawValue: rawOp)
        else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "Missing or unknown design op for \(toolName)."
            )
        }
        guard parsedOp.toolGroup == expectedGroup else {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "Operation '\(parsedOp.rawValue)' belongs to '\(parsedOp.toolGroup.rawValue)', not '\(toolName)'."
            )
        }
        guard parsedOp.isEnabled(in: profile) else {
            throw DesignContractError.domain(
                code: .unsupported,
                message: "Operation '\(parsedOp.rawValue)' is disabled under profile '\(profile.rawValue)'.",
                hint: "Inspect enabled operations with 'faber_design_read(op=\"describe\")'."
            )
        }

        try validateArgumentTypes(arguments)
        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: arguments)
        } catch {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "Invalid JSON arguments for \(toolName): \(error.localizedDescription)"
            )
        }

        let request: DesignRequest
        do {
            request = try JSONDecoder().decode(DesignRequest.self, from: data)
        } catch let error as DesignContractError {
            throw error
        } catch {
            throw DesignContractError.domain(
                code: .invalidInput,
                message: "Invalid design request arguments."
            )
        }
        return DesignCommand(request: request, json: true, profile: profile)
    }

    // MARK: - Execution

    static func run(_ command: DesignCommand) -> CLIOutput {
        let receipt = executeReceipt(command.request, profile: command.profile ?? activeProfile)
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

    static func executeReceipt(
        _ request: DesignRequest,
        profile: DesignBuildProfile = DesignCommands.activeProfile
    ) -> DesignReceipt {
        let injected = daemonClientOverride
        let local = coordinatorOverride
        func route(online: Bool) -> UInt8 {
            faber_design_dispatch_v1(request.op == .describe, request.op.isEnabled(in: profile),
                                     request.dryRun == true, injected != nil, local != nil, online)
        }
        let action = route(online: false)
        // 1. Disallow untrusted client override of server build profile on describe.
        if action == 1 {
            let choice = faber_design_describe_v1(request.profile == nil || request.profile == profile, request.suite)
            if choice == 1, let requestedProfile = request.profile {
                return DesignReceipt(
                    op: .describe,
                    status: "error",
                    verified: false,
                    exitCode: DesignFailureCode.invalidInput.exitCode,
                    code: .invalidInput,
                    retry: .never,
                    message: "Client cannot override server build profile '\(profile.rawValue)' with '\(requestedProfile.rawValue)'."
                )
            }
            var webSuite: DesignWebSuiteDescriptor?
            if let suite = request.suite {
                let normalized = suite.trimmingCharacters(in: .whitespacesAndNewlines)
                guard choice == 3 else {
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
            let budget = request.dryRun == true ? resolveResourceBudgetMetadata(request) : nil
            return DesignReceipt(
                op: .describe,
                status: request.dryRun == true ? "dry_run" : "ok",
                verified: false,
                exitCode: 0,
                operations: DesignOp.descriptors(for: profile),
                profile: profile,
                supportedMCPProtocolVersions: DesignContract.supportedMCPProtocolVersions,
                webSuite: webSuite,
                dryRun: request.dryRun,
                resourceBudget: budget
            )
        }

        // 2. Enforce server-side profile enablement BEFORE opening SQLite or dispatching RPC.
        if action == 2 {
            return DesignContractError.domain(
                code: .unsupported,
                message: "Operation '\(request.op.rawValue)' is disabled under profile '\(profile.rawValue)'.",
                hint: "Inspect enabled operations with 'faber design describe --json'.",
                operationId: request.operationId,
                session: request.session,
                epoch: request.epoch
            ).toReceipt(op: request.op)
        }

        // 3. Blocker 1: Enforce zero-mutation dry-run BEFORE opening writable SQLite or invoking daemon writes.
        if action == 3 {
            do {
                return try SQLiteLedger.preflightDryRun(
                    request,
                    resourceBudget: resolveResourceBudgetMetadata(request)
                )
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

        // 4. High 2a: faberd is the sole production writer for the design ledger.
        // Outside injected test `coordinatorOverride`, NEVER fall back to local writable SQLite.
        if action == 4, let daemonClient = injected {
            return dispatchViaDaemon(daemonClient, request: request)
        }

        if action == 5, let coordinator = local {
            do {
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
                case .verify, .plan, .restore, .preview, .compare, .discard, .apply, .revert:
                    throw DesignContractError.domain(
                        code: .unsupported,
                        message: "Operation '\(request.op.rawValue)' is declared for stage '\(request.op.stage)' and is disabled.",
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

        guard route(online: FaberDaemonClient.isControlSocketPresent()) == 6 else {
            return DesignContractError.domain(
                code: .daemonUnavailable,
                message: "faberd control socket is unavailable; design ledger operations require a running faberd daemon.",
                hint: "Start faberd with 'faber daemon start' and retry.",
                operationId: request.operationId,
                session: request.session,
                epoch: request.epoch
            ).toReceipt(op: request.op)
        }
        return dispatchViaDaemon(FaberDaemonClient.forEnvironment(), request: request)
    }

    private static func dispatchViaDaemon(
        _ client: FaberDaemonClient,
        request: DesignRequest
    ) -> DesignReceipt {
        do {
            return try client.design(request, autoLaunch: false)
        } catch let error as DesignContractError {
            return error.toReceipt(op: request.op)
        } catch let posix as POSIXError where posix.code == .ENOENT || posix.code == .ECONNREFUSED {
            return DesignContractError.domain(
                code: .daemonUnavailable,
                message: "faberd is unavailable (\(posix.localizedDescription)); design ledger operations require a running faberd daemon.",
                hint: "Start faberd with 'faber daemon start' and retry.",
                operationId: request.operationId,
                session: request.session,
                epoch: request.epoch
            ).toReceipt(op: request.op)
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
                message: "faberd RPC failed: \(error.localizedDescription)"
            )
        }
    }

    private static func resolveResourceBudgetMetadata(_ request: DesignRequest) -> DesignResourceBudgetMetadata {
        let client: FaberDaemonClient? = daemonClientOverride ?? (
            coordinatorOverride == nil && FaberDaemonClient.isControlSocketPresent()
                ? FaberDaemonClient.forEnvironment()
                : nil
        )
        if let client, let budget = try? client.design(request, autoLaunch: false).resourceBudget {
            return budget
        }
        return DesignResourceBudgetMetadata(
            memoryCeilingBytes: 0,
            usedMemoryBytes: 0,
            availableMemoryBytes: 0,
            activeHeavyVMs: 0,
            canAdmit: false,
            reason: "Scheduler snapshot unavailable"
        )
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
          capture    Inspect the bound running target and append evidence at --base-revision
                     Start the target with its manifest before opening the design session.
                     Pass the manifest project id and --target to open. An optional
                     --frame-digest pins the latest unexpired observation instead of inspecting.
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
