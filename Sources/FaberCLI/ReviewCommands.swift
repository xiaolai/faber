import FaberRust
import FaberDaemonCore
import FaberProtocol
import Foundation

enum ReviewCommands {
    @TaskLocal static var stdinOverride: Data?
    @TaskLocal static var daemonClientOverride: FaberDaemonClient?
    private static let requestLimit = faber_review_limit_v1()

    struct Failure: Error, LocalizedError {
        let receipt: ReviewReceipt
        init(_ receipt: ReviewReceipt) { self.receipt = receipt }

        var errorDescription: String? { receipt.message }

        static func invalid(_ reason: String) -> Failure {
            Failure(.failure("invalidRequest", reason, recovery: "Check faber review --help and the operation fields."))
        }
    }

    static func helpText() -> String {
        """
        Usage
          faber review describe --json
          faber review open /absolute/path/to/artwork.png --json
          faber review open /absolute/path/to/artifact.{md,pdf,diff,icon,musicxml,score.json,otio,wav} --json
          faber review blades --json
          faber review attention [--json]
          faber review trace <id> [--json]
          faber review packet --request '{"outputId":"OUT"}' --json
          faber review blade new <name> [--template python|rust|swift] [--dir <path>] [--name <label>] [--json]
          faber review blade init <id> --dir <path> [--name <label>]
          faber review blade validate <blade.json>
          faber review blade test <blade-dir> [--sample <file>] [--json]
          faber review blade check <blade-dir> [--sample <file>] [--json]
          faber review serve [--output <id>] [--port <n>] --json
          faber review source-paths [--set <outputId> <absolutePath>] [--json]
          faber review <op> [--request <json|->] --json

        Use - for a single JSON object on stdin (up to 64 KiB). Omit op in the
        object or match the subcommand. Each write needs a unique operationId.
        The open shorthand creates one automatically. Only a local producer may open
        or revoke access. Agents use outputId and never supply a file path.

        Available v1 operations
          \(ReviewOp.allCases.map(\.rawValue).joined(separator: ", "))

        Available v2 universal operations (schema: "review.v2")
          \(ReviewV2Op.allCases.map(\.rawValue).joined(separator: ", "))

        Examples
          faber review list --json
          faber review blades --json
          faber review events --request '{"outputId":"OUTPUT","after":0}' --json
          faber review mark --request '{"operationId":"mark-1","outputId":"OUTPUT","revisionId":"REV","note":"Move higher","x":0.3,"y":0.7}' --json
        """
    }

    static func parse(_ arguments: [String]) throws -> CLICommand {
        if arguments.contains("--help") || arguments.contains("-h") || arguments.first == "help" {
            return .help(subcommand: "review")
        }
        guard let first = arguments.first else {
            throw Failure.invalid("Missing or unknown review operation.")
        }

        // Custom Blade SDK subcommands: `faber review blade init|validate|test ...`
        if first == "blade" {
            return .reviewBlade(args: Array(arguments.dropFirst()))
        }

        // Authoritative daemon-owned review-source-paths.json accessor.
        if first == "source-paths" {
            var idx = 1
            var outputId: String?
            var path: String?
            while idx < arguments.count {
                let arg = arguments[idx]
                if arg == "--json" {
                    idx += 1
                } else if arg == "--set" {
                    guard idx + 2 < arguments.count else {
                        throw Failure.invalid("Option '--set' requires <outputId> <absolutePath>.")
                    }
                    outputId = arguments[idx + 1]
                    path = arguments[idx + 2]
                    idx += 3
                } else {
                    throw Failure.invalid("Unknown source-paths option '\(arg)'.")
                }
            }
            return .reviewSourcePaths(outputId: outputId, path: path)
        }

        // Mochie Canvas Dual Hosting & browser preview bridge: `faber review serve ...`
        if first == "serve" {
            var outputId: String?
            var port: UInt16 = 0
            var idx = 1
            while idx < arguments.count {
                let arg = arguments[idx]
                if arg == "--output" {
                    guard idx + 1 < arguments.count, !arguments[idx + 1].isEmpty, !arguments[idx + 1].hasPrefix("-") else {
                        throw Failure.invalid("Option '--output' requires an output ID.")
                    }
                    outputId = arguments[idx + 1]
                    idx += 2
                } else if arg.hasPrefix("--output=") {
                    let value = String(arg.dropFirst("--output=".count))
                    guard !value.isEmpty else {
                        throw Failure.invalid("Option '--output' requires an output ID.")
                    }
                    outputId = value
                    idx += 1
                } else if arg == "--port" {
                    guard idx + 1 < arguments.count else {
                        throw Failure.invalid("Option '--port' requires an integer between 0 and 65535.")
                    }
                    port = try parseServePort(arguments[idx + 1])
                    idx += 2
                } else if arg.hasPrefix("--port=") {
                    let value = String(arg.dropFirst("--port=".count))
                    port = try parseServePort(value)
                    idx += 1
                } else if arg == "--json" {
                    idx += 1
                } else {
                    throw Failure.invalid("Unknown serve option '\(arg)'.")
                }
            }
            return .reviewServe(outputId: outputId, port: port)
        }

        let args = arguments.dropFirst().filter { $0 != "--json" }
        var fields: [String: Any] = [:]
        if args.count == 2, args[0] == "--request" {
            let bytes: Data
            if args[1] == "-" {
                bytes = stdinOverride ?? FileHandle.standardInput.readData(ofLength: requestLimit + 1)
            } else {
                bytes = Data(args[1].utf8)
            }
            guard bytes.count <= requestLimit else { throw Failure.invalid("Review request exceeds 64 KiB.") }
            guard let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
                throw Failure.invalid("Expected a JSON object.")
            }
            if let declared = object["op"], declared as? String != first {
                throw Failure.invalid("Request op must match the review subcommand.")
            }
            fields = object
        } else if args.count == 1, first == "trace", !args[0].hasPrefix("--") {
            fields = ["schema": "review.v2", "traceId": args[0]]
        } else if args.count == 1, first == "open", args[0].hasPrefix("/") {
            let ext = URL(fileURLWithPath: args[0]).pathExtension.lowercased()
            if ext == "png" {
                fields = ["operationId": UUID().uuidString, "path": args[0]]
            } else {
                fields = ["schema": "review.v2", "operationId": UUID().uuidString, "path": args[0]]
            }
        } else if !args.isEmpty {
            throw Failure.invalid("Use --request with one JSON object or - for stdin.")
        }
        fields["op"] = first

        if isV2Fields(fields) {
            return .reviewV2(try decodeV2(fields))
        }
        return .review(try decode(fields))
    }

    static func isV2Fields(_ fields: [String: Any]) -> Bool {
        if (fields["schema"] as? String) == "review.v2" { return true }
        if let op = fields["op"] as? String, ReviewOp(rawValue: op) == nil, ReviewV2Op(rawValue: op) != nil {
            return true
        }
        return false
    }

    static func decodeV2(_ fields: [String: Any], tool: String? = nil) throws -> ReviewV2Request {
        guard let raw = fields["op"] as? String, let op = ReviewV2Op(rawValue: raw) else {
            throw Failure.invalid("Missing or unknown review.v2 operation.")
        }
        if let tool {
            let access = op.accessClass
            guard access != 0 else {
                throw Failure(.failure("denied", "Only the local producer can run '\(raw)'.",
                                       recovery: "Run locally from CLI or Faber.app."))
            }
            let expected = access == 1 ? "faber_review_read" : "faber_review_run"
            guard tool == expected else {
                throw Failure.invalid("Use \(expected) for \(raw).")
            }
        }
        guard JSONSerialization.isValidJSONObject(fields),
              let data = try? JSONSerialization.data(withJSONObject: fields, options: .withoutEscapingSlashes)
        else { throw Failure.invalid("Expected a JSON object.") }
        guard data.count <= requestLimit else { throw Failure.invalid("Review request exceeds 64 KiB.") }
        do {
            return try JSONDecoder().decode(ReviewV2Request.self, from: data)
        } catch {
            throw Failure.invalid("Invalid review.v2 field or type.")
        }
    }

    /// Both transports use the same object, type checks and domain validation.
    static func decode(_ fields: [String: Any], tool: String? = nil) throws -> ReviewRequest {
        guard let raw = fields["op"] as? String, let op = ReviewOp(rawValue: raw) else {
            throw Failure.invalid("Missing or unknown review operation.")
        }
        if let tool {
            guard let authorized = MCPToolRegistry.reviewTool(for: op) else {
                throw Failure(.failure("denied", "Only the local producer can change file access.",
                                       recovery: "Use a previously granted outputId."))
            }
            guard authorized == tool else { throw Failure.invalid("Use \(authorized) for \(raw).") }
        }
        guard JSONSerialization.isValidJSONObject(fields),
              let data = try? JSONSerialization.data(withJSONObject: fields, options: .withoutEscapingSlashes)
        else { throw Failure.invalid("Expected a JSON object.") }
        guard data.count <= requestLimit else { throw Failure.invalid("Review request exceeds 64 KiB.") }
        guard !fields.values.contains(where: { $0 is NSNull }) else {
            throw Failure.invalid("Omit unused fields instead of sending null.")
        }
        do {
            return try JSONDecoder().decode(ReviewRequest.self, from: data)
        } catch let error as ReviewValidationError {
            throw Failure.invalid(error.localizedDescription)
        } catch {
            throw Failure.invalid("Invalid review field or type.")
        }
    }

    static func run(_ request: ReviewRequest) -> CLIOutput {
        if request.op == .describe { return output(.descriptionReceipt) }
        let client = daemonClientOverride ?? FaberDaemonClient.forEnvironment()
        do {
            let result = try client.call("review.run", params: JSONValue(encoding: request), autoLaunch: false)
            return output(try result.decode(ReviewReceipt.self))
        } catch let error as POSIXError where error.code == .ENOENT || error.code == .ECONNREFUSED {
            let profile = FaberRuntimeProfile.current
            return output(.failure("gap", "The local review daemon is unavailable.", retry: true,
                                   recovery: "Start \(profile.daemonName) and check '\(profile.cliName) daemon status --json'."))
        } catch let error as JSONRPCError where error.code == -32601 {
            return output(.failure("gap", "The running daemon lacks review support.",
                                   recovery: "Start the matching version of faberd."))
        } catch {
            return output(.failure("failed", "No valid review receipt was received.",
                                   recovery: "Check the output state before retrying with the original operationId."))
        }
    }

    static func runV2(_ request: ReviewV2Request) -> CLIOutput {
        // Offline read-only discovery works even when faberd isn't started yet.
        if request.op == .blades {
            let registry = BladeRegistry()
            let manifests = registry.discover(projectRoot: request.projectRoot.map { URL(fileURLWithPath: $0) }).map(\.manifest)
            return outputV2(ReviewV2Receipt(blades: manifests))
        }
        let client = daemonClientOverride ?? FaberDaemonClient.forEnvironment()
        do {
            let result = try client.call("review.v2.run", params: JSONValue(encoding: request), autoLaunch: false)
            return outputV2(try result.decode(ReviewV2Receipt.self))
        } catch {
            // Single-writer discipline: never open a writable SQLite handle outside faberd.
            // Allow read-only projection from faberd's authoritative DB when daemon is offline.
            guard request.op.isReadOnly else {
                return outputV2(.failure(
                    "daemonRequired",
                    "faberd is not running; start faberd to mutate review state.",
                    recovery: "Run 'faber daemon status' or start faberd before retrying."
                ))
            }
            do {
                let paths = DaemonPaths.standard
                guard FileManager.default.fileExists(atPath: paths.databaseURL.path) else {
                    switch request.op {
                    case .list:
                        return outputV2(ReviewV2Receipt(packets: []))
                    case .attention:
                        return outputV2(ReviewV2Receipt(attention: ReviewAttentionQueueV2(
                            totalPackets: 0,
                            attentionCount: 0,
                            blockingTotal: 0,
                            openIssuesTotal: 0,
                            items: []
                        )))
                    case .trace:
                        return outputV2(.failure("notFound", "No review database found at \(paths.databaseURL.path). Start faberd first."))
                    default:
                        return outputV2(.failure("gap", "No review database found at \(paths.databaseURL.path). Start faberd first."))
                    }
                }
                let ledger = try SQLiteLedger(url: paths.databaseURL, readOnly: true)
                let artifacts = ArtifactStore(root: paths.artifactsURL)
                let receipt = ReviewV2Engine(ledger: ledger, artifacts: artifacts).run(request)
                return outputV2(receipt)
            } catch {
                return outputV2(.failure("gap", "Unable to read review.v2 projection: \(error.localizedDescription)"))
            }
        }
    }

    static func runSourcePaths(outputId: String?, path: String?) -> CLIOutput {
        let client = daemonClientOverride ?? FaberDaemonClient.forEnvironment()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let value: JSONValue
            if let outputId, let path {
                value = try client.call(
                    "review.v2.source_paths.set",
                    params: .object(["outputId": .string(outputId), "path": .string(path)]),
                    autoLaunch: false
                )
            } else {
                value = try client.call("review.v2.source_paths.list", params: .object([:]), autoLaunch: false)
            }
            let data = try encoder.encode(value)
            return CLIOutput(stdout: String(decoding: data, as: UTF8.self) + "\n", stderr: "", exitCode: 0)
        } catch {
            guard outputId == nil && path == nil else {
                return outputV2(.failure(
                    "daemonRequired",
                    "faberd is unreachable; start faberd to update review-source-paths.json.",
                    recovery: "Run 'faber daemon status' or launch faberd."
                ))
            }
            let map = ReviewV2SourcePathsStore.load(paths: DaemonPaths.standard)
            let payload = JSONValue.object([
                "ok": .bool(true),
                "sourcePaths": .object(map.mapValues(JSONValue.string)),
                "source": .string("localFallback"),
            ])
            guard let data = try? encoder.encode(payload) else {
                return CLIOutput(stdout: "", stderr: "Failed to encode source paths.\n", exitCode: 5)
            }
            return CLIOutput(stdout: String(decoding: data, as: UTF8.self) + "\n", stderr: "", exitCode: 0)
        }
    }

    static func runBladeSDK(_ args: [String]) -> CLIOutput {
        guard let root = BladeRegistry.detectBuiltInRepoRoot() else {
            return CLIOutput(stdout: "{\"ok\":false,\"code\":\"gap\",\"message\":\"Blade SDK script not found.\"}\n", stderr: "", exitCode: 3)
        }
        let script = root.appendingPathComponent("conformance/blades/sdk.py")
        return PluginCommands.runPythonScript(script, args: args)
    }

    static func parseServePort(_ raw: String) throws -> UInt16 {
        guard !raw.isEmpty,
              raw.allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let parsed = UInt16(raw)
        else {
            throw Failure.invalid("Option '--port' must be an integer between 0 and 65535 (got '\(raw)').")
        }
        return parsed
    }

    static func runServe(
        outputId: String?,
        port: UInt16,
        onReady: ((String) -> Void)? = nil,
        waitForShutdown: (() -> Void)? = nil
    ) -> CLIOutput {
        do {
            let paths = DaemonPaths.standard
            let writerLease = try DaemonWriterLease(databaseURL: paths.databaseURL)
            defer { writerLease.release() }
            let ledger = try SQLiteLedger(url: paths.databaseURL)
            let artifacts = ArtifactStore(root: paths.artifactsURL)
            let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts)
            try engine.ensureSchema()
            let server = ReviewServeServer(engine: engine, artifacts: artifacts)
            try server.start(port: port)
            defer { server.stop() }
            var desc = server.sessionDescriptor()
            if let outputId { desc["outputId"] = outputId }
            let json = (try? CLIRunner.encodeJSON(desc)) ?? "{}"
            let line = json + "\n"
            let emitReady: (String) throws -> Void = onReady ?? { readyLine in
                try FileHandle.standardOutput.write(contentsOf: Data(readyLine.utf8))
            }
            if let waitForShutdown {
                try emitReady(line)
                waitForShutdown()
            } else {
                // Install and resume termination signal sources BEFORE announcing readiness
                // so an immediate SIGTERM/SIGINT from a supervisor never races teardown.
                let done = DispatchSemaphore(value: 0)
                let signalQueue = DispatchQueue(label: "faber.review.serve.signals")
                let previousINT = signal(SIGINT, SIG_IGN)
                let previousTERM = signal(SIGTERM, SIG_IGN)
                let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: signalQueue)
                let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: signalQueue)
                let registered = DispatchGroup()
                registered.enter()
                registered.enter()
                intSource.setRegistrationHandler { registered.leave() }
                termSource.setRegistrationHandler { registered.leave() }
                intSource.setEventHandler { done.signal() }
                termSource.setEventHandler { done.signal() }
                intSource.resume()
                termSource.resume()
                defer {
                    intSource.cancel()
                    termSource.cancel()
                    if unsafeBitCast(previousINT, to: Int.self) != unsafeBitCast(SIG_ERR, to: Int.self) {
                        signal(SIGINT, previousINT)
                    }
                    if unsafeBitCast(previousTERM, to: Int.self) != unsafeBitCast(SIG_ERR, to: Int.self) {
                        signal(SIGTERM, previousTERM)
                    }
                }
                guard registered.wait(timeout: .now() + .seconds(2)) == .success else {
                    return CLIOutput(stdout: "", stderr: "Failed to register review serve signal handlers.\n", exitCode: 1)
                }
                try emitReady(line)
                done.wait()
            }
            return CLIOutput(stdout: "", stderr: "", exitCode: 0)
        } catch {
            return CLIOutput(stdout: "", stderr: "Failed to start review serve bridge: \(error.localizedDescription)\n", exitCode: 1)
        }
    }

    static func output(_ receipt: ReviewReceipt) -> CLIOutput {
        guard let text = try? CLIRunner.encodeJSON(receipt) else {
            return CLIOutput(stdout: "", stderr: "Failed to encode the review receipt.\n", exitCode: 5)
        }
        return CLIOutput(stdout: text + "\n", stderr: "", exitCode: receipt.exitCode)
    }

    static func outputV2(_ receipt: ReviewV2Receipt) -> CLIOutput {
        guard let text = try? CLIRunner.encodeJSON(receipt) else {
            return CLIOutput(stdout: "", stderr: "Failed to encode the review.v2 receipt.\n", exitCode: 5)
        }
        return CLIOutput(stdout: text + "\n", stderr: "", exitCode: receipt.exitCode)
    }
}
