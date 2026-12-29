import FaberCore
import FaberDaemonCore
import FaberConformance
import FaberProtocol
import FaberRust
import FaberRuntime
import FaberSpecRegistry
import Foundation

struct InspectCommand: Equatable, Sendable {
    var target: String
    var interactive: Bool
    var som: Bool
    var logs: Bool
    var after: UInt64?
    var depth: UInt?
    var limit: Int
    var json: Bool
    var mode: String? = nil
    var includeImage: Bool? = nil
    var imageFormat: String? = nil
    var scale: Double? = nil
    var roi: [Double]? = nil
    var sinceSnapshot: String? = nil
    var cacheTtlMs: Int? = nil
}

struct ActCommand: Equatable, Sendable {
    var target: String
    var op: String?
    var ref: String?
    var element: String?
    var norm: String?
    var xy: String?
    var endXY: String?
    var delta: String?
    var text: String?
    var key: String?
    var durationMs: UInt?
    var snapshot: String?
    var epoch: UInt64?
    var actionId: String?
    var expectRoute: String?
    var thenInspect: Bool
    var timeoutMs: UInt
    var json: Bool
    var mode: String? = nil
    var steps: String? = nil
    var returnOnlyFinal: Bool = true
    var extract: [String] = []
    var stopOnError: Bool = true
}

struct MatrixCommand: Equatable, Sendable {
    var manifest: String?
    var scenarios: [String]
    var targets: [String]
    var json: Bool
    var webObserve: String? = nil
    var webRun: String? = nil
    var parity: ParityRequest? = nil
    var critique: Bool = false
    var requireCritique: Bool = false
    var authorFamily: String? = nil
}

enum AppVerb: Equatable, Sendable {
    case run(
        op: String,
        target: String?,
        manifest: String?,
        route: String?,
        url: String?,
        workspace: String? = nil,
        lens: String? = nil,
        source: String = "cli",
        json: Bool
    )
}

extension OrthogonalCommands {
    static func app(_ verb: AppVerb) throws -> CLIOutput {
        guard case .run(let op, let target, let manifestPath, let route, let url, let workspace, let lens, let source, let json) = verb else {
            throw CLIError.usage("incomplete app command")
        }
        if op == "open" {
            return try appOpen(manifestPath: manifestPath, workspace: workspace, lens: lens, source: source, json: json)
        }
        if FaberDaemonClient.controlMode() == "daemon" {
            switch op {
            case "launch":
                guard let target else { throw CLIError.usage("app launch requires --target") }
                let resolved = try resolveAppURL(manifestPath: manifestPath, target: target, explicit: url)
                let size = try viewport(manifestPath: manifestPath, target: target) ?? DevicePosture.desktop.defaultViewport
                var params: [String: Any] = [
                    "targetId": target,
                    "platform": "web",
                    "baseURL": resolved,
                    "viewport": [size.0, size.1],
                ]
                if let resolvedManifest = resolvedManifestPathIfPresent(explicit: manifestPath) {
                    params["manifestPath"] = resolvedManifest
                }
                if let forwarded = try forward(method: "session.start", params: params) { return forwarded }
            case "route":
                guard let target, let route else { throw CLIError.usage("app route requires --target and --route") }
                let resolved = try resolveDaemonSession(targetOrSession: target, allowCache: false)
                var params: [String: Any] = ["session": resolved.session, "routeId": route]
                if let explicit = manifestPath?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                    params["manifestPath"] = URL(fileURLWithPath: explicit).standardizedFileURL.path
                }
                if let forwarded = try forward(method: "target.set", params: params) { return forwarded }
            case "kill":
                guard let target else { throw CLIError.usage("app kill requires --target") }
                let resolved = try resolveDaemonSession(targetOrSession: target, allowCache: false)
                MCPSessionCache.shared.invalidate(targetOrSession: target)
                if let forwarded = try forward(method: "session.stop", params: ["session": resolved.session]) { return forwarded }
            default:
                break
            }
        }
        switch op {
        case "launch":
            guard let target else { throw CLIError.usage("app launch requires --target") }
            let resolved = try resolveAppURL(manifestPath: manifestPath, target: target, explicit: url)
            let size = try viewport(manifestPath: manifestPath, target: target) ?? DevicePosture.desktop.defaultViewport
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.up(targetId: target, url: resolved, width: size.0, height: size.1, platform: .web) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "launch \(target)")
        case "route":
            guard let target, let route else { throw CLIError.usage("app route requires --target and --route") }
            let base = try resolveAppURL(manifestPath: manifestPath, target: target, explicit: url)
            let joined = WebControlPlane.join(app: base, open: route.hasPrefix("/") ? route : "/" + route)
            let size = try viewport(manifestPath: manifestPath, target: target) ?? DevicePosture.desktop.defaultViewport
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.up(targetId: target, url: joined, width: size.0, height: size.1, platform: .web) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "route \(target) \(joined)")
        case "kill":
            guard let target else { throw CLIError.usage("app kill requires --target") }
            let plane = try SharedWebControl.plane()
            let slot = try SyncBridge.wait { try await plane.down(targetId: target) }
            return emit(slotReceipt(slot, ok: true), exit: 0, json: json, plain: "kill \(target)")
        default:
            throw CLIError.usage("Unsupported app operation '\(op)'. Valid operations: launch, route, kill, open. Use 'faber build' for icon artifacts.")
        }
    }

    static func appOpen(
        manifestPath: String?,
        workspace: String?,
        lens: String?,
        source: String,
        json: Bool
    ) throws -> CLIOutput {
        guard let rawManifest = manifestPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawManifest.isEmpty,
              !rawManifest.utf8.contains(0) else {
            throw CLIError.usage("app open requires --manifest <path>")
        }
        do {
            try WorkbenchStateStore.validate(workspace: workspace, lens: lens)
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
        let inputURL = URL(fileURLWithPath: rawManifest).standardizedFileURL
        let document = ProjectDocument(inputURL)
        let loaded = try document.load()
        let canonicalPath = (document.source ?? document.root.appendingPathComponent(FaberManifest.defaultRelativePath)).path

        if WorkbenchStateStore.profileStateOverrideURL == nil,
           FaberDaemonClient.controlMode() == "daemon",
           FileManager.default.fileExists(atPath: DaemonPaths.standard.controlURL.path) {
            var params: [String: Any] = ["manifestPath": canonicalPath, "source": source]
            if let workspace { params["workspace"] = workspace }
            if let lens { params["lens"] = lens }
            do {
                if let forwarded = try forward(method: "workbench.open", params: params) {
                    if json { return forwarded }
                    return CLIOutput(
                        stdout: "Requested Workbench open '\(loaded.project.name)' at \(canonicalPath)\n",
                        stderr: "",
                        exitCode: forwarded.exitCode
                    )
                }
            } catch CLIError.infra(let message) {
                let lower = message.lowercased()
                let unreachable = lower.contains("connection refused")
                    || lower.contains("no such file or directory")
                    || lower.contains("not running")
                    || lower.contains("socket")
                if !unreachable || lower.contains("timeout") || lower.contains("timed out") {
                    throw CLIError.infra(message)
                }
            }
        }

        let stateURL = WorkbenchStateStore.defaultURL
        let record = try WorkbenchStateStore.publish(
            manifestPath: canonicalPath,
            workspace: workspace,
            lens: lens,
            source: source,
            projectId: loaded.project.id,
            projectName: loaded.project.name,
            owner: .statelessFallback,
            to: stateURL
        )
        let receipt = AppOpenReceipt(
            ok: true,
            seq: record.seq,
            requestId: record.requestId,
            manifestPath: record.manifestPath,
            projectId: loaded.project.id,
            projectName: loaded.project.name,
            workspace: record.workspace,
            lens: record.lens,
            statePath: stateURL.path,
            deliveredTo: "state-file-fallback"
        )
        return emit(
            receipt,
            exit: 0,
            json: json,
            plain: "open \(loaded.project.name) seq=\(record.seq) (\(stateURL.path))"
        )
    }

    static func inspect(_ command: InspectCommand) throws -> CLIOutput {
        if FaberDaemonClient.controlMode() == "daemon" {
            let resolved = try resolveDaemonSession(targetOrSession: command.target)
            var params: [String: Any] = [
                "session": resolved.session,
                "epoch": resolved.epoch,
                "interactive": command.interactive,
                "som": command.som,
                "timeoutMs": 10_000,
            ]
            if let depth = command.depth { params["depth"] = depth }
            if let mode = command.mode { params["mode"] = mode }
            if let includeImage = command.includeImage { params["includeImage"] = includeImage }
            if let imageFormat = command.imageFormat { params["imageFormat"] = imageFormat }
            if let scale = command.scale { params["scale"] = scale }
            if let roi = command.roi { params["roi"] = roi }
            if let sinceSnapshot = command.sinceSnapshot { params["sinceSnapshot"] = sinceSnapshot }
            if let cacheTtlMs = command.cacheTtlMs { params["cacheTtlMs"] = cacheTtlMs }
            if command.logs {
                var cursor: [String: Any] = ["limit": command.limit]
                if let after = command.after { cursor["after"] = after }
                params["logs"] = cursor
            }
            if let forwarded = try forward(method: "inspect", params: params, timeoutMs: 90_000) { return forwarded }
        }
        let cursor: InspectRequest.LogCursor? = command.logs ? InspectRequest.LogCursor(after: command.after, limit: command.limit) : nil
        let plane = try SharedWebControl.plane()
        let observation = try SyncBridge.wait {
            try await plane.inspect(targetId: command.target, som: command.som, depth: command.depth, logs: cursor, timeoutMs: 5_000, interactive: command.interactive)
        }
        return emit(observation, exit: 0, json: command.json, plain: "\(observation.snapshot) refs=\(observation.nodes.count) settle=\(observation.settle.rawValue)")
    }

    static func act(_ command: ActCommand) throws -> CLIOutput {
        if let rawSteps = command.steps {
            let stepJSON: String
            if rawSteps == "-" {
                let stdinData = FileHandle.standardInput.readData(ofLength: 1_048_577)
                guard stdinData.count <= 1_048_576 else {
                    throw CLIError.usage("act --steps stdin payload exceeds 1 MiB limit.")
                }
                guard let text = String(data: stdinData, encoding: .utf8) else {
                    throw CLIError.usage("act --steps stdin payload must be valid UTF-8 JSON.")
                }
                stepJSON = text
            } else {
                stepJSON = rawSteps
            }
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(stepJSON.utf8)),
                  let steps = parsed as? [[String: Any]] else {
                throw CLIError.usage("act --steps must be a JSON array of step objects.")
            }
            let result = MCPBatchRunner.run(
                target: command.target,
                steps: steps,
                mode: command.mode ?? "fast",
                returnOnlyFinal: command.returnOnlyFinal,
                extract: command.extract,
                stopOnError: command.stopOnError,
                includeStructuredContent: false
            )
            let isError = (result["isError"] as? Bool) == true
            let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "{}"
            if command.json {
                return CLIOutput(stdout: text + (text.hasSuffix("\n") ? "" : "\n"), stderr: "", exitCode: isError ? 1 : 0)
            }
            let decoded = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            let ok = (decoded?["ok"] as? Bool) == true
            let executed = (decoded?["executedCount"] as? Int) ?? steps.count
            if isError, let err = decoded?["error"] as? String {
                return CLIOutput(stdout: "", stderr: "act batch failed (\(executed)/\(steps.count)): \(err)\n", exitCode: 1)
            }
            return CLIOutput(stdout: "act batch \(ok ? "ok" : "failed") (\(executed)/\(steps.count) steps)\n", stderr: "", exitCode: isError ? 1 : 0)
        }
        let action = try makeAction(command)
        let actionId = command.actionId ?? UUID().uuidString
        if FaberDaemonClient.controlMode() == "daemon" {
            let resolved = try resolveDaemonSession(targetOrSession: command.target)
            let epoch = command.epoch ?? resolved.epoch
            let snapshot: String
            switch faber_cli_snapshot_v1(command.snapshot != nil, resolved.snapshot?.isEmpty == false,
                                         epoch == resolved.epoch, action.ref != nil) {
            case 1: snapshot = command.snapshot ?? ""
            case 2: snapshot = resolved.snapshot ?? ""
            case 0:
                // A fresh inspection can assign the same ordinal to a different
                // element. Only the caller can authorize rebinding that ref.
                throw AgentFailure(code: .staleRef, message: "Inspect the target again before acting.", actionId: actionId)
            default:
                let obsData = try daemonCallResult(
                    method: "inspect",
                    params: ["session": resolved.session, "epoch": epoch, "timeoutMs": command.timeoutMs], timeoutMs: 90_000
                )
                guard obsData.exitCode == 0,
                      let decoded = try? JSONDecoder().decode(InspectObservation.self, from: obsData.data),
                      faber_capture_identity_v1(decoded.session == resolved.session, !decoded.snapshot.isEmpty,
                          decoded.epoch == epoch, decoded.platform.rawValue == resolved.platform, true) else {
                    let line = String(decoding: obsData.data, as: UTF8.self)
                    return CLIOutput(stdout: line.hasSuffix("\n") ? line : line + "\n", stderr: "", exitCode: 1)
                }
                snapshot = decoded.snapshot
            }
            let actRequest = try ActRequest(
                session: resolved.session,
                epoch: epoch,
                snapshot: snapshot,
                actionId: actionId,
                action: action,
                expect: command.expectRoute.map { ActRequest.Expectation(route: $0) },
                timeoutMs: command.timeoutMs,
                thenInspect: command.thenInspect ? true : nil,
                mode: command.mode
            )
            let encoded = try JSONEncoder().encode(actRequest)
            guard let params = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
                throw CLIError.runtime("Unable to encode ActRequest.")
            }
            if let forwarded = try forward(method: "act", params: params, timeoutMs: Int(min(600_000, command.timeoutMs)) + 30_000) {
                guard forwarded.exitCode == 0 else { return forwarded }
                let receipt = try JSONDecoder().decode(ActReceipt.self, from: Data(forwarded.stdout.utf8))
                return CLIOutput(stdout: forwarded.stdout, stderr: forwarded.stderr,
                                 exitCode: Self.actExitCode(receipt: receipt, request: actRequest))
            }
        }
        let plane = try SharedWebControl.plane()
        let request = try SyncBridge.wait {
            try await plane.prepareAct(
                targetId: command.target,
                snapshot: command.snapshot,
                epoch: command.epoch,
                actionId: actionId,
                action: action,
                expectRoute: command.expectRoute,
                timeoutMs: command.timeoutMs,
                thenInspect: command.thenInspect
            )
        }
        let receipt = try SyncBridge.wait { try await plane.act(request) }
        let exit = Self.actExitCode(receipt: receipt, request: request)
        return emit(receipt, exit: exit, json: command.json, plain: "\(receipt.actionId) \(receipt.effect.rawValue) \(receipt.settle.rawValue)")
    }

    static func actExitCode(receipt: ActReceipt, request: ActRequest) -> Int32 {
        if receipt.outcome(for: request) != .failed { return 0 }
        // Only override settle == .timeout on native targets when --then-inspect actually
        // returned a linked post-action observation and verified effect without failing --expect-route.
        let linked = receipt.session == request.session && receipt.epoch == request.epoch
            && receipt.snapshot == request.snapshot && receipt.actionId == request.actionId
            && (receipt.observation.map { $0.session == receipt.session && $0.epoch == receipt.epoch && $0.platform != .web } ?? false)
        if request.thenInspect == true && linked && receipt.dispatch == .sent && receipt.effect == .verified {
            return 0
        }
        return 1
    }

    static func matrix(_ command: MatrixCommand) throws -> CLIOutput {
        if let parity = command.parity {
            return ParityCommands.run(parity)
        }
        let matrix = faber_web_matrix_v1(command.webObserve != nil, command.webRun != nil,
            command.manifest != nil || !command.scenarios.isEmpty || !command.targets.isEmpty)
        if matrix != 3 {
            guard matrix != 0 else {
                throw CLIError.usage("Use --web-observe or --web-run alone, without manifest filters.")
            }
            if command.critique || command.requireCritique {
                let errPayload: [String: Any] = [
                    "ok": false,
                    "exitCode": 1,
                    "error": "CRITIQUE_UNSUPPORTED_FOR_WEB_REPLAY",
                    "message": "--critique / --require-critique is not supported with --web-observe or --web-run.",
                ]
                let data = try JSONSerialization.data(withJSONObject: errPayload, options: [.sortedKeys])
                let text = String(decoding: data, as: UTF8.self) + "\n"
                return CLIOutput(
                    stdout: command.json ? text : "",
                    stderr: command.json ? "" : "CRITIQUE_UNSUPPORTED_FOR_WEB_REPLAY\n",
                    exitCode: 1
                )
            }
            let method: String, params: [String: Any]
            if let path = command.webObserve {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count <= 1_048_576,
                      let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      Set(parsed.keys) == ["required", "scenes"] else {
                    throw CLIError.usage("Expected a browser plan JSON file with required and scenes.")
                }
                method = "matrix.web.observe"
                params = parsed
            } else {
                method = "matrix.web.evaluate"
                params = ["runId": command.webRun ?? ""]
            }
            guard let result = try forward(method: method, params: params, timeoutMs: 900_000) else {
                throw CLIError.usage("Web matrix observation requires daemon control mode.")
            }
            return result
        }
        if FaberDaemonClient.controlMode() == "daemon" {
            guard let manifestPath = resolvedManifestPathIfPresent(explicit: command.manifest) else {
                throw CLIError.usage("matrix in daemon mode requires --manifest or faber.yaml in the current directory")
            }
            var params: [String: Any] = ["manifestPath": manifestPath]
            if !command.scenarios.isEmpty { params["scenarios"] = command.scenarios }
            if !command.targets.isEmpty { params["targets"] = command.targets }
            if let forwarded = try forward(method: "matrix.run", params: params, timeoutMs: 120_000) {
                let repoURL = URL(fileURLWithPath: manifestPath).deletingLastPathComponent()
                let headSha = RubricCritiqueCommands.gitHeadSHA(at: repoURL)
                if var copy = (try? JSONSerialization.jsonObject(with: Data(forwarded.stdout.utf8))) as? [String: Any] {
                    if let headSha {
                        if copy["headSha"] == nil { copy["headSha"] = headSha }
                        if (copy["ok"] as? Bool) == true && copy["visualEvidenceSha"] == nil {
                            copy["visualEvidenceSha"] = headSha
                        }
                    }
                    var mergedExit = forwarded.exitCode
                    if command.critique {
                        let rawCells = (copy["cells"] as? [[String: Any]]) ?? []
                        let realPlatform = rawCells.compactMap { $0["platform"] as? String }.first ?? "web"
                        let realPanels: [[String: Any]] = rawCells.compactMap { cell in
                            guard let imgPath = (cell["afterPath"] as? String) ?? (cell["imagePath"] as? String),
                                  !imgPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                return nil
                            }
                            return [
                                "panelId": (cell["id"] as? String) ?? "panel",
                                "imagePath": imgPath,
                                "route": (cell["route"] as? String) ?? "",
                                "theme": (cell["theme"] as? String) ?? "",
                            ]
                        }
                        let tmpPanels = FileManager.default.temporaryDirectory
                            .appendingPathComponent("faber-daemon-matrix-panels-\(UUID().uuidString).json")
                        defer { try? FileManager.default.removeItem(at: tmpPanels) }
                        let panelData = try JSONSerialization.data(withJSONObject: ["panels": realPanels])
                        try panelData.write(to: tmpPanels)
                        let (critiqueJSON, critiqueExit) = try RubricCritiqueCommands.runCritique(
                            platform: realPlatform,
                            repo: repoURL,
                            panelsJSON: tmpPanels,
                            authorFamily: command.authorFamily,
                            requireCritique: command.requireCritique
                        )
                        if let critiqueData = try? JSONEncoder().encode(critiqueJSON),
                           let critiqueObj = try? JSONSerialization.jsonObject(with: critiqueData) {
                            copy["critique"] = critiqueObj
                        }
                        if command.requireCritique && critiqueExit != 0 {
                            mergedExit = 1
                            copy["ok"] = false
                            copy["exitCode"] = 1
                            copy.removeValue(forKey: "visualEvidenceSha")
                        }
                    }
                    if command.json,
                       let outData = try? JSONSerialization.data(withJSONObject: copy, options: [.sortedKeys]),
                       let outStr = String(data: outData, encoding: .utf8) {
                        return CLIOutput(stdout: outStr + "\n", stderr: forwarded.stderr, exitCode: mergedExit)
                    }
                    return CLIOutput(stdout: forwarded.stdout, stderr: forwarded.stderr, exitCode: mergedExit)
                }
                return forwarded
            }
        }
        let loaded = try manifest(at: command.manifest)
        let repoURL: URL = {
            if let explicit = resolvedManifestPathIfPresent(explicit: command.manifest) {
                return URL(fileURLWithPath: explicit).deletingLastPathComponent()
            }
            return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).standardizedFileURL
        }()
        let plane = try SharedWebControl.plane()
        let cells = try SyncBridge.wait { try await plane.runMatrix(manifest: loaded, onlyScenarios: command.scenarios, onlyTargets: command.targets) }
        let allOK = cells.allSatisfy(\.ok)
        let headSha = RubricCritiqueCommands.gitHeadSHA(at: repoURL)
        var critiqueJSON: JSONValue?
        var critiqueExit: Int32 = 0
        if command.critique {
            // Only forward panels backed by actual captured image files (never opaque snapshot IDs).
            let panels: [[String: Any]] = []
            let tmpPanels = FileManager.default.temporaryDirectory
                .appendingPathComponent("faber-matrix-panels-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: tmpPanels) }
            let panelData = try JSONSerialization.data(withJSONObject: ["panels": panels])
            try panelData.write(to: tmpPanels)
            let platform = loaded.targets[cells.first?.target ?? ""]?.platform.rawValue ?? "web"
            let res = try RubricCritiqueCommands.runCritique(
                platform: platform,
                repo: repoURL,
                panelsJSON: tmpPanels,
                authorFamily: command.authorFamily,
                requireCritique: command.requireCritique
            )
            critiqueJSON = res.output
            critiqueExit = res.exitCode
        }
        let finalOK = allOK && (!command.requireCritique || critiqueExit == 0)
        let visualEvidenceSha = finalOK ? headSha : nil
        let receipt = MatrixReceipt(
            ok: finalOK,
            cells: cells,
            count: cells.count,
            headSha: headSha,
            visualEvidenceSha: visualEvidenceSha,
            critique: critiqueJSON
        )
        return emit(receipt, exit: finalOK ? 0 : 1, json: command.json, plain: "\(cells.count) cell(s)")
    }
}

extension CLIParser {
    static func parseApp(_ args: [String]) throws -> CLICommand {
        guard let verb = args.first else { throw CLIError.usage("Usage: faber app launch|kill|route|open") }
        if verb == "-h" || verb == "--help" { return .help(subcommand: "app") }
        var target: String?
        var manifest: String?
        var route: String?
        var url: String?
        var workspace: String?
        var lens: String?
        var json = false
        var i = 1
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "app") }
            guard let (flag, inline) = splitFlag(arg) else { throw CLIError.usage("Unexpected argument '\(arg)' for 'app'.") }
            switch flag {
            case "--target": target = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--manifest": manifest = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--route": route = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--url": url = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--workspace": workspace = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--lens": lens = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            default: throw CLIError.usage("Unknown option '\(flag)' for 'app'.")
            }
        }
        guard ["launch", "kill", "route", "open"].contains(verb) else {
            throw CLIError.usage("Unsupported app verb '\(verb)'. Valid verbs: launch, kill, route, open. Use 'faber build' for icon artifacts.")
        }
        return .app(.run(op: verb, target: target, manifest: manifest, route: route, url: url, workspace: workspace, lens: lens, json: json))
    }

    static func parseInspect(_ args: [String]) throws -> CLICommand {
        var target: String?
        var interactive = false
        var som = false
        var logs = false
        var after: UInt64?
        var depth: UInt?
        var limit = 50
        var mode: String?
        var includeImage: Bool?
        var imageFormat: String?
        var scale: Double?
        var roi: [Double]?
        var sinceSnapshot: String?
        var cacheTtlMs: Int?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--interactive" { interactive = true; i += 1; continue }
            if arg == "--som" { som = true; i += 1; continue }
            if arg == "--logs" { logs = true; i += 1; continue }
            if arg == "--no-image" { includeImage = false; i += 1; continue }
            if arg == "--include-image" { includeImage = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "inspect") }
            guard let (flag, inline) = splitFlag(arg) else { throw CLIError.usage("Unexpected argument '\(arg)' for 'inspect'.") }
            switch flag {
            case "--target": target = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--after": after = try uint64Value(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
            case "--depth": depth = try uintValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
            case "--limit": limit = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
            case "--mode":
                let val = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                guard val == "fast" || val == "evidence" else {
                    throw CLIError.usage("inspect --mode must be 'fast' or 'evidence'")
                }
                mode = val
            case "--include-image":
                let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                includeImage = try boolValue(flag, raw)
            case "--image-format":
                let val = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                guard ["png", "jpeg", "webp"].contains(val) else {
                    throw CLIError.usage("inspect --image-format must be 'png', 'jpeg', or 'webp'")
                }
                imageFormat = val
            case "--scale":
                let val = try doubleValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                guard val.isFinite, (0.1...2.0).contains(val) else {
                    throw CLIError.usage("inspect --scale must be within 0.1...2.0")
                }
                scale = val
            case "--roi":
                let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty }) else {
                    throw CLIError.usage("inspect --roi expects x,y,width,height")
                }
                let nums = try parts.map { try doubleValue(flag, $0) }
                guard nums.allSatisfy(\.isFinite), nums[2] > 0, nums[3] > 0 else {
                    throw CLIError.usage("inspect --roi width and height must be positive finite numbers")
                }
                roi = nums
            case "--since-snapshot":
                sinceSnapshot = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--cache-ttl-ms":
                let val = try intValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                guard (0...30_000).contains(val) else {
                    throw CLIError.usage("inspect --cache-ttl-ms must be 0...30000")
                }
                cacheTtlMs = val
            default: throw CLIError.usage("Unknown option '\(flag)' for 'inspect'.")
            }
        }
        guard let target else { throw CLIError.usage("inspect requires --target") }
        guard (1...200).contains(limit) else { throw CLIError.usage("inspect --limit must be 1...200") }
        return .inspect(InspectCommand(
            target: target,
            interactive: interactive,
            som: som,
            logs: logs,
            after: after,
            depth: depth,
            limit: limit,
            json: json,
            mode: mode,
            includeImage: includeImage,
            imageFormat: imageFormat,
            scale: scale,
            roi: roi,
            sinceSnapshot: sinceSnapshot,
            cacheTtlMs: cacheTtlMs
        ))
    }

    static func parseAct(_ args: [String]) throws -> CLICommand {
        var target: String?
        var op: String?
        var ref: String?
        var element: String?
        var norm: String?
        var xy: String?
        var endXY: String?
        var delta: String?
        var text: String?
        var key: String?
        var durationMs: UInt?
        var snapshot: String?
        var epoch: UInt64?
        var actionId: String?
        var expectRoute: String?
        var thenInspect = false
        var timeoutMs: UInt = 5_000
        var mode: String?
        var steps: String?
        var returnOnlyFinal = true
        var returnOnlyFinalExplicit = false
        var extract: [String] = []
        var extractExplicit = false
        var stopOnError = true
        var stopOnErrorExplicit = false
        var timeoutMsExplicit = false
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--then-inspect" { thenInspect = true; i += 1; continue }
            if arg == "--return-only-final" { returnOnlyFinal = true; returnOnlyFinalExplicit = true; i += 1; continue }
            if arg == "--no-return-only-final" { returnOnlyFinal = false; returnOnlyFinalExplicit = true; i += 1; continue }
            if arg == "--stop-on-error" { stopOnError = true; stopOnErrorExplicit = true; i += 1; continue }
            if arg == "--no-stop-on-error" { stopOnError = false; stopOnErrorExplicit = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "act") }
            if let (flag, inline) = splitFlag(arg) {
                switch flag {
                case "--target": target = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--ref": ref = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--element": element = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--norm": norm = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--xy": xy = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--end": endXY = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--delta": delta = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--text": text = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--key": key = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--duration-ms": durationMs = try uintValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                case "--snapshot": snapshot = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--epoch": epoch = try uint64Value(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                case "--action-id": actionId = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--expect-route": expectRoute = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--timeout-ms":
                    timeoutMs = try uintValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    timeoutMsExplicit = true
                case "--mode":
                    let val = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    guard val == "fast" || val == "evidence" else {
                        throw CLIError.usage("act --mode must be 'fast' or 'evidence'")
                    }
                    mode = val
                case "--steps":
                    steps = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                case "--return-only-final":
                    returnOnlyFinal = try boolValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    returnOnlyFinalExplicit = true
                case "--extract":
                    let raw = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("[") {
                        guard let parsed = try? JSONDecoder().decode([String].self, from: Data(trimmed.utf8)) else {
                            throw CLIError.usage("act --extract JSON must be an array of strings")
                        }
                        extract = parsed.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    } else {
                        extract = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    }
                    extractExplicit = true
                case "--stop-on-error":
                    stopOnError = try boolValue(flag, try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i))
                    stopOnErrorExplicit = true
                default: throw CLIError.usage("Unknown option '\(flag)' for 'act'.")
                }
            } else if op == nil {
                op = arg
                i += 1
            } else {
                throw CLIError.usage("Unexpected argument '\(arg)' for 'act'.")
            }
        }
        guard let target else { throw CLIError.usage("act requires --target") }
        if steps != nil {
            guard op == nil else {
                throw CLIError.usage("act --steps cannot be combined with a single-action operation '\(op ?? "")'")
            }
            let singleActionFlags: [(String, Any?)] = [
                ("--ref", ref), ("--element", element), ("--norm", norm), ("--xy", xy),
                ("--end", endXY), ("--delta", delta), ("--text", text), ("--key", key),
                ("--duration-ms", durationMs), ("--snapshot", snapshot), ("--epoch", epoch),
                ("--action-id", actionId), ("--expect-route", expectRoute),
            ]
            if let conflict = singleActionFlags.first(where: { $0.1 != nil })?.0 {
                throw CLIError.usage("act --steps cannot be combined with '\(conflict)'")
            }
            if thenInspect {
                throw CLIError.usage("act --steps cannot be combined with '--then-inspect'")
            }
            if timeoutMsExplicit {
                throw CLIError.usage("act --steps uses per-step timeoutMs; remove top-level '--timeout-ms'")
            }
        } else {
            guard op != nil else {
                throw CLIError.usage("act requires --target and an operation (or --steps)")
            }
            if returnOnlyFinalExplicit || extractExplicit || stopOnErrorExplicit {
                throw CLIError.usage("--return-only-final, --extract, and --stop-on-error require --steps")
            }
        }
        guard timeoutMs > 0 else { throw CLIError.usage("act --timeout-ms must be positive") }
        return .act(ActCommand(
            target: target,
            op: op,
            ref: ref,
            element: element,
            norm: norm,
            xy: xy,
            endXY: endXY,
            delta: delta,
            text: text,
            key: key,
            durationMs: durationMs,
            snapshot: snapshot,
            epoch: epoch,
            actionId: actionId,
            expectRoute: expectRoute,
            thenInspect: thenInspect,
            timeoutMs: timeoutMs,
            json: json,
            mode: mode,
            steps: steps,
            returnOnlyFinal: returnOnlyFinal,
            extract: extract,
            stopOnError: stopOnError
        ))
    }

    static func parseMatrix(_ args: [String]) throws -> CLICommand {
        var manifest: String?
        var webObserve: String?, webRun: String?, parity: String?
        var scenarios: [String] = []
        var targets: [String] = []
        var hasOtherOptions = false
        var critique = false
        var requireCritique = false
        var authorFamily: String?
        var json = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--json" { json = true; i += 1; continue }
            if arg == "--critique" { critique = true; hasOtherOptions = true; i += 1; continue }
            if arg == "--require-critique" { requireCritique = true; critique = true; hasOtherOptions = true; i += 1; continue }
            if arg == "-h" || arg == "--help" { return .help(subcommand: "matrix") }
            guard let (flag, inline) = splitFlag(arg) else { throw CLIError.usage("Unexpected argument '\(arg)' for 'matrix'.") }
            switch flag {
            case "--parity":
                guard parity == nil else { throw ParityCommands.InvalidRequest("Supply exactly one --parity request.") }
                do {
                    parity = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
                } catch {
                    throw ParityCommands.InvalidRequest("Supply a JSON object, an HTTP or HTTPS URL, or - for stdin.")
                }
                continue
            case "--web-observe" where webObserve == nil: webObserve = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--web-run" where webRun == nil: webRun = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--manifest": manifest = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--author-family": authorFamily = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i)
            case "--scenarios":
                scenarios = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            case "--targets":
                targets = try consumeValue(flag: flag, inlineValue: inline, args: args, index: &i).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            default: throw CLIError.usage("Unknown option '\(flag)' for 'matrix'.")
            }
            hasOtherOptions = true
        }
        if let parity {
            guard !hasOtherOptions else {
                throw ParityCommands.InvalidRequest("Use --parity without other matrix options.")
            }
            return .matrix(MatrixCommand(manifest: nil, scenarios: [], targets: [], json: json,
                                         parity: try ParityCommands.parse(parity)))
        }
        return .matrix(MatrixCommand(manifest: manifest, scenarios: scenarios, targets: targets, json: json,
                                     webObserve: webObserve, webRun: webRun,
                                     critique: critique, requireCritique: requireCritique, authorFamily: authorFamily))
    }
}

private func describedCommands(_ manifest: FaberManifest, op: String, target: String?) -> [String] {
    guard let target, let item = manifest.targets[target] else { return [] }
    switch op {
    case "build": return item.build?.argv ?? []
    case "install": return item.install?.argv ?? []
    case "seed": return manifest.fixtures.values.compactMap { $0[target]?.seed?.argv }.first ?? []
    default: return []
    }
}

private func makeAction(_ command: ActCommand) throws -> ActRequest.Action {
    guard let rawOp = command.op, let op = ActRequest.Action.Operation(rawValue: rawOp) else {
        throw CLIError.usage("Unknown act operation '\(command.op ?? "")'.")
    }
    return try ActRequest.Action(
        op: op,
        ref: command.ref,
        target: command.element,
        norm: try pair(command.norm, name: "--norm"),
        xy: try pair(command.xy, name: "--xy"),
        endXY: try pair(command.endXY, name: "--end"),
        delta: try pair(command.delta, name: "--delta"),
        text: command.text,
        key: command.key,
        durationMs: command.durationMs
    )
}

private func boolValue(_ flag: String, _ raw: String) throws -> Bool {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "true", "1", "yes": return true
    case "false", "0", "no": return false
    default: throw CLIError.usage("\(flag) expects true or false (got '\(raw)')")
    }
}

private func pair(_ raw: String?, name: String) throws -> [Double]? {
    guard let raw else { return nil }
    let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else {
        throw CLIError.usage("\(name) expects x,y")
    }
    return [x, y]
}

private struct AppCommandReceipt: Codable {
    var ok: Bool
    var op: String
    var executed: Bool
    var commands: [String]
    var exitCode: Int
    var detail: String
}

struct MatrixReceipt: Codable, Equatable, Sendable {
    var ok: Bool
    var cells: [MatrixCellReceipt]
    var count: Int
    var headSha: String? = nil
    var visualEvidenceSha: String? = nil
    var critique: JSONValue? = nil
}

private struct AppOpenReceipt: Codable {
    var ok: Bool
    var seq: UInt64
    var requestId: String
    var manifestPath: String
    var projectId: String
    var projectName: String
    var workspace: String?
    var lens: String?
    var statePath: String
    var deliveredTo: String
}
