import Darwin
import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberRuntime

@Suite("P2c AI Providers, FaberKeychainStore & P2d LoopbackServeManager (#3002)")
struct AIProvidersAndServeTests {
    private func makeTempDir(prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // Minimal loopback mock HTTP server for testing Ollama / OpenAI-compatible scan & probe headlessly.
    private final class MockLoopbackHTTPServer: Sendable {
        let port: Int
        private let listenFD: Int32
        private let stopped = Mutex(false)
        private let requestCount = Mutex(0)
        private let lastAuthHeader = Mutex<String?>(nil)
        private let queue = DispatchQueue(label: "faber.test.mock-ai", attributes: .concurrent)
        private let handler: @Sendable (String, String, String) -> (Int, String)

        init(handler: @escaping @Sendable (String, String, String) -> (Int, String)) throws {
            self.handler = handler
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            var reuse: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = 0
            addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard ok == 0, Darwin.listen(fd, 16) == 0 else {
                Darwin.close(fd)
                throw POSIXError(.EADDRINUSE)
            }
            var bound = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &bound) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    getsockname(fd, $0, &len)
                }
            }
            self.listenFD = fd
            self.port = Int(UInt16(bigEndian: bound.sin_port))
            start()
        }

        deinit { stop() }

        var count: Int { requestCount.withLock { $0 } }
        var authHeader: String? { lastAuthHeader.withLock { $0 } }

        func stop() {
            let shouldClose = stopped.withLock { flag -> Bool in
                if flag { return false }
                flag = true
                return true
            }
            guard shouldClose else { return }
            _ = Darwin.shutdown(listenFD, SHUT_RDWR)
            _ = Darwin.close(listenFD)
        }

        private func start() {
            let fd = listenFD
            let handler = self.handler
            queue.async { [weak self] in
                while let self, !self.stopped.withLock({ $0 }) {
                    var addr = sockaddr_storage()
                    var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
                    let client = withUnsafeMutablePointer(to: &addr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.accept(fd, $0, &len)
                        }
                    }
                    if client < 0 { break }
                    var noSig: Int32 = 1
                    _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSig, socklen_t(MemoryLayout<Int32>.size))
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 8192)
                    let n = Darwin.recv(client, &buf, buf.count, 0)
                    if n > 0 { data.append(contentsOf: buf[0..<n]) }
                    let text = String(decoding: data, as: UTF8.self)
                    let sections = text.components(separatedBy: "\r\n\r\n")
                    let headerLines = sections.first?.components(separatedBy: "\r\n") ?? []
                    let requestLine = headerLines.first?.split(separator: " ") ?? []
                    let method = requestLine.count > 0 ? String(requestLine[0]) : "GET"
                    let path = requestLine.count > 1 ? String(requestLine[1]) : "/"
                    let body = sections.count > 1 ? sections.dropFirst().joined(separator: "\r\n\r\n") : ""
                    if let auth = headerLines.first(where: { $0.lowercased().hasPrefix("authorization:") }) {
                        self.lastAuthHeader.withLock { $0 = auth }
                    }
                    self.requestCount.withLock { $0 += 1 }
                    let (status, responseBody) = handler(method, path, body)
                    let respData = Data(responseBody.utf8)
                    let statusText = status == 200 ? "OK" : "Error"
                    let hdr = "HTTP/1.1 \(status) \(statusText)\r\nContent-Type: application/json\r\nContent-Length: \(respData.count)\r\nConnection: close\r\n\r\n"
                    let out = Data(hdr.utf8) + respData
                    out.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var sent = 0
                        while sent < raw.count {
                            let w = Darwin.send(client, base.advanced(by: sent), raw.count - sent, 0)
                            if w <= 0 { break }
                            sent += w
                        }
                    }
                    Darwin.close(client)
                }
            }
        }
    }

    // MARK: - P2c: FaberKeychainStore & Zero Plaintext Leaks

    @Test("FaberKeychainStore stores AI keys strictly in backend and zeroes buffers with zero plaintext in ai-providers.json")
    func keychainIsolationAndZeroPlaintextLeak() throws {
        let tmp = try makeTempDir(prefix: "faber-ai-kc")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let backend = InMemoryFaberKeychainBackend()
        let keychain = FaberKeychainStore(backend: backend)
        let configURL = tmp.appendingPathComponent(".config/faber/ai-providers.json")
        let store = AIProviderStore(fileURL: configURL)
        let service = AIProviderService(daemonRoot: tmp.appendingPathComponent(".faber"), store: store, keychain: keychain)

        let syntheticKey = ["sk", "syntheticKey9988776655443322"].joined(separator: "-")
        let result = try service.set(
            id: "cloud-test",
            kind: "anthropic",
            baseURL: nil,
            model: "claude-sonnet-4-6",
            apiKey: syntheticKey,
            allowCloudAI: true
        )
        #expect(result.configured.count == 1)
        let entry = result.configured[0]
        #expect(entry.execution == .cloudAPI)
        #expect(entry.retention == .vendorAPI)
        #expect(entry.billing == .meteredAPIKey)
        #expect(entry.transport == .httpsTLS)
        #expect(entry.keychainRef == "ai.cloud-test")
        #expect(backend.storedAccounts(for: FaberKeychainStore.aiServiceName) == ["ai.cloud-test"])

        // File must be 0600 and contain zero secret bytes.
        let attrs = try FileManager.default.attributesOfItem(atPath: configURL.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let diskText = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!diskText.contains(syntheticKey))
        #expect(diskText.contains("\"keychainRef\" : \"ai.cloud-test\""))

        // Attempting to write raw secret material into ai-providers.json fails closed.
        let badDoc = AIProvidersDocument(providers: [
            AIProviderConfig(
                id: "leak",
                kind: .ollama,
                baseURL: "http://127.0.0.1:11434",
                defaultModel: syntheticKey,
                execution: .localSelfHosted,
                transport: .loopbackHTTP,
                retention: .localOnly,
                billing: .freeLocal
            )
        ])
        #expect(throws: AIProviderError.secretLeakDetected) {
            try store.save(badDoc)
        }

        // Remove deletes both JSON config and Keychain secret.
        let removed = try service.remove(providerID: "cloud-test")
        #expect(removed.configured.isEmpty)
        #expect(backend.storedAccounts(for: FaberKeychainStore.aiServiceName).isEmpty)

        // Zeroize wipes byte buffer.
        var buffer = Array("ephemeral-secret".utf8)
        FaberKeychainStore.zeroize(&buffer)
        #expect(buffer.isEmpty)
    }

    @Test("Cloud AI providers are refused without explicit --allow-cloud-ai opt-in and make zero network calls")
    func cloudOptInGateRefusal() throws {
        let tmp = try makeTempDir(prefix: "faber-ai-optin")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let backend = InMemoryFaberKeychainBackend()
        let keychain = FaberKeychainStore(backend: backend)
        let service = AIProviderService(
            daemonRoot: tmp.appendingPathComponent(".faber"),
            store: AIProviderStore(fileURL: tmp.appendingPathComponent("ai-providers.json")),
            keychain: keychain
        )

        #expect(throws: AIProviderError.cloudOptInRequired("my-anthropic")) {
            _ = try service.set(id: "my-anthropic", kind: "anthropic", baseURL: nil, model: "m", allowCloudAI: false)
        }
        #expect(throws: AIProviderError.cloudOptInRequired("remote-oai")) {
            _ = try service.set(id: "remote-oai", kind: "openai_compat", baseURL: "https://api.example.com", model: "m", allowCloudAI: false)
        }
        // Probe must also refuse un-opted cloud config before making any HTTP request.
        let cloudConfig = AIProviderConfig(
            id: "unopted-cloud",
            kind: .anthropic,
            baseURL: "https://api.example.com",
            defaultModel: "m",
            execution: .cloudAPI,
            transport: .httpsTLS,
            retention: .vendorAPI,
            billing: .meteredAPIKey,
            allowCloudAI: false
        )
        #expect(throws: AIProviderError.cloudOptInRequired("unopted-cloud")) {
            _ = try AIProviderScanner().probe(config: cloudConfig, allowCloudAI: false, keychain: keychain)
        }

        // Plaintext remote HTTP warns explicitly when opted in.
        let warnRes = try service.set(
            id: "remote-http",
            kind: "openai_compat",
            baseURL: "http://ai.example.com:8000",
            model: "m",
            allowCloudAI: true
        )
        #expect(warnRes.configured[0].transport == .plaintextRemoteHTTP)
        #expect(warnRes.configured[0].securityWarning?.contains("unencrypted") == true)
    }

    @Test("Local AI scan and capability probe verify Ollama, OpenAI-compat, vision, JSON, and CLI binary existence")
    func localScanAndCapabilityProbe() throws {
        let ollama = try MockLoopbackHTTPServer { method, path, body in
            if method == "GET" && path == "/api/tags" {
                return (200, #"{"models":[{"name":"llava:13b"},{"name":"qwen2.5:7b"}]}"#)
            }
            if method == "POST" && path == "/api/chat" {
                if body.contains("\"images\"") {
                    return (200, #"{"message":{"content":"seen image"}}"#)
                }
                return (200, #"{"message":{"content":"{\"ok\":true}"}}"#)
            }
            return (404, "{}")
        }
        defer { ollama.stop() }

        let oai = try MockLoopbackHTTPServer { method, path, body in
            if method == "GET" && path == "/v1/models" {
                return (200, #"{"object":"list","data":[{"id":"mlx-vision-1"}]}"#)
            }
            if method == "POST" && path == "/v1/chat/completions" {
                if body.contains("image_url") {
                    return (200, #"{"choices":[{"message":{"content":"image ok"}}]}"#)
                }
                return (200, #"{"choices":[{"message":{"content":"{\"ok\":true}"}}]}"#)
            }
            return (404, "{}")
        }
        defer { oai.stop() }

        // Non-AI loopback server returning {"data":["not-a-model"]} must be ignored under strict OpenAI list check.
        let decoy = try MockLoopbackHTTPServer { _, _, _ in
            (200, #"{"data":["random"]}"#)
        }
        defer { decoy.stop() }

        let binDir = try makeTempDir(prefix: "faber-ai-bin")
        defer { try? FileManager.default.removeItem(at: binDir) }
        let fakeCLI = binDir.appendingPathComponent("codex")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeCLI)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeCLI.path)

        let scanner = AIProviderScanner(
            endpoints: [
                LocalAIEndpointCandidate(id: "ollama", kind: .ollama, baseURL: "http://127.0.0.1:\(ollama.port)"),
                LocalAIEndpointCandidate(id: "mlx", kind: .openaiCompat, baseURL: "http://127.0.0.1:\(oai.port)", strictOpenAIListShape: true),
                LocalAIEndpointCandidate(id: "decoy", kind: .openaiCompat, baseURL: "http://127.0.0.1:\(decoy.port)", strictOpenAIListShape: true),
            ],
            cliBinaries: ["codex", "missing-cli"],
            searchPathOverride: binDir.path,
            requestTimeoutSeconds: 2.0
        )

        let discovered = scanner.scanLocal()
        let ids = discovered.map(\.id)
        #expect(ids == ["cli-codex", "mlx", "ollama"])
        #expect(discovered.first(where: { $0.id == "ollama" })?.models == ["llava:13b", "qwen2.5:7b"])
        #expect(discovered.first(where: { $0.id == "mlx" })?.models == ["mlx-vision-1"])
        #expect(discovered.first(where: { $0.id == "cli-codex" })?.billing == .existingSubscriptionCLI)

        // Probe Ollama vision + structured JSON.
        let ollamaConfig = AIProviderConfig(
            id: "ollama",
            kind: .ollama,
            baseURL: "http://127.0.0.1:\(ollama.port)",
            defaultModel: "llava:13b",
            execution: .localSelfHosted,
            transport: .loopbackHTTP,
            retention: .localOnly,
            billing: .freeLocal
        )
        let ollamaProbe = try scanner.probe(config: ollamaConfig, keychain: FaberKeychainStore(backend: InMemoryFaberKeychainBackend()))
        #expect(ollamaProbe.capabilities.reachable == true)
        #expect(ollamaProbe.capabilities.supportsVision == true)
        #expect(ollamaProbe.capabilities.supportsStructuredJSON == true)
        #expect(ollamaProbe.capabilities.models == ["llava:13b", "qwen2.5:7b"])

        // Probe OpenAI-compatible server using Keychain bearer token.
        let kc = FaberKeychainStore(backend: InMemoryFaberKeychainBackend())
        let ref = try FaberKeychainStore.aiAccountRef(providerID: "mlx")
        let synthToken = ["tok", "localLoopback998877"].joined(separator: "_")
        try kc.saveAIKey(synthToken, accountRef: ref)
        let oaiConfig = AIProviderConfig(
            id: "mlx",
            kind: .openaiCompat,
            baseURL: "http://127.0.0.1:\(oai.port)",
            defaultModel: "mlx-vision-1",
            keychainRef: ref,
            execution: .localSelfHosted,
            transport: .loopbackHTTP,
            retention: .localOnly,
            billing: .freeLocal
        )
        let oaiProbe = try scanner.probe(config: oaiConfig, keychain: kc)
        #expect(oaiProbe.capabilities.reachable == true)
        #expect(oaiProbe.capabilities.supportsVision == true)
        #expect(oaiProbe.capabilities.supportsStructuredJSON == true)
        #expect(oai.authHeader?.contains(synthToken) == true)
    }

    // MARK: - P2d: LoopbackServeManager

    @Test("LoopbackServeManager serves static dist strictly on 127.0.0.1, rejects traversal, and tears down cleanly")
    func staticLoopbackServerLifecycle() async throws {
        let repo = try makeTempDir(prefix: "faber-serve-static")
        defer { try? FileManager.default.removeItem(at: repo) }
        let dist = repo.appendingPathComponent("web/dist", isDirectory: true)
        try FileManager.default.createDirectory(at: dist, withIntermediateDirectories: true)
        try Data("<!doctype html><title>Static</title>".utf8).write(to: dist.appendingPathComponent("index.html"))
        try Data("secret".utf8).write(to: repo.appendingPathComponent("secret.txt"))

        let manager = LoopbackServeManager()
        defer { manager.stopAll() }

        let serve = FaberManifest.Serve(argv: [FaberManifest.Serve.staticSentinel, "web/dist"], stopOnClose: true)
        let handle = try manager.start(targetID: "web", serve: serve, repoRoot: repo, preferredPort: 0)
        #expect(handle.isStatic == true)
        #expect(handle.host == "127.0.0.1")
        #expect(handle.port > 0)

        let (indexData, indexResp) = try await URLSession.shared.data(from: URL(string: "\(handle.url)/")!)
        #expect((indexResp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: indexData, as: UTF8.self).contains("<title>Static</title>"))

        // SPA fallback serves index.html for extensionless route.
        let (routeData, routeResp) = try await URLSession.shared.data(from: URL(string: "\(handle.url)/settings")!)
        #expect((routeResp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: routeData, as: UTF8.self).contains("<title>Static</title>"))

        // Path traversal is rejected.
        let (_, badResp) = try await URLSession.shared.data(from: URL(string: "\(handle.url)/..%2Fsecret.txt")!)
        #expect((badResp as? HTTPURLResponse)?.statusCode == 403)

        // Unsafe directory escape rejected before binding.
        let badServe = FaberManifest.Serve(argv: [FaberManifest.Serve.staticSentinel, "../outside"])
        #expect(throws: LoopbackServeError.self) {
            _ = try manager.start(targetID: "bad", serve: badServe, repoRoot: repo)
        }

        manager.stop(targetID: "web")
        #expect(manager.activeHandles().isEmpty)
    }

    @Test("LoopbackServeManager manages argv subprocess lifecycle and terminates PID cleanly")
    func subprocessLoopbackServerTeardown() throws {
        let repo = try makeTempDir(prefix: "faber-serve-proc")
        defer { try? FileManager.default.removeItem(at: repo) }
        try Data("ok".utf8).write(to: repo.appendingPathComponent("index.html"))

        // Reserve an ephemeral port then release before launching python3 http.server.
        let probe = try MockLoopbackHTTPServer { _, _, _ in (200, "{}") }
        let port = probe.port
        probe.stop()

        let manager = LoopbackServeManager()
        let serve = FaberManifest.Serve(
            argv: ["/usr/bin/python3", "-m", "http.server", "\(port)", "--bind", "127.0.0.1"],
            readyUrl: "http://127.0.0.1:\(port)/",
            startupTimeoutMs: 5000,
            stopOnClose: true
        )
        let handle = try manager.start(targetID: "web-proc", serve: serve, repoRoot: repo)
        let pid = try #require(handle.pid)
        #expect(handle.isStatic == false)
        #expect(kill(pid, 0) == 0)

        manager.stopAll()
        #expect(manager.activeHandles().isEmpty)
        Thread.sleep(forTimeInterval: 0.1)
        #expect(kill(pid, 0) != 0)
    }
}
