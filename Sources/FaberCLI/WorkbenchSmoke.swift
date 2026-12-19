import FaberRust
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
        let nextAction: String?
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
        let planned = try? run(id: id, url: URL(fileURLWithPath: path).standardizedFileURL, steps: &steps)
        let methods: [String: UInt8] = ["manifest": 1, "session.list": 2, "session.start": 3,
                                        "media.subscribe": 4, "target.set": 5, "media.preview": 6,
                                        "inspect": 7, "route.observed": 8, "audit.run": 9, "session.stop": 10]
        let evidence = steps.map { step in
            let route = step.routeId.map { planned?.routes[$0] ?? Int.max } ?? 0
            return FaberSmokeEvidence(method: methods[step.method] ?? 0, ok: step.ok, route: route)
        }
        let ok = faber_smoke_trace_v1(evidence, evidence.count, planned?.routes.count ?? 0, planned?.web ?? false)
        let report = Report(targetId: id, ok: ok, steps: steps)
        return CLIOutput(stdout: try CLIRunner.encodeJSON(report) + "\n", stderr: "", exitCode: ok ? 0 : 3)
    }

    private func run(id: String, url: URL, steps: inout [Step]) throws -> (routes: [String: Int], web: Bool) {
        var route: String?
        var sequence = InteractionPolicy.Route()
        func record(_ method: String, _ ok: Bool, _ detail: String) {
            let action: InteractionPolicy.Route.Action?
            switch method {
            case "session.start", "target.set":
                sequence = InteractionPolicy.Route()
                action = .launch
            case "media.preview": action = .capture
            case "inspect": action = .inspect
            default: action = nil
            }
            // Keep collecting diagnostics after a failure. A later successful
            // inspection cannot substitute for a missing capture.
            let next = action.flatMap { sequence.advance(ok ? $0 : .fail) }
            let invalid = ok && action != nil && next == nil
            steps.append(Step(method: method, routeId: route, ok: ok && !invalid,
                              detail: invalid ? "Out-of-order observation. " + detail : detail,
                              nextAction: next.map { String(describing: $0) }))
        }
        func perform<T>(_ method: String, _ body: () throws -> T) throws -> T {
            do { return try body() }
            catch {
                if let e = error as? JSONRPCError { record(method, false, "\(e.code) \(e.message)") }
                else { record(method, false, error.localizedDescription) }
                throw error
            }
        }

        let requests = try perform("manifest") {
            let manifest = try FaberManifest.load(from: url)
            guard let focused = WorkbenchWorkflow.RequestScope.focus.targets(focused: id).first else {
                throw SmokeFailure("No focused target")
            }
            let requests = try WorkbenchRequests(manifest: manifest, id: focused, path: url.path)
            guard !requests.routes.isEmpty else { throw SmokeFailure("No declared routes for \(id)") }
            record("manifest", true, "\(requests.routes.count) routes")
            return requests
        }
        let target = requests.target
        let routes = requests.routes
        struct Existing: Decodable { let session, targetId: String }
        struct Sessions: Decodable { let sessions: [Existing] }
        let existing = try perform("session.list") {
            let list = try rpc("session.list", .object([:]), 15).decode(Sessions.self).sessions
            guard !list.contains(where: { $0.targetId == id }) else { throw SmokeFailure("Target already in use") }
            record("session.list", true, "Target idle")
            return Set(list.map(\.session))
        }
        let reply = try perform("session.start") {
            let value = try rpc("session.start", requests.start.params, requests.start.timeout)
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
                    guard let source = CGImageSourceCreateWithData(frame.payload as CFData, nil),
                          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                          faber_media_frame_v1(h.generation == epoch, h.sessionHash == MediaFrameHeader.sessionHash(session),
                            CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
                            image.width == h.width, image.height == h.height) else {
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
                let status = faber_smoke_observe_v1(obs.session == session, obs.epoch == epoch,
                                                    obs.platform == target.platform, obs.isGradable,
                                                    obs.frame.captureKind == .sampledPreview)
                guard status != 0 else {
                    throw SmokeFailure("Inspection does not match session, platform or epoch \(epoch)")
                }
                record("inspect", status == 1,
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
                let blockers = receipt.findings.filter(\.isBlocking).prefix(5).map { finding in
                    [finding.ruleId, finding.ref].compactMap { $0 }.joined(separator: " ")
                }.joined(separator: ", ")
                record("audit.run", receipt.platform == target.platform && receipt.status == .pass && receipt.exitCode == 0,
                       "\(receipt.status.rawValue) findings=\(receipt.findings.count) \(receipt.skipReason ?? blockers)")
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
                let change = try requests.change(session: session, route: key)
                let response = try rpc("target.set", change.params, change.timeout)
                guard let result = try response.decode(Envelope.self).resultsBySession[session], result.epoch > epoch else {
                    throw SmokeFailure("Missing or stale target result")
                }
                let unverified = result.unverifiedSettings ?? []
                let digest = Array(result.frameSha256.utf8)
                let previous = routeFrames[result.frameSha256.lowercased()]
                let confirmed = faber_smoke_confirm_v1(!existing.contains(session), result.epoch > epoch,
                                                       result.status == "settled", unverified.isEmpty,
                                                       faber_smoke_digest_v1(digest, digest.count),
                                                       previous == nil || previous.flatMap { routes[$0]?.open } == binding.open)
                record("target.set", confirmed,
                       "\(result.status) epoch=\(result.epoch) frame=\(result.frameSha256) unverified=\(unverified)")
                return result
            }
            guard let result else { continue }
            if let previous = routeFrames[result.frameSha256.lowercased()], routes[previous]?.open != binding.open {
                record("route.frame", false, "Identical frame for distinct destinations: \(previous) and \(key)")
            } else {
                routeFrames[result.frameSha256.lowercased()] = key
            }
            epoch = result.epoch
            check()
        }
        let identities = Dictionary(uniqueKeysWithValues: routes.keys.sorted().enumerated().map { ($1, $0 + 1) })
        return (identities, target.platform == .web)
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
            return faber_url_proof_v1(true, digest == WebDriver.urlDigest(url), false, false)
        }
        // W3C reports the full URL. A legacy path alone cannot verify origin or query.
        guard let observed = observation.routeObserved, var actual = URLComponents(string: observed),
              actual.host != nil else { return false }
        if actual.path.isEmpty { actual.path = "/" }
        return faber_url_proof_v1(false, false, actual.host != nil, actual.string == url)
    }
}
