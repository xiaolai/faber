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
                complete = false
            }
            // 'passed' describes the capture checks only. No diff score or
            // baseline is inferred from a single frame.
            cell["passed"] = .bool(reason == nil)
            cell["status"] = .string(reason == nil ? "OBSERVED" : "SKIPPED")
            cells.append(.object(cell))
        }

        let id = UUID().uuidString
        var receipt: [String: JSONValue] = [
            "runId": .string(id), "cells": .array(cells), "artifactsDir": .string(paths.artifactsURL.path),
            "ok": .bool(complete), "exitCode": .integer(complete ? 0 : 3)
        ]
        let digest = try artifacts.put(JSONEncoder().encode(receipt))
        try ledger.recordRun(id: id, project: manifest.project.id, kind: "matrix", verdict: complete ? "OBSERVED" : "INCOMPLETE",
                             platforms: platforms.sorted(), receiptSHA256: digest)
        receipt["receiptSha256"] = .string(digest)
        return .object(receipt)
    }

    private struct WebMatrixEvaluateRequest: Decodable {
        let required: WebMatrixRequiredSpec
        let rows: [WebMatrixObservationRow]
        let jobOutcome: String?
    }

    /// Evaluates a frozen 6-cell A/B web browser matrix (Safari/Chrome/Firefox × 2 scenes)
    /// and returns exact pass/fail/incomplete counts, rejected rows, gap count, and exit code.
    func webMatrixEvaluate(_ value: JSONValue) throws -> JSONValue {
        let allowed: Set<String> = ["required", "rows", "jobOutcome"]
        guard case .object(let fields) = value,
              fields.keys.allSatisfy(allowed.contains),
              let request = try? value.decode(WebMatrixEvaluateRequest.self)
        else {
            throw JSONRPCError.invalid("Invalid matrix.web.evaluate request.")
        }
        let result = WebMatrixEvaluator.evaluate(
            required: request.required,
            rows: request.rows,
            jobOutcome: request.jobOutcome ?? "known"
        )
        return try JSONValue(encoding: result)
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
