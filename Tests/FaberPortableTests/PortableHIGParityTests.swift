import FaberPortableCore
import FaberSpecRegistry
import Foundation
import Testing

@Suite("Portable HIG CLI vs Stdio MCP Parity (WI-011)")
struct PortableHIGParityTests {
    @Test func oversizedFrameDoesNotOverflowOrConsumePartialData() {
        var buffer = Data("Content-Length: \(Int.max)\r\n\r\n{}".utf8)
        let before = buffer
        #expect(PortableMCPServer.extractNextFrame(from: &buffer) == nil)
        #expect(buffer == before)
    }

    // MARK: - Helpers

    private func decodeJSON<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(text.utf8))
    }

    /// Runs a sequence of JSON-RPC messages over real Pipe-backed `PortableMCPServer.runStdio`,
    /// supporting both newline-delimited JSON and `Content-Length` framing.
    private func runStdioSession(
        messages: [String],
        framedWithContentLength: Bool,
        server: PortableMCPServer = PortableMCPServer()
    ) throws -> [PortableJSONValue] {
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        defer {
            try? inputPipe.fileHandleForReading.close()
            try? inputPipe.fileHandleForWriting.close()
            try? outputPipe.fileHandleForReading.close()
            try? outputPipe.fileHandleForWriting.close()
        }

        var payload = Data()
        for msg in messages {
            let body = Data(msg.utf8)
            if framedWithContentLength {
                payload.append(Data("Content-Length: \(body.count)\r\n\r\n".utf8))
                payload.append(body)
            } else {
                payload.append(body)
                payload.append(0x0A)
            }
        }

        let payloadData = payload

        final class IOBox: @unchecked Sendable {
            var output = Data()
            var writeError: (any Error)?
            var readError: (any Error)?
        }
        let io = IOBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? inputPipe.fileHandleForWriting.close()
                group.leave()
            }
            do {
                try inputPipe.fileHandleForWriting.write(contentsOf: payloadData)
            } catch {
                io.writeError = error
            }
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? outputPipe.fileHandleForReading.close()
                group.leave()
            }
            do {
                io.output = try outputPipe.fileHandleForReading.readToEnd() ?? Data()
            } catch {
                io.readError = error
            }
        }

        server.runStdio(input: inputPipe.fileHandleForReading, output: outputPipe.fileHandleForWriting)
        try? outputPipe.fileHandleForWriting.close()
        try? inputPipe.fileHandleForReading.close()
        group.wait()

        if let writeError = io.writeError { throw writeError }
        if let readError = io.readError { throw readError }

        var buffer = io.output
        var responses: [PortableJSONValue] = []
        while let frame = PortableMCPServer.extractNextFrame(from: &buffer) {
            #expect(frame.usedContentLength == framedWithContentLength)
            responses.append(try PortableJSONValue.parse(frame.payload))
        }
        return responses
    }

    private func extractMCPToolTextAndError(_ rpcResponse: PortableJSONValue) throws -> (text: String, isError: Bool) {
        let result = try #require(rpcResponse.objectValue?["result"]?.objectValue)
        let isError = try #require(result["isError"]?.boolValue as Bool?)
        let content = try #require(result["content"]?.arrayValue)
        let first = try #require(content.first?.objectValue)
        #expect(first["type"]?.stringValue == "text")
        let text = try #require(first["text"]?.stringValue)
        return (text, isError)
    }

    // MARK: - Pagination Parity (CLI vs Stdio MCP)

    @Test("CLI hig list --platform macos --limit 5 --offset 0/5 matches stdio MCP faber_hig/list exactly (LF & Content-Length)")
    func cliAndMCPMacOSPaginationPage0AndPage5ExactParity() throws {
        // CLI reference receipts
        let cliPage0 = PortableProbeCLI.run(arguments: ["hig", "list", "--platform", "macos", "--limit", "5", "--offset", "0", "--json"])
        let cliDefaultOffset = PortableProbeCLI.run(arguments: ["hig", "list", "--platform", "macos", "--limit", "5", "--json"])
        let cliPage5 = PortableProbeCLI.run(arguments: ["hig", "list", "--platform", "macos", "--limit", "5", "--offset", "5", "--json"])

        #expect(cliPage0.exitCode == 0)
        #expect(cliDefaultOffset.exitCode == 0)
        #expect(cliPage5.exitCode == 0)
        #expect(cliPage0.stderr.isEmpty)
        #expect(cliPage5.stderr.isEmpty)

        let cliReceipt0 = try decodeJSON(PortableCompactHIGListReceipt.self, from: cliPage0.stdout)
        let cliReceiptDefault = try decodeJSON(PortableCompactHIGListReceipt.self, from: cliDefaultOffset.stdout)
        let cliReceipt5 = try decodeJSON(PortableCompactHIGListReceipt.self, from: cliPage5.stdout)

        #expect(cliReceipt0 == cliReceiptDefault)
        #expect(cliReceipt0.ok)
        #expect(cliReceipt0.compact)
        #expect(cliReceipt0.limit == 5)
        #expect(cliReceipt0.offset == 0)
        #expect(cliReceipt0.count == 5)
        #expect(cliReceipt0.rules.count == 5)
        #expect(cliReceipt0.total >= 10, "Expected at least 10 macOS HIG rules for offset=5 pagination check")

        #expect(cliReceipt5.ok)
        #expect(cliReceipt5.limit == 5)
        #expect(cliReceipt5.offset == 5)
        #expect(cliReceipt5.count == 5)
        #expect(cliReceipt5.total == cliReceipt0.total)

        // Page 0 and Page 5 must have disjoint rule IDs in deterministic order.
        let idsPage0 = cliReceipt0.rules.map(\.id)
        let idsPage5 = cliReceipt5.rules.map(\.id)
        #expect(Set(idsPage0).isDisjoint(with: Set(idsPage5)))

        // Full stdio MCP lifecycle tested with both newline-delimited and Content-Length framing.
        let sessionMessages: [String] = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"wi-011-test","version":"1.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":5,"offset":0}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":5,"offset":5}}}"#,
        ]

        for useContentLength in [false, true] {
            let responses = try runStdioSession(messages: sessionMessages, framedWithContentLength: useContentLength)
            // notifications/initialized produces no response -> 4 responses total
            #expect(responses.count == 4)

            // 1. initialize
            let initResult = try #require(responses[0].objectValue?["result"]?.objectValue)
            #expect(initResult["protocolVersion"]?.stringValue == "2025-06-18")

            // 2. tools/list
            let tools = try #require(responses[1].objectValue?["result"]?.objectValue?["tools"]?.arrayValue)
            #expect(tools.compactMap { $0.objectValue?["name"]?.stringValue } == ["faber_hig", "faber_design_read"])

            // 3. offset=0 parity
            let mcp0 = try extractMCPToolTextAndError(responses[2])
            #expect(!mcp0.isError)
            let mcpReceipt0 = try decodeJSON(PortableCompactHIGListReceipt.self, from: mcp0.text)
            #expect(mcpReceipt0 == cliReceipt0)
            #expect(mcpReceipt0.rules.map(\.id) == idsPage0)

            // 4. offset=5 parity
            let mcp5 = try extractMCPToolTextAndError(responses[3])
            #expect(!mcp5.isError)
            let mcpReceipt5 = try decodeJSON(PortableCompactHIGListReceipt.self, from: mcp5.text)
            #expect(mcpReceipt5 == cliReceipt5)
            #expect(mcpReceipt5.rules.map(\.id) == idsPage5)
        }
    }

    @Test("CLI and MCP match across all 7 platforms, harmonyos alias, full mode, and past-end offset")
    func cliAndMCPAllPlatformsAndFullModeParity() throws {
        let server = PortableMCPServer()
        let platformInputs = ["macos", "ios", "android", "windows", "linux", "harmony", "harmonyos", "web"]

        for plat in platformInputs {
            let cliCompact = PortableProbeCLI.run(arguments: ["hig", "list", "--platform", plat, "--limit", "5", "--json"])
            #expect(cliCompact.exitCode == 0)
            let cliReceipt = try decodeJSON(PortableCompactHIGListReceipt.self, from: cliCompact.stdout)

            let mcpResp = server.callTool(
                name: "faber_hig",
                arguments: ["op": .string("list"), "platform": .string(plat), "limit": .int(5)]
            )
            let mcpText = try #require(mcpResp.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
            #expect(mcpResp.objectValue?["isError"]?.boolValue == false)
            let mcpReceipt = try decodeJSON(PortableCompactHIGListReceipt.self, from: mcpText)

            #expect(mcpReceipt == cliReceipt, "Compact parity mismatch for platform '\(plat)'")
            #expect(cliReceipt.total > 0, "Expected non-empty rules for platform '\(plat)'")
        }

        // Full mode parity
        let cliFull = PortableProbeCLI.run(arguments: ["hig", "list", "--platform", "macos", "--limit", "3", "--full", "--json"])
        #expect(cliFull.exitCode == 0)
        let cliFullReceipt = try decodeJSON(PortableFullHIGListReceipt.self, from: cliFull.stdout)
        let mcpFullResp = server.callTool(
            name: "faber_hig",
            arguments: ["op": .string("list"), "platform": .string("macos"), "limit": .int(3), "full": .bool(true)]
        )
        let mcpFullText = try #require(mcpFullResp.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
        let mcpFullReceipt = try decodeJSON(PortableFullHIGListReceipt.self, from: mcpFullText)
        #expect(mcpFullReceipt == cliFullReceipt)
        #expect(!cliFullReceipt.compact)

        // Past-end offset returns empty slice with ok=true, truncated=false
        let cliPastEnd = PortableProbeCLI.run(arguments: ["hig", "list", "--platform", "macos", "--limit", "5", "--offset", "99999", "--json"])
        #expect(cliPastEnd.exitCode == 0)
        let cliPastEndReceipt = try decodeJSON(PortableCompactHIGListReceipt.self, from: cliPastEnd.stdout)
        let mcpPastEndResp = server.callTool(
            name: "faber_hig",
            arguments: ["op": .string("list"), "platform": .string("macos"), "limit": .int(5), "offset": .int(99_999)]
        )
        let mcpPastEndText = try #require(mcpPastEndResp.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
        let mcpPastEndReceipt = try decodeJSON(PortableCompactHIGListReceipt.self, from: mcpPastEndText)
        #expect(cliPastEndReceipt == mcpPastEndReceipt)
        #expect(cliPastEndReceipt.count == 0)
        #expect(cliPastEndReceipt.rules.isEmpty)
        #expect(!cliPastEndReceipt.truncated)
    }

    // MARK: - Error Code & Strict Input Validation Parity

    @Test("CLI and MCP return matching error codes and exitCode=2 for invalid pagination, unknown platform, and unsupported ops")
    func cliAndMCPErrorCodeParity() throws {
        let server = PortableMCPServer()

        struct ErrorCase {
            let label: String
            let cliArgs: [String]
            let mcpTool: String
            let mcpArgs: [String: PortableJSONValue]
            let expectedCode: String
        }

        let cases: [ErrorCase] = [
            ErrorCase(
                label: "limit=0",
                cliArgs: ["hig", "list", "--platform", "macos", "--limit", "0", "--json"],
                mcpTool: "faber_hig",
                mcpArgs: ["op": .string("list"), "platform": .string("macos"), "limit": .int(0)],
                expectedCode: "USAGE_ERROR"
            ),
            ErrorCase(
                label: "limit=501",
                cliArgs: ["hig", "list", "--platform", "macos", "--limit", "501", "--json"],
                mcpTool: "faber_hig",
                mcpArgs: ["op": .string("list"), "platform": .string("macos"), "limit": .int(501)],
                expectedCode: "USAGE_ERROR"
            ),
            ErrorCase(
                label: "negative offset",
                cliArgs: ["hig", "list", "--platform", "macos", "--offset", "-1", "--json"],
                mcpTool: "faber_hig",
                mcpArgs: ["op": .string("list"), "platform": .string("macos"), "offset": .int(-1)],
                expectedCode: "USAGE_ERROR"
            ),
            ErrorCase(
                label: "unknown platform",
                cliArgs: ["hig", "list", "--platform", "solaris", "--json"],
                mcpTool: "faber_hig",
                mcpArgs: ["op": .string("list"), "platform": .string("solaris")],
                expectedCode: "USAGE_ERROR"
            ),
            ErrorCase(
                label: "unsupported hig op",
                cliArgs: ["hig", "rule", "MAC-001", "--json"],
                mcpTool: "faber_hig",
                mcpArgs: ["op": .string("rule")],
                expectedCode: "UNSUPPORTED_OPERATION"
            ),
            ErrorCase(
                label: "unsupported design op",
                cliArgs: ["design", "open", "--json"],
                mcpTool: "faber_design_read",
                mcpArgs: ["op": .string("open")],
                expectedCode: "UNSUPPORTED_OPERATION"
            ),
        ]

        for testCase in cases {
            let cliOut = PortableProbeCLI.run(arguments: testCase.cliArgs)
            #expect(cliOut.exitCode == 2, "CLI exitCode mismatch for \(testCase.label)")
            let cliErr = try decodeJSON(PortableCLIErrorReceipt.self, from: cliOut.stdout)

            let mcpResp = server.callTool(name: testCase.mcpTool, arguments: testCase.mcpArgs)
            #expect(mcpResp.objectValue?["isError"]?.boolValue == true, "MCP must flag isError=true for \(testCase.label)")
            let mcpText = try #require(mcpResp.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
            let mcpErr = try decodeJSON(PortableCLIErrorReceipt.self, from: mcpText)

            #expect(!cliErr.ok && !mcpErr.ok)
            #expect(cliErr.error.code == testCase.expectedCode, "CLI error.code mismatch for \(testCase.label)")
            #expect(mcpErr.error.code == testCase.expectedCode, "MCP error.code mismatch for \(testCase.label)")
            #expect(cliErr.exitCode == 2 && mcpErr.exitCode == 2)
        }
    }

    @Test("MCP strictly rejects float, scientific notation, bool, numeric-string, and null pagination params without clamping or truncation")
    func mcpStrictTypeRejectionWithoutClampingOrTruncation() throws {
        let server = PortableMCPServer()

        let invalidPayloads: [(label: String, json: String)] = [
            ("limit=0", #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":0}}}"#),
            ("limit=501", #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":501}}}"#),
            ("limit=-1", #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":-1}}}"#),
            ("limit=5.5 (float)", #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":5.5}}}"#),
            ("limit=5.0 (whole float)", #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":5.0}}}"#),
            ("limit=1e1 (exponent)", #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":1e1}}}"#),
            ("limit=true (bool)", #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":true}}}"#),
            ("limit=false (bool)", #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":false}}}"#),
            ("limit=\"5\" (numeric string)", #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":"5"}}}"#),
            ("limit=null", #"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":null}}}"#),
            ("offset=-1", #"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":-1}}}"#),
            ("offset=0.0 (float)", #"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":0.0}}}"#),
            ("offset=2.5 (float)", #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":2.5}}}"#),
            ("offset=true (bool)", #"{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":true}}}"#),
            ("offset=false (bool)", #"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":false}}}"#),
            ("offset=\"0\" (numeric string)", #"{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":"0"}}}"#),
            ("offset=null", #"{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","offset":null}}}"#),
        ]

        for item in invalidPayloads {
            let respData = try #require(server.handleMessageData(Data(item.json.utf8)), "Expected response for \(item.label)")
            let rpc = try PortableJSONValue.parse(respData)
            let extracted = try extractMCPToolTextAndError(rpc)
            #expect(extracted.isError, "Expected isError=true for \(item.label), got text: \(extracted.text)")
            let errReceipt = try decodeJSON(PortableCLIErrorReceipt.self, from: extracted.text)
            #expect(!errReceipt.ok)
            #expect(errReceipt.error.code == "USAGE_ERROR", "Expected USAGE_ERROR for \(item.label), got \(errReceipt.error.code)")
            #expect(errReceipt.exitCode == 2)
        }
    }

    @Test("CLI design describe matches MCP faber_design_read/describe across controller environments")
    func cliAndMCPDesignDescribeParity() throws {
        let envs = [
            HostEnvironment(
                controllerOS: "linux",
                controllerArch: "x86_64",
                executorOS: "linux",
                isolation: "in-process",
                supportsDaemon: false,
                supportsLocalVM: false,
                supportsBrowserExecution: false
            ),
            HostEnvironment(
                controllerOS: "windows",
                controllerArch: "x86_64",
                executorOS: "windows",
                isolation: "in-process",
                supportsDaemon: false,
                supportsLocalVM: false,
                supportsBrowserExecution: false
            ),
        ]

        for env in envs {
            let server = PortableMCPServer(environment: env)
            let cliOut = PortableProbeCLI.run(
                arguments: ["design", "describe", "--target", "web-safari", "--product", "safari", "--operation", "design/verify", "--json"],
                environment: env
            )
            #expect(cliOut.exitCode == 0)
            let cliReceipt = try decodeJSON(DesignDescribeReceipt.self, from: cliOut.stdout)

            let mcpResp = server.callTool(
                name: "faber_design_read",
                arguments: [
                    "op": .string("describe"),
                    "target": .string("web-safari"),
                    "product": .string("safari"),
                    "operation": .string("design/verify"),
                ]
            )
            #expect(mcpResp.objectValue?["isError"]?.boolValue == false)
            let mcpText = try #require(mcpResp.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
            let mcpReceipt = try decodeJSON(DesignDescribeReceipt.self, from: mcpText)

            #expect(mcpReceipt == cliReceipt)
            #expect(cliReceipt.observed.isEmpty)
            #expect(cliReceipt.supportedOperations == ["hig/list", "design/describe"])
        }
    }

    // MARK: - Audit High 6 & Med 1 Regressions

    @Test("MCP 2025-06-18 exposes outputSchema in tools/list and structuredContent in tools/call for success and errors")
    func mcp20250618StructuredOutputContract() throws {
        let server = PortableMCPServer()
        let defs = PortableMCPServer.toolDefinitions()
        #expect(defs.count == 2)
        for def in defs {
            let obj = try #require(def.objectValue)
            let schema = try #require(obj["outputSchema"]?.objectValue)
            #expect(schema["type"]?.stringValue == "object")
            let required = try #require(schema["required"]?.arrayValue)
            #expect(!required.isEmpty)
        }

        // Success: faber_hig returns both content[0].text and structuredContent matching identically
        let higResp = server.callTool(
            name: "faber_hig",
            arguments: ["op": .string("list"), "platform": .string("macos"), "limit": .int(3), "offset": .int(0)]
        )
        let higObj = try #require(higResp.objectValue)
        #expect(higObj["isError"]?.boolValue == false)
        let higStructured = try #require(higObj["structuredContent"]?.objectValue)
        #expect(higStructured["ok"]?.boolValue == true)
        #expect(higStructured["count"]?.intValue == 3)
        #expect(higStructured["rules"]?.arrayValue?.count == 3)

        // Success: faber_design_read returns structuredContent matching DesignDescribeReceipt
        let designResp = server.callTool(
            name: "faber_design_read",
            arguments: ["op": .string("describe")]
        )
        let designObj = try #require(designResp.objectValue)
        #expect(designObj["isError"]?.boolValue == false)
        let designStructured = try #require(designObj["structuredContent"]?.objectValue)
        #expect(designStructured["ok"]?.boolValue == true)
        #expect(designStructured["guidelinesSHA256"]?.stringValue == FaberSpecRegistry.shared.pin.guidelinesSHA256)

        // Error: structuredContent carries PortableCLIErrorReceipt
        let errResp = server.callTool(
            name: "faber_hig",
            arguments: ["op": .string("list"), "limit": .int(0)]
        )
        let errObj = try #require(errResp.objectValue)
        #expect(errObj["isError"]?.boolValue == true)
        let errStructured = try #require(errObj["structuredContent"]?.objectValue)
        #expect(errStructured["ok"]?.boolValue == false)
        #expect(errStructured["exitCode"]?.intValue == 2)
    }

    /// Minimal JSON Schema validator for `outputSchema` (`type`, `const`, `required`, `properties`, `additionalProperties`, `oneOf`).
    private func matchesOutputSchema(_ value: PortableJSONValue, schema: PortableJSONValue) -> Bool {
        guard let schemaObj = schema.objectValue else { return false }

        if let expectedConst = schemaObj["const"], value != expectedConst {
            return false
        }

        if let expectedType = schemaObj["type"]?.stringValue {
            switch expectedType {
            case "object":
                guard value.objectValue != nil else { return false }
            case "array":
                guard value.arrayValue != nil else { return false }
            case "string":
                guard value.stringValue != nil else { return false }
            case "boolean":
                guard value.boolValue != nil else { return false }
            case "integer":
                guard value.intValue != nil else { return false }
            default:
                return false
            }
        }

        if let obj = value.objectValue {
            if let required = schemaObj["required"]?.arrayValue {
                for reqKey in required {
                    guard let key = reqKey.stringValue, obj[key] != nil else { return false }
                }
            }
            let props = schemaObj["properties"]?.objectValue ?? [:]
            for (k, propSchema) in props {
                if let propVal = obj[k], !matchesOutputSchema(propVal, schema: propSchema) {
                    return false
                }
            }
            if schemaObj["additionalProperties"]?.boolValue == false {
                let allowed = Set(props.keys)
                if !Set(obj.keys).isSubset(of: allowed) {
                    return false
                }
            }
        }

        if let oneOf = schemaObj["oneOf"]?.arrayValue {
            let matchCount = oneOf.filter { matchesOutputSchema(value, schema: $0) }.count
            guard matchCount == 1 else { return false }
        }

        return true
    }

    @Test("Negotiated legacy protocol 2025-03-26 omits outputSchema in tools/list and structuredContent in tools/call (success & error)")
    func mcpLegacyProtocol20250326OmitsStructuredFields() throws {
        let messages: [String] = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"legacy-client","version":"1.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":2,"offset":0}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","limit":0}}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"faber_design_read","arguments":{"op":"describe"}}}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"faber_design_read","arguments":{"op":"open"}}}"#,
        ]

        let responses = try runStdioSession(messages: messages, framedWithContentLength: false)
        #expect(responses.count == 6)

        // 1. Negotiated version is 2025-03-26
        let initResult = try #require(responses[0].objectValue?["result"]?.objectValue)
        #expect(initResult["protocolVersion"]?.stringValue == "2025-03-26")

        // 2. tools/list omits outputSchema on every tool
        let tools = try #require(responses[1].objectValue?["result"]?.objectValue?["tools"]?.arrayValue)
        #expect(tools.count == 2)
        for tool in tools {
            let obj = try #require(tool.objectValue)
            #expect(obj["outputSchema"] == nil, "Legacy 2025-03-26 tools/list must omit outputSchema")
        }

        // 3-6. tools/call omits structuredContent on both success and failure for both tools
        for idx in 2...5 {
            let result = try #require(responses[idx].objectValue?["result"]?.objectValue)
            #expect(result["structuredContent"] == nil, "Legacy 2025-03-26 tools/call[\(idx)] must omit structuredContent")
            let text = try #require(result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
            #expect(!text.isEmpty)
        }
        #expect(responses[2].objectValue?["result"]?.objectValue?["isError"]?.boolValue == false)
        #expect(responses[3].objectValue?["result"]?.objectValue?["isError"]?.boolValue == true)
        #expect(responses[4].objectValue?["result"]?.objectValue?["isError"]?.boolValue == false)
        #expect(responses[5].objectValue?["result"]?.objectValue?["isError"]?.boolValue == true)
    }

    @Test("Negotiated 2025-06-18 protocol conforms both success AND failure structuredContent to declared outputSchema")
    func mcp20250618SuccessAndFailureConformToOutputSchema() throws {
        let messages: [String] = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"modern-client","version":"1.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":2,"offset":0}}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","limit":0}}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"faber_design_read","arguments":{"op":"describe"}}}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"faber_design_read","arguments":{"op":"open"}}}"#,
        ]

        let responses = try runStdioSession(messages: messages, framedWithContentLength: false)
        #expect(responses.count == 6)

        let tools = try #require(responses[1].objectValue?["result"]?.objectValue?["tools"]?.arrayValue)
        var schemasByName: [String: PortableJSONValue] = [:]
        for tool in tools {
            let obj = try #require(tool.objectValue)
            let name = try #require(obj["name"]?.stringValue)
            let schema = try #require(obj["outputSchema"])
            schemasByName[name] = schema
        }

        let higSchema = try #require(schemasByName["faber_hig"])
        let designSchema = try #require(schemasByName["faber_design_read"])

        let higSuccess = try #require(responses[2].objectValue?["result"]?.objectValue?["structuredContent"])
        let higFailure = try #require(responses[3].objectValue?["result"]?.objectValue?["structuredContent"])
        let designSuccess = try #require(responses[4].objectValue?["result"]?.objectValue?["structuredContent"])
        let designFailure = try #require(responses[5].objectValue?["result"]?.objectValue?["structuredContent"])

        #expect(matchesOutputSchema(higSuccess, schema: higSchema), "faber_hig success must conform to outputSchema")
        #expect(matchesOutputSchema(higFailure, schema: higSchema), "faber_hig failure must conform to outputSchema")
        #expect(matchesOutputSchema(designSuccess, schema: designSchema), "faber_design_read success must conform to outputSchema")
        #expect(matchesOutputSchema(designFailure, schema: designSchema), "faber_design_read failure must conform to outputSchema")

        // Negative check: malformed payload (ok=true missing required fields, or ok=false missing error) must fail schema
        let malformedSuccess: PortableJSONValue = .object(["ok": .bool(true)])
        let malformedError: PortableJSONValue = .object(["ok": .bool(false)])
        #expect(!matchesOutputSchema(malformedSuccess, schema: higSchema))
        #expect(!matchesOutputSchema(malformedError, schema: higSchema))
        #expect(!matchesOutputSchema(malformedSuccess, schema: designSchema))
        #expect(!matchesOutputSchema(malformedError, schema: designSchema))
    }

    @Test("Embedded FaberSpecRegistry bundle matches authoritative guidelines SHA-256, rule counts, LF line endings, and rejects corrupt bundles")
    func canonicalBundleParityLFAndCorruptRejection() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 1. .gitattributes enforces LF on Bundled/**
        let gitattributes = try String(
            contentsOf: repoRoot.appendingPathComponent(".gitattributes"),
            encoding: .utf8
        )
        #expect(gitattributes.contains("Sources/FaberSpecRegistry/Bundled/** text eol=lf"))

        // 2. Embedded bundle vs authoritative guidelines/ directory: exact SHA-256, version, and rule count parity
        let embeddedStore = PortableGuidelinesStore(registry: .shared)
        let diskStore = try PortableGuidelinesStore.load(root: repoRoot)
        #expect(embeddedStore.registry.registryVersion == diskStore.registry.registryVersion)
        #expect(embeddedStore.registry.pin.guidelinesSHA256 == diskStore.registry.pin.guidelinesSHA256)

        let embeddedAll = try embeddedStore.loadRules()
        let diskAll = try diskStore.loadRules()
        #expect(embeddedAll.count == diskAll.count)
        #expect(embeddedAll.map(\.id) == diskAll.map(\.id))

        for platform in PlatformID.allCases {
            let embeddedBytes = try #require(embeddedStore.registry.rulePacks[platform])
            let diskBytes = try #require(diskStore.registry.rulePacks[platform])
            #expect(PureSwiftSHA256.hexDigest(of: embeddedBytes) == PureSwiftSHA256.hexDigest(of: diskBytes))
            // Verify zero CRLF bytes in bundled rule packs
            #expect(!embeddedBytes.contains(0x0D), "Found CR byte in bundled \(platform.guidelinesKey) rule pack")
        }

        // 3. Corrupt/tampered bundle fails explicitly instead of silently skipping
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-corrupt-bundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("guidelines"),
            to: tmpDir.appendingPathComponent("guidelines")
        )
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("stacks"),
            to: tmpDir.appendingPathComponent("stacks")
        )
        let tamperedURL = tmpDir.appendingPathComponent("guidelines/macos/rules.yaml")
        try Data("tampered: true\n".utf8).write(to: tamperedURL)
        #expect(throws: Error.self) {
            _ = try PortableGuidelinesStore.load(root: tmpDir)
        }
    }

    @Test("runStdioSession handles >128KB request/response traffic concurrently without pipe-buffer deadlock")
    func runStdioSessionLargeBatchDoesNotDeadlock() throws {
        // Exceeds both 512B throttled pipe buffers and default 64KB macOS pipe buffers.
        var messages: [String] = [
            #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"pipe-deadlock-test","version":"1.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
        ]
        for id in 1...400 {
            let padding = String(repeating: "x", count: 256)
            messages.append(
                #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"faber_hig","arguments":{"op":"list","platform":"macos","limit":5,"offset":0,"note":"\#(padding)"}}}"#
            )
        }

        let responses = try runStdioSession(messages: messages, framedWithContentLength: false)
        #expect(responses.count == 401)
    }
}
