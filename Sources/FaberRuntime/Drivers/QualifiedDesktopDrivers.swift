import FaberProtocol
import Foundation

/// Qualified desktop capture and control contract from RFC #2067.
///
/// Each driver stays inside its VM owner. None of these commands target the host desktop.
public struct DesktopDriverQualification: Codable, Equatable, Sendable {
    public let platform: String
    public let vmOwner: String
    public let captureBackend: String
    public let captureKind: String
    public let semanticTree: String
    public let inputInjection: String
    public let logTail: String
    public let shutdown: String
    public let refusesHostDesktop: Bool
    public let qualified: Bool
    public let gaps: [String]
    public let captureCommand: String
    public let semanticCommand: String

    public init(
        platform: String,
        vmOwner: String,
        captureBackend: String,
        captureKind: String,
        semanticTree: String,
        inputInjection: String,
        logTail: String,
        shutdown: String,
        refusesHostDesktop: Bool,
        qualified: Bool,
        gaps: [String],
        captureCommand: String,
        semanticCommand: String
    ) {
        self.platform = platform
        self.vmOwner = vmOwner
        self.captureBackend = captureBackend
        self.captureKind = captureKind
        self.semanticTree = semanticTree
        self.inputInjection = inputInjection
        self.logTail = logTail
        self.shutdown = shutdown
        self.refusesHostDesktop = refusesHostDesktop
        self.qualified = qualified
        self.gaps = gaps
        self.captureCommand = captureCommand
        self.semanticCommand = semanticCommand
    }
}

/// Command plans for the three desktop OS drivers, plus the QEMU shutdown budget.
public enum QualifiedDesktopDrivers {
    /// `kill(pid, 0)` polls at 100 ms. Fifty polls is the 5-second SIGTERM budget.
    public static let sigtermPolls = AdapterWorkflow.Limit.gracefulPolls.value
    /// One second of `kill(pid, 0)` polls after SIGKILL.
    public static let sigkillPolls = AdapterWorkflow.Limit.forcedPolls.value
    public static let pollIntervalSeconds = Double(AdapterWorkflow.Limit.pollMilliseconds.value) / 1_000
    public static let pinnedMacOSImage = "ghcr.io/cirruslabs/macos-sequoia-base:latest"
    public static let goldenImageName = "faber-win11-arm64-golden.qcow2.zst"
    public static let guestBinary = "/usr/local/bin/faber-macos-guest"

    public static var sigtermBudgetSeconds: Double { Double(sigtermPolls) * pollIntervalSeconds }
    public static var sigkillBudgetSeconds: Double { Double(sigkillPolls) * pollIntervalSeconds }

    public static let windowsShutdown = "SIGTERM, then QMP quit, then poll kill(pid, 0) for 5s; SIGKILL and poll kill(pid, 0); unlink the pidfile only after ESRCH"

    private static func gaps(capture: Bool, tree: Bool, captureIssue: String, treeIssue: String) -> [String] {
        switch BrowserRuntime.desktop(capture: capture, tree: tree) {
        case .qualified: []
        case .capture: [captureIssue]
        case .tree: [treeIssue]
        case .both: [captureIssue, treeIssue]
        }
    }

    public static func qualifyMacOS(vmName: String = MacOSLiveAdapter.defaultVMName) throws -> DesktopDriverQualification {
        let clean = try RuntimeInputSanitizer.validateDeviceIdentifier(vmName)
        let capture = macosCaptureSpec(vmName: clean)
        let ax = macosAXSpec(vmName: clean)
        let gaps = gaps(capture: capture.arguments.contains("screencapturekit"),
                        tree: ax.arguments.contains("ax-tree"),
                        captureIssue: "ScreenCaptureKit command is missing", treeIssue: "AX tree command is missing")
        return DesktopDriverQualification(
            platform: "macos",
            vmOwner: "tart",
            captureBackend: "ScreenCaptureKit",
            captureKind: "continuousVideo",
            semanticTree: "AXUIElement",
            inputInjection: "CGEvent",
            logTail: "log stream",
            shutdown: "tart stop \(clean)",
            refusesHostDesktop: true,
            qualified: gaps.isEmpty,
            gaps: gaps,
            captureCommand: capture.displayString,
            semanticCommand: ax.displayString
        )
    }

    public static func qualifyLinux(instance: String = LinuxLiveAdapter.defaultInstanceName) throws -> DesktopDriverQualification {
        let adapter = LinuxLiveAdapter()
        let capture = try adapter.buildHeadlessCaptureCommand(instance: instance)
        let ax = try adapter.buildAXTreeCommand(instance: instance)
        let clean = try RuntimeInputSanitizer.validateDeviceIdentifier(instance)
        let swayBound = capture.displayString.contains("grim") && capture.displayString.contains("faber-sway")
        let atspiBound = ax.displayString.contains("Atspi")
        let gaps = gaps(capture: swayBound, tree: atspiBound, captureIssue: "grim is not bound to the Sway guest session",
                        treeIssue: "AT-SPI2 tree command is missing")
        return DesktopDriverQualification(
            platform: "linux",
            vmOwner: "lima",
            captureBackend: "grim",
            captureKind: "continuousVideo",
            semanticTree: "AT-SPI2",
            inputInjection: "ydotool",
            logTail: "journalctl --user",
            shutdown: "limactl stop \(clean)",
            refusesHostDesktop: true,
            qualified: gaps.isEmpty,
            gaps: gaps,
            captureCommand: capture.displayString,
            semanticCommand: ax.displayString
        )
    }

    public static func qualifyWindows(vmName: String = LocalVMManager.defaultVMName(for: .windows)) throws -> DesktopDriverQualification {
        _ = try RuntimeInputSanitizer.validateDeviceIdentifier(vmName)
        let adapter = WindowsLiveAdapter()
        let capture = try adapter.buildCaptureCommand(host: nil, backend: "wgc")
        let ax = try adapter.buildAXTreeCommand(host: nil)
        let captureText = powershellText(capture)
        let axText = powershellText(ax)
        let gaps = gaps(capture: captureText.contains("--backend") && captureText.contains("wgc"),
                        tree: axText.contains("ax-tree"), captureIssue: "capture command does not request WGC",
                        treeIssue: "UIA tree command is missing")
        return DesktopDriverQualification(
            platform: "windows",
            vmOwner: "qemu-hvf",
            captureBackend: "WGC",
            captureKind: "continuousVideo",
            semanticTree: "UIAutomation",
            inputInjection: "SendInput",
            logTail: "Windows Event Log",
            shutdown: windowsShutdown,
            refusesHostDesktop: true,
            qualified: gaps.isEmpty,
            gaps: gaps,
            captureCommand: captureText,
            semanticCommand: axText
        )
    }

    public static func qualifyAll() throws -> [DesktopDriverQualification] {
        try [qualifyMacOS(), qualifyLinux(), qualifyWindows()]
    }

    public static func macosCaptureSpec(
        vmName: String,
        outputPath: String = "/tmp/faber-frame.png"
    ) -> RuntimeCommandSpec {
        RuntimeCommandSpec(
            executable: "tart",
            arguments: [
                "exec", vmName, "--",
                guestBinary, "capture",
                "--backend", "screencapturekit",
                "--output", outputPath,
            ]
        )
    }

    public static func macosAXSpec(vmName: String) -> RuntimeCommandSpec {
        RuntimeCommandSpec(
            executable: "tart",
            arguments: ["exec", vmName, "--", guestBinary, "ax-tree"]
        )
    }

    private static func powershellText(_ spec: RuntimeCommandSpec) -> String {
        if let index = spec.arguments.firstIndex(of: "-EncodedCommand"),
           index + 1 < spec.arguments.count,
           let decoded = WindowsLiveAdapter.decodePowerShellCommand(spec.arguments[index + 1]) {
            return decoded
        }
        return spec.displayString
    }
}
