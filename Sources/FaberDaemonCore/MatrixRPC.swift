import FaberRust
import FaberProtocol
import Foundation
import FaberRuntime

extension DaemonRouter {
    private struct MatrixRequest: Decodable {
        let manifestPath: String
        let targets, scenarios, routes: Set<String>?
    }

    /// The manifest describes an explicit set of cells. Filters may only narrow
    /// that set. Never start a guest or run build/install commands here; declared
    /// fixture.seed hooks run isolated before capture and fail closed.
    func matrix(
        _ value: JSONValue,
        executeSeed: (RuntimeCommandSpec, Int, String?) throws -> Int32 = ManifestHookRunner.runSeedHook
    ) throws -> JSONValue {
        let allowed = ["manifestPath", "targets", "scenarios", "routes"]
        guard case .object(let fields) = value, fields.keys.allSatisfy(allowed.contains),
              let request = try? value.decode(MatrixRequest.self),
              !request.manifestPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !request.manifestPath.utf8.contains(0) else { throw JSONRPCError.invalid() }
        let url = URL(fileURLWithPath: request.manifestPath).resolvingSymlinksInPath()
        let manifest: FaberManifest
        do { manifest = try FaberManifest.load(from: url) }
        catch { throw JSONRPCError.invalid("Could not load the matrix manifest.") }

        let selection = manifest.matrix.filter { id, cell in
            request.scenarios?.contains(id) != false && request.targets?.contains(cell.target) != false
                && request.routes?.contains(cell.route) != false
        }
        guard !selection.isEmpty, request.scenarios?.isSubset(of: selection.keys) != false,
              request.targets?.isSubset(of: selection.values.map(\.target)) != false,
              request.routes?.isSubset(of: selection.values.map(\.route)) != false else {
            throw JSONRPCError.invalid("Select declared matrix scenarios, targets and routes with matching cells.")
        }

        // Pin identities for the run. Never retarget a cell to a newly started
        // guest or another project that happens to use the same target label.
        let active = try ledger.sessions().filter { session in
            guard let path = session.manifestPath else { return false }
            return URL(fileURLWithPath: path).resolvingSymlinksInPath().path == url.path
        }
        let candidates = Dictionary(grouping: active, by: \.targetId)
        var cells: [JSONValue] = []
        var platforms = Set<String>()
        var complete = true
        for (id, scenario) in selection.sorted(by: { $0.key < $1.key }) {
            guard let target = manifest.targets[scenario.target],
                  let binding = manifest.routes[scenario.route]?.targets[scenario.target] else {
                throw JSONRPCError.invalid("Missing matrix target or route.")
            }
            platforms.insert(target.platform.rawValue)
            var cell: [String: JSONValue] = [
                "id": .string(id), "scenario": .string(id), "target": .string(scenario.target),
                "route": .string(scenario.route), "platform": .string(target.platform.rawValue)
            ]
            if let desktop = target.desktop {
                cell["desktop"] = .string(desktop.rawValue)
                cell["toolkit"] = .string(desktop.toolkit)
                cell["guest"] = .string(desktop.defaultDevice)
            }
            if let theme = scenario.theme { cell["theme"] = .string(theme.rawValue) }
            if let fixture = scenario.fixture { cell["fixture"] = .string(fixture) }

            let sessions = candidates[scenario.target] ?? []
            let fixture = scenario.fixture.flatMap { manifest.fixtures[$0]?[scenario.target] }
            let seedData = scenario.fixture.flatMap { binding.fixtures?[$0]?.seedData }
            let reason: String?
            let sessionStatus = faber_observe_matrix_session_v1(sessions.isEmpty, sessions.count > 1,
                sessions.first?.platform == target.platform, target.desktop.map { sessions.first?.device == $0.defaultDevice } ?? true)
            let settings = faber_observe_matrix_settings_v1(scenario.contrast != nil || scenario.locale != nil || scenario.textScale != nil,
                scenario.fixture != nil, fixture?.seed != nil || seedData != nil,
                fixture?.ready != nil)
            switch (sessionStatus, settings) {
            case (1, _): reason = "TARGET_OFFLINE"
            case (2, _): reason = "AMBIGUOUS_TARGET"
            case (3, _): reason = "PLATFORM_MISMATCH"
            case (4, _): reason = "DESKTOP_MISMATCH"
            case (_, 1): reason = "UNSUPPORTED_SETTINGS"
            case (_, 2):
                if let seedCommand = fixture?.seed {
                    if seedCommand.on == .target && !canRunTargetSeedLocally(for: sessions[0]) {
                        reason = "UNSUPPORTED_TARGET_SEED"
                    } else {
                        switch ManifestHookRunner.validate(
                            hook: seedCommand,
                            root: url.deletingLastPathComponent(),
                            allowTarget: true,
                            seedData: seedData
                        ) {
                        case .failure(let failure):
                            reason = failure.matrixErrorCode
                        case .success(let spec):
                            do {
                                let exitCode = try executeSeed(spec, seedCommand.timeoutMs, seedData)
                                if exitCode == 0 {
                                    cell["seedExecuted"] = .bool(true)
                                    reason = captureCell(&cell, scenario: scenario, session: sessions[0], target: target,
                                                         binding: binding, fixtureReady: fixture?.ready, seedExecuted: true)
                                } else {
                                    reason = "SEED_FAILED"
                                }
                            } catch let failure as ManifestHookRunner.HookFailure {
                                reason = failure.matrixErrorCode
                            } catch {
                                reason = "SEED_FAILED"
                            }
                        }
                    }
                } else {
                    reason = "UNSUPPORTED_FIXTURE"
                }
            default:
                reason = captureCell(&cell, scenario: scenario, session: sessions[0], target: target,
                                     binding: binding, fixtureReady: fixture?.ready)
            }
            if let reason {
                cell["error"] = .string(reason)
                cell["missingProductReason"] = .string(reason)
                complete = false
            }
            if let browserProduct = Self.inferredBrowserProduct(for: scenario.target) {
                cell["browserProduct"] = .string(browserProduct)
            }
            // Separate capture status (OBSERVED/SKIPPED) from formal A/B verification verdict.
            // matrix.run is capture-only (no Baseline A) and NEVER produces a formal PASS verdict.
            let assessed = ReviewEvidenceAvailability.assess(
                captureOnly: true, captureStatus: reason == nil ? nil : "SKIPPED",
                verdict: nil, legacy: nil, before: false, after: cell["afterPath"] != nil,
                missing: reason, reason: nil
            )
            let captured = assessed.status == "observed"
            complete = complete && captured
            let captureStatus = captured ? "OBSERVED" : "SKIPPED"
            cell["captureStatus"] = .string(captureStatus)
            cell["status"] = .string(captureStatus)
            cell["verificationVerdict"] = .string("INCOMPARABLE")
            cell["incomparableReason"] = .string(
                reason ?? "Capture-only run (matrix.run): no Baseline (A) available for formal A/B verification."
            )
            // Legacy wire field: describes capture check only, never formal A/B pass.
            cell["passed"] = .bool(captured)
            cell["formallyPassed"] = .bool(assessed.passed)
            cells.append(.object(cell))
        }

        let id = UUID().uuidString
        let headSha: String? = {
            let cwd = url.deletingLastPathComponent()
            guard let res = try? SafeSubprocess.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["-C", cwd.path, "rev-parse", "HEAD"],
                timeout: 5.0
            ), res.exitCode == 0 else { return nil }
            let trimmed = res.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            return (7...40).contains(trimmed.count) ? trimmed : nil
        }()
        var receipt: [String: JSONValue] = [
            "runId": .string(id), "cells": .array(cells), "artifactsDir": .string(paths.artifactsURL.path),
            "captureOnly": .bool(true), "verificationVerdict": .string("INCOMPARABLE"),
            "ok": .bool(complete), "exitCode": .integer(complete ? 0 : 3)
        ]
        if let headSha {
            receipt["headSha"] = .string(headSha)
            if complete {
                receipt["visualEvidenceSha"] = .string(headSha)
            }
        }
        let digest = try artifacts.put(JSONEncoder().encode(receipt))
        try ledger.recordRun(id: id, project: manifest.project.id, kind: "matrix", verdict: complete ? "OBSERVED" : "INCOMPLETE",
                             platforms: platforms.sorted(), receiptSHA256: digest)
        receipt["receiptSha256"] = .string(digest)
        return .object(receipt)
    }

    struct WebScene: Codable, Equatable, Sendable {
        let id: String
        let baseline: String
        let candidate: String
        let actionID: String
    }

    struct WebObservationRequest: Codable, Equatable, Sendable {
        let required: WebMatrixRequiredSpec
        let scenes: [WebScene]
    }

    fileprivate struct Witness: Codable, Equatable, Sendable {
        let row: WebMatrixObservationRow
        let daemonSession, driverSession, url, digest: String
        let dpr: Double
        let keyboardAction, pointerAction: String
    }

    /// The only producer of formal rows. Every observation passes through daemon
    /// admission, target navigation, persisted snapshots, input journaling and stop.
    func observeWebMatrix(_ value: JSONValue) throws -> JSONValue {
        guard let runtime = runtime as? RuntimeSessions, case .object(let fields) = value,
              Set(fields.keys) == ["required", "scenes"], let plan = try? value.decode(WebObservationRequest.self)
        else { throw JSONRPCError.invalid("Expected a frozen browser specification and scene URLs.") }
        let spec = plan.required
        let id = try Self.sanitizeWebMatrixRunId(spec.run)
        guard id == spec.run, WebMatrixEvaluator.validateSpec(spec).isEmpty,
              spec.scenes.count == 2, spec.scenes == plan.scenes.map(\.id),
              spec.bundles["A"] != spec.bundles["B"], Set(spec.checks) == ["layout", "keyboard", "action"],
              spec.viewportCSS.allSatisfy({ $0 <= 65535 }),
              plan.scenes.allSatisfy({ !$0.actionID.isEmpty && $0.baseline != $0.candidate
                  && Self.localSceneURL($0.baseline) && Self.localSceneURL($0.candidate) })
        else { throw JSONRPCError.invalid("Provide two scenes, distinct local A/B builds, and layout, keyboard and action checks.") }
        return try serialized("web-matrix-\(id)") {
            let pointer = paths.directory.appendingPathComponent("web-matrix-runs/\(id).sha256")
            guard !FileManager.default.fileExists(atPath: pointer.path) else {
                throw JSONRPCError.invalid("Run already frozen. Choose a new run ID.")
            }
            var witnesses: [Witness] = []
            var gaps: [String: String] = [:]
            var seen = Set<String>()
            var uncertain = false
            products: for product in WebBrowserProduct.allCases {
                for scene in plan.scenes {
                    for side in ["A", "B"] {
                        let url = side == "A" ? scene.baseline : scene.candidate
                        let slot = "\(product.targetId):\(scene.id):\(side)"
                        let session: Session
                        do {
                            session = try handle("session.start", .object([
                                "targetId": .string(product.targetId), "device": .string(product.rawValue),
                                "platform": .string("web"), "viewport": try JSONValue(encoding: spec.viewportCSS),
                                "baseURL": .string(url)
                            ])).decode(Session.self)
                        } catch {
                            gaps[slot] = (error as? JSONRPCError)?.message ?? error.localizedDescription
                            continue
                        }
                        let result = Result {
                            try observeSlot(runtime: runtime, session: session, product: product, spec: spec, scene: scene,
                                            side: side, url: url, seen: &seen)
                        }
                        do {
                            let stop = try handle("session.stop", .object(["session": .string(session.session)]))
                            guard case .object(let reply) = stop, reply["verifiedDead"] == .bool(true) else {
                                throw JSONRPCError.offline("WebDriver shutdown unconfirmed")
                            }
                        } catch {
                            gaps[slot] = "Session cleanup unconfirmed for \(session.session)"
                            uncertain = true
                            break products
                        }
                        switch result {
                        case .success(let witness): witnesses.append(witness)
                        case .failure(let error): gaps[slot] = (error as? JSONRPCError)?.message ?? error.localizedDescription
                        }
                    }
                }
            }
            var record = FrozenWebMatrixRun(runId: id, required: spec, rows: witnesses.map(\.row),
                captureArtifacts: Dictionary(uniqueKeysWithValues: witnesses.compactMap { evidence in
                    evidence.row.capture.map { ($0, evidence.digest) }
                }), jobOutcome: uncertain ? "unknown" : "known")
            record.witnesses = witnesses
            record.scenes = plan.scenes
            record.gaps = gaps
            _ = try freezeWebMatrixRun(record)
            return try webMatrixEvaluate(.object(["runId": .string(id)]))
        }
    }

    private static func localSceneURL(_ string: String) -> Bool {
        guard let url = URLComponents(string: string), let host = url.host?.lowercased(), !host.utf8.contains(0) else { return false }
        return faber_observe_matrix_web_origin_v1(["http", "https"].contains(url.scheme?.lowercased() ?? ""),
            faber_observe_classify_v1(host, 5) == 1 && url.user == nil && url.password == nil)
    }

    private func observeSlot(runtime: RuntimeSessions, session: Session, product: WebBrowserProduct,
                             spec: WebMatrixRequiredSpec, scene: WebScene, side: String, url: String,
                             seen: inout Set<String>) throws -> Witness {
        let (sample, digest, unverified, _) = try applyTarget(
            ["session": .string(session.session), "routeId": .string(url)], session: session.session)
        guard unverified.isEmpty, sample.isGradable,
              let capture = runtime.webCapture(session: session.session),
              capture.shot.captureId == sample.snapshot, capture.shot.freshCapture,
              seen.insert(capture.session).inserted, seen.insert(sample.snapshot).inserted,
              let dom = capture.shot.measurement, dom.url == url, dom.viewport.cssViewport == spec.viewportCSS,
              dom.build == spec.bundles[side], dom.scene == scene.id, dom.fixture == spec.fixture,
              capture.identity.product == product, capture.identity.driverVersion != "unknown",
              spec.versions[product.targetId] == [capture.identity.browserVersion, capture.identity.driverVersion]
        else { throw JSONRPCError.offline("No fresh capture matched the requested URL, build, fixture, scene, viewport and browser versions.") }
        func act(_ action: ActRequest.Action, on sample: InspectObservation) throws -> ActReceipt {
            let request = try ActRequest(session: sample.session, epoch: sample.epoch, snapshot: sample.snapshot,
                actionId: UUID().uuidString, action: action, timeoutMs: 10_000, thenInspect: true)
            return try handle("act", JSONValue(encoding: request)).decode(ActReceipt.self)
        }
        let keyboard = try act(.init(op: .key, key: "Tab"), on: sample)
        guard let after = keyboard.observation, after.isGradable, after.routeObserved == url,
              let target = after.nodes.first(where: { $0.nativeId == scene.actionID && $0.visible == true && $0.interactive }),
              let ref = target.ref else { throw JSONRPCError.offline("Missing action target or post-key observation.") }
        let pointer = try act(.init(op: .tap, ref: ref), on: after)
        guard pointer.observation?.isGradable == true else { throw JSONRPCError.offline("Missing post-click observation.") }
        guard let initial = sample.nodes.first(where: { $0.nativeId == scene.actionID && $0.visible == true && $0.interactive }) else {
            throw JSONRPCError.offline("The control was absent from the captured scene.")
        }
        func fitsViewport(_ bounds: AgentRect) -> Bool {
            guard bounds.width > 0, bounds.height > 0, bounds.x >= 0, bounds.y >= 0 else { return false }
            let maxX: Double = bounds.x + bounds.width
            let maxY: Double = bounds.y + bounds.height
            return maxX <= Double(spec.viewportCSS[0]) && maxY <= Double(spec.viewportCSS[1])
        }
        var checks: [String: String] = [:]
        checks["layout"] = fitsViewport(initial.bounds) && fitsViewport(target.bounds) ? "passed" : "failed"
        checks["keyboard"] = keyboard.effect == .verified ? "passed" : "failed"
        checks["action"] = pointer.effect == .verified ? "passed" : "failed"
        let productName: String? = spec.targets[product.targetId]?.first
        let identity: WebProductIdentityProof = capture.identity
        let row = WebMatrixObservationRow(run: spec.run, fixture: dom.fixture, viewportCSS: dom.viewport.cssViewport,
            target: product.targetId, scene: scene.id, side: side, bundle: dom.build,
            product: productName, driver: identity.driver,
            observedVersion: identity.browserVersion, driverVersion: identity.driverVersion,
            capture: capture.shot.captureId, freshCapture: true, checks: checks)
        return Witness(row: row, daemonSession: session.session, driverSession: capture.session, url: dom.url,
                       digest: digest, dpr: dom.viewport.devicePixelRatio,
                       keyboardAction: keyboard.actionId, pointerAction: pointer.actionId)
    }

    private func verifiedWitnesses(_ record: FrozenWebMatrixRun) throws -> [String: Witness] {
        guard let witnesses = record.witnesses, let scenes = record.scenes,
              record.runId == record.required.run, record.rows == witnesses.map(\.row),
              record.captureArtifacts.count == witnesses.count,
              scenes.map(\.id) == record.required.scenes, record.required.bundles["A"] != record.required.bundles["B"]
        else { throw JSONRPCError.invalid("Formal evaluation requires daemon-issued independent observations.") }
        var identities = Set<String>()
        var indexed: [String: Witness] = [:]
        for witness in witnesses {
            let row = witness.row
            guard let id = row.capture, !id.isEmpty, indexed[id] == nil, record.captureArtifacts[id] == witness.digest,
                  let scene = scenes.first(where: { $0.id == row.scene }), scene.baseline != scene.candidate,
                  ["A", "B"].contains(row.side), witness.url == (row.side == "A" ? scene.baseline : scene.candidate),
                  row.bundle == record.required.bundles[row.side], row.run == record.runId, row.fixture == record.required.fixture,
                  row.viewportCSS == record.required.viewportCSS, row.freshCapture == true,
                  [witness.daemonSession, witness.driverSession, witness.keyboardAction, witness.pointerAction]
                      .allSatisfy({ !$0.isEmpty && identities.insert($0).inserted })
            else { throw JSONRPCError.invalid("Capture provenance is missing, reused or inconsistent.") }
            indexed[id] = witness
        }
        return indexed
    }

    /// Server-side immutable record of a frozen web A/B matrix run.
    public struct FrozenWebMatrixRun: Codable, Equatable, Sendable {
        public let runId: String
        public let required: WebMatrixRequiredSpec
        public let rows: [WebMatrixObservationRow]
        /// Maps capture ID -> immutable SHA-256 digest in `ArtifactStore`.
        public let captureArtifacts: [String: String]
        public let jobOutcome: String
        fileprivate var witnesses: [Witness]?
        fileprivate var scenes: [WebScene]?
        fileprivate var gaps: [String: String]?

        public init(
            runId: String,
            required: WebMatrixRequiredSpec,
            rows: [WebMatrixObservationRow],
            captureArtifacts: [String: String],
            jobOutcome: String
        ) {
            self.runId = runId
            self.required = required
            self.rows = rows
            self.captureArtifacts = captureArtifacts
            self.jobOutcome = jobOutcome
        }
    }

    private struct WebMatrixEvaluateRequest: Decodable {
        let runId: String?
        let required: WebMatrixRequiredSpec?
        let rows: [WebMatrixObservationRow]?
        let jobOutcome: String?
    }

    private static let forbiddenSelfReportedFields: Set<String> = [
        "counts", "pass", "fail", "incomplete", "passCount", "failCount", "exitCode", "ok", "passed", "verdict",
    ]

    /// Freezes a server-side web A/B matrix run into the immutable `ArtifactStore` so
    /// `matrix.web.evaluate` with `runId` can perform formal evaluation without trusting caller-supplied counts.
    /// Write-once per `runId`: attempting to overwrite an existing `runId` pointer is rejected.
    /// Every capture artifact MUST decode as a real PNG image with positive dimensions via `ImageIO`.
    @discardableResult
    public func freezeWebMatrixRun(_ record: FrozenWebMatrixRun) throws -> String {
        let sanitizedId = try Self.sanitizeWebMatrixRunId(record.runId)
        let specErrors = WebMatrixEvaluator.validateSpec(record.required)
        guard specErrors.isEmpty else {
            throw JSONRPCError.invalid("Frozen web matrix required spec is invalid: \(specErrors.joined(separator: "; "))")
        }
        let runsDir = paths.directory.appendingPathComponent("web-matrix-runs", isDirectory: true)
        try FileManager.default.createDirectory(at: runsDir, withIntermediateDirectories: true)
        let pointerURL = runsDir.appendingPathComponent("\(sanitizedId).sha256", isDirectory: false)
        if FileManager.default.fileExists(atPath: pointerURL.path) {
            throw JSONRPCError.invalid("Frozen web matrix runId '\(record.runId)' already exists (write-once).")
        }
        let witnesses = try verifiedWitnesses(record)
        for (captureId, digest) in record.captureArtifacts {
            guard !captureId.isEmpty else {
                throw JSONRPCError.invalid("Frozen web matrix capture ID must be non-empty.")
            }
            let data = try artifacts.read(digest)
            guard let proof = witnesses[captureId], let size = ReviewEvidenceAvailability.validateDecodablePNG(data),
                  ReviewEvidenceAvailability.matchesViewport(width: size.width, height: size.height,
                      viewport: record.required.viewportCSS, dpr: proof.dpr) else {
                throw JSONRPCError.invalid(
                    "Frozen web matrix capture '\(captureId)' is not a valid decodable PNG image with positive dimensions."
                )
            }
        }
        let encoded = try JSONEncoder().encode(record)
        let recordDigest = try artifacts.put(encoded)
        do {
            try Data(recordDigest.utf8).write(to: pointerURL, options: .withoutOverwriting)
        } catch {
            throw JSONRPCError.invalid("Frozen web matrix runId '\(record.runId)' already exists (write-once).")
        }
        return recordDigest
    }

    /// Evaluates a frozen 6-cell A/B web browser matrix (Safari/Chrome/Firefox × 2 scenes).
    /// - Formal mode (`runId`): loads frozen spec, rows, and immutable artifacts from the daemon's `ArtifactStore`.
    /// - Offline mode (`required` + `rows`): pure offline analysis; never defaults omitted `jobOutcome` to `"known"`.
    /// Rejects any self-reported pass/fail counts or verdict overrides.
    func webMatrixEvaluate(_ value: JSONValue) throws -> JSONValue {
        let allowed: Set<String> = ["runId", "required", "rows", "jobOutcome"]
        guard case .object(let fields) = value else {
            throw JSONRPCError.invalid("Invalid matrix.web.evaluate request.")
        }
        if !Self.forbiddenSelfReportedFields.isDisjoint(with: fields.keys) {
            throw JSONRPCError.invalid("Self-reported pass counts or verdicts are rejected by matrix.web.evaluate.")
        }
        guard fields.keys.allSatisfy(allowed.contains),
              let request = try? value.decode(WebMatrixEvaluateRequest.self)
        else {
            throw JSONRPCError.invalid("Invalid matrix.web.evaluate request.")
        }

        if let rawRunId = request.runId {
            // Formal server-side evaluation: never allow caller to override frozen spec/rows/jobOutcome.
            guard fields.count == 1 else {
                throw JSONRPCError.invalid("Formal evaluation accepts only the run ID.")
            }
            let sanitizedId = try Self.sanitizeWebMatrixRunId(rawRunId)
            let pointerURL = paths.directory
                .appendingPathComponent("web-matrix-runs", isDirectory: true)
                .appendingPathComponent("\(sanitizedId).sha256", isDirectory: false)
            guard let digestText = try? String(contentsOf: pointerURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
                !digestText.isEmpty
            else {
                throw JSONRPCError.invalid("Unknown frozen web matrix runId '\(rawRunId)'.")
            }
            let recordData: Data
            do {
                recordData = try artifacts.read(digestText)
            } catch {
                throw JSONRPCError.invalid("Frozen web matrix run artifact missing or corrupted for '\(rawRunId)'.")
            }
            let frozen = try JSONDecoder().decode(FrozenWebMatrixRun.self, from: recordData)
            guard frozen.runId == rawRunId else {
                throw JSONRPCError.invalid("Frozen web matrix runId mismatch.")
            }
            // Verify every row's capture exists in the immutable artifact store with intact SHA-256
            // AND decodes as a real PNG image with positive pixel dimensions.
            let witnesses = try verifiedWitnesses(frozen)
            var verifiedRows: [WebMatrixObservationRow] = []
            verifiedRows.reserveCapacity(frozen.rows.count)
            for row in frozen.rows {
                if let captureId = row.capture, !captureId.isEmpty {
                    guard let digest = frozen.captureArtifacts[captureId],
                          let data = try? artifacts.read(digest),
                          let witness = witnesses[captureId],
                          let size = ReviewEvidenceAvailability.validateDecodablePNG(data),
                          ReviewEvidenceAvailability.matchesViewport(width: size.width, height: size.height,
                              viewport: frozen.required.viewportCSS, dpr: witness.dpr)
                    else {
                        // Missing, corrupted, or non-PNG artifact invalidates this capture.
                        verifiedRows.append(WebMatrixObservationRow(
                            run: row.run,
                            fixture: row.fixture,
                            viewportCSS: row.viewportCSS,
                            target: row.target,
                            scene: row.scene,
                            side: row.side,
                            bundle: row.bundle,
                            product: row.product,
                            driver: row.driver,
                            observedVersion: row.observedVersion,
                            driverVersion: row.driverVersion,
                            capture: nil,
                            freshCapture: false,
                            checks: row.checks
                        ))
                        continue
                    }
                }
                verifiedRows.append(row)
            }
            let trimmedOutcome = frozen.jobOutcome.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveOutcome = trimmedOutcome.isEmpty ? "unknown" : trimmedOutcome
            let result = WebMatrixEvaluator.evaluate(
                required: frozen.required,
                rows: verifiedRows,
                jobOutcome: effectiveOutcome
            )
            guard case .object(var encoded) = try JSONValue(encoding: result) else {
                throw JSONRPCError.invalid("Could not encode evaluation result.")
            }
            encoded["evaluationMode"] = .string("formal")
            encoded["runId"] = .string(rawRunId)
            encoded["frozenRunSha256"] = .string(digestText)
            encoded["gaps"] = try JSONValue(encoding: frozen.gaps ?? [:])
            encoded["evidence"] = try JSONValue(encoding: frozen.witnesses ?? [])
            return .object(encoded)
        }

        // Offline analysis mode: requires both `required` and `rows`, never defaults omitted `jobOutcome` to "known".
        guard let required = request.required, let rows = request.rows else {
            throw JSONRPCError.invalid("matrix.web.evaluate requires either 'runId' or both 'required' and 'rows'.")
        }
        let trimmedOutcome = request.jobOutcome?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let effectiveOutcome = trimmedOutcome.isEmpty ? "unknown" : trimmedOutcome
        let result = WebMatrixEvaluator.evaluate(
            required: required,
            rows: rows,
            jobOutcome: effectiveOutcome
        )
        guard case .object(var encoded) = try JSONValue(encoding: result) else {
            throw JSONRPCError.invalid("Could not encode evaluation result.")
        }
        encoded["evaluationMode"] = .string("offline")
        return .object(encoded)
    }

    private static func sanitizeWebMatrixRunId(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.utf8.contains(0), faber_observe_classify_v1(trimmed, 0) == 1 else {
            throw JSONRPCError.invalid("Invalid web matrix runId '\(raw)'.")
        }
        return trimmed
    }

    private static func inferredBrowserProduct(for targetId: String) -> String? {
        guard !targetId.utf8.contains(0) else { return nil }
        switch faber_observe_classify_v1(targetId, 1) {
        case 1: return "Safari"
        case 2: return "Google Chrome"
        case 3: return "Mozilla Firefox"
        default: return nil
        }
    }

    private func captureCell(_ cell: inout [String: JSONValue], scenario: FaberManifest.Scenario,
                             session: Session, target: FaberManifest.Target, binding: FaberManifest.Binding,
                             fixtureReady: String?, seedExecuted: Bool = false) -> String? {
        var fields: [String: JSONValue] = ["session": .string(session.session), "routeId": .string(scenario.route)]
        if let theme = scenario.theme { fields["theme"] = .string(theme.rawValue) }
        if let fixture = scenario.fixture { fields["fixture"] = .string(fixture) }
        if let posture = target.posture { fields["posture"] = .string(posture.rawValue) }
        if target.desktop != nil {
            // Matrix cells must not inherit different sizes from prior interactive sessions.
            let size = target.viewport ?? (binding.open == "demo:narrow" ? [620, 740] : [1120, 740])
            fields["viewport"] = .array(size.map { .integer(Int64($0)) })
            if scenario.theme == nil { fields["theme"] = .string("system") }
        }
        cell["session"] = .string(session.session)
        do {
            let (observed, digest, unverified, linux) = try applyTarget(fields, session: session.session)
            let sessions = runtime as? RuntimeSessions
            let capture = sessions?.webCapture(session: session.session)
            let requested = sessions?.requestedWebURL(session: session.session)
            if !unverified.isEmpty {
                guard unverified == ["fixture"], let name = scenario.fixture, let fixtureReady else {
                    return seedExecuted && unverified.contains("fixture") ? "UNVERIFIED_FIXTURE" : "UNSUPPORTED_SETTINGS"
                }
                let domVerified = capture?.shot.captureId == observed.snapshot &&
                    capture?.shot.measurement?.fixture == name &&
                    requested != nil && observed.routeObserved == requested
                let hasContradictoryFixtureNode = observed.nodes.contains { node in
                    guard let id = node.nativeId else { return false }
                    let isFixtureNode = id == "faber.fixture" || id.hasSuffix(":id/faber_fixture")
                    return isFixtureNode && node.name != name
                }
                let nativeMarkerVerified = seedExecuted &&
                    capture?.shot.measurement?.fixture == nil &&
                    !hasContradictoryFixtureNode &&
                    observed.nodes.contains(where: { faber_observe_matrix_ready_v1($0.visible != false, $0.nativeId == fixtureReady) })
                guard domVerified || nativeMarkerVerified else {
                    return seedExecuted ? "UNVERIFIED_FIXTURE" : "UNSUPPORTED_SETTINGS"
                }
            }
            cell["snapshot"] = .string(observed.snapshot)
            cell["epoch"] = .unsigned(observed.epoch)
            if let desktop = target.desktop {
                // The guest independently reports a visible process and launch arguments.
                // This is client preview evidence only. Never infer an AX route or a
                // native shell pass from process arguments or the compositor framebuffer.
                guard let linux, linux.desktop == desktop, "demo:" + linux.scene == binding.open,
                      binding.ready == nil, fixtureReady == nil else { return "UNVERIFIED_LINUX_PREVIEW" }
                guard observed.frame.clean.px == [linux.width, linux.height] else { return "UNVERIFIED_VIEWPORT" }
                cell["linux"] = try JSONValue(encoding: linux)
                cell["evidenceKind"] = .string("clientPreview")
                cell["afterPath"] = .string(try artifacts.url(for: digest).path)
                cell["frameSha256"] = .string(digest)
                return nil
            }
            guard observed.isGradable else { return "UNSETTLED_FRAME" }
            guard let route = observed.routeObserved, faber_observe_matrix_route_v1(!route.isEmpty,
                  route == scenario.route || route == binding.open ||
                  (session.platform == .web && (route == requested ||
                      route == WebControlPlane.join(app: target.app ?? "", open: binding.open)))) else {
                return "UNVERIFIED_ROUTE"
            }
            if let size = target.viewport {
                guard let viewport = observed.viewport, viewport.width == Double(size[0]),
                      viewport.height == Double(size[1]) else { return "UNVERIFIED_VIEWPORT" }
            }
            for marker in [binding.ready, fixtureReady].compactMap({ $0 }) {
                guard observed.nodes.contains(where: { faber_observe_matrix_ready_v1($0.visible != false, $0.nativeId == marker) }) else {
                    return "MISSING_READY_MARKER"
                }
            }
            cell["routeObserved"] = .string(route)
            cell["afterPath"] = .string(try artifacts.url(for: digest).path)
            cell["frameSha256"] = .string(digest)
            return nil
        } catch {
            // Driver errors may contain page data. Never replay a failed apply.
            return "CAPTURE_UNAVAILABLE"
        }
    }
}
