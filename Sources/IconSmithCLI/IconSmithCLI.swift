import Foundation
import IconSmithCore

@main
struct IconSmithCLI {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") || args.contains("-h") || args.isEmpty {
            let targets = PlatformTarget.allCases.map(\.rawValue).joined(separator: ",")
            print("""
            icon-smith — Universal All-Platform Icon Factory
            Targets: \(targets)
            Usage:
              icon-smith --help
              icon-smith targets
            """)
            return
        }

        if args.first == "targets" {
            for target in PlatformTarget.allCases {
                print(target.rawValue)
            }
            return
        }

        fputs("icon-smith: unknown command '\(args.first ?? "")'\n", stderr)
        exit(2)
    }
}
