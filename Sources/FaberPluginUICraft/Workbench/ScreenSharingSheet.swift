#if DirectStudio
import FaberPluginHostUI
import FaberDaemonCore
import FaberRuntime
import FaberProtocol
import SwiftUI

enum SharingDestination: Identifiable, Sendable, Equatable {
    case machine
    case guest(id: String, session: String, epoch: UInt64, platform: LivePlatform, name: String,
               desktop: LinuxDesktop?, project: WorkbenchViewModel.ProjectContext)

    var id: String {
        switch self {
        case .machine: "machine"
        case .guest(_, let session, _, _, _, _, _): session
        }
    }

    init?(_ target: WorkbenchTargetState, project: WorkbenchViewModel.ProjectContext) {
        guard let session = target.sessionId, target.isRunning, !target.isBusy else { return nil }
        switch target.platform {
        case .windows:
            self = .guest(id: target.id, session: session, epoch: target.epoch, platform: .windows,
                          name: target.sessionDevice ?? LocalVMManager.defaultVMName(for: .windows),
                          desktop: nil, project: project)
        case .linux:
            guard let desktop = target.desktop else { return nil }
            self = .guest(id: target.id, session: session, epoch: target.epoch, platform: .linux,
                          name: target.sessionDevice ?? desktop.defaultDevice, desktop: desktop, project: project)
        default: return nil
        }
    }
}

struct ScreenSharingSheet: View {
    let destination: SharingDestination
    let viewModel: WorkbenchViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var port = "5900"
    @State private var vncPassword = ""
    @State private var savePasswordInKeychain = false
    @State private var busy = false
    @State private var connectingDirect = false
    @State private var suggestExternalFallback = false
    @State private var failure: String?
    @State private var lease: ScreenSharingLease?
    @State private var codeExpired = false

    static func parsePort(_ text: String) -> Int? {
        guard let port = UInt16(text.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else { return nil }
        return Int(port)
    }

    private var available: Bool {
        guard case .guest(let id, _, _, _, _, _, _) = destination else { return true }
        guard let target = viewModel.targets.first(where: { $0.id == id }) else { return false }
        return SharingDestination(target, project: viewModel.projectContext) == destination &&
            viewModel.console(for: target)?.blocksInput != true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            switch destination {
            case .machine:
                Text("Connect to Machine").font(.headline)
                Form {
                    TextField("Host", text: $host, prompt: Text("Computer name or IP address"))
                    TextField("Port", text: $port)
                    SecureField("VNC Password (optional)", text: $vncPassword)
                    Toggle("Save password in macOS Keychain", isOn: $savePasswordInKeychain)
                }
                .disabled(busy || connectingDirect)
                Text("Direct-operate in Faber Workbench (supports RFB 3.3/3.8 + VncAuth + ⇧⌘A annotation) or open in macOS Screen Sharing.")
                    .foregroundStyle(.secondary)
                machineActions
            case .guest(_, _, _, _, let name, _, _):
                Text("Open in Screen Sharing").font(.headline)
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
                    actions
                }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        }
        .padding(WorkbenchMetrics.spaceXL)
        .frame(width: WorkbenchMetrics.sidebarMaxWidth + WorkbenchMetrics.spaceXL * 4)
        .interactiveDismissDisabled(lease != nil)
        .onDisappear {
            vncPassword = ""
            lease?.close()
            if viewModel.sharingDestination == destination { viewModel.sharingDestination = nil }
        }
        .onChange(of: available, initial: true) { _, valid in if !valid { disconnect() } }
        .task(id: lease != nil) {
            while let lease, !Task.isCancelled {
                if !lease.isActive {
                    if lease.authenticated { disconnect() }
                    else {
                        lease.close()
                        self.lease = nil
                        failure = "Screen Sharing ended before authentication. Open it again to get a new code."
                    }
                    return
                }
                if lease.authenticated { codeExpired = true }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private var machineActions: some View {
        HStack {
            Button("Open in Screen Sharing") {
                busy = true
                failure = nil
            }
            .disabled(busy || connectingDirect)
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(connectingDirect ? "Connecting…" : "Connect in Workbench") {
                connectingDirect = true
                failure = nil
                suggestExternalFallback = false
            }
            .keyboardShortcut(.defaultAction)
            .disabled(busy || connectingDirect)
        }
        .onDisappear {
            vncPassword = ""
        }
        .task(id: connectingDirect) {
            guard connectingDirect else { return }
            defer {
                connectingDirect = false
            }
            let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedPort = Self.parsePort(port)
            let enteredPassword = vncPassword
            let shouldSave = savePasswordInKeychain
            do {
                guard let parsedPort else {
                    throw RealMachineRFBError.invalidInput("Enter a port from 1 to 65535.")
                }
                let endpoint = try RealMachineRFBEndpoint(host: address, port: parsedPort)
                guard !Task.isCancelled else { return }
                _ = try await viewModel.connectRealMachineRFB(
                    host: endpoint.host,
                    port: endpoint.port,
                    ephemeralPassword: enteredPassword.isEmpty ? nil : enteredPassword
                )
                guard !Task.isCancelled else { return }
                if shouldSave && !enteredPassword.isEmpty {
                    try await Task.detached { () throws in
                        let keychain = VNCKeychainStore()
                        try keychain.savePassword(enteredPassword, host: endpoint.host, port: endpoint.port)
                    }.value
                }
                vncPassword = ""
                dismiss()
            } catch is CancellationError {
                return
            } catch let rfbError as RealMachineRFBError {
                suggestExternalFallback = rfbError.suggestScreenSharingFallback
                failure = rfbError.localizedDescription
            } catch {
                let message = error.localizedDescription
                suggestExternalFallback = message.localizedCaseInsensitiveContains("Open in Screen Sharing")
                failure = message
            }
        }
        .task(id: busy) {
            guard busy else { return }
            defer { busy = false }
            let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedPort = Self.parsePort(port)
            do {
                try await Task.detached { () throws in
                    guard let parsedPort else {
                        throw LiveRuntimeError.invalidInput("Enter a port from 1 to 65535.")
                    }
                    try ScreenSharing.openMachine(host: address, port: parsedPort)
                }.value
                guard !Task.isCancelled else { return }
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private var actions: some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(busy ? "Opening…" : "Open in Screen Sharing") {
                busy = true
                failure = nil
            }
            .keyboardShortcut(.defaultAction)
            .disabled(!available || busy)
        }
        .task(id: busy) {
            guard busy else { return }
            defer { busy = false }
            let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedPort = Self.parsePort(port)
            let selected = destination
            do {
                let result = try await Task.detached { () throws -> ScreenSharingLease? in
                    switch selected {
                    case .machine:
                        guard let parsedPort else {
                            throw LiveRuntimeError.invalidInput("Enter a port from 1 to 65535.")
                        }
                        try ScreenSharing.openMachine(host: address, port: parsedPort)
                        return nil
                    case .guest(_, let session, let epoch, let platform, let name, _, _):
                        return try ScreenSharing.openGuest(platform: platform, name: name, sessionID: session, epoch: epoch)
                    }
                }.value
                guard !Task.isCancelled, available else { result?.close(); return }
                if let result { codeExpired = false; lease = result } else { dismiss() }
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func disconnect() {
        lease?.close()
        lease = nil
        dismiss()
    }
}
#endif
