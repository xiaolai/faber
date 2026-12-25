import Darwin
import FaberProtocol
import FaberRust
import FaberRuntime
import Foundation
import Synchronization

/// Reuse a digest only while both the selected inputs and retained copies
/// still have the same filesystem identity. A preview may run at 30 Hz, so
/// rehashing a multi-GB system.img on every frame is not an option.
final class MobileRuntimeIdentity: Sendable {
    private struct Stamp: Equatable {
        let path: String
        let isDirectory: Bool
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds, nanos: Int

        init(_ url: URL, expectDirectory: Bool = false) throws {
            path = url.path
            var s = stat()
            let expectedMode: mode_t = expectDirectory ? S_IFDIR : S_IFREG
            guard lstat(path, &s) == 0, s.st_mode & S_IFMT == expectedMode else { throw POSIXError(.ESTALE) }
            isDirectory = expectDirectory
            device = s.st_dev
            inode = s.st_ino
            size = s.st_size
            seconds = s.st_ctimespec.tv_sec
            nanos = s.st_ctimespec.tv_nsec
        }

        func matchesCurrentFilesystem() -> Bool {
            var s = stat()
            let expectedMode: mode_t = isDirectory ? S_IFDIR : S_IFREG
            guard lstat(path, &s) == 0, s.st_mode & S_IFMT == expectedMode else { return false }
            return s.st_dev == device
                && s.st_ino == inode
                && s.st_size == size
                && s.st_ctimespec.tv_sec == seconds
                && s.st_ctimespec.tv_nsec == nanos
        }
    }

    private struct Entry: Equatable {
        let fingerprint: String
        let sdkBuild: String
        let currentDirStamp: Stamp
        let stamps: [Stamp]
        let optionalDirStamps: [Stamp]

        func matchesFilesystem(fingerprint: String, currentURL: URL) -> Bool {
            guard self.fingerprint == fingerprint,
                  currentDirStamp.path == currentURL.path,
                  currentDirStamp.matchesCurrentFilesystem() else {
                return false
            }
            return stamps.allSatisfy { $0.matchesCurrentFilesystem() }
                && optionalDirStamps.allSatisfy { $0.matchesCurrentFilesystem() }
        }
    }
    private let verified = Mutex<[FaberPlatform: Entry]>([:])
    private let sawVerifiedRuntime = Mutex<Set<FaberPlatform>>([])
    private let homeDirectory: URL
    private let hasCustomInputsProvider: Bool
    private let inputsProvider: @Sendable (DaemonPaths, FaberPlatform) throws -> RuntimeInputs

    convenience init(
        homeDirectory: URL = FaberEnvironment.systemHomeDirectory,
        inputsProvider: (@Sendable (DaemonPaths, FaberPlatform) throws -> RuntimeInputs)? = nil
    ) {
        self.init(
            homeDirectory: homeDirectory,
            useWarmCacheFastPath: inputsProvider == nil,
            inputsProvider: inputsProvider
        )
    }

    init(
        homeDirectory: URL,
        useWarmCacheFastPath: Bool,
        inputsProvider: (@Sendable (DaemonPaths, FaberPlatform) throws -> RuntimeInputs)? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.hasCustomInputsProvider = !useWarmCacheFastPath
        self.inputsProvider = inputsProvider ?? { paths, platform in
            try LocalRuntimeCanary(paths: paths).inputs(for: platform)
        }
    }

    private func autoDetectedRootDirs(for platform: FaberPlatform) -> [Stamp] {
        let candidates: [URL]
        switch platform {
        case .android:
            candidates = [homeDirectory.appending(path: ".android/avd")]
        case .harmony:
            candidates = [homeDirectory.appending(path: ".Huawei/Emulator/deployed")]
        default:
            candidates = []
        }
        return candidates.compactMap { try? Stamp($0, expectDirectory: true) }
    }

    private func autoDetectedMetadataURLs(for mobile: MobileTargetInstallation?, excluding existing: [URL]) -> [URL] {
        guard let mobile else { return [] }
        let excluded = Set(existing.map(\.path))
        var candidates: [URL] = []
        let imageURL = URL(fileURLWithPath: mobile.imageEvidence)
        if mobile.platform == .android {
            candidates.append(imageURL.deletingLastPathComponent().appending(path: "source.properties"))
            let avdRoot = homeDirectory.appending(path: ".android/avd")
            candidates.append(avdRoot.appending(path: "\(mobile.phone).avd/config.ini"))
            if let foldable = mobile.foldable {
                candidates.append(avdRoot.appending(path: "\(foldable).avd/config.ini"))
            }
        } else if mobile.platform == .harmony {
            if let emu = mobile.emulator {
                candidates.append(URL(fileURLWithPath: emu).deletingLastPathComponent().appending(path: "sdk-pkg.json"))
            }
            let deployedRoot = homeDirectory.appending(path: ".Huawei/Emulator/deployed")
            candidates.append(deployedRoot.appending(path: "\(mobile.phone)/config.ini"))
            if let foldable = mobile.foldable {
                candidates.append(deployedRoot.appending(path: "\(foldable)/config.ini"))
            }
        }
        return candidates.filter { url in
            guard !excluded.contains(url.path) else { return false }
            var s = stat()
            return lstat(url.path, &s) == 0 && (s.st_mode & S_IFMT) == S_IFREG
        }
    }

    func matches(paths: DaemonPaths, platform: FaberPlatform, fingerprint: String?) -> Bool {
        let code = ProjectTargetPolicy.platformID(platform)
        guard faber_mobile_stamp_v1(code, false, false, false) != 0 else { return true }
        let directory = paths.mobileVMRoot.appending(path: platform.rawValue)
        let record = directory.appending(path: "installation.json")
        let current = directory.appending(path: "verified-current")
        var info = stat()
        if lstat(record.path, &info) != 0 {
            // Preserve explicitly configured legacy runners. Allow auto-detected
            // mobile runtimes that doctor verified without installation.json by
            // validating the same fingerprint + VerifiedRuntimePair stamps.
            let absent = errno == ENOENT
            let prior = verified.withLock { $0[platform] != nil } || sawVerifiedRuntime.withLock { $0.contains(platform) }
            var currentInfo = stat()
            let hasCurrentEntry = lstat(current.path, &currentInfo) == 0
            let currentAbsent = !hasCurrentEntry && errno == ENOENT
            if !hasCurrentEntry && !currentAbsent { return false }
            if hasCurrentEntry && (currentInfo.st_mode & S_IFMT) != S_IFDIR {
                verified.withLock { _ = $0.removeValue(forKey: platform) }
                return false
            }
            let hasCurrent = hasCurrentEntry
            let legacy = currentAbsent || FileManager.default.fileExists(atPath: current.appending(path: "faber-canary").path)
            if absent && hasCurrent && !legacy {
                guard let fingerprint else { return false }
                // Warm-cache fast path: avoid spawning emulator discovery subprocesses
                // on every frame when directory and file stamps still match.
                if !hasCustomInputsProvider,
                   let cached = verified.withLock({ $0[platform] }),
                   cached.matchesFilesystem(fingerprint: fingerprint, currentURL: current) {
                    return true
                }
                do {
                    let currentStamp = try Stamp(current, expectDirectory: true)
                    let optionalDirs = autoDetectedRootDirs(for: platform)
                    let inputs = try inputsProvider(paths, platform)
                    guard faber_mobile_stamp_v1(code, true, inputs.mobile != nil, false) == 3 else { return false }
                    let baseFiles = [current.appending(path: "pair.json")] + inputs.files.sorted { $0.key < $1.key }.flatMap { name, file in
                        [file.url, RuntimeComponent(current.appending(path: name), binary: file.binary).url]
                    }
                    let files = baseFiles + autoDetectedMetadataURLs(for: inputs.mobile, excluding: baseFiles)
                    let before = try files.map { try Stamp($0) }
                    let entry = Entry(
                        fingerprint: fingerprint,
                        sdkBuild: inputs.sdkBuild,
                        currentDirStamp: currentStamp,
                        stamps: before,
                        optionalDirStamps: optionalDirs
                    )
                    if faber_mobile_stamp_v1(code, true, true, verified.withLock({ $0[platform] == entry })) == 2 { return true }
                    let identity = try inputs.identity()
                    let matching = try identity.fingerprint == fingerprint && VerifiedRuntimePair(root: directory).matches(identity)
                    guard faber_mobile_match_v1(true, false, false, false, matching,
                                                try currentStamp.matchesCurrentFilesystem() && files.map({ try Stamp($0) }) == before) else { return false }
                    verified.withLock { $0[platform] = entry }
                    _ = sawVerifiedRuntime.withLock { $0.insert(platform) }
                    return true
                } catch { return false }
            }
            return faber_mobile_match_v1(false, absent, prior, legacy, false, false)
        }
        guard let fingerprint else { return false }
        _ = sawVerifiedRuntime.withLock { $0.insert(platform) }
        var currentInfo = stat()
        guard lstat(current.path, &currentInfo) == 0, (currentInfo.st_mode & S_IFMT) == S_IFDIR else {
            return false
        }
        do {
            let currentStamp = try Stamp(current, expectDirectory: true)
            let inputs = try inputsProvider(paths, platform)
            guard faber_mobile_stamp_v1(code, true, inputs.mobile != nil, false) == 3 else { return false }
            let files = [record, current.appending(path: "pair.json")] + inputs.files.sorted { $0.key < $1.key }.flatMap { name, file in
                return [file.url, RuntimeComponent(current.appending(path: name), binary: file.binary).url]
            }
            let before = try files.map { try Stamp($0) }
            let entry = Entry(
                fingerprint: fingerprint,
                sdkBuild: inputs.sdkBuild,
                currentDirStamp: currentStamp,
                stamps: before,
                optionalDirStamps: []
            )
            if faber_mobile_stamp_v1(code, true, true, verified.withLock({ $0[platform] == entry })) == 2 { return true }
            let identity = try inputs.identity()
            let matching = try identity.fingerprint == fingerprint && VerifiedRuntimePair(root: directory).matches(identity)
            guard faber_mobile_match_v1(true, false, false, false, matching,
                                        try currentStamp.matchesCurrentFilesystem() && files.map({ try Stamp($0) }) == before) else { return false }
            verified.withLock { $0[platform] = entry }
            _ = sawVerifiedRuntime.withLock { $0.insert(platform) }
            return true
        } catch { return false }
    }
}
