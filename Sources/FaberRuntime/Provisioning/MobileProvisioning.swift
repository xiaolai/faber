import FaberRust
import Darwin
import FaberProtocol
import FaberSpecRegistry
import Foundation

/// The runtime does not link back to faberd. The CLI supplies the same
/// disposable canary/verified-pair implementation used by 'faber doctor'.
public struct MobileProvisionOptions: Sendable {
    public var verify: (@Sendable (MobileTargetInstallation) throws -> (exitCode: Int, fingerprint: String?, remediation: String?))?
    public var progress: (@Sendable (String) -> Void)?
    public var expectedSHA256: String?
    public var watchSeconds: TimeInterval = 300
    var governor = ResourceGovernor.shared
    var home = FileManager.default.homeDirectoryForCurrentUser
    var applications = URL(fileURLWithPath: "/Applications")
    var androidRoot = ProcessInfo.processInfo.environment["ANDROID_HOME"] ?? ProcessInfo.processInfo.environment["ANDROID_SDK_ROOT"]
    var avdHome = ProcessInfo.processInfo.environment["ANDROID_AVD_HOME"]
    var wdaAgent = ProcessInfo.processInfo.environment["FABER_WDA_AGENT"]
    var waitForDownload: @Sendable (URL, TimeInterval, Bool) throws -> [URL] = HarmonyDownloads.wait
    public init() {}
}

/// A single invocation, used synchronously. Never use the caller's project
/// directory as a source of executable provisioning instructions.
final class MobileProvisioning {
    struct Failure: Error {
        let code: Int
        let remedy: String
        init(_ code: Int, _ remedy: String) { self.code = code; self.remedy = remedy }
    }

    let owner: TargetProvisioner
    let platform: LivePlatform
    let name, channel: String
    let execute: Bool
    let path, fromLAN: String?
    let version: String
    let fm = FileManager.default
    var steps = [TargetProvisionStep]()
    var source: String
    var options: MobileProvisionOptions { owner.mobile }
    var directory: URL { owner.vmRoot.appending(path: platform.rawValue) }
    var input: URL? { path.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0).standardizedFileURL } }

    init(_ owner: TargetProvisioner, _ platform: LivePlatform, _ name: String, _ channel: String,
         execute: Bool, path: String? = nil, fromLAN: String? = nil) {
        self.owner = owner
        self.platform = platform
        self.name = name
        self.channel = channel
        self.execute = execute
        self.path = path
        self.fromLAN = fromLAN
        self.source = path == nil ? "pins" : "import"
        self.version = FaberSpecRegistry.shared.stackPins[platform.specPlatformID]?.sdkVersion ?? ""
    }

    func run() -> TargetProvisionReceipt {
        func receipt(_ code: Int, _ remedy: String? = nil, fingerprint: String? = nil) -> TargetProvisionReceipt {
            let status: String = switch code {
            case 0: !execute ? "planned" : path == nil ? "provisioned" : "imported"
            case 2: "usage"
            case 5: "incompatible"
            default: "infra"
            }
            return TargetProvisionReceipt(status: status, platform: platform.rawValue, name: name,
                channel: channel, source: source, steps: steps,
                artifact: fingerprint == nil ? nil : directory.appending(path: "installation.json").path,
                sha256: fingerprint, remediation: remedy, exitCode: code, checkedAt: owner.clock())
        }
        do {
            guard faber_provision_mobile_input_v1(channel == "stable", fromLAN == nil, ProvisionText.device.accepts(name)) else {
                throw Failure(2, "Use a short device name, the stable channel and a local mobile runtime.")
            }
            guard !version.isEmpty, let target = FaberPlatform(rawValue: platform.rawValue) else {
                throw Failure(3, "Missing pinned runtime in the bundled stack registry.")
            }
            if let input {
                try checkInput(input)
            } else if path != nil, platform != .harmony {
                throw Failure(2, "Specify the path to the runtime image.")
            }
            if let digest = options.expectedSHA256 {
                guard let input, ProvisionText.digest.accepts(digest), regular(input) else {
                    throw Failure(2, "Specify a file and its published 64-digit SHA-256.")
                }
            }
            if !execute {
                _ = try acquire()
                step("canary", "Run the disposable \(platform.rawValue) canary and retain the verified pair.", "faber doctor --platform \(platform.rawValue) --deep")
                return receipt(0)
            }
            #if FABER_APP_STORE
            throw Failure(3, "Mobile provisioning requires the direct build of faber.")
            #else
            guard let verify = options.verify else { throw Failure(3, "Use faber target provision with the runtime doctor installed.") }
            try options.governor.checkDiskHeadroom(at: directory, additionalGrowth: ResourceGovernor.Reservation(platform: target).growthBytes)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let fd = open(directory.appending(path: ".provision.lock").path, O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Failure(3, "Unable to lock the mobile installation.") }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure(3, "Another provision of this runtime is in progress.") }
            // A concurrent fork can retain the open file description until exec.
            // Release our lock explicitly before close so an immediate retry can acquire it.
            defer { _ = flock(fd, LOCK_UN) }
            let installation = try options.governor.withTemporaryReservation(platform: target, at: directory) {
                guard let result = try acquire() else { throw Failure(3, "No installed runtime was discovered.") }
                return result
            }
            let proof = try verify(installation)
            guard faber_provision_vm_proof_v1(proof.exitCode == 0, proof.fingerprint.map(ProvisionText.fingerprint.accepts) ?? false),
                  let fingerprint = proof.fingerprint else {
                step("canary", "The disposable runtime did not qualify.", failed: true)
                throw Failure(proof.exitCode == 5 ? 5 : 3, proof.remediation ?? "Repair the runtime and run faber doctor --deep.")
            }
            step("canary", "Verified the disposable guest and shutdown. Retained the verified runtime pair.")
            let record = directory.appending(path: "installation.json")
            try JSONEncoder().encode(installation).write(to: record, options: .atomic)
            return receipt(0, fingerprint: fingerprint)
            #endif
        } catch let failure as Failure {
            return receipt(failure.code, failure.remedy)
        } catch let refusal as ResourceGovernor.Refusal {
            return receipt(3, refusal.localizedDescription)
        } catch {
            return receipt(3, "Could not prepare the local runtime. Check tool availability, permissions and disk space.")
        }
    }

    func checkInput(_ url: URL) throws {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
        guard let values else { throw Failure(3, "Runtime image not found. Check the import path.") }
        guard faber_provision_portable_file_v1(values.isRegularFile == true, values.isDirectory == true, values.isSymbolicLink == false) else {
            throw Failure(5, "Import requires a local file or directory, never a symlink or special file.")
        }
    }

    private func acquire() throws -> MobileTargetInstallation? {
        switch faber_provision_target_v1(platform.rawValue) {
        case 5: return try ios()
        case 6: return try android()
        case 7: return try harmony()
        default: throw Failure(2, "Choose a mobile platform.")
        }
    }

    func step(_ id: String, _ detail: String, _ command: String? = nil, failed: Bool = false) {
        steps.append(.init(id: id, detail: detail, command: command, state: failed ? "failed" : execute ? "done" : "planned"))
    }

    @discardableResult
    func command(_ id: String, _ detail: String, _ executable: String, _ arguments: [String],
                 environment: [String: String] = [:], remedy: String? = nil, failureCode: Int = 3) throws -> String {
        let spec = RuntimeCommandSpec(executable: executable, arguments: arguments, environment: environment)
        guard execute else { step(id, detail, spec.displayString); return "" }
        guard let output = try? owner.executor.execute(spec), output.exitCode == 0 else {
            step(id, detail, spec.displayString, failed: true)
            throw Failure(failureCode, remedy ?? "Failed to \(detail.lowercased()) Check the installed \(platform.displayName) tools.")
        }
        step(id, detail, spec.displayString)
        return output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func children(_ url: URL) -> [URL] {
        ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
    }

    func regular(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        return faber_provision_regular_v1(values?.isRegularFile == true, values?.isSymbolicLink == false, values?.fileSize ?? 0, false)
    }

    /// The emulator also opens companion files such as the kernel, ramdisk
    /// and vendor image. None of those may redirect outside the imported tree.
    func validateImageTree(_ root: URL) throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard let metadata = try? root.resourceValues(forKeys: keys),
              faber_provision_portable_file_v1(false, metadata.isDirectory == true, metadata.isSymbolicLink == false) else { throw Failure(5, "Expected a local system image directory.") }
        var readError = false
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in
            readError = true
            return false
        }) else { throw Failure(5, "Cannot read system image files.") }
        for case let file as URL in files {
            guard let info = try? file.resourceValues(forKeys: keys),
                  faber_provision_portable_file_v1(info.isRegularFile == true, info.isDirectory == true, info.isSymbolicLink == false) else {
                throw Failure(5, "System images cannot contain links or special files.")
            }
        }
        if readError { throw Failure(5, "Cannot inspect every system image file.") }
    }

    func checkDigest(_ url: URL, required: Bool, staged: URL? = nil) throws {
        let expected = input == url ? options.expectedSHA256 : nil
        let sidecar = URL(fileURLWithPath: url.path + ".sha256")
        let smallSidecar = regular(sidecar) && ((try? sidecar.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max) <= 4096
        let checksum = expected ?? (smallSidecar ? (try? String(contentsOf: sidecar, encoding: .utf8))?
            .split(whereSeparator: \.isWhitespace).first.map(String.init) : nil)
        let valid = checksum.map(ProvisionText.digest.accepts) ?? false
        let actual = valid ? try TargetProvisioner.sha256File(staged ?? url) : nil
        switch faber_provision_digest_check_v1(checksum != nil, valid, actual == checksum?.lowercased(),
                                                required, fm.fileExists(atPath: sidecar.path)) {
        case 1:
            if checksum != nil { step("sha256", "Verified the image SHA-256.") }
        case 2:
            throw Failure(5, "SHA-256 mismatch. Download an intact official package.")
        default:
            throw Failure(5, "Use --sha256 with the published digest or place a .sha256 checksum beside the archive.")
        }
    }

    /// Extract to a private directory. bsdtar's default secure path checks reject
    /// traversal and writes through symlinks. Never replace an installed image.
    func unpack<T>(_ zip: URL, under parent: URL, signedTools: Bool = false, then use: (URL) throws -> T) throws -> T {
        let stage = parent.appending(path: ".faber-unpack-\(UUID().uuidString)")
        try options.governor.checkDiskHeadroom(at: parent)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let archive = stage.appending(path: "input.zip")
        try fm.copyItem(at: zip, to: archive)
        guard regular(archive) else { throw Failure(5, "Archive changed while copying.") }
        try checkDigest(zip, required: !signedTools, staged: archive)
        let inventory = try command("archive-check", "Check archive entries before extraction.", "/usr/bin/tar",
            ["-tf", archive.path], failureCode: 5)
        guard ProvisionText.archive.accepts(inventory) else {
            throw Failure(5, "The archive is empty or contains unsafe paths.")
        }
        let contents = stage.appending(path: "contents")
        try fm.createDirectory(at: contents, withIntermediateDirectories: false)
        try command("extract", "Unpack into private staging.", "/usr/bin/tar",
                    ["-xkf", archive.path, "--no-same-owner", "--no-same-permissions", "-C", contents.path], failureCode: 5)
        if !signedTools { try validateImageTree(contents) }
        return try use(contents)
    }
}

/// Host encoding for length-delimited provisioning inputs. Embedded NULs are preserved for validation.
enum ProvisionText: UInt8 {
    case device, digest, fingerprint, path, archive, runner, xcode, project, harmonyABI, runnerBundle
    case phone, harmonyPhone, androidABI, androidTag

    func accepts(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return faber_provision_mobile_text_v1(bytes, bytes.count, rawValue)
    }
}
