import FaberRust
import FaberProtocol
import Foundation
import Synchronization

/// Shared canonical selector helper ensuring raw physical serials/endpoints and
/// `physical:<id>` aliases map to one GuestScheduler lease key across CLI and daemon.
public enum MobileDeviceSelector {
    /// Returns the canonical device selector for lease keying and adapter routing.
    /// Emulator/simulator identifiers are preserved unchanged.
    /// For HarmonyOS bare names without `physical:` when `physicalMode == false`, pass
    /// `isConnectedPhysicalHarmonyTarget` when checking live `hdc list targets` in CLI startup.
    public static func canonicalize(
        platform: LivePlatform,
        device: String?,
        physicalMode: Bool = false,
        isConnectedPhysicalAndroidTarget: ((String) -> Bool)? = nil,
        isConnectedPhysicalHarmonyTarget: ((String) -> Bool)? = nil
    ) -> String? {
        guard let raw = device?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let isExplicitPhysical = raw.hasPrefix("physical:")
        let body = isExplicitPhysical
            ? String(raw.dropFirst("physical:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            : raw
        guard !body.isEmpty, body.lowercased() != "booted" else {
            return raw
        }
        switch platform {
        case .ios:
            if isExplicitPhysical || physicalMode {
                return "physical:" + body.lowercased()
            }
            return body
        case .android:
            if isExplicitPhysical {
                return "physical:" + body
            }
            if body.hasPrefix("avd:") || AndroidLiveAdapter.isEmulatorSerial(body) {
                return raw
            }
            if physicalMode || body.contains(":") {
                return "physical:" + body
            }
            if isConnectedPhysicalAndroidTarget?(body) == true {
                return "physical:" + body
            }
            return body
        case .harmony:
            if isExplicitPhysical {
                return "physical:" + body
            }
            if body.hasPrefix("emulator:") || HarmonyOSLiveAdapter.isLocalEmulatorTarget(body) {
                return raw
            }
            if physicalMode || body.contains(":") {
                return "physical:" + body
            }
            if isConnectedPhysicalHarmonyTarget?(body) == true {
                return "physical:" + body
            }
            return "emulator:" + body
        default:
            return raw
        }
    }

    /// Returns `true` when `device` is an explicitly prefixed physical mobile selector
    /// or a verified non-loopback Wi-Fi `host:port` endpoint (never `"default"`, `"phone"`,
    /// emulator names, `avd:*`, `emulator-*`, or `127.0.0.1:*`).
    public static func isUnambiguousPhysicalGuestKey(_ guest: String, platform: FaberPlatform) -> Bool {
        let prefix = "mobile:\(platform.rawValue):"
        guard guest.hasPrefix(prefix) else { return false }
        let suffix = String(guest.dropFirst(prefix.count))
        guard !suffix.isEmpty, suffix != "default" else { return false }
        if suffix.hasPrefix("physical:") {
            let id = String(suffix.dropFirst("physical:".count))
            return !id.isEmpty && id != "default"
        }
        guard platform == .android || platform == .harmony else { return false }
        guard !suffix.hasPrefix("avd:"),
              !suffix.hasPrefix("emulator:"),
              !AndroidLiveAdapter.isEmulatorSerial(suffix),
              !HarmonyOSLiveAdapter.isLocalEmulatorTarget(suffix),
              suffix.contains(":"),
              let endpoint = try? AndroidLiveAdapter.validateWiFiEndpoint(suffix) else {
            return false
        }
        let host = endpoint.split(separator: ":").first.map { String($0).lowercased() } ?? ""
        return host != "127.0.0.1" && host != "localhost" && host != "::1"
    }
}

/// Operates on isolated simulators/emulators by default and supports explicitly
/// opted-in physical mobile sessions validated by `isPhysicalSession`.
public final class MobileObservationDriver: NativeObservationDriver {
    public static let scrcpyVersion = "5.1"
    private let executor: any RuntimeCommandExecutor
    private let ios: IOSLiveAdapter
    private let mobileShellPool: MobileShellPool
    private func android(_ session: LiveSession) -> AndroidLiveAdapter {
        .init(executor: executor, adbExecutable: session.metadata["adb"])
    }
    private let harmony: HarmonyOSLiveAdapter
    private let harmonyDeployedDirectory: URL
    private static let metadataTTL: Duration = .seconds(10)

    private struct SessionMetadataCache: Sendable {
        let device: String
        let identityTag: String
        var avdVerified: Bool = false
        var avdVerifiedAt: ContinuousClock.Instant? = nil
        var density: Double? = nil
        var densityAt: ContinuousClock.Instant? = nil
    }

    private let streams = Mutex<[String: MobileVideo]>([:])
    // A declined permission or revoked stream must not open another dialog on
    // every preview tick. Starting a new session allows a fresh consent attempt.
    private let sampled = Mutex<Set<String>>([])
    private let metadataCache = Mutex<[String: SessionMetadataCache]>([:])

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        harmonyDeployedDirectory: URL = FaberEnvironment.userHarmonyDeployedDirectory,
        mobileShellPool: MobileShellPool = .shared
    ) {
        self.executor = executor
        self.harmonyDeployedDirectory = harmonyDeployedDirectory
        self.mobileShellPool = mobileShellPool
        ios = .init(executor: executor)
        harmony = .init(executor: executor)
    }

    public func close(_ session: LiveSession) {
        _ = sampled.withLock { $0.remove(session.sessionId) }
        _ = metadataCache.withLock { $0.removeValue(forKey: session.sessionId) }
        let removed = streams.withLock { $0.removeValue(forKey: session.sessionId) }
        withExtendedLifetime(removed) {}
    }

    public func invalidateMetadata(sessionId: String) {
        _ = metadataCache.withLock { $0.removeValue(forKey: sessionId) }
    }

    /// Never echo a failed input command, process output or application text.
    private func run(_ command: RuntimeCommandSpec) throws -> Data {
        let result = try executor.execute(command)
        guard result.exitCode == 0 else {
            throw LiveRuntimeError.ioFailed("Mobile guest command failed (exit \(result.exitCode)).")
        }
        return result.stdout
    }

    private func text(_ command: RuntimeCommandSpec) throws -> String {
        String(decoding: try run(command), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func multiplexedTarget(_ session: LiveSession, device: String) -> MobileShellTarget? {
        guard session.metadata["multiplexShell"] == "1" else { return nil }
        let platform: WarmGuestPlatform
        let executable: String?
        switch session.platform {
        case .android:
            platform = .android
            executable = session.metadata["adb"]
        case .harmony:
            platform = .harmony
            executable = session.metadata["hdc"]
        default:
            return nil
        }
        return try? MobileShellTarget(platform: platform, device: device, executable: executable, host: session.host)
    }

    private func shellTextOrFallback(_ session: LiveSession, device: String, shellCommand: String, fallback: RuntimeCommandSpec) throws -> String {
        if let target = multiplexedTarget(session, device: device) {
            do {
                let res = try mobileShellPool.execute(target: target, command: shellCommand, timeout: 10.0, mutating: false)
                guard res.exitCode == 0 else {
                    throw LiveRuntimeError.ioFailed("Mobile guest command failed (exit \(res.exitCode)).")
                }
                return res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch let err as WarmGuestError {
                mobileShellPool.recordFallback(platform: target.platform, reason: err.message)
            }
        }
        return try text(fallback)
    }

    package static func isPhysicalSession(_ session: LiveSession) -> Bool {
        guard let device = session.device, !device.isEmpty,
              session.metadata["simulator"] == nil else { return false }
        switch session.platform {
        case .ios:
            let hasPhysicalMarker = session.metadata["connectionMode"] == MachineConnectionMode.physicalDevice.rawValue
                || session.metadata["deviceClass"] == "physical"
            let matchesUDID = session.metadata["deviceUDID"] == device
                || session.metadata["udid"] == device
            return hasPhysicalMarker && matchesUDID
        case .android:
            return session.metadata["deviceClass"] == "physical"
                && !AndroidLiveAdapter.isEmulatorSerial(device)
                && session.metadata["serial"] == device
        case .harmony:
            return session.metadata["deviceClass"] == "physical"
                && !HarmonyOSLiveAdapter.isLocalEmulatorTarget(device)
                && session.metadata["target"] == device
        default:
            return false
        }
    }

    package func bound(_ session: LiveSession) throws -> String {
        let unavailable = LiveRuntimeError.invalidInput("A matching isolated simulator or emulator is required.")
        let local = session.host == "local"
        guard let device = session.device else { throw unavailable }
        if Self.isPhysicalSession(session) {
            guard local, !device.isEmpty else { throw unavailable }
            return device
        }
        if session.metadata["deviceClass"] == "physical"
            || session.metadata["connectionMode"] == MachineConnectionMode.physicalDevice.rawValue {
            throw unavailable
        }
        switch session.platform {
        case .ios:
            guard faber_observe_device_bound_v1(local, UUID(uuidString: device) != nil, session.metadata["simulator"] == device, true) else { throw unavailable }
        case .android:
            guard let avd = session.metadata["avdName"],
                  faber_observe_device_bound_v1(local, AndroidLiveAdapter.isEmulatorSerial(device),
                                               session.metadata["serial"] == device, !avd.isEmpty) else { throw unavailable }
            let now = ContinuousClock.now
            let cachedVerified = metadataCache.withLock { map -> Bool in
                guard let entry = map[session.sessionId],
                      entry.device == device, entry.identityTag == avd,
                      let verifiedAt = entry.avdVerifiedAt,
                      verifiedAt.duration(to: now) < Self.metadataTTL else { return false }
                return entry.avdVerified
            }
            if !cachedVerified {
                do {
                    let name = try text(android(session).buildADBCommand(device: device, args: ["emu", "avd", "name"], host: nil))
                    let matched = AndroidLiveAdapter.runningAVDName(name) == avd
                    let booted = matched ? try shellTextOrFallback(
                        session, device: device,
                        shellCommand: "getprop sys.boot_completed",
                        fallback: android(session).buildADBCommand(device: device, args: ["shell", "getprop", "sys.boot_completed"], host: nil)
                    ) == "1" : false
                    guard faber_observe_avd_verified_v1(matched, booted) else {
                        invalidateMetadata(sessionId: session.sessionId)
                        throw unavailable
                    }
                    let stampedAt = ContinuousClock.now
                    metadataCache.withLock { map in
                        var entry = map[session.sessionId]
                        if entry?.device != device || entry?.identityTag != avd {
                            entry = SessionMetadataCache(device: device, identityTag: avd)
                        }
                        entry?.avdVerified = true
                        entry?.avdVerifiedAt = stampedAt
                        map[session.sessionId] = entry
                    }
                } catch {
                    invalidateMetadata(sessionId: session.sessionId)
                    throw error
                }
            }
        case .harmony:
            guard faber_observe_device_bound_v1(local, HarmonyOSLiveAdapter.isLocalEmulatorTarget(device),
                session.metadata["target"] == device, session.metadata["emulatorName"]?.isEmpty == false) else { throw unavailable }
        default: throw unavailable
        }
        return device
    }

    private func hdc(_ session: LiveSession, _ args: [String]) throws -> RuntimeCommandSpec {
        let command = try harmony.buildHDCCommand(target: session.device, args: args, host: nil)
        return .init(executable: session.metadata["hdc"] ?? command.executable, arguments: command.arguments)
    }

    private func scale(_ session: LiveSession, device: String) throws -> Double {
        let meta = PlatformCapabilityMetadata.descriptor(for: session.platform)
        if meta.usesPointCoordinates { return 1 } // XCTest already reports points.
        let identityTag = (session.platform == .android ? session.metadata["avdName"] : session.metadata["emulatorName"]) ?? ""
        let now = ContinuousClock.now
        if let cached = metadataCache.withLock({ map -> Double? in
            guard let entry = map[session.sessionId],
                  entry.device == device, entry.identityTag == identityTag,
                  let stampedAt = entry.densityAt,
                  stampedAt.duration(to: now) < Self.metadataTTL else { return nil }
            return entry.density
        }) {
            return cached
        }
        let density: Double?
        do {
            if session.platform == .android {
                let output = try text(android(session).buildADBCommand(device: device, args: ["shell", "wm", "density"], host: nil))
                density = output.matches(of: /(?:Physical|Override) density:\s*([0-9]+)/).last.flatMap { Double($0.1) }
            } else {
                density = harmonyDensity(session)
            }
        } catch {
            invalidateMetadata(sessionId: session.sessionId)
            throw error
        }
        let factor = faber_observe_density_v1(density ?? 0)
        guard factor > 0 else {
            invalidateMetadata(sessionId: session.sessionId)
            throw LiveRuntimeError.ioFailed("Cannot verify the guest display density.")
        }
        let stampedAt = ContinuousClock.now
        metadataCache.withLock { map in
            var entry = map[session.sessionId]
            if entry?.device != device || entry?.identityTag != identityTag {
                entry = SessionMetadataCache(device: device, identityTag: identityTag)
            }
            entry?.density = factor
            entry?.densityAt = stampedAt
            map[session.sessionId] = entry
        }
        return factor
    }

    private func harmonyDensity(_ session: LiveSession) -> Double? {
        // 1. Live guest sysparam (supported on physical devices and newer images).
        if let spec = try? hdc(session, ["shell", "param", "get", "const.display.density"]),
           let output = try? text(spec),
           let value = Double(output), (60...1600).contains(value) {
            return value
        }
        // 2. DevEco Studio emulator config.ini (`hw.lcd.density=<dpi>`), used by
        //    HarmonyOS 5.0.5 (API 17) where `const.display.density` returns errNum:1002.
        if let emulatorName = session.metadata["emulatorName"],
           !emulatorName.isEmpty,
           !emulatorName.contains("/"),
           !emulatorName.contains("..") {
            let configURL = harmonyDeployedDirectory.appending(path: "\(emulatorName)/config.ini")
            if let contents = try? String(contentsOf: configURL, encoding: .utf8),
               let value = Self.parseHarmonyConfigDensity(contents), (60...1600).contains(value) {
                return value
            }
        }
        // 3. DisplayManagerService dump fallback if DPI is advertised there.
        if let spec = try? hdc(session, ["shell", "hidumper", "-s", "DisplayManagerService", "-a", "-a"]),
           let output = try? text(spec),
           let value = Self.parseHidumperDensity(output), (60...1600).contains(value) {
            return value
        }
        return nil
    }

    static func parseHarmonyConfigDensity(_ content: String) -> Double? {
        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("hw.lcd.density=") else { continue }
            let rawValue = line.dropFirst("hw.lcd.density=".count).trimmingCharacters(in: .whitespacesAndNewlines)
            if let value = Double(rawValue) { return value }
        }
        return nil
    }

    static func parseHidumperDensity(_ output: String) -> Double? {
        if let match = output.firstMatch(of: /(?i)(?:densityDpi|dpi|density)\s*[:=]\s*([0-9]+(?:\.[0-9]+)?)/),
           let value = Double(match.1) {
            return value
        }
        return nil
    }

    private func video(_ session: LiveSession, _ device: String) throws -> MobileVideo {
        if let saved = streams.withLock({ $0[session.sessionId] }) { return saved }
        let stream: MobileVideo
        switch session.platform {
        case .ios:
            stream = try .ios(
                device: device,
                agent: session.metadata["installationAgent"],
                adapter: ios,
                isPhysicalDevice: Self.isPhysicalSession(session)
            )
        case .android:
            let cli = try session.metadata["installationAgent"] ?? text(.init(executable: "which", arguments: ["scrcpy"]))
            let version = try text(.init(executable: cli, arguments: ["--version"]))
            guard let pin = Self.scrcpyPin(version), cli.hasPrefix("/") else {
                throw LiveRuntimeError.ioFailed("Install scrcpy \(Self.scrcpyVersion) and its matching server.")
            }
            stream = try .scrcpy(serial: device, adbPath: android(session).adbExecutable, binary: cli,
                                 version: pin, executor: executor)
        case .harmony:
            let environment = ProcessInfo.processInfo.environment
            let file = environment["FABER_HARMONY_AV_AGENT"] ??
                MobileTargetInstallation.defaultRoot.appending(path: "harmony/faber-oh-capture").path
            guard file.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: file) else {
                throw LiveRuntimeError.ioFailed("The consented capture bridge is not installed.")
            }
            let remote = "/data/local/tmp/faber-oh-\(UUID().uuidString)"
            let cleanup = try hdc(session, ["shell", "rm", "-f", remote])
            do {
                _ = try run(hdc(session, ["file", "send", file, remote]))
                _ = try run(hdc(session, ["shell", "chmod", "700", remote]))
                stream = try .harmony(hdc(session, ["shell", remote]), cleanup: { [executor] in
                    _ = try? executor.execute(cleanup)
                })
            } catch {
                _ = try? executor.execute(cleanup)
                throw error
            }
        default: throw LiveRuntimeError.invalidInput("Not a mobile session.")
        }
        return streams.withLock {
            if let existing = $0[session.sessionId] { return existing }
            $0[session.sessionId] = stream
            return stream
        }
    }

    static func scrcpyPin(_ output: String) -> String? {
        let fields = output.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2, fields[0] == "scrcpy", [scrcpyVersion, "5.0.1"].contains(String(fields[1])) else { return nil }
        return String(fields[1])
    }

    public func inspectionFrame(_ session: LiveSession) throws -> NativeFrame {
        // H.264 can change decoded pixels on an idle gradient. Keep scrcpy
        // for preview and bracket the two AX reads with lossless guest PNGs.
        if session.platform == .android {
            let device = try bound(session)
            let factor = try scale(session, device: device)
            let png = try run(android(session).buildScreencapCommand(device: device, host: nil))
            guard png.starts(with: [137,80,78,71,13,10,26,10]) else {
                throw LiveRuntimeError.ioFailed("Android did not return a PNG screenshot.")
            }
            _ = try MobileImageStream.decoded(png)
            return NativeFrame(png: png, scale: factor, captureKind: .settledStill)
        }
        return try frame(session)
    }

    public func frame(_ session: LiveSession) throws -> NativeFrame {
        let device = try bound(session)
        let factor = try scale(session, device: device)
        if faber_observe_video_live_v1(session.platform == .harmony, session.metadata["canary"] == "sampled",
            ProcessInfo.processInfo.environment["FABER_HARMONY_AV_CAPTURE"] == "1",
            sampled.withLock({ $0.contains(session.sessionId) })) {
            do {
                let existing = streams.withLock { $0[session.sessionId] != nil }
                let feed: MobileVideo
                let image: (png: Data, width: Int, height: Int)
                do {
                    let current = try video(session, device)
                    image = try current.next()
                    feed = current
                } catch where faber_observe_video_recovery_v1(session.platform == .android, existing, session.platform == .harmony) == 1 {
                    // A display transition may terminate the hardware encoder.
                    // Re-open just the read-only video path once, after checking
                    // AVD identity again. This block never dispatches input.
                    close(session)
                    let replacement = try video(session, bound(session))
                    image = try replacement.next()
                    feed = replacement
                }
                var imageScale = factor
                if let base = feed.sessionBase {
                    let size = try ios.wdaViewport(base)
                    imageScale = faber_observe_viewport_v1(size.width, size.height, image.width, image.height)
                    guard imageScale > 0 else {
                        throw LiveRuntimeError.ioFailed("WDA image and viewport orientations disagree.")
                    }
                }
                return NativeFrame(png: image.png, scale: imageScale, captureKind: .continuousVideo)
            } catch {
                close(session)
                guard faber_observe_video_recovery_v1(session.platform == .android, false, session.platform == .harmony) == 2 else { throw error }
                _ = sampled.withLock { $0.insert(session.sessionId) }
            }
        }
        let file = "/data/local/tmp/faber-\(UUID().uuidString).png"
        let local = FileManager.default.temporaryDirectory.appending(path: "faber-\(UUID().uuidString).png")
        defer {
            _ = try? run(hdc(session, ["shell", "rm", "-f", file]))
            try? FileManager.default.removeItem(at: local)
        }
        _ = try run(hdc(session, ["shell", "uitest", "screenCap", "-p", file]))
        _ = try run(hdc(session, ["file", "recv", file, local.path]))
        let png = try Data(contentsOf: local)
        guard png.starts(with: [137,80,78,71,13,10,26,10]) else {
            throw LiveRuntimeError.ioFailed("uitest returned an invalid screen capture.")
        }
        _ = try MobileImageStream.decoded(png)
        return NativeFrame(png: png, scale: factor, captureKind: .sampledPreview)
    }

    private func harmonyTree(_ session: LiveSession) throws -> LiveAXNode {
        let file = "/data/local/tmp/faber-\(UUID().uuidString).json"
        defer { _ = try? run(hdc(session, ["shell", "rm", "-f", file])) }
        let data = try run(hdc(session, ["shell", "uitest dumpLayout -p \(file) >/dev/null && cat \(file)"]))
        return try HarmonyOSLiveAdapter.parseUITestLayoutJSON(data, maxDepth: 64)
    }

    public func tree(_ session: LiveSession) throws -> [RawAccessibilityNode] {
        let device = try bound(session)
        let factor = try scale(session, device: device)
        let root: LiveAXNode
        var feature: RawAccessibilityNode?
        switch session.platform {
        case .ios:
            if let base = streams.withLock({ $0[session.sessionId]?.sessionBase }) {
                let source = try ios.performWDARequest(method: "GET", url: base.appending(path: "source"), query: "format=json")
                root = try IOSLiveAdapter.parseWDASourceJSON(source, maxDepth: 64)
                break
            }
            root = try IOSLiveAdapter.parseIDBAXJSON(run(ios.buildIDBAXTreeCommand(device: device, host: nil)), maxDepth: 64)
        case .android:
            // Android can reap the one-shot UiAutomator process during a route
            // change. Only the read-only dump may be retried, after rebinding.
            let first = try executor.execute(android(session).buildAXTreeCommand(device: device, host: nil))
            let tree: Data
            switch first.exitCode {
            case 0: tree = first.stdout
            case 137:
                // Force a fresh AVD identity + boot verification after a killed UiAutomator process.
                invalidateMetadata(sessionId: session.sessionId)
                tree = try run(android(session).buildAXTreeCommand(device: bound(session), host: nil))
            default:
                throw LiveRuntimeError.ioFailed("Android UI hierarchy unavailable (exit \(first.exitCode)).")
            }
            root = try AndroidLiveAdapter.parseUIAutomatorXML(tree, maxDepth: 64)
            if session.posture == .unfolded || session.posture == .halfOpen {
                let xml = String(decoding: tree.prefix(1024), as: UTF8.self)
                if let rotation = xml.firstMatch(of: /<hierarchy[^>]*rotation="([0-3])"/).flatMap({ Int($0.1) }),
                   let info = try? shellTextOrFallback(
                        session, device: device,
                        shellCommand: "settings get global display_features",
                        fallback: android(session).buildADBCommand(device: device, args: ["shell", "settings", "get", "global", "display_features"], host: nil)),
                   let size = try? shellTextOrFallback(
                        session, device: device,
                        shellCommand: "wm size",
                        fallback: android(session).buildADBCommand(device: device, args: ["shell", "wm", "size"], host: nil)) {
                    feature = Self.foldingFeature(info, size: size, rotation: rotation, scale: factor)
                }
            }
        case .harmony:
            root = try harmonyTree(session)
        default: throw LiveRuntimeError.invalidInput("Not a mobile session.")
        }
        func convert(_ node: LiveAXNode) -> RawAccessibilityNode {
            let b = node.bounds
            let role = node.controlType
            let tappable = ["button", "field", "switch", "link", "cell", "textinput", "edittext", "slider",
                            "checkbox", "toggle", "tab", "menuitem", "picker", "scrollview", "listitem"]
                .contains { role.lowercased().hasSuffix($0) }
            return RawAccessibilityNode(role: role, name: node.name, nativeId: node.automationId.isEmpty ? nil : node.automationId,
                x: Double(b.x) / factor, y: Double(b.y) / factor, width: Double(b.width) / factor,
                height: Double(b.height) / factor, interactive: node.isInteractive ?? tappable,
                enabled: node.isEnabled, children: node.children.map(convert), visible: node.isOffscreen != true && b.isVisible)
        }
        let meta = PlatformCapabilityMetadata.descriptor(for: session.platform)
        let roots = meta.syntheticRootAutomationId.map { root.automationId == $0 } == true ? root.children : [root]
        let nodes = roots.map(convert)
        guard faber_observe_tree_available_v1(!nodes.isEmpty, nodes.contains { $0.visible == true }, nodes.contains { !$0.children.isEmpty }) else {
            throw LiveRuntimeError.ioFailed("The mobile accessibility tree is empty.")
        }
        return nodes + (feature.map { [$0] } ?? [])
    }

    /// AVD publishes the fold/hinge in natural display coordinates. UIAutomator
    /// returns already-rotated rectangles. Never synthesize a center hinge.
    static func foldingFeature(_ value: String, size: String, rotation: Int, scale: Double) -> RawAccessibilityNode? {
        guard let feature = value.wholeMatch(of: /(hinge|fold)-\[([0-9]+),([0-9]+),([0-9]+),([0-9]+)\]/),
              let viewport = size.matches(of: /(?:Physical|Override) size:\s*([0-9]+)x([0-9]+)/).last,
              let width = Double(viewport.1), let height = Double(viewport.2),
              let left = Double(feature.2), let top = Double(feature.3), let right = Double(feature.4), let bottom = Double(feature.5) else { return nil }
        let fold = faber_observe_fold_v1(left, top, right, bottom, width, height, rotation, scale)
        guard fold.valid else { return nil }
        return RawAccessibilityNode(role: "FoldingFeature", name: String(feature.1), x: fold.x, y: fold.y,
            width: fold.w, height: fold.h, interactive: false, enabled: false, visible: true)
    }

    public func logs(_ session: LiveSession) throws -> [WebConsoleLine] {
        let device = try bound(session)
        guard let app = session.metadata["bundleId"] else { return [] }
        let bundle = try RuntimeInputSanitizer.validateBundleIdentifier(app)
        let command: RuntimeCommandSpec
        if session.platform == .ios {
            if Self.isPhysicalSession(session) {
                throw LiveRuntimeError.unavailable(
                    "Device log capture is not available for physical iOS devices without a physical log provider."
                )
            }
            // Framework messages often use a subsystem unrelated to the app's
            // bundle ID. Match a live UIKit job exactly, including the '['
            // delimiter, so e.g. an app extension cannot supply the PID.
            let jobs = try? text(.init(executable: "xcrun",
                arguments: ["simctl", "spawn", device, "launchctl", "list"]))
            let pids = (jobs ?? "").split(whereSeparator: \.isNewline).compactMap { row -> Int32? in
                let fields = row.split(whereSeparator: \.isWhitespace)
                guard fields.count == 3, fields[2].hasPrefix("UIKitApplication:\(bundle)["),
                      let pid = Int32(fields[0]), pid > 1 else { return nil }
                return pid
            }
            let predicate = pids.count == 1 ? "processIdentifier == \(pids[0])"
                : "subsystem == '\(bundle)' OR subsystem BEGINSWITH '\(bundle).'"
            command = .init(executable: "xcrun", arguments: ["simctl", "spawn", device, "log", "show",
                "--style", "compact", "--last", "30s", "--predicate", predicate])
        } else {
            let pidCommand = try session.platform == .android
                ? android(session).buildADBCommand(device: device, args: ["shell", "pidof", bundle], host: nil)
                : hdc(session, ["shell", "pidof", bundle])
            let result = try executor.execute(pidCommand)
            if result.exitCode == 1 && result.stdout.isEmpty { return [] }
            guard result.exitCode == 0, let pid = Int32(result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1
            else { throw LiveRuntimeError.ioFailed("Cannot resolve a unique app process for log capture.") }
            command = try session.platform == .android
                ? android(session).buildADBCommand(device: device, args: ["logcat", "-d", "-v", "epoch", "--pid=\(pid)", "-t", "2000"], host: nil)
                : hdc(session, ["shell", "hilog", "-P", "\(pid)", "-x", "-z", "2000"])
        }
        let redactor = SecretRedactor()
        // Native tools print headings afresh for every rolling query. Feeding
        // those into the ring breaks suffix/prefix overlap on the next poll.
        let meta = PlatformCapabilityMetadata.descriptor(for: session.platform)
        let lines = try text(command).split(whereSeparator: \.isNewline).filter { !meta.isLogHeaderLine($0) }
        return lines.suffix(2000).map {
            WebConsoleLine(level: "info", message: redactor.logField(String($0)))
        }
    }

    public func send(_ action: LiveInputAction, session: LiveSession) throws {
        let device = try bound(session)
        if case .wait(let ms) = action {
            guard (0...30_000).contains(ms) else { throw LiveRuntimeError.invalidInput("Invalid wait duration.") }
            Thread.sleep(forTimeInterval: Double(ms) / 1000)
            return
        }
        if session.platform == .ios {
            if let feed = streams.withLock({ $0[session.sessionId] }), let endpoint = feed.wda, let base = feed.sessionBase {
                _ = try ios.executeWDAInput(action: action, baseURL: endpoint, sessionBase: base)
                return
            }
            _ = try run(ios.buildIDBInputCommand(device: device, action: action, host: nil))
            return
        }
        let scale = try scale(session, device: device)
        func px(_ x: Double) throws -> Double {
            let result = faber_observe_coord_v1(x, scale)
            guard result >= 0 else { throw LiveRuntimeError.invalidInput("Invalid mobile input coordinate.") }
            return result
        }
        let meta = PlatformCapabilityMetadata.descriptor(for: session.platform)
        let mapped: LiveInputAction
        switch action {
        case .tap(let x?, let y?, _): mapped = try .tap(x: px(x), y: px(y), target: nil)
        case .swipe(let x, let y, let endX, let endY, let ms):
            mapped = try .swipe(x1: px(x), y1: px(y), x2: px(endX), y2: px(endY), durationMs: ms)
        case .key(let key) where key.lowercased() == "back":
            mapped = meta.resolvedBackKey(for: action)
        default: mapped = action
        }
        if case .posture = mapped {
            invalidateMetadata(sessionId: session.sessionId)
            if session.platform == .android { _ = try android(session).input(action: mapped, session: session) }
            else { _ = try harmony.input(action: mapped, session: session) }
        } else if session.platform == .android {
            let spec = try android(session).buildInputCommand(device: device, action: mapped, host: nil)
            if let shellIdx = spec.arguments.firstIndex(of: "shell"),
               let target = multiplexedTarget(session, device: device) {
                let shellCmd = spec.arguments.dropFirst(shellIdx + 1).joined(separator: " ")
                do {
                    let res = try mobileShellPool.execute(target: target, command: shellCmd, timeout: 10.0, mutating: true)
                    guard res.exitCode == 0 else {
                        throw LiveRuntimeError.ioFailed("Mobile guest command failed (exit \(res.exitCode)).")
                    }
                    return
                } catch let err as WarmGuestError {
                    if err.code != .helperUnavailable { throw err }
                    mobileShellPool.recordFallback(platform: .android, reason: err.message)
                }
            }
            _ = try run(spec)
        } else if case .type(let text, _) = mapped {
            func focused(_ node: LiveAXNode) -> LiveAXBounds? {
                if node.hasKeyboardFocus && node.isEnabled && node.bounds.isVisible { return node.bounds }
                return node.children.lazy.compactMap(focused).first
            }
            guard let point = try focused(harmonyTree(session))?.centerPoint else {
                throw LiveRuntimeError.invalidInput("No focused HarmonyOS text control.")
            }
            let value = try RuntimeInputSanitizer.validateTextInput(text)
            _ = try run(hdc(session, ["shell", "uitest", "uiInput", "inputText", String(Int(point.x)),
                                          String(Int(point.y)), SSHCommandBuilder.shellQuote(value)]))
        } else {
            let spec = try harmony.buildInputCommand(target: device, action: mapped, host: nil)
            _ = try run(.init(executable: session.metadata["hdc"] ?? spec.executable, arguments: spec.arguments))
        }
    }
}
