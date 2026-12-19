import FaberRust
import Darwin
import Foundation

/// The provisioner and the isolated runtime doctor share the same selected
/// toolchain, image and device names. This record alone is never a health proof.
public struct MobileTargetInstallation: Codable, Equatable, Sendable {
    public let platform: LivePlatform
    public let name, sdkVersion, runtimeID, phone: String
    public let foldable, sdkRoot, emulator, hdc: String?
    public let imageEvidence, toolchain, agent: String

    public init(platform: LivePlatform, name: String, sdkVersion: String, runtimeID: String, phone: String,
                foldable: String? = nil, sdkRoot: String? = nil, emulator: String? = nil, hdc: String? = nil,
                imageEvidence: String, toolchain: String, agent: String) {
        self.platform = platform
        self.name = name
        self.sdkVersion = sdkVersion
        self.runtimeID = runtimeID
        self.phone = phone
        self.foldable = foldable
        self.sdkRoot = sdkRoot
        self.emulator = emulator
        self.hdc = hdc
        self.imageEvidence = imageEvidence
        self.toolchain = toolchain
        self.agent = agent
    }

    public static var defaultRoot: URL {
        let env = ProcessInfo.processInfo.environment
        if env["FABER_VM_ROOT"]?.isEmpty != false, let home = env["FABER_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home).appending(path: "vms")
        }
        return LocalVMManager.defaultVMRootDirectory
    }

    public static func load(root: URL = defaultRoot, platform: LivePlatform) throws -> Self {
        let file = root.appending(path: "\(platform.rawValue)/installation.json")
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.ENOENT) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o022 == 0, let bytes = try handle.read(upToCount: 65_537), bytes.count <= 65_536
        else { throw POSIXError(.EACCES) }
        let value = try JSONDecoder().decode(Self.self, from: bytes)
        let paths: [String?] = [value.imageEvidence, value.toolchain, value.agent, value.sdkRoot, value.emulator, value.hdc]
        let pathsOK = paths.compactMap { $0 }.allSatisfy(ProvisionText.path.accepts)
        guard faber_provision_installation_v1(value.platform == platform, faber_provision_target_v1(platform.rawValue) >= 5,
                                              !value.runtimeID.isEmpty, !value.sdkVersion.isEmpty, pathsOK) else {
            throw POSIXError(.EINVAL)
        }
        for id in [value.name, value.phone, value.foldable].compactMap({ $0 }) {
            _ = try RuntimeInputSanitizer.validateDeviceIdentifier(id)
        }
        return value
    }
}
