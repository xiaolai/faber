import Foundation

/// Plain-English presentation of a Faber error or probe diagnostic, keeping
/// raw RPC codes, probe IDs, and redacted guest stderr inside `technicalDetails`.
public struct FaberErrorPresentation: Equatable, Sendable {
    public let code: String
    public let title: String
    public let summary: String
    public let remediation: String?
    public let commandHint: String?
    public let technicalDetails: String?
    public let isSetupIssue: Bool

    public init(
        code: String,
        title: String,
        summary: String,
        remediation: String? = nil,
        commandHint: String? = nil,
        technicalDetails: String? = nil,
        isSetupIssue: Bool = false
    ) {
        self.code = code
        self.title = title
        self.summary = summary
        self.remediation = remediation
        self.commandHint = commandHint
        self.technicalDetails = technicalDetails
        self.isSetupIssue = isSetupIssue
    }
}

/// Maps internal probe IDs, JSON-RPC error codes, and common runtime errors to
/// concise plain-English titles, summaries, and actionable remediation steps.
public enum FaberErrorCatalog {
    public static let probeLabels: [String: String] = [
        // macOS
        "tart": "macOS VM runtime (Tart)",
        "clone": "Disposable macOS VM clone",
        "boot": "Guest boot check",
        "screenCaptureKit": "macOS screen capture",
        "axUIElement": "macOS accessibility tree",
        "verifiedStop": "Clean guest shutdown",
        // iOS
        "runtimeBuildMatch": "Matching iOS Simulator runtime",
        "wdaMJPEG": "iOS Simulator screen stream",
        "xcTestTree": "iOS accessibility tree",
        // Android
        "avdMatch": "Matching Android Emulator image",
        "emulatorSerial": "Android Emulator connection",
        "bootCompleted": "Android boot check",
        "scrcpy": "Android screen stream",
        "uiAutomation": "Android accessibility tree",
        "posture": "Android foldable posture control",
        // Windows
        "qemuHVF": "Windows VM runtime (QEMU)",
        "qmpQueryCommands": "Windows VM checkpoint control",
        "agentHealth": "Windows guest agent",
        "wgc": "Windows screen capture",
        "uia": "Windows accessibility tree",
        "verifiedProcessExit": "Clean Windows VM shutdown",
        // Linux
        "limaJSONInventory": "Linux VM inventory",
        "grimPNG": "Linux screenshot capture",
        "atSPI2": "Linux accessibility tree",
        "notoSansCJKSC": "CJK system font",
        // HarmonyOS
        "devEco61": "DevEco Studio 6.1+ CLI",
        "emulatorList": "HarmonyOS emulator inventory",
        "emulatorStart": "HarmonyOS emulator launch",
        "hdcEmulator": "HarmonyOS emulator connection",
        "uiTestScreenCap": "HarmonyOS screen capture",
        "dumpLayout": "HarmonyOS layout tree",
        // Web
        "browserRevision": "Playwright browser binary",
        "isolatedContext": "Isolated browser context",
        "cdpScreencast": "Web screen capture",
        "dom": "Web DOM inspection",
        "ax": "Web accessibility tree",
        "axeCore": "Web accessibility audit",
    ]

    public static func probeLabel(for rawProbeID: String) -> String {
        probeLabels[rawProbeID] ?? rawProbeID
    }

    /// Formats a list of raw probe identifiers into plain English without leaking internal keys.
    public static func probeSummary(rawIDs: [String]) -> String {
        let labels = rawIDs.map(probeLabel(for:))
        guard !labels.isEmpty else { return "Runtime verification incomplete." }
        return labels.joined(separator: ", ")
    }

    /// Translates any Swift `Error` into a user-facing presentation, preferring `LocalizedError.errorDescription`.
    public static func describe(
        _ error: Error,
        platform: FaberPlatform? = nil,
        code: Int? = nil
    ) -> FaberErrorPresentation {
        let raw = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let resolvedCode = code ?? (error as? JSONRPCError)?.code
        return describe(raw, platform: platform, code: resolvedCode)
    }

    /// Translates a raw error string (and optional RPC error code / platform) into a user-facing presentation.
    public static func describe(
        _ rawMessage: String,
        platform: FaberPlatform? = nil,
        code: Int? = nil
    ) -> FaberErrorPresentation {
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let redacted = FaberLogRedactor().logField(trimmed, maxBytes: 2048)
        let lower = redacted.lowercased()
        let platformLabel = platformDisplayName(platform)
        let setupCmd = platform.map { FaberRemediation.command(for: $0) }
        let codePrefix = code.map { "RPC \($0): " } ?? ""
        let tech = redacted.isEmpty ? nil : "\(codePrefix)\(redacted)"

        // 1. Missing libadwaita / Linux era pair error
        if lower.contains("gtk/libadwaita") || lower.contains("config_linux_missing_libadwaita") {
            return FaberErrorPresentation(
                code: "CONFIG_LINUX_MISSING_LIBADWAITA",
                title: "Linux config needs libadwaita",
                summary: "The Linux platform section declares GTK without a matching libadwaita version.",
                remediation: "Add libadwaita (for example \"1.5\") under platforms.linux in faber.yaml.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 2. Unconfigured target / no project open
        if lower.contains("not configured in faber.yaml") || lower.contains("no project open") {
            return FaberErrorPresentation(
                code: "CONFIG_TARGET_UNCONFIGURED",
                title: "\(platformLabel) is not configured",
                summary: "This platform has no runnable target configured in faber.yaml.",
                remediation: "Open a project folder with faber.yaml or add a target entry for this platform.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 3. Connection refused (e.g. web dev server not running)
        if lower.contains("err_connection_refused")
            || lower.contains("econnrefused")
            || lower.contains("connection refused") {
            let isWeb = platform == .web || lower.contains("127.0.0.1") || lower.contains("localhost")
            return FaberErrorPresentation(
                code: "ERR_CONNECTION_REFUSED",
                title: isWeb ? "Web server is not reachable" : "Connection refused",
                summary: isWeb
                    ? "No local dev server answered at the configured URL."
                    : "The target service refused the connection.",
                remediation: isWeb
                    ? "Start your dev server or verify the port configured in faber.yaml."
                    : "Start the daemon or target runtime and retry.",
                commandHint: isWeb ? nil : "\(FaberRuntimeProfile.current.cliName) doctor --json",
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 4. macOS bundle lookup failure (LSCopyApplicationURLsForBundleIdentifier)
        if lower.contains("lscopyapplicationurlsforbundleidentifier")
            || lower.contains("unable to find application")
            || lower.contains("application not found") {
            return FaberErrorPresentation(
                code: "APP_BUNDLE_NOT_FOUND",
                title: "App not installed on target",
                summary: "The configured app bundle identifier could not be found on this target.",
                remediation: "Install the app on the target or update its bundle ID in faber.yaml.",
                commandHint: setupCmd,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 5. Desktop guest command / agent failure (must run before probe-ID matching so "ax-tree" is never swallowed by "ax")
        if lower.contains("desktop guest command failed")
            || lower.contains("could not execute desktop guest") {
            let detailSuffix = extractGuestStderrSnippet(from: redacted)
            let opName = extractGuestOperation(from: redacted)
                ?? (lower.contains("media frame capture failed") ? "capture" : nil)
            let exitTag = extractGuestExitCode(from: redacted)
            let summary: String = {
                let head: String
                if let opName, let exitTag {
                    head = "\(opName) failed (exit \(exitTag))"
                } else if let opName {
                    head = "\(opName) failed"
                } else if let exitTag {
                    head = "exit \(exitTag)"
                } else {
                    head = "The guest agent failed to run the requested command"
                }
                if let detailSuffix {
                    return "\(head): \(detailSuffix)"
                }
                if lower.contains("could not execute desktop guest") {
                    return "\(head). Check the guest connection and agent."
                }
                return "\(head). Check its agent and permissions."
            }()
            return FaberErrorPresentation(
                code: code.map(String.init) ?? "GUEST_COMMAND_FAILED",
                title: "\(platformLabel) guest helper failed",
                summary: summary,
                remediation: "Check that the guest helper is installed, running, and has required permissions.",
                commandHint: setupCmd,
                technicalDetails: tech,
                isSetupIssue: false
            )
        }

        // 5b. Wrong foreground app detected in captured desktop
        if lower.contains("expected ") && lower.contains("captured desktop shows") {
            return FaberErrorPresentation(
                code: "WRONG_APP_FOREGROUND",
                title: "Unexpected app in capture",
                summary: firstSentence(of: redacted),
                remediation: "Launch and focus the declared app on the target, then retry capture.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: false
            )
        }

        // 6. Raw probe IDs present in message (word-boundary match so "ax"/"dom" never hijack prose words)
        let matchedProbes = probeLabels.keys.sorted().filter { rawKey in
            let pattern = "(?<![A-Za-z0-9_-])\(NSRegularExpression.escapedPattern(for: rawKey))(?![A-Za-z0-9_-])"
            return redacted.range(of: pattern, options: .regularExpression) != nil
        }
        if !matchedProbes.isEmpty {
            let readable = matchedProbes.map(probeLabel(for:)).joined(separator: ", ")
            return FaberErrorPresentation(
                code: matchedProbes.first ?? "RUNTIME_PROBE_INCOMPLETE",
                title: "\(platformLabel) needs setup or verification",
                summary: "Pending runtime checks: \(readable).",
                remediation: setupCmd.map { "Set up this runtime with '\($0)' and re-run verification." }
                    ?? "Run '\(FaberRuntimeProfile.current.cliName) doctor' to inspect pending runtime checks.",
                commandHint: setupCmd ?? "\(FaberRuntimeProfile.current.cliName) doctor",
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 7. Daemon unreachable / offline / timeout
        if code == -32005 || lower.contains("timed out") || lower.contains("timeout") {
            return FaberErrorPresentation(
                code: code.map(String.init) ?? "TIMEOUT",
                title: "Request timed out",
                summary: "The daemon or target did not respond in time.",
                remediation: "Retry after confirming the daemon and guest runtime are responsive.",
                commandHint: "\(FaberRuntimeProfile.current.cliName) doctor",
                technicalDetails: tech,
                isSetupIssue: false
            )
        }
        if lower.contains("daemon") && (lower.contains("offline") || lower.contains("not running") || lower.contains("socket")) {
            return FaberErrorPresentation(
                code: code.map(String.init) ?? "DAEMON_OFFLINE",
                title: "Daemon is offline",
                summary: "Faber could not reach the background daemon (faberd).",
                remediation: "Reconnect to faberd or run doctor to check daemon health.",
                commandHint: "\(FaberRuntimeProfile.current.cliName) doctor",
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 8. RPC -32003 (runtime/session unavailable or failed)
        if code == -32003 || redacted.contains("-32003") {
            return FaberErrorPresentation(
                code: "-32003",
                title: "\(platformLabel) session unavailable",
                summary: "The target runtime could not start or complete this request.",
                remediation: setupCmd.map { "Verify setup with '\($0)' or inspect Technical Details." }
                    ?? "Verify the target runtime setup or inspect Technical Details.",
                commandHint: setupCmd,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 9. Temp manifest blocked
        if lower.contains("temporary directory") && lower.contains("workbench-state") {
            return FaberErrorPresentation(
                code: "STATE_TEMP_MANIFEST_BLOCKED",
                title: "Ignored temporary project path",
                summary: "Refused to persist a temporary directory manifest into workbench-state.json.",
                remediation: "Open a permanent project folder containing faber.yaml.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: false
            )
        }

        // 10. Active daemon writer lease contention
        if lower.contains("writer lease") || lower.contains("writer.lock") || lower.contains("writerleaseheld") {
            return FaberErrorPresentation(
                code: "WRITER_LEASE_HELD",
                title: "Daemon owns active ledger",
                summary: "The background daemon (faberd) currently holds the database writer lease.",
                remediation: "Retry through faberd or use read-only diagnostics.",
                commandHint: "\(FaberRuntimeProfile.current.cliName) status --json",
                technicalDetails: tech,
                isSetupIssue: false
            )
        }

        // 10b. Remote Desktop / Screen Sharing / VNC / SSH tunnel diagnostics
        if lower.contains("windows app") && lower.contains("mac app store") {
            return FaberErrorPresentation(
                code: "RDP_CLIENT_MISSING",
                title: "Microsoft Windows App not installed",
                summary: "Opening RDP sessions requires Microsoft 'Windows App' on macOS.",
                remediation: "Install Microsoft 'Windows App' from the Mac App Store and retry.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }
        if lower.contains("rdp") && lower.contains("3389") && lower.contains("not compatible with macos screen sharing") {
            return FaberErrorPresentation(
                code: "RDP_NOT_VNC",
                title: "Host serves RDP, not VNC",
                summary: "Remote Desktop (RDP) on :3389 is incompatible with macOS Screen Sharing.",
                remediation: "Switch Protocol to RDP (Windows App), or enable a VNC server / QEMU VNC display on the host.",
                commandHint: "\(FaberRuntimeProfile.current.cliName) screen-sharing --machine windows --protocol rdp --ssh-tunnel",
                technicalDetails: tech,
                isSetupIssue: true
            )
        }
        if lower.contains("vencrypt") {
            return FaberErrorPresentation(
                code: "RFB_VENCRYPT_UNSUPPORTED",
                title: "Server requires VeNCrypt/TLS",
                summary: "macOS Screen Sharing and Workbench RFB frequently reject TLS-only VeNCrypt on Linux.",
                remediation: "Enable VncAuth bound to 127.0.0.1 over an SSH tunnel, or connect via RDP (Windows App).",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }
        if lower.contains("appledh") || lower.contains("apple screen sharing auth") {
            return FaberErrorPresentation(
                code: "RFB_APPLEDH_EXTERNAL",
                title: "Requires macOS Screen Sharing auth",
                summary: "This server uses Apple Screen Sharing authentication (AppleDH/ARD).",
                remediation: "Click Open in Screen Sharing for native login, or enable VNC password auth (VncAuth).",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: false
            )
        }
        if lower.contains("ssh tunnel") {
            return FaberErrorPresentation(
                code: "SSH_TUNNEL_FAILED",
                title: "SSH tunnel failed",
                summary: firstSentence(of: redacted),
                remediation: "Confirm key-based SSH login works (ssh -o BatchMode=yes) and the remote port is listening.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }
        if lower.contains("vnc authentication failed") {
            return FaberErrorPresentation(
                code: "RFB_AUTH_FAILED",
                title: "VNC password rejected",
                summary: "The remote VNC server rejected the supplied password.",
                remediation: "Re-enter the VNC password or update the saved Keychain entry.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: false
            )
        }
        if lower.contains("requires a password (vncauth)") {
            return FaberErrorPresentation(
                code: "RFB_AUTH_REQUIRED",
                title: "VNC password required",
                summary: "This server requires VncAuth password authentication.",
                remediation: "Enter the VNC password above and retry.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: false
            )
        }

        // 10b. Local macOS Screen Recording / display capture unavailable
        if lower.contains("macos cannot capture the display")
            || lower.contains("grant screen recording permission") {
            return FaberErrorPresentation(
                code: "MACOS_DISPLAY_CAPTURE_UNAVAILABLE",
                title: "macOS display capture unavailable",
                summary: "macOS cannot capture the display because no desktop session is active or Screen Recording permission is missing.",
                remediation: "Log into a desktop user session and grant Screen Recording permission in System Settings > Privacy & Security > Screen Recording, then retry.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 10c. Remote macOS login screen / screencapture display locked
        if lower.contains("could not create image from display")
            || lower.contains("login_screen_locked")
            || (lower.contains("loginwindow") && (platform == .macos || lower.contains("mac"))) {
            return FaberErrorPresentation(
                code: "MACOS_LOGIN_SCREEN_LOCKED",
                title: "macOS display unavailable for capture",
                summary: "The remote Mac appears to be at the login screen (loginwindow) or lacks Screen Recording permission.",
                remediation: "Log into a desktop user session on the remote Mac (or switch to another Mac) to enable screen capture.",
                commandHint: nil,
                technicalDetails: tech,
                isSetupIssue: true
            )
        }

        // 11. Default fallback with scrubbed technical details
        return FaberErrorPresentation(
            code: code.map(String.init) ?? "RUNTIME_ERROR",
            title: "\(platformLabel) reported an issue",
            summary: redacted.isEmpty ? "An unexpected error occurred." : firstSentence(of: redacted),
            remediation: setupCmd.map { "Check runtime readiness with '\($0)' or expand Technical Details." },
            commandHint: setupCmd,
            technicalDetails: tech,
            isSetupIssue: false
        )
    }

    private static func platformDisplayName(_ platform: FaberPlatform?) -> String {
        switch platform {
        case .macos: "macOS"
        case .ios: "iOS"
        case .android: "Android"
        case .windows: "Windows"
        case .linux: "Linux"
        case .harmony: "HarmonyOS"
        case .web: "Web"
        case nil: "Target"
        }
    }

    private static func extractGuestStderrSnippet(from message: String) -> String? {
        let searchRange: Range<String.Index>
        if let exitMarker = message.range(of: "(exit ") {
            searchRange = exitMarker.upperBound..<message.endIndex
        } else {
            searchRange = message.startIndex..<message.endIndex
        }
        guard let marker = message.range(of: "): ", range: searchRange) else { return nil }
        let snippet = message[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !snippet.isEmpty else { return nil }
        return String(snippet.prefix(240))
    }

    private static func extractGuestOperation(from message: String) -> String? {
        if let start = message.range(of: "Desktop guest command failed ["),
           let end = message[start.upperBound...].range(of: "]") {
            let token = message[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty { return token }
        }
        if let start = message.range(of: "Could not execute desktop guest "),
           let end = message[start.upperBound...].range(of: " command") {
            let token = message[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty { return token }
        }
        return nil
    }

    private static func extractGuestExitCode(from message: String) -> String? {
        guard let start = message.range(of: "(exit "),
              let end = message[start.upperBound...].range(of: ")") else {
            return nil
        }
        let code = message[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, code.allSatisfy({ $0.isNumber || $0 == "-" }) else { return nil }
        return code
    }

    private static func firstSentence(of text: String) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.count <= 180 { return singleLine }
        return String(singleLine.prefix(177)) + "…"
    }
}
