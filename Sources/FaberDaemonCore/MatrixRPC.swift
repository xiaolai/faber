#if !FABER_APP_STORE
import FaberProtocol
import Foundation

extension DaemonRouter {
    private struct MatrixRequest: Decodable {
        let manifestPath: String
        let targets, scenarios, routes: Set<String>?
    }

    /// The manifest describes an explicit set of cells. Filters may only narrow
    /// that set. Never start a guest or run build/install/seed commands here.
    func matrix(_ value: JSONValue) throws -> JSONValue {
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
            if let theme = scenario.theme { cell["theme"] = .string(theme.rawValue) }
            if let fixture = scenario.fixture { cell["fixture"] = .string(fixture) }

            let sessions = candidates[scenario.target] ?? []
            let fixture = scenario.fixture.flatMap { manifest.fixtures[$0]?[scenario.target] }
            let reason: String?
            if sessions.isEmpty {
                reason = "TARGET_OFFLINE"
            } else if sessions.count != 1 {
                reason = "AMBIGUOUS_TARGET"
            } else if sessions[0].platform != target.platform {
                reason = "PLATFORM_MISMATCH"
            } else if scenario.contrast != nil || scenario.locale != nil || scenario.textScale != nil {
                reason = "UNSUPPORTED_SETTINGS"
            } else if let name = scenario.fixture,
                      fixture?.seed != nil || fixture?.ready == nil || binding.fixtures?[name]?.seedData != nil {
                reason = "UNSUPPORTED_FIXTURE"
            } else {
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
            let captureStatus = reason == nil ? "OBSERVED" : "SKIPPED"
            cell["captureStatus"] = .string(captureStatus)
            cell["status"] = .string(captureStatus)
            cell["verificationVerdict"] = .string("INCOMPARABLE")
            cell["incomparableReason"] = .string(
                reason ?? "Capture-only run (matrix.run): no Baseline (A) available for formal A/B verification."
            )
            // Legacy wire field: describes capture check only, never formal A/B pass.
            cell["passed"] = .bool(reason == nil)
            cells.append(.object(cell))
        }

        let id = UUID().uuidString
        var receipt: [String: JSONValue] = [
            "runId": .string(id), "cells": .array(cells), "artifactsDir": .string(paths.artifactsURL.path),
            "captureOnly": .bool(true), "verificationVerdict": .string("INCOMPARABLE"),
            "ok": .bool(complete), "exitCode": .integer(complete ? 0 : 3)
        ]
        let digest = try artifacts.put(JSONEncoder().encode(receipt))
        try ledger.recordRun(id: id, project: manifest.project.id, kind: "matrix", verdict: complete ? "OBSERVED" : "INCOMPLETE",
                             platforms: platforms.sorted(), receiptSHA256: digest)
        receipt["receiptSha256"] = .string(digest)
        return .object(receipt)
    }

    /// Server-side immutable record of a frozen web A/B matrix run.
    public struct FrozenWebMatrixRun: Codable, Equatable, Sendable {
        public let runId: String
        public let required: WebMatrixRequiredSpec
        public let rows: [WebMatrixObservationRow]
        /// Maps capture ID -> immutable SHA-256 digest in `ArtifactStore`.
        public let captureArtifacts: [String: String]
        public let jobOutcome: String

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
        for (captureId, digest) in record.captureArtifacts {
            guard !captureId.isEmpty else {
                throw JSONRPCError.invalid("Frozen web matrix capture ID must be non-empty.")
            }
            let data = try artifacts.read(digest)
            guard ReviewEvidenceAvailability.validateDecodablePNG(data) != nil else {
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
            guard request.required == nil, request.rows == nil else {
                throw JSONRPCError.invalid("Formal runId evaluation cannot accept caller-supplied required spec or rows.")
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
            var verifiedRows: [WebMatrixObservationRow] = []
            verifiedRows.reserveCapacity(frozen.rows.count)
            for row in frozen.rows {
                if let captureId = row.capture, !captureId.isEmpty {
                    guard let digest = frozen.captureArtifacts[captureId],
                          let data = try? artifacts.read(digest),
                          ReviewEvidenceAvailability.validateDecodablePNG(data) != nil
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
        guard !trimmed.isEmpty,
              trimmed.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil,
              !trimmed.contains("..")
        else {
            throw JSONRPCError.invalid("Invalid web matrix runId '\(raw)'.")
        }
        return trimmed
    }

    private static func inferredBrowserProduct(for targetId: String) -> String? {
        switch targetId.lowercased() {
        case "web-safari", "safari": return "Safari"
        case "web-chrome", "chrome": return "Google Chrome"
        case "web-firefox", "firefox": return "Mozilla Firefox"
        default: return nil
        }
    }

    private func captureCell(_ cell: inout [String: JSONValue], scenario: FaberManifest.Scenario,
                             session: Session, target: FaberManifest.Target, binding: FaberManifest.Binding,
                             fixtureReady: String?) -> String? {
        var fields: [String: JSONValue] = ["session": .string(session.session), "routeId": .string(scenario.route)]
        if let theme = scenario.theme { fields["theme"] = .string(theme.rawValue) }
        if let fixture = scenario.fixture { fields["fixture"] = .string(fixture) }
        if let posture = target.posture { fields["posture"] = .string(posture.rawValue) }
        cell["session"] = .string(session.session)
        do {
            let (observed, digest, unverified) = try applyTarget(fields, session: session.session)
            guard unverified.isEmpty else { return "UNSUPPORTED_SETTINGS" }
            cell["snapshot"] = .string(observed.snapshot)
            cell["epoch"] = .unsigned(observed.epoch)
            guard observed.isGradable else { return "UNSETTLED_FRAME" }
            guard let route = observed.routeObserved, !route.isEmpty,
                  route == scenario.route || route == binding.open else { return "UNVERIFIED_ROUTE" }
            if let size = target.viewport {
                guard let viewport = observed.viewport, viewport.width == Double(size[0]),
                      viewport.height == Double(size[1]) else { return "UNVERIFIED_VIEWPORT" }
            }
            for marker in [binding.ready, fixtureReady].compactMap({ $0 }) {
                guard observed.nodes.contains(where: { $0.nativeId == marker && $0.visible != false }) else {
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
#endif
