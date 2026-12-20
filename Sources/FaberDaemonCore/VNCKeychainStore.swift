import Darwin
import Foundation
import Security
import Synchronization

/// Backend abstraction for VNC/RFB credential storage.
/// Production uses macOS Keychain (`Security.framework`); tests may inject an ephemeral in-memory backend.
public protocol VNCKeychainBackend: Sendable {
    func save(service: String, account: String, secret: [UInt8]) throws
    func load(service: String, account: String) throws -> [UInt8]?
    func delete(service: String, account: String) throws
}

public enum VNCKeychainError: Error, LocalizedError, Equatable, Sendable {
    case invalidEndpoint
    case emptySecret
    case keychainStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid VNC endpoint for Keychain lookup."
        case .emptySecret:
            return "Cannot store an empty VNC password in Keychain."
        case .keychainStatus(let status):
            return "macOS Keychain operation failed (status \(status))."
        }
    }
}

/// Production macOS Keychain backend (`Security.framework`).
/// Secrets are stored exclusively in Keychain with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
/// and are never written to plaintext JSON, SQLite, UserDefaults, or log files.
public struct MacOSKeychainBackend: VNCKeychainBackend, Sendable {
    public init() {}

    public func save(service: String, account: String, secret: [UInt8]) throws {
        var mutable = secret
        defer { VNCKeychainStore.zeroize(&mutable) }
        let data = Data(mutable)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw VNCKeychainError.keychainStatus(updateStatus)
        }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw VNCKeychainError.keychainStatus(addStatus)
        }
    }

    public func load(service: String, account: String) throws -> [UInt8]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw VNCKeychainError.keychainStatus(status)
        }
        return Array(data)
    }

    public func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw VNCKeychainError.keychainStatus(status)
        }
    }
}

/// Ephemeral in-memory backend strictly for deterministic unit tests.
public final class InMemoryVNCKeychainBackend: VNCKeychainBackend, Sendable {
    private let storage = Mutex<[String: [UInt8]]>([:])

    public init() {}

    public func save(service: String, account: String, secret: [UInt8]) throws {
        storage.withLock { $0["\(service)::\(account)"] = secret }
    }

    public func load(service: String, account: String) throws -> [UInt8]? {
        storage.withLock { $0["\(service)::\(account)"] }
    }

    public func delete(service: String, account: String) throws {
        storage.withLock { state in
            if var old = state.removeValue(forKey: "\(service)::\(account)") {
                VNCKeychainStore.zeroize(&old)
            }
        }
    }
}

/// High-level VNC/RFB Keychain credential store.
/// Never logs secrets, never persists plaintext to disk/SQLite/JSON, and zeroes buffers after use.
public struct VNCKeychainStore: Sendable {
    public static let serviceName = "review.faber.vnc.credentials"
    public let backend: any VNCKeychainBackend

    public init(backend: any VNCKeychainBackend = MacOSKeychainBackend()) {
        self.backend = backend
    }

    public static func accountKey(host: String, port: Int) throws -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !trimmed.contains("@"), !trimmed.contains("://"),
              (1...65535).contains(port) else {
            throw VNCKeychainError.invalidEndpoint
        }
        return "\(trimmed):\(port)"
    }

    public static func zeroize(_ buffer: inout [UInt8]) {
        guard !buffer.isEmpty else { return }
        buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = memset_s(base, raw.count, 0, raw.count)
        }
        buffer.removeAll(keepingCapacity: false)
    }

    public func savePassword(_ password: String, host: String, port: Int) throws {
        var bytes = Array(password.utf8)
        defer { Self.zeroize(&bytes) }
        guard !bytes.isEmpty else { throw VNCKeychainError.emptySecret }
        let account = try Self.accountKey(host: host, port: port)
        try backend.save(service: Self.serviceName, account: account, secret: bytes)
    }

    public func loadPasswordBytes(host: String, port: Int) throws -> [UInt8]? {
        let account = try Self.accountKey(host: host, port: port)
        return try backend.load(service: Self.serviceName, account: account)
    }

    public func deletePassword(host: String, port: Int) throws {
        let account = try Self.accountKey(host: host, port: port)
        try backend.delete(service: Self.serviceName, account: account)
    }
}
