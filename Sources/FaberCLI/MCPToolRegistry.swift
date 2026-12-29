import FaberRust
import FaberProtocol
import Foundation

// MARK: - MCP Tool Registry & JSON Schema Definitions

enum MCPToolRegistry {
    static let legacyMacToolNames = [
        "faber_status", "faber_doctor", "faber_onboard", "faber_target", "faber_app", "faber_inspect", "faber_act",
        "faber_matrix", "faber_diff", "faber_baseline", "faber_audit", "faber_check", "faber_hig", "faber_pins",
        "faber_icon", "faber_spec",
    ]

    static let reviewToolNames = ["faber_review_read", "faber_review_run"]

    static func reviewTool(for op: ReviewOp) -> String? {
        op.toolName
    }

    static let allDesignToolNames = DesignToolGroup.allCases.map(\.rawValue)

    static func designToolNames(for profile: DesignBuildProfile) -> [String] {
        DesignOp.enabledToolGroups(for: profile).map(\.rawValue)
    }

    static func orthogonalToolNames(for profile: DesignBuildProfile) -> [String] {
        let enabled = designToolNames(for: profile)
        return (legacyMacToolNames + enabled + reviewToolNames).filter { name in
            faber_mcp_tool_v1(profile == .macDesignDisabled, profile == .offlinePortable,
                              legacyMacToolNames.contains(name), name == "faber_hig",
                              enabled.contains(name), reviewToolNames.contains(name))
        }
    }

    static let designToolNames = designToolNames(for: .macDesignEnabled)

    static let orthogonalToolNames = orthogonalToolNames(for: .macDesignEnabled)

    struct CLIOpMapping: Hashable, Sendable {
        let command: String
        let op: String
        let tool: String
    }

    /// Maps `(command, op)` pairs for enabled operations in a given build profile.
    static func cliOpToMCPToolMap(for profile: DesignBuildProfile) -> [CLIOpMapping] {
        let design = DesignOp.descriptors(for: profile)
            .filter(\.enabled)
            .map { CLIOpMapping(command: "design", op: $0.op.rawValue, tool: $0.tool.rawValue) }
        guard profile != .offlinePortable else { return design }
        let onboardMappings: [CLIOpMapping] = [
            CLIOpMapping(command: "onboard", op: "status", tool: "faber_onboard"),
            CLIOpMapping(command: "onboard", op: "scan", tool: "faber_onboard"),
            CLIOpMapping(command: "onboard", op: "verify", tool: "faber_onboard"),
            CLIOpMapping(command: "onboard", op: "plan", tool: "faber_onboard"),
            CLIOpMapping(command: "onboard", op: "apply", tool: "faber_onboard"),
            CLIOpMapping(command: "onboard", op: "pair", tool: "faber_onboard"),
            CLIOpMapping(command: "onboard", op: "ai", tool: "faber_onboard"),
            CLIOpMapping(command: "onboard", op: "project", tool: "faber_onboard"),
            CLIOpMapping(command: "machines", op: "machines.list", tool: "faber_onboard"),
            CLIOpMapping(command: "machines", op: "machines.path", tool: "faber_onboard"),
            CLIOpMapping(command: "machines", op: "machines.discover_devices", tool: "faber_onboard"),
            CLIOpMapping(command: "permissions", op: "permissions", tool: "faber_status"),
            CLIOpMapping(command: "update", op: "update", tool: "faber_status"),
            CLIOpMapping(command: "machines", op: "machines.use", tool: "faber_onboard"),
            CLIOpMapping(command: "machines", op: "machines.add", tool: "faber_onboard"),
            CLIOpMapping(command: "machines", op: "machines.remove", tool: "faber_onboard"),
            CLIOpMapping(command: "machines", op: "machines.test", tool: "faber_onboard"),
            CLIOpMapping(command: "machines", op: "machines.provision", tool: "faber_onboard"),
        ]
        guard profile == .macDesignEnabled || profile == .macDesignPilot else {
            return design + onboardMappings
        }
        let v1Mappings = ReviewOp.allCases.compactMap { op in
            reviewTool(for: op).map { CLIOpMapping(command: "review", op: op.rawValue, tool: $0) }
        }
        let v1Ops = Set(ReviewOp.allCases.map(\.rawValue))
        let v2Mappings = ReviewV2Op.allCases.compactMap { op -> CLIOpMapping? in
            guard !v1Ops.contains(op.rawValue) else { return nil }
            switch op.accessClass {
            case 1: return CLIOpMapping(command: "review", op: op.rawValue, tool: "faber_review_read")
            case 2: return CLIOpMapping(command: "review", op: op.rawValue, tool: "faber_review_run")
            default: return nil
            }
        }
        return design + onboardMappings + v1Mappings + v2Mappings
    }

    /// Maps `(command, op)` pairs for multi-tool CLI commands in the default active profile.
    static let cliOpToMCPToolMap: [CLIOpMapping] = cliOpToMCPToolMap(for: .macDesignEnabled)

    /// Top-level CLI commands dispatched via `(command, op)` rather than 1:1 `cliToMCPToolMap`.
    static let multiToolCLISubcommands: Set<String> = Set(cliOpToMCPToolMap.map(\.command))

    /// Maps each top-level CLI subcommand exposed to agents to the MCP tool that reflects it.
    static let cliToMCPToolMap: [String: String] = [
        "status": "faber_status",
        "doctor": "faber_doctor",
        "smoke": "faber_target",
        "target": "faber_target",
        "app": "faber_app",
        "inspect": "faber_inspect",
        "act": "faber_act",
        "matrix": "faber_matrix",
        "diff": "faber_diff",
        "baseline": "faber_baseline",
        "audit": "faber_audit",
        "check": "faber_check",
        "hig": "faber_hig",
        "pins": "faber_pins",
        "targets": "faber_icon",
        "init": "faber_icon",
        "icon-edit": "faber_icon",
        "icon-discover": "faber_icon",
        "icon-compare": "faber_icon",
        "validate": "faber_icon",
        "build": "faber_icon",
        "import-foreground": "faber_icon",
        "sample-background": "faber_icon",
        "spec": "faber_spec",
    ]

    /// Explicitly allowlisted CLI-only subcommands (non-MCP transport, legacy v2/v3 wrappers, or host-only ops).
    static let cliOnlyAllowlist: Set<String> = [
        "mcp",            // Transport host itself
        "daemon",         // Subsumed by faber_status (daemon.health)
        "harvest",        // Internal spec harvester script wrapper
        "gate",           // Legacy v2 gate wrapper (superseded by faber_audit)
        "routes",         // Legacy v3 routes.json helper (superseded by faber.yaml)
        "live",           // Legacy v3 live wall wrapper (superseded by faber_target/inspect/act)
        "screen-sharing", // Opens a native window and requires a human for authentication.
        "vm",             // Host VM bootstrap/lifecycle (superseded by faber_target provision/up)
        "contact-sheet",  // Local PNG montage helper
        "skill",          // Local host agent skill installer/status helper
        "logs",           // Direct-from-disk structured error log inspector (works when faberd is down)
        "plugin",         // Local plugin SDK scaffolder & 5-hook conformance harness (preserves 21-registered / 20-enabled MCP catalog; faber_design_source staged)
        "blade",          // Backward-compatible alias for `faber plugin`
        "stage",          // CLI-first native UX/UI mocking studio (preserves 21-registered / 20-enabled MCP catalog; faber_design_source staged)
    ]

    private static let allPlatforms = ["macos", "ios", "android", "windows", "linux", "harmony", "harmonyos", "web"]
    private static let doctorPlatforms = ["all", "macos", "ios", "android", "windows", "linux", "harmony", "web"]
    private static let doctorLayers = ["all", "daemon", "vms", "lan", "ai", "project"]
    private static let doctorOps = ["doctor", "onboard.status", "onboard.scan", "onboard.verify", "onboard.plan"]
    private static var onboardRequestSchema: [String: Any] {
        [
            "type": "object",
            "description": "Typed onboarding parameters for onboard.apply, onboard.pair, onboard.ai, or onboard.project.",
            "additionalProperties": false,
            "properties": [
                "dir": stringProp("Target project directory or faber.yaml path."),
                "host": stringProp("SSH runner alias for onboard.pair."),
                "discover": boolProp("Run read-only LAN/fleet peer discovery (Bonjour, ssh config, optional Tailscale).", defaultValue: false),
                "platforms": arrayProp("Optional platform list."),
                "autoAcceptLocal": boolProp("Accept local safe setup steps without downloads.", defaultValue: false),
                "skipDownloads": boolProp("Skip multi-GB image downloads.", defaultValue: true),
                "allowDownloads": boolProp("Allow image downloads when applying onboarding.", defaultValue: false),
                "fixSafe": boolProp("Execute safe deterministic doctor repairs.", defaultValue: false),
                "preferLan": boolProp("Prefer paired LAN runners.", defaultValue: false),
                "resume": boolProp("Resume previously interrupted onboarding steps.", defaultValue: false),
                "installHelpers": boolProp("Install or verify warm guest helpers during pairing.", defaultValue: false),
                "write": boolProp("Write proposed project manifest edits.", defaultValue: false),
                "repair": boolProp("Repair quarantined platform entries in project manifest.", defaultValue: false),
                "aiAction": enumProp(["status", "scan", "probe", "set", "remove"], "AI provider sub-action.", defaultValue: "status"),
                "provider": stringProp("AI provider identifier."),
                "kind": stringProp("AI provider kind (ollama, lmstudio, openai_compat, anthropic, gemini, cli)."),
                "baseURL": stringProp("AI provider base URL."),
                "model": stringProp("AI model identifier."),
                "allowCloudAI": boolProp("Explicit opt-in for cloud AI providers.", defaultValue: false),
            ],
        ]
    }
    private static let postures = ["phone", "tablet", "desktop", "folded", "half-open", "unfolded"]

    static func toolDefinitions(
        profile: DesignBuildProfile = .macDesignEnabled,
        includeOutputSchema: Bool = false
    ) -> [[String: Any]] {
        let rawTools: [[String: Any]]
        switch profile {
        case .macDesignDisabled:
            rawTools = legacyToolDefinitions()
        case .macDesignPilot, .macDesignEnabled:
            rawTools = legacyToolDefinitions() + designToolDefinitions(for: profile) + reviewToolDefinitions()
        case .offlinePortable:
            rawTools = [
                tool(
                    "faber_hig",
                    "List bundled HIG guidelines offline.",
                    [
                        "op": enumProp(["list"], "Offline HIG operation."),
                        "platform": enumProp(allPlatforms, "Platform filter."),
                        "limit": intProp("Maximum rules returned by list.", min: 1, max: 500, defaultValue: 50),
                        "offset": intProp("Zero-based offset for list pagination.", min: 0, defaultValue: 0),
                        "compact": boolProp("Return compact rule summaries (default true).", defaultValue: true),
                        "full": boolProp("Return full guideline records instead of compact summaries.", defaultValue: false),
                    ],
                    required: ["op"],
                    annotations: annotations(readOnly: true, idempotent: true, destructive: false)
                ),
            ] + designToolDefinitions(for: profile)
        }
        guard includeOutputSchema else { return rawTools }
        return rawTools.map { entry in
            var copy = entry
            let name = entry["name"] as? String ?? ""
            copy["outputSchema"] = outputSchema(for: name)
            return copy
        }
    }

    private static var reviewPatchParamsSchema: [String: Any] {
        [
            "type": "object",
            "description": "Optional blade-specific edit parameters for review.v2 patch/patchPreview.",
            "additionalProperties": false,
            "properties": [
                "nodeId": stringProp("Target node identifier for doc_v1 edits."),
                "text": stringProp("Replacement text for doc_v1 replaceNodeText."),
                "note": stringProp("Note text for template/custom blade edits (e.g. appendNote)."),
                "startLine": intProp("1-based start line for code_diff replaceLines.", min: 1),
                "endLine": intProp("1-based end line for code_diff replaceLines.", min: 1),
                "replacement": stringProp("Replacement line content for code_diff replaceLines."),
                "bpm": intProp("Tempo in BPM for music_score setTempo.", min: 20, max: 300),
                "eventIndex": intProp("0-based event index for music_score edits.", min: 0),
                "midi": intProp("MIDI pitch value for music_score edits.", min: 0, max: 127),
                "clipId": stringProp("Target clip identifier for video_timeline edits."),
                "caption": stringProp("Caption text for video_timeline setCaption."),
                "durationValue": [
                    "type": "number",
                    "exclusiveMinimum": 0,
                    "description": "Positive clip duration value for video_timeline edits.",
                ],
                "id": stringProp("Target layer ID for icon_asset edits."),
                "layerId": stringProp("Alias target layer ID for icon_asset edits."),
                "layerName": stringProp("Target layer name for icon_asset edits."),
                "value": numberProp("Scalar value for icon_asset setScale/setOpacity."),
                "scale": numberProp("Layer scale for icon_asset transform.", min: 0),
                "offsetX": numberProp("Horizontal layer offset for icon_asset transform."),
                "offsetY": numberProp("Vertical layer offset for icon_asset transform."),
                "rotationDegrees": numberProp("Layer rotation in degrees for icon_asset transform."),
                "opacity": numberProp("Layer opacity for icon_asset transform.", min: 0, max: 1),
                "destination": intProp("Target layer index for icon_asset move.", min: 0),
                "enabled": boolProp("Toggle flag for icon_asset background-texture."),
                "kind": stringProp("Texture kind for icon_asset background-texture."),
                "intensity": numberProp("Texture intensity for icon_asset background-texture.", min: 0, max: 1),
                "assetPath": stringProp("Local texture asset path for icon_asset background-texture."),
                "seed": intProp("Deterministic seed for icon_asset background-texture."),
                "appearance": stringProp("Appearance variant selector for icon_asset edits."),
                "platform": stringProp("Platform selector for icon_asset edits."),
                "resetPlatform": boolProp("Reset platform override for icon_asset edits."),
            ],
        ]
    }

    private static func reviewToolDefinitions() -> [[String: Any]] {
        let v1ReadOps = ReviewOp.allCases.filter { reviewTool(for: $0) == "faber_review_read" }.map(\.rawValue)
        let v2ReadOps = ReviewV2Op.allCases.filter {
            $0.accessClass == 1 && !v1ReadOps.contains($0.rawValue)
        }.map(\.rawValue)
        let v1RunOps = ReviewOp.allCases.filter { reviewTool(for: $0) == "faber_review_run" }.map(\.rawValue)
        let v2RunOps = ReviewV2Op.allCases.filter {
            $0.accessClass == 2 && !v1RunOps.contains($0.rawValue)
        }.map(\.rawValue)
        // Local-only human ops (`approve`, `requestChanges`, `prefer`, `promoteScar`) have accessClass == 0
        // and stay strictly excluded from MCP op enums and denied in ReviewCommands.decodeV2(_:tool:).
        return [
            tool(
                "faber_review_read",
                "Discover local review operations, read authorized PNG revisions/issues/events, read review.v2 packets (with optional live viewMode), inspect exceptions-only attention queue or 1-operation-ID trace timeline, or dry-run review.v2 patchPreview.",
                [
                    "schema": enumProp(["review.v1", "review.v2"], "Optional review schema selector (defaults to review.v1)."),
                    "op": enumProp(v1ReadOps + v2ReadOps, "Review operation."),
                    "outputId": stringProp("Identifier of an output already granted by the producer."),
                    "packetId": stringProp("Optional immutable review.v2 packet identifier."),
                    "revisionId": stringProp("Immutable revision identifier."),
                    "operationId": stringProp("Optional review.v2 patch operationId to resolve in trace."),
                    "traceId": stringProp("Optional outputId, packetId, revisionId, or operationId to resolve in review.v2 trace."),
                    "bladeId": stringProp("Optional blade identifier for polymorphic review.v2 calls."),
                    "anchor": stringProp("Optional 8-scheme rational Anchor URI (review.v2)."),
                    "projectRoot": stringProp("Optional project root directory for discovering project-local review.v2 blades."),
                    "viewMode": stringProp("Optional blade view mode selector to bypass cached view_ir and live-render review.v2 packet/context."),
                    "path": stringProp("Local artifact path for review.v2 patchPreview (rejected for review.v1 agent ops)."),
                    "patchOp": stringProp("Blade edit operation identifier for review.v2 patchPreview."),
                    "baseDigest": stringProp("Expected 64-char SHA-256 base digest for optimistic review.v2 patchPreview checks."),
                    "patchParams": reviewPatchParamsSchema,
                    "after": intProp("Events cursor from the previous receipt.", min: 0),
                    "offset": intProp("History offset from the previous get, context or export receipt.", min: 0),
                ],
                required: ["op"],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_review_run",
                "Follow a granted PNG, annotate a revision, manage a claim, report delivery, observe the result, or run review.v2 dry-run/CAS patches (local-only accessClass==0 ops stay rejected over MCP).",
                [
                    "schema": enumProp(["review.v1", "review.v2"], "Optional review schema selector (defaults to review.v1)."),
                    "op": enumProp(v1RunOps + v2RunOps, "Review operation."),
                    "outputId": stringProp("Identifier of an output already granted by the producer."),
                    "packetId": stringProp("Optional immutable review.v2 packet identifier."),
                    "revisionId": stringProp("Immutable revision identifier."),
                    "bladeId": stringProp("Optional blade identifier for polymorphic review.v2 calls."),
                    "anchor": stringProp("Optional 8-scheme rational Anchor URI (review.v2)."),
                    "issueId": stringProp("Review issue identifier."),
                    "operationId": stringProp("Unique write key. Reuse it only to retry the same request."),
                    "note": stringProp("Producer note or agent reply in the original wording."),
                    "x": numberProp("Horizontal coordinate normalized to the image.", min: 0, max: 1),
                    "y": numberProp("Vertical coordinate normalized to the image.", min: 0, max: 1),
                    "agent": stringProp("Agent identifier for the claim."),
                    "generation": intProp("Current claim generation.", min: 1),
                    "digest": stringProp("Lowercase SHA-256 digest of the delivered PNG."),
                    "foreground": ["type": "boolean", "description": "Follow only while clients poll status."],
                    "zoom": numberProp("Review magnification.", min: 1, max: 8),
                    "dryRun": boolProp("Preview patch without committing (review.v2 defaults to true).", defaultValue: true),
                    "projectRoot": stringProp("Optional project root directory for discovering project-local review.v2 blades."),
                    "kind": stringProp("Optional anchor feedback kind for review.v2 mark ('taste' or 'ruleViolation')."),
                    "patchOp": stringProp("Blade edit operation identifier for review.v2 patch."),
                    "confirm": boolProp("Explicit human confirmation required with dryRun: false to commit a review.v2 CAS patch.", defaultValue: false),
                    "baseDigest": stringProp("Expected 64-char SHA-256 base digest for optimistic review.v2 patch checks."),
                    "path": stringProp("Local artifact path for review.v2 patch (rejected for review.v1 agent ops)."),
                    "patchParams": reviewPatchParamsSchema,
                    "viewMode": stringProp("Optional blade view mode selector for review.v2 rendering."),
                    "ruleTier": stringProp("Optional review.v2 scar rule tier (schema parity only; promoteScar stays local-only)."),
                    "ruleId": stringProp("Optional review.v2 scar rule identifier (schema parity only; promoteScar stays local-only)."),
                    "detect": stringProp("Optional review.v2 scar detector pattern (schema parity only; promoteScar stays local-only)."),
                    "rationale": stringProp("Optional review.v2 scar rationale (schema parity only; promoteScar stays local-only)."),
                ],
                required: ["op", "operationId", "outputId"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
        ]
    }

    private static func designToolDefinitions(for profile: DesignBuildProfile) -> [[String: Any]] {
        let enabledDescriptors = DesignOp.descriptors(for: profile).filter(\.enabled)
        let readOps = enabledDescriptors.filter { $0.tool == .read }.map { $0.op.rawValue }
        let runOps = enabledDescriptors.filter { $0.tool == .run }.map { $0.op.rawValue }
        let sourceOps = enabledDescriptors.filter { $0.tool == .source }.map { $0.op.rawValue }
        let evidenceKinds = DesignEvidenceKind.allCases.map(\.rawValue)
        var tools: [[String: Any]] = []

        if !readOps.isEmpty {
            let readProps: [String: [String: Any]]
            if profile == .offlinePortable {
                readProps = [
                    "version": intProp("Design contract version.", min: 1, max: 1, defaultValue: 1),
                    "op": enumProp(readOps, "Offline read-only design discovery operation."),
                    "dryRun": boolProp("Inspect dry-run capability or budget metadata without side effects.", defaultValue: false),
                ]
            } else {
                readProps = [
                    "version": intProp("Design contract version.", min: 1, max: 1, defaultValue: 1),
                    "op": enumProp(readOps, "Read-only design operation (\(readOps.joined(separator: ", ")))."),
                    "projectId": stringProp("Authorized project identifier."),
                    "operationId": stringProp("Operation identifier for lost-receipt recovery."),
                    "targetOperationId": stringProp("Target operation identifier when querying result."),
                    "targetId": stringProp("Running manifest target for a workload-specific dry run."),
                    "session": stringProp("Design session identifier."),
                    "jobId": stringProp("Async design job identifier."),
                    "evidenceId": stringProp("Immutable design evidence identifier."),
                    "suite": stringProp("Frozen suite identifier for describe."),
                    "dryRun": boolProp("Inspect dry-run capability or budget metadata without side effects.", defaultValue: false),
                    "limit": intProp("Maximum evidence records to return.", min: 1, max: 500, defaultValue: 50),
                    "offset": intProp("Zero-based offset for paginated evidence queries.", min: 0, defaultValue: 0),
                ]
            }
            tools.append(tool(
                "faber_design_read",
                profile == .offlinePortable
                    ? "Discover offline design capabilities and supported operations."
                    : "Read-only design contract discovery, session status, operation/job results, and immutable evidence.",
                readProps,
                required: ["op"],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ))
        }

        if !runOps.isEmpty {
            tools.append(tool(
                "faber_design_run",
                "Manage design session leases (open, renew, close), append evidence (capture), cancel async jobs, or run enabled verification/planning jobs.",
                [
                    "version": intProp("Design contract version.", min: 1, max: 1, defaultValue: 1),
                    "op": enumProp(runOps, "Enabled design session or runtime operation."),
                    "projectId": stringProp("Authorized project identifier."),
                    "operationId": stringProp("Idempotency key scoped to projectId."),
                    "session": stringProp("Design session identifier."),
                    "targetId": stringProp("On open, bind the unique running target started with the project manifest."),
                    "ownerId": stringProp("Authorized principal identifier."),
                    "writerId": stringProp("Active lease writer identifier."),
                    "epoch": intProp("Current daemon/session epoch.", min: 0),
                    "leaseGeneration": intProp("Current monotonic lease generation.", min: 0),
                    "baseRevision": intProp("Expected session revision for optimistic writes.", min: 0),
                    "ttlMs": intProp("Requested lease TTL in milliseconds.", min: 1, max: Int(DesignContract.maxLeaseTTLMs)),
                    "sceneDigest": stringProp("64-char lowercase SHA-256 scene digest."),
                    "sourceDigest": stringProp("64-char lowercase SHA-256 source digest."),
                    "buildId": stringProp("Build identifier."),
                    "frameDigest": stringProp("Optional SHA-256 of the latest unexpired observation. Omit to inspect the bound live target now."),
                    "receiptDigest": stringProp("64-char lowercase SHA-256 receipt digest."),
                    "evidenceKind": enumProp(evidenceKinds, "Live capture accepts preview or warm. Cold evidence requires independent verification."),
                    "jobId": stringProp("Async job identifier for cancel."),
                    "binding": stringProp("Declarative preview binding identifier."),
                    "points": intProp("Discrete spacing/point value for preview.", min: 0, max: 1024),
                    "suite": stringProp("Frozen verification suite identifier."),
                    "baseline": stringProp("Immutable baseline artifact identifier."),
                    "candidate": stringProp("Immutable candidate artifact identifier."),
                    "dryRun": boolProp("Validate request without mutating leases, revisions, tables, or jobs.", defaultValue: false),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ))
        }

        if !sourceOps.isEmpty {
            tools.append(tool(
                "faber_design_source",
                "Apply or revert verified design patches against authorized project source files.",
                [
                    "version": intProp("Design contract version.", min: 1, max: 1, defaultValue: 1),
                    "op": enumProp(sourceOps, "Source write operation (apply or revert)."),
                    "projectId": stringProp("Authorized project identifier."),
                    "operationId": stringProp("Idempotency key scoped to projectId."),
                    "session": stringProp("Design session identifier."),
                    "writerId": stringProp("Active lease writer identifier."),
                    "epoch": intProp("Current daemon/session epoch.", min: 0),
                    "leaseGeneration": intProp("Current monotonic lease generation.", min: 0),
                    "sourceDigest": stringProp("Expected 64-char lowercase SHA-256 source file digest."),
                    "receiptDigest": stringProp("Verified cold receipt or original apply receipt digest."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: true)
            ))
        }

        return tools
    }

    private static func outputSchema(for toolName: String) -> [String: Any] {
        if reviewToolNames.contains(toolName) {
            return [
                "type": "object",
                "properties": [
                    "ok": ["type": "boolean"],
                    "code": ["type": "string"],
                    "message": ["type": "string"],
                    "retry": ["type": "boolean"],
                    "recovery": ["type": "string"],
                ],
                "required": ["ok", "code", "message", "retry", "recovery"],
                "additionalProperties": true,
            ]
        }
        if allDesignToolNames.contains(toolName) {
            return [
                "type": "object",
                "properties": [
                    "version": ["type": "integer"],
                    "op": ["type": "string"],
                    "status": ["type": "string"],
                    "verified": ["type": "boolean"],
                    "exitCode": ["type": "integer"],
                ],
                "required": ["version", "op", "status", "verified", "exitCode"],
                "additionalProperties": true,
            ]
        }
        return [
            "type": "object",
            "additionalProperties": true,
        ]
    }

    private static var consoleRequestSchema: [String: Any] {
        let coordinate = numberProp("Normalized fraction of the frozen image.", min: 0, max: 1)
        var extent = coordinate
        extent.removeValue(forKey: "minimum")
        extent["exclusiveMinimum"] = 0
        return ["type": "object", "description": "Overlay command and normalized visual evidence.",
                "additionalProperties": false, "required": ["session", "epoch"],
                "properties": [
                    "session": stringProp("Console session."),
                    "epoch": intProp("Session generation.", min: 0),
                    "token": stringProp("Activation token for save, dismiss or replay."),
                    "seq": intProp("Optional exact frame sequence.", min: 0),
                    "x": coordinate, "y": coordinate, "width": extent, "height": extent,
                    "note": stringProp("Visual annotation text.")
                ]]
    }

    private static var previewInputActionSchema: [String: Any] {
        func pair(_ description: String) -> [String: Any] {
            ["type": "array", "items": ["type": "number"], "minItems": 2, "maxItems": 2, "description": description]
        }
        let properties: [String: Any] = [
            "op": enumProp(["tap", "scroll", "swipe", "type", "key"], "Preview input operation."),
            "norm": pair("Normalized [x,y] in 0...1 for tap or scroll."),
            "delta": pair("Scroll delta [dx,dy]."),
            "xy": pair("Swipe start in frame pixels."),
            "endXY": pair("Swipe end in frame pixels."),
            "durationMs": intProp("Swipe duration.", min: 0, max: 5000),
            "text": stringProp("Text for the focused field. Avoid secrets."),
            "key": stringProp("Key name."),
        ]
        return ["type": "object", "description": "One preview action on the explicit live frame.",
                "required": ["op"], "properties": properties, "additionalProperties": false]
    }

    private static func legacyToolDefinitions() -> [[String: Any]] {
        [
            tool(
                "faber_status",
                "Report unified control-plane status, read-only macOS permissions/bookmark status, or read-only update/channel/appcast status.",
                [
                    "op": enumProp(["status", "permissions", "update"], "Status report to return (default 'status').", defaultValue: "status"),
                ],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_doctor",
                "Unified 5-layer health and runtime readiness check (also serves onboard.status, onboard.scan, onboard.verify, onboard.plan).",
                [
                    "op": enumProp(doctorOps, "Doctor or read-only onboarding operation.", defaultValue: "doctor"),
                    "platform": enumProp(doctorPlatforms, "Target platform or 'all'.", defaultValue: "all"),
                    "layer": enumProp(doctorLayers, "Diagnostic layer filter.", defaultValue: "all"),
                    "dir": stringProp("Optional project repository directory or faber.yaml path."),
                    "includeErrorLimit": intProp("Maximum deduplicated recent errors returned.", min: 1, max: 200, defaultValue: 20),
                    "bundle": stringProp("Write a secret-redacted diagnostic JSON bundle to this path."),
                    "anonymize": boolProp("Anonymize host aliases and home paths in exported bundle.", defaultValue: false),
                    "deep": boolProp("Bypass cached proof and run active canary checks.", defaultValue: false),
                    "fix": boolProp("Execute safe deterministic repairs (dirs, temp-state backup/clear, stale locks).", defaultValue: false),
                    "cached": boolProp("Return cached runtime capabilities without probing guests.", defaultValue: false),
                    "lan": boolProp("Include LAN/SSH runner scanning when op is onboard.scan.", defaultValue: true),
                    "ai": boolProp("Include optional AI provider scanning when op is onboard.scan.", defaultValue: true),
                ],
                annotations: annotations(readOnly: false, idempotent: true, destructive: false)
            ),
            tool(
                "faber_onboard",
                "Dedicated onboarding and centralized ~/.faber/machines.json connection & provisioning manager.",
                [
                    "op": enumProp([
                        "status", "scan", "plan", "apply", "pair", "ai", "project", "verify",
                        "machines.list", "machines.path", "machines.discover_devices", "machines.use", "machines.add", "machines.remove", "machines.test", "machines.provision",
                    ], "Onboarding or machine-management operation."),
                    "dir": stringProp("Target project directory or faber.yaml path."),
                    "lan": boolProp("Include LAN/SSH runner scanning during scan.", defaultValue: true),
                    "ai": boolProp("Include optional AI provider scanning during scan.", defaultValue: true),
                    "platform": enumProp(doctorPlatforms, "Target platform or 'all'."),
                    "platforms": arrayProp("Optional platform list (e.g. ['macos','ios'])."),
                    "mode": enumProp(["local_vm", "lan_ssh", "local_native", "physical_device", "host_window_opt_in"], "Platform connection mode for machines.use."),
                    "machineKind": enumProp(["local_vm", "lan_ssh", "local_simulator", "local_browser", "physical_device"], "Machine kind for machines.add."),
                    "id": stringProp("Machine identifier for machines.add or machines.remove."),
                    "name": stringProp("Human display name or VM name."),
                    "target": stringProp("Platform name or machine ID for machines.test."),
                    "host": stringProp("SSH alias or user@host for pair, machines.use, or machines.add."),
                    "vmName": stringProp("Local VM name for machines.use, machines.add, or machines.provision."),
                    "machineId": stringProp("Existing machine ID to select for machines.use."),
                    "device": stringProp("Optional simulator/emulator device ID."),
                    "deviceSerial": stringProp("Physical phone/tablet serial or UDID for physical_device mode."),
                    "deviceTransport": enumProp(["usb", "wifi_adb", "wifi_hdc", "devicectl"], "Physical device transport."),
                    "linuxRemoteKind": enumProp(["remote_lima", "bare_metal_ssh"], "Remote Linux SSH execution mode."),
                    "webRemoteKind": enumProp(["remote_url", "remote_browser"], "Remote Web LAN execution mode."),
                    "imageRef": stringProp("OCI image or ISO reference for provisioning."),
                    "virtioDriversPath": stringProp("Local VirtIO ARM64 drivers path for Windows VM provisioning."),
                    "goldenHost": stringProp("LAN SSH host carrying a golden VM cache image."),
                    "goldenPath": stringProp("Path to golden VM cache image."),
                    "goldenSHA256": stringProp("Expected 64-hex SHA-256 digest of golden VM cache image."),
                    "cpuCores": intProp("VM CPU core count.", min: 1, max: 128),
                    "memoryGB": intProp("VM memory allocation in GiB.", min: 1, max: 512),
                    "diskGB": intProp("VM disk allocation in GiB.", min: 4, max: 4096),
                    "autoPullFromLAN": boolProp("Automatically pull golden images from configured LAN cache host."),
                    "vncPort": intProp("Optional VNC port for a machine entry.", min: 1, max: 65535),
                    "vncKeychainRef": stringProp("Optional macOS Keychain account reference (never plaintext password)."),
                    "notes": stringProp("Optional descriptive notes for a machine entry."),
                    "setActive": boolProp("Activate the added machine for its declared platforms.", defaultValue: false),
                    "discover": boolProp("Run read-only LAN/fleet peer discovery (Bonjour, ssh config, optional Tailscale).", defaultValue: false),
                    "installHelpers": boolProp("Install or verify warm guest helpers during pairing.", defaultValue: false),
                    "dryRun": boolProp("Preview changes without mutating state or downloading images.", defaultValue: true),
                    "execute": boolProp("Execute provisioning actions for machines.provision.", defaultValue: false),
                    "autoAcceptLocal": boolProp("Accept safe local setup steps without downloads.", defaultValue: false),
                    "skipDownloads": boolProp("Skip multi-GB image downloads.", defaultValue: true),
                    "allowDownloads": boolProp("Allow image downloads during apply.", defaultValue: false),
                    "fixSafe": boolProp("Apply safe deterministic doctor repairs.", defaultValue: false),
                    "preferLan": boolProp("Prefer paired LAN runners.", defaultValue: false),
                    "resume": boolProp("Resume interrupted onboarding steps.", defaultValue: false),
                    "write": boolProp("Write proposed project manifest edits.", defaultValue: false),
                    "repair": boolProp("Repair quarantined platform entries in project manifest.", defaultValue: false),
                    "archetype": enumProp(["split-workspace", "media-player", "web-app"], "Golden shell archetype for onboard.project."),
                    "withShell": boolProp("Scaffold golden shell sources alongside DESIGN.md and faber.yaml.", defaultValue: false),
                    "force": boolProp("Overwrite existing files when scaffolding a golden shell.", defaultValue: false),
                    "deep": boolProp("Run deep active canary verification.", defaultValue: false),
                    "aiAction": enumProp(["status", "scan", "probe", "set", "remove"], "AI provider sub-action.", defaultValue: "status"),
                    "provider": stringProp("AI provider identifier."),
                    "kind": stringProp("AI provider kind (ollama, lmstudio, openai_compat, anthropic, gemini, cli)."),
                    "baseURL": stringProp("AI provider base URL."),
                    "model": stringProp("AI model identifier."),
                    "allowCloudAI": boolProp("Explicit opt-in for cloud AI providers.", defaultValue: false),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_target",
                "Manage a target. Smoke starts an idle target, verifies preview, inspect and live audit across all declared routes, then stops its session. Requires id and manifest. Input dispatches once against an explicit preview frame. Its effect remains unverified. Never retry automatically. Also serves onboard.apply, onboard.pair, onboard.ai, and onboard.project.",
                [
                    "op": enumProp(["list", "smoke", "input", "console.input", "up", "down", "set", "snapshot", "restore", "suspend", "resume", "provision", "import", "onboard.apply", "onboard.pair", "onboard.ai", "onboard.project"] + ConsoleOperation.allCases.map(\.rawValue), "Target operation."),
                    "onboardRequest": onboardRequestSchema,
                    "name": stringProp("Device name for provision or import. Linux client guests use faber-linux-gnome or faber-linux-kde."),
                    "path": stringProp("Local image for import. Omit for a HarmonyOS rescan."),
                    "sha256": stringProp("Published SHA-256 digest of the mobile image to import."),
                    "channel": stringProp("Release channel for provision.", defaultValue: "stable"),
                    "fromLan": stringProp("Optional LAN SSH cache host for provision."),
                    "dryRun": boolProp("Plan provision or import without installing or launching anything.", defaultValue: false),
                    "id": stringProp("Target id."),
                    "target": stringProp("Alias for target id."),
                    "session": stringProp("Exact live frame session for input."),
                    "epoch": intProp("Exact live frame epoch for input.", min: 0),
                    "action": previewInputActionSchema,
                    "request": consoleRequestSchema,
                    "url": stringProp("Page URL for up."),
                    "platform": enumProp(allPlatforms, "Target platform."),
                    "device": stringProp("Managed VM, simulator, avd:<name> or emulator-<port> for up."),
                    "bundleId": stringProp("Native application identifier for up."),
                    "posture": enumProp(postures, "Device posture for up or set."),
                    "manifest": stringProp("Path to faber.yaml for up, set, or smoke. Linux desktop targets infer the matching guest."),
                    "parity": boolProp("Run full GUI/CLI/MCP parity happy-path smoke chain.", defaultValue: false),
                    "faultMatrix": boolProp("Run 18-path fault-injection and runtime fault matrix.", defaultValue: false),
                    "behavioralParity": boolProp("Run behavioral parity gate (non-certifying SYNTHETIC_ONLY unless real observations are supplied).", defaultValue: false),
                    "observations": stringProp("Optional real contract observations JSON file for behavioralParity smoke."),
                    "route": stringProp("Route id for set."),
                    "routeId": stringProp("Alias for route id."),
                    "background": boolProp("Allow pressure eviction while idle."),
                    "priority": intProp("Lower numbers are evicted first.", min: -1000, max: 1000),
                    "width": intProp("Live frame pixel width for input, otherwise logical viewport width.", min: 1, max: 65535),
                    "height": intProp("Live frame pixel height for input, otherwise logical viewport height.", min: 1, max: 65535),
                    "theme": enumProp(["light", "dark", "system"], "Appearance theme. System is available for Linux desktop previews."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_app",
                "Launch, kill, route a target through the runtime driver, or open a project live in the Workbench app.",
                [
                    "op": enumProp(["launch", "kill", "route", "open"], "App runtime operation."),
                    "target": stringProp("Target id."),
                    "manifest": stringProp("Path to faber.yaml, faber.routes.json, or project repository root."),
                    "url": stringProp("Explicit URL."),
                    "route": stringProp("Route path such as /inbox."),
                    "workspace": enumProp(["workbench", "designAtlas"], "Optional workspace mode for op='open'."),
                    "lens": enumProp(["focus", "compare", "review", "icon"], "Optional Workbench lens for op='open'."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_inspect",
                "Bind @e refs, frames, delta snapshots, and a redacted log cursor for a target.",
                [
                    "target": stringProp("Target id."),
                    "mode": enumProp(["fast", "evidence"], "Observation mode: 'fast' skips redundant double-bracket SSIM/3x DOM walks; 'evidence' enforces strict double-bracket lossless 2x PNG.", defaultValue: "fast"),
                    "includeImage": boolProp("Capture and persist screenshot image (default true; set false for fast JSON-only AX/DOM).", defaultValue: true),
                    "sinceSnapshot": stringProp("Previous snapshot id to return only changed/added/removed refs and bounds."),
                    "imageFormat": enumProp(["png", "jpeg", "webp"], "Image encoding format for exploration captures (default 'png').", defaultValue: "png"),
                    "scale": numberProp("Optional downscale factor in [0.1, 2.0] for lightweight exploration.", min: 0.1, max: 2.0),
                    "roi": [
                        "type": "array",
                        "items": ["type": "number"],
                        "minItems": 4,
                        "maxItems": 4,
                        "description": "Optional logical crop region [x, y, width, height].",
                    ],
                    "cacheTtlMs": intProp("Short-TTL in-memory cache window in milliseconds for identical idempotent reads (0 disables).", min: 0, max: 30_000, defaultValue: 2_500),
                    "som": boolProp("Render the Set-of-Mark frame.", defaultValue: false),
                    "logs": boolProp("Include the redacted log cursor.", defaultValue: false),
                    "after": intProp("Return log lines after this sequence.", min: 0),
                    "limit": intProp("Maximum number of log lines.", min: 1, max: 200, defaultValue: 50),
                    "depth": intProp("Accessibility tree depth.", min: 1, max: 64),
                    "interactive": boolProp("Request an interactive inspection.", defaultValue: false),
                ],
                required: ["target"],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_act",
                "Dispatch one action or a batch of steps against the latest or explicit snapshot. Never replays a lost reply.",
                [
                    "target": stringProp("Target id."),
                    "op": enumProp(["tap", "type", "key", "swipe", "scroll", "back", "wait"], "Single action operation (required unless 'steps' is provided)."),
                    "mode": enumProp(["fast", "evidence"], "Execution mode: 'fast' skips redundant double-bracket SSIM/3x DOM walks; 'evidence' preserves strict verification receipts.", defaultValue: "fast"),
                    "steps": batchStepsSchema(),
                    "returnOnlyFinal": boolProp("For batch 'steps', omit intermediate step snapshots from the response and return only final state plus compact step summaries.", defaultValue: true),
                    "extract": arrayProp("Optional selectors ('route', 'snapshot', 'refs', 'text', 'node:@eN') to project from the final state in batch mode."),
                    "stopOnError": boolProp("Stop executing remaining batch steps on first failure (default true).", defaultValue: true),
                    "ref": stringProp("@eN ref from the bound snapshot."),
                    "element": stringProp("Semantic element name."),
                    "text": stringProp("Text for type."),
                    "key": stringProp("Key name."),
                    "xy": stringProp("x,y logical point."),
                    "end": stringProp("Swipe end x,y."),
                    "delta": stringProp("Scroll delta x,y."),
                    "norm": stringProp("Normalized x,y in 0...1."),
                    "durationMs": intProp("Wait or swipe duration in milliseconds.", min: 0, max: 60_000),
                    "timeoutMs": intProp("Time budget for dispatch and settling in milliseconds.", min: 100, max: 600_000, defaultValue: 5_000),
                    "snapshot": stringProp("Explicit snapshot id."),
                    "epoch": intProp("Explicit epoch.", min: 0),
                    "actionId": stringProp("Idempotency key."),
                    "expectRoute": stringProp("Route that must be observed."),
                    "thenInspect": boolProp("Inspect again after a settled action.", defaultValue: false),
                ],
                required: ["target"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_matrix",
                "Run declared faber.yaml matrix cells or work with browser parity boards.",
                [
                    "manifest": stringProp("Path to faber.yaml."),
                    "scenarios": arrayProp("Scenario ids."),
                    "targets": arrayProp("Target ids."),
                    "critique": boolProp("Run opt-in decoupled 2-step Analyze-then-Judge critique.", defaultValue: false),
                    "requireCritique": boolProp("Fail if critique is UNMEASURED or reports FAIL items.", defaultValue: false),
                    "authorFamily": stringProp("Author model family (google|openai|anthropic|xai) for cross-family critique enforcement."),
                    "webObserve": stringProp("Exclusive. JSON plan path. Starts isolated sessions, dispatches input and freezes results."),
                    "webRun": stringProp("Exclusive. Recheck a frozen browser run by ID."),
                    "parity": parityInputSchema(),
                ],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_diff",
                "Compare two PNGs with perceptual SSIM and fail closed on a fully masked frame.",
                [
                    "before": stringProp("Baseline PNG or directory."),
                    "after": stringProp("Candidate PNG or directory."),
                    "threshold": numberProp("Maximum pixel diff ratio.", min: 0.0, max: 1.0, defaultValue: 0.01),
                    "minSsim": numberProp("Minimum SSIM.", min: 0.0, max: 1.0, defaultValue: 0.95),
                    "heatmap": stringProp("Heatmap PNG path."),
                    "out": stringProp("Contact sheet PNG path."),
                    "ignore": arrayProp("Ignore regions as x,y,width,height."),
                ],
                required: ["before", "after"],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_baseline",
                "Save, check, or list a canonical visual baseline.",
                [
                    "op": enumProp(["save", "check", "list"], "Baseline operation."),
                    "image": stringProp("PNG path for save or check."),
                    "platform": enumProp(allPlatforms, "Platform name."),
                    "name": stringProp("Screen name."),
                    "theme": enumProp(["light", "dark"], "Theme variant.", defaultValue: "light"),
                    "posture": enumProp(postures, "Device posture."),
                    "dir": stringProp("Baseline store directory."),
                    "threshold": numberProp("Maximum pixel diff ratio.", min: 0.0, max: 1.0),
                    "minSsim": numberProp("Minimum SSIM.", min: 0.0, max: 1.0),
                    "heatmap": stringProp("Heatmap PNG path."),
                    "out": stringProp("Contact sheet PNG path."),
                    "ignore": arrayProp("Ignore regions as x,y,width,height."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_audit",
                "Run the executable HIG audit (requires explicit scope: target, path, manifest, bundle, inspectJson, assets: true, or rubric: true).",
                [
                    "platform": enumProp(allPlatforms, "Optional platform. Linux desktop targets select linux automatically."),
                    "target": stringProp("Manifest target ID (linux-gnome or linux-kde for desktop source checks), or active target ID."),
                    "path": stringProp("Source path or asset directory for the icon gate."),
                    "targetPath": stringProp("Alias for source path."),
                    "manifest": stringProp("Path to faber.yaml."),
                    "assets": boolProp("Measure Dock, tray, Windows, Android, HarmonyOS, Linux, and web icons.", defaultValue: false),
                    "static": boolProp("Run source checks. Linux desktop targets report toolkit evidence separately from visual verification.", defaultValue: false),
                    "mode": enumProp(["fast", "evidence"], "Audit execution mode: 'fast' routes unpinned static-only checks through InProcessStaticAuditor (zero Python spawn); 'evidence' runs full conformance AST analyzers.", defaultValue: "evidence"),
                    "live": boolProp("Grade a live observation.", defaultValue: false),
                    "rubric": boolProp("Prepare advisory prompts for up to 12 screens.", defaultValue: false),
                    "bundle": stringProp("EvidenceBundle directory."),
                    "inspectJson": stringProp("Inspect observation JSON file."),
                    "geometryJson": stringProp("Alias for inspectJson."),
                    "image": stringProp("Matching clean PNG capture."),
                    "includeInferred": boolProp("Include non-blocking inferred findings.", defaultValue: false),
                    "strict": boolProp("Fail on measured violations.", defaultValue: false),
                    "changedOnly": boolProp("Limit to changed files.", defaultValue: false),
                    "baseline": stringProp("Ratchet baseline file."),
                    "maxSuppressions": intProp("Fail if active faber-allow/allowlist suppressions exceed N.", min: 0),
                    "requireFull": boolProp("Fail if coverageStatus != FULL.", defaultValue: false),
                    "evidenceReceipt": stringProp("Saved visual/matrix receipt JSON path for AUD-STALE-EVIDENCE check."),
                    "critique": boolProp("Run opt-in decoupled 2-step Analyze-then-Judge critique.", defaultValue: false),
                    "requireCritique": boolProp("Fail if critique is UNMEASURED or reports FAIL items.", defaultValue: false),
                    "authorFamily": stringProp("Author model family (google|openai|anthropic|xai) for cross-family critique enforcement."),
                ],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_check",
                "Run unified honest UI check: static audit + binary/icon asset gate + optional native OS audit drivers (Playwright/axe for web; remote Mac mini XCUI for macos/ios).",
                [
                    "dir": stringProp("Target repository directory (defaults to current working directory)."),
                    "path": stringProp("Alias for dir."),
                    "platform": enumProp(allPlatforms, "Optional explicit platform filter."),
                    "host": stringProp("Optional SSH host alias for isolated remote macOS/iOS native audits."),
                    "changedOnly": boolProp("Limit static audit to git-changed files.", defaultValue: false),
                    "noAssets": boolProp("Skip Stage 2 binary & icon asset gate.", defaultValue: false),
                    "native": boolProp("Run Stage 3 native OS audit drivers (honestly UNMEASURED if runner/tooling absent).", defaultValue: false),
                    "updateSnapshots": boolProp("Write/update .faber/snapshots/**/*.tree.yaml baselines when running --native.", defaultValue: false),
                    "maxSuppressions": intProp("Fail if active faber-allow/allowlist suppressions exceed N.", min: 0),
                    "evidenceReceipt": stringProp("Saved visual/matrix receipt JSON path for AUD-STALE-EVIDENCE check."),
                    "strict": boolProp("Treat measured warnings as failures.", defaultValue: false),
                ],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
            tool(
                "faber_hig",
                "List, fetch, crosswalk, search, inspect eras, brief, learn, or promote HIG guidelines.",
                [
                    "op": enumProp(["eras", "list", "rule", "crosswalk", "search", "brief", "learn", "promote"], "HIG operation."),
                    "manifest": stringProp("Optional faber.yaml path for eras."),
                    "id": stringProp("Rule id, legacy alias, or scar id."),
                    "pattern": stringProp("Crosswalk pattern id."),
                    "query": stringProp("Search text."),
                    "platform": enumProp(allPlatforms, "Platform filter or brief/flywheel platform."),
                    "surface": stringProp("Comma-separated surface ids for brief (e.g. dock-icon,tray-icon,window-shell)."),
                    "guidelines": stringProp("Guidelines directory override for brief."),
                    "stacks": stringProp("Stacks directory override for brief."),
                    "limit": intProp("Maximum rules returned by list or search.", min: 1, max: 500, defaultValue: 50),
                    "offset": intProp("Zero-based offset for list or search pagination.", min: 0, defaultValue: 0),
                    "compact": boolProp("Return compact rule summaries (default true for list/search).", defaultValue: true),
                    "full": boolProp("Return full guideline records instead of compact summaries.", defaultValue: false),
                    "inbox": stringProp("Scar inbox directory for learn or promote."),
                    "note": stringProp("Scar description note for learn or promote."),
                    "tier": enumProp(["assets", "static"], "Rule enforcement tier for learn or promote.", defaultValue: "assets"),
                    "ruleId": stringProp("Candidate rule id for learn or promote."),
                    "bad": stringProp("Path to failing sample asset/file for learn or promote."),
                    "good": stringProp("Path to passing sample asset/file for learn or promote."),
                    "clean": stringProp("Path to clean control sample for learn or promote."),
                    "title": stringProp("Rule title for learn or promote."),
                    "citation": stringProp("Official HIG citation URL/key for learn or promote."),
                    "citationSha256": stringProp("Pinned SHA-256 of citation for learn or promote."),
                    "observedSha256": stringProp("Observed SHA-256 of citation for learn or promote."),
                    "threshold": stringProp("Numeric threshold expression for learn or promote."),
                    "since": stringProp("Minimum OS version for learn or promote."),
                    "nativeFix": stringProp("Native remediation guidance for learn or promote."),
                    "golden": stringProp("Golden example reference for learn or promote."),
                    "detect": stringProp("Detection expression for learn or promote."),
                    "confidence": enumProp(["measured", "inferred", "advisory"], "Rule confidence level for learn or promote.", defaultValue: "measured"),
                    "apply": boolProp("Write promoted rule into --rules file (promote only).", defaultValue: false),
                    "rules": stringProp("Caller-supplied rules file path for promote --apply."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_pins",
                "List, add, verify, resolve, or export Smart Pins.",
                [
                    "op": enumProp(["list", "add", "verify", "resolve", "export"], "Smart Pin operation."),
                    "project": stringProp("Project id."),
                    "session": stringProp("Session id."),
                    "target": stringProp("Target id."),
                    "platform": enumProp(allPlatforms, "Platform."),
                    "device": enumProp(["desktop", "phone"], "Device class.", defaultValue: "desktop"),
                    "screen": stringProp("Screen id."),
                    "nx": numberProp("Normalized x coordinate.", min: 0.0, max: 1.0),
                    "ny": numberProp("Normalized y coordinate.", min: 0.0, max: 1.0),
                    "note": stringProp("One-line pin note."),
                    "role": stringProp("Accessibility role for local pin node."),
                    "name": stringProp("Accessibility name for local pin node."),
                    "id": stringProp("Pin id."),
                    "state": enumProp(["still-failing", "cleared", "needs-a-look"], "Verification state."),
                    "sha": stringProp("Resolution git commit SHA."),
                    "format": enumProp(["agent-brief", "json", "markdown"], "Export format.", defaultValue: "agent-brief"),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_icon",
                "Icon Smith operations: list targets, initialize, edit, discover, compare, validate, build, import-foreground, or sample-background.",
                [
                    "op": enumProp(["targets", "init", "edit", "discover", "compare", "validate", "build", "import-foreground", "sample-background"], "Icon Smith operation."),
                    "action": enumProp(["list", "add", "snapshot", "select", "pin", "move", "remove", "layout", "clear"], "Comparison operation."),
                    "args": arrayProp("Comparison arguments, in CLI order."),
                    "state": stringProp("Comparison board state path."),
                    "dir": stringProp("Project directory for init or discover."),
                    "input": stringProp("Input project.json, .icon bundle, directory, or image path."),
                    "edit": stringProp("Icon edit JSON: layer ops (reset, delete, move, transform, layer-state) with layer UUID id or layerName (move uses destination; transform uses scale, offsetX, offsetY, rotationDegrees, opacity, optional platform and resetPlatform; layer-state uses visible, glass, specular, contactShadow, translucency), background op (fillType [solid, gradient, material, preset, image], color, startColor, endColor, angleDegrees, gradientKind, preset, assetPath, appearance, enabled), background-texture op (enabled, kind, intensity, assetPath, seed, appearance), platform-background op (platform, backgroundStyle [os-default, freeform-transparent, plated-background]), or tray-icon op (traySource [auto, custom], assetPath, scale, alphaThreshold, renderingMode, opticalFit, opticalWeightCompensation, opticalCentering, templateStyle, resetTray). Leaves input unchanged unless write is true."),
                    "write": boolProp("Write edited project atomically in place instead of stdout-only preview (cannot combine with preview: true).", defaultValue: false),
                    "preview": boolProp("Return dry-run preview envelope with base/candidate digests and forward/inverse patches (cannot combine with write: true).", defaultValue: false),
                    "expectedDigest": stringProp("Non-empty expected base SHA-256 digest for optimistic concurrency check on edit."),
                    "out": stringProp("Output directory (build) or output PNG path (import-foreground/sample-background)."),
                    "name": stringProp("Display app name for init."),
                    "appId": stringProp("Bundle / application identifier for init or build."),
                    "material": enumProp(["editorial", "glass", "obsidian", "emerald", "white"], "Background preset for init.", defaultValue: "editorial"),
                    "targets": arrayProp("Export targets for build (apple, android, windows, linux, harmony, web, or all)."),
                    "appearances": arrayProp("Optional Apple appearance renders (light, dark, clear, tinted, all)."),
                    "size": intProp("Square output pixel size for import-foreground or sample-background.", min: 16, max: 4096, defaultValue: 1024),
                    "grain": numberProp("Micro-grain strength for sample-background.", min: 0.0, max: 5.0, defaultValue: 1.0),
                    "noVision": boolProp("Skip Apple Vision cutout and use deterministic flood fill.", defaultValue: false),
                    "force": boolProp("Overwrite existing files in init.", defaultValue: false),
                ],
                required: ["op"],
                annotations: annotations(readOnly: false, idempotent: false, destructive: false)
            ),
            tool(
                "faber_spec",
                "Inspect the Living Spec Registry, check SDK freshness, inspect/lock project eras, or run radar refresh.",
                [
                    "op": enumProp(["list", "inspect", "status", "lock", "check-freshness", "refresh"], "Spec operation."),
                    "platform": enumProp(allPlatforms, "Platform for spec inspect."),
                    "project": stringProp("Project directory for spec status or lock."),
                    "minMacosSdk": numberProp("Minimum macOS SDK version for check-freshness.", min: 10.0, max: 100.0, defaultValue: 26.0),
                    "due": boolProp("Only run radar refresh if interval elapsed.", defaultValue: false),
                    "force": boolProp("Force radar refresh even if interval has not elapsed.", defaultValue: false),
                    "autoPromoteSafe": boolProp("Report safe promotion candidates (report-only).", defaultValue: false),
                    "observe": arrayProp("Citation SHA-256 observations formatted as <citation=sha256> for refresh."),
                    "compact": boolProp("Emit compact summary for refresh (default true).", defaultValue: true),
                    "full": boolProp("Emit unbounded refresh report.", defaultValue: false),
                    "limit": intProp("Maximum list items in compact refresh output.", min: 0, max: 500, defaultValue: 20),
                    "guidelines": stringProp("Guidelines directory override for refresh."),
                    "state": stringProp("Radar state JSON path override for refresh."),
                ],
                required: ["op"],
                annotations: annotations(readOnly: true, idempotent: true, destructive: false)
            ),
        ]
    }

    // MARK: - Schema Builders

    private static func batchStepsSchema() -> [String: Any] {
        let stepProperties: [String: Any] = [
            "op": enumProp(["tap", "type", "key", "swipe", "scroll", "back", "wait", "wait_for", "assert", "inspect"], "Batch step operation."),
            "mode": enumProp(["fast", "evidence"], "Optional per-step mode override."),
            "ref": stringProp("@eN ref for action or wait_for."),
            "element": stringProp("Semantic element name for action or wait_for."),
            "text": stringProp("Text for type or wait_for substring match."),
            "key": stringProp("Key name."),
            "xy": stringProp("x,y logical point."),
            "end": stringProp("Swipe end x,y."),
            "delta": stringProp("Scroll delta x,y."),
            "norm": stringProp("Normalized x,y in 0...1."),
            "durationMs": intProp("Wait or swipe duration in milliseconds.", min: 0, max: 60_000),
            "timeoutMs": intProp("Step timeout budget in milliseconds.", min: 100, max: 600_000),
            "snapshot": stringProp("Optional explicit snapshot id."),
            "epoch": intProp("Optional explicit epoch.", min: 0),
            "actionId": stringProp("Optional idempotency key."),
            "expectRoute": stringProp("Expected route for action, wait_for, or assert."),
            "expression": stringProp("Assertion expression for assert (e.g. 'route==/home', 'contains:Save', 'visible:@e3')."),
            "thenInspect": boolProp("Capture follow-up inspection after this step."),
            "includeImage": boolProp("For inspect steps, include screenshot bytes (default false)."),
            "sinceSnapshot": stringProp("For inspect steps, compute delta against this snapshot id."),
            "imageFormat": enumProp(["png", "jpeg", "webp"], "Image format for inspect steps."),
            "scale": numberProp("Image downscale factor in [0.1, 2.0].", min: 0.1, max: 2.0),
            "roi": [
                "type": "array",
                "items": ["type": "number"],
                "minItems": 4,
                "maxItems": 4,
                "description": "Optional logical crop region [x, y, width, height].",
            ],
            "som": boolProp("Render Set-of-Mark frame on inspect steps."),
            "logs": boolProp("Include redacted logs on inspect steps."),
            "after": intProp("Log cursor offset on inspect steps.", min: 0),
            "depth": intProp("AX depth limit on inspect steps.", min: 1, max: 64),
            "limit": intProp("Maximum log lines on inspect steps.", min: 1, max: 200),
            "interactive": boolProp("Filter to interactive nodes on inspect steps."),
        ]
        return [
            "type": "array",
            "description": "Ordered macro steps executed in a single MCP round-trip (reusing session/epoch/snapshot).",
            "items": [
                "type": "object",
                "properties": stepProperties,
                "required": ["op"],
                "additionalProperties": false,
            ],
        ]
    }

    private static func parityInputSchema() -> [String: Any] {
        let widths = ParityRequest.viewportWidths
        let heights = ParityRequest.viewportHeights
        let properties: [String: Any] = [
            "op": enumProp(ParityOp.allCases.map(\.rawValue), "Call describe to discover each operation's fields."),
            "id": stringProp("Parity board ID."),
            "mode": enumProp(ParityMode.allCases.map(\.rawValue), "Browser parity mode."),
            "url": stringProp("HTTP or HTTPS URL without credentials."),
            "width": intProp("CSS viewport width. Supply height as well.", min: widths.lowerBound, max: widths.upperBound),
            "height": intProp("CSS viewport height. Supply width as well.", min: heights.lowerBound, max: heights.upperBound),
            "theme": enumProp(ParityRequest.themes, "Color scheme."),
            "locale": stringProp("Use system or a locale such as en-US."),
            "browser": enumProp(ParityBrowser.allCases.map(\.rawValue), "Browser column key."),
            "scroll": numberProp("Normalized scroll position.", min: 0, max: 1),
            "revision": stringProp("Capture revision."),
            "x": numberProp("Normalized horizontal position.", min: 0, max: 1),
            "y": numberProp("Normalized vertical position.", min: 0, max: 1),
            "note": stringProp("Annotation text."),
            "operationId": stringProp("Idempotency key for open or mark."),
        ]
        return [
            "type": "object",
            "description": "Exclusive parity board request. Supply parity as the only argument.",
            "properties": properties,
            "additionalProperties": false,
            "required": ["op"],
        ]
    }

    private static func tool(
        _ name: String,
        _ description: String,
        _ properties: [String: Any],
        required: [String] = [],
        annotations: [String: Any]
    ) -> [String: Any] {
        var schema: [String: Any] = [
            "type": "object",
            "properties": properties,
            "additionalProperties": false,
        ]
        if !required.isEmpty { schema["required"] = required }
        return [
            "name": name,
            "description": description,
            "inputSchema": schema,
            "annotations": annotations,
        ]
    }

    private static func annotations(
        readOnly: Bool,
        idempotent: Bool,
        destructive: Bool,
        openWorld: Bool = false
    ) -> [String: Any] {
        [
            "readOnlyHint": readOnly,
            "idempotentHint": idempotent,
            "destructiveHint": destructive,
            "openWorldHint": openWorld,
        ]
    }

    private static func stringProp(_ description: String, defaultValue: String? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "string", "description": description]
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func enumProp(_ values: [String], _ description: String, defaultValue: String? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "string", "enum": values, "description": description]
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func boolProp(_ description: String, defaultValue: Bool? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "boolean", "description": description]
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func intProp(_ description: String, min: Int? = nil, max: Int? = nil, defaultValue: Int? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "integer", "description": description]
        if let min { prop["minimum"] = min }
        if let max { prop["maximum"] = max }
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func numberProp(_ description: String, min: Double? = nil, max: Double? = nil, defaultValue: Double? = nil) -> [String: Any] {
        var prop: [String: Any] = ["type": "number", "description": description]
        if let min { prop["minimum"] = min }
        if let max { prop["maximum"] = max }
        if let defaultValue { prop["default"] = defaultValue }
        return prop
    }

    private static func arrayProp(_ description: String) -> [String: Any] {
        ["type": "array", "items": ["type": "string"], "description": description]
    }
}
