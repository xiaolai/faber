import Darwin
import FaberProtocol
import Foundation

/// Inputs required to construct a sandboxed blade worker launch invocation.
public struct BladeSandboxConfig: Sendable {
    public let bladeId: String
    public let bladeDirectory: URL
    public let command: [String]
    public let permissions: BladeManifestV1.Permissions
    public let mailboxDirectory: URL?
    public let trustedBladesURL: URL
    /// When non-nil, only the resolved interpreter plus these resolved paths may be executed.
    /// When nil and `permissions.exec == true`, `SeatbeltSandboxRunner.buildProfile` fails closed.
    /// When `permissions.exec == false`, `process-fork` is always denied and only the resolved interpreter may exec.
    public let allowedExecPaths: [String]?
    /// Optional explicit read-only file paths granted strictly for built-in runtime imports (e.g. `protocol.py`).
    public let additionalReadPaths: [String]
    /// Optional literal directories granted `file-read-data` (directory listing only, e.g. `cwd` for `os.getcwd()` and Python package `FileFinder`).
    public let additionalReadDataLiterals: [String]

    public init(
        bladeId: String,
        bladeDirectory: URL,
        command: [String],
        permissions: BladeManifestV1.Permissions,
        mailboxDirectory: URL?,
        trustedBladesURL: URL,
        allowedExecPaths: [String]?,
        additionalReadPaths: [String] = [],
        additionalReadDataLiterals: [String] = []
    ) {
        self.bladeId = bladeId
        self.bladeDirectory = bladeDirectory
        self.command = command
        self.permissions = permissions
        self.mailboxDirectory = mailboxDirectory
        self.trustedBladesURL = trustedBladesURL
        self.allowedExecPaths = allowedExecPaths
        self.additionalReadPaths = additionalReadPaths
        self.additionalReadDataLiterals = additionalReadDataLiterals
    }
}

/// Prepared executable launch specification returned by `BladeSandboxRunner`.
public struct BladeSandboxedCommand: Sendable {
    public let executableURL: URL
    public let arguments: [String]
    public let resolvedCommandExecutable: String
    public let profile: String?
}

public enum BladeSandboxError: Error, LocalizedError, Equatable, Sendable {
    case invalidPath(String)
    case executableNotFound(String)
    case invalidPermission(String)
    case sandboxUnavailable(String)
    case stagingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let detail): "Unsafe sandbox path: \(detail)"
        case .executableNotFound(let exe): "Unable to resolve blade executable '\(exe)' host-side."
        case .invalidPermission(let fs): "Unsupported blade fs permission '\(fs)'."
        case .sandboxUnavailable(let detail): "OS sandbox unavailable: \(detail)"
        case .stagingFailed(let detail): "Packet mailbox staging failed: \(detail)"
        }
    }
}

/// Protocol seam wrapping the OS sandbox mechanism so future Apple Seatbelt changes swap one runner.
public protocol BladeSandboxRunner: Sendable {
    var isAvailable: Bool { get }
    func wrap(config: BladeSandboxConfig) throws -> BladeSandboxedCommand
}

/// macOS Seatbelt (`/usr/bin/sandbox-exec`) implementation enforcing blade manifest permissions.
public struct SeatbeltSandboxRunner: BladeSandboxRunner {
    public static let sandboxExecPath = "/usr/bin/sandbox-exec"
    private static let defaultSearchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    static let applePythonShimPaths: Set<String> = ["/usr/bin/python3"]

    public init() {}

    public var isAvailable: Bool {
        FileManager.default.isExecutableFile(atPath: Self.sandboxExecPath)
    }

    public func wrap(config: BladeSandboxConfig) throws -> BladeSandboxedCommand {
        guard isAvailable else {
            throw BladeSandboxError.sandboxUnavailable("\(Self.sandboxExecPath) is missing or not executable.")
        }
        guard config.permissions.fs == "read-packet-only" || config.permissions.fs == "none" else {
            throw BladeSandboxError.invalidPermission(config.permissions.fs)
        }
        guard let rawExe = config.command.first, !rawExe.isEmpty else {
            throw BladeSandboxError.executableNotFound("")
        }
        // Resolve cmd[0] host-side via PATH + realpath — NEVER execute /usr/bin/env or Apple's xcrun shim inside the sandbox!
        let rawResolved = try Self.resolveExecutable(rawExe)
        let resolvedExe = Self.unwrapApplePythonShim(rawResolved)
        let profile = try Self.buildProfile(config: config, resolvedExe: resolvedExe)
        let args = ["-p", profile, resolvedExe] + Array(config.command.dropFirst())
        return BladeSandboxedCommand(
            executableURL: URL(fileURLWithPath: Self.sandboxExecPath),
            arguments: args,
            resolvedCommandExecutable: resolvedExe,
            profile: profile
        )
    }

    public static func escapeSBPL(_ value: String) throws -> String {
        guard !value.isEmpty else {
            throw BladeSandboxError.invalidPath("empty path")
        }
        for scalar in value.unicodeScalars {
            if scalar.value == 0 || scalar.value == 0x0A || scalar.value == 0x0D {
                throw BladeSandboxError.invalidPath("path contains NUL or newline control character")
            }
        }
        guard value.data(using: .utf8) != nil else {
            throw BladeSandboxError.invalidPath("path is not valid UTF-8")
        }
        var out = ""
        out.reserveCapacity(value.count)
        for ch in value {
            if ch == "\\" {
                out.append("\\\\")
            } else if ch == "\"" {
                out.append("\\\"")
            } else {
                out.append(ch)
            }
        }
        return out
    }

    static func unwrapApplePythonShim(_ resolvedExe: String) -> String {
        guard applePythonShimPaths.contains(resolvedExe) else { return resolvedExe }
        let fm = FileManager.default
        let candidates = [
            "/Applications/Xcode.app/Contents/Developer/usr/bin/python3",
            "/Library/Developer/CommandLineTools/usr/bin/python3",
        ]
        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            return BladeMerkleDigest.realPath(of: candidate) ?? candidate
        }
        return resolvedExe
    }

    public static func resolveExecutable(_ raw: String, searchPath: String? = nil) throws -> String {
        try resolveExecutable(
            raw,
            searchPath: searchPath,
            environmentPath: ProcessInfo.processInfo.environment["PATH"],
            fallbackSearchPath: defaultSearchPath,
            shimPaths: applePythonShimPaths
        )
    }

    static func resolveExecutable(
        _ raw: String,
        searchPath: String? = nil,
        environmentPath: String?,
        fallbackSearchPath: String = defaultSearchPath,
        shimPaths: Set<String> = applePythonShimPaths
    ) throws -> String {
        let fm = FileManager.default
        let candidates: [String]
        let preferNonShimPython = (raw == "python3")
        if raw.contains("/") {
            candidates = [raw]
        } else {
            var seenDirs: Set<String> = []
            let pathList = [searchPath, environmentPath, fallbackSearchPath]
                .compactMap { $0 }
                .joined(separator: ":")
                .split(separator: ":")
                .map(String.init)
                .filter { !$0.isEmpty && seenDirs.insert($0).inserted }
            candidates = pathList.map { dir in
                dir.hasSuffix("/") ? "\(dir)\(raw)" : "\(dir)/\(raw)"
            }
        }
        var firstShimMatch: String?
        for candidate in candidates where fm.isExecutableFile(atPath: candidate) {
            let resolved = BladeMerkleDigest.realPath(of: candidate) ?? candidate
            if preferNonShimPython && (shimPaths.contains(candidate) || shimPaths.contains(resolved)) {
                if firstShimMatch == nil {
                    firstShimMatch = resolved
                }
                continue
            }
            return resolved
        }
        if let firstShimMatch {
            return firstShimMatch
        }
        throw BladeSandboxError.executableNotFound(raw)
    }

    public static func buildProfile(config: BladeSandboxConfig, resolvedExe: String) throws -> String {
        let bladeDirReal = BladeMerkleDigest.realPath(of: config.bladeDirectory.path) ?? config.bladeDirectory.standardizedFileURL.path
        let trustedReal = BladeMerkleDigest.realPath(of: config.trustedBladesURL.path) ?? config.trustedBladesURL.standardizedFileURL.path
        let trustedDirReal = BladeMerkleDigest.realPath(of: config.trustedBladesURL.deletingLastPathComponent().path)
            ?? config.trustedBladesURL.deletingLastPathComponent().standardizedFileURL.path
        let homeReal = BladeMerkleDigest.realPath(of: FaberEnvironment.systemHomeDirectory.path)
            ?? FaberEnvironment.systemHomeDirectory.path

        var lines: [String] = [
            "(version 1)",
            "(deny default)",
            "(import \"system.sb\")",
            "(allow sysctl-read)",
            "(allow mach-lookup (global-name \"com.apple.system.logger\"))",
            "(allow file-read* (literal \"/dev/null\") (literal \"/dev/urandom\") (literal \"/dev/random\") (literal \"/dev/dtracehelper\"))",
            "(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))",
            // Narrow read-only system runtime libraries needed for Python/Node/Ruby dynamic loading.
            "(allow file-read* (subpath \"/usr/lib\") (subpath \"/usr/share\") (subpath \"/System/Library\") (subpath \"/System/Volumes/Preboot/Cryptexes\") (subpath \"/Library/Apple\") (subpath \"/usr/bin\"))",
            "(allow file-read-metadata (literal \"/\") (literal \"/private\") (literal \"/var\") (literal \"/private/var\") (literal \"/tmp\") (literal \"/private/tmp\") (literal \"/opt\") (literal \"/Library\") (literal \"/System\") (literal \"/usr\") (literal \"/bin\") (subpath \"/usr/lib\") (subpath \"/usr/share\") (subpath \"/System/Library\") (subpath \"/System/Volumes/Preboot/Cryptexes\") (subpath \"/Library/Apple\") (subpath \"/usr/bin\"))",
        ]
        var metadataAncestors: Set<String> = []
        func recordMetadataAncestors(_ path: String) {
            // Preserve canonical /private/tmp and /private/var prefixes — URL.standardizedFileURL
            // collapses /private/tmp -> /tmp on macOS, which Seatbelt literal rules will not match.
            var cursor = path
            while cursor.count > 1 && cursor.hasSuffix("/") {
                cursor.removeLast()
            }
            while cursor.count > 1 {
                if !metadataAncestors.insert(cursor).inserted { break }
                guard let slash = cursor.lastIndex(of: "/") else { break }
                let parent = slash == cursor.startIndex ? "/" : String(cursor[..<slash])
                if parent == cursor { break }
                cursor = parent
            }
        }
        recordMetadataAncestors(resolvedExe)
        recordMetadataAncestors(bladeDirReal)
        if let mailbox = config.mailboxDirectory {
            recordMetadataAncestors(BladeMerkleDigest.realPath(of: mailbox.path) ?? mailbox.standardizedFileURL.path)
        }
        for extra in config.additionalReadPaths {
            recordMetadataAncestors(BladeMerkleDigest.realPath(of: extra) ?? extra)
        }
        for dirLiteral in config.additionalReadDataLiterals {
            recordMetadataAncestors(BladeMerkleDigest.realPath(of: dirLiteral) ?? dirLiteral)
        }
        if FileManager.default.fileExists(atPath: "/Applications/Xcode.app/Contents/Developer/usr/lib") {
            lines.append("(allow file-read* (subpath \"/Applications/Xcode.app/Contents/Developer/usr/lib\"))")
            recordMetadataAncestors("/Applications/Xcode.app/Contents/Developer/usr/lib")
        }

        // Grant read-only access strictly to the resolved interpreter's runtime prefix (e.g. Homebrew Cellar, uv cpython, Python3.framework).
        var runtimeRoots: Set<String> = []
        let exeURL = URL(fileURLWithPath: resolvedExe)
        let prefixURL = exeURL.deletingLastPathComponent().deletingLastPathComponent()
        if isSafeRuntimePrefix(prefixURL.path) {
            runtimeRoots.insert(prefixURL.path)
        }
        // Also support Python symlinked framework layout (.../Versions/3.x/Resources/Python.app/Contents/MacOS/Python).
        if resolvedExe.contains(".framework/Versions/") {
            let comps = resolvedExe.split(separator: "/", omittingEmptySubsequences: false)
            if let vIdx = comps.firstIndex(of: "Versions"), vIdx + 1 < comps.count {
                let fwVersion = comps[0...(vIdx + 1)].joined(separator: "/")
                if isSafeRuntimePrefix(fwVersion) {
                    runtimeRoots.insert(fwVersion)
                }
            }
        }
        let escapedExe = try escapeSBPL(resolvedExe)
        lines.append("(allow file-read* (literal \"\(escapedExe)\"))")
        for root in runtimeRoots.sorted() {
            let escaped = try escapeSBPL(root)
            lines.append("(allow file-read* (subpath \"\(escaped)\"))")
        }
        // Homebrew Cellar executables (e.g. /opt/homebrew/bin/node) dynamically link sibling formulae
        // under <brewPrefix>/opt/*/lib/*.dylib -> <brewPrefix>/Cellar/*/*/lib/ outside their own Cellar dir,
        // and OpenSSL initialization reads <brewPrefix>/etc/openssl*/openssl.cnf.
        // Scope strictly to formula lib/ trees (never unrelated Cellar receipts or files).
        for brewPrefix in ["/opt/homebrew", "/usr/local"] {
            if resolvedExe.hasPrefix("\(brewPrefix)/Cellar/") || resolvedExe.hasPrefix("\(brewPrefix)/opt/") {
                let escBrew = try escapeSBPL(brewPrefix)
                lines.append("(allow file-read* (regex #\"^\(escBrew)/opt/[^/]+/lib(/|$)\"))")
                lines.append("(allow file-read* (regex #\"^\(escBrew)/Cellar/[^/]+/[^/]+/lib(/|$)\"))")
                lines.append("(allow file-read-metadata (literal \"\(escBrew)/opt\") (literal \"\(escBrew)/Cellar\"))")
                lines.append("(allow file-read-metadata (regex #\"^\(escBrew)/opt/[^/]+(/lib(/|$))?$\"))")
                lines.append("(allow file-read-metadata (regex #\"^\(escBrew)/Cellar/[^/]+(/|(/[^/]+(/lib(/|$))?)?)?$\"))")
                let etcDir = "\(brewPrefix)/etc"
                if let entries = try? FileManager.default.contentsOfDirectory(atPath: etcDir) {
                    for entry in entries.sorted() where entry == "openssl" || entry.hasPrefix("openssl@") {
                        let cnf = "\(etcDir)/\(entry)/openssl.cnf"
                        if FileManager.default.fileExists(atPath: cnf) {
                            let cnfReal = BladeMerkleDigest.realPath(of: cnf) ?? cnf
                            let escCnf = try escapeSBPL(cnf)
                            lines.append("(allow file-read* (literal \"\(escCnf)\"))")
                            recordMetadataAncestors(cnf)
                            if cnfReal != cnf {
                                let escReal = try escapeSBPL(cnfReal)
                                lines.append("(allow file-read* (literal \"\(escReal)\"))")
                                recordMetadataAncestors(cnfReal)
                            }
                        }
                    }
                }
                break
            }
        }

        // Blade bundle directory read-only grant.
        let escapedBladeDir = try escapeSBPL(bladeDirReal)
        lines.append("(allow file-read* (subpath \"\(escapedBladeDir)\"))")

        // Narrow explicit read-only file grants for built-in shared Python modules.
        for extra in config.additionalReadPaths {
            let extraReal = BladeMerkleDigest.realPath(of: extra) ?? extra
            let escapedExtra = try escapeSBPL(extraReal)
            lines.append("(allow file-read* (literal \"\(escapedExtra)\"))")
        }
        // Literal directory listing grants only (e.g. cwd for os.getcwd() & Python FileFinder — zero file contents).
        for dirLiteral in config.additionalReadDataLiterals {
            let dirReal = BladeMerkleDigest.realPath(of: dirLiteral) ?? dirLiteral
            let escapedDir = try escapeSBPL(dirReal)
            lines.append("(allow file-read-data (literal \"\(escapedDir)\"))")
        }

        // Per-worker packet mailbox grant strictly when fs == "read-packet-only".
        if config.permissions.fs == "read-packet-only", let mailbox = config.mailboxDirectory {
            let mailboxReal = BladeMerkleDigest.realPath(of: mailbox.path) ?? mailbox.standardizedFileURL.path
            let escapedMailbox = try escapeSBPL(mailboxReal)
            lines.append("(allow file-read* (subpath \"\(escapedMailbox)\"))")
        }

        // Always allow exec of the resolved interpreter itself (sandbox-exec evaluates profile before execve).
        // On Homebrew/framework Python, bin/python3.x is a thin stub that posix_spawn()s Resources/Python.app/Contents/MacOS/Python.
        var execLiterals: [String] = [resolvedExe]
        if resolvedExe.contains(".framework/Versions/") {
            let comps = resolvedExe.split(separator: "/", omittingEmptySubsequences: false)
            if let vIdx = comps.firstIndex(of: "Versions"), vIdx + 1 < comps.count {
                let fwVersion = comps[0...(vIdx + 1)].joined(separator: "/")
                let appPython = "\(fwVersion)/Resources/Python.app/Contents/MacOS/Python"
                if FileManager.default.isExecutableFile(atPath: appPython) {
                    let appReal = BladeMerkleDigest.realPath(of: appPython) ?? appPython
                    if !execLiterals.contains(appReal) {
                        execLiterals.append(appReal)
                    }
                }
            }
        }
        if config.permissions.exec {
            guard let allowed = config.allowedExecPaths else {
                throw BladeSandboxError.invalidPermission("permissions.exec=true requires an explicit allowedExecPaths allowlist.")
            }
            for path in allowed {
                let real = BladeMerkleDigest.realPath(of: path) ?? path
                if !execLiterals.contains(real) {
                    execLiterals.append(real)
                }
                let escapedRead = try escapeSBPL(real)
                lines.append("(allow file-read* (literal \"\(escapedRead)\"))")
                recordMetadataAncestors(real)
                if real == "/usr/bin/ruby" {
                    lines.append("(allow file-read* (subpath \"/Library/Ruby\"))")
                }
            }
            if !allowed.isEmpty {
                lines.append("(allow process-fork)")
            } else {
                lines.append("(deny process-fork)")
            }
            lines.append("(deny process-exec)")
            for exe in execLiterals {
                let esc = try escapeSBPL(exe)
                lines.append("(allow process-exec (literal \"\(esc)\"))")
                recordMetadataAncestors(exe)
            }
        } else {
            lines.append("(deny process-fork)")
            lines.append("(deny process-exec)")
            for exe in execLiterals {
                let esc = try escapeSBPL(exe)
                lines.append("(allow process-exec (literal \"\(esc)\"))")
                recordMetadataAncestors(exe)
            }
        }
        for ancestor in metadataAncestors.sorted() {
            let esc = try escapeSBPL(ancestor)
            lines.append("(allow file-read-metadata (literal \"\(esc)\"))")
        }

        // Network policy.
        if config.permissions.network {
            lines.append("(allow network*)")
        } else {
            lines.append("(deny network*)")
        }

        // Explicit defense-in-depth denies for system password DBs (system.sb allows them!),
        // sensitive user credentials, and the trust store (last-match wins in Seatbelt).
        let denyLiterals: [String] = [
            "/etc/passwd",
            "/private/etc/passwd",
            "/etc/master.passwd",
            "/private/etc/master.passwd",
            trustedReal,
            "\(trustedDirReal)/trusted-blades.json.lock",
            "\(bladeDirReal)/.env",
        ]
        for lit in denyLiterals {
            let esc = try escapeSBPL(lit)
            lines.append("(deny file-read* (literal \"\(esc)\"))")
        }
        let denySubpaths: [String] = [
            "\(homeReal)/.ssh",
            "\(homeReal)/.aws",
            "\(homeReal)/.gnupg",
            "\(homeReal)/.env",
        ]
        for subpath in denySubpaths {
            let esc = try escapeSBPL(subpath)
            lines.append("(deny file-read* (subpath \"\(esc)\"))")
        }

        return lines.joined(separator: "\n")
    }

    private static func isSafeRuntimePrefix(_ path: String) -> Bool {
        let disallowed: Set<String> = ["/", "/usr", "/usr/local", "/opt", "/opt/homebrew", "/Library", "/System", "/Users", "/var", "/private", "/tmp"]
        guard path.hasPrefix("/"), !disallowed.contains(path) else { return false }
        let parts = path.split(separator: "/")
        return parts.count >= 3
    }

    /// Resolves built-in blade `allowedExecPaths` (strictly the `faber` CLI binary, `faber-conformance` for icon/visual, and `/usr/bin/ruby` for YAML stage mocks).
    public static func resolvedBuiltinAllowedExecPaths(bladeId: String, repoRoot: URL?) -> [String] {
        var paths: [String] = []
        if let faber = findFaberExecutable(repoRoot: repoRoot) {
            paths.append(faber)
        }
        if bladeId == "faber.icon-asset" || bladeId == "faber.ui-visual",
           let conf = findConformanceExecutable(repoRoot: repoRoot) {
            paths.append(conf)
        }
        if bladeId == "faber.stage-mock" && FileManager.default.isExecutableFile(atPath: "/usr/bin/ruby") {
            paths.append("/usr/bin/ruby")
        }
        return paths
    }

    /// Resolves explicit read-only shared conformance module files required by built-in Python blades.
    public static func resolvedBuiltinAdditionalReadPaths(bladeId: String, repoRoot: URL?) -> [String] {
        guard let root = repoRoot else { return [] }
        let fm = FileManager.default
        var candidates = [
            "conformance/__init__.py",
            "conformance/rules.py",
            "conformance/core_adapter.py",
            "conformance/yaml_compat.py",
            "conformance/blades/__init__.py",
            "conformance/blades/protocol.py",
        ]
        if bladeId == "faber.ui-visual" {
            candidates.append("conformance/dhash.py")
            candidates.append("conformance/geometry.py")
        } else if bladeId == "faber.icon-asset" {
            candidates.append(contentsOf: [
                "conformance/asset_gate.py",
                "conformance/analyzers/__init__.py",
                "conformance/analyzers/common.py",
                "conformance/analyzers/arkts_ast.py",
                "conformance/analyzers/csharp_ast.py",
                "conformance/analyzers/kotlin_ast.py",
                "conformance/analyzers/rust_ast.py",
                "conformance/analyzers/swift_ast.py",
                "conformance/analyzers/ts_backend.py",
                "conformance/analyzers/web_ast.py",
                "conformance/analyzers/xaml_ast.py",
            ])
        }
        return candidates.compactMap { rel in
            let url = root.appendingPathComponent(rel)
            return fm.fileExists(atPath: url.path) ? (BladeMerkleDigest.realPath(of: url.path) ?? url.path) : nil
        }
    }

    public static func findConformanceExecutable(repoRoot: URL?) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let root = repoRoot {
            candidates.append(root.appendingPathComponent("core/target/debug/faber-conformance").path)
            candidates.append(root.appendingPathComponent("core/target/release/faber-conformance").path)
            let workersDir = root.appendingPathComponent("core/target/faber-workers")
            if let dirs = try? fm.contentsOfDirectory(at: workersDir, includingPropertiesForKeys: nil) {
                for d in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    candidates.append(d.appendingPathComponent("faber-conformance").path)
                }
            }
            candidates.append(root.appendingPathComponent("faber-conformance").path)
        }
        if let argv0 = ProcessInfo.processInfo.arguments.first {
            let exeDir = URL(fileURLWithPath: argv0).resolvingSymlinksInPath().deletingLastPathComponent()
            candidates.append(exeDir.appendingPathComponent("faber-conformance").path)
            candidates.append(exeDir.deletingLastPathComponent().appendingPathComponent("Helpers/faber-conformance").path)
        }
        for cand in candidates where fm.isExecutableFile(atPath: cand) {
            return BladeMerkleDigest.realPath(of: cand) ?? cand
        }
        return nil
    }

    public static func findFaberExecutable(repoRoot: URL?) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let argv0 = ProcessInfo.processInfo.arguments.first {
            let base = URL(fileURLWithPath: argv0).lastPathComponent
            if base == "faber" || base == "faber-dev" {
                candidates.append(argv0)
            }
        }
        if let root = repoRoot {
            candidates.append(root.appendingPathComponent(".build/out/Products/Debug/faber").path)
            candidates.append(root.appendingPathComponent(".build/debug/faber").path)
            candidates.append(root.appendingPathComponent(".build/release/faber").path)
            candidates.append(root.appendingPathComponent(".build/arm64-apple-macosx/debug/faber").path)
            candidates.append(root.appendingPathComponent(".build/arm64-apple-macosx/release/faber").path)
        }
        candidates.append(FaberEnvironment.systemHomeDirectory.appendingPathComponent(".local/bin/faber").path)
        for cand in candidates where fm.isExecutableFile(atPath: cand) {
            return BladeMerkleDigest.realPath(of: cand) ?? cand
        }
        return try? resolveExecutable("faber")
    }
}

/// Manages per-worker read-only packet mailbox directories (`0o700` dir, `0o400` files)
/// cleaned up automatically on RPC exit and worker eviction.
public enum BladePacketMailbox {
    public static func createWorkerMailbox(bladeId: String, dataDir: URL = FaberEnvironment.current.dataDir) throws -> URL {
        let safeId = bladeId.map { ch -> Character in
            ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == "_" ? ch : "_"
        }
        let base = dataDir.appendingPathComponent("blade-mailbox", isDirectory: true)
        let dir = base.appendingPathComponent("\(String(safeId))-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    /// Stages read-only copies of `path` / `sourcePath` (and nested `fixtureBundle` paths) into `reqDir`
    /// and returns rewritten RPC params pointing solely inside the worker's sandbox mailbox.
    public static func stageRequestParams(
        _ params: [String: JSONValue],
        mailboxDir: URL,
        requestId: Int64,
        maxBytes: UInt64 = BladeMerkleDigest.defaultMaxBytes
    ) throws -> (params: [String: JSONValue], cleanupDir: URL?) {
        let resolvedMailbox = URL(fileURLWithPath: BladeMerkleDigest.realPath(of: mailboxDir.path) ?? mailboxDir.standardizedFileURL.path, isDirectory: true)
        let reqDir = resolvedMailbox.appendingPathComponent("req-\(requestId)-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
        var createdReqDir = false
        var stagedCount = 0
        var totalBytes: UInt64 = 0

        func ensureReqDir() throws {
            if !createdReqDir {
                try FileManager.default.createDirectory(
                    at: reqDir,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                createdReqDir = true
            }
        }

        func stageURL(rawPath: String) throws -> String {
            if rawPath.utf8.contains(0) {
                throw BladeSandboxError.stagingFailed("Refusing to stage path containing NUL byte.")
            }
            guard rawPath.hasPrefix("/") else { return rawPath }
            let srcURL = URL(fileURLWithPath: rawPath).standardizedFileURL
            var st = stat()
            guard lstat(srcURL.path, &st) == 0 else {
                throw BladeSandboxError.stagingFailed("lstat failed on '\(srcURL.lastPathComponent)' (errno=\(errno)).")
            }
            // Never stage symlinks directly from untrusted callers; fail closed if symlinked.
            let rootType = st.st_mode & S_IFMT
            guard rootType != S_IFLNK else {
                throw BladeSandboxError.stagingFailed("Refusing to stage symlink '\(srcURL.lastPathComponent)'.")
            }
            guard rootType == S_IFREG || rootType == S_IFDIR else {
                throw BladeSandboxError.stagingFailed("Unsupported special file '\(srcURL.lastPathComponent)'.")
            }
            guard let srcReal = BladeMerkleDigest.realPath(of: srcURL.path) else {
                throw BladeSandboxError.stagingFailed("Unable to resolve real path for '\(srcURL.lastPathComponent)'.")
            }
            try ensureReqDir()
            stagedCount += 1
            let slotDir = reqDir.appendingPathComponent("p\(stagedCount)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: slotDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let destName = srcURL.lastPathComponent
            let destURL = slotDir.appendingPathComponent(destName)
            var visitedDirs: Set<DirID> = []
            try copyRootReadOnly(
                srcPath: srcReal,
                dstDirPath: slotDir.path,
                dstName: destName,
                expectedType: rootType,
                remainingMaxBytes: &totalBytes,
                maxBytes: maxBytes,
                visitedDirs: &visitedDirs
            )
            return destURL.path
        }

        func rewriteValue(_ value: JSONValue, key: String, depth: Int) throws -> JSONValue {
            if depth > 2 { return value }
            switch value {
            case .string(let s) where key == "path" || key == "sourcePath" || key == "baselinePath" || key == "afterPath":
                return .string(try stageURL(rawPath: s))
            case .object(let obj) where key == "fixtureBundle":
                var out: [String: JSONValue] = [:]
                for (k, v) in obj {
                    if case .string(let s) = v, s.hasPrefix("/") {
                        out[k] = .string(try stageURL(rawPath: s))
                    } else {
                        out[k] = try rewriteValue(v, key: k, depth: depth + 1)
                    }
                }
                return .object(out)
            default:
                return value
            }
        }

        var rewritten: [String: JSONValue] = [:]
        do {
            for (k, v) in params {
                rewritten[k] = try rewriteValue(v, key: k, depth: 0)
            }
        } catch {
            if createdReqDir {
                removeDirectory(reqDir)
            }
            throw error
        }
        return (rewritten, createdReqDir ? reqDir : nil)
    }

    private struct DirID: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    private static func copyRootReadOnly(
        srcPath: String,
        dstDirPath: String,
        dstName: String,
        expectedType: mode_t,
        remainingMaxBytes: inout UInt64,
        maxBytes: UInt64,
        visitedDirs: inout Set<DirID>
    ) throws {
        let dstDirFD = open(dstDirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dstDirFD >= 0 else {
            throw BladeSandboxError.stagingFailed("Unable to open staging slot (errno=\(errno)).")
        }
        defer { close(dstDirFD) }

        if expectedType == S_IFREG {
            let srcFD = open(srcPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard srcFD >= 0 else {
                throw BladeSandboxError.stagingFailed("Unable to safely open '\(dstName)' (errno=\(errno)).")
            }
            defer { close(srcFD) }
            try copyFileDescriptorReadOnly(
                srcFD: srcFD,
                dstDirFD: dstDirFD,
                dstName: dstName,
                remainingMaxBytes: &remainingMaxBytes,
                maxBytes: maxBytes
            )
            return
        }

        let srcDirFD = open(srcPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard srcDirFD >= 0 else {
            throw BladeSandboxError.stagingFailed("Unable to safely open directory '\(dstName)' (errno=\(errno)).")
        }
        defer { close(srcDirFD) }
        guard mkdirat(dstDirFD, dstName, 0o700) == 0 else {
            throw BladeSandboxError.stagingFailed("Failed to create staged directory '\(dstName)' (errno=\(errno)).")
        }
        let childDstFD = openat(dstDirFD, dstName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard childDstFD >= 0 else {
            throw BladeSandboxError.stagingFailed("Failed to open staged directory '\(dstName)' (errno=\(errno)).")
        }
        defer { close(childDstFD) }
        try copyDirectoryReadOnly(
            srcDirFD: srcDirFD,
            dstDirFD: childDstFD,
            remainingMaxBytes: &remainingMaxBytes,
            maxBytes: maxBytes,
            visitedDirs: &visitedDirs
        )
        _ = fchmod(childDstFD, 0o500)
    }

    private static func copyDirectoryReadOnly(
        srcDirFD: Int32,
        dstDirFD: Int32,
        remainingMaxBytes: inout UInt64,
        maxBytes: UInt64,
        visitedDirs: inout Set<DirID>
    ) throws {
        var dirStat = stat()
        guard fstat(srcDirFD, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else {
            throw BladeSandboxError.stagingFailed("Source directory validation failed.")
        }
        let dirID = DirID(dev: dirStat.st_dev, ino: dirStat.st_ino)
        guard visitedDirs.insert(dirID).inserted else {
            throw BladeSandboxError.stagingFailed("Directory cycle detected while staging artifact.")
        }
        defer { visitedDirs.remove(dirID) }

        let dupFD = dup(srcDirFD)
        guard dupFD >= 0 else {
            throw BladeSandboxError.stagingFailed("Failed to duplicate directory descriptor (errno=\(errno)).")
        }
        guard let dirStream = fdopendir(dupFD) else {
            close(dupFD)
            throw BladeSandboxError.stagingFailed("fdopendir failed while staging artifact (errno=\(errno)).")
        }
        defer { closedir(dirStream) }

        var children: [String] = []
        while let entryPtr = readdir(dirStream) {
            let name = withUnsafePointer(to: entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(entryPtr.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            children.append(name)
        }
        children.sort()

        for child in children {
            var cst = stat()
            guard fstatat(srcDirFD, child, &cst, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw BladeSandboxError.stagingFailed("fstatat failed on '\(child)' (errno=\(errno)).")
            }
            let ftype = cst.st_mode & S_IFMT
            switch ftype {
            case S_IFLNK:
                throw BladeSandboxError.stagingFailed("Refusing to stage nested symlink '\(child)'.")
            case S_IFDIR:
                let subSrcFD = openat(srcDirFD, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard subSrcFD >= 0 else {
                    throw BladeSandboxError.stagingFailed("Unable to safely open nested directory '\(child)' (errno=\(errno)).")
                }
                defer { close(subSrcFD) }
                guard mkdirat(dstDirFD, child, 0o700) == 0 else {
                    throw BladeSandboxError.stagingFailed("Failed to create nested directory '\(child)' (errno=\(errno)).")
                }
                let subDstFD = openat(dstDirFD, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard subDstFD >= 0 else {
                    throw BladeSandboxError.stagingFailed("Failed to open staged nested directory '\(child)' (errno=\(errno)).")
                }
                defer { close(subDstFD) }
                try copyDirectoryReadOnly(
                    srcDirFD: subSrcFD,
                    dstDirFD: subDstFD,
                    remainingMaxBytes: &remainingMaxBytes,
                    maxBytes: maxBytes,
                    visitedDirs: &visitedDirs
                )
                _ = fchmod(subDstFD, 0o500)
            case S_IFREG:
                let fileSrcFD = openat(srcDirFD, child, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard fileSrcFD >= 0 else {
                    throw BladeSandboxError.stagingFailed("Unable to safely open '\(child)' (errno=\(errno)).")
                }
                defer { close(fileSrcFD) }
                try copyFileDescriptorReadOnly(
                    srcFD: fileSrcFD,
                    dstDirFD: dstDirFD,
                    dstName: child,
                    remainingMaxBytes: &remainingMaxBytes,
                    maxBytes: maxBytes
                )
            default:
                throw BladeSandboxError.stagingFailed("Unsupported special file inside staged artifact.")
            }
        }
    }

    private static func copyFileDescriptorReadOnly(
        srcFD: Int32,
        dstDirFD: Int32,
        dstName: String,
        remainingMaxBytes: inout UInt64,
        maxBytes: UInt64
    ) throws {
        var fst = stat()
        guard fstat(srcFD, &fst) == 0, (fst.st_mode & S_IFMT) == S_IFREG, fst.st_size >= 0 else {
            throw BladeSandboxError.stagingFailed("Refusing to stage non-regular file '\(dstName)'.")
        }
        let declared = UInt64(fst.st_size)
        guard declared <= maxBytes && remainingMaxBytes <= maxBytes - declared else {
            throw BladeSandboxError.stagingFailed("Staged artifact exceeds \(maxBytes) bytes.")
        }
        let dstFD = openat(dstDirFD, dstName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o400)
        guard dstFD >= 0 else {
            throw BladeSandboxError.stagingFailed("Failed to create staged file '\(dstName)' (errno=\(errno)).")
        }
        defer { close(dstFD) }

        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = Darwin.read(srcFD, &buffer, buffer.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw BladeSandboxError.stagingFailed("Failed reading '\(dstName)' (errno=\(errno)).")
            }
            if n == 0 { break }
            let chunk = UInt64(n)
            guard chunk <= maxBytes && remainingMaxBytes <= maxBytes - chunk else {
                throw BladeSandboxError.stagingFailed("Staged artifact exceeds \(maxBytes) bytes.")
            }
            remainingMaxBytes += chunk
            var written = 0
            while written < n {
                let w = buffer.withUnsafeBytes { raw in
                    Darwin.write(dstFD, raw.baseAddress!.advanced(by: written), n - written)
                }
                if w < 0 {
                    if errno == EINTR { continue }
                    throw BladeSandboxError.stagingFailed("Failed writing staged file '\(dstName)' (errno=\(errno)).")
                }
                guard w > 0 else {
                    throw BladeSandboxError.stagingFailed("Short write staging file '\(dstName)'.")
                }
                written += w
            }
        }
        guard fchmod(dstFD, 0o400) == 0 else {
            throw BladeSandboxError.stagingFailed("Failed locking permissions on staged file '\(dstName)' (errno=\(errno)).")
        }
    }

    public static func removeDirectory(_ dir: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path) else { return }
        // Restore owner write/exec bits on read-only staged subdirs so removal succeeds cleanly.
        if let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) {
            for case let item as URL in enumerator {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                _ = chmod(item.path, isDir ? 0o700 : 0o600)
            }
        }
        _ = chmod(dir.path, 0o700)
        try? fm.removeItem(at: dir)
    }
}
