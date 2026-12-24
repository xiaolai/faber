import Darwin
import Foundation

// MARK: - 4-Axis Optional AI Provider Models (Plan Section 3.4)

public enum AIProviderKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case ollama
    case lmstudio
    case openaiCompat = "openai_compat"
    case anthropic
    case gemini
    case cli

    public var isCloudByDefault: Bool {
        switch self {
        case .anthropic, .gemini: true
        case .ollama, .lmstudio, .openaiCompat, .cli: false
        }
    }

    public var defaultBaseURL: String? {
        switch self {
        case .ollama: "http://127.0.0.1:11434"
        case .lmstudio: "http://127.0.0.1:1234"
        case .openaiCompat: nil
        case .anthropic: "https://api.anthropic.com"
        case .gemini: "https://generativelanguage.googleapis.com"
        case .cli: nil
        }
    }
}

public enum AIExecutionMode: String, Codable, Equatable, Hashable, Sendable {
    case localSelfHosted = "local_self_hosted"
    case localCLIAgent = "local_cli_agent"
    case cloudAPI = "cloud_api"
}

public enum AITransportKind: String, Codable, Equatable, Hashable, Sendable {
    case loopbackHTTP = "loopback_http"
    case httpsTLS = "https_tls"
    case stdioCLI = "stdio_cli"
    case plaintextRemoteHTTP = "plaintext_remote_http"
}

public enum AIRetentionPolicy: String, Codable, Equatable, Hashable, Sendable {
    case localOnly = "local_only"
    case vendorAPI = "vendor_api"
}

public enum AIBillingKind: String, Codable, Equatable, Hashable, Sendable {
    case freeLocal = "free_local"
    case existingSubscriptionCLI = "existing_subscription_cli"
    case meteredAPIKey = "metered_api_key"
}

public struct AIProviderCapabilities: Codable, Equatable, Sendable {
    public var reachable: Bool
    public var latencyMs: Int?
    public var models: [String]
    public var supportsVision: Bool?
    public var supportsStructuredJSON: Bool?
    public var lastProbedAt: String?
    public var probeNote: String?

    public init(
        reachable: Bool = false,
        latencyMs: Int? = nil,
        models: [String] = [],
        supportsVision: Bool? = nil,
        supportsStructuredJSON: Bool? = nil,
        lastProbedAt: String? = nil,
        probeNote: String? = nil
    ) {
        self.reachable = reachable
        self.latencyMs = latencyMs
        self.models = models
        self.supportsVision = supportsVision
        self.supportsStructuredJSON = supportsStructuredJSON
        self.lastProbedAt = lastProbedAt
        self.probeNote = probeNote
    }
}

/// Non-secret AI provider configuration persisted to `~/.config/faber/ai-providers.json` (`0o600`).
/// API keys are strictly forbidden here and stored exclusively in `FaberKeychainStore` referenced by `keychainRef`.
public struct AIProviderConfig: Codable, Equatable, Sendable {
    public var id: String
    public var kind: AIProviderKind
    public var baseURL: String?
    public var defaultModel: String?
    public var visionModel: String?
    public var cliBinary: String?
    public var keychainRef: String?
    public var execution: AIExecutionMode
    public var transport: AITransportKind
    public var retention: AIRetentionPolicy
    public var billing: AIBillingKind
    public var allowCloudAI: Bool
    public var capabilities: AIProviderCapabilities?
    public var securityWarning: String?
    public var updatedAt: String

    public init(
        id: String,
        kind: AIProviderKind,
        baseURL: String? = nil,
        defaultModel: String? = nil,
        visionModel: String? = nil,
        cliBinary: String? = nil,
        keychainRef: String? = nil,
        execution: AIExecutionMode,
        transport: AITransportKind,
        retention: AIRetentionPolicy,
        billing: AIBillingKind,
        allowCloudAI: Bool = false,
        capabilities: AIProviderCapabilities? = nil,
        securityWarning: String? = nil,
        updatedAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.id = id
        self.kind = kind
        self.baseURL = baseURL
        self.defaultModel = defaultModel
        self.visionModel = visionModel
        self.cliBinary = cliBinary
        self.keychainRef = keychainRef
        self.execution = execution
        self.transport = transport
        self.retention = retention
        self.billing = billing
        self.allowCloudAI = allowCloudAI
        self.capabilities = capabilities
        self.securityWarning = securityWarning
        self.updatedAt = updatedAt
    }

    public var isCloud: Bool {
        execution == .cloudAPI || retention == .vendorAPI
    }
}

public struct AIProvidersDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var providers: [AIProviderConfig]

    public init(schemaVersion: Int = AIProvidersDocument.currentSchemaVersion, providers: [AIProviderConfig] = []) {
        self.schemaVersion = schemaVersion
        self.providers = providers
    }
}

public struct AIDiscoveredLocalCandidate: Codable, Equatable, Sendable {
    public let id: String
    public let kind: AIProviderKind
    public let baseURL: String?
    public let cliBinary: String?
    public let execution: AIExecutionMode
    public let transport: AITransportKind
    public let retention: AIRetentionPolicy
    public let billing: AIBillingKind
    public let reachable: Bool
    public let latencyMs: Int?
    public let models: [String]
    public let note: String?

    public init(
        id: String,
        kind: AIProviderKind,
        baseURL: String? = nil,
        cliBinary: String? = nil,
        execution: AIExecutionMode,
        transport: AITransportKind,
        retention: AIRetentionPolicy,
        billing: AIBillingKind,
        reachable: Bool,
        latencyMs: Int? = nil,
        models: [String] = [],
        note: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.baseURL = baseURL
        self.cliBinary = cliBinary
        self.execution = execution
        self.transport = transport
        self.retention = retention
        self.billing = billing
        self.reachable = reachable
        self.latencyMs = latencyMs
        self.models = models
        self.note = note
    }
}

public struct AIProviderProbeReport: Codable, Equatable, Sendable {
    public let providerID: String
    public let kind: AIProviderKind
    public let execution: AIExecutionMode
    public let retention: AIRetentionPolicy
    public let billing: AIBillingKind
    public let capabilities: AIProviderCapabilities
    public let securityWarning: String?

    public init(
        providerID: String,
        kind: AIProviderKind,
        execution: AIExecutionMode,
        retention: AIRetentionPolicy,
        billing: AIBillingKind,
        capabilities: AIProviderCapabilities,
        securityWarning: String? = nil
    ) {
        self.providerID = providerID
        self.kind = kind
        self.execution = execution
        self.retention = retention
        self.billing = billing
        self.capabilities = capabilities
        self.securityWarning = securityWarning
    }
}

public struct AIOnboardPayload: Codable, Equatable, Sendable {
    public let action: String
    public let optional: Bool
    public let configPath: String
    public let configured: [AIProviderConfig]
    public let detectedLocal: [AIDiscoveredLocalCandidate]
    public let probe: AIProviderProbeReport?
    public let removedProviderID: String?
    public let note: String?

    public init(
        action: String,
        optional: Bool = true,
        configPath: String,
        configured: [AIProviderConfig],
        detectedLocal: [AIDiscoveredLocalCandidate] = [],
        probe: AIProviderProbeReport? = nil,
        removedProviderID: String? = nil,
        note: String? = nil
    ) {
        self.action = action
        self.optional = optional
        self.configPath = configPath
        self.configured = configured
        self.detectedLocal = detectedLocal
        self.probe = probe
        self.removedProviderID = removedProviderID
        self.note = note
    }
}

public enum AIProviderError: Error, LocalizedError, Equatable, Sendable {
    case invalidProviderID(String)
    case invalidKind(String)
    case invalidBaseURL(String)
    case cloudOptInRequired(String)
    case providerNotFound(String)
    case secretLeakDetected
    case storageFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProviderID(let raw):
            return "Invalid AI provider ID '\(raw)'. Use lowercase ASCII letters, digits, '-', '_', or '.'."
        case .invalidKind(let raw):
            return "Invalid AI provider kind '\(raw)'. Valid: ollama, lmstudio, openai_compat, anthropic, gemini, cli."
        case .invalidBaseURL(let message):
            return message
        case .cloudOptInRequired(let provider):
            return "Cloud AI provider '\(provider)' requires explicit --allow-cloud-ai opt-in (screenshots/AX data may leave this Mac)."
        case .providerNotFound(let id):
            return "AI provider '\(id)' is not configured."
        case .secretLeakDetected:
            return "Refused to write credential material into ai-providers.json."
        case .storageFailed(let message):
            return "AI provider storage error: \(message)"
        }
    }

    public var code: String {
        switch self {
        case .invalidProviderID: "AI_INVALID_PROVIDER_ID"
        case .invalidKind: "AI_INVALID_KIND"
        case .invalidBaseURL: "AI_INVALID_BASE_URL"
        case .cloudOptInRequired: "AI_CLOUD_OPT_IN_REQUIRED"
        case .providerNotFound: "AI_PROVIDER_NOT_FOUND"
        case .secretLeakDetected: "AI_SECRET_LEAK_BLOCKED"
        case .storageFailed: "AI_STORAGE_FAILED"
        }
    }
}

// MARK: - Classification & Validation Helpers

public enum AIProviderClassifier {
    private static let idPattern = try! NSRegularExpression(pattern: #"^[a-z0-9][a-z0-9._-]{0,63}$"#)

    public static func validateProviderID(_ raw: String) throws -> String {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        guard idPattern.firstMatch(in: normalized, range: range) != nil else {
            throw AIProviderError.invalidProviderID(raw)
        }
        return normalized
    }

    public static func isLoopbackHost(_ host: String) -> Bool {
        let lower = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return lower == "127.0.0.1" || lower == "localhost" || lower == "::1"
    }

    public static func normalizeAndValidateBaseURL(_ raw: String?) throws -> (url: URL, normalized: String, isLoopback: Bool, isHTTPS: Bool)? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            throw AIProviderError.invalidBaseURL("AI base URL must be a valid http:// or https:// URL.")
        }
        if components.user != nil || components.password != nil {
            throw AIProviderError.invalidBaseURL("AI base URL must not embed credentials; store API keys in Keychain.")
        }
        if components.query != nil && components.query?.lowercased().contains("key=") == true {
            throw AIProviderError.invalidBaseURL("AI base URL must not embed API keys in query parameters.")
        }
        var clean = components
        while clean.path.hasSuffix("/") && clean.path.count > 1 {
            clean.path.removeLast()
        }
        if clean.path == "/" { clean.path = "" }
        guard let finalURL = clean.url else {
            throw AIProviderError.invalidBaseURL("Could not normalize AI base URL.")
        }
        return (finalURL, finalURL.absoluteString, isLoopbackHost(host), scheme == "https")
    }

    public struct Classification: Equatable, Sendable {
        public let execution: AIExecutionMode
        public let transport: AITransportKind
        public let retention: AIRetentionPolicy
        public let billing: AIBillingKind
        public let normalizedBaseURL: String?
        public let securityWarning: String?
    }

    public static func classify(
        kind: AIProviderKind,
        baseURL rawBaseURL: String?,
        allowCloudAI: Bool,
        providerID: String
    ) throws -> Classification {
        if kind == .cli {
            return Classification(
                execution: .localCLIAgent,
                transport: .stdioCLI,
                retention: .localOnly,
                billing: .existingSubscriptionCLI,
                normalizedBaseURL: nil,
                securityWarning: nil
            )
        }

        let effectiveRaw = (rawBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? rawBaseURL
            : kind.defaultBaseURL
        guard let parsed = try normalizeAndValidateBaseURL(effectiveRaw) else {
            throw AIProviderError.invalidBaseURL("Provider kind '\(kind.rawValue)' requires --base-url.")
        }

        let isVendorCloud = kind.isCloudByDefault || !parsed.isLoopback
        if isVendorCloud && !allowCloudAI {
            throw AIProviderError.cloudOptInRequired(providerID)
        }

        let execution: AIExecutionMode = isVendorCloud ? .cloudAPI : .localSelfHosted
        let transport: AITransportKind = parsed.isLoopback
            ? .loopbackHTTP
            : (parsed.isHTTPS ? .httpsTLS : .plaintextRemoteHTTP)
        let retention: AIRetentionPolicy = isVendorCloud ? .vendorAPI : .localOnly
        let billing: AIBillingKind = isVendorCloud ? .meteredAPIKey : .freeLocal
        let warning: String? = (transport == .plaintextRemoteHTTP)
            ? "Plaintext HTTP to non-loopback host '\(parsed.url.host ?? "")' is unencrypted; prefer HTTPS."
            : nil

        return Classification(
            execution: execution,
            transport: transport,
            retention: retention,
            billing: billing,
            normalizedBaseURL: parsed.normalized,
            securityWarning: warning
        )
    }
}

// MARK: - Atomic 0600 Non-Secret Config Store

public struct AIProviderStore: Sendable {
    public static let fileName = "ai-providers.json"
    public static let envConfigPathKey = "FABER_AI_PROVIDERS_CONFIG_PATH"

    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func defaultURL(daemonRoot: URL) -> URL {
        if let override = ProcessInfo.processInfo.environment[envConfigPathKey],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: override)
        }
        return daemonRoot
            .deletingLastPathComponent()
            .appendingPathComponent(".config/faber/\(fileName)", isDirectory: false)
    }

    public func load() throws -> AIProvidersDocument {
        var st = stat()
        if lstat(fileURL.path, &st) != 0 {
            if errno == ENOENT { return AIProvidersDocument() }
            throw AIProviderError.storageFailed("Cannot stat \(fileURL.path).")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw AIProviderError.storageFailed("Symlink disallowed at \(fileURL.path).")
        }
        if (st.st_mode & S_IFMT) != S_IFREG {
            throw AIProviderError.storageFailed("Not a regular file: \(fileURL.path).")
        }
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            throw AIProviderError.storageFailed("Cannot open \(fileURL.path): \(String(cString: strerror(errno))).")
        }
        defer { close(fd) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = read(fd, &buf, buf.count)
            if n > 0 { data.append(contentsOf: buf[0..<n]) }
            else if n == 0 { break }
            else if errno == EINTR { continue }
            else { throw AIProviderError.storageFailed("Read failed: \(String(cString: strerror(errno))).") }
        }
        return try JSONDecoder().decode(AIProvidersDocument.self, from: data)
    }

    public func save(_ document: AIProvidersDocument, forbiddenSecrets: [String] = []) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        let text = String(decoding: data, as: UTF8.self)
        for secret in forbiddenSecrets where secret.count >= 4 && text.contains(secret) {
            throw AIProviderError.secretLeakDetected
        }
        if Self.containsSuspiciousKeyMaterial(in: text) {
            throw AIProviderError.secretLeakDetected
        }

        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        var st = stat()
        if lstat(fileURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            throw AIProviderError.storageFailed("Symlink disallowed at \(fileURL.path).")
        }
        let tmpURL = dir.appendingPathComponent(".\(fileURL.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw AIProviderError.storageFailed("Cannot create temp file: \(String(cString: strerror(errno))).")
        }
        var closed = false
        defer {
            if !closed { close(fd) }
            if FileManager.default.fileExists(atPath: tmpURL.path) {
                try? FileManager.default.removeItem(at: tmpURL)
            }
        }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = write(fd, base.advanced(by: written), raw.count - written)
                if n > 0 { written += n }
                else if n < 0 && errno == EINTR { continue }
                else {
                    throw AIProviderError.storageFailed("Write failed: \(String(cString: strerror(errno))).")
                }
            }
        }
        _ = fsync(fd)
        close(fd)
        closed = true
        _ = chmod(tmpURL.path, 0o600)
        guard rename(tmpURL.path, fileURL.path) == 0 else {
            throw AIProviderError.storageFailed("Atomic rename failed: \(String(cString: strerror(errno))).")
        }
    }

    private static let keyLeakRegexes: [NSRegularExpression] = [
        #"\bsk-[A-Za-z0-9_\-]{12,}\b"#,
        #"\bgh[pousr]_[A-Za-z0-9]{20,}\b"#,
        #"\bAIza[0-9A-Za-z_\-]{20,}\b"#,
        #"\bAKIA[0-9A-Z]{16}\b"#,
        #"\bxox[baprs]-[A-Za-z0-9\-]{10,}\b"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static func containsSuspiciousKeyMaterial(in text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return keyLeakRegexes.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}
