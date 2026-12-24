import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberCLI

@Suite("MCP 10x Speedup, Batch Runner, Delta & Concurrency Tests")
struct MCPSpeedupTests {
    @Test("MCPTargetLanes executes distinct targets concurrently and serializes identical target")
    func targetLanesConcurrencyAndSerialization() {
        let activeSame = Mutex(0)
        let maxSame = Mutex(0)
        let group = DispatchGroup()

        // Same target must serialize (max concurrent == 1).
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                MCPTargetLanes.withLane("target:web") {
                    let cur = activeSame.withLock { v -> Int in v += 1; return v }
                    maxSame.withLock { if cur > $0 { $0 = cur } }
                    Thread.sleep(forTimeInterval: 0.03)
                    activeSame.withLock { $0 -= 1 }
                }
                group.leave()
            }
        }
        group.wait()
        #expect(maxSame.withLock { $0 } == 1)

        // Distinct targets run concurrently: both MUST reach the rendezvous barrier before timeout.
        let barrier = DispatchSemaphore(value: 0)
        let entered = Mutex(0)
        let sawParallel = Mutex(false)
        let timedOut = Mutex(false)
        for lane in ["target:ios", "target:android"] {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                MCPTargetLanes.withLane(lane) {
                    let count = entered.withLock { v -> Int in v += 1; return v }
                    if count == 2 {
                        sawParallel.withLock { $0 = true }
                        barrier.signal()
                        barrier.signal()
                    } else {
                        if barrier.wait(timeout: .now() + .seconds(2)) == .timedOut {
                            timedOut.withLock { $0 = true }
                        }
                    }
                }
                group.leave()
            }
        }
        group.wait()
        #expect(timedOut.withLock { !$0 })
        #expect(sawParallel.withLock { $0 })
    }

    @Test("faber_doctor exposes cached, faber_inspect exposes mode/includeImage/sinceSnapshot/imageFormat/scale/roi, faber_act exposes steps")
    func schemaExtensionsPreserveParity() throws {
        let tools = MCPServer.toolDefinitions()
        #expect(tools.count == 19)
        let byName = Dictionary(uniqueKeysWithValues: tools.compactMap { def -> (String, [String: Any])? in
            guard let name = def["name"] as? String else { return nil }
            return (name, def)
        })

        let doctorProps = try #require(((byName["faber_doctor"]?["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]]))
        #expect(doctorProps["cached"]?["type"] as? String == "boolean")

        let inspectProps = try #require(((byName["faber_inspect"]?["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]]))
        for field in ["mode", "includeImage", "sinceSnapshot", "imageFormat", "scale", "roi", "cacheTtlMs"] {
            #expect(inspectProps[field] != nil, "faber_inspect missing \(field)")
        }

        let actSchema = try #require(byName["faber_act"]?["inputSchema"] as? [String: Any])
        #expect(actSchema["required"] as? [String] == ["target"])
        let actProps = try #require(actSchema["properties"] as? [String: [String: Any]])
        for field in ["steps", "mode", "returnOnlyFinal", "extract", "stopOnError"] {
            #expect(actProps[field] != nil, "faber_act missing \(field)")
        }
    }

    @Test("MCPBatchRunner executes macro steps, chains epoch/snapshot, hides intermediates, and projects extract")
    func batchRunnerMacroAndContextHygiene() throws {
        let calls = Mutex<[[String: Any]]>([])
        let result = MCPBatchRunner.run(
            target: "web",
            steps: [
                ["op": "inspect", "includeImage": false],
                ["op": "tap", "ref": "@e1", "thenInspect": true],
                ["op": "wait_for", "expectRoute": "/done", "timeoutMs": 500],
                ["op": "assert", "expression": "contains:Saved"],
            ],
            mode: "fast",
            returnOnlyFinal: true,
            extract: ["route", "refs"],
            stopOnError: true,
            includeStructuredContent: true
        ) { toolName, args in
            calls.withLock { $0.append(["tool": toolName, "args": args]) }
            if toolName == "faber_inspect" {
                let isPostTap = calls.withLock { $0.contains { ($0["tool"] as? String) == "faber_act" } }
                let payload: [String: Any] = [
                    "epoch": 3,
                    "snapshot": isPostTap ? "p2" : "p1",
                    "routeObserved": isPostTap ? "/done" : "/start",
                    "nodes": [
                        ["ref": "@e1", "role": "button", "name": isPostTap ? "Saved" : "Save", "text": isPostTap ? "Saved" : "Save", "visible": true],
                    ],
                ]
                let text = String(decoding: (try? JSONSerialization.data(withJSONObject: payload)) ?? Data(), as: UTF8.self)
                return ["content": [["type": "text", "text": text]], "isError": false]
            }
            let actPayload: [String: Any] = [
                "effect": "verified",
                "settle": "stable",
                "routeObserved": "/done",
                "observation": [
                    "epoch": 3,
                    "snapshot": "p2",
                    "routeObserved": "/done",
                    "nodes": [
                        ["ref": "@e1", "role": "button", "name": "Saved", "text": "Saved", "visible": true],
                    ],
                ],
            ]
            let text = String(decoding: (try? JSONSerialization.data(withJSONObject: actPayload)) ?? Data(), as: UTF8.self)
            return ["content": [["type": "text", "text": text]], "isError": false]
        }

        #expect(result["isError"] as? Bool == false)
        let structured = try #require(result["structuredContent"] as? [String: Any])
        #expect(structured["executedCount"] as? Int == 4)
        #expect(structured["returnOnlyFinal"] as? Bool == true)
        #expect(structured["final"] == nil) // `extract` requested -> compact projection only.
        let extracted = try #require(structured["extracted"] as? [String: Any])
        #expect(extracted["routeObserved"] as? String == "/done")
        let steps = try #require(structured["steps"] as? [[String: Any]])
        #expect(steps.allSatisfy { $0["observation"] == nil })

        // Verify chained snapshot/epoch passed into tap action.
        let tapCall = try #require(calls.withLock { $0.first { ($0["tool"] as? String) == "faber_act" } })
        let tapArgs = try #require(tapCall["args"] as? [String: Any])
        #expect(tapArgs["snapshot"] as? String == "p1")
        #expect(tapArgs["epoch"] as? UInt64 == 3)
        #expect(tapArgs["mode"] as? String == "fast")
    }

    @Test("SnapshotDelta computes added, removed, and modified refs cleanly")
    func snapshotDeltaComputation() throws {
        let r1 = try AgentRect(x: 10, y: 10, width: 100, height: 40)
        let r2 = try AgentRect(x: 10, y: 60, width: 100, height: 40)
        let baseNodes = [
            InspectNode(ref: "@e1", role: "button", name: "Save", bounds: r1, interactive: true, enabled: true),
            InspectNode(ref: "@e2", role: "staticText", name: "Old", bounds: r1, interactive: false, enabled: true),
        ]
        let curNodes = [
            InspectNode(ref: "@e1", role: "button", name: "Save", bounds: r2, interactive: true, enabled: true),
            InspectNode(ref: "@e3", role: "button", name: "Close", bounds: r1, interactive: true, enabled: true),
        ]
        let delta = SnapshotDelta.compute(
            baseSnapshot: "p1",
            baseRoute: "/a",
            baseNodes: baseNodes,
            snapshot: "p2",
            epoch: 1,
            routeObserved: "/b",
            currentNodes: curNodes
        )
        #expect(delta.routeChanged == true)
        #expect(delta.added.map(\.ref) == ["@e3"])
        #expect(delta.removed == ["@e2"])
        #expect(delta.modified.count == 1)
        #expect(delta.modified[0].changedFields == ["bounds"])
        #expect(delta.changedCount == 3)

        // Duplicate role|name keys without ref/nativeId must never collide or drop removals.
        let dupBase = [
            InspectNode(ref: nil, role: "cell", name: "", bounds: r1, interactive: false, enabled: true),
            InspectNode(ref: nil, role: "cell", name: "", bounds: r1, interactive: false, enabled: true),
            InspectNode(ref: nil, role: "cell", name: "", bounds: r1, interactive: false, enabled: true),
        ]
        let dupCur = [
            InspectNode(ref: nil, role: "cell", name: "", bounds: r1, interactive: false, enabled: true),
        ]
        let dupDelta = SnapshotDelta.compute(
            baseSnapshot: "p1",
            baseRoute: "/list",
            baseNodes: dupBase,
            snapshot: "p2",
            epoch: 1,
            routeObserved: "/list",
            currentNodes: dupCur
        )
        #expect(dupDelta.unchangedCount == 1)
        #expect(dupDelta.removed == ["cell|#1", "cell|#2"])
        #expect(dupDelta.added.isEmpty)
    }

    @Test("MCPBatchRunner clears pre-action state when action omits observation and rejects empty wait_for")
    func batchRunnerInvalidatesPreActionStateAndValidatesWaitFor() throws {
        let inspectCount = Mutex(0)
        let result = MCPBatchRunner.run(
            target: "web",
            steps: [
                ["op": "inspect", "includeImage": false],
                ["op": "tap", "ref": "@e1"],
                ["op": "assert", "expression": "contains:After"],
            ],
            mode: "fast",
            returnOnlyFinal: true,
            extract: ["route"],
            stopOnError: true,
            includeStructuredContent: true
        ) { toolName, _ in
            if toolName == "faber_inspect" {
                let n = inspectCount.withLock { v -> Int in v += 1; return v }
                let text = n == 1
                    ? #"{"epoch":1,"snapshot":"p1","routeObserved":"/before","nodes":[{"ref":"@e1","role":"button","name":"Before","text":"Before","visible":true}]}"#
                    : #"{"epoch":2,"snapshot":"p2","routeObserved":"/after","nodes":[{"ref":"@e1","role":"staticText","name":"After","text":"After","visible":true}]}"#
                return ["content": [["type": "text", "text": text]], "isError": false]
            }
            return ["content": [["type": "text", "text": #"{"effect":"sent","settle":"stable"}"#]], "isError": false]
        }
        #expect(result["isError"] as? Bool == false)
        #expect(inspectCount.withLock { $0 } == 2)
        let structured = try #require(result["structuredContent"] as? [String: Any])
        #expect((structured["extracted"] as? [String: Any])?["routeObserved"] as? String == "/after")

        let badWait = MCPBatchRunner.run(
            target: "web",
            steps: [["op": "wait_for", "timeoutMs": 100]],
            mode: "fast",
            returnOnlyFinal: true,
            extract: [],
            stopOnError: true,
            includeStructuredContent: false
        ) { _, _ in
            ["content": [["type": "text", "text": "{}"]], "isError": false]
        }
        #expect(badWait["isError"] as? Bool == true)
    }

    @Test("MCPSessionCache and MCPReadCache hit and invalidate immediately")
    func cachesHitAndInvalidate() throws {
        let cache = MCPSessionCache(defaultTTL: .seconds(10))
        cache.setEnabled(true)
        let summary = DaemonSessionSummary(
            session: "s-123",
            targetId: "web",
            platform: "web",
            epoch: 2
        )
        cache.store(summary)
        #expect(cache.get(targetOrSession: "web")?.session == "s-123")
        cache.invalidate(targetOrSession: "web")
        #expect(cache.get(targetOrSession: "web") == nil)

        let readCache = MCPReadCache()
        let key = MCPReadCache.inspectKey(target: "web", arguments: ["mode": "fast", "includeImage": false])
        readCache.set(key: key, scope: "inspect:web", result: ["isError": false, "content": []], ttlMs: 5_000)
        #expect(readCache.get(key: key) != nil)
        readCache.invalidate(scope: "inspect:web")
        #expect(readCache.get(key: key) == nil)
    }
}
