import Darwin
import FaberProtocol
import FaberRust
import FaberRuntime
import Foundation

extension DaemonRouter {
    private struct AppRequest: Decodable {
        enum Operation: String, Decodable { case build, install, launch, kill, seed, route }
        let op: Operation
        let manifestPath, targetId: String
        let routeId, fixture: String?
    }

    func app(_ value: JSONValue, execute: (RuntimeCommandSpec, Int) throws -> Int32 = runBuildHook) throws -> JSONValue {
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

        func receipt(_ command: String, _ code: Int32, _ detail: String, effect: String? = nil) -> JSONValue {
            var fields: [String: JSONValue] = ["ok": .bool(code == 0), "commands": .array([.string(command)]),
                                                "exitCode": .integer(Int64(code)), "detail": .string(detail)]
            fields["effect"] = effect.map(JSONValue.string)
            return .object(fields)
        }
        let hook: FaberManifest.Command?
        switch action {
        case 1: throw JSONRPCError.invalid("Unknown target fixture.")
        case 2: hook = target.build
        case 3: hook = target.install
        case 5: hook = fixture?.seed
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
            if action == 6 {
                throw JSONRPCError.offline("The target driver does not support custom launch arguments.")
            }
            let sessions = try ledger.sessions(targetId: request.targetId, platform: target.platform).filter {
                guard let path = $0.manifestPath else { return false }
                return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == file.path
            }
            guard plan(only: sessions.count == 1) == 7, let session = sessions.first else {
                throw JSONRPCError.offline("Expected one active session for this manifest and target.")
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
        let root = file.deletingLastPathComponent()
        let cwd = hook.cwd ?? "."
        let directory = root.appendingPathComponent(cwd).standardizedFileURL.resolvingSymlinksInPath()
        let executable = hook.argv.first ?? ""
        switch faber_build_hook_v1(hook.on == .build, !cwd.hasPrefix("/") && !cwd.utf8.contains(0),
            directory.pathComponents.starts(with: root.pathComponents),
            (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
            !executable.isEmpty && !executable.contains("=") && !hook.argv.contains(where: { $0.utf8.contains(0) }),
            (1...3_600_000).contains(hook.timeoutMs)) {
        case 0: break
        case 1: throw JSONRPCError.offline("The target driver does not support target-side commands.")
        case 2: throw JSONRPCError.invalid("The command working directory must be inside the project.")
        default: throw JSONRPCError.invalid("Expected a valid executable, argv and a timeout of at most one hour.")
        }
        let command = RuntimeCommandSpec(executable: executable, arguments: Array(hook.argv.dropFirst()),
                                         workingDirectory: directory.path)
        let code = try execute(command, hook.timeoutMs)
        // The manifest can contain private arguments. Keep them and tool output out of the wire receipt.
        return receipt("manifest." + request.op.rawValue, code, code == 0 ? "Command completed." : "Command failed.")
    }

    private static func runBuildHook(_ command: RuntimeCommandSpec, timeoutMs: Int) throws -> Int32 {
        let process = Process()
        process.currentDirectoryURL = command.workingDirectory.map { URL(fileURLWithPath: $0) }
        let home = FaberEnvironment.systemHomeDirectory.path
        let paths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let candidates = command.executable.contains("/")
            ? [URL(fileURLWithPath: command.executable, relativeTo: process.currentDirectoryURL).absoluteURL]
            : paths.map { URL(fileURLWithPath: $0).appendingPathComponent(command.executable) }
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw JSONRPCError.offline("The declared build tool is unavailable.")
        }
        process.executableURL = executable
        process.arguments = command.arguments
        process.environment = ["HOME": home, "PATH": paths.joined(separator: ":")]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderrTail = BoundedStderrTail(maxBytes: 2048)
        process.standardError = stderrTail.pipe
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() }
        catch {
            stderrTail.cancelBeforeStart()
            throw JSONRPCError.offline("Could not start the declared build command.")
        }
        stderrTail.startDraining()
        if done.wait(timeout: .now() + .milliseconds(timeoutMs)) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + .seconds(1)) == .timedOut, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
            if let tail = stderrTail.finishRedacted() {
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
        let status = process.terminationStatus
        if status != 0, let tail = stderrTail.finishRedacted() {
            FaberErrorLog.log(
                level: .error,
                source: .daemon,
                component: "app.buildHook",
                errorCode: "BUILD_HOOK_EXIT_\(status)",
                message: "Build hook '\(executable.lastPathComponent)' exited \(status): \(tail)"
            )
        } else {
            _ = stderrTail.finishRedacted(waitTimeout: .milliseconds(50))
        }
        return status
    }
}
