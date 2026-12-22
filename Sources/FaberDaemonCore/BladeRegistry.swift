import CryptoKit
import FaberProtocol
import FaberRust
import Foundation

public struct RegisteredBlade: Sendable {
    public let manifest: BladeManifestV1
    public let directory: URL
    public let executableDigest: String?
    public let trusted: Bool
    public let origin: String // "builtin" | "user" | "project"
}

public enum BladeRegistryError: Error, LocalizedError {
    case notFound(String)
    case untrusted(String)
    case timeout(String)
    case processFailed(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id): "Blade '\(id)' not found."
        case .untrusted(let id): "Project blade '\(id)' is not pinned in ~/.faber/trusted-blades.json."
        case .timeout(let id): "Blade '\(id)' timed out."
        case .processFailed(let msg): "Blade execution failed: \(msg)"
        case .invalidResponse(let msg): "Invalid blade response: \(msg)"
        }
    }
}

/// Discovers built-in, user (`~/.config/faber/blades/`), and opt-in trusted project blades
/// (`faber-review.yaml`), and runs them out-of-process over sanitized stdio JSON-RPC.
public struct BladeRegistry: Sendable {
    public let repoRoot: URL?
    public let trustStoreURL: URL

    public init(repoRoot: URL? = nil, trustStoreURL: URL? = nil) {
        self.repoRoot = repoRoot ?? Self.detectBuiltInRepoRoot()
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.trustStoreURL = trustStoreURL ?? home.appendingPathComponent(".faber/trusted-blades.json")
    }

    public static func detectBuiltInRepoRoot() -> URL? {
        // 1. Explicit env override
        if let env = ProcessInfo.processInfo.environment["FABER_REPO_ROOT"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("conformance/blades").path) {
                return url
            }
        }
        // 2. Installed share directory next to executable or ~/.local/share/faber
        let home = FileManager.default.homeDirectoryForCurrentUser
        let share = home.appendingPathComponent(".local/share/faber", isDirectory: true)
        if FileManager.default.fileExists(atPath: share.appendingPathComponent("conformance/blades").path) {
            return share
        }
        // 3. App bundle Resources
        if let res = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: res.appendingPathComponent("conformance/blades").path) {
            return res
        }
        // 4. Current working directory (dev / swift test)
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        if FileManager.default.fileExists(atPath: cwd.appendingPathComponent("conformance/blades").path) {
            return cwd
        }
        // 5. Walk up from #filePath (swift test fallback)
        var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 {
            if FileManager.default.fileExists(atPath: cursor.appendingPathComponent("conformance/blades").path) {
                return cursor
            }
            cursor.deleteLastPathComponent()
        }
        return nil
    }

    public func discover(projectRoot: URL? = nil) -> [RegisteredBlade] {
        var blades: [RegisteredBlade] = []
        let fm = FileManager.default
        let trustPins = loadTrustPins()

        // 1. Built-in blades under conformance/blades/<dir>/blade.json
        if let root = repoRoot {
            let dir = root.appendingPathComponent("conformance/blades", isDirectory: true)
            if let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    let manifestURL = child.appendingPathComponent("blade.json")
                    if let blade = loadBlade(manifestURL: manifestURL, origin: "builtin", trustPins: trustPins, baseRoot: root) {
                        blades.append(blade)
                    }
                }
            }
        }

        // 2. User blades under ~/.config/faber/blades/<id>/blade.json
        let userDir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".config/faber/blades", isDirectory: true)
        if let children = try? fm.contentsOfDirectory(at: userDir, includingPropertiesForKeys: nil) {
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let manifestURL = child.appendingPathComponent("blade.json")
                if let blade = loadBlade(manifestURL: manifestURL, origin: "user", trustPins: trustPins, baseRoot: child) {
                    blades.append(blade)
                }
            }
        }

        // 3. Project blades referenced from faber-review.yaml (require explicit SHA-256 trust pin!)
        if let proj = projectRoot {
            let sidecar = proj.appendingPathComponent("faber-review.yaml")
            if let text = try? String(contentsOf: sidecar, encoding: .utf8) {
                for relPath in Self.extractManifestPaths(from: text) {
                    let manifestURL = proj.appendingPathComponent(relPath).standardizedFileURL
                    guard manifestURL.path.hasPrefix(proj.standardizedFileURL.path) else { continue }
                    if let blade = loadBlade(manifestURL: manifestURL, origin: "project", trustPins: trustPins, baseRoot: proj) {
                        blades.append(blade)
                    }
                }
            }
        }

        return blades.sorted {
            if $0.manifest.match.priority != $1.manifest.match.priority {
                return $0.manifest.match.priority > $1.manifest.match.priority
            }
            return $0.manifest.id < $1.manifest.id
        }
    }

    private func loadBlade(
        manifestURL: URL,
        origin: String,
        trustPins: [String: String],
        baseRoot: URL
    ) -> RegisteredBlade? {
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(BladeManifestV1.self, from: data) else {
            return nil
        }
        let dir = manifestURL.deletingLastPathComponent()
        var digest: String?
        if let cmd = manifest.transport.command, let script = cmd.last {
            let candidate = script.hasPrefix("/") ? URL(fileURLWithPath: script) : baseRoot.appendingPathComponent(script)
            let fallback = dir.appendingPathComponent(URL(fileURLWithPath: script).lastPathComponent)
            let target = FileManager.default.fileExists(atPath: candidate.path) ? candidate : fallback
            if let bytes = try? Data(contentsOf: target) {
                digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            }
        }
        let trusted: Bool
        if origin == "builtin" {
            trusted = true
        } else if let digest, let pinned = trustPins[manifest.id] {
            trusted = (pinned == digest)
        } else {
            trusted = false
        }
        return RegisteredBlade(manifest: manifest, directory: dir, executableDigest: digest, trusted: trusted, origin: origin)
    }

    private func loadTrustPins() -> [String: String] {
        guard let data = try? Data(contentsOf: trustStoreURL),
              let obj = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return obj
    }

    private static func extractManifestPaths(from yaml: String) -> [String] {
        yaml.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("manifestPath:") else { return nil }
            let val = line.dropFirst("manifestPath:".count)
                .trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return val.isEmpty || val.contains("..") ? nil : val
        }
    }

    /// Selects the highest-priority trusted blade matching `artifactURL`.
    public func match(artifactURL: URL, projectRoot: URL? = nil) -> (RegisteredBlade, String)? {
        let candidates = discover(projectRoot: projectRoot)
        var best: (RegisteredBlade, Int, String)?
        for blade in candidates where blade.trusted {
            guard let res = try? invoke(blade: blade, method: "match", params: ["path": .string(artifactURL.path)]),
                  case .bool(true) = res["matches"] else {
                continue
            }
            let conf: Int
            switch res["confidence"] {
            case .integer(let n): conf = Int(n)
            case .unsigned(let n): conf = Int(n)
            case .number(let n): conf = Int(n)
            default: conf = 0
            }
            let mediaType: String
            if case .string(let s) = res["mediaType"] { mediaType = s } else { mediaType = "application/octet-stream" }
            if let cur = best {
                if conf > cur.1 || (conf == cur.1 && blade.manifest.match.priority > cur.0.manifest.match.priority) {
                    best = (blade, conf, mediaType)
                }
            } else {
                best = (blade, conf, mediaType)
            }
        }
        return best.map { ($0.0, $0.2) }
    }

    /// Invokes a single JSON-RPC 2.0 method on an isolated blade subprocess with sanitized env & timeout.
    public func invoke(
        blade: RegisteredBlade,
        method: String,
        params: [String: JSONValue]
    ) throws -> [String: JSONValue] {
        guard blade.trusted else { throw BladeRegistryError.untrusted(blade.manifest.id) }
        guard let cmd = blade.manifest.transport.command, !cmd.isEmpty else {
            throw BladeRegistryError.invalidResponse("Blade '\(blade.manifest.id)' has no transport command.")
        }
        let workRoot = blade.origin == "builtin" ? (repoRoot ?? blade.directory) : blade.directory
        let proc = Process()
        let exe = cmd[0]
        if exe.hasPrefix("/") {
            proc.executableURL = URL(fileURLWithPath: exe)
            proc.arguments = Array(cmd.dropFirst())
        } else {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            proc.arguments = cmd
        }
        proc.currentDirectoryURL = workRoot
        // Minimal sanitized environment (zero secrets leaked to third-party or plugin blades!).
        proc.environment = [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]
        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let reqObj: JSONValue = .object([
            "jsonrpc": .string("2.0"),
            "id": .number(1),
            "method": .string(method),
            "params": .object(params),
        ])
        let payload = try JSONEncoder().encode(reqObj) + Data([0x0A])

        let done = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in done.signal() }
        try proc.run()
        inPipe.fileHandleForWriting.write(payload)
        try? inPipe.fileHandleForWriting.close()

        let timeoutSec = Double(blade.manifest.transport.timeoutMs ?? 10_000) / 1000.0
        if done.wait(timeout: .now() + timeoutSec) == .timedOut {
            proc.terminate()
            _ = done.wait(timeout: .now() + 1.0)
            throw BladeRegistryError.timeout(blade.manifest.id)
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        guard proc.terminationStatus == 0 else {
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw BladeRegistryError.processFailed(errText.isEmpty ? "exit \(proc.terminationStatus)" : errText)
        }
        guard let firstLine = String(data: outData, encoding: .utf8)?.split(whereSeparator: \.isNewline).first,
              let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(firstLine.utf8)),
              case .object(let envelope) = decoded else {
            throw BladeRegistryError.invalidResponse("Empty or non-JSON response from '\(blade.manifest.id)'.")
        }
        if case .object(let errObj) = envelope["error"] {
            let msg: String
            if case .string(let s) = errObj["message"] { msg = s } else { msg = "RPC error" }
            throw BladeRegistryError.processFailed(msg)
        }
        guard case .object(let result) = envelope["result"] else {
            throw BladeRegistryError.invalidResponse("Missing 'result' object from '\(blade.manifest.id)'.")
        }
        return result
    }
}
