import FaberPortableCore
import Foundation

let args = Array(CommandLine.arguments.dropFirst())

if args.first == "mcp" {
    let server = PortableMCPServer()
    server.runStdio()
    Foundation.exit(0)
}

let result = PortableProbeCLI.run(arguments: args)
if !result.stdout.isEmpty {
    try? FileHandle.standardOutput.write(contentsOf: Data(result.stdout.utf8))
}
if !result.stderr.isEmpty {
    try? FileHandle.standardError.write(contentsOf: Data(result.stderr.utf8))
}
Foundation.exit(result.exitCode)
