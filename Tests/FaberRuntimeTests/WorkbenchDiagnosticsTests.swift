import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Test("Missing or cleared wall state cannot hide recent Workbench errors")
func workbenchDiagnosticsWithoutWall() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let logs = root.appendingPathComponent("logs")
    let store = LiveWallStateStore(fileURL: root.appendingPathComponent("wall.json"))
    FaberErrorLog.append(.init(timestamp: FaberErrorLog.formatTimestamp(Date().addingTimeInterval(-7200)),
                               level: .error, source: .app, component: "old", message: "expired"), directory: logs)
    FaberErrorLog.append(.init(level: .error, source: .daemon, component: "rpc", sessionId: "web-abc",
                               rpcMethod: "target.set", message: "undeclared"), directory: logs)
    FaberErrorLog.append(.init(level: .warn, source: .app, component: "preview", platform: "ios",
                               message: "socket reset"), directory: logs)
    let report = try store.errorsReport(limit: 1)
    #expect(!report.ok && report.activeErrorCount == 0)
    #expect(report.workbench?.verification == "notRun")
    #expect(report.workbench?.errorCount == 1)
    #expect(report.workbench?.warningCount == 1)
    #expect(report.workbench?.recent.count == 1)
    #expect(try store.errorsReport(platform: .ios).workbench?.errorCount == 0)
    let cleared = try store.errorsReport(platform: .web, clear: true)
    #expect(cleared.cleared && !cleared.ok)
    #expect(cleared.workbench?.recent.first?.rpcMethod == "target.set")
}
