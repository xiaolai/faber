import Darwin
import FaberProtocol
import FaberRust
import FaberRuntime
import Foundation

/// Shared fail-closed runner for manifest build and fixture seed hooks.
/// Enforces relative cwd containment inside the manifest root, minimal isolated
/// environments, finite timeouts, and redaction of argv/env/seedData in logs.
package enum ManifestHookRunner {
    package enum HookFailure: LocalizedError {
        case targetUnsupported
        case invalidWorkingDirectory
        case invalidCommand
        case unavailable
        case timedOut
        case launchFailed
        case invalidSeedData

        package var errorDescription: String? { rpcError.message }

        var rpcError: JSONRPCError {
            switch self {
            case .targetUnsupported:
                .offline("The target driver does not support target-side commands.")
            case .invalidWorkingDirectory:
                .invalid("The command working directory must be inside the project.")
            case .invalidCommand:
                .invalid("Expected a valid executable, argv and a timeout of at most one hour.")
            case .unavailable:
                .offline("The declared command tool is unavailable.")
            case .timedOut:
                .offline("The declared command exceeded its timeout.")
            case .launchFailed:
                .offline("Could not start the declared command.")
            case .invalidSeedData:
                .invalid("Seed data must not contain NUL bytes.")
            }
        }

        var matrixErrorCode: String {
            switch self {
            case .targetUnsupported, .invalidWorkingDirectory, .invalidCommand, .invalidSeedData:
                "INVALID_SEED"
            case .unavailable:
                "SEED_UNAVAILABLE"
            case .timedOut:
                "SEED_TIMEOUT"
            case .launchFailed:
                "SEED_FAILED"
            }
        }
    }

    private static let safePaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]

    package static func resolveExecutable(_ name: String, workingDirectory: URL?) -> URL? {
        let candidates = name.contains("/")
            ? [URL(fileURLWithPath: name, relativeTo: workingDirectory).absoluteURL]
            : safePaths.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    }

    package static func validate(
        hook: FaberManifest.Command,
        root: URL,
        allowTarget: Bool,
        seedData: String? = nil
    ) -> Result<RuntimeCommandSpec, HookFailure> {
        let resolvedRoot = root.resolvingSymlinksInPath()
        let cwd = hook.cwd ?? "."
        let directory = resolvedRoot.appendingPathComponent(cwd).standardizedFileURL.resolvingSymlinksInPath()
        let executable = hook.argv.first ?? ""
        let locationAllowed = hook.on == .build || (allowTarget && hook.on == .target)
        switch faber_build_hook_v1(
            locationAllowed,
            !cwd.hasPrefix("/") && !cwd.utf8.contains(0),
            directory.pathComponents.starts(with: resolvedRoot.pathComponents),
            (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
            !executable.isEmpty && !executable.contains("=") && !hook.argv.contains(where: { $0.utf8.contains(0) }),
            (1...3_600_000).contains(hook.timeoutMs)
        ) {
        case 0: break
        case 1: return .failure(.targetUnsupported)
        case 2: return .failure(.invalidWorkingDirectory)
        default: return .failure(.invalidCommand)
        }
        if let seedData, seedData.utf8.contains(0) {
            return .failure(.invalidSeedData)
        }
        return .success(RuntimeCommandSpec(
            executable: executable,
            arguments: Array(hook.argv.dropFirst()),
            workingDirectory: directory.path
        ))
    }

    package static func runBuildHook(_ command: RuntimeCommandSpec, timeoutMs: Int) throws -> Int32 {
        let cwdURL = command.workingDirectory.map { URL(fileURLWithPath: $0) }
        let home = FaberEnvironment.systemHomeDirectory.path
        guard let executable = resolveExecutable(command.executable, workingDirectory: cwdURL) else {
            throw JSONRPCError.offline("The declared build tool is unavailable.")
        }
        let result: SafeSubprocessResult
        do {
            result = try SafeSubprocess.run(
                executableURL: executable,
                arguments: command.arguments,
                workingDirectory: cwdURL,
                environment: ["HOME": home, "PATH": safePaths.joined(separator: ":")],
                captureStdout: false,
                captureStderr: false,
                stderrTailBytes: 2048,
                timeout: max(0.05, Double(timeoutMs) / 1000.0),
                gracePeriod: 1.0,
                stderrRedactor: SafeSubprocess.defaultStderrRedactor
            )
        } catch {
            throw JSONRPCError.offline("Could not start the declared build command.")
        }
        if result.timedOut {
            if let tail = result.stderrTail {
                FaberErrorLog.log(
                    level: .error,
                    source: .daemon,
                    component: "app.buildHook",
                    errorCode: "BUILD_HOOK_TIMEOUT",
                    message: "Build hook '\(executable.lastPathComponent)' timed out: \(tail)"
                )
            }
            throw JSONRPCError.offline("The declared command exceeded its timeout.")
        }
        if result.exitCode != 0, let tail = result.stderrTail {
            FaberErrorLog.log(
                level: .error,
                source: .daemon,
                component: "app.buildHook",
                errorCode: "BUILD_HOOK_EXIT_\(result.exitCode)",
                message: "Build hook '\(executable.lastPathComponent)' exited \(result.exitCode): \(tail)"
            )
        }
        return result.exitCode
    }

    private static func sensitiveArgumentValues(from arguments: [String]) -> [String] {
        var secrets: [String] = []
        var expectValueAfterFlag = false
        for arg in arguments {
            if let eq = arg.firstIndex(of: "="), arg.hasPrefix("-") {
                let value = String(arg[arg.index(after: eq)...])
                if value.count >= 4 { secrets.append(value) }
                expectValueAfterFlag = false
            } else if arg.hasPrefix("-"), arg != "-" {
                expectValueAfterFlag = true
            } else {
                if expectValueAfterFlag, arg.count >= 4 {
                    secrets.append(arg)
                }
                expectValueAfterFlag = false
            }
        }
        return secrets.sorted { $0.count > $1.count }
    }

    package static func runSeedHook(_ command: RuntimeCommandSpec, timeoutMs: Int, seedData: String? = nil) throws -> Int32 {
        if let seedData, seedData.utf8.contains(0) {
            throw HookFailure.invalidSeedData
        }
        let cwdURL = command.workingDirectory.map { URL(fileURLWithPath: $0) }
        guard let executable = resolveExecutable(command.executable, workingDirectory: cwdURL) else {
            throw HookFailure.unavailable
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-seed-\(UUID().uuidString)", isDirectory: true)
        let faberHome = tempDir.appendingPathComponent(".faber", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.createDirectory(
                at: faberHome,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw HookFailure.launchFailed
        }
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var environment: [String: String] = [
            "HOME": tempDir.path,
            "TMPDIR": tempDir.path,
            "FABER_HOME": faberHome.path,
            "FABER_SEED_DIR": tempDir.path,
            "PATH": safePaths.joined(separator: ":"),
        ]
        if let seedData {
            environment["FABER_SEED_DATA"] = seedData
        }
        let redactedArgs = Self.sensitiveArgumentValues(from: command.arguments)
        let redactor: @Sendable (String) -> String = { raw in
            var sanitized = raw
            if let seedData, !seedData.isEmpty {
                sanitized = sanitized.replacingOccurrences(of: seedData, with: "[REDACTED_SEED_DATA]")
            }
            for secretArg in redactedArgs {
                sanitized = sanitized.replacingOccurrences(of: secretArg, with: "[REDACTED_ARG]")
            }
            return SafeSubprocess.defaultStderrRedactor(sanitized)
        }
        let result: SafeSubprocessResult
        do {
            result = try SafeSubprocess.run(
                executableURL: executable,
                arguments: command.arguments,
                workingDirectory: cwdURL,
                environment: environment,
                captureStdout: false,
                captureStderr: false,
                stderrTailBytes: 2048,
                timeout: max(0.05, Double(timeoutMs) / 1000.0),
                gracePeriod: 1.0,
                stderrRedactor: redactor
            )
        } catch {
            throw HookFailure.launchFailed
        }
        // Never log argv, environment, or raw seedData.
        if result.timedOut {
            if let tail = result.stderrTail {
                FaberErrorLog.log(
                    level: .error,
                    source: .daemon,
                    component: "app.seedHook",
                    errorCode: "SEED_HOOK_TIMEOUT",
                    message: "Seed hook '\(executable.lastPathComponent)' timed out: \(tail)"
                )
            }
            throw HookFailure.timedOut
        }
        if result.exitCode != 0, let tail = result.stderrTail {
            FaberErrorLog.log(
                level: .error,
                source: .daemon,
                component: "app.seedHook",
                errorCode: "SEED_HOOK_EXIT_\(result.exitCode)",
                message: "Seed hook '\(executable.lastPathComponent)' exited \(result.exitCode): \(tail)"
            )
        }
        return result.exitCode
    }
}

extension DaemonRouter {
    private struct AppRequest: Decodable {
        enum Operation: String, Decodable { case build, install, launch, kill, seed, route }
        let op: Operation
        let manifestPath, targetId: String
        let routeId, fixture: String?
    }

    static func supportsCustomLaunchArgs(platform: FaberPlatform) -> Bool {
        switch platform {
        case .macos, .ios, .android: true
        case .web, .linux, .windows, .harmony: false
        }
    }

    /// Returns true only when an `on: target` seed hook can safely execute locally
    /// because the target session itself runs on the daemon host (not a guest VM or remote SSH host).
    func canRunTargetSeedLocally(for session: SQLiteLedger.Session) -> Bool {
        if let sessions = runtime as? RuntimeSessions {
            return sessions.isLocalHostSession(session)
        }
        return session.platform == .web || session.device == nil || session.device == "local-macos"
    }

    func app(
        _ value: JSONValue,
        execute: (RuntimeCommandSpec, Int) throws -> Int32 = ManifestHookRunner.runBuildHook,
        executeSeed: (RuntimeCommandSpec, Int, String?) throws -> Int32 = ManifestHookRunner.runSeedHook,
        launchTarget: ((FaberManifest.Target, SQLiteLedger.Session, [String]) throws -> Void)? = nil
    ) throws -> JSONValue {
        let allowed = ["op", "manifestPath", "targetId", "routeId", "fixture"]
        guard case .object(let fields) = value, fields.keys.allSatisfy(allowed.contains),
              let request = try? value.decode(AppRequest.self),
              !request.manifestPath.utf8.contains(0) else { throw JSONRPCError.invalid("Invalid app operation.") }
        let operation: UInt8 = switch request.op {
        case .build: 0
        case .install: 1
        case .launch: 2
        case .kill: 3
        case .seed: 4
        case .route: 5
        }
        func plan(known: Bool = true, custom: Bool = false, only: Bool = true) -> UInt8 {
            faber_app_call_v1(operation, !request.manifestPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              request.routeId != nil, request.fixture != nil, known, custom, only)
        }
        guard plan() != 0 else { throw JSONRPCError.invalid("Invalid app operation.") }
        let file = URL(fileURLWithPath: request.manifestPath).resolvingSymlinksInPath()
        guard let manifest = try? FaberManifest.load(from: file),
              let target = manifest.targets[request.targetId] else {
            throw JSONRPCError.invalid("Expected a readable Faber manifest and a declared target.")
        }
        let fixture = request.fixture.flatMap { manifest.fixtures[$0]?[request.targetId] }
        let action = plan(known: fixture != nil, custom: target.launchArgs?.isEmpty == false)
        let root = file.deletingLastPathComponent()

        func receipt(_ command: String, _ code: Int32, _ detail: String, effect: String? = nil) -> JSONValue {
            var fields: [String: JSONValue] = ["ok": .bool(code == 0), "commands": .array([.string(command)]),
                                                "exitCode": .integer(Int64(code)), "detail": .string(detail)]
            fields["effect"] = effect.map(JSONValue.string)
            return .object(fields)
        }

        func runSeed(_ seedHook: FaberManifest.Command, seedData: String?, session: SQLiteLedger.Session?) throws -> Int32 {
            if seedHook.on == .target {
                guard let session, canRunTargetSeedLocally(for: session) else {
                    throw JSONRPCError.offline("on: target seed hooks are unsupported on isolated guest or remote targets; use on: build for host-side fixture seeding.")
                }
            }
            let command: RuntimeCommandSpec
            switch ManifestHookRunner.validate(hook: seedHook, root: root, allowTarget: true, seedData: seedData) {
            case .success(let spec): command = spec
            case .failure(let failure): throw failure.rpcError
            }
            do {
                return try executeSeed(command, seedHook.timeoutMs, seedData)
            } catch let failure as ManifestHookRunner.HookFailure {
                throw failure.rpcError
            }
        }

        let hook: FaberManifest.Command?
        let allowTargetHook: Bool
        switch action {
        case 1: throw JSONRPCError.invalid("Unknown target fixture.")
        case 2:
            hook = target.build
            allowTargetHook = false
        case 3:
            hook = target.install
            allowTargetHook = false
        case 5:
            hook = fixture?.seed
            allowTargetHook = true
        case 4:
            // Stopping the VM or the host process is not an app-level kill.
            throw JSONRPCError.offline("The target driver does not support isolated app termination.")
        case 6, 7:
            let routes = manifest.routes.filter { $0.value.targets[request.targetId] != nil }
            let chosen: String? = switch faber_route_request_v1(request.routeId != nil, request.op == .launch,
                                                               routes["home"] != nil, routes.count == 1) {
            case 1: request.routeId
            case 2: "home"
            case 3: routes.keys.first
            default: nil
            }
            guard let route = chosen,
                  let binding = routes[route]?.targets[request.targetId] else {
                throw JSONRPCError.invalid("Specify a declared route for this target.")
            }
            let sessions = try ledger.sessions(targetId: request.targetId, platform: target.platform).filter {
                guard let path = $0.manifestPath else { return false }
                return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == file.path
            }
            guard sessions.count == 1, let session = sessions.first else {
                throw JSONRPCError.offline("Expected one active session for this manifest and target.")
            }
            if action == 6 {
                guard Self.supportsCustomLaunchArgs(platform: target.platform) else {
                    throw JSONRPCError.offline("The \(target.platform.rawValue) target driver does not support custom launch arguments.")
                }
                let launchArgs: [String]
                do {
                    launchArgs = try RuntimeInputSanitizer.validateLaunchArguments(target.launchArgs ?? [])
                } catch {
                    throw JSONRPCError.invalid("Launch arguments must not contain NUL bytes.")
                }
                if launchTarget == nil && !(runtime is RuntimeSessions) {
                    throw JSONRPCError.offline("The target driver does not support custom launch arguments.")
                }
                // Run pre-launch seed hook before starting/attaching the target process.
                if request.op == .launch, let seedHook = fixture?.seed {
                    let seedData = request.fixture.flatMap { binding.fixtures?[$0]?.seedData }
                    let seedCode = try runSeed(seedHook, seedData: seedData, session: session)
                    if seedCode != 0 {
                        return receipt("manifest.seed", seedCode, "Command failed.")
                    }
                }
                if let launchTarget {
                    try launchTarget(target, session, launchArgs)
                } else if let sessionsRuntime = runtime as? RuntimeSessions {
                    try sessionsRuntime.launchTarget(target, session: session, launchArgs: launchArgs)
                }
            } else if request.op == .launch, let seedHook = fixture?.seed {
                let seedData = request.fixture.flatMap { binding.fixtures?[$0]?.seedData }
                let seedCode = try runSeed(seedHook, seedData: seedData, session: session)
                if seedCode != 0 {
                    return receipt("manifest.seed", seedCode, "Command failed.")
                }
            }
            var fields: [String: JSONValue] = ["session": .string(session.session), "routeId": .string(route)]
            fields["fixture"] = request.fixture.map(JSONValue.string)
            let (observation, _, unverified, _) = try applyTarget(fields, session: session.session)
            let observed = observation.routeObserved
            switch faber_route_observed_v1(unverified.isEmpty, observation.isGradable,
                observed?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                observed == route || observed == binding.open) {
            case 0: return receipt("target.set", 0, "Verified the declared route.", effect: "verified")
            case 1: return receipt("target.set", 1, "The observed route did not match the request.", effect: "failed")
            default: return receipt("target.set", 3, "Dispatched the route but could not verify it.", effect: "unverified")
            }
        default: throw JSONRPCError.invalid("Invalid app operation.")
        }

        guard let hook else { throw JSONRPCError.invalid("No matching command declared in the manifest.") }
        if allowTargetHook {
            let matchingSession: SQLiteLedger.Session?
            if hook.on == .target {
                let sessions = try ledger.sessions(targetId: request.targetId, platform: target.platform).filter {
                    guard let path = $0.manifestPath else { return false }
                    return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == file.path
                }
                guard sessions.count == 1, let sole = sessions.first else {
                    throw JSONRPCError.offline("Expected one active session for this manifest and target.")
                }
                matchingSession = sole
            } else {
                matchingSession = nil
            }
            let code = try runSeed(hook, seedData: nil, session: matchingSession)
            return receipt("manifest." + request.op.rawValue, code, code == 0 ? "Command completed." : "Command failed.")
        }
        let command: RuntimeCommandSpec
        switch ManifestHookRunner.validate(hook: hook, root: root, allowTarget: false) {
        case .success(let spec): command = spec
        case .failure(let failure): throw failure.rpcError
        }
        let code = try execute(command, hook.timeoutMs)
        // The manifest can contain private arguments. Keep them and tool output out of the wire receipt.
        return receipt("manifest." + request.op.rawValue, code, code == 0 ? "Command completed." : "Command failed.")
    }
}
