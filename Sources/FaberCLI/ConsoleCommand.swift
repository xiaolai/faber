import FaberProtocol
import Foundation

enum ConsoleCommand {
    static func parse(_ op: ConsoleOperation, _ args: [String]) throws -> CLICommand {
        let params = args.filter { $0 != "--json" }
        guard params.count == 2, params[0] == "--request" else {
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
}
