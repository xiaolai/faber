import FaberConformance
import FaberProtocol
import Foundation
import Testing

@Suite("In-process static audit adapter")
struct StaticAuditAdapterTests {
    private func fixture(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for (path, source) in files {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try source.write(to: file, atomically: true, encoding: .utf8)
        }
        return root
    }

    @Test func platformFilesAndRulePrecedence() throws {
        let root = try fixture([
            "Host.swift": "import WebKit\n.font(.system(size: 14))\nColor(\"#112233\")\n// import WebKit",
            "Theme.swift": "Color(\"#112233\")",
            "dist/View.swift": "import WebKit",
            "page.html": "<img src='a'>\nhtml { outline: none }",
            "a.icns": "",
            "b.svg": "<html/>",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let auditor = InProcessStaticAuditor()
        let mac = try auditor.auditStaticDesignSystem(at: root, platform: .macos)
        #expect(mac.filesScanned == 2)
        #expect(mac.findings.map(\.ruleId) == [
            "macos.architecture.native-surface", "macos.typography.dynamic-type", "macos.tokens.no-hardcoded-color",
        ])
        let web = try auditor.auditStaticDesignSystem(at: root, platform: .web)
        #expect(web.findings.map(\.ruleId) == ["web.accessibility.img-alt", "web.accessibility.focus-visible"])
        let assets = try auditor.auditAssetBinaries(at: root, platform: .web)
        #expect(assets.findings.map(\.ruleId) == ["assets.binary.non-empty", "assets.svg.valid-root"])
    }

    @Test func desktopToolkitAndPathGuards() throws {
        let root = try fixture([
            "src/window.go": "adw.NewHeaderBar()\ngtk.NewApplicationWindow()",
            "src/view.qml": "Kirigami.ApplicationWindow { color: \"#112233\" }",
            "src/Theme.qml": "color: \"#123456\"",
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let auditor = InProcessStaticAuditor()
        for (desktop, rule) in [(LinuxDesktop.gnome, "linux.gnome.adw-window"), (.kde, "linux.kde.semantic-color")] {
            let report = try auditor.auditLinuxDesktop(at: root, targetId: desktop.rawValue, desktop: desktop,
                                                       sourcePaths: ["src"], strict: true)
            #expect(report.findings.map(\.ruleId) == [rule])
            #expect(report.verdict == .fail)
            #expect(throws: (any Error).self) {
                try auditor.auditLinuxDesktop(at: root, targetId: desktop.rawValue, desktop: desktop,
                                              sourcePaths: ["../src"], strict: true)
            }
        }
    }
}
