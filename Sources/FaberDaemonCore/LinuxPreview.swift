import FaberRust
import FaberProtocol
import FaberRuntime
import Foundation

/// Bind a project to one local client VM before admission. A manifest is data,
/// never a source of commands for the host.
package struct LinuxPreview {
    let desktop: LinuxDesktop
    let buildDev: Bool
    let root: URL
    let targetId: String
    let manifest: FaberManifest

    init?(path: String?, targetId: String, device: String?, bundle: String? = nil) throws {
        let explicit = LinuxDesktop.allCases.contains { $0.defaultDevice == device }
        if faber_linux_console_only_v1(explicit, path != nil, bundle != nil) { return nil }
        let reserved = device.map { !$0.utf8.contains(0) && faber_provision_desktop_v1($0, FaberRuntimeProfile.dev.vmNamePrefix) != 0 } ?? false
        let url = path.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath() }
        let parsed = try url.map { try FaberManifest.load(from: $0) }
        guard let url, let parsed, let target = parsed.targets[targetId], target.platform == .linux else {
            if reserved { throw JSONRPCError.invalid("The selected VM requires a matching Linux desktop target.") }
            return nil
        }
        let hasRecipe = target.app != nil || target.build != nil || target.install != nil ||
            !(target.launchArgs ?? []).isEmpty || !(target.sourcePaths ?? []).isEmpty
        guard let profile = target.desktop else {
            if hasRecipe {
                throw JSONRPCError.invalid("Managed local LinuxPreview only supports the legacy Go linux/<desktop> layout. Custom Linux projects (such as nsh/Rust) must use bare_metal_ssh (configure machines.json with activeMode: \"lan_ssh\" and linuxRemoteKind: \"bare_metal_ssh\").")
            }
            if reserved { throw JSONRPCError.invalid("The selected VM requires a matching Linux desktop target.") }
            return nil
        }
        if faber_linux_console_only_v1(target.platform == .linux && (device == nil || device == profile.defaultDevice),
                                       hasRecipe, bundle != nil) { return nil }
        let directory = "linux/\(profile.rawValue)"
        guard faber_observe_linux_recipe_v1(target.platform == .linux, device == nil || profile.defaultDevice == device,
                  bundle == nil && target.app == "\(directory)/build/mochie-\(profile.rawValue)", target.build?.on == .target),
              let argv = target.build?.argv,
              faber_observe_linux_inputs_v1(
                argv == ["make", "-C", directory, "build"] || argv == ["make", "-C", directory, "build-dev"],
                target.build?.cwd == nil && target.install == nil && (target.launchArgs ?? []).isEmpty,
                Set(target.sourcePaths ?? []) == [directory, "core"]) else {
            throw JSONRPCError.invalid("Managed local LinuxPreview only supports the legacy Go \(directory) layout with \(profile.defaultDevice). Custom Linux projects (such as nsh/Rust) must use bare_metal_ssh (configure machines.json with activeMode: \"lan_ssh\" and linuxRemoteKind: \"bare_metal_ssh\").")
        }
        buildDev = argv.last == "build-dev"
        desktop = profile
        root = url.deletingLastPathComponent()
        self.targetId = targetId
        manifest = parsed
    }

    func scene(_ route: String) throws -> String {
        guard let open = manifest.routes[route]?.targets[targetId]?.open,
              faber_observe_linux_demo_v1(open.hasPrefix("demo:"), Self.scenes.contains(String(open.dropFirst(5)))) else {
            throw JSONRPCError.invalid("This demo route is not declared for the Linux client.")
        }
        return String(open.dropFirst(5))
    }

    static let scenes = LinuxDesktopEvidence.scenes

    static func size(_ requested: [Int]?) throws -> [Int] {
        let size = requested ?? ProjectTargetPolicy(platform: .linux, posture: nil, profiled: true, foldableFlow: false).defaultViewport
        guard WorkbenchWorkflow.validViewport(size) else {
            throw JSONRPCError.invalid("Use a Linux preview size between 320×240 and 1440×900.")
        }
        return size
    }

    func launch(live: LiveSession, scene: String = "populated", theme: String = "system",
                size: [Int], rebuild: Bool = true) throws -> [String: String] {
        guard faber_observe_linux_bound_v1(live.platform == .linux && live.host == "local", live.device == desktop.defaultDevice,
                  live.metadata["instance"] == desktop.defaultDevice, live.metadata["targetId"] == targetId) else {
            throw JSONRPCError.offline("The Linux preview guest changed.")
        }
        let proof = try LinuxLiveAdapter().launchDesktop(
            desktop: desktop, instance: desktop.defaultDevice, projectRoot: root, scene: scene, theme: theme,
            width: size[0], height: size[1], rebuild: rebuild, buildDev: buildDev)
        guard faber_observe_linux_evidence_v1(proof.projectKey == LinuxDesktopEvidence.key(for: root), proof.desktop == desktop,
                  proof.scene == scene, proof.theme == theme),
              faber_observe_linux_running_v1(proof.pid > 1, proof.observedDesktop == (desktop == .gnome ? "gnome-shell" : "plasma"),
                                              proof.nativeDesktop) else {
            throw JSONRPCError.offline("The running Linux preview did not match the project and scene.")
        }
        return ["linuxDesktop": desktop.rawValue, "linuxProject": proof.projectKey,
                "linuxShell": proof.observedDesktop, "linuxNativeDesktop": String(proof.nativeDesktop),
                "linuxPID": String(proof.pid), "linuxScene": scene, "theme": theme,
                "viewportWidth": String(size[0]), "viewportHeight": String(size[1])]
    }

    func evidence(_ live: LiveSession, console: Bool = false) throws -> LinuxDesktopEvidence {
        guard faber_observe_linux_bound_v1(live.platform == .linux && live.host == "local", live.device == desktop.defaultDevice,
                  live.metadata["instance"] == desktop.defaultDevice, live.metadata["targetId"] == targetId),
              live.metadata["linuxDesktop"] == desktop.rawValue,
              live.metadata["linuxProject"] == LinuxDesktopEvidence.key(for: root) else {
            throw JSONRPCError.offline("The Linux client registration changed. Reopen the target.")
        }
        let proof = try LinuxLiveAdapter().desktopEvidence(desktop: desktop, instance: desktop.defaultDevice, console: console)
        guard faber_observe_linux_evidence_v1(proof.projectKey == live.metadata["linuxProject"], proof.desktop == desktop,
                  proof.scene == live.metadata["linuxScene"], proof.theme == live.metadata["theme"]),
              faber_observe_linux_running_v1(String(proof.pid) == live.metadata["linuxPID"],
                proof.observedDesktop == live.metadata["linuxShell"], proof.nativeDesktop && live.metadata["linuxNativeDesktop"] == "true") else {
            throw JSONRPCError.offline("The Linux client process changed. Reopen the target.")
        }
        return proof
    }

    func update(live: LiveSession, manager: LiveSessionManager, route: String?, theme: String?,
                size: [Int]?, rebuild: Bool, unverified: [String]) throws -> TargetUpdate {
        let prior = try evidence(live)
        let next = try route.map(scene) ?? prior.scene
        let bounds = try Self.size(size ?? [prior.width, prior.height])
        return TargetUpdate(unverifiedSettings: unverified) {
            let metadata = try launch(live: live, scene: next, theme: theme ?? prior.theme,
                                      size: bounds, rebuild: rebuild)
            try manager.sessionStore.mutateSessions { current in
                guard let index = current.firstIndex(where: { $0 == live }) else {
                    throw JSONRPCError.offline("The Linux preview session ended during refresh.")
                }
                var sessions = current
                var fields = live.metadata.merging(metadata) { _, new in new }
                if let route { fields["routeId"] = route }
                sessions[index] = LiveSession(sessionId: live.sessionId, platform: live.platform,
                    device: live.device, posture: live.posture, host: live.host, status: live.status,
                    startedAt: live.startedAt, metadata: fields)
                return sessions
            }
        }
    }
}
