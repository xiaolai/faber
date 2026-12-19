import FaberCore
import FaberDaemonCore
import FaberRuntime
import FaberProtocol
import Foundation
import ImageIO

protocol SmokePreview {
    func frame(epoch: UInt64) throws -> MediaFrame
    func close() throws
}

private struct SmokeFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

// Keep draining the same socket while RPCs run. A stalled or reset stream must
// fail the check even if a cached keyframe was delivered at subscription time.
private final class PreviewReader: SmokePreview, @unchecked Sendable {
    private let stream: MediaStream
    private let condition = NSCondition()
    private var latest: MediaFrame?
    private var failure: Error?

    init(_ stream: MediaStream) {
        self.stream = stream
        DispatchQueue.global(qos: .utility).async { [self] in
            do {
                while true {
                    let next = try stream.readFrame()
                    condition.withLock {
                        latest = next
                        condition.broadcast()
                    }
                }
            } catch {
                condition.withLock {
                    failure = error
                    condition.broadcast()
                }
            }
        }
    }

    func frame(epoch: UInt64) throws -> MediaFrame {
        let deadline = Date().addingTimeInterval(15)
        condition.lock()
        defer { condition.unlock() }
        while true {
            if let failure { throw failure }
            if let latest, latest.header.generation >= epoch { return latest }
            guard condition.wait(until: deadline) else { throw SmokeFailure("No preview frame for epoch \(epoch)") }
        }
    }

    func close() throws {
        defer { stream.close() }
        if let error = condition.withLock({ failure }) { throw error }
    }
}

struct WorkbenchSmoke {
    struct Step: Codable {
        let method: String
        let routeId: String?
        let ok: Bool
        let detail: String
    }

    struct Report: Codable {
        let targetId: String
        let ok: Bool
        let steps: [Step]
    }

    let rpc: (String, JSONValue, TimeInterval) throws -> JSONValue
    let subscribe: (String) throws -> any SmokePreview

    static var live: Self {
        let client = FaberDaemonClient.forEnvironment()
        return Self(rpc: { try client.call($0, params: $1, autoLaunch: false, timeout: $2) },
                    subscribe: { PreviewReader(try client.subscribe(session: $0, codecPref: "jpeg", maxFps: 30)) })
    }

    func output(id: String, path: String) throws -> CLIOutput {
        var steps: [Step] = []
        try? run(id: id, url: URL(fileURLWithPath: path).standardizedFileURL, steps: &steps)
        let ok = steps.last?.method == "session.stop" && steps.allSatisfy(\.ok)
        let report = Report(targetId: id, ok: ok, steps: steps)
        return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: ok ? 0 : 3)
    }

    private func run(id: String, url: URL, steps: inout [Step]) throws {
        var route: String?
        func record(_ method: String, _ ok: Bool, _ detail: String) {
            steps.append(Step(method: method, routeId: route, ok: ok, detail: detail))
        }
        func perform<T>(_ method: String, _ body: () throws -> T) throws -> T {
            do { return try body() }
            catch {
                if let e = error as? JSONRPCError { record(method, false, "\(e.code) \(e.message)") }
                else { record(method, false, error.localizedDescription) }
                throw error
            }
        }

        let (target, routes, start, defaults) = try perform("manifest") {
            let manifest = try FaberManifest.load(from: url)
            guard let target = manifest.targets[id] else { throw SmokeFailure("Unknown target \(id)") }
            let routes = manifest.routes.compactMapValues { $0.targets[id] }
            guard !routes.isEmpty else { throw SmokeFailure("No declared routes for \(id)") }
            let policy = ProjectTargetPolicy(platform: target.platform, posture: target.posture,
                                             profiled: target.desktop != nil, foldableFlow: manifest.hasFoldableFlow)
            var params: [String: JSONValue] = [
                "targetId": .string(id), "platform": .string(target.platform.rawValue),
                "manifestPath": .string(url.path), "viewport": try JSONValue(encoding: target.viewport ?? policy.defaultViewport)
            ]
            params["posture"] = target.posture.map { .string($0.rawValue) }
            if let desktop = target.desktop { params["device"] = .string(desktop.defaultDevice) }
            else { params[target.platform == .web ? "baseURL" : "bundleId"] = target.app.map(JSONValue.string) }
            record("manifest", true, "\(routes.count) routes")
            // WorkbenchDaemonCoordinator.applyScenarioToScope on a focused target.
            var defaults: [String: JSONValue] = ["theme": .string("light"), "scope": .string("single")]
            if target.desktop != nil {
                defaults["viewport"] = params["viewport"]
            } else {
                defaults["fixture"] = .string("typical")
                defaults["contrast"] = .string("normal")
                defaults["textScale"] = .number(1)
                defaults["locale"] = .string("en-US")
            }
            let scope = WorkbenchPolicy.scope(platform: target.platform, declared: policy.disclosedPostures.count)
            defaults["posture"] = WorkbenchPolicy.broadcast(scope: scope, selected: target.posture ?? .phone,
                                                           current: target.posture).map { .string($0.rawValue) }
            return (target, routes, JSONValue.object(params), defaults)
        }
        struct Existing: Decodable { let session, targetId: String }
        struct Sessions: Decodable { let sessions: [Existing] }
        let existing = try perform("session.list") {
            let list = try rpc("session.list", .object([:]), 15).decode(Sessions.self).sessions
            guard !list.contains(where: { $0.targetId == id }) else { throw SmokeFailure("Target already in use") }
            record("session.list", true, "Target idle")
            return Set(list.map(\.session))
        }
        let reply = try perform("session.start") {
            let value = try rpc("session.start", start, target.desktop == nil ? 180 : 1860)
            let identity = try value.decode(Existing.self)
            guard identity.targetId == id, !identity.session.isEmpty, !existing.contains(identity.session) else {
                throw SmokeFailure("No new session for target")
            }
            return (identity.session, value)
        }
        let session = reply.0
        let params: JSONValue = .object(["session": .string(session)])
        defer {
            route = nil
            _ = try? perform("session.stop") {
                struct Stop: Decodable { let ok: Bool }
                guard try rpc("session.stop", params, 180).decode(Stop.self).ok else { throw SmokeFailure("Stop failed") }
                record("session.stop", true, session)
            }
        }
        struct Start: Decodable { let epoch: UInt64; let platform: FaberPlatform; let status: String }
        var epoch = try perform("session.start") {
            let value = try reply.1.decode(Start.self)
            guard value.platform == target.platform, value.status == "running" else { throw SmokeFailure("Unexpected session state") }
            record("session.start", true, "\(session) epoch=\(value.epoch)")
            return value.epoch
        }
        let preview = try? perform("media.subscribe") {
            let reader = try subscribe(session)
            record("media.subscribe", true, session)
            return reader
        }
        defer {
            route = nil
            if let preview { try? perform("media.close") { try preview.close() } }
        }

        func check() {
            if let preview {
                try? perform("media.preview") {
                    let frame = try preview.frame(epoch: epoch)
                    let h = frame.header
                    guard h.generation == epoch, h.sessionHash == MediaFrameHeader.sessionHash(session),
                          let source = CGImageSourceCreateWithData(frame.payload as CFData, nil),
                          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                          CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                          image.width == h.width, image.height == h.height else {
                        throw SmokeFailure("Invalid or stale preview frame at epoch \(epoch)")
                    }
                    record("media.preview", h.captureKind != .sampledPreview,
                           "\(h.captureKind.rawValue) epoch=\(epoch) seq=\(h.seq) \(h.width)x\(h.height)")
                }
            }
            let observation = try? perform("inspect") {
                let request = try InspectRequest(session: session, epoch: epoch, interactive: false, som: false,
                                                 timeoutMs: 5000, includeURLDigest: target.platform == .web ? true : nil)
                let obs = try rpc("inspect", JSONValue(encoding: request), 30).decode(InspectObservation.self)
                guard obs.session == session, obs.platform == target.platform, obs.epoch == epoch else {
                    throw SmokeFailure("Inspection does not match session, platform or epoch \(epoch)")
                }
                record("inspect", obs.isGradable && obs.frame.captureKind != .sampledPreview,
                       "epoch=\(epoch) snapshot=\(obs.snapshot) \(obs.consistency.rawValue) \(obs.settle.rawValue) \(obs.frame.captureKind.rawValue)")
                return obs
            }
            guard let observation else { return }
            if target.platform == .web, let route, let binding = routes[route] {
                let matches = Self.matchesWebRoute(observation, app: target.app, binding: binding)
                record("route.observed", matches, matches ? "Declared URL observed" : "Missing or mismatched browser URL")
            }
            try? perform("audit.run") {
                let receipt = try rpc("audit.run", .object([
                    "platform": .string(target.platform.rawValue), "live": .bool(true), "static": .bool(false),
                    "session": .string(session), "snapshot": .string(observation.snapshot)
                ]), 90).decode(FaberProtocol.AuditReceipt.self)
                record("audit.run", receipt.platform == target.platform && receipt.status == .pass && receipt.exitCode == 0,
                       "\(receipt.status.rawValue) findings=\(receipt.findings.count) \(receipt.skipReason ?? "")")
            }
        }

        check()
        var routeFrames: [String: String] = [:]
        for (key, binding) in routes.sorted(by: { $0.key < $1.key }) {
            route = key
            struct Result: Decodable {
                let status, frameSha256: String
                let epoch: UInt64
                let unverifiedSettings: [String]?
            }
            struct Envelope: Decodable { let resultsBySession: [String: Result] }
            let result = try? perform("target.set") {
                var change = defaults
                change["session"] = .string(session)
                change["routeId"] = .string(key)
                let response = try rpc("target.set", .object(change), 180)
                guard let result = try response.decode(Envelope.self).resultsBySession[session], result.epoch > epoch else {
                    throw SmokeFailure("Missing or stale target result")
                }
                let unverified = result.unverifiedSettings ?? []
                record("target.set", result.status == "settled" && unverified.isEmpty && result.frameSha256.count == 64,
                       "\(result.status) epoch=\(result.epoch) frame=\(result.frameSha256) unverified=\(unverified)")
                return result
            }
            guard let result else { continue }
            if let previous = routeFrames[result.frameSha256], routes[previous]?.open != binding.open {
                record("route.frame", false, "Identical frame for distinct destinations: \(previous) and \(key)")
            } else {
                routeFrames[result.frameSha256] = key
            }
            epoch = result.epoch
            check()
        }
    }

    // Keep URLs, query parameters and fragments out of logs.
    private static func matchesWebRoute(_ observation: InspectObservation, app: String?, binding: FaberManifest.Binding) -> Bool {
        guard let app, var expected = URLComponents(string: WebControlPlane.join(app: app, open: binding.open)),
              expected.host != nil else { return false }
        if expected.path.isEmpty { expected.path = "/" }
        if let params = binding.fixtures?["typical"]?.queryParams, !params.isEmpty {
            expected.queryItems = (expected.queryItems ?? []) + params.sorted(by: { $0.key < $1.key }).map {
                URLQueryItem(name: $0.key, value: $0.value)
            }
        }
        guard let url = expected.string else { return false }
        if let digest = observation.observedURLSHA256 {
            return digest == WebDriver.urlDigest(url)
        }
        // W3C reports the full URL. A legacy path alone cannot verify origin or query.
        guard let observed = observation.routeObserved, var actual = URLComponents(string: observed),
              actual.host != nil else { return false }
        if actual.path.isEmpty { actual.path = "/" }
        return actual.string == url
    }
}
