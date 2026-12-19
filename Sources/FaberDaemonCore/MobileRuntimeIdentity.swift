#if !FABER_APP_STORE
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
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let seconds, nanos: Int

        init(_ url: URL) throws {
            path = url.path
            var s = stat()
            guard lstat(path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.ESTALE) }
            device = s.st_dev
            inode = s.st_ino
            size = s.st_size
            seconds = s.st_ctimespec.tv_sec
            nanos = s.st_ctimespec.tv_nsec
        }
    }

    private struct Entry: Equatable {
        let fingerprint: String
        let stamps: [Stamp]
    }
    private let verified = Mutex<[FaberPlatform: Entry]>([:])

    func matches(paths: DaemonPaths, platform: FaberPlatform, fingerprint: String?) -> Bool {
        let code = ProjectTargetPolicy.platformID(platform)
        guard faber_mobile_stamp_v1(code, false, false, false) != 0 else { return true }
        let directory = paths.mobileVMRoot.appending(path: platform.rawValue)
        let record = directory.appending(path: "installation.json")
        let current = directory.appending(path: "verified-current")
        var info = stat()
        if lstat(record.path, &info) != 0 {
            // Preserve explicitly configured legacy runners. Never downgrade a
            // damaged or removed managed installation to a legacy runner.
            let absent = errno == ENOENT
            let prior = verified.withLock { $0[platform] != nil }
            let legacy = lstat(current.path, &info) != 0
                ? errno == ENOENT
                : FileManager.default.fileExists(atPath: current.appending(path: "faber-canary").path)
            return faber_mobile_match_v1(false, absent, prior, legacy, false, false)
        }
        guard let fingerprint else { return false }
        do {
            let inputs = try LocalRuntimeCanary(paths: paths).inputs(for: platform)
            guard faber_mobile_stamp_v1(code, true, inputs.mobile != nil, false) == 3 else { return false }
            let files = [record, current.appending(path: "pair.json")] + inputs.files.sorted { $0.key < $1.key }.flatMap { name, file in
                return [file.url, RuntimeComponent(current.appending(path: name), binary: file.binary).url]
            }
            let before = try files.map(Stamp.init)
            let entry = Entry(fingerprint: fingerprint, stamps: before)
            if faber_mobile_stamp_v1(code, true, true, verified.withLock({ $0[platform] == entry })) == 2 { return true }
            let identity = try inputs.identity()
            let matching = try identity.fingerprint == fingerprint && VerifiedRuntimePair(root: directory).matches(identity)
            guard faber_mobile_match_v1(true, false, false, false, matching,
                                        try files.map(Stamp.init) == before) else { return false }
            verified.withLock { $0[platform] = entry }
            return true
        } catch { return false }
    }
}
#endif
