import FaberRust
import FaberDaemonCore
import FaberConformance
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

enum DaemonVerb: Equatable, Sendable {
    case status(json: Bool)
}

enum OrthogonalCommands {
    static func computeStatusActiveErrorCount(
        daemonHealth: [String: Any],
        wallActiveErrorCount: Int,
        runtimeErrorCount: Int
    ) -> Int {
        let daemonCount = (daemonHealth["activeErrorCount"] as? Int) ?? 0
        let daemonGuiCount = (daemonHealth["guiActiveErrorCount"] as? Int) ?? 0
        let daemonRuntimeOnlyCount = max(0, daemonCount - daemonGuiCount)
        return max(runtimeErrorCount, wallActiveErrorCount + daemonRuntimeOnlyCount)
    }

    static func daemonVersionDrift(
        daemonVersion: String?,
        cliVersion: String = CLIConstants.version
    ) -> (mismatch: Bool, warning: String?) {
        guard let daemonVersion, faber_cmd_drift_v1(!daemonVersion.isEmpty, daemonVersion == cliVersion) else {
            return (false, nil)
        }
        let profile = FaberRuntimeProfile.current
        let hint = "launchctl kickstart -k gui/\(getuid())/\(profile.daemonLabel)"
        return (true, "\(profile.daemonName) version (\(daemonVersion)) differs from \(profile.cliName) CLI (\(cliVersion)). Restart \(profile.daemonName) via: \(hint)")
    }

    static func annotateDaemonVersionDrift(_ output: CLIOutput, daemonVersion: String?) -> CLIOutput {
        let drift = daemonVersionDrift(daemonVersion: daemonVersion)
        guard drift.mismatch, let warning = drift.warning else { return output }
        var stdout = output.stdout
        if let data = stdout.data(using: .utf8),
           var obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            obj["cliVersion"] = CLIConstants.version
            obj["daemonVersion"] = daemonVersion
            obj["daemonVersionMismatch"] = true
            obj["warning"] = warning
            if let encoded = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) {
                stdout = String(decoding: encoded, as: UTF8.self) + "\n"
            }
        }
        let warningLine = "WARNING: \(warning)\n"
        let stderr = output.stderr.isEmpty ? warningLine : (output.stderr + (output.stderr.hasSuffix("\n") ? "" : "\n") + warningLine)
        return CLIOutput(stdout: stdout, stderr: stderr, exitCode: output.exitCode)
    }

    static func sessionInventoryState(_ row: DaemonSessionSummary) -> UInt8 {
        faber_cmd_session_state_v1(
            row.status == "running", row.status == "suspended" || row.status == "paused",
            row.linuxRefreshError?.isEmpty == false,
            !row.session.isEmpty && !row.targetId.isEmpty && !row.platform.isEmpty
        )
    }

    private static func inventoryResult(
        listed: Bool, active: Bool, errors: LiveWallErrorsReport, current: Bool, healthy: Bool, valid: Bool = true
    ) -> (ok: Bool, status: String, exit: Int32) {
        let result = faber_cmd_inventory_v1(
            listed, active, faber_cmd_diagnostics_v1(errors.ok, valid, false), current, healthy,
            (errors.workbench?.errorCount ?? 0) > 0
        )
        return (result == 0, result == 0 ? "INVENTORY" : (result == 3 ? "SKIPPED" : "FAIL"),
                Int32(faber_cmd_inventory_exit_v1(listed, healthy)))
    }

    static func status(json: Bool) throws -> CLIOutput {
        if FaberDaemonClient.controlMode() == "daemon" {
            let healthResult = try daemonCallResult(method: "daemon.health", params: [:])
            guard healthResult.exitCode == 0 else {
                let text = String(decoding: healthResult.data, as: UTF8.self)
                return CLIOutput(stdout: text.hasSuffix("\n") ? text : text + "\n", stderr: "", exitCode: healthResult.exitCode)
            }
            let healthObj = (try? JSONSerialization.jsonObject(with: healthResult.data)) as? [String: Any] ?? [:]
            let daemonVersion = healthObj["version"] as? String
            let drift = daemonVersionDrift(daemonVersion: daemonVersion)
            var states: [UInt8] = []
            var sessionsArray: [Any] = []
            var listed = false
            if let listResult = try? daemonCallResult(method: "session.list", params: [:]),
               listResult.exitCode == 0,
               let inventory = try? decodeSessionInventory(listResult.data) {
                states = inventory.sessions.map(sessionInventoryState)
                sessionsArray = inventory.raw
                listed = true
            }
            // Avoid a duplicate full JSONL scan: reuse the O(1) rolling summary from daemon.health
            // and read only active slots from live-wall-state.json.
            let errors = LiveWallStateStore().activeErrorsOnly(limit: 10)
            let evictionError = (healthObj["evictionError"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            var runtimeErrors = (healthObj["runtimeErrors"] as? [String]) ?? []
            if let evictionError, !runtimeErrors.contains(where: { $0.contains(evictionError) }) {
                runtimeErrors.insert("eviction: \(evictionError)", at: 0)
            }
            if let readError = errors.readError, !readError.isEmpty,
               !runtimeErrors.contains(where: { $0.contains(readError) }) {
                runtimeErrors.append("gui.state: \(readError)")
            }
            if let lastError = errors.lastErrorMessage, !lastError.isEmpty,
               !runtimeErrors.contains(where: { $0.contains(lastError) }) {
                runtimeErrors.append("gui.banner: \(lastError)")
            }
            for platformError in errors.platformErrors {
                let entry = "gui.\(platformError.platform.rawValue): \(platformError.message)"
                if !runtimeErrors.contains(entry) { runtimeErrors.append(entry) }
            }
            let recentErrorCount1h = (healthObj["recentErrorCount1h"] as? Int)
                ?? (healthObj["workbenchErrorCount"] as? Int)
                ?? 0
            let recentWarningCount1h = (healthObj["recentWarningCount1h"] as? Int) ?? 0
            let workbenchObj: Any = healthObj["workbench"] ?? [
                "verification": "notRun",
                "since": FaberErrorLog.formatTimestamp(Date().addingTimeInterval(-3600)),
                "errorCount": recentErrorCount1h,
                "warningCount": recentWarningCount1h,
                "recent": healthObj["recentErrors"] ?? [],
            ]
            let daemonHealthy = faber_cmd_health_v1(
                (healthObj["pid"] as? Int ?? 0) > 0, healthObj["ok"] as? Bool != false,
                daemonVersion?.isEmpty == false
            )
            let hasRuntimeErrors = evictionError != nil || !runtimeErrors.isEmpty
            let healthy = daemonHealthy && !hasRuntimeErrors
            let inventoryResultCode = faber_cmd_inventory_v1(
                listed, states.contains(1), faber_cmd_diagnostics_v1(errors.ok, !states.contains(2), false),
                !drift.mismatch, healthy, recentErrorCount1h > 0
            )
            let inventory = (
                ok: inventoryResultCode == 0,
                status: inventoryResultCode == 0 ? "INVENTORY" : (inventoryResultCode == 3 ? "SKIPPED" : "FAIL"),
                exit: Int32(faber_cmd_inventory_exit_v1(listed, healthy))
            )
            let verdict = !inventory.ok ? "FAIL" : (!listed ? "INCONCLUSIVE" : "INVENTORY")
            // daemon.health.activeErrorCount already includes guiActiveErrorCount — subtract to prevent double-counting.
            let totalActiveErrors = Self.computeStatusActiveErrorCount(
                daemonHealth: healthObj,
                wallActiveErrorCount: errors.activeErrorCount,
                runtimeErrorCount: runtimeErrors.count
            )
            var payload: [String: Any] = [
                "ok": inventory.ok,
                "status": inventory.status,
                "verdict": verdict,
                "verified": false,
                "scope": "daemonAndDiagnostics",
                "sessionListAvailable": listed,
                "activeErrorCount": totalActiveErrors,
                "recentErrorCount1h": recentErrorCount1h,
                "recentWarningCount1h": recentWarningCount1h,
                "runtimeErrors": runtimeErrors,
                "workbench": workbenchObj,
                "mode": "daemon",
                "profile": FaberRuntimeProfile.current.kind.rawValue,
                "version": daemonVersion ?? CLIConstants.version,
                "cliVersion": CLIConstants.version,
                "daemonVersion": daemonVersion ?? NSNull(),
                "daemonVersionMismatch": drift.mismatch,
                "transport": "daemon",
                "daemon": healthObj,
                "sessions": sessionsArray,
                "targets": sessionsArray,
            ]
            if let warning = drift.warning {
                payload["warning"] = warning
            }
            let warningStderr = drift.warning.map { "WARNING: \($0)\n" } ?? ""
            if json {
                let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
                return CLIOutput(stdout: String(decoding: encoded, as: UTF8.self) + "\n", stderr: warningStderr, exitCode: inventory.exit)
            }
            let mismatchSuffix = drift.mismatch ? " daemonVersionMismatch=true" : ""
            return CLIOutput(stdout: "mode=daemon status=\(inventory.status) verified=false workbench=notRun recentErrors=\(recentErrorCount1h) sessions=\(listed ? String(sessionsArray.count) : "unknown")\(mismatchSuffix)\n", stderr: warningStderr, exitCode: inventory.exit)
        }
        let plane = try SharedWebControl.plane()
        let slots = try SyncBridge.wait { await plane.list() }
        let launches = try SyncBridge.wait { await plane.launches() }
        let transport = ProcessInfo.processInfo.environment["FABER_WEB_TRANSPORT"] ?? "memory"
        let rows = slots.map {
            TargetRow(id: $0.targetId, session: $0.session, url: $0.url, width: $0.width, height: $0.height, epoch: $0.latestEpoch, snapshot: $0.latestSnapshot, theme: $0.theme)
        }
        let encodedRows = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rows))
        let errors = try LiveWallStateStore().errorsReport(limit: 10)
        var localRuntimeErrors: [String] = []
        if let readError = errors.readError, !readError.isEmpty {
            localRuntimeErrors.append("gui.state: \(readError)")
        }
        if let lastError = errors.lastErrorMessage, !lastError.isEmpty {
            localRuntimeErrors.append("gui.banner: \(lastError)")
        }
        for platformError in errors.platformErrors {
            localRuntimeErrors.append("gui.\(platformError.platform.rawValue): \(platformError.message)")
        }
        let inventory = inventoryResult(listed: true, active: !rows.isEmpty, errors: errors, current: true,
                                        healthy: localRuntimeErrors.isEmpty)
        let payload: [String: Any] = [
            "ok": inventory.ok,
            "status": inventory.status,
            "verdict": inventory.ok ? "INVENTORY" : "FAIL",
            "verified": false,
            "inventoryAvailable": true,
            "mode": "local",
            "scope": "localInventory",
            "activeErrorCount": errors.activeErrorCount,
            "runtimeErrors": localRuntimeErrors,
            "workbench": try JSONSerialization.jsonObject(with: JSONEncoder().encode(errors.workbench)),
            "profile": FaberRuntimeProfile.current.kind.rawValue,
            "version": CLIConstants.version,
            "transport": transport,
            "browserLaunches": launches,
            "daemon": NSNull(),
            "sessions": encodedRows,
            "targets": encodedRows,
        ]
        if json {
            let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            return CLIOutput(stdout: String(decoding: encoded, as: UTF8.self) + "\n", stderr: "", exitCode: inventory.exit)
        }
        return CLIOutput(stdout: "mode=local status=\(inventory.status) verified=false workbench=notRun recentErrors=\(errors.workbench?.errorCount ?? 0) transport=\(transport) targets=\(rows.count) launches=\(launches)\n", stderr: "", exitCode: inventory.exit)
    }

    static func doctor(_ options: DoctorCommandOptions) throws -> CLIOutput {
        if options.cached {
            return try doctorCached(platform: options.platform, json: options.json)
        }
        let paths = ProcessInfo.processInfo.environment["FABER_HOME"].flatMap {
            $0.isEmpty ? nil : DaemonPaths(rootURL: URL(fileURLWithPath: $0))
        } ?? .standard
        // Run deep probes via running daemon for writer-lease exclusivity when available.
        // Fast read-only 5-layer reports and --bundle/--layer/--dir execute directly in-process so they
        // stay identical even when faberd is offline or version-drifted.
        var report: DoctorReport?
        var daemonVersion: String?
        if options.deep && options.bundlePath == nil && options.layer == .all && options.projectDir == nil {
            var params: [String: Any] = [
                "platform": options.platform?.rawValue ?? "all",
                "deep": options.deep,
                "fix": options.fix,
                "layer": options.layer.rawValue,
            ]
            if options.includeErrorLimit != 20 { params["includeErrorLimit"] = options.includeErrorLimit }
            if let result = try forward(method: "doctor", params: params, timeoutMs: 1_800_000) {
                if let healthResult = try? daemonCallResult(method: "daemon.health", params: [:]),
                   healthResult.exitCode == 0,
                   let healthObj = (try? JSONSerialization.jsonObject(with: healthResult.data)) as? [String: Any] {
                    return annotateDaemonVersionDrift(result, daemonVersion: healthObj["version"] as? String)
                }
                return result
            }
        }
        do {
            let doctor = try RuntimeDoctor(paths: paths)
            let diag = try doctor.diagnose(DoctorOptions(
                platform: options.platform,
                layer: options.layer,
                projectDir: options.projectDir,
                deep: options.deep,
                fix: options.fix,
                includeErrorLimit: options.includeErrorLimit,
                cliVersion: CLIConstants.version,
                anonymize: options.anonymize
            ))
            daemonVersion = diag.layers?.daemonIpcShm?.daemonVersion
            report = diag
        } catch {
            throw CLIError.infra("Cannot verify runtime capabilities. \(error.localizedDescription)")
        }
        guard let receipt = report else {
            throw CLIError.infra("Doctor produced no report.")
        }
        if let bundlePath = options.bundlePath, !bundlePath.isEmpty {
            let bundleURL = URL(fileURLWithPath: bundlePath)
            _ = try DoctorBundleRedactor.writeBundle(receipt, to: bundleURL, anonymize: options.anonymize)
        }
        let plain = formatDoctorPlain(receipt)
        let output = emit(receipt, exit: receipt.exitCode, json: options.json, plain: plain)
        if let daemonVersion {
            return annotateDaemonVersionDrift(output, daemonVersion: daemonVersion)
        }
        return output
    }

    static func cachedCapabilityExit(_ capabilities: [DaemonRuntimeCapability]) -> Int32 {
        let results = capabilities.map {
            faber_cmd_record_v1(
                $0.status == "UNKNOWN" || $0.status.isEmpty, !$0.checkedAt.isEmpty,
                $0.status == "VERIFIED", !$0.quarantined.isEmpty
            )
        }
        return Int32(faber_cmd_cached_v1(!results.isEmpty, results.allSatisfy { $0 == 0 }, results.contains(3)))
    }

    private static func doctorCached(platform: FaberPlatform?, json: Bool) throws -> CLIOutput {
        struct CapabilitiesEnvelope: Codable {
            let capabilities: [String: DaemonRuntimeCapability]
        }
        let rawMap: [String: DaemonRuntimeCapability]
        if FaberDaemonClient.controlMode() == "daemon" {
            let result = try daemonCallResult(method: "runtime.capabilities", params: [:])
            if result.exitCode != 0 {
                let text = String(decoding: result.data, as: UTF8.self)
                return CLIOutput(stdout: text.hasSuffix("\n") ? text : text + "\n", stderr: "", exitCode: result.exitCode)
            }
            let decoded = try JSONDecoder().decode(CapabilitiesEnvelope.self, from: result.data)
            rawMap = decoded.capabilities
        } else {
            let paths = ProcessInfo.processInfo.environment["FABER_HOME"].flatMap {
                $0.isEmpty ? nil : DaemonPaths(rootURL: URL(fileURLWithPath: $0))
            } ?? .standard
            rawMap = try SQLiteLedger.cachedRuntimeCapabilities(paths: paths)
        }
        let filtered: [String: DaemonRuntimeCapability]
        if let platform {
            filtered = rawMap[platform.rawValue].map { [platform.rawValue: $0] } ?? [platform.rawValue: DaemonRuntimeCapability(status: "UNKNOWN")]
        } else {
            filtered = rawMap
        }
        struct CachedReceipt: Encodable {
            let capabilities: [String: DaemonRuntimeCapability]
            let scope = "cachedCapabilities"
            let verified = false
            let status: String
            let exitCode: Int32
        }
        let exit = cachedCapabilityExit(Array(filtered.values))
        let envelope = CachedReceipt(capabilities: filtered,
                                     status: exit == 0 ? "CACHED" : (exit == 3 ? "SKIPPED" : "FAIL"), exitCode: exit)
        let lines = filtered.keys.sorted().map { key in
            let cap = filtered[key]!
            return [key, cap.status, cap.remediation].compactMap { $0 }.joined(separator: " ")
        }
        return emit(envelope, exit: exit, json: json, plain: lines.joined(separator: "\n"))
    }

    static func daemon(_ verb: DaemonVerb) throws -> CLIOutput {
        switch verb {
        case .status(let json):
            if let forwarded = try forward(method: "daemon.health", params: [:]) {
                let healthObj = (try? JSONSerialization.jsonObject(with: Data(forwarded.stdout.utf8))) as? [String: Any]
                return annotateDaemonVersionDrift(forwarded, daemonVersion: healthObj?["version"] as? String)
            }
            let path = DaemonPaths.controlSocketPath()
            let exists = FileManager.default.fileExists(atPath: path)
            let receipt = DaemonReceipt(ok: exists, profile: FaberRuntimeProfile.current.kind.rawValue, socket: path, mode: FaberDaemonClient.controlMode(), detail: exists ? "control socket is present" : "control socket is absent")
            return emit(receipt, exit: exists ? 0 : 3, json: json, plain: receipt.detail)
        }
    }
}

extension CLIParser {
    static func parseDoctor(_ args: [String]) throws -> CLICommand {
        var options = DoctorCommandOptions()
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { options.json = true; i += 1 }
            else if arg == "--fix" || arg == "--fix-safe" { options.fix = true; i += 1 }
            else if arg == "--deep" { options.deep = true; i += 1 }
            else if arg == "--cached" { options.cached = true; i += 1 }
            else if arg == "--anonymize" { options.anonymize = true; i += 1 }
            else if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--platform":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    options.platform = raw == "all" ? nil : try faberPlatform(raw)
                case "--layer":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    guard let parsed = DoctorLayer(rawValue: raw.lowercased()) else {
                        throw CLIError.usage("Unknown layer '\(raw)'. Valid: all, daemon, vms, lan, ai, project.")
                    }
                    options.layer = parsed
                case "--dir":
                    options.projectDir = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--bundle":
                    options.bundlePath = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--error-limit":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    options.includeErrorLimit = max(1, min(200, try intValue(flag, raw)))
                default:
                    throw CLIError.usage("Unknown option '\(arg)' for 'doctor'.")
                }
            }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "doctor") }
            else { throw CLIError.usage("Unknown option '\(arg)' for 'doctor'.") }
        }
        return .doctor(options)
    }

    static func parseStatus(_ args: [String]) throws -> CLICommand {
        var json = false
        for arg in args {
            if arg == "--json" { json = true }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "status") }
            else { throw CLIError.usage("Unknown option '\(arg)' for 'status'.") }
        }
        return .status(json: json)
    }

    static func parseDaemon(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else { throw CLIError.usage("Usage: faber daemon status [--json]") }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "daemon") }
        var json = false
        for arg in args.dropFirst() {
            if arg == "--json" { json = true }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "daemon") }
            else { throw CLIError.usage("Unknown option '\(arg)' for 'daemon'.") }
        }
        switch verb {
        case "status": return .daemon(.status(json: json))
        case "start", "stop":
            let profile = FaberRuntimeProfile.current
            throw CLIError.usage("\(profile.cliName) daemon \(verb) is not supported. Manage \(profile.daemonName) via launchctl (\(profile.daemonLabel)) or run '\(profile.cliName) daemon status'.")
        default: throw CLIError.usage("Unknown daemon verb '\(verb)'. Valid verb: status.")
        }
    }

    static func intValue(_ flag: String, _ raw: String) throws -> Int {
        guard let value = Int(raw) else { throw CLIError.usage("Option '\(flag)' expects an integer.") }
        return value
    }

    static func uintValue(_ flag: String, _ raw: String) throws -> UInt {
        guard let value = UInt(raw) else { throw CLIError.usage("Option '\(flag)' expects an unsigned integer.") }
        return value
    }

    static func uint64Value(_ flag: String, _ raw: String) throws -> UInt64 {
        guard let value = UInt64(raw) else { throw CLIError.usage("Option '\(flag)' expects an unsigned integer.") }
        return value
    }

    static func doubleValue(_ flag: String, _ raw: String) throws -> Double {
        guard let value = Double(raw), value.isFinite else { throw CLIError.usage("Option '\(flag)' expects a number.") }
        return value
    }
}

// MARK: - Shared Orthogonal Support

enum SyncBridge {
    static func wait<T: Sendable>(_ work: @Sendable @escaping () async throws -> T) throws -> T {
        let box = LockedResult<T>()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.set(.success(try await work())) }
            catch { box.set(.failure(error)) }
            semaphore.signal()
        }
        semaphore.wait()
        return try box.get()
    }
}

private final class LockedResult<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<T, Error>?
    func set(_ result: Result<T, Error>) {
        lock.lock()
        value = result
        lock.unlock()
    }
    func get() throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard let value else { throw CLIError.runtime("control plane returned no result") }
        return try value.get()
    }
}

func daemonCallResult(
    method: String,
    params: [String: Any],
    environment: [String: String] = ProcessInfo.processInfo.environment,
    timeoutMs: Int = 30_000
) throws -> DaemonCallResult {
    let client = FaberDaemonClient.forEnvironment(environment, timeout: TimeInterval(timeoutMs) / 1000.0)
    do {
        return try client.callResult(method: method, params: params, autoLaunch: false)
    } catch let failure as AgentFailure {
        throw failure
    } catch let error as CLIError {
        throw error
    } catch {
        throw CLIError.infra("daemon control RPC '\(method)' failed: \(error.localizedDescription)")
    }
}

/// Validate typed fields but preserve added daemon fields for read-only consumers.
func decodeSessionInventory(_ data: Data) throws -> (sessions: [DaemonSessionSummary], raw: [[String: Any]]) {
    struct Envelope: Decodable { let ok: Bool?; let sessions: [DaemonSessionSummary] }
    let envelope = try? JSONDecoder().decode(Envelope.self, from: data)
    let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    let raw = object?["sessions"] as? [[String: Any]]
    let identified = envelope?.sessions.allSatisfy { row in
        [row.session, row.targetId, row.platform].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
    guard faber_cmd_target_inventory_v1(envelope?.ok != false, envelope != nil && raw != nil, identified == true),
          let envelope, let raw else {
        throw CLIError.infra("Invalid daemon session inventory. Check daemon status and retry.")
    }
    return (envelope.sessions, raw)
}

func listDaemonSessions() throws -> [DaemonSessionSummary] {
    let res = try daemonCallResult(method: "session.list", params: [:])
    let envelope = try? decodeSessionInventory(res.data)
    guard faber_cmd_listing_v1(res.exitCode == 0, envelope != nil), let decoded = envelope else {
        throw CLIError.infra("Daemon session inventory unavailable. Check daemon status and retry.")
    }
    return decoded.sessions
}

func resolveDaemonSession(targetOrSession: String, allowCache: Bool = true) throws -> DaemonSessionSummary {
    if allowCache, let cached = MCPSessionCache.shared.get(targetOrSession: targetOrSession) {
        return cached
    }
    let sessions = try listDaemonSessions()
    let exact = sessions.last { $0.session == targetOrSession }
    let matches = sessions.filter { $0.targetId == targetOrSession }
    switch faber_cmd_session_v1(exact != nil, matches.count > 1, !matches.isEmpty) {
    case 1:
        if let exact {
            MCPSessionCache.shared.store(exact, key: targetOrSession)
            return exact
        }
    case 2:
        MCPSessionCache.shared.invalidate(targetOrSession: targetOrSession)
        throw CLIError.usage("Multiple sessions match this target. Pass the session id.")
    case 3:
        if let session = matches.first {
            MCPSessionCache.shared.store(session, key: targetOrSession)
            return session
        }
    default:
        break
    }
    MCPSessionCache.shared.invalidate(targetOrSession: targetOrSession)
    throw CLIError.infra("No active daemon session found for target '\(targetOrSession)'.")
}

func resolvedManifestPathIfPresent(explicit: String?) -> String? {
    let cwdManifest = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent(FaberManifest.defaultRelativePath)
    switch faber_cmd_selection_v1(explicit?.isEmpty == false, FileManager.default.fileExists(atPath: cwdManifest.path)) {
    case 1: return explicit.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
    case 2: return cwdManifest.path
    default: break
    }
    return nil
}

func forward(method: String, params: [String: Any], timeoutMs: Int = 30_000) throws -> CLIOutput? {
    guard FaberDaemonClient.controlMode() == "daemon" else { return nil }
    let result = try daemonCallResult(method: method, params: params, timeoutMs: timeoutMs)
    let text = String(decoding: result.data, as: UTF8.self)
    let line = text.hasSuffix("\n") ? text : text + "\n"
    return CLIOutput(stdout: line, stderr: "", exitCode: result.exitCode)
}

func emit<T: Encodable>(_ value: T, exit: Int32, json: Bool, plain: String) -> CLIOutput {
    if json {
        let text = (try? CLIRunner.encodeJSON(value)) ?? "{}"
        return CLIOutput(stdout: text + "\n", stderr: "", exitCode: exit)
    }
    return CLIOutput(stdout: plain + "\n", stderr: "", exitCode: exit)
}

func slotReceipt(_ slot: WebTargetSlot, ok: Bool) -> TargetRowReceipt {
    TargetRowReceipt(ok: ok, id: slot.targetId, session: slot.session, url: slot.url, width: slot.width, height: slot.height, epoch: slot.latestEpoch, snapshot: slot.latestSnapshot, theme: slot.theme)
}

func faberPlatform(_ raw: String) throws -> FaberPlatform {
    guard let platform = FaberPlatform(rawValue: raw) else {
        throw CLIError.usage("Unknown platform '\(raw)'.")
    }
    return platform
}

func specPlatform(_ raw: String) throws -> PlatformID {
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if normalized == "harmony" { return .harmonyos }
    guard let parsed = PlatformID(rawValue: normalized) else {
        let valid = PlatformID.allCases.map(\.rawValue).joined(separator: ", ")
        throw CLIError.usage("Unknown platform '\(raw)'. Valid platforms: \(valid).")
    }
    return parsed
}

func manifest(at path: String?) throws -> FaberManifest {
    if let path, !path.isEmpty {
        return try FaberManifest.load(from: URL(fileURLWithPath: path))
    }
    return try FaberManifest.load(fromRepo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
}


func isoNow() -> String {
    ISO8601DateFormatter().string(from: Date())
}

struct TargetListReceipt: Codable {
    var ok: Bool
    var mode: String
    var transport: String
    var browserLaunches: Int
    var sessions: [TargetRow]
    var targets: [TargetRow]
}

struct TargetRow: Codable {
    var id: String
    var session: String
    var url: String
    var width: Int
    var height: Int
    var epoch: UInt64?
    var snapshot: String?
    var theme: String
}

struct TargetRowReceipt: Codable {
    var ok: Bool
    var id: String
    var session: String
    var url: String
    var width: Int
    var height: Int
    var epoch: UInt64?
    var snapshot: String?
    var theme: String
}

struct InfraReceipt: Codable {
    var ok: Bool
    var error: String
    var exitCode: Int
}

struct DaemonReceipt: Codable {
    var ok: Bool
    var profile: String
    var socket: String
    var mode: String
    var detail: String
}
