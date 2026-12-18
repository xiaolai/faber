import FaberSpecRegistry
import Foundation

enum SkillTarget: String, CaseIterable, Codable, Equatable, Sendable {
    case agy
    case codex
    case claude
    case cursor

    var defaultRelativeSkillPath: String {
        switch self {
        case .agy:
            return ".gemini/antigravity/skills/faber/SKILL.md"
        case .codex:
            return ".codex/skills/faber/SKILL.md"
        case .claude:
            return ".claude/skills/faber/SKILL.md"
        case .cursor:
            return ".cursor/skills/faber/SKILL.md"
        }
    }

    func skillFileURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory.appendingPathComponent(defaultRelativeSkillPath)
    }
}

enum SkillSubcommand: Equatable, Sendable {
    case print(json: Bool)
    case install(targets: [SkillTarget], customDir: String?, force: Bool, json: Bool)
    case status(targets: [SkillTarget], customDir: String?, json: Bool)
}

struct SkillPrintReceipt: Codable, Equatable, Sendable {
    let name: String
    let version: String
    let sha256: String
    let content: String
}

struct SkillTargetInstallResult: Codable, Equatable, Sendable {
    let target: String
    let path: String
    let status: String // "installed", "updated", "up_to_date"
    let sha256: String
}

struct SkillInstallReceipt: Codable, Equatable, Sendable {
    let version: String
    let bundledSha256: String
    let results: [SkillTargetInstallResult]
}

struct SkillTargetStatus: Codable, Equatable, Sendable {
    let target: String
    let path: String
    let installed: Bool
    let upToDate: Bool
    let installedSha256: String?
}

struct SkillStatusReceipt: Codable, Equatable, Sendable {
    let version: String
    let bundledSha256: String
    let targets: [SkillTargetStatus]
}

enum SkillCommands {
    static var bundledSkillData: Data {
        Data(PackageResources.SKILL_md)
    }

    static var bundledSkillContent: String {
        String(decoding: bundledSkillData, as: UTF8.self)
    }

    static var bundledSkillSHA256: String {
        PureSwiftSHA256.hexDigest(of: bundledSkillData)
    }

    // MARK: - Parser

    static func parse(_ args: [String]) throws -> CLICommand {
        guard let first = args.first else {
            return .help(subcommand: "skill")
        }
        if first == "-h" || first == "--help" || first == "help" {
            return .help(subcommand: "skill")
        }

        let rest = Array(args.dropFirst())
        switch first {
        case "print":
            var json = false
            for arg in rest {
                if arg == "-h" || arg == "--help" {
                    return .help(subcommand: "skill")
                } else if arg == "--json" {
                    json = true
                } else {
                    throw CLIError.usage("Unexpected argument '\(arg)' for 'skill print'.")
                }
            }
            return .skill(.print(json: json))

        case "install":
            guard let opts = try parseTargetOptions(rest, subcommand: "install", allowForce: true) else {
                return .help(subcommand: "skill")
            }
            return .skill(.install(targets: opts.targets, customDir: opts.customDir, force: opts.force, json: opts.json))

        case "status":
            guard let opts = try parseTargetOptions(rest, subcommand: "status", allowForce: false) else {
                return .help(subcommand: "skill")
            }
            return .skill(.status(targets: opts.targets, customDir: opts.customDir, json: opts.json))

        default:
            throw CLIError.usage("Unknown 'skill' subcommand '\(first)'. Valid subcommands: print, install, status.")
        }
    }

    private struct ParsedTargetOptions {
        let targets: [SkillTarget]
        let customDir: String?
        let force: Bool
        let json: Bool
    }

    private static func parseTargetOptions(
        _ args: [String],
        subcommand: String,
        allowForce: Bool
    ) throws -> ParsedTargetOptions? {
        var targets: [SkillTarget]?
        var customDir: String?
        var force = false
        var json = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "-h" || arg == "--help" {
                return nil
            } else if arg == "--json" {
                json = true
                i += 1
            } else if allowForce && (arg == "--force" || arg == "-f") {
                force = true
                i += 1
            } else if let (flag, inlineValue) = CLIParser.splitFlag(arg) {
                switch flag {
                case "--target":
                    let raw = try CLIParser.consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    targets = try parseSkillTargets(raw)
                case "--dir":
                    let raw = try CLIParser.consumeValue(flag: flag, inlineValue: inlineValue, args: args, index: &i)
                    guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw CLIError.usage("Option '--dir' requires a non-blank directory path.")
                    }
                    customDir = raw
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'skill \(subcommand)'.")
                }
            } else {
                throw CLIError.usage("Unexpected positional argument '\(arg)' for 'skill \(subcommand)'.")
            }
        }

        if targets != nil && customDir != nil {
            throw CLIError.usage("Cannot combine '--target' with '--dir' in 'skill \(subcommand)'.")
        }
        return ParsedTargetOptions(
            targets: targets ?? SkillTarget.allCases,
            customDir: customDir,
            force: force,
            json: json
        )
    }

    private static func parseSkillTargets(_ raw: String) throws -> [SkillTarget] {
        let tokens = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            throw CLIError.usage("Option '--target' requires at least one target (agy, codex, claude, cursor, all).")
        }
        var result: [SkillTarget] = []
        var seen = Set<SkillTarget>()
        for token in tokens {
            if token == "all" {
                for target in SkillTarget.allCases where seen.insert(target).inserted {
                    result.append(target)
                }
                continue
            }
            guard let parsed = SkillTarget(rawValue: token) else {
                let valid = SkillTarget.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIError.usage("Unknown skill target '\(token)'. Valid targets: \(valid), all.")
            }
            if seen.insert(parsed).inserted {
                result.append(parsed)
            }
        }
        return result
    }

    // MARK: - Execution

    private enum PlannedAction {
        case install
        case update
        case upToDate
    }

    static func run(
        _ subcommand: SkillSubcommand,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> CLIOutput {
        switch subcommand {
        case .print(let json):
            let receipt = SkillPrintReceipt(
                name: "faber",
                version: CLIConstants.version,
                sha256: bundledSkillSHA256,
                content: bundledSkillContent
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            return CLIOutput(stdout: bundledSkillContent, stderr: "", exitCode: 0)

        case .install(let targets, let customDir, let force, let json):
            let destinations = resolveDestinations(targets: targets, customDir: customDir, homeDirectory: homeDirectory)
            let fm = FileManager.default
            let payload = bundledSkillData
            let expectedHash = bundledSkillSHA256

            // Phase 1: Pre-flight ALL destinations before mutating any file on disk.
            var plan: [(label: String, url: URL, action: PlannedAction)] = []
            for dest in destinations {
                var st = stat()
                if lstat(dest.url.path, &st) == 0 {
                    let mode = st.st_mode & S_IFMT
                    if mode == S_IFLNK {
                        throw CLIError.runtime("Refusing to overwrite symlink at '\(dest.url.path)'.")
                    }
                    if mode == S_IFDIR {
                        throw CLIError.runtime("Destination '\(dest.url.path)' is a directory, not a regular file.")
                    }
                    if mode != S_IFREG {
                        throw CLIError.runtime("Destination '\(dest.url.path)' is not a regular file.")
                    }
                    let existingData = try Data(contentsOf: dest.url)
                    let existingHash = PureSwiftSHA256.hexDigest(of: existingData)
                    if existingHash == expectedHash {
                        plan.append((dest.label, dest.url, .upToDate))
                    } else if !force {
                        throw CLIError.runtime(
                            "Existing skill at '\(dest.url.path)' differs from bundled skill. Pass --force to overwrite."
                        )
                    } else {
                        plan.append((dest.label, dest.url, .update))
                    }
                } else {
                    let err = errno
                    guard err == ENOENT else {
                        throw CLIError.runtime("Cannot inspect '\(dest.url.path)': \(String(cString: strerror(err))).")
                    }
                    try preflightParentDirectory(for: dest.url)
                    plan.append((dest.label, dest.url, .install))
                }
            }

            // Phase 2: Execute planned writes only after all targets pass pre-flight.
            var results: [SkillTargetInstallResult] = []
            for item in plan {
                let status: String
                switch item.action {
                case .upToDate:
                    status = "up_to_date"
                case .update:
                    try payload.write(to: item.url, options: .atomic)
                    status = "updated"
                case .install:
                    try fm.createDirectory(at: item.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let writeOptions: Data.WritingOptions = force ? .atomic : .withoutOverwriting
                    try payload.write(to: item.url, options: writeOptions)
                    status = "installed"
                }
                results.append(SkillTargetInstallResult(
                    target: item.label,
                    path: item.url.path,
                    status: status,
                    sha256: expectedHash
                ))
            }

            let receipt = SkillInstallReceipt(
                version: CLIConstants.version,
                bundledSha256: expectedHash,
                results: results
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            var lines = ["Faber skill v\(CLIConstants.version) (\(expectedHash.prefix(12))):"]
            for r in results {
                lines.append("  [\(r.status)] \(r.target) -> \(r.path)")
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)

        case .status(let targets, let customDir, let json):
            let destinations = resolveDestinations(targets: targets, customDir: customDir, homeDirectory: homeDirectory)
            let expectedHash = bundledSkillSHA256

            var statuses: [SkillTargetStatus] = []
            for dest in destinations {
                var st = stat()
                if lstat(dest.url.path, &st) == 0,
                   (st.st_mode & S_IFMT) == S_IFREG,
                   let existingData = try? Data(contentsOf: dest.url)
                {
                    let hash = PureSwiftSHA256.hexDigest(of: existingData)
                    statuses.append(SkillTargetStatus(
                        target: dest.label,
                        path: dest.url.path,
                        installed: true,
                        upToDate: hash == expectedHash,
                        installedSha256: hash
                    ))
                } else {
                    statuses.append(SkillTargetStatus(
                        target: dest.label,
                        path: dest.url.path,
                        installed: false,
                        upToDate: false,
                        installedSha256: nil
                    ))
                }
            }

            let receipt = SkillStatusReceipt(
                version: CLIConstants.version,
                bundledSha256: expectedHash,
                targets: statuses
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            var lines = ["Faber skill status (bundled v\(CLIConstants.version), sha256 \(expectedHash.prefix(12))):"]
            for s in statuses {
                let badge = s.installed ? (s.upToDate ? "up_to_date" : "outdated") : "not_installed"
                lines.append("  [\(badge)] \(s.target) -> \(s.path)")
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
        }
    }

    private static func preflightParentDirectory(for fileURL: URL) throws {
        var dir = fileURL.deletingLastPathComponent().standardizedFileURL
        while true {
            var st = stat()
            if stat(dir.path, &st) == 0 {
                guard (st.st_mode & S_IFMT) == S_IFDIR else {
                    throw CLIError.runtime("Cannot create skill directory beneath non-directory '\(dir.path)'.")
                }
                guard access(dir.path, W_OK | X_OK) == 0 else {
                    throw CLIError.runtime("Parent directory '\(dir.path)' is not writable.")
                }
                return
            }
            let err = errno
            guard err == ENOENT else {
                throw CLIError.runtime("Cannot inspect parent directory '\(dir.path)': \(String(cString: strerror(err))).")
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path {
                throw CLIError.runtime("No existing parent directory found for '\(fileURL.path)'.")
            }
            dir = parent
        }
    }

    private static func resolveDestinations(
        targets: [SkillTarget],
        customDir: String?,
        homeDirectory: URL
    ) -> [(label: String, url: URL)] {
        if let customDir {
            let expanded = (customDir as NSString).expandingTildeInPath
            let baseURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            let skillURL = baseURL.appendingPathComponent("faber/SKILL.md")
            return [("custom", skillURL)]
        }
        return targets.map { ($0.rawValue, $0.skillFileURL(homeDirectory: homeDirectory)) }
    }
}
