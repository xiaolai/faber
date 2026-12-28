import FaberRust
import FaberRuntime
import Foundation

// MARK: - Subcommand AST

enum RoutesSubcommand: Equatable, Sendable {
    case list(repoPath: String, json: Bool)
    case validate(repoPath: String, json: Bool)
    case initManifest(repoPath: String, appName: String?, scheme: String?, force: Bool, json: Bool)
}

// MARK: - JSON Receipts

struct RoutesListReceipt: Codable, Sendable {
    let manifestPath: String
    let app: String
    let deepLinkScheme: String
    let routeCount: Int
    let flowCount: Int
    let routes: [RouteDefinition]
    let flows: [RouteFlow]
}

struct RoutesInitReceipt: Codable, Sendable {
    let manifestPath: String
    let app: String
    let deepLinkScheme: String
    let routeCount: Int
    let flowCount: Int
}

// MARK: - Routes Command Handlers

enum RoutesCommands {
    private static let deprecationNotice = "WARNING: 'faber routes' and contracts/faber.routes.json are [DEPRECATED — use faber.yaml].\n"

    static func run(_ subcommand: RoutesSubcommand) throws -> CLIOutput {
        let output: CLIOutput
        switch subcommand {
        case .list(let repoPath, let json):
            output = try runList(repoPath: repoPath, json: json)
        case .validate(let repoPath, let json):
            output = try runValidate(repoPath: repoPath, json: json)
        case .initManifest(let repoPath, let appName, let scheme, let force, let json):
            output = try runInit(repoPath: repoPath, appName: appName, scheme: scheme, force: force, json: json)
        }
        return CLIOutput(
            stdout: output.stdout,
            stderr: deprecationNotice + output.stderr,
            exitCode: output.exitCode
        )
    }

    private static func resolveManifestURL(from path: String) -> URL {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if url.pathExtension.lowercased() == "json" {
            return url
        }
        return RouteManifest.manifestURL(inRepo: url)
    }

    private static func runList(repoPath: String, json: Bool) throws -> CLIOutput {
        let manifestURL = resolveManifestURL(from: repoPath)
        let manifest = try RouteManifest.load(from: manifestURL)

        let receipt = RoutesListReceipt(
            manifestPath: manifestURL.path,
            app: manifest.app,
            deepLinkScheme: manifest.deepLinkScheme,
            routeCount: manifest.routes.count,
            flowCount: manifest.flows.count,
            routes: manifest.routes,
            flows: manifest.flows
        )

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        var lines: [String] = [
            "Routes for \(manifest.app) (\(manifest.deepLinkScheme)://) — \(manifest.routes.count) routes, \(manifest.flows.count) flows",
        ]
        for route in manifest.routes {
            let platforms = route.platforms.map(\.rawValue).joined(separator: ",")
            let fixtures = route.fixtures.map(\.name).joined(separator: ",")
            lines.append("  [\(route.group)] \(route.id) -> \(route.deepLink) (platforms=\(platforms); fixtures=\(fixtures))")
        }
        if !manifest.flows.isEmpty {
            lines.append("Flows:")
            for flow in manifest.flows {
                lines.append("  \(flow.id): \(flow.title) (\(flow.steps.count) steps)")
            }
        }
        return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
    }

    private static func runValidate(repoPath: String, json: Bool) throws -> CLIOutput {
        let manifestURL = resolveManifestURL(from: repoPath)
        let manifest = try RouteManifest.load(from: manifestURL)
        let result = RouteValidator.validate(manifest, manifestPath: manifestURL.path)
        let exitCode: Int32 = result.valid ? 0 : 1

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(result) + "\n", stderr: "", exitCode: exitCode)
        }

        var lines: [String] = [
            "ROUTES VALIDATE \(result.valid ? "PASS" : "FAIL"): \(manifestURL.path) (routes=\(result.routeCount), flows=\(result.flowCount), errors=\(result.errorCount), warnings=\(result.warningCount))",
        ]
        for diag in result.diagnostics {
            lines.append("  - [\(diag.severity.rawValue.uppercased())] [\(diag.code)] \(diag.path): \(diag.message)")
        }
        if result.valid {
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
        }
        return CLIOutput(stdout: "", stderr: lines.joined(separator: "\n") + "\n", exitCode: 1)
    }

    private static func runInit(
        repoPath: String,
        appName: String?,
        scheme: String?,
        force: Bool,
        json: Bool
    ) throws -> CLIOutput {
        let fm = FileManager.default
        let repoURL = URL(fileURLWithPath: repoPath).standardizedFileURL
        let manifestURL = RouteManifest.manifestURL(inRepo: repoURL)

        let plan = faber_route_start_v1(fm.fileExists(atPath: manifestURL.path), force,
                                       appName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        if plan == 0 {
            throw CLIError.runtime("Route manifest already exists at '\(manifestURL.path)'. Pass --force to overwrite.")
        }

        let resolvedApp = plan == 2 ? (appName ?? repoURL.lastPathComponent) : repoURL.lastPathComponent
        let manifest = RouteManifest.starter(app: resolvedApp, deepLinkScheme: scheme)
        try manifest.save(to: manifestURL)

        let receipt = RoutesInitReceipt(
            manifestPath: manifestURL.path,
            app: manifest.app,
            deepLinkScheme: manifest.deepLinkScheme,
            routeCount: manifest.routes.count,
            flowCount: manifest.flows.count
        )

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }

        return CLIOutput(
            stdout: "Initialized starter route manifest at \(manifestURL.path) (\(manifest.routes.count) routes, \(manifest.flows.count) flows).\n",
            stderr: "",
            exitCode: 0
        )
    }
}

// MARK: - Routes CLI Parsing

extension CLIParser {
    static func parseRoutes(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            return .help(subcommand: "routes")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "-h", "--help", "help":
            return .help(subcommand: "routes")
        case "list":
            var repoPath: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "routes")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'routes list'.")
                    }
                } else if repoPath == nil {
                    repoPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'routes list'.")
                }
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'routes list'.")
            }
            return .routes(.list(repoPath: repo, json: json))

        case "validate":
            var repoPath: String?
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "routes")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'routes validate'.")
                    }
                } else if repoPath == nil {
                    repoPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'routes validate'.")
                }
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'routes validate'.")
            }
            return .routes(.validate(repoPath: repo, json: json))

        case "init":
            var repoPath: String?
            var appName: String?
            var scheme: String?
            var force = false
            var json = false
            var i = 0
            while i < rest.count {
                let arg = rest[i]
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "routes")
                } else if arg == "--json" {
                    json = true
                    i += 1
                } else if arg == "--force" || arg == "-f" {
                    force = true
                    i += 1
                } else if let (flag, inlineValue) = splitFlag(arg) {
                    switch flag {
                    case "--repo":
                        repoPath = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--app":
                        appName = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    case "--scheme":
                        scheme = try consumeValue(flag: flag, inlineValue: inlineValue, args: rest, index: &i)
                    default:
                        throw CLIError.usage("Unknown option '\(flag)' for 'routes init'.")
                    }
                } else if repoPath == nil {
                    repoPath = arg
                    i += 1
                } else {
                    throw CLIError.usage("Unexpected positional argument '\(arg)' for 'routes init'.")
                }
            }
            guard let repo = repoPath, !repo.isEmpty else {
                throw CLIError.usage("Missing required --repo <path> option for 'routes init'.")
            }
            return .routes(.initManifest(repoPath: repo, appName: appName, scheme: scheme, force: force, json: json))

        default:
            throw CLIError.usage("Unknown 'routes' subcommand '\(sub)'. Valid subcommands: list, validate, init.")
        }
    }

}
