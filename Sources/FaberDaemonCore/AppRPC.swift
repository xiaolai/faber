#if !FABER_APP_STORE
import Darwin
import FaberProtocol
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
              !request.manifestPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              request.routeId == nil || [.route, .launch].contains(request.op),
              request.fixture == nil || [.route, .launch, .seed].contains(request.op),
              !request.manifestPath.utf8.contains(0) else { throw JSONRPCError.invalid("Invalid app operation.") }
        let file = URL(fileURLWithPath: request.manifestPath).resolvingSymlinksInPath()
        guard let manifest = try? FaberManifest.load(from: file),
              let target = manifest.targets[request.targetId] else {
            throw JSONRPCError.invalid("Expected a readable Faber manifest and a declared target.")
        }
        let fixture = request.fixture.flatMap { manifest.fixtures[$0]?[request.targetId] }
        guard request.fixture == nil || fixture != nil else { throw JSONRPCError.invalid("Unknown target fixture.") }

        func receipt(_ command: String, _ code: Int32, _ detail: String, effect: String? = nil) -> JSONValue {
            var fields: [String: JSONValue] = ["ok": .bool(code == 0), "commands": .array([.string(command)]),
                                                "exitCode": .integer(Int64(code)), "detail": .string(detail)]
            fields["effect"] = effect.map(JSONValue.string)
            return .object(fields)
        }
        let hook: FaberManifest.Command?
        switch request.op {
        case .build: hook = target.build
        case .install: hook = target.install
        case .seed: hook = fixture?.seed
        case .kill:
            // Stopping the VM or the host process is not an app-level kill.
            throw JSONRPCError.offline("The target driver does not support isolated app termination.")
        case .launch, .route:
            let routes = manifest.routes.filter { $0.value.targets[request.targetId] != nil }
            let fallback = routes["home"] != nil ? "home" : (routes.count == 1 ? routes.keys.first : nil)
            guard let route = request.routeId ?? (request.op == .launch ? fallback : nil),
                  let binding = routes[route]?.targets[request.targetId] else {
                throw JSONRPCError.invalid("Specify a declared route for this target.")
            }
            if request.op == .launch, target.launchArgs?.isEmpty == false {
                throw JSONRPCError.offline("The target driver does not support custom launch arguments.")
            }
            let sessions = try ledger.sessions(targetId: request.targetId, platform: target.platform).filter {
                guard let path = $0.manifestPath else { return false }
                return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == file.path
            }
            guard sessions.count == 1, let session = sessions.first else {
                throw JSONRPCError.offline("Expected one active session for this manifest and target.")
            }
            var fields: [String: JSONValue] = ["session": .string(session.session), "routeId": .string(route)]
            fields["fixture"] = request.fixture.map(JSONValue.string)
            let (observation, _, unverified, _) = try applyTarget(fields, session: session.session)
            guard unverified.isEmpty, observation.isGradable, let observed = observation.routeObserved,
                  !observed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return receipt("target.set", 3, "Dispatched the route but could not verify it.", effect: "unverified")
            }
            guard observed == route || observed == binding.open else {
                return receipt("target.set", 1, "The observed route did not match the request.", effect: "failed")
            }
            return receipt("target.set", 0, "Verified the declared route.", effect: "verified")
        }

        guard let hook else { throw JSONRPCError.invalid("No matching command declared in the manifest.") }
        guard hook.on == .build else {
            throw JSONRPCError.offline("The target driver does not support target-side commands.")
        }
        let root = file.deletingLastPathComponent()
        let cwd = hook.cwd ?? "."
        let directory = root.appendingPathComponent(cwd).standardizedFileURL.resolvingSymlinksInPath()
        guard !cwd.hasPrefix("/"), !cwd.utf8.contains(0), directory.pathComponents.starts(with: root.pathComponents),
              (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw JSONRPCError.invalid("The command working directory must be inside the project.")
        }
        guard let executable = hook.argv.first, !executable.contains("="), !hook.argv.contains(where: { $0.utf8.contains(0) }),
              (1...3_600_000).contains(hook.timeoutMs) else {
            throw JSONRPCError.invalid("Expected a valid executable, argv and a timeout of at most one hour.")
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
        let home = FileManager.default.homeDirectoryForCurrentUser.path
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
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() }
        catch { throw JSONRPCError.offline("Could not start the declared build command.") }
        if done.wait(timeout: .now() + .milliseconds(timeoutMs)) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + .seconds(1)) == .timedOut, process.isRunning {
                _ = Darwin.kill(process.processIdentifier, SIGKILL)
            }
            throw JSONRPCError.offline("The declared command exceeded its timeout.")
        }
        return process.terminationStatus
    }
}
#endif
