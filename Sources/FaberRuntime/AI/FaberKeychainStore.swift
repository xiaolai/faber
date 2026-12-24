import Darwin
import FaberProtocol
import Foundation
import Security
import Synchronization

/// Backend abstraction for generalized Keychain credential storage.
/// Production uses macOS Keychain (`Security.framework`); headless tests inject an
/// ephemeral in-memory backend so unit/integration tests never trigger Keychain prompts.
public protocol FaberKeychainBackend: Sendable {
    func save(service: String, account: String, secret: [UInt8]) throws
    func load(service: String, account: String) throws -> [UInt8]?
    func delete(service: String, account: String) throws
}

public enum FaberKeychainError: Error, LocalizedError, Equatable, Sendable {
    case invalidIdentifier(String)
    case emptySecret
    case keychainStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidIdentifier(let message):
            return message
        case .emptySecret:
            return "Cannot store an empty secret in Keychain."
        case .keychainStatus(let status):
            return "macOS Keychain operation failed (status \(status))."
        }
    }
}

/// Production macOS Keychain backend (`Security.framework`).
/// Secrets are stored exclusively with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`
/// and are never written to plaintext JSON, SQLite, UserDefaults, or logs.
public struct FaberMacOSKeychainBackend: FaberKeychainBackend, Sendable {
    public init() {}

    public func save(service: String, account: String, secret: [UInt8]) throws {
        var mutable = secret
        defer { FaberKeychainStore.zeroize(&mutable) }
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
            throw FaberKeychainError.keychainStatus(updateStatus)
        }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw FaberKeychainError.keychainStatus(addStatus)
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
            throw FaberKeychainError.keychainStatus(status)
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
            throw FaberKeychainError.keychainStatus(status)
        }
    }
}

/// Ephemeral in-memory backend strictly for deterministic headless tests.
/// Zeroes removed buffers on delete and never touches macOS Keychain.
public final class InMemoryFaberKeychainBackend: FaberKeychainBackend, Sendable {
    private let storage = Mutex<[String: [UInt8]]>([:])

    public init() {}

    public func save(service: String, account: String, secret: [UInt8]) throws {
        storage.withLock { state in
            let key = "\(service)::\(account)"
            if var previous = state.removeValue(forKey: key) {
                FaberKeychainStore.zeroize(&previous)
            }
            state[key] = secret
        }
    }

    public func load(service: String, account: String) throws -> [UInt8]? {
        storage.withLock { $0["\(service)::\(account)"] }
    }

    public func delete(service: String, account: String) throws {
        storage.withLock { state in
            if var old = state.removeValue(forKey: "\(service)::\(account)") {
                FaberKeychainStore.zeroize(&old)
            }
        }
    }

    /// Test inspection helper returning stored opaque account keys (never secret bytes).
    public func storedAccounts(for service: String) -> [String] {
        let prefix = "\(service)::"
        return storage.withLock { state in
            state.keys
                .filter { $0.hasPrefix(prefix) }
                .map { String($0.dropFirst(prefix.count)) }
                .sorted()
        }
    }
}

extension FaberEnvironment {
    /// Returns an in-memory Keychain backend during tests (even when `FABER_HOME` is set)
    /// so unit and integration tests never touch real macOS Keychain.
    public static func defaultKeychainBackend() -> any FaberKeychainBackend {
        if isTestProcess {
            return InMemoryFaberKeychainBackend()
        }
        return FaberMacOSKeychainBackend()
    }
}

/// High-level Keychain store shared by VNC/RFB credentials, optional AI provider API keys,
/// and pairing tokens. Zeroes sensitive byte buffers after use and never logs secret values.
public struct FaberKeychainStore: Sendable {
    public static let vncServiceName = "review.faber.vnc.credentials"
    public static let aiServiceName = "review.faber.ai.credentials"
    public static let pairingServiceName = "review.faber.pairing.credentials"
    private static let maxIdentifierLength = 256

    public let backend: any FaberKeychainBackend

    public init(backend: any FaberKeychainBackend = FaberEnvironment.defaultKeychainBackend()) {
        self.backend = backend
    }

    public static func zeroize(_ buffer: inout [UInt8]) {
        guard !buffer.isEmpty else { return }
        buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = memset_s(base, raw.count, 0, raw.count)
        }
        buffer.removeAll(keepingCapacity: false)
    }

    @discardableResult
    public static func validateIdentifier(_ raw: String, label: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= maxIdentifierLength,
              trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E }) else {
            throw FaberKeychainError.invalidIdentifier("Invalid Keychain \(label).")
        }
        return trimmed
    }

    public static func aiAccountRef(providerID: String) throws -> String {
        let safeID = try validateIdentifier(providerID.lowercased(), label: "provider ID")
        let sanitized = safeID.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".")) ? ch : "-"
        }
        return "ai.\(String(sanitized))"
    }

    public func saveSecret(_ secret: String, service: String, account: String) throws {
        let safeService = try Self.validateIdentifier(service, label: "service")
        let safeAccount = try Self.validateIdentifier(account, label: "account")
        var bytes = Array(secret.utf8)
        defer { Self.zeroize(&bytes) }
        guard !bytes.isEmpty else { throw FaberKeychainError.emptySecret }
        try backend.save(service: safeService, account: safeAccount, secret: bytes)
    }

    public func loadSecretBytes(service: String, account: String) throws -> [UInt8]? {
        let safeService = try Self.validateIdentifier(service, label: "service")
        let safeAccount = try Self.validateIdentifier(account, label: "account")
        return try backend.load(service: safeService, account: safeAccount)
    }

    public func withSecretString<T>(service: String, account: String, _ body: (String?) throws -> T) throws -> T {
        guard var bytes = try loadSecretBytes(service: service, account: account) else {
            return try body(nil)
        }
        defer { Self.zeroize(&bytes) }
        let secret = String(decoding: bytes, as: UTF8.self)
        return try body(secret)
    }

    public func hasSecret(service: String, account: String) throws -> Bool {
        guard var bytes = try loadSecretBytes(service: service, account: account) else {
            return false
        }
        defer { Self.zeroize(&bytes) }
        return !bytes.isEmpty
    }

    public func deleteSecret(service: String, account: String) throws {
        let safeService = try Self.validateIdentifier(service, label: "service")
        let safeAccount = try Self.validateIdentifier(account, label: "account")
        try backend.delete(service: safeService, account: safeAccount)
    }

    // Convenience helpers scoped to optional AI provider API keys.
    public func saveAIKey(_ key: String, accountRef: String) throws {
        try saveSecret(key, service: Self.aiServiceName, account: accountRef)
    }

    public func loadAIKeyBytes(accountRef: String) throws -> [UInt8]? {
        try loadSecretBytes(service: Self.aiServiceName, account: accountRef)
    }

    public func deleteAIKey(accountRef: String) throws {
        try deleteSecret(service: Self.aiServiceName, account: accountRef)
    }
}
