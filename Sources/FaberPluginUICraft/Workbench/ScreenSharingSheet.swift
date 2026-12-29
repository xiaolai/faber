import FaberPluginHostUI
import FaberDaemonCore
import FaberRuntime
import FaberProtocol
import SwiftUI

enum SharingDestination: Identifiable, Sendable, Equatable {
    case machine
    case remoteMachine(
        host: String,
        vncPort: Int,
        rdpPort: Int,
        machineId: String?,
        platform: LivePlatform,
        useSSHTunnel: Bool,
        displayName: String
    )
    case guest(id: String, session: String, epoch: UInt64, platform: LivePlatform, name: String,
               desktop: LinuxDesktop?, project: WorkbenchViewModel.ProjectContext)

    var id: String {
        switch self {
        case .machine: "machine"
        case .remoteMachine(let host, let vncPort, let rdpPort, let machineId, let platform, _, _):
            "remote-\(platform.rawValue)-\(machineId ?? host)-\(vncPort)-\(rdpPort)"
        case .guest(_, let session, _, _, _, _, _): session
        }
    }

    static func parseHostAndPort(_ address: String, defaultPort: Int) -> (host: String, port: Int)? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("["), let closeBracket = trimmed.firstIndex(of: "]") {
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
            let rest = trimmed[trimmed.index(after: closeBracket)...]
            if rest.isEmpty { return (host, defaultPort) }
            guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), (1...65535).contains(port) else { return nil }
            return (host, port)
        }
        if let colon = trimmed.lastIndex(of: ":"), !trimmed[..<colon].contains(":") {
            let host = String(trimmed[..<colon])
            let portStr = String(trimmed[trimmed.index(after: colon)...])
            if let port = Int(portStr), (1...65535).contains(port), !host.isEmpty {
                return (host, port)
            }
        }
        return (trimmed, defaultPort)
    }

    init?(
        _ target: WorkbenchTargetState,
        project: WorkbenchViewModel.ProjectContext,
        machines: MachinesConfigDocument? = nil
    ) {
        guard let session = target.sessionId, target.isRunning, !target.isBusy else { return nil }
        guard target.platform == .windows || target.platform == .linux,
              let livePlatform = LivePlatform(rawValue: target.platform.rawValue) else {
            return nil
        }

        // Strict local QEMU gate: only verified qemu-rfb sessions on local/loopback host route to openGuest.
        let isLocalQEMU = target.sessionTransport == "qemu-rfb"
            && (target.sessionHost == nil || ScreenSharing.isLocalHost(target.sessionHost))
        if isLocalQEMU {
            switch target.platform {
            case .windows:
                self = .guest(
                    id: target.id,
                    session: session,
                    epoch: target.epoch,
                    platform: .windows,
                    name: target.sessionDevice ?? LocalVMManager.defaultVMName(for: .windows),
                    desktop: nil,
                    project: project
                )
                return
            case .linux:
                guard let desktop = target.desktop else { return nil }
                self = .guest(
                    id: target.id,
                    session: session,
                    epoch: target.epoch,
                    platform: .linux,
                    name: target.sessionDevice ?? desktop.defaultDevice,
                    desktop: desktop,
                    project: project
                )
                return
            default:
                return nil
            }
        }

        // Direct external TCP/RFB session (never route to local QEMU guest).
        if target.sessionTransport == RealMachineRFBClient.transportTag {
            let raw = target.sessionDevice ?? target.sessionHost ?? ""
            guard let parsed = Self.parseHostAndPort(raw, defaultPort: ScreenSharingMachineResolver.defaultVNCPort) else {
                return nil
            }
            self = .remoteMachine(
                host: parsed.host,
                vncPort: parsed.port,
                rdpPort: ScreenSharingMachineResolver.defaultRDPPort,
                machineId: nil,
                platform: livePlatform,
                useSSHTunnel: false,
                displayName: target.displayTitle
            )
            return
        }

        // Remote lan_ssh Windows/Linux session — prefill from MachinesRegistry (~/.faber/machines.json).
        let doc = machines ?? MachinesRegistry.loadOrDefault().document
        let sessionHost = target.sessionHost?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostWithoutSSHPort = sessionHost.flatMap { Self.parseHostAndPort($0, defaultPort: 22)?.host }
        let matchedEntry: MachineEntry? = doc.machines.first(where: { entry in
            guard entry.kind == .lanSSH, entry.enabled, let entryHost = entry.host else { return false }
            if let sessionHost, !sessionHost.isEmpty, entryHost == sessionHost || entry.id == sessionHost {
                return true
            }
            if let hostWithoutSSHPort, !hostWithoutSSHPort.isEmpty, entryHost == hostWithoutSSHPort {
                return true
            }
            return false
        }) ?? {
            guard let selected = doc.selectedMachine(for: target.platform),
                  selected.kind == .lanSSH, selected.enabled else { return nil }
            return selected
        }()

        let resolvedHost: String?
        if let entryHost = matchedEntry?.host, !entryHost.isEmpty {
            resolvedHost = entryHost
        } else if let sessionHost, !sessionHost.isEmpty, !ScreenSharing.isLocalHost(sessionHost) {
            resolvedHost = sessionHost
        } else {
            resolvedHost = nil
        }
        guard let resolvedHost else { return nil }

        self = .remoteMachine(
            host: resolvedHost,
            vncPort: matchedEntry?.vncPort ?? ScreenSharingMachineResolver.defaultVNCPort,
            rdpPort: matchedEntry?.rdpPort ?? ScreenSharingMachineResolver.defaultRDPPort,
            machineId: matchedEntry?.id,
            platform: livePlatform,
            useSSHTunnel: true,
            displayName: matchedEntry?.name ?? target.sessionDevice ?? resolvedHost
        )
    }
}

enum MachineViewerProtocol: String, CaseIterable, Identifiable, Sendable {
    case vnc
    case rdp

    var id: String { rawValue }
    var label: String {
        switch self {
        case .vnc: "VNC / Screen Sharing"
        case .rdp: "RDP (Windows App)"
        }
    }
}

struct ScreenSharingSheet: View {
    let destination: SharingDestination
    let viewModel: WorkbenchViewModel
    let initialMachinesDocument: MachinesConfigDocument?
    let initialProtocol: MachineViewerProtocol?
    let initialSuggestExternalFallback: Bool
    let initialFailure: FaberErrorPresentation?
    let rdpAppInstalledOverride: Bool?
    let initialSSHPort: Int?
    let initialProxyJump: String?

    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var port = "5900"
    @State private var username = ""
    @State private var vncPassword = ""
    @State private var savePasswordInKeychain = false
    @State private var selectedMachineId: String = ""
    @State private var selectedPlatform: LivePlatform?
    @State private var selectedProtocol: MachineViewerProtocol = .vnc
    @State private var useSSHTunnel = false
    @State private var savedMachines: [MachineEntry] = []
    @State private var rdpAppInstalled = false
    @State private var didInitialize = false
    @State private var lastAppliedMachineId: String = ""
    @State private var lastAppliedProtocol: MachineViewerProtocol = .vnc
    @State private var busy = false
    @State private var connectingDirect = false
    @State private var suggestExternalFallback = false
    @State private var failurePresentation: FaberErrorPresentation?
    @State private var lease: ScreenSharingLease?
    @State private var tunnelLease: SSHPortTunnelLease?
    @State private var tunnelViewerName = "Screen Sharing"
    @State private var codeExpired = false

    init(
        destination: SharingDestination,
        viewModel: WorkbenchViewModel,
        machinesDocument: MachinesConfigDocument? = nil,
        initialProtocol: MachineViewerProtocol? = nil,
        initialSuggestExternalFallback: Bool = false,
        initialFailure: FaberErrorPresentation? = nil,
        rdpAppInstalledOverride: Bool? = nil,
        sshPort: Int? = nil,
        proxyJump: String? = nil
    ) {
        self.destination = destination
        self.viewModel = viewModel
        self.initialMachinesDocument = machinesDocument
        self.initialProtocol = initialProtocol
        self.initialSuggestExternalFallback = initialSuggestExternalFallback
        self.initialFailure = initialFailure
        self.rdpAppInstalledOverride = rdpAppInstalledOverride
        self.initialSSHPort = sshPort
        self.initialProxyJump = proxyJump
    }

    static func parsePort(_ text: String) -> Int? {
        guard let port = UInt16(text.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else { return nil }
        return Int(port)
    }

    private var available: Bool {
        guard case .guest(let id, _, _, _, _, _, _) = destination else { return true }
        guard let target = viewModel.targets.first(where: { $0.id == id }) else { return false }
        return SharingDestination(
            target,
            project: viewModel.projectContext,
            machines: viewModel.healthModel.machinesDocument
        ) == destination &&
            viewModel.console(for: target)?.blocksInput != true
    }

    private var faberPlatform: FaberPlatform? {
        selectedPlatform.flatMap { FaberPlatform(rawValue: $0.rawValue) }
    }

    private var sheetTitle: String {
        switch destination {
        case .machine:
            "Connect to Machine"
        case .remoteMachine(_, _, _, _, _, _, let displayName):
            "Connect to \(displayName)"
        case .guest:
            "Open in Screen Sharing"
        }
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
                switch destination {
                case .machine, .remoteMachine:
                    Text(sheetTitle).font(.headline)
                    if let tunnelLease {
                        activeTunnelView(tunnelLease)
                    } else {
                        remoteMachineForm
                    }
                case .guest(_, _, _, _, let name, _, _):
                    Text(sheetTitle).font(.headline)
                    Text(name).foregroundStyle(.secondary)
                    if let lease {
                        if !codeExpired {
                            Text("Enter this code in Screen Sharing within 60 seconds.")
                            Text(verbatim: lease.password).font(.title.monospaced()).privacySensitive()
                                .task {
                                    try? await Task.sleep(for: .seconds(60))
                                    if !Task.isCancelled { codeExpired = true }
                                }
                        }
                        Text("Keep this sheet open while connected.")
                        Button("Disconnect") { disconnect() }.keyboardShortcut(.cancelAction)
                    } else {
                        Text("Open this local virtual machine in a separate Screen Sharing window.")
                        guestActions
                    }
                }

                if suggestExternalFallback {
                    externalFallbackCallout
                }

                if let failurePresentation,
                   !(suggestExternalFallback && failurePresentation.code == "RFB_APPLEDH_EXTERNAL") {
                    failureCallout(failurePresentation)
                }
            }
            .padding(WorkbenchMetrics.spaceXL)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(
            minWidth: WorkbenchMetrics.screenSharingSheetMinWidth,
            idealWidth: WorkbenchMetrics.screenSharingSheetIdealWidth,
            minHeight: WorkbenchMetrics.screenSharingSheetMinHeight,
            idealHeight: WorkbenchMetrics.screenSharingSheetIdealHeight
        )
        .interactiveDismissDisabled(lease != nil || tunnelLease != nil)
        .onAppear {
            initializeIfNeeded()
        }
        .onDisappear {
            vncPassword = ""
            lease?.close()
            tunnelLease?.close()
            if viewModel.sharingDestination == destination { viewModel.sharingDestination = nil }
        }
        .onChange(of: available, initial: true) { _, valid in if !valid { disconnect() } }
        .onChange(of: selectedMachineId) { _, newId in
            guard didInitialize, newId != lastAppliedMachineId else { return }
            lastAppliedMachineId = newId
            guard !newId.isEmpty,
                  let entry = savedMachines.first(where: { $0.id == newId }) else { return }
            applySavedMachine(entry)
        }
        .onChange(of: selectedProtocol) { _, newProto in
            guard didInitialize, newProto != lastAppliedProtocol else { return }
            lastAppliedProtocol = newProto
            let trimmed = port.trimmingCharacters(in: .whitespacesAndNewlines)
            if let entry = savedMachines.first(where: { $0.id == selectedMachineId }) {
                port = String(newProto == .rdp
                    ? (entry.rdpPort ?? ScreenSharingMachineResolver.defaultRDPPort)
                    : (entry.vncPort ?? ScreenSharingMachineResolver.defaultVNCPort))
            } else if newProto == .rdp && (trimmed.isEmpty || trimmed == "5900") {
                port = String(ScreenSharingMachineResolver.defaultRDPPort)
            } else if newProto == .vnc && (trimmed.isEmpty || trimmed == "3389") {
                port = String(ScreenSharingMachineResolver.defaultVNCPort)
            }
            failurePresentation = nil
            suggestExternalFallback = false
        }
        .task(id: lease != nil) {
            while let lease, !Task.isCancelled {
                if !lease.isActive {
                    if lease.authenticated { disconnect() }
                    else {
                        lease.close()
                        self.lease = nil
                        setFailure(
                            message: "Screen Sharing ended before authentication. Open it again to get a new code.",
                            platform: faberPlatform
                        )
                    }
                    return
                }
                if lease.authenticated { codeExpired = true }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        .task(id: tunnelLease != nil) {
            while let tunnelLease, !Task.isCancelled {
                if !tunnelLease.isActive {
                    tunnelLease.close()
                    self.tunnelLease = nil
                    setFailure(
                        message: "SSH tunnel closed unexpectedly. Reconnect to restore the loopback forward.",
                        platform: faberPlatform
                    )
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private var remoteMachineForm: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            if case .remoteMachine(_, _, _, _, let platform, _, _) = destination {
                Label(
                    "Remote \(Self.platformDisplayName(platform)) machine (lan_ssh) — routed over SSH/TCP, not local QEMU.",
                    systemImage: "network"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Form {
                if !savedMachines.isEmpty {
                    Picker("Saved Machine", selection: $selectedMachineId) {
                        Text("Custom Host").tag("")
                        ForEach(savedMachines) { machine in
                            Text(machineLabel(machine)).tag(machine.id)
                        }
                    }
                }

                Picker("Protocol", selection: $selectedProtocol) {
                    ForEach(MachineViewerProtocol.allCases) { proto in
                        Text(proto.label).tag(proto)
                    }
                }

                TextField("Host", text: $host, prompt: Text("SSH alias, computer name, or IP"))
                TextField("Port", text: $port)
                Toggle("Tunnel over SSH (127.0.0.1)", isOn: $useSSHTunnel)

                if selectedProtocol == .vnc {
                    SecureField("VNC Password (optional)", text: $vncPassword)
                    Toggle("Save password in macOS Keychain", isOn: $savePasswordInKeychain)
                } else {
                    TextField("Username (optional)", text: $username, prompt: Text("Prompted in Windows App"))
                }
            }
            .disabled(busy || connectingDirect)

            if selectedProtocol == .rdp {
                if rdpAppInstalled {
                    Text("Opens Microsoft Windows App via a temporary credential-free .rdp file. Works with Windows RDP and Linux GNOME Remote Desktop / KRdp / xrdp.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Label("Install Microsoft 'Windows App' from the Mac App Store to connect over RDP.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("Direct-operate in Faber Workbench (RFB 3.3/3.8 + VncAuth + ⇧⌘A annotation) or open in macOS Screen Sharing. Enable SSH tunnel when VNC binds to 127.0.0.1.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            machineActions
        }
    }

    private func activeTunnelView(_ lease: SSHPortTunnelLease) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            Label("SSH Tunnel Active", systemImage: "lock.shield")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.green)
            Text(verbatim: "\(lease.displayAddress) → \(lease.remoteHost):\(lease.remotePort)")
                .font(.callout.monospaced())
            Text("Keep this sheet open while \(tunnelViewerName) is connected. Closing disconnects the SSH forward cleanly.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Disconnect") { disconnect() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
    }

    private var externalFallbackCallout: some View {
        HStack(alignment: .top, spacing: WorkbenchMetrics.spaceSM) {
            Image(systemName: "arrow.up.forward.app")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                Text("Compatible with macOS Screen Sharing")
                    .font(.callout.weight(.semibold))
                Text("This host uses Apple Screen Sharing auth (AppleDH/ARD). Open it in Screen Sharing for native login.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Open in Screen Sharing") {
                selectedProtocol = .vnc
                busy = true
                failurePresentation = nil
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(busy || connectingDirect)
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                .strokeBorder(Color.accentColor.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
    }

    private func failureCallout(_ presentation: FaberErrorPresentation) -> some View {
        HStack(alignment: .top, spacing: WorkbenchMetrics.spaceSM) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                Text(presentation.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.red)
                Text(presentation.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let remediation = presentation.remediation, !remediation.isEmpty {
                    Text(remediation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.red.opacity(WorkbenchMetrics.badgeFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                .strokeBorder(Color.red.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
    }

    private var machineActions: some View {
        HStack {
            if selectedProtocol == .rdp {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(busy ? "Opening…" : "Open in Windows App (RDP)") {
                    busy = true
                    failurePresentation = nil
                    suggestExternalFallback = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || connectingDirect || !rdpAppInstalled)
            } else {
                Button(busy ? "Opening…" : "Open in Screen Sharing") {
                    busy = true
                    failurePresentation = nil
                }
                .disabled(busy || connectingDirect)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(connectingDirect ? "Connecting…" : "Connect in Workbench") {
                    connectingDirect = true
                    failurePresentation = nil
                    suggestExternalFallback = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(busy || connectingDirect)
            }
        }
        .onDisappear {
            vncPassword = ""
        }
        .task(id: connectingDirect) {
            guard connectingDirect else { return }
            defer { connectingDirect = false }
            let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedPort = Self.parsePort(port)
            let enteredPassword = vncPassword
            let shouldSave = savePasswordInKeychain
            let tunnelEnabled = useSSHTunnel
            let platformHint = selectedPlatform
            let faberPlatformHint = faberPlatform
            let parsedSSH = tunnelEnabled ? (try? SSHConnectionSpec.parse(address)) : nil
            let resolvedSSHPort = initialSSHPort ?? parsedSSH?.port
            let resolvedProxyJump = initialProxyJump ?? parsedSSH?.proxyJump
            var openedTunnel: SSHPortTunnelLease?
            do {
                guard let parsedPort else {
                    throw RealMachineRFBError.invalidInput("Enter a port from 1 to 65535.")
                }
                let connectHost: String
                let connectPort: Int
                let daemonTunnelHost: String?
                let daemonRemotePort: Int?
                if tunnelEnabled {
                    // Let faberd itself open and own the SSHPortTunnelLease so loopback RFB
                    // stays fail-closed for unowned callers.
                    connectHost = "127.0.0.1"
                    connectPort = parsedPort
                    daemonTunnelHost = address
                    daemonRemotePort = parsedPort
                } else {
                    let endpoint = try RealMachineRFBEndpoint(host: address, port: parsedPort)
                    connectHost = endpoint.host
                    connectPort = endpoint.port
                    daemonTunnelHost = nil
                    daemonRemotePort = nil
                }
                guard !Task.isCancelled else {
                    openedTunnel?.close()
                    return
                }
                _ = try await viewModel.connectRealMachineRFB(
                    host: connectHost,
                    port: connectPort,
                    ephemeralPassword: enteredPassword.isEmpty ? nil : enteredPassword,
                    sshTunnel: openedTunnel,
                    displayHost: tunnelEnabled ? address : nil,
                    displayPort: tunnelEnabled ? parsedPort : nil,
                    sshTunnelHost: daemonTunnelHost,
                    sshRemotePort: daemonRemotePort,
                    sshPort: tunnelEnabled ? resolvedSSHPort : nil,
                    proxyJump: tunnelEnabled ? resolvedProxyJump : nil
                )
                // Ownership transferred to WorkbenchViewModel on success.
                openedTunnel = nil
                guard !Task.isCancelled else {
                    vncPassword = ""
                    return
                }
                if shouldSave && !enteredPassword.isEmpty {
                    let saveHost = tunnelEnabled ? address.trimmingCharacters(in: .whitespacesAndNewlines) : connectHost
                    let savePort = tunnelEnabled ? parsedPort : connectPort
                    let warning = await Task.detached {
                        Self.persistVNCPasswordBestEffort(
                            password: enteredPassword,
                            host: saveHost,
                            port: savePort,
                            platform: faberPlatformHint
                        )
                    }.value
                    if let warning {
                        viewModel.liveRuntimeGuidanceBanner = "Connected, but could not save the VNC password in macOS Keychain: \(warning.summary)"
                    }
                }
                vncPassword = ""
                dismiss()
            } catch is CancellationError {
                openedTunnel?.close()
                return
            } catch let rfbError as RealMachineRFBError {
                openedTunnel?.close()
                if case .ioFailed = rfbError {
                    await checkRDPFallbackAfterFailure(
                        host: address,
                        vncPort: parsedPort ?? ScreenSharingMachineResolver.defaultVNCPort,
                        platform: platformHint,
                        viaSSHTunnel: tunnelEnabled,
                        sshPort: resolvedSSHPort,
                        proxyJump: resolvedProxyJump
                    )
                }
                suggestExternalFallback = rfbError.suggestScreenSharingFallback
                setFailure(rfbError, platform: faberPlatformHint)
            } catch {
                openedTunnel?.close()
                let presentation = FaberErrorCatalog.describe(error, platform: faberPlatformHint)
                if presentation.code == "ERR_CONNECTION_REFUSED" || presentation.code == "RUNTIME_ERROR" {
                    await checkRDPFallbackAfterFailure(
                        host: address,
                        vncPort: parsedPort ?? ScreenSharingMachineResolver.defaultVNCPort,
                        platform: platformHint,
                        viaSSHTunnel: tunnelEnabled,
                        sshPort: resolvedSSHPort,
                        proxyJump: resolvedProxyJump
                    )
                }
                suggestExternalFallback = presentation.code == "RFB_APPLEDH_EXTERNAL"
                failurePresentation = presentation
            }
        }
        .task(id: busy) {
            guard busy else { return }
            defer { busy = false }
            let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedPort = Self.parsePort(port)
            let tunnelEnabled = useSSHTunnel
            let proto = selectedProtocol
            let user = username
            let platformHint = selectedPlatform
            let faberPlatformHint = faberPlatform
            let parsedSSH = tunnelEnabled ? (try? SSHConnectionSpec.parse(address)) : nil
            let resolvedSSHPort = initialSSHPort ?? parsedSSH?.port
            let resolvedProxyJump = initialProxyJump ?? parsedSSH?.proxyJump
            let rdpPortForFallback = savedMachines.first(where: { $0.id == selectedMachineId })?.rdpPort
                ?? ScreenSharingMachineResolver.defaultRDPPort
            do {
                guard let parsedPort else {
                    throw LiveRuntimeError.invalidInput("Enter a port from 1 to 65535.")
                }
                if proto == .rdp {
                    if tunnelEnabled {
                        let lease = try await Task.detached { () throws -> SSHPortTunnelLease in
                            let l = try SSHPortTunnelLease.open(
                                host: address,
                                remotePort: parsedPort,
                                sshPort: resolvedSSHPort,
                                proxyJump: resolvedProxyJump
                            )
                            do {
                                _ = try ScreenSharing.openRDP(host: l.localHost, port: l.localPort, username: user)
                                return l
                            } catch {
                                l.close()
                                throw error
                            }
                        }.value
                        guard !Task.isCancelled else { lease.close(); return }
                        tunnelViewerName = "Windows App (RDP)"
                        tunnelLease = lease
                        return
                    } else {
                        try await Task.detached { () throws in
                            _ = try ScreenSharing.openRDP(host: address, port: parsedPort, username: user)
                        }.value
                        guard !Task.isCancelled else { return }
                        dismiss()
                        return
                    }
                }

                // VNC via Screen Sharing (with honest preflight before launch).
                if tunnelEnabled {
                    let lease = try await Task.detached { () throws -> SSHPortTunnelLease in
                        let l = try SSHPortTunnelLease.open(
                            host: address,
                            remotePort: parsedPort,
                            sshPort: resolvedSSHPort,
                            proxyJump: resolvedProxyJump
                        )
                        let rdpProbe: (() -> Bool)? = (platformHint == .windows || platformHint == .linux || platformHint == nil) ? {
                            if let tmp = try? SSHPortTunnelLease.open(
                                host: address,
                                remotePort: rdpPortForFallback,
                                sshPort: resolvedSSHPort,
                                proxyJump: resolvedProxyJump,
                                startupTimeout: 4.0
                            ) {
                                defer { tmp.close() }
                                return ScreenSharingPreflight.probeRDPOverTCP(host: tmp.localHost, port: tmp.localPort, timeoutSeconds: 2.0)
                            }
                            return false
                        } : nil
                        let report = ScreenSharingPreflight.probe(
                            host: l.localHost,
                            port: l.localPort,
                            displayHost: address,
                            displayPort: parsedPort,
                            platform: platformHint,
                            viaSSHTunnel: true,
                            rdpPort: rdpPortForFallback,
                            rdpProbe: rdpProbe
                        )
                        guard report.canOpenScreenSharing else {
                            l.close()
                            throw ScreenSharingPreflightError.rejected(report)
                        }
                        do {
                            try ScreenSharing.openMachine(host: l.localHost, port: l.localPort, platform: platformHint, viaSSHTunnel: true, preflight: false)
                            return l
                        } catch {
                            l.close()
                            throw error
                        }
                    }.value
                    guard !Task.isCancelled else { lease.close(); return }
                    tunnelViewerName = "Screen Sharing"
                    tunnelLease = lease
                } else {
                    try await Task.detached { () throws in
                        try ScreenSharing.openMachine(host: address, port: parsedPort, platform: platformHint, viaSSHTunnel: false, preflight: true)
                    }.value
                    guard !Task.isCancelled else { return }
                    dismiss()
                }
            } catch let preflightError as ScreenSharingPreflightError {
                if preflightError.report.status == .rdpOnly, rdpAppInstalled {
                    lastAppliedProtocol = .rdp
                    selectedProtocol = .rdp
                    port = String(preflightError.report.rdpPort ?? ScreenSharingMachineResolver.defaultRDPPort)
                }
                suggestExternalFallback = false
                setFailure(preflightError, platform: faberPlatformHint)
            } catch {
                suggestExternalFallback = false
                setFailure(error, platform: faberPlatformHint)
            }
        }
    }

    private var guestActions: some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(busy ? "Opening…" : "Open in Screen Sharing") {
                busy = true
                failurePresentation = nil
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!available || busy)
        }
        .task(id: busy) {
            guard busy else { return }
            defer { busy = false }
            guard case .guest(_, let session, let epoch, let platform, let name, _, _) = destination else {
                return
            }
            do {
                let result = try await Task.detached { () throws -> ScreenSharingLease in
                    try ScreenSharing.openGuest(platform: platform, name: name, sessionID: session, epoch: epoch)
                }.value
                guard !Task.isCancelled, available else { result.close(); return }
                codeExpired = false
                lease = result
            } catch {
                setFailure(error, platform: FaberPlatform(rawValue: platform.rawValue))
            }
        }
    }

    private func initializeIfNeeded() {
        guard !didInitialize else { return }
        let doc = initialMachinesDocument ?? MachinesRegistry.loadOrDefault().document
        savedMachines = ScreenSharingMachineResolver.savedLANMachines(from: doc)
        rdpAppInstalled = rdpAppInstalledOverride ?? (ScreenSharing.findRDPApp() != nil)
        suggestExternalFallback = initialSuggestExternalFallback
        failurePresentation = initialFailure
        if let initialProtocol {
            selectedProtocol = initialProtocol
        }
        if case .remoteMachine(let rHost, let vncPort, let rdpPort, let machineId, let platform, let tunnel, _) = destination {
            host = rHost
            selectedPlatform = platform
            selectedMachineId = machineId ?? ""
            useSSHTunnel = tunnel
            port = String(selectedProtocol == .rdp ? rdpPort : vncPort)
        } else if selectedProtocol == .rdp {
            port = String(ScreenSharingMachineResolver.defaultRDPPort)
        }
        lastAppliedMachineId = selectedMachineId
        lastAppliedProtocol = selectedProtocol
        didInitialize = true
    }

    private static func platformDisplayName(_ platform: LivePlatform) -> String {
        switch platform {
        case .macos: "macOS"
        case .windows: "Windows"
        case .linux: "Linux"
        case .ios: "iOS"
        case .android: "Android"
        case .harmony: "HarmonyOS"
        case .web: "Web"
        }
    }

    private func applySavedMachine(_ entry: MachineEntry) {
        host = entry.host ?? entry.id
        selectedPlatform = entry.platforms.first.flatMap { LivePlatform(rawValue: $0.rawValue) }
        useSSHTunnel = true
        port = String(selectedProtocol == .rdp
            ? (entry.rdpPort ?? ScreenSharingMachineResolver.defaultRDPPort)
            : (entry.vncPort ?? ScreenSharingMachineResolver.defaultVNCPort))
        failurePresentation = nil
        suggestExternalFallback = false
    }

    private func machineLabel(_ entry: MachineEntry) -> String {
        let plats = entry.platforms.map(\.rawValue).joined(separator: ", ")
        return plats.isEmpty ? entry.name : "\(entry.name) (\(plats))"
    }

    nonisolated static func persistVNCPasswordBestEffort(
        password: String,
        host: String,
        port: Int,
        platform: FaberPlatform?,
        save: (String, String, Int) throws -> Void = { password, host, port in
            try VNCKeychainStore().savePassword(password, host: host, port: port)
        }
    ) -> FaberErrorPresentation? {
        do {
            try save(password, host, port)
            return nil
        } catch {
            return FaberErrorCatalog.describe(error, platform: platform)
        }
    }

    /// Probes whether RDP is reachable as a fallback after a VNC connection failure.
    /// When `viaSSHTunnel` is true, always routes through an ephemeral SSH tunnel to `rdpPort`
    /// (forwarding `sshPort` and `proxyJump`) and never sends raw TCP directly to the SSH alias.
    nonisolated static func resolveRDPFallback(
        host: String,
        vncPort: Int,
        rdpPort: Int,
        platform: LivePlatform?,
        viaSSHTunnel: Bool,
        sshPort: Int? = nil,
        proxyJump: String? = nil,
        openTunnel: (_ host: String, _ remotePort: Int, _ sshPort: Int?, _ proxyJump: String?) throws -> SSHPortTunnelLease = { host, remotePort, sshPort, proxyJump in
            try SSHPortTunnelLease.open(
                host: host,
                remotePort: remotePort,
                sshPort: sshPort,
                proxyJump: proxyJump,
                startupTimeout: 4.0
            )
        },
        rdpProbe: (_ host: String, _ port: Int) -> Bool = { host, port in
            ScreenSharingPreflight.probeRDPOverTCP(host: host, port: port, timeoutSeconds: 2.0)
        },
        directProbe: (_ host: String, _ vncPort: Int, _ platform: LivePlatform?, _ rdpPort: Int) -> ScreenSharingPreflightReport = { host, vncPort, platform, rdpPort in
            ScreenSharingPreflight.probe(
                host: host,
                port: vncPort,
                platform: platform,
                viaSSHTunnel: false,
                checkRDP: true,
                rdpPort: rdpPort
            )
        }
    ) -> Bool {
        if viaSSHTunnel {
            guard let tmp = try? openTunnel(host, rdpPort, sshPort, proxyJump) else {
                return false
            }
            defer { tmp.close() }
            return rdpProbe(tmp.localHost, tmp.localPort)
        }
        return directProbe(host, vncPort, platform, rdpPort).status == .rdpOnly
    }

    private func checkRDPFallbackAfterFailure(
        host: String,
        vncPort: Int,
        platform: LivePlatform?,
        viaSSHTunnel: Bool,
        sshPort: Int? = nil,
        proxyJump: String? = nil
    ) async {
        let rdpPort = savedMachines.first(where: { $0.id == selectedMachineId })?.rdpPort
            ?? ScreenSharingMachineResolver.defaultRDPPort
        let rdpAvailable = await Task.detached {
            Self.resolveRDPFallback(
                host: host,
                vncPort: vncPort,
                rdpPort: rdpPort,
                platform: platform,
                viaSSHTunnel: viaSSHTunnel,
                sshPort: sshPort,
                proxyJump: proxyJump
            )
        }.value
        if rdpAvailable, rdpAppInstalled {
            lastAppliedProtocol = .rdp
            selectedProtocol = .rdp
            port = String(rdpPort)
        }
    }

    private func setFailure(_ error: Error, platform: FaberPlatform?) {
        failurePresentation = FaberErrorCatalog.describe(error, platform: platform)
    }

    private func setFailure(message: String, platform: FaberPlatform?) {
        failurePresentation = FaberErrorCatalog.describe(message, platform: platform)
    }

    private func disconnect() {
        lease?.close()
        lease = nil
        tunnelLease?.close()
        tunnelLease = nil
        dismiss()
    }
}
