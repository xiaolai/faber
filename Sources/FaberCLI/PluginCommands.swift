import Darwin
import FaberDaemonCore
import FaberProtocol
import Foundation

/// CLI adapter for `faber plugin new|test|check|validate|init|install|list|trust|untrust|remove`
/// and backward-compatible `faber blade` alias.
/// Delegates scaffolding/conformance to `conformance/blades/sdk.py` and enforces Merkle
/// directory SHA-256 trust pinning + daemon warm-worker eviction via `BladeTrustStore`.
enum PluginCommands {
    static let supportedSubcommands: Set<String> = [
        "new", "test", "check", "validate", "init",
        "install", "list", "trust", "untrust", "remove",
    ]

    static func helpText() -> String {
        """
        Usage:
          faber plugin install <path|dir> [--trust] [--force] [--json]
          faber plugin list [--project <root>] [--json]
          faber plugin trust <id|path> [--project <root>] [--json]
          faber plugin untrust <id> [--json]
          faber plugin remove <id> [--json]
          faber plugin new <name> [--template python|rust|swift] [--dir <path>] [--name <label>] [--force] [--json]
          faber plugin test <path> [--sample <file>] [--json]
          faber plugin check <path> [--sample <file>] [--json]
          faber plugin validate <blade.json> [--json]
          faber plugin init <id> --dir <path> [--name <label>] [--template python|rust|swift] [--json]

        Aliases:
          faber blade <subcommand> ...
          faber review blade <subcommand> ...

        Trust & Sandboxing:
          - Installed blades are untrusted (unpinned) by default unless --trust is supplied.
          - Trust pins store canonical Merkle directory digests ('merkle-v1:<hex64>') in trusted-blades.json (0600).
          - Legacy single-file SHA-256 pins fail closed; re-pin with 'faber plugin trust <id>'.
          - 'untrust' and 'remove' atomically drop the pin and attempt to notify faberd to evict any warm worker immediately ('daemonNotified=false' is reported truthfully when faberd is offline).

        Templates:
          python                    Out-of-process stdio-jsonrpc (zero external deps)
          rust                      Out-of-process stdio-jsonrpc / blade-abi ready (zero unsafe, offline Cargo)
          swift                     Compile-time Tier-2 FaberPlugin SwiftPM skeleton
        """
    }

    static func parse(_ arguments: [String]) throws -> CLICommand {
        guard let first = arguments.first else {
            return .help(subcommand: "plugin")
        }
        if first == "--help" || first == "-h" || first == "help" {
            return .help(subcommand: "plugin")
        }
        guard supportedSubcommands.contains(first) else {
            throw CLIError.usage("Unknown plugin subcommand '\(first)'. Run 'faber plugin --help' for usage.")
        }
        return .plugin(args: arguments)
    }

    static func sdkScriptURL() -> URL? {
        let fm = FileManager.default
        let rel = "conformance/blades/sdk.py"

        if let env = ProcessInfo.processInfo.environment["FABER_REPO_ROOT"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true).appendingPathComponent(rel)
            if fm.isExecutableFile(atPath: url.path) || fm.fileExists(atPath: url.path) { return url }
        }
        if let res = Bundle.main.resourceURL {
            let url = res.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
        }
        let cwdURL = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true).appendingPathComponent(rel)
        if fm.fileExists(atPath: cwdURL.path) { return cwdURL }
        if let exe = ProcessInfo.processInfo.arguments.first {
            let exeURL = URL(fileURLWithPath: exe).resolvingSymlinksInPath()
            let shareName = FaberRuntimeProfile.current.cliName
            let adjacent = exeURL.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("share/\(shareName)/\(rel)")
            if fm.fileExists(atPath: adjacent.path) { return adjacent }
        }
        if let root = BladeRegistry.detectBuiltInRepoRoot() {
            let url = root.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
        }
        var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 {
            let url = cursor.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
            cursor.deleteLastPathComponent()
        }
        return nil
    }

    static func run(_ args: [String]) -> CLIOutput {
        guard let sub = args.first, sub != "--help", sub != "-h", sub != "help" else {
            return CLIOutput(stdout: helpText() + "\n", stderr: "", exitCode: 0)
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "install":
            return runInstall(rest)
        case "list":
            return runList(rest)
        case "trust":
            return runTrust(rest)
        case "untrust":
            return runUntrust(rest)
        case "remove":
            return runRemove(rest)
        default:
            guard let script = sdkScriptURL() else {
                return CLIOutput(
                    stdout: "{\"ok\":false,\"code\":\"gap\",\"message\":\"Plugin SDK script (conformance/blades/sdk.py) not found.\"}\n",
                    stderr: "",
                    exitCode: 3
                )
            }
            return runPythonScript(script, args: args)
        }
    }

    // MARK: - Lifecycle Commands

    private static func runInstall(_ args: [String]) -> CLIOutput {
        let json = args.contains("--json")
        var shouldTrust = false
        var force = false
        var positionals: [String] = []
        for arg in args {
            switch arg {
            case "--json": break
            case "--trust": shouldTrust = true
            case "--force": force = true
            case "-h", "--help":
                return CLIOutput(stdout: "Usage: faber plugin install <path|dir> [--trust] [--force] [--json]\n", stderr: "", exitCode: 0)
            default:
                if arg.hasPrefix("-") {
                    return errorOutput(code: "usage", message: "Unknown flag '\(arg)' for install.", json: json, exitCode: 2)
                }
                positionals.append(arg)
            }
        }
        guard positionals.count == 1 else {
            return errorOutput(code: "usage", message: "Usage: faber plugin install <path|dir> [--trust] [--force] [--json]", json: json, exitCode: 2)
        }

        let inputURL = URL(fileURLWithPath: FaberEnvironment.expandTilde(positionals[0])).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDir) else {
            return errorOutput(code: "notFound", message: "Path not found: \(inputURL.path)", json: json, exitCode: 1)
        }
        let sourceDir = isDir.boolValue ? inputURL : inputURL.deletingLastPathComponent()
        let manifestURL = isDir.boolValue ? inputURL.appendingPathComponent("blade.json") : inputURL
        guard manifestURL.lastPathComponent == "blade.json" else {
            return errorOutput(code: "invalidManifest", message: "Manifest file must be named blade.json (got '\(manifestURL.lastPathComponent)').", json: json, exitCode: 1)
        }
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            return errorOutput(code: "invalidManifest", message: "Missing blade.json at \(manifestURL.path).", json: json, exitCode: 1)
        }

        // Verify source Merkle digest first (rejects escaping symlinks, FIFOs/sockets/devices, oversized bundles)
        // before opening or validating blade.json so special files cannot block.
        let sourceDigest: String
        do {
            sourceDigest = try BladeMerkleDigest.computeDirectoryDigest(directory: sourceDir)
        } catch {
            return errorOutput(code: "unsafeBundle", message: error.localizedDescription, json: json, exitCode: 1)
        }

        // Validate schema via canonical sdk.py validate — fail closed if SDK is unavailable.
        guard let script = sdkScriptURL() else {
            return errorOutput(
                code: "gap",
                message: "Cannot validate blade.json: plugin SDK script (conformance/blades/sdk.py) not found.",
                json: json,
                exitCode: 3
            )
        }
        let validation = runPythonScript(script, args: ["validate", manifestURL.path, "--json"])
        if validation.exitCode != 0 {
            return errorOutput(
                code: "invalidManifest",
                message: "blade.json failed schema validation: \(validation.stdout.trimmingCharacters(in: .whitespacesAndNewlines))",
                json: json,
                exitCode: 1
            )
        }

        // Verify source Merkle digest and manifest stay consistent before publishing.
        let manifest: BladeManifestV1
        do {
            let data = try Data(contentsOf: manifestURL)
            manifest = try JSONDecoder().decode(BladeManifestV1.self, from: data)
        } catch {
            return errorOutput(code: "invalidManifest", message: "Unable to decode blade.json: \(error.localizedDescription)", json: json, exitCode: 1)
        }

        guard BladeMerkleDigest.isValidBladeID(manifest.id) else {
            return errorOutput(code: "invalidId", message: "Invalid or unsafe blade id '\(manifest.id)'.", json: json, exitCode: 1)
        }

        let bladesDir = FaberEnvironment.current.bladesDir
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: bladesDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return errorOutput(code: "ioFailed", message: "Unable to create blades directory: \(error.localizedDescription)", json: json, exitCode: 1)
        }

        let destURL = bladesDir.appendingPathComponent(manifest.id, isDirectory: true).standardizedFileURL
        guard normalizedDirPath(destURL.deletingLastPathComponent()) == normalizedDirPath(bladesDir) else {
            return errorOutput(code: "invalidId", message: "Blade destination escapes blades directory.", json: json, exitCode: 1)
        }

        let lockResult = withBladesInstallLock(bladesDir: bladesDir, json: json) { () -> CLIOutput in
            var dstStat = stat()
            let destExists: Bool
            if lstat(destURL.path, &dstStat) == 0 {
                destExists = true
            } else if errno == ENOENT {
                destExists = false
            } else {
                return errorOutput(code: "ioFailed", message: "Unable to inspect '\(destURL.path)' (errno=\(errno)).", json: json, exitCode: 1)
            }
            if destExists {
                if (dstStat.st_mode & S_IFMT) == S_IFLNK {
                    return errorOutput(code: "unsafePath", message: "Refusing to overwrite symlink at \(destURL.path).", json: json, exitCode: 1)
                }
                if !force {
                    return errorOutput(code: "alreadyExists", message: "Blade '\(manifest.id)' is already installed. Re-run with --force to replace.", json: json, exitCode: 1)
                }
                if let mismatch = verifyInstalledBladeIdentity(at: destURL, statBuf: dstStat, expectedId: manifest.id) {
                    return errorOutput(code: "unsafePath", message: mismatch, json: json, exitCode: 1)
                }
            }

            let stageURL = bladesDir.appendingPathComponent(".stage-\(manifest.id)-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
            defer { try? fm.removeItem(at: stageURL) }
            do {
                try copyCleanBladeDirectory(from: sourceDir, to: stageURL)
                let stagedDigest = try BladeMerkleDigest.computeDirectoryDigest(directory: stageURL)
                guard stagedDigest == sourceDigest else {
                    return errorOutput(code: "unsafeBundle", message: "Source blade changed during install (Merkle mismatch).", json: json, exitCode: 1)
                }
                let stagedManifestURL = stageURL.appendingPathComponent("blade.json")
                guard let stagedData = try? Data(contentsOf: stagedManifestURL),
                      let stagedManifest = try? JSONDecoder().decode(BladeManifestV1.self, from: stagedData),
                      stagedManifest.id == manifest.id else {
                    return errorOutput(code: "unsafeBundle", message: "Staged blade.json identity changed during install.", json: json, exitCode: 1)
                }
                if destExists {
                    let swapRC = renameatx_np(AT_FDCWD, stageURL.path, AT_FDCWD, destURL.path, UInt32(RENAME_SWAP))
                    guard swapRC == 0 else {
                        return errorOutput(code: "ioFailed", message: "Atomic blade swap failed (errno=\(errno)); previous installation preserved intact.", json: json, exitCode: 1)
                    }
                } else {
                    try fm.moveItem(at: stageURL, to: destURL)
                }
            } catch {
                return errorOutput(code: "ioFailed", message: "Failed to install blade '\(manifest.id)': \(error.localizedDescription)", json: json, exitCode: 1)
            }

            let trusted: Bool
            let pinStatus: String
            let trustStore = BladeTrustStore()
            if shouldTrust {
                do {
                    _ = try trustStore.trust(bladeId: manifest.id, directory: destURL)
                    trusted = true
                    pinStatus = BladePinStatus.pinned.rawValue
                } catch {
                    return errorOutput(code: "ioFailed", message: "Installed blade but failed to write trust pin: \(error.localizedDescription)", json: json, exitCode: 1)
                }
            } else {
                let status = BladeMerkleDigest.evaluatePinStatus(
                    origin: "user",
                    digest: sourceDigest,
                    pinned: trustStore.pin(for: manifest.id)
                )
                trusted = (status == .pinned)
                pinStatus = status.rawValue
            }

            let payload: [String: Any] = [
                "ok": true,
                "id": manifest.id,
                "version": manifest.version,
                "displayName": manifest.displayName,
                "origin": "user",
                "installedPath": destURL.path,
                "merkleDigest": sourceDigest,
                "trusted": trusted,
                "pinStatus": pinStatus,
            ]
            if json {
                return jsonOutput(payload, exitCode: 0)
            }
            let stateMsg = trusted ? "pinned & trusted" : "installed (untrusted; run 'faber plugin trust \(manifest.id)')"
            return CLIOutput(stdout: "\(manifest.id) \(manifest.version) \(stateMsg)\n\(sourceDigest)\n", stderr: "", exitCode: 0)
        }
        return lockResult
    }

    private static func runList(_ args: [String]) -> CLIOutput {
        let json = args.contains("--json")
        var projectRoot: URL?
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "--json":
                break
            case "--project":
                idx += 1
                guard idx < args.count, !args[idx].hasPrefix("-") else {
                    return errorOutput(code: "usage", message: "Missing value for --project.", json: json, exitCode: 2)
                }
                projectRoot = URL(fileURLWithPath: FaberEnvironment.expandTilde(args[idx]), isDirectory: true)
            case "-h", "--help":
                return CLIOutput(stdout: "Usage: faber plugin list [--project <root>] [--json]\n", stderr: "", exitCode: 0)
            default:
                return errorOutput(code: "usage", message: "Unknown flag '\(arg)' for list.", json: json, exitCode: 2)
            }
            idx += 1
        }

        let registry = BladeRegistry()
        let blades = registry.discover(projectRoot: projectRoot)
        let daemonClient = FaberDaemonClient.forEnvironment()
        let daemonOnline = (try? daemonClient.call("daemon.health", params: .object([:]), autoLaunch: false)) != nil

        let rows: [[String: Any]] = blades.map { blade in
            let workerPID: Int? = {
                if daemonOnline,
                   let res = try? daemonClient.call("blade.worker.pid", params: .object(["bladeId": .string(blade.manifest.id)]), autoLaunch: false),
                   case .object(let obj) = res,
                   case .integer(let pid) = obj["pid"] {
                    return Int(pid)
                }
                return BladeWorkerPool.shared.workerPID(for: blade.manifest.id).map(Int.init)
            }()
            var row: [String: Any] = [
                "id": blade.manifest.id,
                "version": blade.manifest.version,
                "displayName": blade.manifest.displayName,
                "origin": blade.origin,
                "trusted": blade.trusted,
                "uiTier": blade.manifest.uiTier?.rawValue ?? "tier0_ir",
                "permissions": [
                    "fs": blade.manifest.permissions.fs,
                    "network": blade.manifest.permissions.network,
                    "exec": blade.manifest.permissions.exec,
                ],
                "merkleDigest": blade.executableDigest ?? NSNull(),
                "pinStatus": blade.pinStatus.rawValue,
                "workerPID": workerPID ?? NSNull(),
            ]
            if blade.pinStatus == .legacy {
                row["remediation"] = "Re-pin with faber plugin trust \(blade.manifest.id)"
            }
            return row
        }

        if json {
            return jsonOutput(["ok": true, "plugins": rows], exitCode: 0)
        }
        if rows.isEmpty {
            return CLIOutput(stdout: "No blades discovered.\n", stderr: "", exitCode: 0)
        }
        let lines = rows.map { row in
            let id = row["id"] as? String ?? ""
            let origin = row["origin"] as? String ?? ""
            let pin = row["pinStatus"] as? String ?? ""
            let tier = row["uiTier"] as? String ?? ""
            let pidStr = (row["workerPID"] as? Int).map { "pid=\($0)" } ?? "idle"
            let digest = (row["merkleDigest"] as? String).map { String($0.prefix(24)) } ?? "none"
            return "\(id)  [\(origin)]  pin=\(pin)  tier=\(tier)  \(pidStr)  \(digest)"
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    private static func runTrust(_ args: [String]) -> CLIOutput {
        let json = args.contains("--json")
        var projectRoot: URL?
        var positionals: [String] = []
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "--json":
                break
            case "--project":
                idx += 1
                guard idx < args.count, !args[idx].hasPrefix("-") else {
                    return errorOutput(code: "usage", message: "Missing value for --project.", json: json, exitCode: 2)
                }
                projectRoot = URL(fileURLWithPath: FaberEnvironment.expandTilde(args[idx]), isDirectory: true)
            case "-h", "--help":
                return CLIOutput(stdout: "Usage: faber plugin trust <id|path> [--project <root>] [--json]\n", stderr: "", exitCode: 0)
            default:
                if arg.hasPrefix("-") {
                    return errorOutput(code: "usage", message: "Unknown flag '\(arg)' for trust.", json: json, exitCode: 2)
                }
                positionals.append(arg)
            }
            idx += 1
        }
        guard positionals.count == 1 else {
            return errorOutput(code: "usage", message: "Usage: faber plugin trust <id|path> [--project <root>] [--json]", json: json, exitCode: 2)
        }

        let target = positionals[0]
        let bladeId: String
        let bladeDir: URL
        let expandedPath = FaberEnvironment.expandTilde(target)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: expandedPath, isDirectory: &isDir) {
            let url = URL(fileURLWithPath: expandedPath).standardizedFileURL
            bladeDir = isDir.boolValue ? url : url.deletingLastPathComponent()
            let manifestURL = isDir.boolValue ? url.appendingPathComponent("blade.json") : url
            guard manifestURL.lastPathComponent == "blade.json" else {
                return errorOutput(code: "invalidManifest", message: "Manifest file must be named blade.json (got '\(manifestURL.lastPathComponent)').", json: json, exitCode: 1)
            }
            guard let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(BladeManifestV1.self, from: data),
                  BladeMerkleDigest.isValidBladeID(manifest.id) else {
                return errorOutput(code: "invalidManifest", message: "Cannot read valid blade.json at \(manifestURL.path).", json: json, exitCode: 1)
            }
            bladeId = manifest.id
        } else {
            guard BladeMerkleDigest.isValidBladeID(target) else {
                return errorOutput(code: "invalidId", message: "Blade '\(target)' not found and is not a valid blade id.", json: json, exitCode: 1)
            }
            let registry = BladeRegistry()
            guard let found = registry.discover(projectRoot: projectRoot).first(where: { $0.manifest.id == target }) else {
                return errorOutput(code: "notFound", message: "Blade '\(target)' not found.", json: json, exitCode: 1)
            }
            bladeId = found.manifest.id
            bladeDir = found.directory
        }

        do {
            let digest = try BladeTrustStore().trust(bladeId: bladeId, directory: bladeDir)
            let payload: [String: Any] = [
                "ok": true,
                "id": bladeId,
                "merkleDigest": digest,
                "trusted": true,
                "pinStatus": BladePinStatus.pinned.rawValue,
                "trustStorePath": FaberEnvironment.current.trustedBladesURL.path,
            ]
            if json { return jsonOutput(payload, exitCode: 0) }
            return CLIOutput(stdout: "\(digest)\n", stderr: "", exitCode: 0)
        } catch {
            return errorOutput(code: "trustFailed", message: error.localizedDescription, json: json, exitCode: 1)
        }
    }

    private static func runUntrust(_ args: [String]) -> CLIOutput {
        let json = args.contains("--json")
        var positionals: [String] = []
        for arg in args {
            switch arg {
            case "--json": break
            case "-h", "--help":
                return CLIOutput(stdout: "Usage: faber plugin untrust <id> [--json]\n", stderr: "", exitCode: 0)
            default:
                if arg.hasPrefix("-") {
                    return errorOutput(code: "usage", message: "Unknown flag '\(arg)' for untrust.", json: json, exitCode: 2)
                }
                positionals.append(arg)
            }
        }
        guard positionals.count == 1 else {
            return errorOutput(code: "usage", message: "Usage: faber plugin untrust <id> [--json]", json: json, exitCode: 2)
        }
        let bladeId = positionals[0]
        guard BladeMerkleDigest.isValidBladeID(bladeId) else {
            return errorOutput(code: "invalidId", message: "Invalid blade id '\(bladeId)'.", json: json, exitCode: 1)
        }

        let removed: Bool
        do {
            removed = try BladeTrustStore().untrust(bladeId: bladeId)
        } catch {
            return errorOutput(code: "ioFailed", message: error.localizedDescription, json: json, exitCode: 1)
        }
        BladeWorkerPool.shared.evict(bladeId: bladeId)
        let daemonNotified = notifyDaemonEvict(bladeId: bladeId)

        let payload: [String: Any] = [
            "ok": true,
            "id": bladeId,
            "untrusted": true,
            "pinRemoved": removed,
            "daemonNotified": daemonNotified,
        ]
        if json { return jsonOutput(payload, exitCode: 0) }
        return CLIOutput(stdout: "Untrusted '\(bladeId)' (pinRemoved=\(removed), daemonNotified=\(daemonNotified)).\n", stderr: "", exitCode: 0)
    }

    private static func runRemove(_ args: [String]) -> CLIOutput {
        let json = args.contains("--json")
        var positionals: [String] = []
        for arg in args {
            switch arg {
            case "--json": break
            case "-h", "--help":
                return CLIOutput(stdout: "Usage: faber plugin remove <id> [--json]\n", stderr: "", exitCode: 0)
            default:
                if arg.hasPrefix("-") {
                    return errorOutput(code: "usage", message: "Unknown flag '\(arg)' for remove.", json: json, exitCode: 2)
                }
                positionals.append(arg)
            }
        }
        guard positionals.count == 1 else {
            return errorOutput(code: "usage", message: "Usage: faber plugin remove <id> [--json]", json: json, exitCode: 2)
        }
        let bladeId = positionals[0]
        guard BladeMerkleDigest.isValidBladeID(bladeId) else {
            return errorOutput(code: "invalidId", message: "Invalid blade id '\(bladeId)'.", json: json, exitCode: 1)
        }

        // Refuse removing built-in blades.
        let registry = BladeRegistry()
        if let existing = registry.discover().first(where: { $0.manifest.id == bladeId && $0.origin == "builtin" }) {
            return errorOutput(code: "forbidden", message: "Cannot remove built-in blade '\(existing.manifest.id)'.", json: json, exitCode: 1)
        }

        let bladesDir = FaberEnvironment.current.bladesDir.standardizedFileURL
        let destURL = bladesDir.appendingPathComponent(bladeId, isDirectory: true).standardizedFileURL
        guard normalizedDirPath(destURL.deletingLastPathComponent()) == normalizedDirPath(bladesDir) else {
            return errorOutput(code: "invalidId", message: "Target path escapes user blades directory.", json: json, exitCode: 1)
        }

        return withBladesInstallLock(bladesDir: bladesDir, json: json) {
            // Inspect and validate destination identity BEFORE revoking trust or deleting anything.
            var dstStat = stat()
            let destExists: Bool
            if lstat(destURL.path, &dstStat) == 0 {
                destExists = true
            } else if errno == ENOENT {
                destExists = false
            } else {
                return errorOutput(code: "ioFailed", message: "Unable to inspect '\(destURL.path)' (errno=\(errno)).", json: json, exitCode: 1)
            }
            if destExists, let mismatch = verifyInstalledBladeIdentity(at: destURL, statBuf: dstStat, expectedId: bladeId) {
                return errorOutput(code: "unsafePath", message: mismatch, json: json, exitCode: 1)
            }

            let pinRemoved: Bool
            do {
                pinRemoved = try BladeTrustStore().untrust(bladeId: bladeId)
            } catch {
                return errorOutput(code: "ioFailed", message: error.localizedDescription, json: json, exitCode: 1)
            }

            var dirRemoved = false
            var removeError: String?
            let fm = FileManager.default
            if destExists {
                do {
                    try fm.removeItem(at: destURL)
                    dirRemoved = true
                } catch {
                    removeError = error.localizedDescription
                }
            }

            // Always evict local and notify daemon immediately once trust pin is revoked.
            BladeWorkerPool.shared.evict(bladeId: bladeId)
            let daemonNotified = notifyDaemonEvict(bladeId: bladeId)

            if let removeError {
                let errPayload: [String: Any] = [
                    "ok": false,
                    "code": "ioFailed",
                    "id": bladeId,
                    "pinRemoved": pinRemoved,
                    "daemonNotified": daemonNotified,
                    "message": "Revoked trust for '\(bladeId)' (daemonNotified=\(daemonNotified)), but failed to remove '\(destURL.path)': \(removeError)",
                ]
                return json
                    ? jsonOutput(errPayload, exitCode: 1)
                    : CLIOutput(stdout: "", stderr: "faber plugin: \(errPayload["message"] as? String ?? removeError)\n", exitCode: 1)
            }

            let payload: [String: Any] = [
                "ok": true,
                "id": bladeId,
                "removed": dirRemoved,
                "pinRemoved": pinRemoved,
                "daemonNotified": daemonNotified,
            ]
            if json { return jsonOutput(payload, exitCode: 0) }
            return CLIOutput(stdout: "Removed '\(bladeId)' (dirRemoved=\(dirRemoved), pinRemoved=\(pinRemoved), daemonNotified=\(daemonNotified)).\n", stderr: "", exitCode: 0)
        }
    }

    // MARK: - Helpers

    private static func verifyInstalledBladeIdentity(at destURL: URL, statBuf: stat, expectedId: String) -> String? {
        guard (statBuf.st_mode & S_IFMT) == S_IFDIR else {
            return "Refusing to modify non-directory entry at '\(destURL.path)'."
        }
        let installedManifestURL = destURL.appendingPathComponent("blade.json")
        var manStat = stat()
        guard lstat(installedManifestURL.path, &manStat) == 0,
              (manStat.st_mode & S_IFMT) == S_IFREG,
              let manData = try? Data(contentsOf: installedManifestURL),
              let installedManifest = try? JSONDecoder().decode(BladeManifestV1.self, from: manData),
              installedManifest.id == expectedId else {
            return "Refusing to modify '\(destURL.path)': missing or mismatched blade.json identity."
        }
        return nil
    }

    private static func withBladesInstallLock(bladesDir: URL, json: Bool, _ body: () -> CLIOutput) -> CLIOutput {
        do {
            try FileManager.default.createDirectory(at: bladesDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return errorOutput(code: "ioFailed", message: "Unable to create blades directory: \(error.localizedDescription)", json: json, exitCode: 1)
        }
        let lockURL = bladesDir.appendingPathComponent(".install.lock")
        let lockFD = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else {
            return errorOutput(code: "ioFailed", message: "Unable to open install lock (errno=\(errno)).", json: json, exitCode: 1)
        }
        defer { Darwin.close(lockFD) }
        while flock(lockFD, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            return errorOutput(code: "ioFailed", message: "Unable to lock blades directory (errno=\(errno)).", json: json, exitCode: 1)
        }
        defer { _ = flock(lockFD, LOCK_UN) }
        return body()
    }

    private static func normalizedDirPath(_ url: URL) -> String {
        var p = url.standardizedFileURL.path
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    private static func notifyDaemonEvict(bladeId: String) -> Bool {
        let client = FaberDaemonClient.forEnvironment()
        return (try? client.call("blade.evict", params: .object(["bladeId": .string(bladeId)]), autoLaunch: false)) != nil
    }

    static func copyCleanBladeDirectory(from sourceDir: URL, to destDir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let srcRootReal = BladeMerkleDigest.realPath(of: sourceDir.path) ?? sourceDir.standardizedFileURL.path

        func walk(src: String, dst: String) throws {
            let names = try fm.contentsOfDirectory(atPath: src).sorted()
            for name in names {
                if BladeMerkleDigest.skippedNames.contains(name) { continue }
                let sPath = "\(src)/\(name)"
                let dPath = "\(dst)/\(name)"
                var lst = stat()
                guard lstat(sPath, &lst) == 0 else {
                    throw BladeTrustError.readFailed("lstat failed on '\(name)'")
                }
                let ftype = lst.st_mode & S_IFMT
                if ftype == S_IFLNK {
                    throw BladeTrustError.symlinkEscape(name)
                }
                switch ftype {
                case S_IFDIR:
                    try fm.createDirectory(atPath: dPath, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try walk(src: sPath, dst: dPath)
                case S_IFREG:
                    try fm.copyItem(atPath: sPath, toPath: dPath)
                default:
                    throw BladeTrustError.unsupportedEntry(name)
                }
            }
        }
        try walk(src: srcRootReal, dst: destDir.path)
    }

    private static func jsonOutput(_ obj: [String: Any], exitCode: Int32) -> CLIOutput {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            return CLIOutput(stdout: "{\"ok\":false,\"code\":\"encodeFailed\"}\n", stderr: "", exitCode: 5)
        }
        return CLIOutput(stdout: text + "\n", stderr: "", exitCode: exitCode)
    }

    private static func errorOutput(code: String, message: String, json: Bool, exitCode: Int32) -> CLIOutput {
        if json {
            return jsonOutput(["ok": false, "code": code, "message": message], exitCode: exitCode)
        }
        return CLIOutput(stdout: "", stderr: "faber plugin: \(message)\n", exitCode: exitCode)
    }

    static func sanitizedPythonEnvironment(from source: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env: [String: String] = [
            "PATH": source["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
            "PYTHONDONTWRITEBYTECODE": "1",
        ]
        for key in ["HOME", "FABER_HOME", "FABER_CORE_ARCHIVE", "TMPDIR", "LANG", "LC_ALL"] {
            if let value = source[key], !value.isEmpty {
                env[key] = value
            }
        }
        return env
    }

    static func runPythonScript(_ script: URL, args: [String]) -> CLIOutput {
        do {
            let result = try SafeSubprocess.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                arguments: ["python3", script.path] + args,
                environment: sanitizedPythonEnvironment(),
                timeout: 300,
                gracePeriod: 1.0,
                stderrRedactor: SafeSubprocess.defaultStderrRedactor
            )
            if result.timedOut {
                let tail = result.stderrTail.map { "\n\($0)" } ?? ""
                return CLIOutput(stdout: result.stdoutString, stderr: "Plugin SDK command timed out after 300s.\(tail)\n", exitCode: 124)
            }
            return CLIOutput(stdout: result.stdoutString, stderr: result.stderrString, exitCode: result.exitCode)
        } catch {
            return CLIOutput(stdout: "", stderr: "\(error.localizedDescription)\n", exitCode: 1)
        }
    }
}
