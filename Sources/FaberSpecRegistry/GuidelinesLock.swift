import FaberRust
import Foundation

/// The immutable identity stored in faber.lock.json alongside other provenance.
public struct GuidelinesPin: Codable, Equatable, Sendable {
    public let guidelinesRelease: String
    public let guidelinesSHA256: String

    public init(guidelinesRelease: String, guidelinesSHA256: String) {
        self.guidelinesRelease = guidelinesRelease
        self.guidelinesSHA256 = guidelinesSHA256
    }
}

/// A null digest denotes unavailable evidence. It must never be interpreted as
/// proof that an OS image, rule pack or promotion has been verified.
public struct GuidelinesLock: Codable, Equatable, Sendable {
    public struct Platform: Codable, Equatable, Sendable {
        public let stackLockSHA256: String
        public let rulesSHA256: String?
        public let toolchainSHA256: String?
        public let runtimeImageSHA256: String?
    }

    public let schemaVersion: Int
    public let release: String
    public let previousRelease: String?
    public let registrySHA256: String
    public let platforms: [String: Platform]
    public let corpusSHA256: String?
    public let verificationReceiptSHA256: String?
}

public enum GuidelinesLockError: LocalizedError, Equatable, Sendable {
    case invalid(String)
    case unavailable(GuidelinesPin)

    public var errorDescription: String? {
        switch self {
        case .invalid(let path): "Invalid or mismatched guideline data in \(path)."
        case .unavailable(let pin): "Pinned guidelines \(pin.guidelinesRelease) (\(pin.guidelinesSHA256)) are unavailable. Restore the pinned release before continuing."
        }
    }
}

extension PlatformID {
    /// The public wire name differs from the historical stack directory name.
    public var guidelinesKey: String { self == .harmonyos ? "harmony" : rawValue }
}

struct RegistryInputs {
    let lock: Data
    let records: Data
    let stacks: [PlatformID: Data]
    let rules: [PlatformID: Data]

    // SwiftPM embeds the source bytes directly so binaries remain relocatable.
    static let bundled = RegistryInputs(
        lock: Data(PackageResources.pins_lock_json),
        records: Data(PackageResources.registry_json),
        stacks: [
            .macos: Data(PackageResources.macos_json), .ios: Data(PackageResources.ios_json),
            .android: Data(PackageResources.android_json), .windows: Data(PackageResources.windows_json),
            .harmonyos: Data(PackageResources.harmonyos_json), .linux: Data(PackageResources.linux_json),
            .web: Data(PackageResources.web_json),
        ],
        rules: [
            .macos: Data(PackageResources.macos_yaml), .ios: Data(PackageResources.ios_yaml),
            .android: Data(PackageResources.android_yaml), .windows: Data(PackageResources.windows_yaml),
            .harmonyos: Data(PackageResources.harmony_yaml), .linux: Data(PackageResources.linux_yaml),
            .web: Data(PackageResources.web_yaml),
        ]
    )

    static func read(root: URL) throws -> Self {
        let fm = FileManager.default
        var stacks = [PlatformID: Data]()
        var rules = [PlatformID: Data]()
        for platform in PlatformID.allCases {
            stacks[platform] = try Data(contentsOf: root.appending(path: "stacks/\(platform.rawValue)/pins.lock.json"))
            let rulesURL = root.appending(path: "guidelines/\(platform.guidelinesKey)/rules.yaml")
            if fm.fileExists(atPath: rulesURL.path) {
                rules[platform] = try Data(contentsOf: rulesURL)
            }
        }
        return try Self(
            lock: Data(contentsOf: root.appending(path: "guidelines/pins.lock.json")),
            records: Data(contentsOf: root.appending(path: "guidelines/registry.json")),
            stacks: stacks, rules: rules
        )
    }

    // Codable treats omitted optional fields as null. The v2 format requires
    // explicit nulls so an incomplete lock cannot silently lose evidence.
    static func decodeLock(_ data: Data) throws -> GuidelinesLock {
        let keys: Set<String> = ["schemaVersion", "release", "previousRelease", "registrySHA256",
                                 "platforms", "corpusSHA256", "verificationReceiptSHA256"]
        let entryKeys: Set<String> = ["stackLockSHA256", "rulesSHA256", "toolchainSHA256", "runtimeImageSHA256"]
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(payload.keys) == keys,
              let entries = payload["platforms"] as? [String: [String: Any]],
              Set(entries.keys) == Set(PlatformID.allCases.map(\.guidelinesKey)),
              entries.values.allSatisfy({ Set($0.keys) == entryKeys }),
              let lock = try? JSONDecoder().decode(GuidelinesLock.self, from: data),
              faber_registry_release_v1(Int64(lock.schemaVersion),
                                        !lock.release.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                        Int64(lock.previousRelease?.utf8.count ?? -1),
                                        lock.previousRelease == lock.release) else {
            throw GuidelinesLockError.invalid("guidelines/pins.lock.json")
        }
        return lock
    }

    static func validDigest(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return faber_registry_digest_v1(bytes, bytes.count)
    }

    static func digest(_ data: Data) -> String {
        PureSwiftSHA256.hexDigest(of: data)
    }

    func resolve(expected: GuidelinesPin?) throws -> (GuidelinesLock, GuidelinesPin, [PlatformID: PlatformPinsLock]) {
        let decoder = JSONDecoder()
        let lock = try Self.decodeLock(self.lock)
        let identity = GuidelinesPin(guidelinesRelease: lock.release, guidelinesSHA256: Self.digest(self.lock))
        let binding = faber_registry_binding_v1(expected != nil,
                                                expected?.guidelinesRelease == identity.guidelinesRelease,
                                                expected?.guidelinesSHA256 == identity.guidelinesSHA256,
                                                lock.registrySHA256 == Self.digest(records))
        if binding == 1, let expected { throw GuidelinesLockError.unavailable(expected) }
        guard binding == 0 else {
            throw GuidelinesLockError.invalid("guidelines/registry.json")
        }
        var evidence = [lock.corpusSHA256, lock.verificationReceiptSHA256]
        var pins = [PlatformID: PlatformPinsLock]()
        for platform in PlatformID.allCases {
            guard let entry = lock.platforms[platform.guidelinesKey],
                  let data = stacks[platform],
                  faber_registry_artifact_v1(Self.digest(data) == entry.stackLockSHA256,
                                             entry.rulesSHA256 != nil, rules[platform] != nil,
                                             rules[platform].map(Self.digest) == entry.rulesSHA256) else {
                throw GuidelinesLockError.invalid("platforms.\(platform.guidelinesKey)")
            }
            let stack = try decoder.decode(PlatformPinsLock.self, from: data)
            guard faber_registry_stack_v1(stack.schemaVersion == "1.0", stack.platform.registryCode,
                                          platform.registryCode, stack.sdkVersion.utf8.count,
                                          stack.compilerPin.utf8.count, stack.runtimePins.count) else {
                throw GuidelinesLockError.invalid("stacks/\(platform.rawValue)/pins.lock.json")
            }
            evidence += [entry.toolchainSHA256, entry.runtimeImageSHA256, stack.specDigestSHA256]
            pins[platform] = stack
        }
        guard evidence.compactMap({ $0 }).allSatisfy(Self.validDigest) else {
            throw GuidelinesLockError.invalid("SHA-256 evidence")
        }
        return (lock, identity, pins)
    }
}

extension RegistryInputs {
    /// Read only content-addressed files. No path from an untrusted lock can
    /// escape the object directory, and every input is rehashed on resolution.
    static func archived(pin: GuidelinesPin, objects: URL) throws -> Self {
        let fm = FileManager.default
        func object(_ digest: String) throws -> Data {
            guard Self.validDigest(digest) else {
                throw GuidelinesLockError.invalid("SHA-256 object name")
            }
            let objectURL = objects.appending(path: digest)
            guard fm.fileExists(atPath: objectURL.path) else {
                throw GuidelinesLockError.unavailable(pin)
            }
            let data = try Data(contentsOf: objectURL)
            guard Self.digest(data) == digest else { throw GuidelinesLockError.invalid(digest) }
            return data
        }

        let data = try object(pin.guidelinesSHA256)
        let lock = try Self.decodeLock(data)
        var stacks = [PlatformID: Data]()
        var rules = [PlatformID: Data]()
        for platform in PlatformID.allCases {
            guard let entry = lock.platforms[platform.guidelinesKey] else {
                throw GuidelinesLockError.invalid("platforms.\(platform.guidelinesKey)")
            }
            stacks[platform] = try object(entry.stackLockSHA256)
            rules[platform] = try entry.rulesSHA256.map(object)
        }
        return try Self(lock: data, records: object(lock.registrySHA256), stacks: stacks, rules: rules)
    }
}
