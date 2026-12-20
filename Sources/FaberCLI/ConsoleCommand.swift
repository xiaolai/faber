import FaberProtocol
import Foundation

enum ConsoleCommand {
    static func parse(_ op: ConsoleOperation, _ args: [String]) throws -> CLICommand {
        let params = args.first == "--json" ? Array(args.dropFirst()) : Array(args.dropLast())
        guard args.count == 3, args.first == "--json" || args.last == "--json",
              params[0] == "--request", params[1] != "--json" else {
            throw CLIError.usage("Provide --request <json|-> --json with session and epoch.")
        }
        let data = params[1] == "-" ? try FileHandle.standardInput.readToEnd() ?? Data() : Data(params[1].utf8)
        return try make(op, data)
    }

    static func make(_ op: ConsoleOperation, _ data: Data) throws -> CLICommand {
        guard let request = try? JSONDecoder().decode(ConsoleOverlayRequest.self, from: data),
              !request.session.isEmpty else { throw CLIError.usage("Invalid console request.") }
        return .target(.overlay(op, request))
    }

    static func dispatch(_ op: ConsoleOperation, _ request: ConsoleOverlayRequest,
                         call: (String, JSONValue) throws -> JSONValue) throws -> CLIOutput {
        do {
            let reply = try call(op.rawValue, JSONValue(encoding: request))
            return CLIOutput(stdout: try CLIRunner.encodeJSON(reply.decode(ConsoleOverlayState.self)) + "\n",
                             stderr: "", exitCode: 0)
        } catch let error as JSONRPCError {
            // Never echo note text, frame data or arbitrary remote diagnostics.
            let hint = op == .activate && error.code == -32602
                ? "Disconnect Screen Sharing, then check overlay.status and the current session and frame."
                : "Check overlay.status and the current session, epoch and annotation token."
            let result: [String: JSONValue] = [
                "ok": .bool(false), "rpcCode": try JSONValue(encoding: error.code),
                "message": .string("The daemon rejected " + op.rawValue + "."), "hint": .string(hint)
            ]
            return CLIOutput(stdout: try CLIRunner.encodeJSON(result) + "\n", stderr: "", exitCode: 1)
        }
    }
}
