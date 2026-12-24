import Foundation

/// Loopback candidate endpoint checked during local AI auto-detection (never scans remote/LAN IPs).
public struct LocalAIEndpointCandidate: Equatable, Sendable {
    public let id: String
    public let kind: AIProviderKind
    public let baseURL: String
    public let strictOpenAIListShape: Bool

    public init(id: String, kind: AIProviderKind, baseURL: String, strictOpenAIListShape: Bool = false) {
        self.id = id
        self.kind = kind
        self.baseURL = baseURL
        self.strictOpenAIListShape = strictOpenAIListShape
    }

    public static let standardLoopback: [LocalAIEndpointCandidate] = [
        LocalAIEndpointCandidate(id: "ollama", kind: .ollama, baseURL: "http://127.0.0.1:11434"),
        LocalAIEndpointCandidate(id: "lmstudio", kind: .lmstudio, baseURL: "http://127.0.0.1:1234", strictOpenAIListShape: true),
        LocalAIEndpointCandidate(id: "mlx-8080", kind: .openaiCompat, baseURL: "http://127.0.0.1:8080", strictOpenAIListShape: true),
        LocalAIEndpointCandidate(id: "openai-local-8000", kind: .openaiCompat, baseURL: "http://127.0.0.1:8000", strictOpenAIListShape: true),
    ]
}

/// Optional local/cloud AI scanner and capability prober.
/// Local scans are strictly loopback-only and read-only; CLI detection checks binary existence only
/// (never reads credentials, `.env`, or OAuth tokens). Cloud probes require explicit `allowCloudAI: true`.
public struct AIProviderScanner: Sendable {
    public static let standardCLIBinaries = ["agy", "codex", "grok", "claude"]

    public let endpoints: [LocalAIEndpointCandidate]
    public let cliBinaries: [String]
    public let searchPathOverride: String?
    public let requestTimeoutSeconds: TimeInterval

    public init(
        endpoints: [LocalAIEndpointCandidate] = LocalAIEndpointCandidate.standardLoopback,
        cliBinaries: [String] = AIProviderScanner.standardCLIBinaries,
        searchPathOverride: String? = nil,
        requestTimeoutSeconds: TimeInterval = 1.5
    ) {
        self.endpoints = endpoints
        self.cliBinaries = cliBinaries
        self.searchPathOverride = searchPathOverride
        self.requestTimeoutSeconds = max(0.2, min(10.0, requestTimeoutSeconds))
    }

    /// Scans loopback local AI HTTP endpoints and local CLI agent binaries on `PATH`.
    public func scanLocal() -> [AIDiscoveredLocalCandidate] {
        final class Slots: @unchecked Sendable {
            let lock = NSLock()
            var items: [AIDiscoveredLocalCandidate] = []
        }
        let slots = Slots()
        let activeEndpoints = endpoints

        DispatchQueue.concurrentPerform(iterations: activeEndpoints.count) { idx in
            let candidate = activeEndpoints[idx]
            guard let parsed = try? AIProviderClassifier.normalizeAndValidateBaseURL(candidate.baseURL),
                  parsed.isLoopback else { return }
            let path = candidate.kind == .ollama ? "/api/tags" : Self.openAIModelsPath(baseURL: parsed.normalized)
            guard let url = URL(string: parsed.normalized + path) else { return }
            let started = ContinuousClock.now
            guard let (status, data) = Self.performHTTP(
                method: "GET",
                url: url,
                headers: [:],
                body: nil,
                timeout: min(requestTimeoutSeconds, 1.5)
            ), (200..<300).contains(status) else { return }

            guard let models = Self.parseModelsResponse(
                kind: candidate.kind,
                data: data,
                strictOpenAIListShape: candidate.strictOpenAIListShape
            ) else { return }

            let ms = Self.elapsedMs(since: started)
            let found = AIDiscoveredLocalCandidate(
                id: candidate.id,
                kind: candidate.kind,
                baseURL: parsed.normalized,
                execution: .localSelfHosted,
                transport: .loopbackHTTP,
                retention: .localOnly,
                billing: .freeLocal,
                reachable: true,
                latencyMs: ms,
                models: models,
                note: models.isEmpty ? "Reachable; no models loaded yet." : "\(models.count) model(s) available."
            )
            slots.lock.withLock { slots.items.append(found) }
        }

        // Binary existence check ONLY — never reads auth tokens, .env, or ~/.aienv.
        let pathEnv = searchPathOverride ?? ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        let dirs = pathEnv.split(separator: ":").map(String.init)
        let fm = FileManager.default
        for binary in cliBinaries {
            guard !binary.contains("/"), !binary.contains("..") else { continue }
            if let hit = dirs.lazy.map({ "\($0)/\(binary)" }).first(where: { fm.isExecutableFile(atPath: $0) }) {
                slots.lock.withLock {
                    slots.items.append(AIDiscoveredLocalCandidate(
                        id: "cli-\(binary)",
                        kind: .cli,
                        cliBinary: hit,
                        execution: .localCLIAgent,
                        transport: .stdioCLI,
                        retention: .localOnly,
                        billing: .existingSubscriptionCLI,
                        reachable: true,
                        latencyMs: 0,
                        models: [],
                        note: "CLI binary detected on PATH (auth state intentionally unread)."
                    ))
                }
            }
        }
        return slots.items.sorted { $0.id < $1.id }
    }

    /// Probes reachability, model list, structured JSON output, and vision support using only synthetic 16x16 probes.
    public func probe(
        config: AIProviderConfig,
        allowCloudAI: Bool = false,
        keychain: FaberKeychainStore = FaberKeychainStore()
    ) throws -> AIProviderProbeReport {
        if config.isCloud && !(allowCloudAI || config.allowCloudAI) {
            throw AIProviderError.cloudOptInRequired(config.id)
        }

        if config.kind == .cli {
            let executable = config.cliBinary.flatMap { path in
                FileManager.default.isExecutableFile(atPath: path) ? path : nil
            } ?? Self.findExecutable(named: config.id.hasPrefix("cli-") ? String(config.id.dropFirst(4)) : config.id,
                                     searchPath: searchPathOverride)
            let caps = AIProviderCapabilities(
                reachable: executable != nil,
                latencyMs: 0,
                models: [],
                supportsVision: nil,
                supportsStructuredJSON: nil,
                lastProbedAt: Self.timestamp(),
                probeNote: executable != nil ? "CLI binary found on PATH." : "CLI binary not found on PATH."
            )
            return AIProviderProbeReport(
                providerID: config.id,
                kind: config.kind,
                execution: config.execution,
                retention: config.retention,
                billing: config.billing,
                capabilities: caps,
                securityWarning: config.securityWarning
            )
        }

        guard let parsed = try AIProviderClassifier.normalizeAndValidateBaseURL(config.baseURL) else {
            throw AIProviderError.invalidBaseURL("Provider '\(config.id)' has no valid baseURL.")
        }
        if !parsed.isLoopback && !(allowCloudAI || config.allowCloudAI) {
            throw AIProviderError.cloudOptInRequired(config.id)
        }

        var keyBytes: [UInt8]? = nil
        if let ref = config.keychainRef {
            keyBytes = try keychain.loadAIKeyBytes(accountRef: ref)
        }
        defer {
            if var bytes = keyBytes { FaberKeychainStore.zeroize(&bytes) }
        }
        let authHeaders = Self.authHeaders(kind: config.kind, keyBytes: keyBytes)
        let started = ContinuousClock.now
        let modelsPath = config.kind == .ollama
            ? "/api/tags"
            : (config.kind == .gemini ? "/v1beta/models" : Self.openAIModelsPath(baseURL: parsed.normalized))
        guard let modelsURL = URL(string: parsed.normalized + modelsPath),
              let (status, data) = Self.performHTTP(
                method: "GET",
                url: modelsURL,
                headers: authHeaders,
                body: nil,
                timeout: requestTimeoutSeconds
              ) else {
            let caps = AIProviderCapabilities(
                reachable: false,
                latencyMs: Self.elapsedMs(since: started),
                models: [],
                supportsVision: nil,
                supportsStructuredJSON: nil,
                lastProbedAt: Self.timestamp(),
                probeNote: "Endpoint unreachable or timed out."
            )
            return AIProviderProbeReport(
                providerID: config.id,
                kind: config.kind,
                execution: config.execution,
                retention: config.retention,
                billing: config.billing,
                capabilities: caps,
                securityWarning: config.securityWarning
            )
        }

        let latency = Self.elapsedMs(since: started)
        guard (200..<300).contains(status) else {
            let caps = AIProviderCapabilities(
                reachable: false,
                latencyMs: latency,
                models: [],
                supportsVision: nil,
                supportsStructuredJSON: nil,
                lastProbedAt: Self.timestamp(),
                probeNote: "Model listing returned HTTP \(status)."
            )
            return AIProviderProbeReport(
                providerID: config.id,
                kind: config.kind,
                execution: config.execution,
                retention: config.retention,
                billing: config.billing,
                capabilities: caps,
                securityWarning: config.securityWarning
            )
        }

        let models = Self.parseModelsResponse(kind: config.kind, data: data, strictOpenAIListShape: false) ?? []
        let activeModel = config.visionModel ?? config.defaultModel ?? models.first
        let jsonSupport: Bool?
        let visionSupport: Bool?
        if let model = activeModel {
            jsonSupport = probeStructuredJSON(
                kind: config.kind,
                baseURL: parsed.normalized,
                model: model,
                headers: authHeaders
            )
            visionSupport = probeVision(
                kind: config.kind,
                baseURL: parsed.normalized,
                model: model,
                headers: authHeaders
            )
        } else {
            jsonSupport = nil
            visionSupport = nil
        }

        let caps = AIProviderCapabilities(
            reachable: true,
            latencyMs: latency,
            models: models,
            supportsVision: visionSupport,
            supportsStructuredJSON: jsonSupport,
            lastProbedAt: Self.timestamp(),
            probeNote: models.isEmpty ? "Reachable; no models returned." : "Probed \(models.count) model(s) using synthetic probe."
        )
        return AIProviderProbeReport(
            providerID: config.id,
            kind: config.kind,
            execution: config.execution,
            retention: config.retention,
            billing: config.billing,
            capabilities: caps,
            securityWarning: config.securityWarning
        )
    }

    // MARK: - Synthetic Capability Probes (Zero Project Data)

    private func probeStructuredJSON(
        kind: AIProviderKind,
        baseURL: String,
        model: String,
        headers: [String: String]
    ) -> Bool? {
        let (path, payload): (String, [String: Any])
        switch kind {
        case .ollama:
            path = "/api/chat"
            payload = [
                "model": model,
                "stream": false,
                "format": "json",
                "messages": [["role": "user", "content": "Return {\"ok\":true}"]],
            ]
        case .lmstudio, .openaiCompat:
            path = Self.openAIChatPath(baseURL: baseURL)
            payload = [
                "model": model,
                "temperature": 0,
                "max_tokens": 32,
                "response_format": ["type": "json_object"],
                "messages": [["role": "user", "content": "Return {\"ok\":true}"]],
            ]
        case .anthropic:
            path = "/v1/messages"
            payload = [
                "model": model,
                "max_tokens": 32,
                "messages": [["role": "user", "content": "Return JSON object {\"ok\":true} only."]],
            ]
        case .gemini:
            path = "/v1beta/models/\(model):generateContent"
            payload = [
                "contents": [["parts": [["text": "Return {\"ok\":true}"]]]],
                "generationConfig": ["responseMimeType": "application/json"],
            ]
        case .cli:
            return nil
        }

        guard let url = URL(string: baseURL + path),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }
        var reqHeaders = headers
        reqHeaders["Content-Type"] = "application/json"
        guard let (status, data) = Self.performHTTP(
            method: "POST",
            url: url,
            headers: reqHeaders,
            body: body,
            timeout: requestTimeoutSeconds
        ) else {
            return nil
        }
        if (400..<500).contains(status) { return false }
        guard (200..<300).contains(status),
              let text = Self.extractAssistantText(kind: kind, data: data),
              let innerData = text.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let parsed = (try? JSONSerialization.jsonObject(with: innerData)) as? [String: Any] else {
            return false
        }
        return !parsed.isEmpty
    }

    private func probeVision(
        kind: AIProviderKind,
        baseURL: String,
        model: String,
        headers: [String: String]
    ) -> Bool? {
        let pngBase64 = Self.tinySyntheticPNGBase64
        let (path, payload): (String, [String: Any])
        switch kind {
        case .ollama:
            path = "/api/chat"
            payload = [
                "model": model,
                "stream": false,
                "messages": [["role": "user", "content": "Describe image briefly.", "images": [pngBase64]]],
            ]
        case .lmstudio, .openaiCompat:
            path = Self.openAIChatPath(baseURL: baseURL)
            payload = [
                "model": model,
                "max_tokens": 24,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "text", "text": "Acknowledge image."],
                        ["type": "image_url", "image_url": ["url": "data:image/png;base64,\(pngBase64)"]],
                    ],
                ]],
            ]
        case .anthropic:
            path = "/v1/messages"
            payload = [
                "model": model,
                "max_tokens": 24,
                "messages": [[
                    "role": "user",
                    "content": [
                        ["type": "text", "text": "Acknowledge image."],
                        ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": pngBase64]],
                    ],
                ]],
            ]
        case .gemini:
            path = "/v1beta/models/\(model):generateContent"
            payload = [
                "contents": [[
                    "parts": [
                        ["text": "Acknowledge image."],
                        ["inline_data": ["mime_type": "image/png", "data": pngBase64]],
                    ],
                ]],
            ]
        case .cli:
            return nil
        }

        guard let url = URL(string: baseURL + path),
              let body = try? JSONSerialization.data(withJSONObject: payload) else {
            return nil
        }
        var reqHeaders = headers
        reqHeaders["Content-Type"] = "application/json"
        guard let (status, data) = Self.performHTTP(
            method: "POST",
            url: url,
            headers: reqHeaders,
            body: body,
            timeout: requestTimeoutSeconds
        ) else {
            return nil
        }
        if (400..<500).contains(status) { return false }
        guard (200..<300).contains(status) else { return nil }
        return Self.extractAssistantText(kind: kind, data: data)?.isEmpty == false
    }

    // Valid 1x1 transparent PNG used purely for synthetic vision modality probes (never real user imagery).
    static let tinySyntheticPNGBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="

    // MARK: - Helpers

    private static func authHeaders(kind: AIProviderKind, keyBytes: [UInt8]?) -> [String: String] {
        guard let keyBytes, !keyBytes.isEmpty else { return [:] }
        let value = String(decoding: keyBytes, as: UTF8.self)
        switch kind {
        case .anthropic:
            return ["x-api-key": value, "anthropic-version": "2023-06-01"]
        case .gemini:
            return ["x-goog-api-key": value]
        case .ollama, .lmstudio, .openaiCompat:
            return ["Authorization": "Bearer \(value)"]
        case .cli:
            return [:]
        }
    }

    private static func openAIModelsPath(baseURL: String) -> String {
        baseURL.hasSuffix("/v1") ? "/models" : "/v1/models"
    }

    private static func openAIChatPath(baseURL: String) -> String {
        baseURL.hasSuffix("/v1") ? "/chat/completions" : "/v1/chat/completions"
    }

    static func parseModelsResponse(
        kind: AIProviderKind,
        data: Data,
        strictOpenAIListShape: Bool
    ) -> [String]? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        switch kind {
        case .ollama:
            guard let models = obj["models"] as? [[String: Any]] else { return nil }
            return models.compactMap { $0["name"] as? String }.sorted()
        case .lmstudio, .openaiCompat, .anthropic:
            guard let list = obj["data"] as? [[String: Any]] else { return nil }
            if strictOpenAIListShape {
                let objectTag = (obj["object"] as? String)?.lowercased()
                let hasModelIDs = list.allSatisfy { $0["id"] is String }
                guard objectTag == "list" || (!list.isEmpty && hasModelIDs) else { return nil }
            }
            return list.compactMap { $0["id"] as? String }.sorted()
        case .gemini:
            guard let list = obj["models"] as? [[String: Any]] else { return nil }
            return list.compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }.sorted()
        case .cli:
            return []
        }
    }

    private static func extractAssistantText(kind: AIProviderKind, data: Data) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        switch kind {
        case .ollama:
            if let message = obj["message"] as? [String: Any] {
                return message["content"] as? String
            }
            return obj["response"] as? String
        case .lmstudio, .openaiCompat:
            if let choices = obj["choices"] as? [[String: Any]],
               let first = choices.first,
               let message = first["message"] as? [String: Any] {
                return message["content"] as? String
            }
            return nil
        case .anthropic:
            if let content = obj["content"] as? [[String: Any]],
               let first = content.first {
                return first["text"] as? String
            }
            return nil
        case .gemini:
            if let candidates = obj["candidates"] as? [[String: Any]],
               let content = candidates.first?["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                return parts.first?["text"] as? String
            }
            return nil
        case .cli:
            return nil
        }
    }

    private static func findExecutable(named name: String, searchPath: String?) -> String? {
        guard !name.isEmpty, !name.contains("/"), !name.contains("..") else { return nil }
        let pathEnv = searchPath ?? ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        let fm = FileManager.default
        for dir in pathEnv.split(separator: ":") {
            let candidate = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private static func performHTTP(
        method: String,
        url: URL,
        headers: [String: String],
        body: Data?,
        timeout: TimeInterval
    ) -> (Int, Data)? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout + 0.5
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config)
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var result: (Int, Data)? }
        let box = Box()
        let task = session.dataTask(with: request) { data, response, error in
            defer { sem.signal() }
            guard error == nil, let http = response as? HTTPURLResponse else { return }
            box.result = (http.statusCode, data ?? Data())
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 0.5) != .success {
            task.cancel()
        }
        session.invalidateAndCancel()
        return box.result
    }

    private static func elapsedMs(since start: ContinuousClock.Instant) -> Int {
        let d = start.duration(to: .now)
        return max(0, Int(d.components.seconds * 1000) + Int(d.components.attoseconds / 1_000_000_000_000_000))
    }

    private static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}

// MARK: - High-Level Service Facade

public struct AIProviderService: Sendable {
    public let store: AIProviderStore
    public let scanner: AIProviderScanner
    public let keychain: FaberKeychainStore

    public init(
        daemonRoot: URL,
        store: AIProviderStore? = nil,
        scanner: AIProviderScanner = AIProviderScanner(),
        keychain: FaberKeychainStore = FaberKeychainStore()
    ) {
        self.store = store ?? AIProviderStore(fileURL: AIProviderStore.defaultURL(daemonRoot: daemonRoot))
        self.scanner = scanner
        self.keychain = keychain
    }

    public func status() throws -> AIOnboardPayload {
        let doc = try store.load()
        return AIOnboardPayload(
            action: "status",
            optional: true,
            configPath: store.fileURL.path,
            configured: doc.providers,
            note: doc.providers.isEmpty
                ? "Optional — core audits, builds, doctor, and live capture work 100% offline without AI."
                : "\(doc.providers.count) optional AI provider(s) configured."
        )
    }

    public func scan() throws -> AIOnboardPayload {
        let doc = try store.load()
        let detected = scanner.scanLocal()
        return AIOnboardPayload(
            action: "scan",
            optional: true,
            configPath: store.fileURL.path,
            configured: doc.providers,
            detectedLocal: detected,
            note: detected.isEmpty
                ? "No local AI servers detected on loopback. AI remains optional."
                : "Detected \(detected.count) local AI option(s)."
        )
    }

    public func set(
        id rawID: String,
        kind rawKind: String,
        baseURL: String?,
        model: String?,
        visionModel: String? = nil,
        cliBinary: String? = nil,
        apiKey: String? = nil,
        allowCloudAI: Bool = false
    ) throws -> AIOnboardPayload {
        let id = try AIProviderClassifier.validateProviderID(rawID)
        guard let kind = AIProviderKind(rawValue: rawKind.lowercased()) else {
            throw AIProviderError.invalidKind(rawKind)
        }
        let classification = try AIProviderClassifier.classify(
            kind: kind,
            baseURL: baseURL,
            allowCloudAI: allowCloudAI,
            providerID: id
        )

        var doc = try store.load()
        let existing = doc.providers.first { $0.id == id }
        var keychainRef = existing?.keychainRef
        var forbiddenSecrets: [String] = []
        if let apiKey, !apiKey.isEmpty {
            let ref = try FaberKeychainStore.aiAccountRef(providerID: id)
            try keychain.saveAIKey(apiKey, accountRef: ref)
            keychainRef = ref
            forbiddenSecrets.append(apiKey)
        }

        let resolvedCLIBinary: String? = (kind == .cli)
            ? (cliBinary ?? existing?.cliBinary)
            : nil
        let entry = AIProviderConfig(
            id: id,
            kind: kind,
            baseURL: classification.normalizedBaseURL,
            defaultModel: model ?? existing?.defaultModel,
            visionModel: visionModel ?? existing?.visionModel,
            cliBinary: resolvedCLIBinary,
            keychainRef: keychainRef,
            execution: classification.execution,
            transport: classification.transport,
            retention: classification.retention,
            billing: classification.billing,
            allowCloudAI: classification.execution == .cloudAPI ? allowCloudAI : false,
            capabilities: existing?.capabilities,
            securityWarning: classification.securityWarning,
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )
        if let idx = doc.providers.firstIndex(where: { $0.id == id }) {
            doc.providers[idx] = entry
        } else {
            doc.providers.append(entry)
            doc.providers.sort { $0.id < $1.id }
        }
        try store.save(doc, forbiddenSecrets: forbiddenSecrets)
        return AIOnboardPayload(
            action: "set",
            optional: true,
            configPath: store.fileURL.path,
            configured: doc.providers,
            note: "Saved AI provider '\(id)' (\(entry.execution.rawValue), \(entry.retention.rawValue), \(entry.billing.rawValue))."
        )
    }

    public func probe(providerID rawID: String?, allowCloudAI: Bool = false) throws -> AIOnboardPayload {
        var doc = try store.load()
        guard let targetID = rawID.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }), !targetID.isEmpty else {
            let detected = scanner.scanLocal()
            guard let first = doc.providers.first else {
                return AIOnboardPayload(
                    action: "probe",
                    optional: true,
                    configPath: store.fileURL.path,
                    configured: [],
                    detectedLocal: detected,
                    note: "No configured AI provider specified. Pass --provider <id> to probe."
                )
            }
            return try probe(providerID: first.id, allowCloudAI: allowCloudAI)
        }

        guard let idx = doc.providers.firstIndex(where: { $0.id == targetID }) else {
            throw AIProviderError.providerNotFound(targetID)
        }
        let report = try scanner.probe(
            config: doc.providers[idx],
            allowCloudAI: allowCloudAI,
            keychain: keychain
        )
        doc.providers[idx].capabilities = report.capabilities
        doc.providers[idx].updatedAt = ISO8601DateFormatter().string(from: Date())
        try store.save(doc)
        return AIOnboardPayload(
            action: "probe",
            optional: true,
            configPath: store.fileURL.path,
            configured: doc.providers,
            probe: report,
            note: report.capabilities.reachable
                ? "Probed '\(targetID)': reachable (\(report.capabilities.models.count) model(s), vision=\(report.capabilities.supportsVision.map(String.init) ?? "unknown"), json=\(report.capabilities.supportsStructuredJSON.map(String.init) ?? "unknown"))."
                : "Probed '\(targetID)': unreachable (\(report.capabilities.probeNote ?? "unknown"))."
        )
    }

    public func remove(providerID rawID: String) throws -> AIOnboardPayload {
        let id = try AIProviderClassifier.validateProviderID(rawID)
        var doc = try store.load()
        guard let idx = doc.providers.firstIndex(where: { $0.id == id }) else {
            throw AIProviderError.providerNotFound(id)
        }
        let removed = doc.providers.remove(at: idx)
        if let ref = removed.keychainRef {
            try? keychain.deleteAIKey(accountRef: ref)
        }
        try store.save(doc)
        return AIOnboardPayload(
            action: "remove",
            optional: true,
            configPath: store.fileURL.path,
            configured: doc.providers,
            removedProviderID: id,
            note: "Removed AI provider '\(id)' and deleted any associated Keychain secret."
        )
    }
}
