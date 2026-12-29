import FaberIconCore
import FaberRust
import FaberCore
import FaberCore
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import FaberSpecRegistry
import Foundation

// MARK: - Typed MCP-to-CLICommand Builders

extension MCPServer {
    static func buildTargetCommand(_ arguments: [String: Any]) throws -> CLICommand {
        guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
            throw MCPDispatchError("Missing target op.", hint: "Provide 'op' (list, smoke, input, console.input, overlay.activate, overlay.status, overlay.dismiss, annotation.create, annotation.list, annotation.replay, up, down, set, snapshot, restore, suspend, resume, provision, import).")
        }
        let id = MCPTransport.nonEmptyString(arguments["id"] ?? arguments["target"]) ?? "web"
        if let operation = ConsoleOperation(rawValue: op) {
            guard arguments.allSatisfy({ key, value in
                key == "op" || key == "request"
                    || (["dryRun", "parity", "faultMatrix", "behavioralParity"].contains(key) && (value as? Bool) == false)
                    || (value is NSNull && [
                        "name", "path", "sha256", "channel", "fromLan", "dryRun", "id", "target", "session", "epoch",
                        "action", "url", "platform", "device", "bundleId", "posture", "manifest", "parity", "faultMatrix", "behavioralParity", "route",
                        "routeId", "background", "priority", "width", "height", "theme"
                    ].contains(key))
            }) else {
                throw MCPDispatchError("Unexpected console argument.", hint: "Use only op and request.")
            }
            guard let body = arguments["request"] as? [String: Any] else {
                throw MCPDispatchError("Missing console request.", hint: "Provide request with session and epoch.")
            }
            return try ConsoleCommand.make(operation, JSONSerialization.data(withJSONObject: body))
        }
        switch op {
        case "input", "console.input":
            return try PreviewInputCommand.build(arguments)
        case "smoke":
            func optionalBool(_ key: String) throws -> Bool {
                guard let raw = arguments[key], !(raw is NSNull) else { return false }
                guard let value = raw as? Bool else {
                    throw MCPDispatchError("Invalid boolean for '\(key)'.", hint: "Pass true or false for \(key).")
                }
                return value
            }
            let parity = try optionalBool("parity")
            let faultMatrix = try optionalBool("faultMatrix")
            let behavioralParity = try optionalBool("behavioralParity")
            let suppliedTarget = MCPTransport.nonEmptyString(arguments["id"] ?? arguments["target"])
            let suppliedManifest = MCPTransport.nonEmptyString(arguments["manifest"])
            if parity || faultMatrix || behavioralParity {
                guard suppliedTarget == nil, suppliedManifest == nil else {
                    throw MCPDispatchError(
                        "Cannot combine id/target or manifest with parity/faultMatrix/behavioralParity smoke.",
                        hint: "Omit id/target and manifest for global smoke gates, or omit those flags to smoke a specific target."
                    )
                }
                return .target(.smokeMatrix(
                    parity: parity,
                    faultMatrix: faultMatrix,
                    behavioralParity: behavioralParity,
                    observationsPath: MCPTransport.nonEmptyString(arguments["observations"])
                ))
            }
            guard let target = suppliedTarget, let path = suppliedManifest else {
                throw MCPDispatchError("Missing smoke target or manifest.", hint: "Provide id and manifest, or set parity/faultMatrix/behavioralParity to true.")
            }
            return .target(.smoke(id: target, manifest: path))
        case "list":
            return .target(.list(json: true))
        case "provision":
            guard let platform = MCPTransport.nonEmptyString(arguments["platform"]) else {
                throw MCPDispatchError("A platform is required for target provision.", hint: "Provide 'platform' (e.g. web, macos, linux, windows, ios, android, harmony).")
            }
            return .target(.provision(
                platform: platform,
                name: MCPTransport.nonEmptyString(arguments["name"]),
                channel: MCPTransport.nonEmptyString(arguments["channel"]) ?? "stable",
                fromLan: MCPTransport.nonEmptyString(arguments["fromLan"]),
                dryRun: (try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")) == true,
                json: true
            ))
        case "import":
            guard let platform = MCPTransport.nonEmptyString(arguments["platform"]) else {
                throw MCPDispatchError("A platform is required for target import.", hint: "Provide 'platform' (e.g. web, macos, linux, windows, ios, android, harmony).")
            }
            return .target(.importImage(
                platform: platform,
                path: MCPTransport.nonEmptyString(arguments["path"]) ?? "",
                name: MCPTransport.nonEmptyString(arguments["name"]),
                sha256: MCPTransport.nonEmptyString(arguments["sha256"]),
                dryRun: (try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")) == true,
                json: true
            ))
        case "up":
            let path = MCPTransport.nonEmptyString(arguments["manifest"])
            let loaded = path != nil ? try manifest(at: path) : try? manifest(at: nil)
            if loaded?.targets[id]?.desktop != nil {
                var options = ["up", "--id", id, "--json"]
                for (key, flag) in [("manifest", "--manifest"), ("device", "--device"), ("posture", "--posture"),
                                    ("url", "--url"), ("bundleId", "--bundle-id")] {
                    if let value = MCPTransport.nonEmptyString(arguments[key]) { options += [flag, value] }
                }
                for key in ["width", "height"] {
                    if let value = try MCPTransport.strictIntArg(arguments[key], name: key) { options += ["--" + key, String(value)] }
                }
                return try CLIParser.parseTarget(options)
            }
            return .target(.up(
                id: id,
                url: MCPTransport.nonEmptyString(arguments["url"]) ?? "about:blank",
                width: (try MCPTransport.strictIntArg(arguments["width"], name: "width")) ?? 1440,
                height: (try MCPTransport.strictIntArg(arguments["height"], name: "height")) ?? 900,
                platform: MCPTransport.nonEmptyString(arguments["platform"]) ?? "web",
                manifest: MCPTransport.nonEmptyString(arguments["manifest"]),
                device: MCPTransport.nonEmptyString(arguments["device"]),
                posture: MCPTransport.nonEmptyString(arguments["posture"]),
                bundleId: MCPTransport.nonEmptyString(arguments["bundleId"]),
                json: true
            ))
        case "down":
            return .target(.down(id: id, json: true))
        case "set":
            let viewport = try ["width", "height"].compactMap { try MCPTransport.strictIntArg(arguments[$0], name: $0) }
            let priority = try MCPTransport.strictIntArg(arguments["priority"], name: "priority")
            let background = try MCPTransport.strictBoolArg(arguments["background"], name: "background")
            let other = ["theme", "route", "routeId", "posture"].contains { arguments[$0] != nil }
            switch faber_mcp_set_v1(arguments["width"] != nil, arguments["height"] != nil,
                                    background != nil || priority != nil, other) {
            case 2: return .target(.activity(id: id, background: background ?? false, priority: priority ?? 0, json: true))
            case 1: break
            default: throw MCPDispatchError("Supply width and height together. Send activity changes separately.")
            }
            return .target(.set(
                id: id,
                theme: MCPTransport.nonEmptyString(arguments["theme"]),
                route: MCPTransport.nonEmptyString(arguments["route"] ?? arguments["routeId"]),
                posture: MCPTransport.nonEmptyString(arguments["posture"]),
                viewport: viewport.isEmpty ? nil : viewport,
                manifest: MCPTransport.nonEmptyString(arguments["manifest"]),
                json: true
            ))
        case "snapshot":
            return .target(.snapshot(id: id, json: true))
        case "restore", "suspend", "resume":
            return .target(.lifecycle(op: op, id: id, json: true))
        case "onboard.apply":
            let req = try strictObjectArg(arguments["onboardRequest"], name: "onboardRequest")
            return .onboard(.apply(OnboardApplyRequest(
                projectDir: try MCPTransport.strictOptionalStringArg(req["dir"], name: "onboardRequest.dir"),
                platforms: (try MCPTransport.stringArrayArg(req["platforms"], name: "onboardRequest.platforms")) ?? [],
                dryRun: (try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")) ?? true,
                autoAcceptLocal: (try MCPTransport.strictBoolArg(req["autoAcceptLocal"], name: "onboardRequest.autoAcceptLocal")) == true,
                skipDownloads: (try MCPTransport.strictBoolArg(req["skipDownloads"], name: "onboardRequest.skipDownloads")) ?? true,
                fixSafe: (try MCPTransport.strictBoolArg(req["fixSafe"], name: "onboardRequest.fixSafe")) == true,
                preferLan: (try MCPTransport.strictBoolArg(req["preferLan"], name: "onboardRequest.preferLan")) == true,
                allowDownloads: (try MCPTransport.strictBoolArg(req["allowDownloads"], name: "onboardRequest.allowDownloads")) == true,
                resume: (try MCPTransport.strictBoolArg(req["resume"], name: "onboardRequest.resume")) == true
            ), json: true))
        case "onboard.pair":
            let req = try strictObjectArg(arguments["onboardRequest"], name: "onboardRequest")
            return .onboard(.pair(
                discover: (try MCPTransport.strictBoolArg(req["discover"], name: "onboardRequest.discover")) == true,
                host: MCPTransport.nonEmptyString(req["host"]),
                platforms: (try MCPTransport.stringArrayArg(req["platforms"], name: "onboardRequest.platforms")) ?? [],
                installHelpers: (try MCPTransport.strictBoolArg(req["installHelpers"], name: "onboardRequest.installHelpers")) == true,
                dryRun: (try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")) ?? true,
                json: true
            ))
        case "onboard.ai":
            let req = try strictObjectArg(arguments["onboardRequest"], name: "onboardRequest")
            return .onboard(.ai(
                action: MCPTransport.nonEmptyString(req["aiAction"]) ?? "status",
                provider: MCPTransport.nonEmptyString(req["provider"]),
                kind: MCPTransport.nonEmptyString(req["kind"]),
                baseURL: MCPTransport.nonEmptyString(req["baseURL"]),
                model: MCPTransport.nonEmptyString(req["model"]),
                allowCloudAI: (try MCPTransport.strictBoolArg(req["allowCloudAI"], name: "onboardRequest.allowCloudAI")) == true,
                json: true
            ))
        case "onboard.project":
            let req = try strictObjectArg(arguments["onboardRequest"], name: "onboardRequest")
            return .onboard(.project(
                dir: try MCPTransport.strictOptionalStringArg(req["dir"], name: "onboardRequest.dir"),
                write: (try MCPTransport.strictBoolArg(req["write"], name: "onboardRequest.write")) == true,
                repair: (try MCPTransport.strictBoolArg(req["repair"], name: "onboardRequest.repair")) == true,
                dryRun: (try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")) ?? true,
                json: true
            ))
        default:
            throw MCPDispatchError("Unknown target op '\(op)'.")
        }
    }

    private static func strictObjectArg(_ value: Any?, name: String) throws -> [String: Any] {
        guard let value else { return [:] }
        guard let obj = value as? [String: Any] else {
            throw MCPDispatchError("Argument '\(name)' must be a JSON object.")
        }
        return obj
    }

    static func buildBaselineCommand(_ arguments: [String: Any]) throws -> CLICommand {
        guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
            throw MCPDispatchError("Missing baseline op.", hint: "Provide 'op': save, check, or list.")
        }
        let ignores = try MCPTransport.parseIgnoreRegions(arguments["ignore"])
        switch op {
        case "save":
            guard let image = MCPTransport.nonEmptyString(arguments["image"]),
                  let platform = MCPTransport.nonEmptyString(arguments["platform"]),
                  let name = MCPTransport.nonEmptyString(arguments["name"])
            else {
                throw MCPDispatchError("Baseline save needs image, platform, and name.", hint: "Provide 'image', 'platform', and 'name'.")
            }
            return .baseline(.save(
                imagePath: image,
                platform: platform,
                name: name,
                theme: MCPTransport.nonEmptyString(arguments["theme"]) ?? "light",
                posture: MCPTransport.nonEmptyString(arguments["posture"]) ?? "default",
                dirPath: MCPTransport.nonEmptyString(arguments["dir"]),
                scale: 1.0,
                ignoreRegions: ignores,
                json: true
            ))
        case "check":
            guard let image = MCPTransport.nonEmptyString(arguments["image"]),
                  let platform = MCPTransport.nonEmptyString(arguments["platform"]),
                  let name = MCPTransport.nonEmptyString(arguments["name"])
            else {
                throw MCPDispatchError("Baseline check needs image, platform, and name.", hint: "Provide 'image', 'platform', and 'name'.")
            }
            return .baseline(.check(
                imagePath: image,
                platform: platform,
                name: name,
                theme: MCPTransport.nonEmptyString(arguments["theme"]) ?? "light",
                posture: MCPTransport.nonEmptyString(arguments["posture"]) ?? "default",
                dirPath: MCPTransport.nonEmptyString(arguments["dir"]),
                threshold: (try MCPTransport.strictNumberArg(arguments["threshold"], name: "threshold")) ?? VisualDiffEngine.defaultThreshold,
                minSSIM: (try MCPTransport.strictNumberArg(arguments["minSsim"], name: "minSsim")) ?? VisualDiffEngine.defaultSSIMThreshold,
                heatmapPath: MCPTransport.nonEmptyString(arguments["heatmap"]),
                contactSheetPath: MCPTransport.nonEmptyString(arguments["out"]),
                ignoreRegions: ignores,
                json: true
            ))
        case "list":
            return .baseline(.list(
                platform: MCPTransport.nonEmptyString(arguments["platform"]),
                dirPath: MCPTransport.nonEmptyString(arguments["dir"]),
                json: true
            ))
        default:
            throw MCPDispatchError("Unknown baseline op '\(op)'.", hint: "Valid ops: save, check, list.")
        }
    }

    static func buildAuditCommand(_ arguments: [String: Any]) throws -> CLICommand {
        let isAssets = (try MCPTransport.strictBoolArg(arguments["assets"], name: "assets")) == true
        let isRubric = (try MCPTransport.strictBoolArg(arguments["rubric"], name: "rubric")) == true
        let path = MCPTransport.nonEmptyString(arguments["path"] ?? arguments["targetPath"])
        let target = MCPTransport.nonEmptyString(arguments["target"])
        let manifest = MCPTransport.nonEmptyString(arguments["manifest"])
        let bundle = MCPTransport.nonEmptyString(arguments["bundle"])
        let geometry = MCPTransport.nonEmptyString(arguments["geometryJson"] ?? arguments["inspectJson"])
        let image = MCPTransport.nonEmptyString(arguments["image"])

        let scope = faber_mcp_scope_v1(isAssets, path != nil, target != nil, manifest != nil,
                                       isRubric, bundle != nil || geometry != nil || image != nil)
        guard scope != 0 else {
            throw MCPDispatchError(
                "faber_audit requires an explicit scope to prevent unbounded workspace scans.",
                code: "USAGE_ERROR",
                hint: "Provide at least one of: path, target, manifest, bundle, inspectJson, or set assets: true / rubric: true.",
                retryable: false,
                exitCode: 2
            )
        }
        if scope == 1 || scope == 2 {
            guard let assetPath = path ?? target else {
                throw MCPDispatchError("faber_audit(assets: true) requires 'path'.", hint: "Provide 'path' pointing to the icon/asset directory to audit.")
            }
            return .assetAudit(AssetAuditCommand(path: assetPath, platform: MCPTransport.nonEmptyString(arguments["platform"]), json: true))
        }
        let explicitPlatform = MCPTransport.nonEmptyString(arguments["platform"])
        let auditMode = MCPTransport.nonEmptyString(arguments["mode"])
        if let auditMode, auditMode != "fast", auditMode != "evidence" {
            throw MCPDispatchError("Argument 'mode' must be 'fast' or 'evidence'.")
        }
        let isLive = (try MCPTransport.strictBoolArg(arguments["live"], name: "live")) == true
        let isRequireCritique = (try MCPTransport.strictBoolArg(arguments["requireCritique"], name: "requireCritique")) == true
        let isCritique = (try MCPTransport.strictBoolArg(arguments["critique"], name: "critique")) == true || isRequireCritique
        let manifestTarget = scope == 4 && !isLive
        return .higAudit(HIGAuditCommand(
            targetPath: path,
            targetId: target,
            manifestPath: manifest,
            geometryJSON: geometry,
            bundlePath: bundle,
            imagePath: image,
            includeInferred: (try MCPTransport.strictBoolArg(arguments["includeInferred"], name: "includeInferred")) == true,
            platform: explicitPlatform ?? "web",
            platformExplicit: explicitPlatform != nil,
            staticAudit: (try MCPTransport.strictBoolArg(arguments["static"], name: "static")) == true || manifestTarget,
            liveAudit: isLive,
            rubric: isRubric,
            strict: (try MCPTransport.strictBoolArg(arguments["strict"], name: "strict")) == true,
            changedOnly: (try MCPTransport.strictBoolArg(arguments["changedOnly"], name: "changedOnly")) == true,
            baseline: MCPTransport.nonEmptyString(arguments["baseline"]),
            maxSuppressions: try {
                let val = try MCPTransport.strictIntArg(arguments["maxSuppressions"], name: "maxSuppressions")
                if let val, val < 0 {
                    throw MCPDispatchError("Argument 'maxSuppressions' must be a non-negative integer.", code: "USAGE_ERROR", retryable: false, exitCode: 2)
                }
                return val
            }(),
            requireFull: (try MCPTransport.strictBoolArg(arguments["requireFull"], name: "requireFull")) == true,
            evidenceReceipt: MCPTransport.nonEmptyString(arguments["evidenceReceipt"]),
            critique: isCritique,
            requireCritique: isRequireCritique,
            authorFamily: MCPTransport.nonEmptyString(arguments["authorFamily"]),
            json: true,
            mode: auditMode
        ))
    }

    static func buildCheckCommand(_ arguments: [String: Any]) throws -> CLICommand {
        let dir = MCPTransport.nonEmptyString(arguments["dir"] ?? arguments["path"])
        let rawPlatform = MCPTransport.nonEmptyString(arguments["platform"])
        var mappedPlatform: String?
        if let rawPlatform {
            let norm = rawPlatform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let mapped = norm == "harmonyos" ? "harmony" : norm
            _ = try CLIParser.parsePlatformID(mapped)
            mappedPlatform = mapped
        }
        let maxSuppressions = try MCPTransport.strictIntArg(arguments["maxSuppressions"], name: "maxSuppressions")
        if let maxSuppressions, maxSuppressions < 0 {
            throw MCPDispatchError("Argument 'maxSuppressions' must be a non-negative integer.", code: "USAGE_ERROR", retryable: false, exitCode: 2)
        }
        return .check(CheckCommand(
            directory: dir,
            platform: mappedPlatform,
            host: MCPTransport.nonEmptyString(arguments["host"]),
            changedOnly: (try MCPTransport.strictBoolArg(arguments["changedOnly"], name: "changedOnly")) == true,
            noAssets: (try MCPTransport.strictBoolArg(arguments["noAssets"], name: "noAssets")) == true,
            native: (try MCPTransport.strictBoolArg(arguments["native"], name: "native")) == true,
            updateSnapshots: (try MCPTransport.strictBoolArg(arguments["updateSnapshots"], name: "updateSnapshots")) == true,
            maxSuppressions: maxSuppressions,
            strict: (try MCPTransport.strictBoolArg(arguments["strict"], name: "strict")) == true,
            evidenceReceipt: MCPTransport.nonEmptyString(arguments["evidenceReceipt"]),
            json: true
        ))
    }

    static func buildHIGCommand(_ arguments: [String: Any]) throws -> CLICommand {
        guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
            throw MCPDispatchError("Missing hig op.", hint: "Provide 'op': eras, list, rule, crosswalk, search, brief, learn, or promote.")
        }
        switch op {
        case "eras":
            return .hig(.eras(path: MCPTransport.nonEmptyString(arguments["manifest"]), json: true))
        case "brief":
            guard let platform = MCPTransport.nonEmptyString(arguments["platform"]),
                  let surfaces = MCPTransport.nonEmptyString(arguments["surface"])
            else {
                throw MCPDispatchError("faber_hig(op='brief') requires 'platform' and 'surface'.")
            }
            return .higImmunity(.brief(HIGBriefCommand(
                platform: platform,
                surfaces: surfaces,
                guidelines: MCPTransport.nonEmptyString(arguments["guidelines"]),
                stacks: MCPTransport.nonEmptyString(arguments["stacks"]),
                json: true
            )))
        case "learn", "promote":
            let cmd = HIGFlywheelCommand(
                id: MCPTransport.nonEmptyString(arguments["id"]) ?? "",
                inbox: MCPTransport.nonEmptyString(arguments["inbox"]) ?? "",
                platform: MCPTransport.nonEmptyString(arguments["platform"]) ?? "",
                note: MCPTransport.nonEmptyString(arguments["note"]) ?? "",
                tier: MCPTransport.nonEmptyString(arguments["tier"]) ?? "assets",
                ruleID: MCPTransport.nonEmptyString(arguments["ruleId"]) ?? "",
                bad: MCPTransport.nonEmptyString(arguments["bad"]),
                good: MCPTransport.nonEmptyString(arguments["good"]),
                clean: MCPTransport.nonEmptyString(arguments["clean"]),
                title: MCPTransport.nonEmptyString(arguments["title"]) ?? "",
                citation: MCPTransport.nonEmptyString(arguments["citation"]) ?? "",
                citationSHA256: MCPTransport.nonEmptyString(arguments["citationSha256"]) ?? "",
                observedSHA256: MCPTransport.nonEmptyString(arguments["observedSha256"]) ?? "",
                threshold: MCPTransport.nonEmptyString(arguments["threshold"]) ?? "",
                since: MCPTransport.nonEmptyString(arguments["since"]) ?? "",
                nativeFix: MCPTransport.nonEmptyString(arguments["nativeFix"]) ?? "",
                golden: MCPTransport.nonEmptyString(arguments["golden"]) ?? "",
                detect: MCPTransport.nonEmptyString(arguments["detect"]) ?? "",
                confidence: MCPTransport.nonEmptyString(arguments["confidence"]) ?? "measured",
                apply: (try MCPTransport.strictBoolArg(arguments["apply"], name: "apply")) == true,
                rules: MCPTransport.nonEmptyString(arguments["rules"]),
                json: true
            )
            return .higImmunity(op == "learn" ? .learn(cmd) : .promote(cmd))
        case "list":
            let limit = try MCPTransport.strictIntArg(arguments["limit"], name: "limit")
            if faber_portable_page_v1(limit != nil, Int64(limit ?? 0), 0, 0).status == 1 {
                throw MCPDispatchError("Argument 'limit' must be in 1...500.")
            }
            let offset = try MCPTransport.strictIntArg(arguments["offset"], name: "offset")
            if faber_portable_page_v1(false, 0, Int64(offset ?? 0), 0).status == 2 {
                throw MCPDispatchError("Argument 'offset' must be >= 0.")
            }
            let fullFlag = (try MCPTransport.strictBoolArg(arguments["full"], name: "full")) == true
            let compactFlag = try MCPTransport.strictBoolArg(arguments["compact"], name: "compact")
            let full = fullFlag || compactFlag == false
            return .hig(.list(
                platform: MCPTransport.nonEmptyString(arguments["platform"]),
                limit: limit,
                offset: offset,
                compact: !full,
                json: true
            ))
        case "search":
            guard let query = MCPTransport.nonEmptyString(arguments["query"]) else {
                throw MCPDispatchError("faber_hig(op='search') requires 'query'.")
            }
            let limit = try MCPTransport.strictIntArg(arguments["limit"], name: "limit")
            if faber_portable_page_v1(limit != nil, Int64(limit ?? 0), 0, 0).status == 1 {
                throw MCPDispatchError("Argument 'limit' must be in 1...500.")
            }
            let offset = try MCPTransport.strictIntArg(arguments["offset"], name: "offset")
            if faber_portable_page_v1(false, 0, Int64(offset ?? 0), 0).status == 2 {
                throw MCPDispatchError("Argument 'offset' must be >= 0.")
            }
            let fullFlag = (try MCPTransport.strictBoolArg(arguments["full"], name: "full")) == true
            let compactFlag = try MCPTransport.strictBoolArg(arguments["compact"], name: "compact")
            let full = fullFlag || compactFlag == false
            return .hig(.search(
                query: query,
                platform: MCPTransport.nonEmptyString(arguments["platform"]),
                limit: limit,
                offset: offset,
                compact: !full,
                json: true
            ))
        case "rule":
            guard let id = MCPTransport.nonEmptyString(arguments["id"]) else {
                throw MCPDispatchError("faber_hig(op='rule') requires 'id'.")
            }
            return .hig(.rule(id: id, platform: MCPTransport.nonEmptyString(arguments["platform"]), json: true))
        case "crosswalk":
            guard let pattern = MCPTransport.nonEmptyString(arguments["pattern"]) else {
                throw MCPDispatchError("faber_hig(op='crosswalk') requires 'pattern'.")
            }
            return .hig(.crosswalk(pattern: pattern, json: true))
        default:
            throw MCPDispatchError("Unknown hig op '\(op)'.", hint: "Valid ops: eras, list, rule, crosswalk, search, brief, learn, promote.")
        }
    }

    static func buildPinsCommand(_ arguments: [String: Any]) throws -> CLICommand {
        guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
            throw MCPDispatchError("Missing pins op.", hint: "Provide 'op': list, add, verify, resolve, or export.")
        }
        switch op {
        case "list":
            return .pins(.list(json: true))
        case "add":
            let device = MCPTransport.nonEmptyString(arguments["device"]) ?? "desktop"
            let desktop = DevicePosture.desktop.defaultViewport
            let viewport = device == "phone" ? [390, 844] : [desktop.width, desktop.height]
            let add = PinsAdd(
                project: MCPTransport.nonEmptyString(arguments["project"]) ?? "project",
                session: MCPTransport.nonEmptyString(arguments["session"]) ?? "local",
                target: MCPTransport.nonEmptyString(arguments["target"]) ?? "web",
                platform: MCPTransport.nonEmptyString(arguments["platform"]) ?? "web",
                device: device,
                screen: MCPTransport.nonEmptyString(arguments["screen"]) ?? "home",
                nx: (try MCPTransport.strictNumberArg(arguments["nx"], name: "nx")) ?? 0.5,
                ny: (try MCPTransport.strictNumberArg(arguments["ny"], name: "ny")) ?? 0.5,
                note: MCPTransport.nonEmptyString(arguments["note"]),
                role: MCPTransport.nonEmptyString(arguments["role"]),
                name: MCPTransport.nonEmptyString(arguments["name"]),
                viewport: viewport
            )
            return .pins(.add(add, json: true))
        case "verify":
            guard let id = MCPTransport.nonEmptyString(arguments["id"]) else {
                throw MCPDispatchError("faber_pins(op='verify') requires 'id'.")
            }
            return .pins(.verify(id: id, state: MCPTransport.nonEmptyString(arguments["state"]), json: true))
        case "resolve":
            guard let id = MCPTransport.nonEmptyString(arguments["id"]) else {
                throw MCPDispatchError("faber_pins(op='resolve') requires 'id'.")
            }
            return .pins(.resolve(id: id, sha: MCPTransport.nonEmptyString(arguments["sha"]), json: true))
        case "export":
            return .pins(.export(format: MCPTransport.nonEmptyString(arguments["format"]) ?? "agent-brief", json: true))
        default:
            throw MCPDispatchError("Unknown pins op '\(op)'.")
        }
    }

    static func buildIconCommand(_ arguments: [String: Any]) throws -> CLICommand {
        guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
            throw MCPDispatchError("Missing icon op.", hint: "Provide 'op': targets, init, edit, discover, compare, validate, build, import-foreground, or sample-background.")
        }
        switch op {
        case "compare":
            let values = arguments["args"] is NSNull ? nil : arguments["args"]
            guard let args = (values ?? [String]()) as? [String] else {
                throw MCPDispatchError("Comparison args must be an array of strings.")
            }
            return .iconCompare(action: MCPTransport.nonEmptyString(arguments["action"]) ?? "list",
                                args: args, statePath: MCPTransport.nonEmptyString(arguments["state"]), json: true)
        case "targets":
            return .targets(json: true)
        case "init":
            guard let dir = MCPTransport.nonEmptyString(arguments["dir"] ?? arguments["out"]) else {
                throw MCPDispatchError("faber_icon(op='init') requires 'dir'.", hint: "Provide 'dir' for the new icon project directory.")
            }
            let material = try CLIParser.parseMaterial(MCPTransport.nonEmptyString(arguments["material"]) ?? "editorial")
            return .initProject(
                directory: dir,
                name: MCPTransport.nonEmptyString(arguments["name"]),
                material: material,
                appId: MCPTransport.nonEmptyString(arguments["appId"]),
                force: (try MCPTransport.strictBoolArg(arguments["force"], name: "force")) == true,
                json: true
            )
        case "edit":
            guard let path = MCPTransport.nonEmptyString(arguments["input"]),
                  let operation = MCPTransport.nonEmptyString(arguments["edit"]) else {
                throw MCPDispatchError("Missing icon edit input.", hint: "Supply input project path and edit JSON.")
            }
            let write = (try MCPTransport.strictBoolArg(arguments["write"], name: "write")) == true
            let preview = (try MCPTransport.strictBoolArg(arguments["preview"], name: "preview")) == true
            if preview && write {
                throw MCPDispatchError("Cannot combine 'preview: true' with 'write: true'.", hint: "Use preview for dry-run inspection or write to persist atomically.")
            }
            let expectedDigest: String?
            if let rawDigest = arguments["expectedDigest"], !(rawDigest is NSNull) {
                guard let digest = MCPTransport.nonEmptyString(rawDigest) else {
                    throw MCPDispatchError("Argument 'expectedDigest' must be a non-empty SHA-256 string when provided.")
                }
                expectedDigest = digest
            } else {
                expectedDigest = nil
            }
            return .iconEdit(
                path: path,
                operation: operation,
                write: write,
                preview: preview,
                expectedBaseDigest: expectedDigest
            )
        case "discover":
            let dir = MCPTransport.nonEmptyString(arguments["dir"] ?? arguments["input"]) ?? FileManager.default.currentDirectoryPath
            return .iconDiscover(directory: dir, json: true)
        case "validate":
            guard let input = MCPTransport.nonEmptyString(arguments["input"]) else {
                throw MCPDispatchError("faber_icon(op='validate') requires 'input'.", hint: "Provide 'input' path to faber.json or .icon bundle.")
            }
            return .validate(inputPath: input, json: true)
        case "build":
            guard let input = MCPTransport.nonEmptyString(arguments["input"]),
                  let out = MCPTransport.nonEmptyString(arguments["out"])
            else {
                throw MCPDispatchError("faber_icon(op='build') requires 'input' and 'out'.", hint: "Provide 'input' (project.json/.icon) and 'out' directory.")
            }
            let targets: [PlatformTarget]?
            if let rawTargets = try MCPTransport.stringArrayArg(arguments["targets"], name: "targets"), !rawTargets.isEmpty {
                targets = try CLIParser.parseTargetsList(rawTargets.joined(separator: ","))
            } else {
                targets = nil
            }
            let appearances: [IconAppearance]
            if let rawAppearances = try MCPTransport.stringArrayArg(arguments["appearances"], name: "appearances"), !rawAppearances.isEmpty {
                appearances = try CLIParser.parseAppearancesList(rawAppearances.joined(separator: ","))
            } else {
                appearances = []
            }
            return .build(
                inputPath: input,
                targets: targets,
                outputDirectory: out,
                appId: MCPTransport.nonEmptyString(arguments["appId"]),
                appearances: appearances,
                json: true
            )
        case "import-foreground":
            guard let input = MCPTransport.nonEmptyString(arguments["input"]),
                  let out = MCPTransport.nonEmptyString(arguments["out"])
            else {
                throw MCPDispatchError("faber_icon(op='import-foreground') requires 'input' and 'out'.", hint: "Provide 'input' image path and 'out' PNG path.")
            }
            return .importForeground(
                inputImage: input,
                outputPNG: out,
                canvasSize: (try MCPTransport.strictIntArg(arguments["size"], name: "size")) ?? 1024,
                preferVision: (try MCPTransport.strictBoolArg(arguments["noVision"], name: "noVision")) != true,
                json: true
            )
        case "sample-background":
            guard let input = MCPTransport.nonEmptyString(arguments["input"]),
                  let out = MCPTransport.nonEmptyString(arguments["out"])
            else {
                throw MCPDispatchError("faber_icon(op='sample-background') requires 'input' and 'out'.", hint: "Provide 'input' image path and 'out' PNG path.")
            }
            return .sampleBackground(
                inputImage: input,
                outputPNG: out,
                canvasSize: (try MCPTransport.strictIntArg(arguments["size"], name: "size")) ?? 1024,
                grainStrength: (try MCPTransport.strictNumberArg(arguments["grain"], name: "grain")) ?? 1.0,
                json: true
            )
        default:
            throw MCPDispatchError("Unknown icon op '\(op)'.", hint: "Valid ops: targets, init, edit, discover, compare, validate, build, import-foreground, sample-background.")
        }
    }

    static func buildSpecCommand(_ arguments: [String: Any]) throws -> CLICommand {
        guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
            throw MCPDispatchError("Missing spec op.", hint: "Provide 'op': list, inspect, status, lock, check-freshness, or refresh.")
        }
        switch op {
        case "list":
            return .spec(.list(json: true))
        case "inspect":
            guard let rawPlatform = MCPTransport.nonEmptyString(arguments["platform"]) else {
                throw MCPDispatchError("faber_spec(op='inspect') requires 'platform'.", hint: "Provide 'platform' (macos, ios, android, windows, linux, harmony, web).")
            }
            return .spec(.inspect(platform: try CLIParser.parsePlatformID(rawPlatform), json: true))
        case "status":
            return .spec(.status(project: MCPTransport.nonEmptyString(arguments["project"]), json: true))
        case "lock":
            let project = MCPTransport.nonEmptyString(arguments["project"]) ?? FileManager.default.currentDirectoryPath
            return .spec(.lock(project: project, json: true))
        case "check-freshness":
            return .spec(.checkFreshness(minMacOSSDK: (try MCPTransport.strictNumberArg(arguments["minMacosSdk"], name: "minMacosSdk")) ?? 26.0, json: true))
        case "refresh":
            let fullFlag = (try MCPTransport.strictBoolArg(arguments["full"], name: "full")) == true
            let compactFlag = try MCPTransport.strictBoolArg(arguments["compact"], name: "compact")
            let full = fullFlag || compactFlag == false
            return .specRefresh(SpecRefreshCommand(
                guidelines: MCPTransport.nonEmptyString(arguments["guidelines"]),
                state: MCPTransport.nonEmptyString(arguments["state"]),
                due: (try MCPTransport.strictBoolArg(arguments["due"], name: "due")) == true,
                force: (try MCPTransport.strictBoolArg(arguments["force"], name: "force")) == true,
                autoPromoteSafe: (try MCPTransport.strictBoolArg(arguments["autoPromoteSafe"], name: "autoPromoteSafe")) == true,
                observe: (try MCPTransport.stringArrayArg(arguments["observe"], name: "observe")) ?? [],
                compact: !full,
                full: full,
                limit: try MCPTransport.strictIntArg(arguments["limit"], name: "limit"),
                json: true
            ))
        default:
            throw MCPDispatchError("Unknown spec op '\(op)'.", hint: "Valid ops: list, inspect, status, lock, check-freshness, refresh.")
        }
    }

    static func buildOnboardCommand(_ arguments: [String: Any]) throws -> CLICommand {
        guard let op = MCPTransport.nonEmptyString(arguments["op"]) else {
            throw MCPDispatchError(
                "Missing faber_onboard op.",
                hint: "Provide 'op': status, scan, plan, apply, pair, ai, project, verify, machines.list, machines.path, machines.discover_devices, machines.use, machines.add, machines.remove, machines.test, or machines.provision."
            )
        }
        let dir = try MCPTransport.strictOptionalStringArg(arguments["dir"], name: "dir")
        let platform: FaberPlatform?
        if let raw = MCPTransport.nonEmptyString(arguments["platform"]), raw != "all" {
            platform = try faberPlatform(raw)
        } else {
            platform = nil
        }
        let platformsList = (try MCPTransport.stringArrayArg(arguments["platforms"], name: "platforms")) ?? []

        switch op {
        case "status":
            return .onboard(.status(dir: dir, json: true))
        case "scan":
            return .onboard(.scan(
                dir: dir,
                lan: (try MCPTransport.strictBoolArg(arguments["lan"], name: "lan")) ?? true,
                ai: (try MCPTransport.strictBoolArg(arguments["ai"], name: "ai")) ?? true,
                json: true
            ))
        case "plan":
            return .onboard(.plan(dir: dir, json: true))
        case "verify":
            return .onboard(.verify(dir: dir, platform: platform, deep: (try MCPTransport.strictBoolArg(arguments["deep"], name: "deep")) == true, json: true))
        case "apply":
            return .onboard(.apply(OnboardApplyRequest(
                projectDir: dir,
                platforms: platformsList,
                dryRun: (try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")) ?? true,
                autoAcceptLocal: (try MCPTransport.strictBoolArg(arguments["autoAcceptLocal"], name: "autoAcceptLocal")) == true,
                skipDownloads: (try MCPTransport.strictBoolArg(arguments["skipDownloads"], name: "skipDownloads")) ?? true,
                fixSafe: (try MCPTransport.strictBoolArg(arguments["fixSafe"], name: "fixSafe")) == true,
                preferLan: (try MCPTransport.strictBoolArg(arguments["preferLan"], name: "preferLan")) == true,
                allowDownloads: (try MCPTransport.strictBoolArg(arguments["allowDownloads"], name: "allowDownloads")) == true,
                resume: (try MCPTransport.strictBoolArg(arguments["resume"], name: "resume")) == true
            ), json: true))
        case "pair":
            return .onboard(.pair(
                discover: (try MCPTransport.strictBoolArg(arguments["discover"], name: "discover")) == true,
                host: MCPTransport.nonEmptyString(arguments["host"]),
                platforms: platformsList,
                installHelpers: (try MCPTransport.strictBoolArg(arguments["installHelpers"], name: "installHelpers")) == true,
                dryRun: (try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")) ?? true,
                json: true
            ))
        case "ai":
            return .onboard(.ai(
                action: MCPTransport.nonEmptyString(arguments["aiAction"]) ?? "status",
                provider: MCPTransport.nonEmptyString(arguments["provider"]),
                kind: MCPTransport.nonEmptyString(arguments["kind"]),
                baseURL: MCPTransport.nonEmptyString(arguments["baseURL"]),
                model: MCPTransport.nonEmptyString(arguments["model"]),
                allowCloudAI: (try MCPTransport.strictBoolArg(arguments["allowCloudAI"], name: "allowCloudAI")) == true,
                json: true
            ))
        case "project":
            let archetype: GoldenShellArchetype?
            if let rawArchetype = MCPTransport.nonEmptyString(arguments["archetype"]) {
                guard let parsed = GoldenShellArchetype(rawValue: rawArchetype.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
                    let valid = GoldenShellArchetype.allCases.map(\.rawValue).joined(separator: ", ")
                    throw MCPDispatchError("Invalid 'archetype' '\(rawArchetype)'. Valid archetypes: \(valid).")
                }
                archetype = parsed
            } else {
                archetype = nil
            }
            let withShell = (try MCPTransport.strictBoolArg(arguments["withShell"], name: "withShell")) == true
            let force = (try MCPTransport.strictBoolArg(arguments["force"], name: "force")) == true
            let write = (try MCPTransport.strictBoolArg(arguments["write"], name: "write")) == true
            let repair = (try MCPTransport.strictBoolArg(arguments["repair"], name: "repair")) == true
            let explicitDryRun = try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")
            let effectiveDryRun = explicitDryRun ?? true
            var projectPlatforms: [FaberPlatform] = []
            if let platform {
                projectPlatforms.append(platform)
            } else if MCPTransport.nonEmptyString(arguments["platform"]) == "all", archetype != nil || withShell {
                throw MCPDispatchError("faber_onboard(op='project') does not support platform='all' for golden shell scaffolding. Specify 'macos' or 'web'.")
            } else if !platformsList.isEmpty {
                projectPlatforms = try platformsList.map { try faberPlatform($0) }
            }
            return .onboard(.project(
                dir: dir,
                write: write,
                repair: repair,
                dryRun: effectiveDryRun,
                archetype: archetype,
                platforms: projectPlatforms,
                withShell: withShell,
                name: MCPTransport.nonEmptyString(arguments["name"]),
                force: force,
                json: true
            ))
        case "machines.list":
            return .machines(.list(json: true))
        case "machines.path":
            return .machines(.path(json: true))
        case "machines.discover_devices":
            return .machines(.discoverDevices(json: true))
        case "machines.use":
            guard let platform else {
                throw MCPDispatchError("faber_onboard(op='machines.use') requires 'platform'.")
            }
            guard let rawMode = MCPTransport.nonEmptyString(arguments["mode"]),
                  let mode = MachineConnectionMode.parse(rawMode) else {
                throw MCPDispatchError("faber_onboard(op='machines.use') requires valid 'mode' (local_vm, lan_ssh, local_native, physical_device, host_window_opt_in).")
            }
            let deviceTransport: DeviceTransport?
            if let raw = MCPTransport.nonEmptyString(arguments["deviceTransport"]) {
                guard let parsed = DeviceTransport.parse(raw) else {
                    throw MCPDispatchError("Invalid 'deviceTransport' '\(raw)' (expected usb, wifi_adb, wifi_hdc, or devicectl).")
                }
                deviceTransport = parsed
            } else {
                deviceTransport = nil
            }
            let linuxRemoteKind: LinuxRemoteKind?
            if let raw = MCPTransport.nonEmptyString(arguments["linuxRemoteKind"]) {
                guard let parsed = LinuxRemoteKind.parse(raw) else {
                    throw MCPDispatchError("Invalid 'linuxRemoteKind' '\(raw)' (expected remote_lima or bare_metal_ssh).")
                }
                linuxRemoteKind = parsed
            } else {
                linuxRemoteKind = nil
            }
            let webRemoteKind: WebRemoteKind?
            if let raw = MCPTransport.nonEmptyString(arguments["webRemoteKind"]) {
                guard let parsed = WebRemoteKind.parse(raw) else {
                    throw MCPDispatchError("Invalid 'webRemoteKind' '\(raw)' (expected remote_url or remote_browser).")
                }
                webRemoteKind = parsed
            } else {
                webRemoteKind = nil
            }
            return .machines(.use(
                platform: platform,
                mode: mode,
                host: MCPTransport.nonEmptyString(arguments["host"]),
                vmName: MCPTransport.nonEmptyString(arguments["vmName"]),
                machineId: MCPTransport.nonEmptyString(arguments["machineId"]),
                device: MCPTransport.nonEmptyString(arguments["deviceSerial"] ?? arguments["device"]),
                deviceTransport: deviceTransport,
                linuxRemoteKind: linuxRemoteKind,
                webRemoteKind: webRemoteKind,
                json: true
            ))
        case "machines.add":
            guard let id = MCPTransport.nonEmptyString(arguments["id"]) else {
                throw MCPDispatchError("faber_onboard(op='machines.add') requires 'id'.")
            }
            guard let rawKind = MCPTransport.nonEmptyString(arguments["machineKind"]),
                  let kind = MachineKind.parse(rawKind) else {
                throw MCPDispatchError("faber_onboard(op='machines.add') requires valid 'machineKind' (local_vm, lan_ssh, local_simulator, local_browser, physical_device).")
            }
            let parsedPlatforms: [FaberPlatform]
            if !platformsList.isEmpty {
                parsedPlatforms = try platformsList.map { try faberPlatform($0) }
            } else if let platform {
                parsedPlatforms = [platform]
            } else {
                throw MCPDispatchError("faber_onboard(op='machines.add') requires 'platforms' or 'platform'.")
            }
            let deviceTransport: DeviceTransport?
            if let raw = MCPTransport.nonEmptyString(arguments["deviceTransport"]) {
                guard let parsed = DeviceTransport.parse(raw) else {
                    throw MCPDispatchError("Invalid 'deviceTransport' '\(raw)' (expected usb, wifi_adb, wifi_hdc, or devicectl).")
                }
                deviceTransport = parsed
            } else {
                deviceTransport = nil
            }
            let linuxRemoteKind: LinuxRemoteKind?
            if let raw = MCPTransport.nonEmptyString(arguments["linuxRemoteKind"]) {
                guard let parsed = LinuxRemoteKind.parse(raw) else {
                    throw MCPDispatchError("Invalid 'linuxRemoteKind' '\(raw)' (expected remote_lima or bare_metal_ssh).")
                }
                linuxRemoteKind = parsed
            } else {
                linuxRemoteKind = nil
            }
            let webRemoteKind: WebRemoteKind?
            if let raw = MCPTransport.nonEmptyString(arguments["webRemoteKind"]) {
                guard let parsed = WebRemoteKind.parse(raw) else {
                    throw MCPDispatchError("Invalid 'webRemoteKind' '\(raw)' (expected remote_url or remote_browser).")
                }
                webRemoteKind = parsed
            } else {
                webRemoteKind = nil
            }
            return .machines(.add(
                id: id,
                name: MCPTransport.nonEmptyString(arguments["name"]),
                kind: kind,
                platforms: parsedPlatforms,
                host: MCPTransport.nonEmptyString(arguments["host"]),
                vmName: MCPTransport.nonEmptyString(arguments["vmName"]),
                deviceSerial: MCPTransport.nonEmptyString(arguments["deviceSerial"] ?? arguments["device"]),
                deviceTransport: deviceTransport,
                linuxRemoteKind: linuxRemoteKind,
                webRemoteKind: webRemoteKind,
                imageRef: MCPTransport.nonEmptyString(arguments["imageRef"]),
                virtioDriversPath: MCPTransport.nonEmptyString(arguments["virtioDriversPath"]),
                vncPort: try MCPTransport.strictIntArg(arguments["vncPort"], name: "vncPort"),
                vncKeychainRef: MCPTransport.nonEmptyString(arguments["vncKeychainRef"]),
                notes: MCPTransport.nonEmptyString(arguments["notes"]),
                setActive: (try MCPTransport.strictBoolArg(arguments["setActive"], name: "setActive")) == true,
                json: true
            ))
        case "machines.remove":
            guard let id = MCPTransport.nonEmptyString(arguments["id"] ?? arguments["target"]) else {
                throw MCPDispatchError("faber_onboard(op='machines.remove') requires 'id'.")
            }
            return .machines(.remove(id: id, json: true))
        case "machines.test":
            guard let target = MCPTransport.nonEmptyString(arguments["target"] ?? arguments["platform"] ?? arguments["id"]) else {
                throw MCPDispatchError("faber_onboard(op='machines.test') requires 'target', 'platform', or 'id'.")
            }
            return .machines(.test(target: target, json: true))
        case "machines.provision":
            guard let platform else {
                throw MCPDispatchError("faber_onboard(op='machines.provision') requires 'platform'.")
            }
            return .machines(.provision(
                platform: platform,
                name: MCPTransport.nonEmptyString(arguments["vmName"] ?? arguments["name"]),
                imageRef: MCPTransport.nonEmptyString(arguments["imageRef"]),
                virtioDriversPath: MCPTransport.nonEmptyString(arguments["virtioDriversPath"]),
                goldenHost: MCPTransport.nonEmptyString(arguments["goldenHost"]),
                goldenPath: MCPTransport.nonEmptyString(arguments["goldenPath"]),
                goldenSHA256: MCPTransport.nonEmptyString(arguments["goldenSHA256"]),
                cpuCores: try MCPTransport.strictIntArg(arguments["cpuCores"], name: "cpuCores"),
                memoryGB: try MCPTransport.strictIntArg(arguments["memoryGB"], name: "memoryGB"),
                diskGB: try MCPTransport.strictIntArg(arguments["diskGB"], name: "diskGB"),
                autoPullFromLAN: try MCPTransport.strictBoolArg(arguments["autoPullFromLAN"], name: "autoPullFromLAN"),
                dryRun: (try MCPTransport.strictBoolArg(arguments["dryRun"], name: "dryRun")) ?? true,
                execute: (try MCPTransport.strictBoolArg(arguments["execute"], name: "execute")) == true,
                json: true
            ))
        default:
            throw MCPDispatchError("Unknown faber_onboard op '\(op)'.")
        }
    }
}
