import Darwin
import Foundation
import Synchronization
import Testing
@testable import FaberCLI

@Suite("Wave 4A — CLI & MCP P0 Hardening", .serialized)
struct Wave4AMCPHardeningTests {
    // MARK: - Content-Length Framing Overflow & Bounds

    @Test("extractNextFrame rejects overflow, negative, signed, oversized, and conflicting Content-Length headers")
    func contentLengthBoundsAndOverflow() throws {
        let invalidPayloads = [
            "Content-Length: 9223372036854775807\r\n\r\n{}",
            "Content-Length: -5\r\n\r\n{}",
            "Content-Length: +2\r\n\r\n{}",
            "Content-Length: \(MCPTransport.maxContentLength + 1)\r\n\r\n{}",
            "Content-Length: 2\r\nContent-Length: 99\r\n\r\n{}",
            "Content-Length: 2\r\nContent-Length: 9223372036854775807\r\n\r\n{}",
            "Content-Length: 9223372036854775807\r\nContent-Length: 2\r\n\r\n{}",
            "Content-Length: abc\r\n\r\n{}",
            "Content-Length: \r\n\r\n{}",
        ]
        for raw in invalidPayloads {
            var buf = Data(raw.utf8)
            let frame = MCPServer.extractNextFrame(from: &buf)
            #expect(frame == nil, "Expected nil for invalid frame: \(raw)")
            #expect(String(data: buf, encoding: .utf8) == "{}", "Expected bad header discarded for: \(raw)")
        }

        // Valid frame extracted cleanly even when Data slice has a non-zero startIndex.
        let body = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        let validRaw = "  \nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        var slice = Data(validRaw.utf8)
        slice.removeFirst()
        #expect(slice.startIndex > 0)
        let extracted = try #require(MCPServer.extractNextFrame(from: &slice))
        #expect(extracted.usedContentLength == true)
        #expect(String(data: extracted.payload, encoding: .utf8) == body)
        #expect(slice.isEmpty)

        // Rejected oversized Content-Length body must NOT be dispatched at EOF by runStdio.
        let inPipe = Pipe()
        let outPipe = Pipe()
        let dispatched = Mutex(0)
        let rejected = "Content-Length: \(MCPTransport.maxContentLength + 1)\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}"
        inPipe.fileHandleForWriting.write(Data(rejected.utf8))
        try inPipe.fileHandleForWriting.close()
        MCPTransport.runStdio(input: inPipe.fileHandleForReading, output: outPipe.fileHandleForWriting) { _ in
            dispatched.withLock { $0 += 1 }
            return Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8)
        }
        try outPipe.fileHandleForWriting.close()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        #expect(dispatched.withLock { $0 } == 0)
        #expect(outData.isEmpty)

        // Framing abort must terminate runStdio immediately even when a persistent client keeps stdin open.
        let persistentIn = Pipe()
        let persistentOut = Pipe()
        let stdioExited = DispatchSemaphore(value: 0)
        let persistentDispatched = Mutex(0)
        DispatchQueue.global(qos: .userInitiated).async {
            MCPTransport.runStdio(input: persistentIn.fileHandleForReading, output: persistentOut.fileHandleForWriting) { _ in
                persistentDispatched.withLock { $0 += 1 }
                return nil
            }
            stdioExited.signal()
        }
        persistentIn.fileHandleForWriting.write(Data("Content-Length: -1\r\n\r\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n".utf8))
        #expect(stdioExited.wait(timeout: .now() + .seconds(2)) == .success)
        #expect(persistentDispatched.withLock { $0 } == 0)
        try? persistentIn.fileHandleForWriting.close()
        try? persistentOut.fileHandleForWriting.close()
    }

    // MARK: - MCPTargetLanes global:mutating Barrier

    @Test("global:mutating barrier waits for in-flight lanes, blocks new per-target arrivals, and serializes barriers")
    func globalMutatingBarrierOrdering() {
        let queue = DispatchQueue(label: "test.mcp.barrier", attributes: .concurrent)
        let events = Mutex<[String]>([])
        let inFlightStarted = DispatchSemaphore(value: 0)
        let releaseInFlight = DispatchSemaphore(value: 0)
        let barrier1Started = DispatchSemaphore(value: 0)
        let releaseBarrier1 = DispatchSemaphore(value: 0)
        let fastNilDone = DispatchSemaphore(value: 0)
        let allDone = DispatchGroup()

        // 1. In-flight per-target lane A starts before barrier1.
        allDone.enter()
        MCPTargetLanes.enqueue(lane: "target:a", on: queue) {
            events.withLock { $0.append("a:start") }
            inFlightStarted.signal()
            _ = releaseInFlight.wait(timeout: .now() + .seconds(5))
            events.withLock { $0.append("a:end") }
            allDone.leave()
        }
        #expect(inFlightStarted.wait(timeout: .now() + .seconds(5)) == .success)

        // 2. Barrier1 arrives while A is running; it must NOT start until A ends.
        allDone.enter()
        MCPTargetLanes.enqueue(lane: "global:mutating", on: queue) {
            events.withLock { $0.append("g1:start") }
            barrier1Started.signal()
            _ = releaseBarrier1.wait(timeout: .now() + .seconds(5))
            events.withLock { $0.append("g1:end") }
            allDone.leave()
        }

        // 3. Newly arriving per-target lane B arrives while barrier1 is queued -> must wait for g1.
        let bStarted = Mutex(false)
        allDone.enter()
        MCPTargetLanes.enqueue(lane: "target:b", on: queue) {
            bStarted.withLock { $0 = true }
            events.withLock { $0.append("b:start") }
            events.withLock { $0.append("b:end") }
            allDone.leave()
        }

        // Verify g1 has not started while A is active.
        #expect(barrier1Started.wait(timeout: .now() + .milliseconds(100)) == .timedOut)
        releaseInFlight.signal()

        // Once A finishes, g1 starts and holds.
        #expect(barrier1Started.wait(timeout: .now() + .seconds(5)) == .success)

        // 4. Newly arriving per-target lane C arrives while g1 is ACTIVE -> must wait until g1 ends.
        let cStarted = Mutex(false)
        allDone.enter()
        MCPTargetLanes.enqueue(lane: "target:c", on: queue) {
            cStarted.withLock { $0 = true }
            events.withLock { $0.append("c:start") }
            events.withLock { $0.append("c:end") }
            allDone.leave()
        }

        // 5. Second barrier g2 arrives while g1 is active -> must serialize strictly after g1 (and b/c).
        let g2Started = Mutex(false)
        allDone.enter()
        MCPTargetLanes.enqueue(lane: "global:mutating", on: queue) {
            g2Started.withLock { $0 = true }
            events.withLock { $0.append("g2:start") }
            events.withLock { $0.append("g2:end") }
            allDone.leave()
        }

        // 6. Stateless nil-lane control call must NOT block behind active barrier.
        allDone.enter()
        MCPTargetLanes.enqueue(lane: nil, on: queue) {
            fastNilDone.signal()
            allDone.leave()
        }
        #expect(fastNilDone.wait(timeout: .now() + .seconds(2)) == .success)

        // Confirm b, c, and g2 are still blocked while g1 holds.
        Thread.sleep(forTimeInterval: 0.1)
        #expect(bStarted.withLock { !$0 })
        #expect(cStarted.withLock { !$0 })
        #expect(g2Started.withLock { !$0 })

        releaseBarrier1.signal()
        #expect(allDone.wait(timeout: .now() + .seconds(5)) == .success)

        let log = events.withLock { $0 }
        let idxAEnd = try! #require(log.firstIndex(of: "a:end"))
        let idxG1Start = try! #require(log.firstIndex(of: "g1:start"))
        let idxG1End = try! #require(log.firstIndex(of: "g1:end"))
        let idxBStart = try! #require(log.firstIndex(of: "b:start"))
        let idxBEnd = try! #require(log.firstIndex(of: "b:end"))
        let idxCStart = try! #require(log.firstIndex(of: "c:start"))
        let idxCEnd = try! #require(log.firstIndex(of: "c:end"))
        let idxG2Start = try! #require(log.firstIndex(of: "g2:start"))
        #expect(idxAEnd < idxG1Start)
        #expect(idxG1End < idxBStart)
        #expect(idxG1End < idxCStart)
        #expect(idxBEnd < idxG2Start)
        #expect(idxCEnd < idxG2Start)
    }

    // MARK: - Strict tools/call Validation

    @Test("tools/call rejects non-object arguments and params with JSON-RPC -32602 and enforces additionalProperties: false")
    func strictToolsCallValidation() throws {
        let badArgFrames = [
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"faber_status","arguments":"oops"}}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"faber_status","arguments":42}}"#,
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"faber_status","arguments":true}}"#,
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"faber_status","arguments":[]}}"#,
            #"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"faber_status","arguments":null}}"#,
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":[]}"#,
        ]
        for frame in badArgFrames {
            let responseData = try #require(MCPServer.handleMessageData(Data(frame.utf8)))
            let obj = try #require(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
            let error = try #require(obj["error"] as? [String: Any], "Expected JSON-RPC error for: \(frame)")
            #expect(error["code"] as? Int == -32602)
        }

        // Omitted arguments remains valid.
        let omittedData = try #require(MCPServer.handleMessageData(Data(
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"faber_status"}}"#.utf8
        )))
        let omittedObj = try #require(JSONSerialization.jsonObject(with: omittedData) as? [String: Any])
        #expect(omittedObj["result"] != nil)
        #expect(omittedObj["error"] == nil)

        // Unknown top-level properties rejected for legacy and review tools.
        let extraLegacy = MCPServer.callTool(name: "faber_status", arguments: ["bogus": true])
        #expect(extraLegacy["isError"] as? Bool == true)
        let extraReview = MCPServer.callTool(name: "faber_review_read", arguments: ["op": "describe", "bogus": 1])
        #expect(extraReview["isError"] as? Bool == true)
        let reviewText = try #require((extraReview["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(reviewText.contains("invalidRequest"))
    }

    private static func expectUsageError(_ result: [String: Any], containing expectedSubstring: String, context: String) throws {
        #expect(result["isError"] as? Bool == true, "Expected isError for \(context)")
        let text = try #require((result["content"] as? [[String: Any]])?.first?["text"] as? String, "Missing text for \(context)")
        let obj = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], "Non-JSON error for \(context)")
        let err = try #require(obj["error"] as? [String: Any], "Missing error envelope for \(context): \(text)")
        #expect(err["code"] as? String == "USAGE_ERROR", "Expected USAGE_ERROR for \(context): \(text)")
        let message = try #require(err["message"] as? String)
        #expect(message.contains(expectedSubstring), "Expected '\(expectedSubstring)' in '\(message)' for \(context)")
    }

    // MARK: - Strict Numeric / Bool Extractors

    @Test("Numeric helpers never coerce Bool to 1, reject numeric 0/1 as Bool, and tools return specific USAGE_ERROR")
    func strictNumericAndBoolRejection() throws {
        #expect(MCPTransport.intArg(true) == nil)
        #expect(MCPTransport.intArg(false) == nil)
        #expect(MCPTransport.intArg(1.9) == nil)
        #expect(MCPTransport.intArg(1.0) == nil)
        #expect(MCPTransport.intArg("10") == nil)
        #expect(MCPTransport.intArg(NSNumber(value: UInt64.max)) == nil)
        #expect(MCPTransport.intArg(42) == 42)

        #expect(MCPTransport.numberArg(true) == nil)
        #expect(MCPTransport.numberArg(false) == nil)
        #expect(MCPTransport.numberArg("1.5") == nil)
        #expect(MCPTransport.numberArg(Double.infinity) == nil)
        #expect(MCPTransport.numberArg(Double.nan) == nil)
        #expect(MCPTransport.numberArg(1.5) == 1.5)

        #expect(MCPTransport.uintArg(true) == nil)
        #expect(MCPTransport.uintArg(2.5) == nil)
        #expect(MCPTransport.uint64Arg(true) == nil)
        #expect(MCPTransport.uint64Arg(2.5) == nil)
        #expect(MCPTransport.uint64Arg(-1) == nil)
        #expect(MCPTransport.uint64Arg(NSNumber(value: UInt64.max)) == UInt64.max)

        // Numeric 0/1 MUST NOT bridge to Bool via Foundation `as? Bool`.
        #expect((try? MCPTransport.strictBoolArg(true, name: "flag")) == true)
        #expect((try? MCPTransport.strictBoolArg(false, name: "flag")) == false)
        for badBool in [NSNumber(value: 1), NSNumber(value: 0), "true", NSNull()] as [Any] {
            #expect(throws: Error.self) {
                _ = try MCPTransport.strictBoolArg(badBool, name: "flag")
            }
        }

        // Verify raw JSON numeric booleans (`fix: 1`, `force: 1`, `background: 1`) are rejected.
        let jsonBoolFrames: [(String, String)] = [
            (#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"faber_doctor","arguments":{"fix":1}}}"#, "Argument 'fix'"),
            (#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"faber_icon","arguments":{"op":"init","dir":"/tmp/x","force":1}}}"#, "Argument 'force'"),
            (#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"faber_target","arguments":{"op":"set","id":"web","background":1}}}"#, "Argument 'background'"),
        ]
        for (frame, needle) in jsonBoolFrames {
            let resp = try #require(MCPServer.handleMessageData(Data(frame.utf8)))
            let obj = try #require(JSONSerialization.jsonObject(with: resp) as? [String: Any])
            let result = try #require(obj["result"] as? [String: Any])
            try Self.expectUsageError(result, containing: needle, context: frame)
        }

        let badCalls: [(String, [String: Any], String)] = [
            ("faber_hig", ["op": "list", "limit": true], "Argument 'limit'"),
            ("faber_hig", ["op": "list", "limit": 1.5], "Argument 'limit'"),
            ("faber_inspect", ["target": "web", "cacheTtlMs": true], "Argument 'cacheTtlMs'"),
            ("faber_inspect", ["target": "web", "limit": 2.5], "Argument 'limit'"),
            ("faber_inspect", ["target": "web", "scale": true], "Argument 'scale'"),
            ("faber_doctor", ["includeErrorLimit": true], "Argument 'includeErrorLimit'"),
            ("faber_doctor", ["includeErrorLimit": 3.7], "Argument 'includeErrorLimit'"),
            ("faber_diff", ["before": "/tmp/a.png", "after": "/tmp/b.png", "threshold": true], "Argument 'threshold'"),
            ("faber_icon", ["op": "import-foreground", "input": "/tmp/a.png", "out": "/tmp/b.png", "size": 512.5], "Argument 'size'"),
            ("faber_icon", ["op": "sample-background", "input": "/tmp/a.png", "out": "/tmp/b.png", "grain": false], "Argument 'grain'"),
            ("faber_onboard", ["op": "machines.provision", "platform": "linux", "cpuCores": true], "Argument 'cpuCores'"),
            ("faber_target", ["op": "up", "id": "web", "width": 1440.5], "Argument 'width'"),
            ("faber_target", ["op": "up", "id": "web", "height": true], "Argument 'height'"),
            ("faber_spec", ["op": "refresh", "limit": 1.2], "Argument 'limit'"),
            ("faber_target", ["op": "onboard.project", "dryRun": false, "onboardRequest": ["dir": ["project"], "write": true]], "Argument 'onboardRequest.dir'"),
            ("faber_onboard", ["op": "project", "dir": ["project"], "write": true], "Argument 'dir'"),
        ]
        for (tool, args, expected) in badCalls {
            let res = MCPServer.callTool(name: tool, arguments: args)
            try Self.expectUsageError(res, containing: expected, context: "\(tool) \(args)")
        }
    }

    // MARK: - Malformed ignore / targets / appearances

    @Test("Malformed ignore, targets, and appearances throw argument-specific USAGE_ERROR instead of falling back")
    func malformedArrayArgumentsRejected() throws {
        #expect((try? MCPTransport.parseIgnoreRegions(nil)) == [])
        #expect((try? MCPTransport.parseIgnoreRegions([])) == [])
        for bad in ["0,0,10,10", [1, 2, 3, 4], ["0,0,10,10", 42] as [Any], NSNull(), true] as [Any] {
            #expect(throws: Error.self) {
                _ = try MCPTransport.parseIgnoreRegions(bad)
            }
        }

        let malformedCalls: [(String, [String: Any], String)] = [
            ("faber_diff", ["before": "/tmp/a.png", "after": "/tmp/b.png", "ignore": "0,0,10,10"], "Argument 'ignore'"),
            ("faber_diff", ["before": "/tmp/a.png", "after": "/tmp/b.png", "ignore": [1, 2, 3, 4]], "Argument 'ignore'"),
            ("faber_baseline", ["op": "check", "image": "/tmp/a.png", "platform": "web", "name": "home", "ignore": ["0,0,10,10", 99]], "Argument 'ignore'"),
            ("faber_icon", ["op": "build", "input": "/tmp/proj.json", "out": "/tmp/out", "targets": "apple"], "Argument 'targets'"),
            ("faber_icon", ["op": "build", "input": "/tmp/proj.json", "out": "/tmp/out", "targets": [123]], "Argument 'targets'"),
            ("faber_icon", ["op": "build", "input": "/tmp/proj.json", "out": "/tmp/out", "targets": ["apple", 123]], "Argument 'targets'"),
            ("faber_icon", ["op": "build", "input": "/tmp/proj.json", "out": "/tmp/out", "targets": NSNull()], "Argument 'targets'"),
            ("faber_icon", ["op": "build", "input": "/tmp/proj.json", "out": "/tmp/out", "appearances": "light"], "Argument 'appearances'"),
            ("faber_icon", ["op": "build", "input": "/tmp/proj.json", "out": "/tmp/out", "appearances": [true]], "Argument 'appearances'"),
            ("faber_icon", ["op": "build", "input": "/tmp/proj.json", "out": "/tmp/out", "appearances": NSNull()], "Argument 'appearances'"),
        ]
        for (tool, args, expected) in malformedCalls {
            let res = MCPServer.callTool(name: tool, arguments: args)
            try Self.expectUsageError(res, containing: expected, context: "\(tool) \(args)")
        }
    }

    // MARK: - Doctor Read Cache Invalidation

    @Test("Mutating onboard, target, and app operations invalidate doctor read cache")
    func doctorCacheInvalidation() throws {
        for op in ["apply", "pair", "ai", "project", "machines.use", "machines.add", "machines.remove", "machines.provision"] {
            #expect(MCPServer.invalidatesDoctorCache(name: "faber_onboard", arguments: ["op": op]) == true, "onboard.\(op)")
        }
        for op in ["status", "scan", "plan", "verify", "machines.list", "machines.path", "machines.discover_devices", "machines.test"] {
            #expect(MCPServer.invalidatesDoctorCache(name: "faber_onboard", arguments: ["op": op]) == false, "onboard.\(op)")
        }
        for op in ["up", "down", "provision", "import", "onboard.apply", "onboard.pair", "onboard.ai", "onboard.project"] {
            #expect(MCPServer.invalidatesDoctorCache(name: "faber_target", arguments: ["op": op]) == true, "target.\(op)")
        }
        for op in ["list", "snapshot"] {
            #expect(MCPServer.invalidatesDoctorCache(name: "faber_target", arguments: ["op": op]) == false, "target.\(op)")
        }
        #expect(MCPServer.invalidatesDoctorCache(name: "faber_app", arguments: ["op": "launch"]) == true)
        #expect(MCPServer.invalidatesDoctorCache(name: "faber_app", arguments: ["op": "kill"]) == true)
        #expect(MCPServer.invalidatesDoctorCache(name: "faber_app", arguments: ["op": "open"]) == false)
        #expect(MCPServer.invalidatesDoctorCache(name: "faber_doctor", arguments: ["fix": true]) == true)
        #expect(MCPServer.invalidatesDoctorCache(name: "faber_doctor", arguments: ["fix": false]) == false)
        #expect(MCPServer.invalidatesDoctorCache(name: "faber_doctor", arguments: ["fix": NSNumber(value: 1)]) == false)

        // Doctor cache keys must distinguish includeErrorLimit and anonymize.
        let keyA = try MCPServer.doctorCacheKey(arguments: ["op": "doctor", "includeErrorLimit": 5, "anonymize": false])
        let keyB = try MCPServer.doctorCacheKey(arguments: ["op": "doctor", "includeErrorLimit": 50, "anonymize": false])
        let keyC = try MCPServer.doctorCacheKey(arguments: ["op": "doctor", "includeErrorLimit": 5, "anonymize": true])
        #expect(keyA != keyB)
        #expect(keyA != keyC)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-w4a-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try TestFaberEnvironment.withIsolated(root: root) { _ in
            let doctorKey = try MCPServer.doctorCacheKey(arguments: ["op": "doctor"])
            let cachedPayload: [String: Any] = ["content": [["type": "text", "text": "{}"]], "isError": false]

            // Cached default doctor entry must NOT bypass validation on bad arguments.
            MCPReadCache.shared.set(key: doctorKey, scope: "doctor", result: cachedPayload, ttlMs: 30_000)
            try Self.expectUsageError(
                MCPServer.callTool(name: "faber_doctor", arguments: ["includeErrorLimit": true]),
                containing: "Argument 'includeErrorLimit'",
                context: "cached doctor includeErrorLimit:true"
            )
            try Self.expectUsageError(
                MCPServer.callTool(name: "faber_doctor", arguments: ["anonymize": "yes"]),
                containing: "Argument 'anonymize'",
                context: "cached doctor anonymize:yes"
            )

            // Concurrent stale read captured before mutation epoch bump must NOT repopulate cache.
            let epochBefore = MCPServer.currentDoctorCacheEpoch()
            MCPServer.bumpDoctorCacheEpoch()
            MCPServer.storeDoctorCacheIfCurrent(expectedEpoch: epochBefore, key: doctorKey, result: cachedPayload, ttlMs: 30_000)
            #expect(MCPReadCache.shared.get(key: doctorKey) == nil)

            MCPReadCache.shared.set(key: doctorKey, scope: "doctor", result: cachedPayload, ttlMs: 30_000)
            #expect(MCPReadCache.shared.get(key: doctorKey) != nil)
            _ = MCPServer.callTool(name: "faber_onboard", arguments: ["op": "apply", "dryRun": true])
            #expect(MCPReadCache.shared.get(key: doctorKey) == nil)

            MCPReadCache.shared.set(key: doctorKey, scope: "doctor", result: cachedPayload, ttlMs: 30_000)
            _ = MCPServer.callTool(name: "faber_target", arguments: ["op": "provision", "platform": "web", "dryRun": true])
            #expect(MCPReadCache.shared.get(key: doctorKey) == nil)

            MCPReadCache.shared.set(key: doctorKey, scope: "doctor", result: cachedPayload, ttlMs: 30_000)
            _ = MCPServer.callTool(name: "faber_app", arguments: ["op": "kill"])
            #expect(MCPReadCache.shared.get(key: doctorKey) == nil)
        }
    }

    // MARK: - Review serve --port & Lifecycle

    @Test("review serve parses --port strictly (exit 2 on bare/invalid/out-of-range)")
    func reviewServeStrictPortParsing() throws {
        let invalidArgLists: [[String]] = [
            ["serve", "--port"],
            ["serve", "--port", "abc"],
            ["serve", "--port", "-1"],
            ["serve", "--port", "65536"],
            ["serve", "--port", "+80"],
            ["serve", "--port="],
            ["serve", "--port=99999"],
            ["serve", "--output"],
        ]
        for args in invalidArgLists {
            do {
                _ = try ReviewCommands.parse(args)
                Issue.record("Expected Failure for \(args)")
            } catch let failure as ReviewCommands.Failure {
                #expect(failure.receipt.exitCode == 2, "Expected exitCode 2 for \(args), got \(failure.receipt.exitCode)")
            }
        }

        if case .reviewServe(let outputId, let port) = try ReviewCommands.parse(["serve", "--port", "0"]) {
            #expect(outputId == nil)
            #expect(port == 0)
        } else {
            Issue.record("Expected .reviewServe for --port 0")
        }

        if case .reviewServe(let outputId, let port) = try ReviewCommands.parse(["serve", "--port=41234", "--output", "out-1", "--json"]) {
            #expect(outputId == "out-1")
            #expect(port == 41234)
        } else {
            Issue.record("Expected .reviewServe for --port=41234 --output out-1 --json")
        }
    }

    @Test("review serve stays alive while serving until shutdown signal fires, then stops cleanly")
    func reviewServeStaysAliveUntilShutdown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-serve-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        try TestFaberEnvironment.withIsolated(root: root) { _ in
            let ready = DispatchSemaphore(value: 0)
            let stop = DispatchSemaphore(value: 0)
            let readyLine = Mutex<String>("")
            let exitCode = Mutex<Int32>(-1)
            let done = DispatchGroup()

            done.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let output = ReviewCommands.runServe(
                    outputId: "out-test",
                    port: 0,
                    onReady: { line in
                        readyLine.withLock { $0 = line }
                        ready.signal()
                    },
                    waitForShutdown: {
                        _ = stop.wait(timeout: .now() + .seconds(5))
                    }
                )
                exitCode.withLock { $0 = output.exitCode }
                done.leave()
            }

            #expect(ready.wait(timeout: .now() + .seconds(5)) == .success)
            let descData = Data(readyLine.withLock { $0 }.utf8)
            let desc = try #require(JSONSerialization.jsonObject(with: descData) as? [String: Any])
            #expect(desc["outputId"] as? String == "out-test")
            let urlString = try #require(desc["url"] as? String)
            let port = try #require(URL(string: urlString)?.port)

            // Server MUST accept loopback TCP connections while runServe is blocked.
            #expect(Self.canConnectLoopback(port: UInt16(port)) == true)

            stop.signal()
            #expect(done.wait(timeout: .now() + .seconds(5)) == .success)
            #expect(exitCode.withLock { $0 } == 0)

            // ReviewServeServer closes listenFD in DispatchSource's async cancelHandler; wait for deregistration.
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while Self.canConnectLoopback(port: UInt16(port)), ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            #expect(Self.canConnectLoopback(port: UInt16(port)) == false)
        }
    }

    @Test("faber review serve CLI installs SIGTERM handler before readiness and shuts down cleanly")
    func reviewServeRealBinarySIGTERM() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-serve-bin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let env = try TestFaberEnvironment.isolated(root: root)
        let cli = try currentBuildCLI()

        let proc = Process()
        proc.executableURL = cli
        proc.arguments = ["review", "serve", "--output", "out-sig", "--json"]
        proc.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        defer {
            if proc.isRunning { proc.terminate() }
        }

        // Read bytes until the complete (pretty-printed or compact) JSON object arrives without waiting for EOF.
        var jsonBytes = Data()
        var parsedDesc: [String: Any]?
        while let byte = try? outPipe.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            jsonBytes.append(byte)
            if byte[0] == 0x7D, // '}'
               let obj = try? JSONSerialization.jsonObject(with: jsonBytes) as? [String: Any] {
                parsedDesc = obj
                break
            }
        }
        let desc = try #require(parsedDesc)
        #expect(desc["outputId"] as? String == "out-sig")
        let urlString = try #require(desc["url"] as? String)
        let port = try #require(URL(string: urlString)?.port)
        #expect(Self.canConnectLoopback(port: UInt16(port)) == true)

        // Immediately send SIGTERM and confirm clean exit 0 (handler was active before readiness).
        kill(proc.processIdentifier, SIGTERM)
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while Self.canConnectLoopback(port: UInt16(port)), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(Self.canConnectLoopback(port: UInt16(port)) == false)
    }

    private static func canConnectLoopback(port: UInt16) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return rc == 0
    }
}
