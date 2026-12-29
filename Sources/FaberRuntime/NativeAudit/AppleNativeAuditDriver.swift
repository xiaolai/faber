import FaberConformance
import FaberProtocol
import Foundation

// MARK: - Apple Native OS Audit Driver (Remote Mac Mini / Explicit Opt-In Only)

public enum AppleNativeAuditDriver {
    public struct ResolvedRunner: Equatable, Sendable {
        public let host: String?
        public let source: String
        public let allowHostWindow: Bool

        public init(host: String?, source: String, allowHostWindow: Bool) {
            self.host = host
            self.source = source
            self.allowHostWindow = allowHostWindow
        }
    }

    public struct DiscoveredProject: Equatable, Sendable {
        public let xcodeWorkspace: String?
        public let xcodeProject: String?
        public let packageSwift: Bool
        public let uiTestFiles: [String]
        public let schemeHint: String?
    }

    public static let remoteSyncExcludes: [String] = [
        ".git",
        ".build",
        "node_modules",
        ".faber",
        ".env",
        ".env.*",
        "*.pem",
        "*.key",
        "*.p12",
        "*.mobileprovision",
        "*secret*",
    ]

    private static let safeHostRegex = #"^[A-Za-z0-9][A-Za-z0-9._@-]*$"#

    public static func tarSyncArguments(localRoot: URL, archivePath: String) -> [String] {
        remoteSyncExcludes.map { "--exclude=\($0)" } + ["-czf", archivePath, "-C", localRoot.path, "."]
    }

    public static func selectIOSSimulatorUDID(fromSimctlJSON data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devicesByRuntime = root["devices"] as? [String: [[String: Any]]]
        else {
            return nil
        }
        var bootedUDID: String?
        var fallbackUDID: String?
        for runtime in devicesByRuntime.keys.sorted().reversed() {
            guard runtime.localizedCaseInsensitiveContains("iOS") else { continue }
            for device in devicesByRuntime[runtime] ?? [] {
                let available = (device["isAvailable"] as? Bool) ?? false
                guard available, let udid = device["udid"] as? String, !udid.isEmpty else { continue }
                let state = (device["state"] as? String) ?? ""
                let name = (device["name"] as? String) ?? ""
                if state == "Booted" {
                    bootedUDID = udid
                    break
                }
                if fallbackUDID == nil && name.localizedCaseInsensitiveContains("iPhone") {
                    fallbackUDID = udid
                } else if fallbackUDID == nil {
                    fallbackUDID = udid
                }
            }
            if bootedUDID != nil { break }
        }
        return bootedUDID ?? fallbackUDID
    }

    public static func countExecutedTests(in xcodebuildOutput: String) -> Int {
        if xcodebuildOutput.range(of: #"Test Case '.*testAccessibilityAudit(?:\(\))?\]?' (?:passed|failed)"#, options: .regularExpression) != nil {
            return max(1, xcodebuildOutput.components(separatedBy: "testAccessibilityAudit").count - 1)
        }
        var maxExecuted = 0
        let ns = xcodebuildOutput as NSString
        guard let re = try? NSRegularExpression(pattern: #"Executed (\d+) tests?"#) else {
            return 0
        }
        let matches = re.matches(in: xcodebuildOutput, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            if let num = Int(ns.substring(with: m.range(at: 1))) {
                maxExecuted = max(maxExecuted, num)
            }
        }
        return maxExecuted
    }

    public static func extractAXSnapshotAttachments(from output: String) -> [SemanticTreeDocument] {
        var docs: [SemanticTreeDocument] = []
        let decoder = JSONDecoder()
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("FABER_AX_SNAPSHOT_JSON:") else { continue }
            let jsonText = String(line.dropFirst("FABER_AX_SNAPSHOT_JSON:".count)).trimmingCharacters(in: .whitespaces)
            guard let data = jsonText.data(using: .utf8),
                  let doc = try? decoder.decode(SemanticTreeDocument.self, from: data)
            else {
                continue
            }
            docs.append(doc)
        }
        return docs
    }

    public static func isValidSSHHost(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 253 else { return false }
        return trimmed.range(of: safeHostRegex, options: .regularExpression) != nil
    }

    /// Resolves an isolated Apple audit runner WITHOUT hijacking the active workstation desktop.
    public static func resolveRunner(
        explicitHost: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        allowHostWindow: Bool = false,
        registryProvider: () -> MachinesRegistry = { MachinesRegistry.loadOrDefault() }
    ) -> ResolvedRunner {
        if let explicitHost, !explicitHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ResolvedRunner(
                host: explicitHost.trimmingCharacters(in: .whitespacesAndNewlines),
                source: "flag:--host",
                allowHostWindow: false
            )
        }
        if let envHost = environment["FABER_MACOS_AUDIT_HOST"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envHost.isEmpty {
            return ResolvedRunner(
                host: envHost,
                source: "env:FABER_MACOS_AUDIT_HOST",
                allowHostWindow: false
            )
        }
        let registry = registryProvider()
        let macCfg = registry.document.platformConfig(for: .macos)
        if macCfg.activeMode == .lanSSH,
           let selectedHost = registry.document.selectedMachine(for: .macos)?.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !selectedHost.isEmpty {
            return ResolvedRunner(
                host: selectedHost,
                source: "machines-registry",
                allowHostWindow: false
            )
        }
        if allowHostWindow {
            return ResolvedRunner(
                host: nil,
                source: "explicit:--allow-host-window",
                allowHostWindow: true
            )
        }
        return ResolvedRunner(host: nil, source: "none", allowHostWindow: false)
    }

    public static func discoverProject(at projectRoot: URL) -> DiscoveredProject {
        let fm = FileManager.default
        let topItems = (try? fm.contentsOfDirectory(atPath: projectRoot.path)) ?? []
        let workspace = topItems.sorted().first { $0.hasSuffix(".xcworkspace") }
        let xcodeproj = topItems.sorted().first { $0.hasSuffix(".xcodeproj") }
        let hasPackage = fm.fileExists(atPath: projectRoot.appendingPathComponent("Package.swift").path)

        var uiTestFiles: [String] = []
        if let enumerator = fm.enumerator(
            at: projectRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) {
            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent
                if name == "FaberAuditUITests.swift" || (name.hasSuffix("UITests.swift") && fileURL.path.contains("UITests")) {
                    let prefix = projectRoot.standardizedFileURL.path
                    let rel = fileURL.standardizedFileURL.path.hasPrefix(prefix + "/")
                        ? String(fileURL.standardizedFileURL.path.dropFirst(prefix.count + 1))
                        : name
                    uiTestFiles.append(rel)
                }
            }
        }
        let schemeHint = (workspace ?? xcodeproj).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent }
        return DiscoveredProject(
            xcodeWorkspace: workspace,
            xcodeProject: xcodeproj,
            packageSwift: hasPackage,
            uiTestFiles: uiTestFiles.sorted(),
            schemeHint: schemeHint
        )
    }

    public static func run(
        projectRoot: URL,
        platform: String = "macos",
        explicitHost: String? = nil,
        allowHostWindow: Bool = false,
        updateSnapshots: Bool = false
    ) -> NativeAuditResult {
        let normalizedPlatform = platform.lowercased()
        guard normalizedPlatform == "macos" || normalizedPlatform == "ios" else {
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "UNMEASURED",
                reason: "UNSUPPORTED_PLATFORM",
                exitCode: 0,
                detail: "AppleNativeAuditDriver only supports 'macos' and 'ios' (got '\(platform)').",
                remediation: "Use the matching platform native driver."
            )
        }

        let runner = resolveRunner(explicitHost: explicitHost, allowHostWindow: allowHostWindow)
        guard let remoteHost = runner.host else {
            if runner.allowHostWindow {
                return NativeAuditResult(
                    platform: normalizedPlatform,
                    status: "UNMEASURED",
                    reason: "LOCAL_HOST_WINDOW_UNSUPPORTED",
                    exitCode: 0,
                    detail: "Direct local GUI execution is disabled in favor of isolated remote Mac mini runners (--host) or Xcode UI-test targets.",
                    remediation: "Configure a remote Mac mini runner with `--host <ssh-alias>` or `FABER_MACOS_AUDIT_HOST`."
                )
            }
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "UNMEASURED",
                reason: "NO_ISOLATED_RUNNER",
                exitCode: 0,
                detail: "Refusing to hijack the local active Mac desktop; no isolated Apple audit runner is configured.",
                remediation: "Pass `--host <macmini-alias>`, set `FABER_MACOS_AUDIT_HOST`, or configure a macOS LAN SSH runner via `faber machines`."
            )
        }

        guard isValidSSHHost(remoteHost) else {
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "INFRA_ERROR",
                reason: "INVALID_SSH_HOST",
                exitCode: 3,
                detail: "Refusing unsafe SSH host value '\(remoteHost)'.",
                remediation: "Supply a valid SSH alias or hostname matching [A-Za-z0-9._@-]+.",
                runnerHost: remoteHost
            )
        }

        let root = projectRoot.standardizedFileURL
        let discovered = discoverProject(at: root)
        guard discovered.xcodeWorkspace != nil || discovered.xcodeProject != nil || discovered.packageSwift else {
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "UNMEASURED",
                reason: "APPLE_PROJECT_MISSING",
                exitCode: 0,
                detail: "No Package.swift, .xcodeproj, or .xcworkspace found at \(root.path).",
                remediation: "Run `faber onboard project --write --with-shell --archetype split-workspace` or specify an Apple project directory.",
                runnerHost: remoteHost
            )
        }

        // Step 1: Probe remote Mac mini reachability & Xcode/Swift toolchain
        let probeResult = probeRemoteHost(remoteHost)
        guard probeResult.ok else {
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "UNMEASURED",
                reason: probeResult.reason,
                exitCode: 0,
                detail: probeResult.detail,
                remediation: "Ensure `ssh -o BatchMode=yes \(remoteHost) 'xcodebuild -version'` succeeds on your LAN/tailnet.",
                runnerHost: remoteHost
            )
        }

        // Step 2: Sync into an isolated temp directory on the remote Mac mini and compile-check / audit
        let remoteDir = "/tmp/faber-apple-audit-\(UUID().uuidString.lowercased())"
        let hasXcodeUITestContainer = (discovered.xcodeWorkspace != nil || discovered.xcodeProject != nil) && !discovered.uiTestFiles.isEmpty

        guard syncProjectToRemote(localRoot: root, remoteHost: remoteHost, remoteDir: remoteDir) else {
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "INFRA_ERROR",
                reason: "REMOTE_SYNC_FAILED",
                exitCode: 3,
                detail: "Failed to sync project snapshot to \(remoteHost):\(remoteDir).",
                remediation: "Verify SSH access and remote /tmp disk space on \(remoteHost).",
                runnerHost: remoteHost
            )
        }
        defer {
            cleanupRemoteDir(remoteHost: remoteHost, remoteDir: remoteDir)
        }

        if !hasXcodeUITestContainer {
            // Do NOT run `swift build` on an `.xcodeproj`/`.xcworkspace` lacking UI test targets; report honest UNMEASURED.
            if discovered.xcodeWorkspace != nil || discovered.xcodeProject != nil {
                return NativeAuditResult(
                    platform: normalizedPlatform,
                    status: "UNMEASURED",
                    reason: "XCODE_UITEST_TARGET_REQUIRED",
                    exitCode: 0,
                    detail: "Remote host \(remoteHost) ready (\(probeResult.summary)). Xcode container found (\(discovered.xcodeWorkspace ?? discovered.xcodeProject ?? "")), but no FaberAuditUITests target file was discovered.",
                    remediation: "Add a UI Testing target containing FaberAuditUITests.swift to run XCUIApplication.performAccessibilityAudit(for: .all) on \(remoteHost).",
                    runnerHost: remoteHost
                )
            }
            // Honest SwiftPM shell compile verification on the remote Mac mini
            let buildCheck = runRemoteCommand(
                host: remoteHost,
                command: "cd \(shellQuote(remoteDir)) && swift build",
                timeout: 180
            )
            let buildOK = buildCheck.exitCode == 0 && !buildCheck.timedOut
            if !buildOK {
                let tail = (buildCheck.stderrString.isEmpty ? buildCheck.stdoutString : buildCheck.stderrString)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .suffix(600)
                return NativeAuditResult(
                    platform: normalizedPlatform,
                    status: "FAIL",
                    reason: "REMOTE_BUILD_FAILED",
                    exitCode: 1,
                    detail: "Remote SwiftPM build failed on \(remoteHost) (\(probeResult.summary)): \(tail)",
                    remediation: "Fix Swift build errors reported above and re-run `faber check --native --host \(remoteHost)`.",
                    runnerHost: remoteHost,
                    findings: [
                        UnifiedAuditFinding(
                            ruleId: "APPLE-REMOTE-BUILD",
                            source: "native-apple",
                            tier: "runtime",
                            severity: "error",
                            confidence: "measured",
                            message: "Remote SwiftPM build failed on \(remoteHost): \(tail)"
                        ),
                    ]
                )
            }
            let uiTestNote = discovered.uiTestFiles.isEmpty
                ? "No FaberAuditUITests.swift found"
                : "Found \(discovered.uiTestFiles.count) UI test file(s) (\(discovered.uiTestFiles.joined(separator: ", ")))"
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "UNMEASURED",
                reason: "XCODE_UITEST_TARGET_REQUIRED",
                exitCode: 0,
                detail: "Remote host \(remoteHost) ready (\(probeResult.summary)); SwiftPM shell compiled cleanly. \(uiTestNote), but XCUIApplication.performAccessibilityAudit requires an .xcodeproj/.xcworkspace UI Testing target.",
                remediation: "Add an Xcode UI Testing target hosting FaberAuditUITests.swift to execute XCUIApplication.performAccessibilityAudit(for: .all) remotely on \(remoteHost).",
                runnerHost: remoteHost
            )
        }

        // Step 3: Execute Xcode UI-test accessibility audit on the remote Mac mini
        let containerFlag: String
        let containerName: String
        if let ws = discovered.xcodeWorkspace {
            containerFlag = "-workspace"
            containerName = ws
        } else {
            containerFlag = "-project"
            containerName = discovered.xcodeProject ?? ""
        }
        let scheme = discovered.schemeHint ?? "App"
        let destination: String
        if normalizedPlatform == "macos" {
            destination = "platform=macOS"
        } else {
            let simctl = runRemoteCommand(host: remoteHost, command: "xcrun simctl list devices available -j", timeout: 20)
            guard simctl.exitCode == 0, !simctl.timedOut,
                  let udid = selectIOSSimulatorUDID(fromSimctlJSON: simctl.stdout)
            else {
                return NativeAuditResult(
                    platform: normalizedPlatform,
                    status: "UNMEASURED",
                    reason: "NO_IOS_SIMULATOR",
                    exitCode: 0,
                    detail: "No available/booted iOS simulator UDID discovered on \(remoteHost).",
                    remediation: "Create/install an iOS simulator runtime on \(remoteHost) and retry `faber check --native --host \(remoteHost)`.",
                    runnerHost: remoteHost
                )
            }
            destination = "id=\(udid)"
        }
        let cmd = [
            "cd \(shellQuote(remoteDir))",
            "xcodebuild test \(containerFlag) \(shellQuote(containerName)) -scheme \(shellQuote(scheme)) -destination \(shellQuote(destination)) -only-testing:FaberAuditUITests -resultBundlePath \(shellQuote(remoteDir + "/audit.xcresult"))",
        ].joined(separator: " && ")

        let testRun = runRemoteCommand(host: remoteHost, command: cmd, timeout: 300)
        let combined = [testRun.stdoutString, testRun.stderrString].joined(separator: "\n")
        let parsedFindings = parseXcodeAuditOutput(combined)
        let executedTests = countExecutedTests(in: combined)

        if testRun.timedOut {
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "INFRA_ERROR",
                reason: "REMOTE_XCODEBUILD_TIMEOUT",
                exitCode: 3,
                detail: "xcodebuild UI audit timed out on \(remoteHost) after 300s.",
                remediation: "Inspect scheme '\(scheme)' and UI test target runtime on \(remoteHost).",
                runnerHost: remoteHost
            )
        }

        if testRun.exitCode != 0 && parsedFindings.isEmpty {
            let tail = combined.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600)
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "INFRA_ERROR",
                reason: "XCODEBUILD_FAILED",
                exitCode: 3,
                detail: "xcodebuild exited \(testRun.exitCode) on \(remoteHost) without structured audit issues: \(tail)",
                remediation: "Verify scheme '\(scheme)' and target 'FaberAuditUITests' exist on \(remoteHost).",
                runnerHost: remoteHost
            )
        }

        if executedTests == 0 && parsedFindings.isEmpty {
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "UNMEASURED",
                reason: "ZERO_TESTS_EXECUTED",
                exitCode: 0,
                detail: "xcodebuild exited 0 on \(remoteHost), but no testAccessibilityAudit test case actually executed.",
                remediation: "Ensure scheme '\(scheme)' enables test target 'FaberAuditUITests' with testAccessibilityAudit().",
                runnerHost: remoteHost
            )
        }

        let axAttachments = extractAXSnapshotAttachments(from: combined)
        var snapshotRecords: [NativeAuditSnapshotRecord] = []
        var anySnapshotUpdated = false
        if updateSnapshots && axAttachments.isEmpty {
            return NativeAuditResult(
                platform: normalizedPlatform,
                status: "UNMEASURED",
                reason: "SNAPSHOT_ATTACHMENT_MISSING",
                exitCode: 0,
                detail: "xcodebuild executed \(executedTests) test(s) on \(remoteHost), but emitted no FABER_AX_SNAPSHOT_JSON attachments to update snapshots.",
                remediation: "Emit `FABER_AX_SNAPSHOT_JSON:<json>` from FaberAuditUITests to record `.faber/snapshots/\(normalizedPlatform)/**/*.tree.yaml`.",
                runnerHost: remoteHost,
                findings: parsedFindings,
                cellsMeasured: executedTests
            )
        }
        for doc in axAttachments {
            let route = doc.route ?? "home"
            let state = doc.state ?? "default"
            let snapURL = SemanticTreeSnapshot.snapshotURL(
                projectRoot: root,
                platform: normalizedPlatform,
                route: route,
                state: state
            )
            let yaml = SemanticTreeSnapshot.emitYAML(doc)
            if updateSnapshots {
                try? FileManager.default.createDirectory(at: snapURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? yaml.write(to: snapURL, atomically: true, encoding: .utf8)
                anySnapshotUpdated = true
                snapshotRecords.append(NativeAuditSnapshotRecord(
                    cellId: "\(route)-\(state)",
                    route: route,
                    state: state,
                    status: "UPDATED",
                    updated: true,
                    path: snapURL.path
                ))
            } else {
                snapshotRecords.append(NativeAuditSnapshotRecord(
                    cellId: "\(route)-\(state)",
                    route: route,
                    state: state,
                    status: FileManager.default.fileExists(atPath: snapURL.path) ? "PASS" : "MISSING_BASELINE",
                    updated: false,
                    path: snapURL.path
                ))
            }
        }

        let hasFailure = testRun.exitCode != 0 || !parsedFindings.isEmpty
        return NativeAuditResult(
            platform: normalizedPlatform,
            status: hasFailure ? "FAIL" : "PASS",
            reason: hasFailure ? "FINDINGS" : "OK",
            exitCode: hasFailure ? 1 : 0,
            detail: "Executed \(executedTests) remote xcodebuild accessibility audit test(s) on \(remoteHost) (\(probeResult.summary)); findings=\(parsedFindings.count), snapshotsUpdated=\(anySnapshotUpdated).",
            remediation: hasFailure ? "Resolve the measured native-apple accessibility audit findings above." : "",
            runnerHost: remoteHost,
            snapshotUpdated: anySnapshotUpdated,
            snapshots: snapshotRecords,
            findings: parsedFindings,
            cellsMeasured: executedTests
        )
    }

    public static func parseXcodeAuditOutput(_ output: String) -> [UnifiedAuditFinding] {
        var findings: [UnifiedAuditFinding] = []
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true)
        for rawLine in lines {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("FABER_AUDIT_JSON:") {
                let jsonText = String(line.dropFirst("FABER_AUDIT_JSON:".count)).trimmingCharacters(in: .whitespaces)
                if let data = jsonText.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let message = obj["message"] as? String {
                    let ruleId = (obj["ruleId"] as? String) ?? "APPLE-A11Y-AUDIT"
                    let elementId = (obj["elementId"] as? String) ?? ""
                    let severity = (obj["severity"] as? String) ?? "error"
                    findings.append(UnifiedAuditFinding(
                        ruleId: ruleId,
                        source: "native-apple",
                        tier: "runtime",
                        severity: severity,
                        confidence: "measured",
                        message: message,
                        elementId: elementId
                    ))
                    continue
                }
            }
            if line.contains("performAccessibilityAudit") || line.contains("Accessibility Audit") {
                if line.localizedCaseInsensitiveContains("error") || line.localizedCaseInsensitiveContains("failed") || line.localizedCaseInsensitiveContains("issue") {
                    findings.append(UnifiedAuditFinding(
                        ruleId: "APPLE-A11Y-AUDIT",
                        source: "native-apple",
                        tier: "runtime",
                        severity: "error",
                        confidence: "measured",
                        message: line
                    ))
                }
            }
        }
        return findings
    }

    private struct ProbeOutcome {
        let ok: Bool
        let reason: String
        let detail: String
        let summary: String
    }

    private static func probeRemoteHost(_ host: String) -> ProbeOutcome {
        let res = runRemoteCommand(
            host: host,
            command: "hostname && sw_vers -productVersion && xcodebuild -version | head -n 1 && swift --version | head -n 1",
            timeout: 15
        )
        guard res.exitCode == 0 && !res.timedOut else {
            let err = res.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            return ProbeOutcome(
                ok: false,
                reason: res.timedOut ? "REMOTE_TIMEOUT" : "REMOTE_UNREACHABLE",
                detail: "Remote host '\(host)' unreachable via ssh -o BatchMode=yes\(err.isEmpty ? "" : ": \(err)").",
                summary: ""
            )
        }
        let lines = res.stdoutString
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard lines.contains(where: { $0.lowercased().contains("xcode") }) else {
            return ProbeOutcome(
                ok: false,
                reason: "REMOTE_XCODE_MISSING",
                detail: "Remote host '\(host)' responded, but xcodebuild was not detected.",
                summary: lines.joined(separator: ", ")
            )
        }
        return ProbeOutcome(ok: true, reason: "OK", detail: "", summary: lines.joined(separator: " | "))
    }

    private static func syncProjectToRemote(localRoot: URL, remoteHost: String, remoteDir: String) -> Bool {
        let prep = runRemoteCommand(host: remoteHost, command: "mkdir -p \(shellQuote(remoteDir))", timeout: 15)
        guard prep.exitCode == 0 && !prep.timedOut else { return false }

        let tempArchive = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-apple-sync-\(UUID().uuidString.lowercased()).tar.gz")
        defer { try? FileManager.default.removeItem(at: tempArchive) }

        guard let tarResult = try? SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: tarSyncArguments(localRoot: localRoot, archivePath: tempArchive.path),
            timeout: 60
        ), tarResult.exitCode == 0, !tarResult.timedOut else {
            return false
        }

        guard let archiveHandle = try? FileHandle(forReadingFrom: tempArchive) else {
            return false
        }
        defer { try? archiveHandle.close() }

        guard let sshResult = try? SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            arguments: [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=10",
                remoteHost,
                "tar -xzf - -C \(shellQuote(remoteDir))",
            ],
            stdin: archiveHandle,
            timeout: 120
        ) else {
            return false
        }
        return sshResult.exitCode == 0 && !sshResult.timedOut
    }

    private static func cleanupRemoteDir(remoteHost: String, remoteDir: String) {
        guard remoteDir.hasPrefix("/tmp/faber-apple-audit-") else { return }
        _ = runRemoteCommand(host: remoteHost, command: "rm -rf \(shellQuote(remoteDir))", timeout: 15)
    }

    private static func runRemoteCommand(host: String, command: String, timeout: TimeInterval) -> SafeSubprocessResult {
        let args = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host, command]
        if let result = try? SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/ssh"),
            arguments: args,
            timeout: timeout
        ) {
            return result
        }
        return SafeSubprocessResult(
            exitCode: 255,
            stdout: Data(),
            stderr: Data("Failed to invoke ssh".utf8),
            timedOut: false,
            durationMs: 0,
            stderrTail: "Failed to invoke ssh"
        )
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
