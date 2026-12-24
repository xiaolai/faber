import FaberCore
import FaberDaemonCore
import FaberProtocol
import Foundation

enum ParityCommands {
    @TaskLocal static var stdin = FileHandle.standardInput
    @TaskLocal static var daemonClientOverride: FaberDaemonClient?
    private static let requestLimit = 64 * 1024

    struct InvalidRequest: Error, LocalizedError {
        let message: String

        var errorDescription: String? { message }

        init(_ message: String) {
            self.message = message
        }

        var receipt: ParityReceipt {
            .init(ok: false, code: "invalidRequest", message: message)
        }
    }

    static func parse(_ argument: String) throws -> ParityRequest {
        if argument == "-" {
            var bytes = Data()
            do {
                while bytes.count <= requestLimit,
                      let chunk = try stdin.read(upToCount: requestLimit + 1 - bytes.count), !chunk.isEmpty {
                    bytes.append(chunk)
                }
            } catch {
                throw InvalidRequest("Could not read the parity request from stdin.")
            }
            return try decode(bytes)
        }
        if ParityRequest.validURL(argument) {
            return ParityRequest(op: .open, url: argument, operationId: UUID().uuidString)
        }
        return try decode(Data(argument.utf8))
    }

    static func decodeObject(_ value: Any) throws -> ParityRequest {
        guard let object = value as? [String: Any], JSONSerialization.isValidJSONObject(object),
              let bytes = try? JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes) else {
            throw InvalidRequest("Expected a parity request JSON object.")
        }
        return try decode(bytes)
    }

    private static func decode(_ bytes: Data) throws -> ParityRequest {
        guard bytes.count <= requestLimit else { throw InvalidRequest("Parity request exceeds 64 KiB.") }
        do {
            return try JSONDecoder().decode(ParityRequest.self, from: bytes)
        } catch let error as ReviewValidationError {
            throw InvalidRequest(error.localizedDescription)
        } catch {
            throw InvalidRequest("Expected one parity request JSON object with valid fields.")
        }
    }

    static func run(_ request: ParityRequest) -> CLIOutput {
        if request.op == .describe { return output(.discovery) }
        let client = daemonClientOverride ?? FaberDaemonClient.forEnvironment()
        do {
            let params = try JSONValue(encoding: request)
            let result = try client.call("parity.run", params: params, autoLaunch: false, timeout: 90)
            let reply = try result.decode(ParityReceipt.self)
            if request.op == .frame, reply.ok, ParityFrames.validated(reply, for: request) == nil {
                return output(.init(ok: false, code: "gap", message: "Missing, stale or unreadable browser frame."))
            }
            return output(reply)
        } catch let error as POSIXError where error.code == .ENOENT || error.code == .ECONNREFUSED {
            let profile = FaberRuntimeProfile.current
            return output(.init(ok: false, code: "gap",
                                message: "Start \(profile.daemonName) and check '\(profile.cliName) daemon status --json'."))
        } catch let error as JSONRPCError where error.code == -32601 {
            return output(.init(ok: false, code: "gap", message: "Start a version of the Faber daemon that supports parity."))
        } catch {
            return output(.init(ok: false, code: "failed", message: "No valid parity receipt was received. Check board state before retrying."))
        }
    }

    static func output(_ receipt: ParityReceipt) -> CLIOutput {
        guard let text = try? CLIRunner.encodeJSON(receipt) else {
            return CLIOutput(stdout: "", stderr: "Failed to encode the parity receipt.\n", exitCode: 1)
        }
        let exitCode: Int32 = switch receipt.code {
        case "invalidRequest": 2
        case "gap": 3
        case "conflict": 4
        default: receipt.ok ? 0 : 1
        }
        return CLIOutput(stdout: text + "\n", stderr: "", exitCode: exitCode)
    }
}
