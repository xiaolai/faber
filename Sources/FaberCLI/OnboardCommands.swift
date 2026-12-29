import FaberCore
import FaberDaemonCore
import FaberProtocol
import Foundation

struct DoctorCommandOptions: Equatable, Sendable {
    var platform: FaberPlatform?
    var layer: DoctorLayer = .all
    var projectDir: String?
    var deep: Bool = false
    var fix: Bool = false
    var cached: Bool = false
    var bundlePath: String?
    var anonymize: Bool = false
    var includeErrorLimit: Int = 20
    var json: Bool = false
}

enum OnboardVerb: Equatable, Sendable {
    case status(dir: String?, json: Bool)
    case scan(dir: String?, lan: Bool, ai: Bool, json: Bool)
    case plan(dir: String?, json: Bool)
    case apply(OnboardApplyRequest, json: Bool)
    case pair(discover: Bool, host: String?, platforms: [String], installHelpers: Bool, dryRun: Bool, json: Bool)
    case ai(action: String, provider: String?, kind: String?, baseURL: String?, model: String?, allowCloudAI: Bool, json: Bool)
    case project(
        dir: String?,
        write: Bool,
        repair: Bool,
        dryRun: Bool,
        archetype: GoldenShellArchetype? = nil,
        platforms: [FaberPlatform] = [],
        withShell: Bool = false,
        name: String? = nil,
        force: Bool = false,
        json: Bool
    )
    case verify(dir: String?, platform: FaberPlatform?, deep: Bool, json: Bool)
}

extension OrthogonalCommands {
    static func onboard(_ verb: OnboardVerb) throws -> CLIOutput {
        let paths = ProcessInfo.processInfo.environment["FABER_HOME"].flatMap {
            $0.isEmpty ? nil : DaemonPaths(rootURL: URL(fileURLWithPath: $0))
        } ?? .standard
        let service: OnboardingService
        do {
            service = try OnboardingService(paths: paths, cliVersion: CLIConstants.version)
        } catch {
            throw CLIError.infra("Cannot initialize onboarding service: \(error.localizedDescription)")
        }

        switch verb {
        case .status(let dir, let json):
            let envelope = try service.status(projectDir: dir)
            return emit(envelope, exit: envelope.exitCode, json: json, plain: formatOnboardPlain(envelope))
        case .scan(let dir, let lan, let ai, let json):
            let envelope = try service.scan(projectDir: dir, includeLAN: lan, includeAI: ai)
            return emit(envelope, exit: envelope.exitCode, json: json, plain: formatOnboardPlain(envelope))
        case .plan(let dir, let json):
            let envelope = try service.plan(projectDir: dir)
            return emit(envelope, exit: envelope.exitCode, json: json, plain: formatOnboardPlain(envelope))
        case .apply(let request, let json):
            let envelope = try service.apply(request)
            return emit(envelope, exit: envelope.exitCode, json: json, plain: formatOnboardPlain(envelope))
        case .pair(let discover, let host, let platforms, let installHelpers, let dryRun, let json):
            let envelope = try service.pair(
                discover: discover,
                host: host,
                platforms: platforms,
                installHelpers: installHelpers,
                dryRun: dryRun
            )
            return emit(envelope, exit: envelope.exitCode, json: json, plain: formatOnboardPlain(envelope))
        case .ai(let action, let provider, let kind, let baseURL, let model, let allowCloudAI, let json):
            return try onboardAI(
                paths: paths,
                action: action,
                provider: provider,
                kind: kind,
                baseURL: baseURL,
                model: model,
                allowCloudAI: allowCloudAI,
                json: json
            )
        case .project(let dir, let write, let repair, let dryRun, let archetype, let platforms, let withShell, let name, let force, let json):
            return try onboardProject(
                paths: paths,
                dir: dir,
                write: write,
                repair: repair,
                dryRun: dryRun,
                archetype: archetype,
                platforms: platforms,
                withShell: withShell,
                name: name,
                force: force,
                json: json
            )
        case .verify(let dir, let platform, let deep, let json):
            let envelope = try service.verify(projectDir: dir, platform: platform, deep: deep)
            return emit(envelope, exit: envelope.exitCode, json: json, plain: formatOnboardPlain(envelope))
        }
    }

    static func formatDoctorPlain(_ report: DoctorReport) -> String {
        var lines: [String] = []
        lines.append("Faber Doctor v\(report.schemaVersion) — \(report.overallStatus.uppercased()) (tier=\(report.readinessTier.rawValue), mode=\(report.mode), \(report.durationMs)ms)")
        if let layers = report.layers {
            if let d = layers.daemonIpcShm {
                let ver = d.daemonVersion ?? "offline"
                let drift = d.versionDrift ? " [VERSION DRIFT vs \(d.cliVersion)]" : ""
                let poll = d.workbenchStatePolluted ? " [TEMP POLLUTION]" : ""
                lines.append("1. Daemon & IPC/SHM: \(d.running ? "running" : "offline") (mode=\(d.mode), faberd=\(ver), shmOrphans=\(d.reviewShmOrphans), staleLocks=\(d.staleLocks))\(drift)\(poll)")
            }
            if let v = layers.localVmsAndEmulators {
                let freeGiB = v.diskFreeBytes / (1 << 30)
                lines.append("2. Local VMs & Emulators: arch=\(v.hostArch), free=\(freeGiB)GiB, activeVMs=\(v.activeVMs), tools=\(v.detectedTools.isEmpty ? "none" : v.detectedTools.joined(separator: ","))")
            }
            if let l = layers.lanRunnersAndHelpers {
                let valid = l.configValid ? "ok" : "INVALID"
                lines.append("3. LAN/SSH Runners & Helpers: config=\(valid), reachable=\(l.reachable)/\(l.configured)")
            }
            if let a = layers.aiProviders {
                lines.append("4. AI Providers (Optional): status=\(a.status), configured=\(a.configured), localDetected=\(a.detectedLocal.count)")
            }
            if let p = layers.projectAndErrors {
                if let active = p.activeProject {
                    lines.append("5. Project & Errors: \(active.loadStatus) (\(active.readyTargets) ready, quarantined=\(active.quarantined.isEmpty ? "none" : active.quarantined.joined(separator: ",")), errors=\(p.recentErrors.count))")
                } else {
                    lines.append("5. Project & Errors: no active project (errors=\(p.recentErrors.count))")
                }
            }
        }
        if !report.platforms.isEmpty {
            lines.append("Platforms:")
            for p in report.platforms {
                let scope = p.attestationScope == "remoteRunner" ? " [remoteRunner, localTeardown=false]" : ""
                let hint = p.remediation.map { " — \($0)" } ?? ""
                lines.append("  \(p.platform.rawValue): \(p.status) (\(p.transport))\(scope)\(hint)")
            }
        }
        if !report.fixesApplied.isEmpty {
            lines.append("Fixes:")
            for fix in report.fixesApplied {
                lines.append("  [\(fix.applied ? "OK" : "FAIL")] \(fix.description)")
            }
        }
        if !report.recommendedActions.isEmpty {
            lines.append("Next Commands:")
            for (idx, action) in report.recommendedActions.prefix(8).enumerated() {
                lines.append("  \(idx + 1). \(action.command)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func formatOnboardPlain(_ envelope: AgentEnvelope<OnboardPlanPayload>) -> String {
        var lines: [String] = []
        lines.append("[\(envelope.readinessTier.rawValue)] \(envelope.summary)")
        if let peers = envelope.data.discoveredPeers, !peers.isEmpty {
            lines.append("Discovered Peers (never auto-connected):")
            for peer in peers {
                let osTag = peer.osHint.map { " [\($0)]" } ?? ""
                lines.append("  - \(peer.host) (\(peer.source.rawValue))\(osTag)")
            }
        }
        if let pairing = envelope.data.pairing {
            lines.append("Pairing: host=\(pairing.host), status=\(pairing.status.rawValue), attestation=\(pairing.attestationStatus) [scope=\(pairing.attestationScope), localTeardown=\(pairing.verifiedLocalTeardown)]")
            for helper in pairing.helperResults {
                lines.append("  Helper \(helper.platform)/\(helper.helper): verified=\(helper.verified) — \(helper.detail)")
            }
        }
        if let reason = envelope.blockingReason {
            lines.append("Blocking: \(reason)")
        }
        if let rem = envelope.remediation, let cmd = rem.command {
            lines.append("Remediation: \(rem.title) -> \(cmd)")
        }
        if !envelope.nextActions.isEmpty {
            lines.append("Next Commands:")
            for (idx, action) in envelope.nextActions.prefix(8).enumerated() {
                lines.append("  \(idx + 1). \(action.command)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension CLIParser {
    static func parseOnboard(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else {
            throw CLIError.usage("Usage: faber onboard <status|scan|plan|apply|pair|ai|project|verify> [options] [--json]")
        }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "onboard") }
        let rest = Array(args.dropFirst())
        var dir: String?
        var json = false
        var dryRun = false
        var explicitDryRun = false
        var autoAcceptLocal = false
        var skipDownloads = true
        var fixSafe = false
        var preferLan = false
        var allowDownloads = false
        var resume = false
        var lan = true
        var ai = true
        var discover = false
        var host: String?
        var platforms: [String] = []
        var installHelpers = false
        var write = false
        var repair = false
        var deep = false
        var singlePlatform: FaberPlatform?
        var repeatedPlatforms: [FaberPlatform] = []
        var archetype: GoldenShellArchetype?
        var withShell = false
        var force = false
        var projectName: String?
        var aiAction = "status"
        var provider: String?
        var kind: String?
        var baseURL: String?
        var model: String?
        var allowCloudAI = false

        var i = 0
        if verb == "ai", i < rest.count, !rest[i].hasPrefix("-") {
            aiAction = rest[i]
            i += 1
        }

        while i < rest.count {
            let arg = rest[i]
            if arg == "--json" { json = true; i += 1 }
            else if arg == "--dry-run" { dryRun = true; explicitDryRun = true; i += 1 }
            else if arg == "--auto-accept-local" { autoAcceptLocal = true; i += 1 }
            else if arg == "--skip-downloads" { skipDownloads = true; i += 1 }
            else if arg == "--allow-downloads" { allowDownloads = true; skipDownloads = false; i += 1 }
            else if arg == "--fix-safe" { fixSafe = true; i += 1 }
            else if arg == "--prefer-lan" { preferLan = true; i += 1 }
            else if arg == "--resume" { resume = true; i += 1 }
            else if arg == "--lan" { lan = true; i += 1 }
            else if arg == "--no-lan" { lan = false; i += 1 }
            else if arg == "--ai" { ai = true; i += 1 }
            else if arg == "--no-ai" { ai = false; i += 1 }
            else if arg == "--discover" { discover = true; i += 1 }
            else if arg == "--install-helpers" { installHelpers = true; i += 1 }
            else if arg == "--write" { write = true; i += 1 }
            else if arg == "--repair" { repair = true; i += 1 }
            else if arg == "--with-shell" { withShell = true; i += 1 }
            else if arg == "--force" || arg == "-f" { force = true; i += 1 }
            else if arg == "--deep" { deep = true; i += 1 }
            else if arg == "--allow-cloud-ai" { allowCloudAI = true; i += 1 }
            else if arg == "-h" || arg == "--help" { return .help(subcommand: "onboard") }
            else if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--dir":
                    dir = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--host":
                    host = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--platforms":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                    platforms = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                case "--platform":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                    if raw == "all" {
                        singlePlatform = nil
                    } else {
                        let parsed = try faberPlatform(raw)
                        singlePlatform = parsed
                        repeatedPlatforms.append(parsed)
                    }
                case "--archetype":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                    guard let parsed = GoldenShellArchetype(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
                        let valid = GoldenShellArchetype.allCases.map(\.rawValue).joined(separator: ", ")
                        throw CLIError.usage("Unknown archetype '\(raw)'. Valid archetypes: \(valid).")
                    }
                    archetype = parsed
                case "--name":
                    projectName = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--provider":
                    provider = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--kind":
                    kind = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--base-url":
                    baseURL = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                case "--model":
                    model = try consumeValue(flag: flag, inlineValue: inline, args: rest, index: &i)
                default:
                    throw CLIError.usage("Unknown option '\(flag)' for 'onboard \(verb)'.")
                }
            } else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'onboard \(verb)'.")
            }
        }

        switch verb {
        case "project":
            break
        default:
            if archetype != nil || withShell || force || projectName != nil {
                throw CLIError.usage("Options '--archetype', '--with-shell', '--name', and '--force' are only supported for 'onboard project'.")
            }
        }

        switch verb {
        case "status":
            return .onboard(.status(dir: dir, json: json))
        case "scan":
            return .onboard(.scan(dir: dir, lan: lan, ai: ai, json: json))
        case "plan":
            return .onboard(.plan(dir: dir, json: json))
        case "apply":
            let effectiveDryRun = explicitDryRun ? dryRun : !(autoAcceptLocal || fixSafe || allowDownloads)
            return .onboard(.apply(OnboardApplyRequest(
                projectDir: dir,
                platforms: platforms,
                dryRun: effectiveDryRun,
                autoAcceptLocal: autoAcceptLocal,
                skipDownloads: skipDownloads,
                fixSafe: fixSafe,
                preferLan: preferLan,
                allowDownloads: allowDownloads,
                resume: resume
            ), json: json))
        case "pair":
            return .onboard(.pair(discover: discover, host: host, platforms: platforms, installHelpers: installHelpers, dryRun: explicitDryRun ? dryRun : (host == nil), json: json))
        case "ai":
            guard ["status", "scan", "probe", "set", "remove"].contains(aiAction) else {
                throw CLIError.usage("Unknown onboard ai action '\(aiAction)'. Valid: status, scan, probe, set, remove.")
            }
            return .onboard(.ai(action: aiAction, provider: provider, kind: kind, baseURL: baseURL, model: model, allowCloudAI: allowCloudAI, json: json))
        case "project":
            var projectPlatforms = repeatedPlatforms
            if projectPlatforms.isEmpty && !platforms.isEmpty {
                projectPlatforms = try platforms.map { try faberPlatform($0) }
            }
            return .onboard(.project(
                dir: dir,
                write: write,
                repair: repair,
                dryRun: explicitDryRun ? dryRun : !(write || repair),
                archetype: archetype,
                platforms: projectPlatforms,
                withShell: withShell,
                name: projectName,
                force: force,
                json: json
            ))
        case "verify":
            let plat = singlePlatform ?? platforms.first.flatMap(FaberPlatform.init(rawValue:))
            return .onboard(.verify(dir: dir, platform: plat, deep: deep, json: json))
        default:
            throw CLIError.usage("Unknown onboard verb '\(verb)'. Valid: status, scan, plan, apply, pair, ai, project, verify.")
        }
    }
}
