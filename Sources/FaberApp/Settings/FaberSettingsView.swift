import AppKit
import FaberCore
import FaberPluginHostUI
import FaberProtocol
import SwiftUI

/// Native macOS Settings (`⌘,`) for Faber (`Permissions` + `Updates` tabs).
struct FaberSettingsView: View {
    @Bindable var permissionsManager: FaberPermissionsManager
    let workbenchHost: any FaberWorkbenchHostUI
    @Bindable var updateController: FaberUpdateController
    var requestedTab: Binding<String?> = .constant(nil)

    @State private var selectedTab: SettingsTab = .permissions

    enum SettingsTab: String, Hashable {
        case permissions
        case updates
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            FaberPermissionsSettingsView(
                permissionsManager: permissionsManager,
                workbenchHost: workbenchHost
            )
            .tabItem {
                Label("Permissions", systemImage: "lock.shield")
            }
            .tag(SettingsTab.permissions)

            FaberUpdateSettingsView(controller: updateController)
                .tabItem {
                    Label("Updates", systemImage: "arrow.triangle.2.circlepath")
                }
                .tag(SettingsTab.updates)
        }
        .frame(minWidth: WorkbenchMetrics.settingsMinWidth, minHeight: WorkbenchMetrics.settingsMinHeight)
        .accessibilityIdentifier("faber.settings.root")
        .onAppear {
            applyRequestedTab(requestedTab.wrappedValue)
        }
        .onChange(of: requestedTab.wrappedValue) { _, newValue in
            applyRequestedTab(newValue)
        }
    }

    private func applyRequestedTab(_ rawValue: String?) {
        guard let rawValue, let tab = SettingsTab(rawValue: rawValue) else { return }
        selectedTab = tab
        requestedTab.wrappedValue = nil
    }
}

/// Native macOS Permissions settings pane modeled after Mochie's `PermissionsSettingsSection`:
/// 1. Project Folder Access (security-scoped bookmarks — MAS + Direct)
/// 2. macOS System Permissions (Accessibility & Screen Recording — Direct optional / MAS N/A)
/// 3. Companion Runtime (`review.faber.daemon` — Direct live status / MAS Companion CLI guidance)
struct FaberPermissionsSettingsView: View {
    @Bindable var permissionsManager: FaberPermissionsManager
    let workbenchHost: any FaberWorkbenchHostUI

    @Environment(\.scenePhase) private var scenePhase
    @State private var isRecheckingCompanion = false

    var body: some View {
        Form {
            projectFoldersSection
            systemPermissionsSection
            companionRuntimeSection
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("faber.settings.permissions.root")
        .task {
            permissionsManager.restoreGrantedFolders()
            permissionsManager.refreshSystemPermissions()
            await permissionsManager.refreshCompanionStatus(using: workbenchHost.companionHealthProvider)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                permissionsManager.restoreGrantedFolders()
                permissionsManager.refreshSystemPermissions()
            }
        }
    }

    // MARK: - 1. Project Folder Access (Security-Scoped Bookmarks)

    private var projectFoldersSection: some View {
        Section {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                Image(systemName: "folder.badge.gearshape")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: WorkbenchMetrics.settingsIconSlotWidth)
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                    Text("Security-Scoped Project Folders")
                        .font(.subheadline.weight(.semibold))
                    Text("Folders you grant stay accessible across launches for Static Design-System Audits, Asset-Binary Audits, and Review artifacts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: WorkbenchMetrics.spaceSM)
                Button {
                    if let url = permissionsManager.presentAddFolderPanel() {
                        workbenchHost.loadProject(at: url)
                    }
                } label: {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.vertical, WorkbenchMetrics.spaceXXS)

            if let error = permissionsManager.lastErrorMessage, !error.isEmpty {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if permissionsManager.grantedFolders.isEmpty {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Image(systemName: "tray")
                        .foregroundStyle(.secondary)
                    Text("No project folders granted yet. Click Add Folder… or open a project in Workbench (⌘O).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, WorkbenchMetrics.spaceXS)
            } else {
                ForEach(permissionsManager.grantedFolders) { folder in
                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Image(systemName: folder.isReadable ? "folder.fill" : "folder.badge.questionmark")
                            .foregroundStyle(folder.isReadable ? Color.accentColor : Color.orange)
                            .frame(width: WorkbenchMetrics.settingsIconSlotSmallWidth)

                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                            HStack(spacing: WorkbenchMetrics.spaceXS) {
                                Text(folder.displayName)
                                    .font(.callout.weight(.medium))
                                    .lineLimit(1)
                                statusPill(
                                    label: folder.isReadable ? "Readable" : "Unavailable",
                                    color: folder.isReadable ? .green : .orange
                                )
                            }
                            Text(abbreviatedPath(folder.path))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: WorkbenchMetrics.spaceSM)

                        if folder.isReadable {
                            Button("Open") {
                                workbenchHost.loadProject(at: URL(fileURLWithPath: folder.path, isDirectory: true))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button {
                            permissionsManager.revealFolderInFinder(path: folder.path)
                        } label: {
                            Image(systemName: "folder")
                        }
                        .buttonStyle(.borderless)
                        .help("Reveal in Finder")
                        .accessibilityLabel("Reveal \(folder.displayName) in Finder")

                        Button(role: .destructive) {
                            permissionsManager.revokeFolderAccess(id: folder.id)
                        } label: {
                            Text("Revoke")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, WorkbenchMetrics.spaceXXS)
                }
            }
        } header: {
            Text("Project Folder Access")
        } footer: {
            Text("Bookmarks are stored with app-scoped security entitlements and can be revoked at any time.")
        }
    }

    // MARK: - 2. macOS System Permissions

    private var systemPermissionsSection: some View {
        Section {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                Image(nsImage: Self.systemSettingsIcon())
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: WorkbenchMetrics.settingsSystemIconSize, height: WorkbenchMetrics.settingsSystemIconSize)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                    Text("macOS System Permissions · Optional (Host-Window Mode)")
                        .font(.subheadline.weight(.semibold))
                    Text("Only needed when inspecting live macOS windows on this Mac. Static audits, Review artifacts, Design Atlas, and App Icon work without these permissions.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: WorkbenchMetrics.spaceSM)

                Button {
                    permissionsManager.refreshSystemPermissions()
                } label: {
                    Label("Re-check", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(permissionsManager.isRefreshingPermissions)
            }
            .padding(.vertical, WorkbenchMetrics.spaceXXS)

            ForEach(FaberSystemPermissionID.allCases) { perm in
                let status = permissionsManager.status(for: perm)
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Image(systemName: perm.symbolName)
                        .font(.callout)
                        .foregroundStyle(status.isGranted ? Color.green : Color.secondary)
                        .frame(width: WorkbenchMetrics.settingsPermissionIconWidth)

                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        HStack(spacing: WorkbenchMetrics.spaceXS) {
                            Text(perm.title)
                                .font(.callout.weight(.medium))
                            statusPill(
                                label: status.displayLabel,
                                color: status.isGranted ? .green : .orange
                            )
                        }
                        Text(perm.benefitCopy)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: WorkbenchMetrics.spaceSM)

                    if !status.isGranted {
                        Button("Request") {
                            permissionsManager.requestSystemPermission(perm)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button("System Settings…") {
                        permissionsManager.openSystemSettings(for: perm)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.vertical, WorkbenchMetrics.spaceXXS)
            }

            HStack {
                Text("If macOS asks you to add the app manually, drag Faber into the System Settings list.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: WorkbenchMetrics.spaceSM)
                Button {
                    permissionsManager.revealAppInFinder()
                } label: {
                    Label("Reveal App in Finder", systemImage: "app.badge")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        } header: {
            Text("macOS System Permissions")
        }
    }

    // MARK: - 3. Companion Runtime (`review.faber.daemon`)

    private var companionRuntimeSection: some View {
        Section {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                Image(systemName: "server.rack")
                    .font(.title3)
                    .foregroundStyle(permissionsManager.companionStatus.isConnected ? Color.green : Color.secondary)
                    .frame(width: WorkbenchMetrics.settingsIconSlotWidth)

                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                        Text("Companion Runtime")
                            .font(.subheadline.weight(.semibold))
                        Text("review.faber.daemon")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                        statusPill(
                            label: permissionsManager.companionStatus.badgeLabel,
                            color: companionBadgeColor
                        )
                    }

                    Text(companionDetailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: WorkbenchMetrics.spaceSM)

                Button {
                    guard !isRecheckingCompanion else { return }
                    isRecheckingCompanion = true
                    Task {
                        defer { isRecheckingCompanion = false }
                        await workbenchHost.connectAndSyncWithDaemon()
                        await permissionsManager.refreshCompanionStatus(using: workbenchHost.companionHealthProvider)
                    }
                } label: {
                    if isRecheckingCompanion || permissionsManager.companionStatus == .checking {
                        HStack(spacing: WorkbenchMetrics.spaceXS) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Checking…")
                        }
                    } else {
                        Label("Re-check", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isRecheckingCompanion || permissionsManager.companionStatus == .checking)
                .accessibilityIdentifier("faber.settings.permissions.recheck-daemon")
            }
            .padding(.vertical, WorkbenchMetrics.spaceXXS)
        } header: {
            Text("Companion Runtime")
        } footer: {
            Text("Faber connects to `review.faber.daemon` over its local control and media sockets for live multi-OS streaming and automated matrix captures.")
        }
    }

    // MARK: - Helpers

    private var companionBadgeColor: Color {
        switch permissionsManager.companionStatus {
        case .connected: .green
        case .checking, .unknown: .secondary
        case .offline: .orange
        }
    }

    private var companionDetailText: String {
        switch permissionsManager.companionStatus {
        case .unknown:
            return "Checking local daemon status…"
        case .checking:
            return "Querying review.faber.daemon health…"
        case .connected(let version, let activeSessions):
            let versionLabel = version.map { "v\($0)" } ?? "connected"
            return "Connected (\(versionLabel)) · \(activeSessions) active live session\(activeSessions == 1 ? "" : "s")."
        case .offline(let detail):
            return "Daemon offline (\(detail)). Start `faberd` or run `faber doctor --fix` for live VM streaming."
        }
    }

    private func statusPill(label: String, color: Color) -> some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, WorkbenchMetrics.spaceSMTight)
            .padding(.vertical, WorkbenchMetrics.spaceXXS)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func abbreviatedPath(_ path: String) -> String {
        FaberEnvironment.abbreviatedPath(path)
    }

    private static func systemSettingsIcon() -> NSImage {
        let settingsPath = "/System/Applications/System Settings.app"
        if FileManager.default.fileExists(atPath: settingsPath) {
            return NSWorkspace.shared.icon(forFile: settingsPath)
        }
        return NSImage(systemSymbolName: "gearshape.fill", accessibilityDescription: "System Settings")
            ?? NSImage()
    }
}
