import FaberDaemonCore
import FaberProtocol
import Foundation

/// CLI adapter for `faber plugin new|test|check` and backward-compatible `faber blade` alias.
/// Delegates cleanly to `conformance/blades/sdk.py` so CLI, CI, and offline installs share
/// one canonical template scaffolder and 5-hook conformance harness.
enum PluginCommands {
    static func helpText() -> String {
        """
        Usage:
          faber plugin new <name> [--template python|rust|swift] [--dir <path>] [--name <label>] [--force] [--json]
          faber plugin test <path> [--sample <file>] [--json]
          faber plugin check <path> [--sample <file>] [--json]
          faber plugin validate <blade.json> [--json]
          faber plugin init <id> --dir <path> [--name <label>] [--template python|rust|swift] [--json]

        Aliases:
          faber blade <subcommand> ...
          faber review blade <subcommand> ...

        Templates:
          python                    Out-of-process stdio-jsonrpc (zero external deps)
          rust                      Out-of-process stdio-jsonrpc / blade-abi ready (zero unsafe, offline Cargo)
          swift                     Compile-time Tier-2 FaberPlugin SwiftPM skeleton

        The 5-hook conformance harness verifies:
          - blade.json v1 schema (uiTier, inspectorSchema, actions, anchorSchemes, SHA-256 trust digest)
          - match:   magic-byte fail-closed rejection (INV_CAPABILITY_FAIL_CLOSED)
          - inspect: honest audit-receipt.v2 (PASS=0 / FAIL=1 / SKIPPED=3, SHA-256 digest)
          - render:  review-view.v1 declarative IR
          - edit:    dry-run-first zero silent mutation + stale baseDigest conflict (INV_ZERO_SILENT_MUTATION)
          - scar:    Stage B contract (bad fails / good passes / clean 0 FP)
        """
    }

    static func parse(_ arguments: [String]) throws -> CLICommand {
        guard let first = arguments.first else {
            return .help(subcommand: "plugin")
        }
        if first == "--help" || first == "-h" || first == "help" {
            return .help(subcommand: "plugin")
        }
        let supported: Set<String> = ["new", "test", "check", "validate", "init"]
        guard supported.contains(first) else {
            throw CLIError.usage("Unknown plugin subcommand '\(first)'. Run 'faber plugin --help' for usage.")
        }
        return .plugin(args: arguments)
    }

    static func sdkScriptURL() -> URL? {
        let fm = FileManager.default
        let rel = "conformance/blades/sdk.py"

        // 1. Explicit env override
        if let env = ProcessInfo.processInfo.environment["FABER_REPO_ROOT"], !env.isEmpty {
            let url = URL(fileURLWithPath: env, isDirectory: true).appendingPathComponent(rel)
            if fm.isExecutableFile(atPath: url.path) || fm.fileExists(atPath: url.path) { return url }
        }
        // 2. App bundle Resources
        if let res = Bundle.main.resourceURL {
            let url = res.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
        }
        // 3. Current working directory (prefers active checkout/worktree over stale ~/.local/share)
        let cwdURL = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true).appendingPathComponent(rel)
        if fm.fileExists(atPath: cwdURL.path) { return cwdURL }
        // 4. Executable-adjacent ../share/faber (installed CLI)
        if let exe = ProcessInfo.processInfo.arguments.first {
            let exeURL = URL(fileURLWithPath: exe).resolvingSymlinksInPath()
            let shareName = FaberRuntimeProfile.current.cliName
            let adjacent = exeURL.deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("share/\(shareName)/\(rel)")
            if fm.fileExists(atPath: adjacent.path) { return adjacent }
        }
        // 5. Fallback ~/.local/share/faber (or dev profile share dir)
        if let root = BladeRegistry.detectBuiltInRepoRoot() {
            let url = root.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
        }
        // 6. Walk up from #filePath (swift test / dev fallback)
        var cursor = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 {
            let url = cursor.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) { return url }
            cursor.deleteLastPathComponent()
        }
        return nil
    }

    static func run(_ args: [String]) -> CLIOutput {
        if args.isEmpty || args.first == "--help" || args.first == "-h" || args.first == "help" {
            return CLIOutput(stdout: helpText() + "\n", stderr: "", exitCode: 0)
        }
        guard let script = sdkScriptURL() else {
            return CLIOutput(
                stdout: "{\"ok\":false,\"code\":\"gap\",\"message\":\"Plugin SDK script (conformance/blades/sdk.py) not found.\"}\n",
                stderr: "",
                exitCode: 3
            )
        }
        return runPythonScript(script, args: args)
    }

    static func runPythonScript(_ script: URL, args: [String]) -> CLIOutput {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", script.path] + args
        let out = Pipe()
        let err = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        defer {
            try? out.fileHandleForReading.close()
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForReading.close()
            try? err.fileHandleForWriting.close()
        }
        do {
            try proc.run()
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            final class DataBox: @unchecked Sendable { var data = Data() }
            let outBox = DataBox()
            let errBox = DataBox()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                outBox.data = out.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                errBox.data = err.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.wait()
            proc.waitUntilExit()
            let stdout = String(data: outBox.data, encoding: .utf8) ?? ""
            let stderr = String(data: errBox.data, encoding: .utf8) ?? ""
            return CLIOutput(stdout: stdout, stderr: stderr, exitCode: proc.terminationStatus)
        } catch {
            return CLIOutput(stdout: "", stderr: "\(error.localizedDescription)\n", exitCode: 1)
        }
    }
}
