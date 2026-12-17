#if !FABER_APP_STORE
import CryptoKit
import Darwin
import FaberProtocol
import FaberRuntime
import Foundation

/// A bundle is copied as a unit (for example Chromium.app). The actual
/// executable inside the bundle, rather than its pathname, identifies it.
struct RuntimeComponent {
    let root: URL
    let binary: String

    init(_ root: URL, binary: String = "") {
        self.root = root
        self.binary = binary
    }

    var url: URL { binary.isEmpty ? root : root.appendingPathComponent(binary) }

    func sha256() throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.ENOENT) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0
        else { throw POSIXError(.EINVAL) }
        var digest = SHA256()
        while let bytes = try file.read(upToCount: 1 << 20), !bytes.isEmpty { digest.update(data: bytes) }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct RuntimeInputs {
    let platform: FaberPlatform
    let sdkBuild: String
    let hostBuild: String
    let files: [String: RuntimeComponent]
    var mobile: MobileTargetInstallation? = nil

    struct Identity: Codable, Equatable {
        let platform: FaberPlatform
        let sdkBuild, hostBuild: String
        let binaries: [String: String]
        let sha256: [String: String]

        var fingerprint: String {
            get throws {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                return ArtifactStore.sha256(try encoder.encode(self))
            }
        }
    }

    func identity() throws -> Identity {
        guard !sdkBuild.isEmpty, !hostBuild.isEmpty, Set(["toolchain", "agent", "image"]).isSubset(of: files.keys),
              files.keys.allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9-]+/) != nil }) else {
            throw DoctorFailure.unavailable("No complete toolchain, agent and image for \(platform.rawValue).")
        }
        return try Identity(platform: platform, sdkBuild: sdkBuild, hostBuild: hostBuild,
                            binaries: files.mapValues(\.binary), sha256: files.mapValues { try $0.sha256() })
    }
}

/// Stage a private APFS clone, verify the cloned bytes, then publish the
/// complete directory. Never replace a good pair with a failed candidate.
struct VerifiedRuntimePair {
    let root: URL
    private var current: URL { root.appendingPathComponent("verified-current") }
    private var previous: URL { root.appendingPathComponent("verified-prev") }
    private var fm: FileManager { .default }

    func withLock<T>(_ body: () throws -> T) throws -> T {
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(root.appendingPathComponent(".doctor.lock").path,
                      O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(.EIO) }
        }
        return try body()
    }

    private func read(_ directory: URL) throws -> RuntimeInputs.Identity {
        let manifest = directory.appendingPathComponent("pair.json")
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try manifest.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
        else { throw POSIXError(.ELOOP) }
        let identity = try JSONDecoder().decode(RuntimeInputs.Identity.self, from: Data(contentsOf: manifest))
        guard identity.platform.rawValue == root.lastPathComponent,
              identity.binaries.keys == identity.sha256.keys,
              Set(["toolchain", "agent", "image"]).isSubset(of: identity.sha256.keys),
              identity.binaries.allSatisfy({ name, path in
                  name.wholeMatch(of: /[A-Za-z0-9-]+/) != nil && !path.hasPrefix("/") &&
                      !path.split(separator: "/").contains("..")
              }) else { throw POSIXError(.EINVAL) }
        return identity
    }

    private func intact(_ identity: RuntimeInputs.Identity) -> Bool {
        identity.binaries.allSatisfy { name, relative in
            let copy = RuntimeComponent(current.appendingPathComponent(name), binary: relative)
            return (try? copy.sha256()) == identity.sha256[name]
        }
    }

    func matches(_ identity: RuntimeInputs.Identity) throws -> Bool {
        (try? read(current)) == identity && intact(identity)
    }

    func retainPrevious(unless candidate: RuntimeInputs.Identity?) throws {
        guard fm.fileExists(atPath: current.path) else { return }
        guard let saved = try? read(current), intact(saved) else {
            // Never let a damaged current copy displace a healthy fallback.
            try fm.moveItem(at: current, to: root.appendingPathComponent("damaged-\(UUID().uuidString)"))
            return
        }
        guard saved != candidate else { return }
        if fm.fileExists(atPath: previous.path) {
            // Only rotate directories that this store owns.
            _ = try read(previous)
            guard renamex_np(current.path, previous.path, UInt32(RENAME_SWAP)) == 0 else { throw POSIXError(.EIO) }
            try fm.removeItem(at: current)
        } else {
            try fm.moveItem(at: current, to: previous)
        }
    }

    func publish(_ inputs: RuntimeInputs, identity: RuntimeInputs.Identity) throws {
        if try matches(identity) {
            guard try inputs.identity() == identity else { throw POSIXError(.ESTALE) }
            return
        }
        let stage = root.appendingPathComponent(".doctor-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        for (name, component) in inputs.files {
            let copy = stage.appendingPathComponent(name)
            // Never accidentally expand a sparse VM into a multi-GB full copy.
            if clonefile(component.root.path, copy.path, 0) != 0 {
                // CoreSimulator can mount its signed runtime on a separate
                // volume. Only its small manifest may cross that boundary.
                var info = stat()
                guard errno == EXDEV, inputs.platform == .ios, name == "image",
                      component.root.lastPathComponent == "Info.plist", component.binary.isEmpty,
                      lstat(component.root.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_size <= 1_048_576 else {
                    throw DoctorFailure.unavailable("Unable to retain a verified APFS clone. Check disk space and volume.")
                }
                try fm.copyItem(at: component.root, to: copy)
            }
            guard try RuntimeComponent(copy, binary: component.binary).sha256() == identity.sha256[name]
            else { throw DoctorFailure.unavailable("Unable to retain a verified APFS clone. Check disk space and volume.") }
        }
        try JSONEncoder().encode(identity).write(to: stage.appendingPathComponent("pair.json"))
        try fm.moveItem(at: stage, to: current)
    }
}
#endif
