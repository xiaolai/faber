import FaberProtocol
import Foundation

enum PreviewInputCommand {
    private static let usage = "Use target input --session <session> --epoch <epoch> --width <px> --height <px> --action <json|-> --json. Read text actions from stdin with --action -."
    private static let flags = Set(["--session", "--epoch", "--width", "--height", "--action"])

    static func parse(_ args: [String], stdin: () throws -> Data = {
        try FileHandle.standardInput.readToEnd() ?? Data()
    }) throws -> CLICommand {
        var values: [String: String] = [:]
        var index = 0
        while index < args.count {
            if args[index] == "--json" { index += 1; continue }
            if ["-h", "--help"].contains(args[index]) { return .help(subcommand: "target") }
            guard let (flag, inline) = CLIParser.splitFlag(args[index]), flags.contains(flag),
                  values[flag] == nil, let value = try? CLIParser.consumeValue(
                    flag: flag, inlineValue: inline, args: args, index: &index
                  ) else { throw CLIError.usage(usage) }
            values[flag] = value
        }
        guard let session = values["--session"], let epoch = values["--epoch"].flatMap(UInt64.init),
              let width = values["--width"].flatMap(Int.init), let height = values["--height"].flatMap(Int.init),
              let raw = values["--action"] else { throw CLIError.usage(usage) }
        do {
            let bytes = raw == "-" ? try stdin() : Data(raw.utf8)
            let action = try JSONDecoder().decode(ActRequest.Action.self, from: bytes)
            guard raw == "-" || action.text == nil else { throw CLIError.usage(usage) }
            return .target(.input(try PreviewInputRequest(session: session, epoch: epoch, width: width,
                                                          height: height, action: action)))
        } catch { throw CLIError.usage(usage) }
    }

    static func build(_ arguments: [String: Any]) throws -> CLICommand {
        let invalid = MCPServer.MCPDispatchError("Invalid preview input.",
            hint: "Provide session, epoch, width and height from the same frame and one action object.")
        guard Set(arguments.keys) == ["op", "session", "epoch", "width", "height", "action"],
              let session = arguments["session"] as? String,
              let epoch = try MCPTransport.strictIntArg(arguments["epoch"], name: "epoch"), epoch >= 0,
              let width = try MCPTransport.strictIntArg(arguments["width"], name: "width"),
              let height = try MCPTransport.strictIntArg(arguments["height"], name: "height"),
              let value = arguments["action"] as? [String: Any] else { throw invalid }
        do {
            let bytes = try JSONSerialization.data(withJSONObject: value)
            let action = try JSONDecoder().decode(ActRequest.Action.self, from: bytes)
            return .target(.input(try PreviewInputRequest(session: session, epoch: UInt64(epoch), width: width,
                                                          height: height, action: action)))
        } catch { throw invalid }
    }

    // Whitelist acknowledgement fields. Never echo typed text, remote error
    // messages or a raw response, and never replay after an ambiguous outcome.
    static func dispatch(_ request: PreviewInputRequest,
                         call: (String, JSONValue) throws -> JSONValue) throws -> CLIOutput {
        let params = try JSONValue(encoding: request)
        do {
            struct Ack: Decodable {
                let dispatched: Bool
                let effect: String
                let session: String?
                let epoch, seq: UInt64?
            }
            let ack = try call("preview.input", params).decode(Ack.self)
            guard ack.dispatched, ack.effect == "unverified",
                  ack.session == nil || ack.session == request.session,
                  ack.epoch == nil || ack.epoch == request.epoch else { return failure() }
            var receipt: [String: JSONValue] = [
                "dispatched": .bool(true), "effect": .string("unverified"), "verified": .bool(false)
            ]
            receipt["epoch"] = ack.epoch.map(JSONValue.unsigned)
            receipt["seq"] = ack.seq.map(JSONValue.unsigned)
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        } catch let error as JSONRPCError {
            return failure(rpcCode: error.code)
        } catch { return failure() }
    }

    private static func failure(rpcCode: Int? = nil) -> CLIOutput {
        let code = rpcCode.map { ",\"rpcCode\":\($0)" } ?? ""
        let receipt = #"{"ok":false,"verified":false,"effect":"unverified","outcome":"unknown","retryable":false,"hint":"Inspect a fresh frame before further input. Never replay this action."\#(code)}"#
        return CLIOutput(stdout: receipt + "\n", stderr: "", exitCode: 1)
    }
}
