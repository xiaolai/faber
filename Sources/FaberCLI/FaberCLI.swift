import Foundation

@main
struct FaberCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let output = CLIRunner.run(arguments: args)
        if !output.stdout.isEmpty {
            fputs(output.stdout, stdout)
        }
        if !output.stderr.isEmpty {
            fputs(output.stderr, stderr)
        }
        if output.exitCode != 0 {
            exit(output.exitCode)
        }
    }
}
