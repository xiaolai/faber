import FaberPortableCore
import FaberSpecRegistry
import Foundation
import Testing

@Suite("Host Capability, Verified Byte Loading & Strict Pagination")
struct HostCapabilityTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    // MARK: - Controller vs Executor vs Observed Target Separation

    @Test("design describe separates controller OS, executor OS, and keeps observed empty when unexecuted")
    func separatesControllerExecutorAndObservedEvidence() throws {
        let linuxEnv = HostEnvironment(
            controllerOS: "linux",
            controllerArch: "x86_64",
            executorOS: "linux",
            isolation: "in-process",
            supportsDaemon: false,
            supportsLocalVM: false,
            supportsBrowserExecution: false
        )

        let receipt = HostCapabilityEvaluator.describe(environment: linuxEnv)
        #expect(receipt.ok)
        #expect(receipt.mode == "in-process")
        #expect(receipt.controllerOS == "linux")
        #expect(receipt.controllerArch == "x86_64")
        #expect(receipt.executorOS == "linux")
        #expect(receipt.observed.isEmpty, "Unexecuted describe must never fabricate observed target evidence")
        #expect(receipt.supportedOperations == ["hig/list", "design/describe"])

        let higEntry = try #require(receipt.capabilities.first { $0.operation == "hig/list" })
        #expect(higEntry.availability == .available)
        #expect(higEntry.isolation == "in-process")
        #expect(higEntry.observed.isEmpty)

        // Requesting Safari on Linux must fail closed with explicit reason & remediation and empty observed.
        let safariReceipt = HostCapabilityEvaluator.describe(
            environment: linuxEnv,
            target: "web-safari",
            product: "safari",
            operation: "design/verify"
        )
        let safariEntry = try #require(safariReceipt.capabilities.first)
        #expect(safariEntry.controllerOS == "linux")
        #expect(safariEntry.executorOS == "linux")
        #expect(safariEntry.target == "web-safari")
        #expect(safariEntry.product == "safari")
        #expect(safariEntry.availability == .unavailable)
        #expect(safariEntry.isolation == "none")
        #expect(!safariEntry.reason.isEmpty)
        #expect(!safariEntry.remediation.isEmpty)
        #expect(safariEntry.observed.isEmpty)
    }

    @Test("Windows controller querying macOS native execution fails closed with zero host daemon launch")
    func windowsControllerFailsClosedForMacOSNativeTarget() throws {
        let windowsEnv = HostEnvironment(
            controllerOS: "windows",
            controllerArch: "x86_64",
            executorOS: "windows",
            isolation: "in-process",
            supportsDaemon: false,
            supportsLocalVM: false,
            supportsBrowserExecution: false
        )
        let output = PortableProbeCLI.run(
            arguments: ["design", "describe", "--target", "macos", "--product", "macos-native", "--operation", "design/open", "--json"],
            environment: windowsEnv
        )
        #expect(output.exitCode == 0)
        let receipt = try JSONDecoder().decode(DesignDescribeReceipt.self, from: Data(output.stdout.utf8))
        #expect(receipt.controllerOS == "windows")
        #expect(receipt.executorOS == "windows")
        #expect(receipt.observed.isEmpty)

        let entry = try #require(receipt.capabilities.first)
        #expect(entry.availability == .unavailable)
        #expect(entry.reason.contains("windows"))
        #expect(entry.remediation.contains("macOS"))
        #expect(entry.observed.isEmpty)
    }

    // MARK: - Symlink-Free Verified Byte Loading & Tamper Rejection

    @Test("PortableGuidelinesStore loads plain-file copy in path with spaces and CJK, and rejects missing or tampered bytes")
    func verifiedByteLoadingAndTamperRejection() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("faber portable 测试 \(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        var relPaths = PlatformID.allCases.map { "stacks/\($0.rawValue)/pins.lock.json" }
        relPaths += ["guidelines/pins.lock.json", "guidelines/registry.json"]
        relPaths += PlatformID.allCases.map { "guidelines/\($0.guidelinesKey)/rules.yaml" }

        for rel in relPaths {
            let src = Self.repoRoot.appendingPathComponent(rel)
            let dst = tempRoot.appendingPathComponent(rel)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: dst)
        }

        // Valid plain-file load succeeds and parses macOS rules directly from verified bytes.
        let store = try PortableGuidelinesStore.load(root: tempRoot)
        let macRules = try store.loadRules(platform: .macos)
        #expect(!macRules.isEmpty)

        // Tamper a single byte in macos/rules.yaml → must fail closed (never fall back to cwd/home).
        let macYAML = tempRoot.appendingPathComponent("guidelines/macos/rules.yaml")
        let originalBytes = try Data(contentsOf: macYAML)
        try (originalBytes + Data("# tamper\n".utf8)).write(to: macYAML)
        #expect(throws: GuidelinesLockError.self) {
            _ = try PortableGuidelinesStore.load(root: tempRoot)
        }

        // Delete macos/rules.yaml entirely → must fail closed (never search cwd/home).
        try fm.removeItem(at: macYAML)
        #expect(throws: GuidelinesLockError.self) {
            _ = try PortableGuidelinesStore.load(root: tempRoot)
        }
    }

    // MARK: - Strict Pagination & Unsupported Operation Rejection (CLI + MCP)

    @Test("CLI rejects invalid pagination (limit=0, 501, negative offset, float, bool, unknown platform) and unsupported ops")
    func cliStrictValidation() {
        let invalidCases: [[String]] = [
            ["hig", "list", "--platform", "macos", "--limit", "0", "--json"],
            ["hig", "list", "--platform", "macos", "--limit", "501", "--json"],
            ["hig", "list", "--platform", "macos", "--limit", "-5", "--json"],
            ["hig", "list", "--platform", "macos", "--offset", "-1", "--json"],
            ["hig", "list", "--platform", "macos", "--limit", "5.5", "--json"],
            ["hig", "list", "--platform", "macos", "--limit", "true", "--json"],
            ["hig", "list", "--platform", "solaris", "--json"],
            ["hig", "rule", "MAC-001", "--json"],
            ["hig", "search", "window", "--json"],
            ["design", "open", "--json"],
            ["target", "list", "--json"],
        ]

        for args in invalidCases {
            let output = PortableProbeCLI.run(arguments: args)
            #expect(output.exitCode == 2, "Expected exitCode 2 for args \(args), got \(output.exitCode)")
            let parsed = try? PortableJSONValue.parse(Data(output.stdout.utf8))
            #expect(parsed?.objectValue?["ok"]?.boolValue == false, "Expected ok=false JSON receipt for \(args)")
        }
    }

    @Test("MCP enforces lifecycle, strict tool surface, version negotiation, and rejects invalid pagination types")
    func mcpLifecycleAndStrictValidation() throws {
        let server = PortableMCPServer()

        // 1. Initialize with supported version 2025-03-26
        let initReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#.utf8)
        let initRespData = try #require(server.handleMessageData(initReq))
        let initResp = try PortableJSONValue.parse(initRespData)
        #expect(initResp.objectValue?["result"]?.objectValue?["protocolVersion"]?.stringValue == "2025-03-26")

        // 2. Initialize with unknown version falls back to server's supported version (never echoes unknown)
        let unknownVerReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#.utf8)
        let unknownVerData = try #require(server.handleMessageData(unknownVerReq))
        let unknownVerResp = try PortableJSONValue.parse(unknownVerData)
        #expect(unknownVerResp.objectValue?["result"]?.objectValue?["protocolVersion"]?.stringValue == PortableMCPServer.defaultProtocolVersion)

        // 3. notifications/initialized produces no response
        let notifReq = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        #expect(server.handleMessageData(notifReq) == nil)

        // 4. tools/list exposes strictly faber_hig and faber_design_read
        let listReq = Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/list","params":{}}"#.utf8)
        let listData = try #require(server.handleMessageData(listReq))
        let listResp = try PortableJSONValue.parse(listData)
        let tools = try #require(listResp.objectValue?["result"]?.objectValue?["tools"]?.arrayValue)
        let toolNames = tools.compactMap { $0.objectValue?["name"]?.stringValue }
        #expect(toolNames == ["faber_hig", "faber_design_read"])

        // 5. Reject invalid pagination types & bounds (0, 501, -1, 5.5, 5.0, true, "5") and unsupported ops/tools
        let badPayloads: [String] = [
            #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":0}}}"#,
            #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":501}}}"#,
            #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":-1}}}"#,
            #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":5.5}}}"#,
            #"{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":5.0}}}"#,
            #"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":true}}}"#,
            #"{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":"5"}}}"#,
            #"{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":"0"}}}"#,
            #"{"jsonrpc":"2.0","id":18,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":false}}}"#,
            #"{"jsonrpc":"2.0","id":19,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"rule","id":"MAC-001"}}}"#,
            #"{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"faber_design_read","arguments":{"op":"status"}}}"#,
            #"{"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"faber_act","arguments":{"op":"tap","target":"web"}}}"#,
            #"{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","extraField":1}}}"#,
        ]

        for payload in badPayloads {
            let respData = try #require(server.handleMessageData(Data(payload.utf8)))
            let resp = try PortableJSONValue.parse(respData)
            let isError = resp.objectValue?["result"]?.objectValue?["isError"]?.boolValue
            #expect(isError == true, "Expected isError=true for payload: \(payload)")
        }
    }

    @Test("Portable CLI and Portable MCP return identical JSON for hig list page 1 and page 2")
    func cliAndMCPParityForHIGList() throws {
        let server = PortableMCPServer()

        for offset in [0, 5] {
            let cliOut = PortableProbeCLI.run(
                arguments: ["hig", "list", "--platform", "macos", "--limit", "5", "--offset", "\(offset)", "--json"]
            )
            #expect(cliOut.exitCode == 0)

            let mcpReq = Data(
                #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":5,"offset":\#(offset)}}}"#.utf8
            )
            let mcpRespData = try #require(server.handleMessageData(mcpReq))
            let mcpResp = try PortableJSONValue.parse(mcpRespData)
            let result = try #require(mcpResp.objectValue?["result"]?.objectValue)
            #expect(result["isError"]?.boolValue == false)
            let text = try #require(result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)

            #expect(cliOut.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
