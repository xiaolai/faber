import FaberCore
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation

extension OrthogonalCommands {
    static func onboardAI(
        paths: DaemonPaths,
        action: String,
        provider: String?,
        kind: String?,
        baseURL: String?,
        model: String?,
        allowCloudAI: Bool,
        json: Bool,
        keychain: FaberKeychainStore = FaberKeychainStore()
    ) throws -> CLIOutput {
        let service = AIProviderService(daemonRoot: paths.rootURL, keychain: keychain)
        let tier = currentReadinessTier(paths: paths)
        do {
            let payload: AIOnboardPayload
            switch action {
            case "status":
                payload = try service.status()
            case "scan":
                payload = try service.scan()
            case "probe":
                payload = try service.probe(providerID: provider, allowCloudAI: allowCloudAI)
                if let probe = payload.probe, !probe.capabilities.reachable {
                    let envelope = AgentEnvelope(
                        ok: false,
                        readinessTier: tier,
                        blockingReason: "AI_PROVIDER_UNREACHABLE",
                        retryable: true,
                        exitCode: 3,
                        summary: payload.note ?? "AI provider unreachable.",
                        remediation: AgentRemediation(
                            title: "Check local AI server or provider credentials",
                            command: "faber onboard ai scan --json",
                            safeAutoFix: false
                        ),
                        nextActions: [
                            AgentNextAction(id: "ai-scan", command: "faber onboard ai scan --json", safe: true, estimatedSeconds: 2),
                        ],
                        data: payload
                    )
                    return emit(envelope, exit: 3, json: json, plain: formatAIPlain(envelope))
                }
            case "set":
                guard let kind else {
                    throw CLIError.usage("Usage: faber onboard ai set --provider <id> --kind <ollama|lmstudio|openai_compat|anthropic|gemini|cli> [--base-url <url>] [--model <id>] [--allow-cloud-ai] [--json]")
                }
                let resolvedID = provider ?? kind.lowercased()
                let envKey = ProcessInfo.processInfo.environment["FABER_AI_API_KEY"]
                payload = try service.set(
                    id: resolvedID,
                    kind: kind,
                    baseURL: baseURL,
                    model: model,
                    apiKey: envKey,
                    allowCloudAI: allowCloudAI
                )
            case "remove":
                guard let provider, !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CLIError.usage("Usage: faber onboard ai remove --provider <id> [--json]")
                }
                payload = try service.remove(providerID: provider)
            default:
                throw CLIError.usage("Unknown onboard ai action '\(action)'. Valid: status, scan, probe, set, remove.")
            }

            let envelope = AgentEnvelope(
                ok: true,
                readinessTier: tier,
                blockingReason: nil,
                retryable: false,
                exitCode: 0,
                summary: payload.note ?? "AI provider command '\(action)' succeeded.",
                remediation: nil,
                nextActions: payload.configured.isEmpty && !payload.detectedLocal.isEmpty
                    ? payload.detectedLocal.prefix(2).map { cand in
                        AgentNextAction(
                            id: "use-\(cand.id)",
                            command: "faber onboard ai set --provider \(cand.id) --kind \(cand.kind.rawValue)\(cand.baseURL.map { " --base-url \($0)" } ?? "") --json",
                            safe: true,
                            estimatedSeconds: 1
                        )
                    }
                    : [],
                data: payload
            )
            return emit(envelope, exit: 0, json: json, plain: formatAIPlain(envelope))
        } catch let error as AIProviderError {
            let emptyPayload = AIOnboardPayload(
                action: action,
                optional: true,
                configPath: service.store.fileURL.path,
                configured: (try? service.store.load().providers) ?? [],
                note: error.localizedDescription
            )
            let exitCode: Int32 = (error.code == "AI_CLOUD_OPT_IN_REQUIRED") ? 3 : 1
            let remediation: AgentRemediation? = (error.code == "AI_CLOUD_OPT_IN_REQUIRED")
                ? AgentRemediation(
                    title: "Re-run with explicit --allow-cloud-ai opt-in",
                    command: "faber onboard ai \(action) --provider \(provider ?? "<id>")\(kind.map { " --kind \($0)" } ?? "") --allow-cloud-ai --json",
                    safeAutoFix: false
                )
                : nil
            let envelope = AgentEnvelope(
                ok: false,
                readinessTier: tier,
                blockingReason: error.code,
                retryable: false,
                exitCode: exitCode,
                summary: error.localizedDescription,
                remediation: remediation,
                nextActions: remediation?.command.map { [AgentNextAction(id: "ai-opt-in", command: $0, requiresHuman: true, safe: false)] } ?? [],
                data: emptyPayload
            )
            return emit(envelope, exit: exitCode, json: json, plain: formatAIPlain(envelope))
        }
    }

    static func onboardProject(
        paths: DaemonPaths,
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
    ) throws -> CLIOutput {
        let targetDir = dir ?? FileManager.default.currentDirectoryPath
        let tier = currentReadinessTier(paths: paths)
        if archetype != nil || withShell {
            if repair {
                throw CLIError.usage("Cannot combine '--repair' with '--archetype' or '--with-shell'.")
            }
            let shouldWrite = write && !dryRun
            let plan: GoldenShellPlan
            do {
                let scaffolded = try GoldenShellScaffolder.scaffold(
                    directory: targetDir,
                    archetype: archetype,
                    platforms: platforms,
                    name: name,
                    appId: nil,
                    write: shouldWrite,
                    force: force
                )
                plan = try EraCommands.lockGoldenShellPlan(scaffolded)
            } catch RepoInitError.runtime(let message) {
                throw CLIError.runtime(message)
            }
            let summary = plan.wroteFiles
                ? "Scaffolded \(plan.archetype) golden shell (\(plan.files.count) files) for \(plan.platforms.joined(separator: ", "))."
                : "Planned \(plan.archetype) golden shell (\(plan.files.count) files) for \(plan.platforms.joined(separator: ", ")) (dry run)."
            let nextAction: AgentNextAction
            if plan.wroteFiles {
                nextAction = AgentNextAction(
                    id: "check-shell",
                    command: "faber check \(shellQuote(plan.repoPath)) --native --json",
                    safe: true,
                    estimatedSeconds: 5
                )
            } else {
                let platformFlags = plan.platforms.map { "--platform \(shellQuote($0))" }.joined(separator: " ")
                let platformPart = platformFlags.isEmpty ? "" : " \(platformFlags)"
                nextAction = AgentNextAction(
                    id: "write-shell",
                    command: "faber onboard project --dir \(shellQuote(plan.repoPath)) --archetype \(shellQuote(plan.archetype))\(platformPart) --name \(shellQuote(plan.appName)) --with-shell --write --json",
                    safe: true,
                    estimatedSeconds: 2
                )
            }
            let envelope = AgentEnvelope(
                ok: true,
                readinessTier: tier,
                blockingReason: nil,
                retryable: false,
                exitCode: 0,
                summary: summary,
                remediation: nil,
                nextActions: [nextAction],
                data: plan
            )
            return emit(envelope, exit: 0, json: json, plain: formatShellProjectPlain(envelope))
        }

        let backupRoot = paths.rootURL.appendingPathComponent("backups", isDirectory: true)
        let report = try RepoInitAnalyzer.inspectProject(
            directory: targetDir,
            write: write,
            repair: repair,
            dryRun: dryRun,
            backupRoot: backupRoot
        )

        // When a repair/write mutated disk successfully, re-check the written manifest strictly.
        let effectiveStatus: String
        if report.wroteFile, (try? FaberManifest.parse(yaml: report.proposedYaml)) != nil {
            effectiveStatus = "ok"
        } else {
            effectiveStatus = report.loadStatus
        }

        let ok: Bool
        let exitCode: Int32
        let blockingReason: String?
        let summary: String
        switch effectiveStatus {
        case "ok":
            ok = true
            exitCode = 0
            blockingReason = nil
            if report.wroteFile {
                summary = "Applied safe updates to faber.yaml (\(report.discoveredTargets.count) target(s) discovered)."
            } else if report.hasChanges {
                summary = "faber.yaml is valid; \(report.findings.count) improvement(s) proposed (dry run, no file modified)."
            } else {
                summary = "faber.yaml matches discovered project targets."
            }
        case "partial":
            ok = false
            exitCode = 3
            blockingReason = report.findings.first(where: { $0.severity == "error" })?.code ?? "CONFIG_PROJECT_PARTIAL"
            summary = "faber.yaml opened partially; quarantined: \(report.quarantinedPlatforms.joined(separator: ", "))."
        case "missing":
            ok = false
            exitCode = 3
            blockingReason = "CONFIG_MISSING_MANIFEST"
            summary = "No faber.yaml found; proposed manifest covers \(report.discoveredTargets.count) target(s) (dry run)."
        default:
            ok = false
            exitCode = 1
            blockingReason = "CONFIG_MANIFEST_INVALID"
            summary = "faber.yaml could not be parsed."
        }

        var nextActions: [AgentNextAction] = []
        if !report.wroteFile && report.hasChanges {
            let flag = report.exists ? "--repair" : "--write"
            nextActions.append(AgentNextAction(
                id: "apply-project-diff",
                command: "faber onboard project --dir \(report.repoPath) \(flag) --json",
                safe: true,
                estimatedSeconds: 1
            ))
        }
        let remediation: AgentRemediation? = nextActions.first.map {
            AgentRemediation(
                title: report.findings.first?.suggestedFix ?? "Apply proposed faber.yaml update",
                command: $0.command,
                safeAutoFix: true
            )
        }
        let envelope = AgentEnvelope(
            ok: ok,
            readinessTier: tier,
            blockingReason: blockingReason,
            retryable: false,
            exitCode: exitCode,
            summary: summary,
            remediation: remediation,
            nextActions: nextActions,
            data: report
        )
        return emit(envelope, exit: exitCode, json: json, plain: formatProjectPlain(envelope))
    }

    private static func currentReadinessTier(paths: DaemonPaths) -> ReadinessTier {
        (try? OnboardingStateStore.readIfPresent(paths: paths)?.readinessTier) ?? .t0AuditReady
    }

    private static func formatAIPlain(_ envelope: AgentEnvelope<AIOnboardPayload>) -> String {
        var lines: [String] = []
        lines.append("AI Providers (Optional) — \(envelope.summary)")
        if !envelope.data.configured.isEmpty {
            lines.append("Configured:")
            for p in envelope.data.configured {
                let model = p.defaultModel.map { " model=\($0)" } ?? ""
                let keyTag = p.keychainRef != nil ? " key=keychain" : ""
                lines.append("  \(p.id): \(p.kind.rawValue) [\(p.execution.rawValue), \(p.retention.rawValue), \(p.billing.rawValue)]\(model)\(keyTag)")
            }
        }
        if !envelope.data.detectedLocal.isEmpty {
            lines.append("Detected Local:")
            for d in envelope.data.detectedLocal {
                lines.append("  \(d.id): \(d.kind.rawValue) (\(d.baseURL ?? d.cliBinary ?? "local"), models=\(d.models.count))")
            }
        }
        if let probe = envelope.data.probe {
            lines.append("Probe \(probe.providerID): reachable=\(probe.capabilities.reachable), vision=\(probe.capabilities.supportsVision.map(String.init) ?? "unknown"), json=\(probe.capabilities.supportsStructuredJSON.map(String.init) ?? "unknown")")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatProjectPlain(_ envelope: AgentEnvelope<RepoProjectReport>) -> String {
        var lines: [String] = []
        let r = envelope.data
        lines.append("Project \(r.repoPath) — \(envelope.summary)")
        if !r.findings.isEmpty {
            lines.append("Findings:")
            for f in r.findings {
                lines.append("  [\(f.severity.uppercased())] \(f.code): \(f.message)")
            }
        }
        if !r.diffPreview.isEmpty {
            lines.append("Diff Preview:")
            lines.append(r.diffPreview.trimmingCharacters(in: .newlines))
        }
        if r.wroteFile {
            lines.append("Wrote: \(r.faberYamlPath)")
        } else if r.hasChanges {
            lines.append("Dry run — faber.yaml was not modified.")
        }
        return lines.joined(separator: "\n")
    }

    private static func formatShellProjectPlain(_ envelope: AgentEnvelope<GoldenShellPlan>) -> String {
        let p = envelope.data
        var lines: [String] = [
            "Project \(p.repoPath) — \(envelope.summary)",
            "Archetype: \(p.archetype) | Platforms: \(p.platforms.joined(separator: ", "))",
            p.wroteFiles ? "Wrote files:" : "Planned files (dry run):",
        ]
        for file in p.files {
            lines.append("  \(file)")
        }
        return lines.joined(separator: "\n")
    }

    private static func shellQuote(_ value: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:@=")
        if !value.isEmpty && value.unicodeScalars.allSatisfy({ safe.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
