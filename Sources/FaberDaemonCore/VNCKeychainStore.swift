import Darwin
import FaberProtocol
import FaberRuntime
import Foundation
import Security

/// Backend abstraction for VNC/RFB credential storage (re-exporting the generalized `FaberKeychainBackend`).
/// Production uses macOS Keychain (`Security.framework`); tests may inject an ephemeral in-memory backend.
public protocol VNCKeychainBackend: FaberKeychainBackend {}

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

/// Production macOS Keychain backend delegating to `FaberMacOSKeychainBackend`
/// (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`).
public struct MacOSKeychainBackend: VNCKeychainBackend, Sendable {
    private let inner = FaberMacOSKeychainBackend()

    public init() {}

    public func save(service: String, account: String, secret: [UInt8]) throws {
        do {
            try inner.save(service: service, account: account, secret: secret)
        } catch let error as FaberKeychainError {
            throw Self.map(error)
        }
    }

    public func load(service: String, account: String) throws -> [UInt8]? {
        do {
            return try inner.load(service: service, account: account)
        } catch let error as FaberKeychainError {
            throw Self.map(error)
        }
    }

    public func delete(service: String, account: String) throws {
        do {
            try inner.delete(service: service, account: account)
        } catch let error as FaberKeychainError {
            throw Self.map(error)
        }
    }

    private static func map(_ error: FaberKeychainError) -> VNCKeychainError {
        switch error {
        case .invalidIdentifier: .invalidEndpoint
        case .emptySecret: .emptySecret
        case .keychainStatus(let status): .keychainStatus(status)
        }
    }
}

/// Ephemeral in-memory backend strictly for deterministic unit tests, delegating to `InMemoryFaberKeychainBackend`.
public final class InMemoryVNCKeychainBackend: VNCKeychainBackend, Sendable {
    private let inner = InMemoryFaberKeychainBackend()

    public init() {}

    public func save(service: String, account: String, secret: [UInt8]) throws {
        try inner.save(service: service, account: account, secret: secret)
    }

    public func load(service: String, account: String) throws -> [UInt8]? {
        try inner.load(service: service, account: account)
    }

    public func delete(service: String, account: String) throws {
        try inner.delete(service: service, account: account)
    }
}

/// High-level VNC/RFB Keychain credential store backed by the generalized `FaberKeychainStore`.
/// Never logs secrets, never persists plaintext to disk/SQLite/JSON, and zeroes buffers after use.
public struct VNCKeychainStore: Sendable {
    public static let serviceName = FaberKeychainStore.vncServiceName
    public let backend: any VNCKeychainBackend
    private let store: FaberKeychainStore

    public init(backend: any VNCKeychainBackend = FaberEnvironment.isTestProcess ? InMemoryVNCKeychainBackend() : MacOSKeychainBackend()) {
        self.backend = backend
        self.store = FaberKeychainStore(backend: backend)
    }

    public static func accountKey(host: String, port: Int) throws -> String {
        guard let canonical = RealMachineRFBEndpoint.canonicalHost(host)?.lowercased(),
              (1...65535).contains(port) else {
            throw VNCKeychainError.invalidEndpoint
        }
        return canonical.contains(":") ? "[\(canonical)]:\(port)" : "\(canonical):\(port)"
    }

    public static func zeroize(_ buffer: inout [UInt8]) {
        FaberKeychainStore.zeroize(&buffer)
    }

    public func savePassword(_ password: String, host: String, port: Int) throws {
        let account = try Self.accountKey(host: host, port: port)
        do {
            try store.saveSecret(password, service: Self.serviceName, account: account)
        } catch FaberKeychainError.emptySecret {
            throw VNCKeychainError.emptySecret
        } catch FaberKeychainError.invalidIdentifier {
            throw VNCKeychainError.invalidEndpoint
        } catch FaberKeychainError.keychainStatus(let status) {
            throw VNCKeychainError.keychainStatus(status)
        }
    }

    public func loadPasswordBytes(host: String, port: Int) throws -> [UInt8]? {
        let account = try Self.accountKey(host: host, port: port)
        do {
            return try store.loadSecretBytes(service: Self.serviceName, account: account)
        } catch FaberKeychainError.invalidIdentifier {
            throw VNCKeychainError.invalidEndpoint
        } catch FaberKeychainError.keychainStatus(let status) {
            throw VNCKeychainError.keychainStatus(status)
        }
    }

    public func deletePassword(host: String, port: Int) throws {
        let account = try Self.accountKey(host: host, port: port)
        do {
            try store.deleteSecret(service: Self.serviceName, account: account)
        } catch FaberKeychainError.invalidIdentifier {
            throw VNCKeychainError.invalidEndpoint
        } catch FaberKeychainError.keychainStatus(let status) {
            throw VNCKeychainError.keychainStatus(status)
        }
    }
}
