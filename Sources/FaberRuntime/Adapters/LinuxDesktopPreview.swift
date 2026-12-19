import FaberRust
import CryptoKit
import FaberProtocol
import Foundation

/// A live window in a named local guest. Width, height, scene and theme are
/// launch arguments read back from the process, not measurements of its pixels.
public struct LinuxDesktopEvidence: Codable, Equatable, Sendable {
    public let desktop: LinuxDesktop
    public let projectKey: String
    public let toolkit: String
    public let observedDesktop: String
    public let nativeDesktop: Bool
    public let appID: String
    public let scene: String
    public let theme: String
    public let width: Int
    public let height: Int
    public let pid: Int
    public let monitorPixels: [Int]?

    /// A pin is normalized to the complete monitor, not the requested client size.
    package func matchesCapture(_ pixels: [Int], client: [Int]) -> Bool {
        client == [width, height] && pixels.count == 2 && pixels.allSatisfy { $0 > 0 } && monitorPixels == pixels
    }

    package static let scenes: Set<String> = {
        var scenes = Set<String>()
        var index = 0
        while let text = faber_linux_scene_v1(index) {
            index += 1
            scenes.insert(String(cString: text))
        }
        return scenes
    }()

    public static func key(for projectRoot: URL) -> String {
        let path = projectRoot.standardizedFileURL.resolvingSymlinksInPath().path
        return SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Keep the watcher and the isolated build on exactly the same inputs.
    /// Never recursively copy the workspace, the sibling client, or host artifacts.
    public static func sources(for projectRoot: URL, desktop: LinuxDesktop) throws -> [URL] {
        let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath()
        let client = "linux/\(desktop.rawValue)"
        var needed: Set<String> = ["core/go.mod", "\(client)/go.mod", "\(client)/Makefile"]
        var files: [URL] = []
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        func collect(_ directory: String) throws {
            let url = root.appendingPathComponent(directory)
            guard url.resolvingSymlinksInPath().path == url.path else {
                throw LiveRuntimeError.invalidInput("Expected a local \(directory) source directory.")
            }
            let entries = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            for file in entries {
                let attrs = try file.resourceValues(forKeys: Set(keys))
                let name = file.lastPathComponent
                let bytes = Array(name.utf8)
                let relative = directory + "/" + name
                switch faber_linux_source_v1(bytes, bytes.count, attrs.isSymbolicLink == true,
                    attrs.isDirectory == true, attrs.isRegularFile == true) {
                case 1: try collect(relative)
                case 2:
                    needed.remove(relative)
                    files.append(root.appendingPathComponent(relative))
                default: continue
                }
            }
        }
        for directory in ["core", client] {
            guard fm.fileExists(atPath: root.appendingPathComponent(directory).path) else {
                throw LiveRuntimeError.invalidInput("Expected a local \(directory) source directory.")
            }
            try collect(directory)
        }
        guard needed.isEmpty else {
            throw LiveRuntimeError.invalidInput("Missing Linux build inputs: \(needed.sorted().joined(separator: ", ")).")
        }
        return files.sorted { $0.path < $1.path }
    }
}

extension LinuxLiveAdapter {
    func verifyDesktopGuest(desktop: LinuxDesktop, instance: String) throws {
        guard instance == desktop.defaultDevice else {
            throw LiveRuntimeError.invalidInput("\(desktop.title) requires its dedicated \(desktop.defaultDevice) guest.")
        }
        let result = try executor.execute(guestCommand(instance, script: LinuxPreviewGuest.identity))
        guard result.exitCode == 0, result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == desktop.rawValue else {
            throw LiveRuntimeError.ioFailed("Expected an isolated \(desktop.title) preview guest. Run \(FaberRuntimeProfile.current.cliName) vm setup linux --name \(instance) with the Faber desktop template.")
        }
    }

    func runningDesktop(_ desktop: LinuxDesktop) -> Bool {
        let name = desktop.defaultDevice
        do {
            try verifyDesktopGuest(desktop: desktop, instance: name)
            let result = try executor.execute(guestCommand(name, script: LinuxPreviewGuest.readiness,
                                                           arguments: [desktop.rawValue]))
            let expected = LinuxPreviewGuest.compositor(native: true, gnome: desktop == .gnome)
            return result.exitCode == 0 && result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == expected
        } catch {
            return false
        }
    }

    /// Read-only probe. Never stages, starts, or builds project code.
    public func inspectDesktop(desktop: LinuxDesktop, instance: String) throws -> LinuxDesktopEvidence {
        try desktopEvidence(desktop: desktop, instance: instance, console: false)
    }

    package func desktopEvidence(desktop: LinuxDesktop, instance: String, console: Bool) throws -> LinuxDesktopEvidence {
        try verifyDesktopGuest(desktop: desktop, instance: instance)
        return try readDesktop(desktop, command: guestCommand(
            instance, script: console ? LinuxPreviewGuest.console : LinuxPreviewGuest.probe, arguments: [desktop.rawValue]
        ))
    }

    /// Explicit start/refresh only. With rebuild disabled the guest must already
    /// have a successful build of this exact project.
    public func launchDesktop(
        desktop: LinuxDesktop, instance: String, projectRoot: URL,
        scene: String = "populated", theme: String = "system",
        width: Int = 1120, height: Int = 740, rebuild: Bool = true, buildDev: Bool = false
    ) throws -> LinuxDesktopEvidence {
        guard Self.validPreview(scene, theme, width, height) else {
            throw LiveRuntimeError.invalidInput("Unsupported Linux demo state, color scheme or dimensions.")
        }
        try verifyDesktopGuest(desktop: desktop, instance: instance)
        let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath()
        let key = LinuxDesktopEvidence.key(for: root)
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-preview-\(UUID().uuidString.lowercased())")
        if rebuild {
            defer { try? FileManager.default.removeItem(at: staging) }
            try copyDesktopSources(desktop, root: root, staging: staging)
        }
        let evidence = try readDesktop(desktop, command: guestCommand(
            instance, script: LinuxPreviewGuest.launch,
            arguments: [desktop.rawValue, key, scene, theme, String(width), String(height),
                        LinuxPreviewGuest.buildTarget(development: buildDev), rebuild ? staging.lastPathComponent : "-"]
        ))
        guard AdapterWorkflow.linuxMatches(
            project: evidence.projectKey == key, scene: evidence.scene == scene, theme: evidence.theme == theme,
            size: evidence.width == width && evidence.height == height
        ) else {
            throw LiveRuntimeError.ioFailed("The live Linux client does not match the requested preview.")
        }
        return evidence
    }

    private static func validPreview(_ scene: String, _ theme: String, _ width: Int, _ height: Int) -> Bool {
        AdapterWorkflow.linuxPreview(
            scene: LinuxDesktopEvidence.scenes.contains(scene),
            theme: ["system", "light", "dark"].contains(theme),
            viewport: faber_linux_viewport_v1(Int64(width), Int64(height))
        )
    }

    private func copyDesktopSources(_ desktop: LinuxDesktop, root: URL, staging: URL) throws {
        let fm = FileManager.default
        let sources = try LinuxDesktopEvidence.sources(for: root, desktop: desktop)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for source in sources {
            let relative = String(source.path.dropFirst(root.path.count + 1))
            let dest = staging.appendingPathComponent(relative)
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source, to: dest)
        }
        let copy = RuntimeCommandSpec(executable: "limactl", arguments: [
            "copy", "--recursive", staging.path, "\(desktop.defaultDevice):/tmp/"
        ])
        let result = try executor.execute(copy)
        guard result.exitCode == 0 else {
            throw LiveRuntimeError.ioFailed("Could not stage \(desktop.title) sources in \(desktop.defaultDevice).")
        }
    }

    private func guestCommand(_ instance: String, script: String, arguments: [String] = []) -> RuntimeCommandSpec {
        RuntimeCommandSpec(executable: "limactl", arguments: [
            "shell", "--workdir=/tmp", instance, "--", "/usr/bin/python3", "-I", "-c", script
        ] + arguments)
    }

    private func readDesktop(_ desktop: LinuxDesktop, command: RuntimeCommandSpec) throws -> LinuxDesktopEvidence {
        let result = try executor.execute(command)
        guard result.exitCode == 0 else {
            // Keep arbitrary compiler output and project logs out of daemon receipts.
            let message = result.stderrString.split(separator: "\n").last { $0.hasPrefix("Faber: ") }
            throw LiveRuntimeError.commandFailed(
                command: "limactl shell \(desktop.defaultDevice) (Linux preview)",
                exitCode: result.exitCode, stderr: message.map { String($0.prefix(240)) } ?? "Could not verify a live \(desktop.title) window."
            )
        }
        guard let evidence = try? JSONDecoder().decode(LinuxDesktopEvidence.self, from: result.stdout),
              AdapterWorkflow.linuxIdentity(
                desktop: evidence.desktop == desktop, toolkit: evidence.toolkit == desktop.toolkit,
                process: evidence.pid > 1 && evidence.appID == "im.mochie.app.\(desktop.rawValue)",
                shell: evidence.observedDesktop == LinuxPreviewGuest.compositor(native: evidence.nativeDesktop, gnome: desktop == .gnome)
              ),
              evidence.projectKey.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
              Self.validPreview(evidence.scene, evidence.theme, evidence.width, evidence.height) else {
            throw LiveRuntimeError.ioFailed("Invalid \(desktop.title) client or compositor evidence.")
        }
        return evidence
    }
}
