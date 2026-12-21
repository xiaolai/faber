import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Daemon workbench.open / workbench.state RPC")
struct WorkbenchRPCTests {
    @Test("workbench.open validates manifest/workspace/lens and advances seq atomically")
    func openAndStateLifecycle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-rpc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        let manifest = repo.appendingPathComponent("faber.yaml")
        try Data("""
        version: 1
        project:
          id: demo-proj
          name: Demo Project
        targets:
          web:
            platform: web
            app: http://127.0.0.1:8080
        """.utf8).write(to: manifest)

        let paths = DaemonPaths(rootURL: root.appendingPathComponent("daemon", isDirectory: true))
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))

        // Initial state is absent.
        let initial = try router.handle("workbench.state", .object([:]))
        guard case .object(let initObj) = initial else { Issue.record("Expected object"); return }
        #expect(initObj["present"] == .bool(false))

        // Invalid workspace / lens / missing manifest fail closed.
        #expect(throws: (any Error).self) {
            try router.handle("workbench.open", .object([
                "manifestPath": .string(manifest.path),
                "workspace": .string("bogus"),
            ]))
        }
        #expect(throws: (any Error).self) {
            try router.handle("workbench.open", .object([
                "manifestPath": .string(manifest.path),
                "lens": .string("bogus"),
            ]))
        }
        #expect(throws: (any Error).self) {
            try router.handle("workbench.open", .object([
                "manifestPath": .string(root.appendingPathComponent("missing.yaml").path),
            ]))
        }

        // Valid open writes state file honestly (`deliveredTo: "state-file"`).
        let opened = try router.handle("workbench.open", .object([
            "manifestPath": .string(manifest.path),
            "workspace": .string("workbench"),
            "lens": .string("icon"),
            "source": .string("mcp"),
        ]))
        guard case .object(let openObj) = opened else { Issue.record("Expected object"); return }
        #expect(openObj["ok"] == .bool(true))
        #expect(openObj["seq"] == .integer(1))
        #expect(openObj["projectId"] == .string("demo-proj"))
        #expect(openObj["deliveredTo"] == .string("state-file"))

        // Read back via workbench.state.
        let after = try router.handle("workbench.state", .object([:]))
        guard case .object(let afterObj) = after,
              case .object(let stateObj) = afterObj["state"] else {
            Issue.record("Expected present state object")
            return
        }
        #expect(afterObj["present"] == .bool(true))
        #expect(stateObj["seq"] == .integer(1))
        #expect(stateObj["lens"] == .string("icon"))

        // Second open increments seq to 2.
        let second = try router.handle("workbench.open", .object([
            "manifestPath": .string(repo.path),
            "source": .string("cli"),
        ]))
        guard case .object(let secondObj) = second else { Issue.record("Expected object"); return }
        #expect(secondObj["seq"] == .integer(2))
    }
}
