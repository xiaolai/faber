#if DirectStudio
import FaberCore
import FaberPluginHostUI
import SwiftUI

/// Native macOS Settings window for Direct builds showing Faber version and 1-click Update & Restart (Decision #272).
struct FaberUpdateSettingsView: View {
    @Bindable var controller: FaberUpdateController

    var body: some View {
        Form {
            Section("About & Updates") {
                LabeledContent("Version") {
                    Text(versionLabel)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        if controller.state.isBusy {
                            ProgressView()
                                .controlSize(.small)
                        } else if controller.badgeState.showsBadge {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                        }
                        Text(controller.statusSummary)
                            .foregroundStyle(isFailedState ? .red : .secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }

                if controller.selfUpdateEnabled {
                    if let lastCheckedAt = controller.lastCheckedAt {
                        LabeledContent("Last Checked") {
                            Text(lastCheckedAt, style: .relative)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let update = controller.availableUpdate,
                       let notes = update.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !notes.isEmpty {
                        DisclosureGroup("Release Notes (\(update.displayVersion))") {
                            ScrollView {
                                Text(notes)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 120)
                        }
                    }

                    HStack {
                        Spacer()

                        if let update = controller.availableUpdate {
                            Button("Check Again") {
                                Task { await controller.checkForUpdates(manual: true) }
                            }
                            .disabled(controller.state.isBusy)

                            Button(update.trayMenuTitle) {
                                Task { await controller.installAvailableUpdateAndRestart() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(controller.state.isBusy)
                        } else {
                            Button("Check for Updates") {
                                Task { await controller.checkForUpdates(manual: true) }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(controller.state.isBusy)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .padding(.vertical, WorkbenchMetrics.spaceSM)
    }

    private var versionLabel: String {
        let id = controller.currentVersion
        if id.build > 0 {
            return "v\(id.version) (build \(id.build))"
        }
        return "v\(id.version)"
    }

    private var isFailedState: Bool {
        if case .failed = controller.state { return true }
        return false
    }
}
#endif
