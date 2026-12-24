import Foundation
import Testing
import FaberProtocol
@testable import FaberCLI
@testable import FaberRuntime

private final class MockCommandExecutor: RuntimeCommandExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var executedSpecs: [RuntimeCommandSpec] = []
    private let handler: (RuntimeCommandSpec) -> RuntimeCommandOutput

    init(handler: @escaping (RuntimeCommandSpec) -> RuntimeCommandOutput) {
        self.handler = handler
    }

    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        lock.lock()
        executedSpecs.append(spec)
        lock.unlock()
        return handler(spec)
    }
}

@Suite("Runtime & VM CLIParser Integration Tests")
struct RuntimeCLIParserTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let gib = ResourceGovernor.gib

    private func manager(_ mock: MockCommandExecutor, governor: ResourceGovernor? = nil) -> LocalVMManager {
        LocalVMManager(
            executor: mock,
            vmRootDirectory: root,
            governor: governor ?? .init(physicalRAM: 64 * gib, capacity: { _ in .max })
        )
    }

    private static func tool(_ spec: RuntimeCommandSpec) -> RuntimeCommandOutput {
        if spec.executable == "which" {
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "/bin/" + (spec.arguments.first ?? "tool"))
        }
        return RuntimeCommandOutput(exitCode: 0)
    }

    @Test("CLI setup keeps ordinary VZ and checkpointable QEMU guests separate")
    func cliSetup() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for checkpointable in [true, false] {
            var created = false
            let expectedName = checkpointable ? "faber-linux-qemu" : "faber-linux"
            let backend = checkpointable ? "qemu" : "vz"
            let mock = MockCommandExecutor { spec in
                if spec.executable == "limactl" {
                    if spec.arguments.first == "create" { created = true }
                    if spec.arguments == ["list", "--json", expectedName] {
                        if !created { return .init(exitCode: 1) }
                        let output = #"{"name":"\#(expectedName)","status":"Stopped","memory":4294967296,"vmType":"\#(backend)"}"#
                        return .init(exitCode: 0, stdoutString: output)
                    }
                }
                return Self.tool(spec)
            }
            let arguments = ["vm", "setup", "linux", "--json"] + (checkpointable ? ["--checkpointable"] : [])
            guard case .vm(let command) = try CLIParser.parse(arguments) else {
                Issue.record("Expected VM command")
                return
            }
            let out = try VMCommands.run(command, vmManager: manager(mock))
            let receipt = try JSONDecoder().decode(LocalVMSetupReceipt.self, from: Data(out.stdout.utf8))
            #expect(receipt.vmName == expectedName)
            let create = try #require(mock.executedSpecs.first { $0.arguments.first == "create" })
            #expect(create.arguments.contains("--vm-type=" + backend))
            #expect(create.arguments.contains("--name=" + expectedName))
            #expect(create.arguments.contains("--mount-type=reverse-sshfs") == checkpointable)
        }
    }

    @Test("Default GNOME and KDE setup fits both clients on a 16 GiB host under normal admission")
    func linuxClientPair() throws {
        for profile in [FaberRuntimeProfile.stable, .dev] {
            try FaberRuntimeProfile.$currentOverride.withValue(profile) {
                try exerciseLinuxClientPair(prefix: profile.vmNamePrefix)
            }
        }
    }

    private func exerciseLinuxClientPair(prefix: String) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let governor = ResourceGovernor(physicalRAM: 16 * gib, capacity: { _ in .max })
        var created = Set<String>()
        let mock = MockCommandExecutor { spec in
            if spec.executable == "limactl" {
                for profile in ["gnome", "kde"] {
                    let name = prefix + "faber-linux-" + profile
                    if spec.arguments.contains("--name=" + name) { created.insert(name) }
                    if spec.arguments == ["list", "--json", name], created.contains(name) {
                        let output = #"{"name":"\#(name)","status":"Stopped","memory":1073741824,"vmType":"qemu"}"#
                        return .init(exitCode: 0, stdoutString: output)
                    }
                    if spec.arguments.first == "shell", spec.arguments.contains(name) {
                        return .init(exitCode: 0, stdoutString: profile)
                    }
                }
            }
            return Self.tool(spec)
        }
        var owner = manager(mock, governor: governor)
        // Exercise this checkout even if a different CLI is already installed.
        owner.linuxDesktopTemplate = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "stacks/linux/faber-linux-desktop.yaml")
        for profile in ["gnome", "kde"] {
            let arguments = ["vm", "setup", "linux", "--name", "faber-linux-" + profile, "--json"]
            guard case .vm(let command) = try CLIParser.parse(arguments) else {
                Issue.record("Expected VM command")
                return
            }
            _ = try VMCommands.run(command, vmManager: owner)
            _ = try CLIParser.parse(arguments + ["--memory-gib", "1"])
        }
        let creates = mock.executedSpecs.filter { $0.arguments.first == "create" }
        #expect(creates.count == 2)
        #expect(creates.allSatisfy { $0.arguments.contains("--vm-type=qemu") })
        #expect(creates.allSatisfy { $0.arguments.contains("--memory=1") })
        #expect(created == [prefix + "faber-linux-gnome", prefix + "faber-linux-kde"])
        #expect(governor.usage.reservedBytes == 6 * gib)
        #expect(throws: CLIError.self) {
            try CLIParser.parse(["vm", "setup", "linux", "--name", "faber-linux", "--memory-gib", "1"])
        }
    }

    @Test("CLIParser parses Windows VM setup --resolve-only, --dry-run, --no-fetch, and --iso")
    func vmSetupWindowsISOFlags() throws {
        let resolveCmd = try CLIParser.parse(["vm", "setup", "windows", "--resolve-only", "--json"])
        if case .vm(.setup(let p, _, let img, _, _, _, let resolveOnly, let noFetch, _, let json)) = resolveCmd {
            #expect(p == .windows && img == nil && resolveOnly == true && noFetch == false && json == true)
        } else {
            Issue.record("Expected .vm(.setup) with resolveOnly=true")
        }

        let dryRunCmd = try CLIParser.parse(["vm", "setup", "windows", "--dry-run", "--iso", "/tmp/local.iso", "--no-fetch"])
        if case .vm(.setup(let p, _, let img, _, _, _, let resolveOnly, let noFetch, _, let json)) = dryRunCmd {
            #expect(p == .windows && img == "/tmp/local.iso" && resolveOnly == true && noFetch == true && json == false)
        } else {
            Issue.record("Expected .vm(.setup) with dry-run + --iso + --no-fetch")
        }
    }

    @Test("CLIParser parses --bundle-id and --settle-ms for live start, capture, snapshot, and flow")
    func cliParserBundleIdAndSettleMs() throws {
        let capCmd = try CLIParser.parse([
            "live", "capture", "home",
            "--repo", "/tmp/mochie",
            "--platforms", "macos",
            "--themes", "light,dark",
            "--out", "/tmp/out",
            "--bundle-id", "com.lixiaolai.mochie",
            "--settle-ms", "750",
            "--json",
        ])
        if case .live(.capture(_, _, _, _, _, _, _, _, _, _, let bundleId, let settleMs, let allowHostWindow, let verifyVisual, let json)) = capCmd {
            #expect(bundleId == "com.lixiaolai.mochie")
            #expect(settleMs == 750)
            #expect(allowHostWindow == false)
            #expect(verifyVisual == false)
            #expect(json == true)
        } else {
            Issue.record("Expected .live(.capture) command")
        }

        let snapCmd = try CLIParser.parse([
            "live", "snapshot",
            "--platform", "macos",
            "--out", "/tmp/snap.png",
            "--bundle-id", "com.lixiaolai.mochie",
            "--url", "https://app.mochie.cn",
            "--allow-host-window",
            "--verify",
        ])
        if case .live(.snapshot(_, _, _, _, _, _, _, _, let bundleId, let snapURL, _, let allowHostWindow, let verifyVisual, _)) = snapCmd {
            #expect(bundleId == "com.lixiaolai.mochie")
            #expect(snapURL == "https://app.mochie.cn")
            #expect(allowHostWindow == true)
            #expect(verifyVisual == true)
        } else {
            Issue.record("Expected .live(.snapshot) command")
        }

        let flowCmd = try CLIParser.parse([
            "live", "flow", "home-to-settings",
            "--repo", "/tmp/mochie",
            "--platform", "macos",
            "--out", "/tmp/flow",
            "--bundle-id", "com.lixiaolai.mochie",
            "--settle-ms", "250",
            "--verify",
        ])
        if case .live(.flow(_, _, _, _, _, _, _, _, _, let bundleId, let settleMs, let allowHostWindow, let verifyVisual, _)) = flowCmd {
            #expect(bundleId == "com.lixiaolai.mochie")
            #expect(settleMs == 250)
            #expect(allowHostWindow == false)
            #expect(verifyVisual == true)
        } else {
            Issue.record("Expected .live(.flow) command")
        }

        let axCmd = try CLIParser.parse([
            "live", "ax-tree",
            "--platform", "windows",
            "--host", "faber@127.0.0.1",
            "--port", "2222",
            "--proxy-jump", "m4-runner",
            "--process", "Mochie",
            "--max-depth", "6",
            "--json",
        ])
        if case .live(.axTree(let platform, let process, _, let maxDepth, _, let host, let port, let proxyJump, _, let json)) = axCmd {
            #expect(platform == .windows)
            #expect(process == "Mochie")
            #expect(maxDepth == 6)
            #expect(host == "faber@127.0.0.1")
            #expect(port == 2222)
            #expect(proxyJump == "m4-runner")
            #expect(json == true)
        } else {
            Issue.record("Expected .live(.axTree) command")
        }

        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse([
                "live", "capture", "home",
                "--repo", "/tmp/mochie",
                "--platforms", "macos",
                "--out", "/tmp/out",
                "--settle-ms", "-5",
            ])
        }
    }

    @Test("CLIParser parses Wave 2 live input/pins/runners/status and build/gate/audit options cleanly")
    func cliParserWave2CommandsAndFlags() throws {
        let statusCmd = try CLIParser.parse([
            "live", "status", "--platform", "web,ios", "--no-probe", "--fast", "--json",
        ])
        if case .live(.status(_, let platforms, let probe, let fast, let json)) = statusCmd {
            #expect(platforms == [.web, .ios])
            #expect(probe == false)
            #expect(fast == true)
            #expect(json == true)
        } else {
            Issue.record("Expected .live(.status)")
        }

        let keyCmd = try CLIParser.parse(["live", "key", "home", "--platform", "ios", "--allow-host-window", "--json"])
        if case .live(.key(let p, let name, _, _, _, _, let allowHost, let json)) = keyCmd {
            #expect(p == .ios && name == "home" && allowHost == true && json == true)
        } else {
            Issue.record("Expected .live(.key)")
        }

        let swipeCmd = try CLIParser.parse([
            "live", "swipe", "--platform", "android", "--x1", "100", "--y1", "600", "--x2", "100", "--y2", "150", "--duration-ms", "300", "--json",
        ])
        if case .live(.swipe(let p, let x1, let y1, let x2, let y2, let ms, _, _, _, _, _, let json)) = swipeCmd {
            #expect(p == .android && x1 == 100 && y1 == 600 && x2 == 100 && y2 == 150 && ms == 300 && json == true)
        } else {
            Issue.record("Expected .live(.swipe)")
        }

        let waitCmd = try CLIParser.parse(["live", "wait", "--platform", "web", "--ms", "450", "--json"])
        if case .live(.wait(let p, let ms, _, _, _, _, let json)) = waitCmd {
            #expect(p == .web && ms == 450 && json == true)
        } else {
            Issue.record("Expected .live(.wait)")
        }

        let installCmd = try CLIParser.parse(["live", "install", "/tmp/App.apk", "--platform", "android", "--device", "emu-1", "--json"])
        if case .live(.install(let p, let path, let dev, _, _, _, let json)) = installCmd {
            #expect(p == .android && path == "/tmp/App.apk" && dev == "emu-1" && json == true)
        } else {
            Issue.record("Expected .live(.install)")
        }

        let pinAddCmd = try CLIParser.parse([
            "live", "pins", "add", "--platform", "macos", "--x", "0.25", "--y", "0.75", "--note", "Clipped", "--route", "settings", "--theme", "dark", "--posture", "desktop", "--json",
        ])
        if case .live(.pins(.add(let p, let x, let y, let note, let routeId, _, let theme, let posture, let json))) = pinAddCmd {
            #expect(p == .macos && x == 0.25 && y == 0.75 && note == "Clipped" && routeId == "settings" && theme == .dark && posture == .desktop && json == true)
        } else {
            Issue.record("Expected .live(.pins(.add))")
        }

        let runnersSetCmd = try CLIParser.parse([
            "live", "runners", "set", "windows", "--transport", "ssh", "--host", "win-box", "--device", "win11", "--enabled", "true", "--notes", "Lab", "--json",
        ])
        if case .live(.runners(.setProfile(let p, let transport, let host, _, let device, let enabled, let notes, let json))) = runnersSetCmd {
            #expect(p == .windows && transport == .ssh && host == "win-box" && device == "win11" && enabled == true && notes == "Lab" && json == true)
        } else {
            Issue.record("Expected .live(.runners(.setProfile))")
        }

        let buildCmd = try CLIParser.parse(["build", "faber.json", "--targets", "apple", "--out", "/tmp/out", "--appearance", "light,dark", "--json"])
        if case .build(_, _, _, _, let appearances, let json) = buildCmd {
            #expect(appearances == [.defaultLight, .dark] && json == true)
        } else {
            Issue.record("Expected .build")
        }

        let gateCmd = try CLIParser.parse(["gate", "./out", "--platform", "web", "--changed-only", "--git-ref", "origin/main", "--baseline", "b.json", "--json"])
        if case .gate(_, _, _, _, let changedOnly, let gitRef, let baselinePath, let platform, let json) = gateCmd {
            #expect(changedOnly == true && gitRef == "origin/main" && baselinePath == "b.json" && platform == .web && json == true)
        } else {
            Issue.record("Expected .gate")
        }

        let auditCmd = try CLIParser.parse([
            "audit", "./spike", "--targets", "linux,windows", "--allow-local-headless", "--cells", "home,chat", "--lima-instance", "faber-linux", "--windows-transport", "ssh", "--json",
        ])
        if case .audit(_, _, _, _, _, _, let allowLocalHeadless, let cells, let limaInstance, _, _, _, _, _, let windowsTransport, let json) = auditCmd {
            #expect(allowLocalHeadless == true && cells == ["home", "chat"] && limaInstance == "faber-linux" && windowsTransport == "ssh" && json == true)
        } else {
            Issue.record("Expected .audit")
        }
    }

    @Test("CLIParser parses live ax-tree Wave 3 flags across all options")
    func cliParserLiveAxTreeWave3() throws {
        let axCmd = try CLIParser.parse([
            "live", "ax-tree", "--platform", "ios", "--process", "im.mochie.app", "--title", "Settings",
            "--max-depth", "5", "--device", "sim-1", "--host", "faber-remote-mac.example", "--port", "2222",
            "--proxy-jump", "faber-jump-proxy.example", "--allow-host-window", "--json",
        ])
        if case .live(.axTree(let p, let proc, let title, let depth, let dev, let host, let port, let jump, let allowHost, let json)) = axCmd {
            #expect(p == .ios && proc == "im.mochie.app" && title == "Settings" && depth == 5 && dev == "sim-1" && host == "faber-remote-mac.example" && port == 2222 && jump == "faber-jump-proxy.example" && allowHost == true && json == true)
        } else {
            Issue.record("Expected .live(.axTree)")
        }
    }

    @Test("Top-level faber --help lists faber onboard and updated doctor flags")
    func topLevelHelpIncludesOnboard() {
        let help = CLIParser.helpText(for: nil)
        #expect(help.contains("faber onboard"))
        #expect(help.contains("faber doctor"))
        #expect(help.contains("--dir <repo>"))
        #expect(help.contains("--layer"))
        #expect(help.contains("--bundle <file>"))
    }
}
