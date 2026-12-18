import AppKit
import FaberCore
import SwiftUI

/// Native macOS Settings (`⌘,`) for Faber Review.
/// - Direct builds: `Permissions` + `Updates` tabs.
/// - Mac App Store builds (`-DFABER_APP_STORE`): `Permissions` only (no self-updater).
struct FaberSettingsView: View {
    @Bindable var permissionsManager: FaberPermissionsManager
    @Bindable var workbenchViewModel: WorkbenchViewModel
    #if DirectStudio && !FABER_APP_STORE
    @Bindable var updateController: FaberUpdateController
    #endif

    @State private var selectedTab: SettingsTab = .permissions

    enum SettingsTab: String, Hashable {
        case permissions
        case updates
    }

    var body: some View {
        #if DirectStudio && !FABER_APP_STORE
        TabView(selection: $selectedTab) {
            FaberPermissionsSettingsView(
                permissionsManager: permissionsManager,
                workbenchViewModel: workbenchViewModel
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
        .frame(minWidth: 600, minHeight: 540)
        #else
        FaberPermissionsSettingsView(
            permissionsManager: permissionsManager,
            workbenchViewModel: workbenchViewModel
        )
        .frame(minWidth: 600, minHeight: 540)
        #endif
    }
}

/// Native macOS Permissions settings pane modeled after Mochie's `PermissionsSettingsSection`:
/// 1. Project Folder Access (security-scoped bookmarks — MAS + Direct)
/// 2. macOS System Permissions (Accessibility & Screen Recording — Direct optional / MAS N/A)
/// 3. Companion Runtime (`review.faber.daemon` — Direct live status / MAS Companion CLI guidance)
struct FaberPermissionsSettingsView: View {
    @Bindable var permissionsManager: FaberPermissionsManager
    @Bindable var workbenchViewModel: WorkbenchViewModel

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            projectFoldersSection
            systemPermissionsSection
            companionRuntimeSection
        }
        .formStyle(.grouped)
        .task {
            permissionsManager.restoreGrantedFolders()
            permissionsManager.refreshSystemPermissions()
            await permissionsManager.refreshCompanionStatus(using: workbenchViewModel.daemonClient)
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
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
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
                        workbenchViewModel.loadProject(at: url)
                    }
                } label: {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.vertical, 2)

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
                .padding(.vertical, 4)
            } else {
                ForEach(permissionsManager.grantedFolders) { folder in
                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Image(systemName: folder.isReadable ? "folder.fill" : "folder.badge.questionmark")
                            .foregroundStyle(folder.isReadable ? Color.accentColor : Color.orange)
                            .frame(width: 20)

                        VStack(alignment: .leading, spacing: 2) {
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
                                workbenchViewModel.loadProject(at: URL(fileURLWithPath: folder.path, isDirectory: true))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        Button {
                            permissionsManager.revealFolderInFinder(path: folder.path)
                        } label: {
                            Image(systemName: "magnifyingglass")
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
                    .padding(.vertical, 2)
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
                    .frame(width: 28, height: 28)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(WorkbenchMode.isAppStoreBuild ? "macOS System Permissions · N/A in App Sandbox" : "macOS System Permissions · Optional (Host-Window Mode)")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        WorkbenchMode.isAppStoreBuild
                            ? "The Mac App Store edition runs inside App Sandbox for Static Design-System Audits, Asset-Binary Audits, Review artifacts, Design Atlas, and App Icon without host TCC permissions."
                            : "Only needed when inspecting live macOS windows on this Mac. Static audits, Review artifacts, Design Atlas, and App Icon work without these permissions."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: WorkbenchMetrics.spaceSM)

                if !WorkbenchMode.isAppStoreBuild {
                    Button {
                        permissionsManager.refreshSystemPermissions()
                    } label: {
                        Label("Re-check", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(permissionsManager.isRefreshingPermissions)
                }
            }
            .padding(.vertical, 2)

            ForEach(FaberSystemPermissionID.allCases) { perm in
                let status = permissionsManager.status(for: perm)
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Image(systemName: perm.symbolName)
                        .font(.callout)
                        .foregroundStyle(status.isGranted ? Color.green : Color.secondary)
                        .frame(width: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: WorkbenchMetrics.spaceXS) {
                            Text(perm.title)
                                .font(.callout.weight(.medium))
                            statusPill(
                                label: status.displayLabel,
                                color: status.isGranted ? .green : (status == .notApplicableInSandbox ? .secondary : .orange)
                            )
                        }
                        Text(perm.benefitCopy)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: WorkbenchMetrics.spaceSM)

                    if !WorkbenchMode.isAppStoreBuild {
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
                }
                .padding(.vertical, 2)
            }

            if !WorkbenchMode.isAppStoreBuild {
                HStack {
                    Text("If macOS asks you to add the app manually, drag Faber Review into the System Settings list.")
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
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: 2) {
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

                if !WorkbenchMode.isAppStoreBuild {
                    Button {
                        Task {
                            await workbenchViewModel.connectAndSyncWithDaemon()
                            await permissionsManager.refreshCompanionStatus(using: workbenchViewModel.daemonClient)
                        }
                    } label: {
                        Label("Re-check", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Companion Runtime")
        } footer: {
            if WorkbenchMode.isAppStoreBuild {
                Text("Live VM streaming (tart, limactl, qemu, adb, playwright) is managed outside App Sandbox via the companion Faber CLI (`faber` / `faberd`). All static audits, asset checks, artifact diffs, Design Atlas, and App Icon tools run directly inside Faber Review.")
            } else {
                Text("Faber Review connects to `review.faber.daemon` over its local control and media sockets for live multi-OS streaming and automated matrix captures.")
            }
        }
    }

    // MARK: - Helpers

    private var companionBadgeColor: Color {
        switch permissionsManager.companionStatus {
        case .connected: .green
        case .checking, .unknown: .secondary
        case .offline: .orange
        case .sandboxedGuidance: .accentColor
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
            return "Daemon offline (\(detail)). Start `faberd` or install via `faber daemon install` for live VM streaming."
        case .sandboxedGuidance:
            return "App Store sandbox mode active. Use the companion Faber CLI for live VM captures, then review artifacts and run static/asset audits right here."
        }
    }

    private func statusPill(label: String, color: Color) -> some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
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
