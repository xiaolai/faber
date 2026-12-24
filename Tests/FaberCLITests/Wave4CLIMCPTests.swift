import CoreGraphics
import Foundation
import Testing
@testable import FaberCLI
@testable import FaberPluginIconStudio
import FaberCore

@Suite("Wave 4 CLI & Real End-to-End MCP Server Tests")
struct Wave4CLIMCPTests {
    private func makeTestPNG(
        width: Int,
        height: Int,
        background: (CGFloat, CGFloat, CGFloat),
        accent: (CGFloat, CGFloat, CGFloat)
    ) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            throw VisualDiffError.contextCreationFailed
        }
        ctx.setFillColor(red: background.0, green: background.1, blue: background.2, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 1.0)
        ctx.fill(CGRect(x: width / 6, y: height / 6, width: width * 2 / 3, height: height * 2 / 3))
        guard let image = ctx.makeImage() else {
            throw VisualDiffError.imageCreationFailed
        }
        return try LayerNormalizer.pngData(from: image)
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave4-cli-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func resolveBuiltFaberBinary() -> URL? {
        let fm = FileManager.default
        let bundleURL = Bundle(for: BundleAnchor.self).bundleURL
        let productsDir = bundleURL.deletingLastPathComponent()
        let direct = productsDir.appendingPathComponent("faber")
        if fm.isExecutableFile(atPath: direct.path) {
            return direct
        }
        let parent = productsDir.deletingLastPathComponent().appendingPathComponent("faber")
        if fm.isExecutableFile(atPath: parent.path) {
            return parent
        }
        return nil
    }

    @Test("faber diff, baseline save|list|check, contact-sheet, and live grid CLI commands return structured JSON")
    func wave4CLICommandsEndToEnd() throws {
        let dir = try makeTempDir("cli")
        defer { try? FileManager.default.removeItem(at: dir) }

        let baselineImg = dir.appendingPathComponent("macos-home.png")
        let iosImg = dir.appendingPathComponent("ios-home.png")
        let changedImg = dir.appendingPathComponent("macos-changed.png")
        try makeTestPNG(width: 140, height: 100, background: (0.10, 0.14, 0.22), accent: (0.28, 0.62, 0.96)).write(to: baselineImg)
        try makeTestPNG(width: 100, height: 160, background: (0.14, 0.12, 0.26), accent: (0.64, 0.44, 0.96)).write(to: iosImg)
        try makeTestPNG(width: 140, height: 100, background: (0.94, 0.92, 0.88), accent: (0.92, 0.24, 0.30)).write(to: changedImg)

        // 1. faber diff PASS + FAIL with heatmap
        let heatmapOut = dir.appendingPathComponent("diff-heatmap.png")
        let diffPass = CLIRunner.run(arguments: [
            "diff", baselineImg.path, baselineImg.path, "--min-ssim", "0.99", "--json",
        ])
        #expect(diffPass.exitCode == 0)
        let passReceipt = try JSONDecoder().decode(VisualDiffReceipt.self, from: Data(diffPass.stdout.utf8))
        #expect(passReceipt.passed == true)
        #expect(passReceipt.ssim == 1.0)

        let diffFail = CLIRunner.run(arguments: [
            "diff", baselineImg.path, changedImg.path,
            "--min-ssim", "0.95",
            "--heatmap", heatmapOut.path,
            "--json",
        ])
        #expect(diffFail.exitCode == 1)
        let failReceipt = try JSONDecoder().decode(VisualDiffReceipt.self, from: Data(diffFail.stdout.utf8))
        #expect(failReceipt.passed == false)
        #expect(failReceipt.ssim < 0.70)
        #expect(FileManager.default.fileExists(atPath: heatmapOut.path))

        // 2. faber baseline save | list | check
        let baselinesDir = dir.appendingPathComponent("baselines", isDirectory: true)
        let saveOut = CLIRunner.run(arguments: [
            "baseline", "save", baselineImg.path,
            "--platform", "macos",
            "--name", "home",
            "--theme", "dark",
            "--dir", baselinesDir.path,
            "--json",
        ])
        #expect(saveOut.exitCode == 0)
        let saveReceipt = try JSONDecoder().decode(BaselineSaveReceipt.self, from: Data(saveOut.stdout.utf8))
        #expect(saveReceipt.ok == true)
        #expect(saveReceipt.baseline.id == "macos/home/dark/default")

        let listOut = CLIRunner.run(arguments: [
            "baseline", "list", "--platform", "macos", "--dir", baselinesDir.path, "--json",
        ])
        #expect(listOut.exitCode == 0)
        let listReceipt = try JSONDecoder().decode(BaselineListReceipt.self, from: Data(listOut.stdout.utf8))
        #expect(listReceipt.count == 1)

        let checkPassOut = CLIRunner.run(arguments: [
            "baseline", "check", baselineImg.path,
            "--platform", "macos",
            "--name", "home",
            "--theme", "dark",
            "--dir", baselinesDir.path,
            "--min-ssim", "0.99",
            "--json",
        ])
        #expect(checkPassOut.exitCode == 0)
        let checkPass = try JSONDecoder().decode(BaselineCheckReceipt.self, from: Data(checkPassOut.stdout.utf8))
        #expect(checkPass.passed == true)
        #expect(checkPass.diff.ssim == 1.0)

        let checkFailOut = CLIRunner.run(arguments: [
            "baseline", "check", changedImg.path,
            "--platform", "macos",
            "--name", "home",
            "--theme", "dark",
            "--dir", baselinesDir.path,
            "--min-ssim", "0.95",
            "--json",
        ])
        #expect(checkFailOut.exitCode == 1)
        let checkFail = try JSONDecoder().decode(BaselineCheckReceipt.self, from: Data(checkFailOut.stdout.utf8))
        #expect(checkFail.passed == false)

        // 3. faber contact-sheet & faber live grid alias
        let sheetOut = dir.appendingPathComponent("grid.png")
        let csRes = CLIRunner.run(arguments: [
            "contact-sheet",
            "macOS=\(baselineImg.path)",
            "iOS=\(iosImg.path)",
            "--out", sheetOut.path,
            "--columns", "2",
            "--title", "Wave 4 Grid",
            "--json",
        ])
        #expect(csRes.exitCode == 0)
        let csReceipt = try JSONDecoder().decode(ContactSheetReceipt.self, from: Data(csRes.stdout.utf8))
        #expect(csReceipt.cellCount == 2)
        #expect(csReceipt.columns == 2)
        #expect(FileManager.default.fileExists(atPath: sheetOut.path))

        let liveGridOut = dir.appendingPathComponent("live-grid.png")
        let lgRes = CLIRunner.run(arguments: [
            "live", "grid",
            "macOS=\(baselineImg.path)",
            "iOS=\(iosImg.path)",
            "--out", liveGridOut.path,
            "--json",
        ])
        #expect(lgRes.exitCode == 0)
        #expect(FileManager.default.fileExists(atPath: liveGridOut.path))
    }

    @Test("MCP framing parser handles both newline-delimited JSON-RPC and Content-Length headers")
    func mcpFramingAndErrorCodes() throws {
        let req1 = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
        let clFrame = "Content-Length: \(req1.utf8.count)\r\n\r\n\(req1)"
        var buf = Data(clFrame.utf8)
        let extracted = try #require(MCPServer.extractNextFrame(from: &buf))
        #expect(extracted.usedContentLength == true)
        #expect(String(data: extracted.payload, encoding: .utf8) == req1)

        let badJSONResp = try #require(MCPServer.handleMessageData(Data("{not-json".utf8)))
        let badObj = try #require(JSONSerialization.jsonObject(with: badJSONResp) as? [String: Any])
        let badErr = try #require(badObj["error"] as? [String: Any])
        #expect((badErr["code"] as? Int) == -32700)

        let unknownMethodResp = try #require(MCPServer.handleMessageData(Data(#"{"jsonrpc":"2.0","id":9,"method":"nonexistent/op"}"#.utf8)))
        let unknownObj = try #require(JSONSerialization.jsonObject(with: unknownMethodResp) as? [String: Any])
        let unknownErr = try #require(unknownObj["error"] as? [String: Any])
        #expect((unknownErr["code"] as? Int) == -32601)
    }

    @Test("Real faber mcp binary stdio JSON-RPC 2.0 end-to-end initialize + tools/list + tools/call")
    func realFaberMCPBinaryStdioRoundTrip() throws {
        let binaryURL = try #require(resolveBuiltFaberBinary(), "Expected built faber executable alongside test bundle")
        let dir = try makeTempDir("mcp-e2e")
        defer { try? FileManager.default.removeItem(at: dir) }

        let imgA = dir.appendingPathComponent("a.png")
        let imgB = dir.appendingPathComponent("b.png")
        let baselinesDir = dir.appendingPathComponent("baselines", isDirectory: true)
        let heatmapOut = dir.appendingPathComponent("mcp-heatmap.png")
        try makeTestPNG(width: 120, height: 90, background: (0.10, 0.16, 0.24), accent: (0.28, 0.68, 0.96)).write(to: imgA)
        try makeTestPNG(width: 120, height: 90, background: (0.90, 0.22, 0.28), accent: (0.96, 0.88, 0.24)).write(to: imgB)

        let proc = Process()
        proc.executableURL = binaryURL
        proc.arguments = ["mcp"]
        proc.environment = try TestFaberEnvironment.isolated(
            root: dir,
            overrides: [
                "FABER_LIVE_SESSIONS_PATH": dir.appendingPathComponent("sessions.json").path,
                "FABER_LIVE_WALL_STATE_PATH": dir.appendingPathComponent("live-wall-state.json").path,
                "FABER_BASELINES_DIR": baselinesDir.path,
            ]
        )

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        defer {
            try? stdinPipe.fileHandleForReading.close()
            try? stdinPipe.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
        }

        try proc.run()
        try? stdinPipe.fileHandleForReading.close()
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe.fileHandleForWriting.close()

        let requests: [[String: Any]] = [
            [
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": [
                    "protocolVersion": "2024-11-05",
                    "clientInfo": ["name": "wave4-test", "version": "1.0"],
                ],
            ],
            [
                "jsonrpc": "2.0",
                "method": "notifications/initialized",
            ],
            [
                "jsonrpc": "2.0",
                "id": 2,
                "method": "tools/list",
            ],
            [
                "jsonrpc": "2.0",
                "id": 3,
                "method": "tools/call",
                "params": [
                    "name": "faber_baseline",
                    "arguments": [
                        "op": "save",
                        "image": imgA.path,
                        "platform": "macos",
                        "name": "home",
                        "dir": baselinesDir.path,
                    ],
                ],
            ],
            [
                "jsonrpc": "2.0",
                "id": 4,
                "method": "tools/call",
                "params": [
                    "name": "faber_baseline",
                    "arguments": [
                        "op": "list",
                        "dir": baselinesDir.path,
                    ],
                ],
            ],
            [
                "jsonrpc": "2.0",
                "id": 5,
                "method": "tools/call",
                "params": [
                    "name": "faber_baseline",
                    "arguments": [
                        "op": "check",
                        "image": imgA.path,
                        "platform": "macos",
                        "name": "home",
                        "dir": baselinesDir.path,
                        "minSsim": 0.99,
                    ],
                ],
            ],
            [
                "jsonrpc": "2.0",
                "id": 6,
                "method": "tools/call",
                "params": [
                    "name": "faber_diff",
                    "arguments": [
                        "before": imgA.path,
                        "after": imgB.path,
                        "minSsim": 0.95,
                        "heatmap": heatmapOut.path,
                    ],
                ],
            ],
            [
                "jsonrpc": "2.0",
                "id": 7,
                "method": "tools/call",
                "params": [
                    "name": "faber_hig",
                    "arguments": [
                        "op": "list",
                        "platform": "web",
                    ],
                ],
            ],
            [
                "jsonrpc": "2.0",
                "id": 8,
                "method": "tools/call",
                "params": [
                    "name": "faber_status",
                    "arguments": [:],
                ],
            ],
        ]

        var payload = Data()
        for req in requests {
            payload.append(try JSONSerialization.data(withJSONObject: req, options: []))
            payload.append(0x0A)
        }
        let payloadData = payload
        final class IOBox: @unchecked Sendable {
            var stdout = Data()
            var stderr = Data()
            var writeError: (any Error)?
        }
        let io = IOBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer {
                try? stdinPipe.fileHandleForWriting.close()
                group.leave()
            }
            do {
                try stdinPipe.fileHandleForWriting.write(contentsOf: payloadData)
            } catch {
                io.writeError = error
            }
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            io.stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            io.stderr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.wait()
        proc.waitUntilExit()
        if let writeError = io.writeError { throw writeError }
        let outData = io.stdout
        #expect(proc.terminationStatus == 0)

        let outText = try #require(String(data: outData, encoding: .utf8))
        let lines = outText.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        // 8 requests with ids (notifications/initialized produces no response).
        #expect(lines.count == 8)

        var byID: [Int: [String: Any]] = [:]
        for line in lines {
            let obj = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            let id = try #require(obj["id"] as? Int)
            byID[id] = obj
        }

        // Verify initialize
        let initResult = try #require(byID[1]?["result"] as? [String: Any])
        let serverInfo = try #require(initResult["serverInfo"] as? [String: Any])
        #expect((serverInfo["name"] as? String) == "faber")

        // Verify tools/list
        let listResult = try #require(byID[2]?["result"] as? [String: Any])
        let tools = try #require(listResult["tools"] as? [[String: Any]])
        let toolNames = Set(tools.compactMap { $0["name"] as? String })
        #expect(toolNames == Set(MCPServer.orthogonalToolNames))
        #expect(tools.count == 18)

        // Verify baseline save + list + check PASS
        let saveCall = try #require(byID[3]?["result"] as? [String: Any])
        #expect((saveCall["isError"] as? Bool) == false)

        let listCall = try #require(byID[4]?["result"] as? [String: Any])
        #expect((listCall["isError"] as? Bool) == false)

        let checkCall = try #require(byID[5]?["result"] as? [String: Any])
        #expect((checkCall["isError"] as? Bool) == false)

        // Verify diff FAIL returns isError=true and generated heatmap PNG
        let diffCall = try #require(byID[6]?["result"] as? [String: Any])
        #expect((diffCall["isError"] as? Bool) == true)
        #expect(FileManager.default.fileExists(atPath: heatmapOut.path))

        let higCall = try #require(byID[7]?["result"] as? [String: Any])
        #expect((higCall["isError"] as? Bool) == false)

        let statusCall = try #require(byID[8]?["result"] as? [String: Any])
        let statusText = try #require((statusCall["content"] as? [[String: Any]])?.first?["text"] as? String)
        let receipt = try #require(JSONSerialization.jsonObject(with: Data(statusText.utf8)) as? [String: Any])
        let inventoryOK = try #require(receipt["ok"] as? Bool)
        #expect(statusCall["isError"] as? Bool == !inventoryOK)
        #expect(receipt["verified"] as? Bool == false)
        #expect(statusText.contains("\"transport\""))
    }
}

private final class BundleAnchor {}
