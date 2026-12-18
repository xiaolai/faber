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
            var plan: [(label: String, url: URL, canonicalURL: URL, action: PlannedAction, isAlias: Bool)] = []
            var plannedByCanonicalPath: [String: PlannedAction] = [:]

            for dest in destinations {
                let canonicalURL = try preflightAndCanonicalize(fileURL: dest.url)
                let canonicalKey = canonicalURL.path

                if let existingAction = plannedByCanonicalPath[canonicalKey] {
                    plan.append((dest.label, dest.url, canonicalURL, existingAction, true))
                    continue
                }

                var st = stat()
                let action: PlannedAction
                if lstat(canonicalURL.path, &st) == 0 {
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
                    let existingData = try Data(contentsOf: canonicalURL)
                    let existingHash = PureSwiftSHA256.hexDigest(of: existingData)
                    if existingHash == expectedHash {
                        action = .upToDate
                    } else if !force {
                        throw CLIError.runtime(
                            "Existing skill at '\(dest.url.path)' differs from bundled skill. Pass --force to overwrite."
                        )
                    } else {
                        action = .update
                    }
                } else {
                    let err = errno
                    guard err == ENOENT else {
                        throw CLIError.runtime("Cannot inspect '\(dest.url.path)': \(String(cString: strerror(err))).")
                    }
                    action = .install
                }

                plannedByCanonicalPath[canonicalKey] = action
                plan.append((dest.label, dest.url, canonicalURL, action, false))
            }

            // Phase 2: Execute planned writes only after all targets pass pre-flight.
            var results: [SkillTargetInstallResult] = []
            for item in plan {
                let status: String
                switch item.action {
                case .upToDate:
                    status = "up_to_date"
                case .update:
                    if !item.isAlias {
                        try payload.write(to: item.canonicalURL, options: .atomic)
                    }
                    status = "updated"
                case .install:
                    if !item.isAlias {
                        try fm.createDirectory(at: item.canonicalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        let writeOptions: Data.WritingOptions = force ? .atomic : .withoutOverwriting
                        try payload.write(to: item.canonicalURL, options: writeOptions)
                    }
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
                if lstat(dest.url.path, &st) == 0 {
                    let mode = st.st_mode & S_IFMT
                    guard mode == S_IFREG else {
                        throw CLIError.runtime("Skill path '\(dest.url.path)' is not a regular file.")
                    }
                    let existingData: Data
                    do {
                        existingData = try Data(contentsOf: dest.url)
                    } catch {
                        throw CLIError.runtime("Cannot read skill at '\(dest.url.path)': \(error.localizedDescription)")
                    }
                    let hash = PureSwiftSHA256.hexDigest(of: existingData)
                    statuses.append(SkillTargetStatus(
                        target: dest.label,
                        path: dest.url.path,
                        installed: true,
                        upToDate: hash == expectedHash,
                        installedSha256: hash
                    ))
                } else {
                    let err = errno
                    guard err == ENOENT else {
                        throw CLIError.runtime("Cannot inspect skill at '\(dest.url.path)': \(String(cString: strerror(err))).")
                    }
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

    /// Walks every ancestor component of `fileURL`'s parent directory using `lstat` so dangling
    /// or non-directory intermediate symlinks fail preflight immediately, checks writability on the
    /// deepest existing directory, and returns the canonicalized destination URL for deduplication.
    private static func preflightAndCanonicalize(fileURL: URL) throws -> URL {
        let parentURL = fileURL.deletingLastPathComponent().standardizedFileURL
        let components = parentURL.pathComponents
        guard !components.isEmpty else {
            throw CLIError.runtime("Invalid destination path '\(fileURL.path)'.")
        }

        var currentPath = ""
        var deepestExistingDir: String?
        var missingTail: [String] = []

        for (index, comp) in components.enumerated() {
            if !missingTail.isEmpty {
                missingTail.append(comp)
                continue
            }
            if index == 0 && comp == "/" {
                currentPath = "/"
            } else if currentPath == "/" {
                currentPath = "/" + comp
            } else {
                currentPath = currentPath.isEmpty ? comp : "\(currentPath)/\(comp)"
            }

            var st = stat()
            if lstat(currentPath, &st) == 0 {
                let mode = st.st_mode & S_IFMT
                if mode == S_IFLNK {
                    var targetSt = stat()
                    guard stat(currentPath, &targetSt) == 0, (targetSt.st_mode & S_IFMT) == S_IFDIR else {
                        throw CLIError.runtime("Dangling or non-directory symlink at '\(currentPath)'.")
                    }
                    deepestExistingDir = currentPath
                } else if mode == S_IFDIR {
                    deepestExistingDir = currentPath
                } else {
                    throw CLIError.runtime("Cannot create skill directory beneath non-directory '\(currentPath)'.")
                }
            } else {
                let err = errno
                guard err == ENOENT else {
                    throw CLIError.runtime("Cannot inspect parent directory '\(currentPath)': \(String(cString: strerror(err))).")
                }
                missingTail.append(comp)
            }
        }

        guard let existingDir = deepestExistingDir else {
            throw CLIError.runtime("No existing parent directory found for '\(fileURL.path)'.")
        }
        guard access(existingDir, W_OK | X_OK) == 0 else {
            throw CLIError.runtime("Parent directory '\(existingDir)' is not writable.")
        }

        var canonical = URL(fileURLWithPath: existingDir, isDirectory: true).resolvingSymlinksInPath()
        for tail in missingTail {
            canonical = canonical.appendingPathComponent(tail, isDirectory: true)
        }
        return canonical.appendingPathComponent(fileURL.lastPathComponent, isDirectory: false)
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
