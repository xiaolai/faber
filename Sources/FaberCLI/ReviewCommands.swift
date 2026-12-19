import FaberRust
import FaberDaemonCore
import FaberProtocol
import Foundation

enum ReviewCommands {
    @TaskLocal static var stdinOverride: Data?
    @TaskLocal static var daemonClientOverride: FaberDaemonClient?
    private static let requestLimit = faber_review_limit_v1()

    struct Failure: Error {
        let receipt: ReviewReceipt
        init(_ receipt: ReviewReceipt) { self.receipt = receipt }

        static func invalid(_ reason: String) -> Failure {
            Failure(.failure("invalidRequest", reason, recovery: "Check faber review --help and the operation fields."))
        }
    }

    static func helpText() -> String {
        """
        Usage
          faber review describe --json
          faber review open /absolute/path/to/artwork.png --json
          faber review <op> [--request <json|->] --json

        Use - for a single JSON object on stdin (up to 64 KiB). Omit op in the
        object or match the subcommand. Each write needs a unique operationId.
        The open shorthand creates one automatically. Only a local producer may open
        or revoke access. Agents use outputId and never supply a file path.

        Available operations
          \(ReviewOp.allCases.map(\.rawValue).joined(separator: ", "))

        Examples
          faber review list --json
          faber review events --request '{"outputId":"OUTPUT","after":0}' --json
          faber review mark --request '{"operationId":"mark-1","outputId":"OUTPUT","revisionId":"REV","note":"Move higher","x":0.3,"y":0.7}' --json
        """
    }

    static func parse(_ arguments: [String]) throws -> CLICommand {
        if arguments.contains("--help") || arguments.contains("-h") || arguments.first == "help" {
            return .help(subcommand: "review")
        }
        guard let first = arguments.first, let op = ReviewOp(rawValue: first) else {
            throw Failure.invalid("Missing or unknown review operation.")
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
        } else if args.count == 1, op == .open, args[0].hasPrefix("/") {
            fields = ["operationId": UUID().uuidString, "path": args[0]]
        } else if !args.isEmpty {
            throw Failure.invalid("Use --request with one JSON object or - for stdin.")
        }
        fields["op"] = first
        return .review(try decode(fields))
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

    static func output(_ receipt: ReviewReceipt) -> CLIOutput {
        guard let text = try? CLIRunner.encodeJSON(receipt) else {
            return CLIOutput(stdout: "", stderr: "Failed to encode the review receipt.\n", exitCode: 5)
        }
        return CLIOutput(stdout: text + "\n", stderr: "", exitCode: receipt.exitCode)
    }
}
