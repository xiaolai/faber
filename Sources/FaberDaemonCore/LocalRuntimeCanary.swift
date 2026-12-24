import Darwin
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

extension DaemonPaths {
    var mobileVMRoot: URL {
        if let root = ProcessInfo.processInfo.environment["FABER_VM_ROOT"], !root.isEmpty {
            return LocalVMManager.defaultVMRootDirectory
        }
        return rootURL.appending(path: "vms")
    }
}

/// Each provisioned native runtime owns a private driver. Its argument list
/// never comes from the project, a target ID, a URL, or the RPC caller.
struct LocalRuntimeCanary: RuntimeCanary {
    let paths: DaemonPaths
    var mobileCandidate: MobileTargetInstallation? = nil

    private var hostBuild: String { ProcessInfo.processInfo.operatingSystemVersionString }

    private func configuredSSHHost(for platform: FaberPlatform) throws -> String? {
        guard faber_remote_guest_v1(platform == .macos, platform == .windows, true, false, true, false),
              let live = LivePlatform(rawValue: platform.rawValue) else { return nil }
        return try RunnerProfileRegistry.load(from: paths.runnersConfigURL).resolvedHost(for: live, explicitHost: nil)
    }

    private func limactlExecutableURL() -> URL? {
        let candidates = ["/opt/homebrew/bin/limactl", "/usr/local/bin/limactl", "/usr/bin/limactl"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: found)
        }
        return nil
    }

    private struct LimaInstanceRecord: Decodable {
        let name: String
        let status: String
    }

    private func limaInstances(limactl: URL) -> [LimaInstanceRecord] {
        guard let data = try? run(limactl, ["list", "--json"], timeout: 10) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        let decoder = JSONDecoder()
        if let array = try? decoder.decode([LimaInstanceRecord].self, from: data) {
            return array
        }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            try? decoder.decode(LimaInstanceRecord.self, from: Data(line.utf8))
        }
    }

    private func preferredLimaInstance(limactl: URL) -> LimaInstanceRecord? {
        let instances = limaInstances(limactl: limactl)
        guard !instances.isEmpty else { return nil }
        let preferredNames = LinuxDesktop.allCases.map(\.defaultDevice) + [
            "dev-faber-linux-gnome", "dev-faber-linux-kde",
            "faber-linux-gnome", "faber-linux-kde",
            LinuxLiveAdapter.defaultInstanceName,
        ]
        for priority: UInt8 in [2, 1] {
            for name in preferredNames {
                if let match = instances.first(where: {
                    let status = $0.status.lowercased()
                    return faber_doctor_lima_v1($0.name == name, status == "running", status == "stopped") == priority
                }) { return match }
            }
        }
        return nil
    }

    private func limaInputs() throws -> RuntimeInputs {
        guard let limactl = limactlExecutableURL(),
              let instance = preferredLimaInstance(limactl: limactl) else {
            throw DoctorFailure.unavailable(
                "Install Lima and a Faber Linux VM (\(FaberRemediation.command(for: .linux))), then run faber doctor --platform linux --deep."
            )
        }
        let versionOut = (try? run(limactl, ["--version"], timeout: 5))
            .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? "unknown"
        let sdkBuild = "observed-lima:\(instance.name):\(versionOut)"
        let markerDir = paths.rootURL.appendingPathComponent("vms/linux/lima-runner")
        try FileManager.default.createDirectory(at: markerDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let payload = Data((sdkBuild + "\n").utf8)
        let names = ["toolchain", "agent", "image"]
        var files: [String: RuntimeComponent] = [:]
        for name in names {
            let fileURL = markerDir.appendingPathComponent(name)
            if (try? Data(contentsOf: fileURL)) != payload {
                try payload.write(to: fileURL, options: .atomic)
            }
            files[name] = RuntimeComponent(fileURL)
        }
        return RuntimeInputs(platform: .linux, sdkBuild: sdkBuild, hostBuild: hostBuild, files: files)
    }

    private func limaInstanceName(from sdkBuild: String) -> String? {
        guard sdkBuild.hasPrefix("observed-lima:") else { return nil }
        let remainder = sdkBuild.dropFirst("observed-lima:".count)
        guard let colon = remainder.firstIndex(of: ":") else {
            return remainder.isEmpty ? nil : String(remainder)
        }
        let name = String(remainder[..<colon])
        return name.isEmpty ? nil : name
    }

    private func discoverLima(_ inputs: RuntimeInputs) throws -> CanaryEvidence {
        guard let limactl = limactlExecutableURL(),
              let name = limaInstanceName(from: inputs.sdkBuild),
              let data = try? run(limactl, ["list", "--json", name], timeout: 10),
              let guest = try? JSONDecoder().decode(LimaInstanceRecord.self, from: data),
              guest.name == name,
              ["running", "stopped"].contains(guest.status.lowercased()) else {
            return CanaryEvidence(failed: ["limaJSONInventory"])
        }
        return CanaryEvidence(passed: ["limaJSONInventory"])
    }

    private func canaryLima(_ inputs: RuntimeInputs) throws -> CanaryEvidence {
        guard let limactl = limactlExecutableURL(),
              let name = limaInstanceName(from: inputs.sdkBuild) else {
            return CanaryEvidence(failed: CanaryRequirements(.linux).canary)
        }
        let session = LiveSession(sessionId: UUID().uuidString, platform: .linux, device: name,
                                  posture: nil, host: "local", status: "running", startedAt: "")
        let driver = DesktopObservationDriver()
        let families = try? run(limactl, ["shell", "--workdir=/tmp", name, "--", "fc-list", ":", "family"], timeout: 10)
        let fonts = families.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let measured = [
            "grimPNG": (try? driver.frame(session)) != nil,
            "atSPI2": (try? driver.tree(session).isEmpty) == false,
            "notoSansCJKSC": fonts.split(whereSeparator: { $0.isNewline || $0 == "," }).contains {
                $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Noto Sans CJK SC") == .orderedSame
            }
        ]
        // The guest belongs to the user. A successful read cannot attest shutdown.
        return CanaryEvidence(passed: Set(measured.compactMap { $0.value ? $0.key : nil }))
    }

    func inputs(for platform: FaberPlatform) throws -> RuntimeInputs {
        if platform == .web { return try webInputs() }
        if let live = LivePlatform(rawValue: platform.rawValue), [.ios, .android, .harmony].contains(live) {
            let root = paths.mobileVMRoot
            let source = faber_resource_canary_driver_v1(true,
                faber_resource_canary_bound_v1(mobileCandidate != nil, mobileCandidate?.platform == live),
                FileManager.default.fileExists(atPath: root.appending(path: "\(live.rawValue)/installation.json").path))
            if source == 1, let mobileCandidate {
                return try MobileRuntimeCanary(mobileCandidate).inputs(hostBuild: hostBuild)
            }
            if source == 2 {
                let installed = try MobileTargetInstallation.load(root: root, platform: live)
                return try MobileRuntimeCanary(installed).inputs(hostBuild: hostBuild)
            }
        }
        let directory = paths.rootURL.appendingPathComponent("vms/\(platform.rawValue)/doctor")
        let driver = FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("faber-canary").path)
        let remote = try !driver && configuredSSHHost(for: platform) != nil
        let linux = platform == .linux
        let lima = linux && !driver && limactlExecutableURL().flatMap { preferredLimaInstance(limactl: $0) } != nil
        switch faber_doctor_source_v1(remote, driver, linux, lima) {
        case 1:
            throw DoctorFailure.unavailable("An SSH runner cannot attest local VM boot, capture or shutdown. Verify the remote target with a Workbench session.")
        case 2: return try limaInputs()
        default: break
        }
        let missing = DoctorFailure.unavailable(
            "Install the isolated \(platform.rawValue) doctor driver and verified image with \(FaberRemediation.command(for: platform)).")
        let names = ["toolchain", "agent", "image", "faber-canary"]
        let files = Dictionary(uniqueKeysWithValues: names.map { ($0, RuntimeComponent(directory.appendingPathComponent($0))) })
        guard let adapter = files["faber-canary"], let executable = files["toolchain"],
              FileManager.default.isExecutableFile(atPath: executable.url.path),
              FileManager.default.isExecutableFile(atPath: adapter.url.path),
              let sdk = try? String(contentsOf: directory.appendingPathComponent("sdk-build"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines), !sdk.isEmpty else { throw missing }
        var info = stat()
        guard lstat(adapter.url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o022 == 0 else { throw missing }
        return RuntimeInputs(platform: platform, sdkBuild: sdk, hostBuild: hostBuild, files: files)
    }

    func discover(_ inputs: RuntimeInputs) throws -> CanaryEvidence {
        let source = faber_resource_canary_source_v1(inputs.mobile != nil, inputs.platform == .web,
            inputs.platform == .linux, inputs.sdkBuild.hasPrefix("observed-lima:"))
        if source == 1, let mobile = inputs.mobile { return try MobileRuntimeCanary(mobile).discover() }
        if source == 2 { return try discoverBrowser(inputs) }
        if source == 3 {
            return try discoverLima(inputs)
        }
        let result = try invoke(inputs, action: "discover", instance: UUID().uuidString)
        if inputs.platform == .harmony {
            guard let version = result.devEcoVersion, version.wholeMatch(of: /[0-9]+(\.[0-9]+)+/) != nil else {
                throw DoctorFailure.unavailable("DevEco 6.1 or newer must be proven before launching an emulator.")
            }
            guard version.compare("6.1", options: .numeric) != .orderedAscending else {
                throw DoctorFailure.incompatible("The installed DevEco CLI predates 6.1.")
            }
        }
        return result.evidence
    }

    func canary(_ inputs: RuntimeInputs, run: inout CanaryRun) throws -> CanaryEvidence {
        let source = faber_resource_canary_source_v1(inputs.mobile != nil, inputs.platform == .web,
            inputs.platform == .linux, inputs.sdkBuild.hasPrefix("observed-lima:"))
        if source == 1, let mobile = inputs.mobile { return try MobileRuntimeCanary(mobile).run(&run) }
        if source == 2 { return try runBrowser(inputs) }
        if source == 3 {
            return try canaryLima(inputs)
        }
        let instance = run.instance
        // Mark the guest at risk only when the driver actually launches.
        // Always attempt teardown, including after malformed canary replies.
        let boot = Result {
            try invoke(inputs, action: "canary", instance: instance) { run.mayBeRunning = true }
        }
        let stop = try invoke(inputs, action: "teardown", instance: instance)
        let operation = inputs.platform == .windows ? "verifiedProcessExit" : "verifiedStop"
        let windows = inputs.platform == .windows
        let pid = (try? boot.get().pid) ?? 0
        let exited = windows && pid > 1 && stop.pid == pid && kill(pid, 0) == -1 && errno == ESRCH
        let outcome = faber_driver_stop_v1(stop.passed.contains(operation), stop.failed.contains(operation),
                                           windows, pid > 1, stop.pid == pid, exited)
        if outcome == 2 { throw DoctorFailure.unavailable("Windows canary process exit was not verified.") }
        let stopped = outcome == 1
        if stopped { run.mayBeRunning = false }
        let result = try boot.get()
        var evidence = result.evidence
        // Only the separate, instance-bound teardown reply can prove a stop.
        evidence.passed.remove(operation)
        if stop.failed.contains(operation) { evidence.failed.insert(operation) }
        if stopped { evidence.passed.insert(operation) }
        let serial = Array((result.serial ?? "").utf8)
        if inputs.platform == .android, !faber_android_serial_v1(serial, serial.count) {
            throw DoctorFailure.incompatible("Android requires an isolated emulator-* target. Physical devices are disabled.")
        }
        return evidence
    }

    private struct Answer: Decodable {
        let platform: FaberPlatform
        let instance: String
        let isolated: Bool
        let passed, failed: [String]
        let serial, devEcoVersion: String?
        let pid: Int32?

        var evidence: CanaryEvidence { CanaryEvidence(passed: Set(passed), failed: Set(failed)) }
    }

    private func invoke(_ inputs: RuntimeInputs, action: String, instance: String,
                        onLaunch: () -> Void = {}) throws -> Answer {
        guard let driver = inputs.files["faber-canary"]?.url else { throw POSIXError(.ENOENT) }
        let data = try run(driver, [action, "--platform", inputs.platform.rawValue, "--instance", instance,
                                    "--disposable", "--json"], timeout: action == "canary" ? 180 : 20, onLaunch: onLaunch)
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        guard faber_canary_identity_v1(answer.platform == inputs.platform, answer.instance == instance, answer.isolated) else {
            throw DoctorFailure.incompatible("Canary driver did not confirm the requested isolated runtime.")
        }
        return answer
    }

    /// Short JSON replies only. No shell, inherited project directory, credentials,
    /// or helper stderr in a receipt. Bound both execution and stdout reads.
    private func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval,
                     onLaunch: () -> Void = {}) throws -> Data {
        let child = Process()
        let pipe = Pipe()
        defer {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
        let finished = DispatchSemaphore(value: 0)
        child.executableURL = executable
        child.arguments = arguments
        child.currentDirectoryURL = executable.deletingLastPathComponent()
        let allowed = ["HOME", "TMPDIR", "LANG", "PLAYWRIGHT_BROWSERS_PATH"]
        child.environment = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        child.environment?["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        child.standardOutput = pipe
        let stderrTail = BoundedStderrTail(maxBytes: 2048)
        child.standardError = stderrTail.pipe
        child.standardInput = FileHandle.nullDevice
        child.terminationHandler = { _ in finished.signal() }
        do {
            try child.run()
        } catch {
            stderrTail.cancelBeforeStart()
            throw error
        }
        stderrTail.startDraining()
        try? pipe.fileHandleForWriting.close()
        onLaunch()
        guard finished.wait(timeout: .now() + timeout) == .success else {
            if child.isRunning { child.terminate() }
            if finished.wait(timeout: .now() + 2) != .success, child.isRunning {
                _ = kill(child.processIdentifier, SIGKILL)
            }
            let detail = stderrTail.finishRedacted().map { " (stderr: \($0))" } ?? ""
            throw DoctorFailure.unavailable("Runtime check timed out. Check the isolated driver and retry.\(detail)")
        }
        let status = faber_resource_canary_status_v1(child.terminationStatus == 0, child.terminationStatus == 5)
        if status == 5 {
            let detail = stderrTail.finishRedacted().map { " (\($0))" } ?? ""
            throw DoctorFailure.incompatible("Incompatible runtime. Repair the installed toolchain.\(detail)")
        }
        guard status == 0 else {
            if let tail = stderrTail.finishRedacted() {
                FaberErrorLog.log(
                    level: .error,
                    source: .daemon,
                    component: "canary.local",
                    errorCode: "CANARY_EXIT_\(child.terminationStatus)",
                    message: "Local canary '\(executable.lastPathComponent)' exited \(child.terminationStatus): \(tail)"
                )
            }
            throw POSIXError(.EIO)
        }
        _ = stderrTail.finishRedacted(waitTimeout: .milliseconds(50))
        let reader = pipe.fileHandleForReading
        guard fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) == 0,
              let data = try reader.read(upToCount: 16_385), data.count <= 16_384 else { throw POSIXError(.EPROTO) }
        return data
    }

    private func webInputs() throws -> RuntimeInputs {
        let environment = ProcessInfo.processInfo.environment
        let missing = DoctorFailure.unavailable("Install Playwright, its matching Chromium and axe-core, then run faber doctor --platform web --deep.")
        guard !faber_resource_canary_memory_v1(true, environment["FABER_WEB_TRANSPORT"]?.lowercased() == "memory") else {
            throw DoctorFailure.unavailable("The in-memory transport cannot verify Chromium. Select Playwright to run the Web canary.")
        }
        guard let node = PlaywrightBridge.resolveNodeExecutable(installedOnly: true),
              let path = environment["NODE_PATH"]?.split(separator: ":").map(String.init).first(where: {
                  $0.hasPrefix("/") && FileManager.default.fileExists(atPath: "\($0)/playwright/package.json")
              }) ?? PlaywrightBridge.resolvePlaywrightNodeModules(nearNode: node, installedOnly: true) else { throw missing }
        let modules = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let playwright = modules.appendingPathComponent("playwright").resolvingSymlinksInPath()
        let core = modules.appendingPathComponent("playwright-core").resolvingSymlinksInPath()
        let axe = modules.appendingPathComponent("axe-core").resolvingSymlinksInPath()
        let tool = URL(fileURLWithPath: node).resolvingSymlinksInPath()
        guard FileManager.default.isReadableFile(atPath: axe.appendingPathComponent("axe.min.js").path) else { throw missing }
        let locator = """
            const p = require(process.argv[1])
            process.stdout.write(JSON.stringify({path:p.chromium.executablePath(),
              version:require(process.argv[1] + '/package.json').version}))
            """
        struct Browser: Decodable { let path, version: String }
        let data = try run(tool, ["-e", locator, playwright.path], timeout: 5)
        let browser = try JSONDecoder().decode(Browser.self, from: data)
        guard faber_resource_canary_browser_v1(FileManager.default.isReadableFile(atPath: browser.path), browser.path.hasPrefix("/"),
                  FileManager.default.isExecutableFile(atPath: browser.path)),
              let range = browser.path.range(of: #"/chromium-\d+/"#, options: .regularExpression) else { throw missing }
        let browserRoot = URL(fileURLWithPath: String(browser.path[..<range.upperBound]))
        let relative = String(browser.path[range.upperBound...])
        let inputs = RuntimeInputs(platform: .web, sdkBuild: browser.version, hostBuild: hostBuild, files: [
            "toolchain": .init(tool), "agent": .init(axe, binary: "axe.min.js"),
            "playwright": .init(playwright, binary: "index.js"), "playwright-core": .init(core, binary: "browsers.json"),
            "image": .init(browserRoot, binary: relative)
        ])
        return inputs
    }

    private func discoverBrowser(_ inputs: RuntimeInputs) throws -> CanaryEvidence {
        struct Inventory: Decodable {
            struct Browser: Decodable { let name, revision: String }
            let browsers: [Browser]
        }
        guard let core = inputs.files["playwright-core"], let image = inputs.files["image"] else { throw POSIXError(.ENOENT) }
        let inventory = try JSONDecoder().decode(Inventory.self, from: Data(contentsOf: core.url))
        guard let chromium = inventory.browsers.first(where: { $0.name == "chromium" }),
              image.root.lastPathComponent == "chromium-\(chromium.revision)" else {
            return CanaryEvidence(failed: ["browserRevision"])
        }
        return CanaryEvidence(passed: ["browserRevision"])
    }

    private func runBrowser(_ inputs: RuntimeInputs) throws -> CanaryEvidence {
        guard let tool = inputs.files["toolchain"], let playwright = inputs.files["playwright"],
              let image = inputs.files["image"], let axe = inputs.files["agent"] else { throw POSIXError(.ENOENT) }
        let data = try run(tool.url, ["-e", Self.browserScript, playwright.root.path, image.url.path, axe.url.path], timeout: 20)
        struct Proof: Decodable { let passed, failed: [String] }
        let result = try JSONDecoder().decode(Proof.self, from: data)
        return CanaryEvidence(passed: Set(result.passed), failed: Set(result.failed))
    }

    // A generated offline document is the only page loaded. A screenshot API
    // cannot stand in for a real screencast frame or an accessibility tree.
    static let browserScript = #"""
    const {chromium} = require(process.argv[1])
    const passed = [], failed = []
    const check = (name, value) => (value ? passed : failed).push(name)
    ;(async () => {
      const browser = await chromium.launch({headless:true, executablePath:process.argv[2], timeout:8000})
      try {
        const context = await browser.newContext({offline:true})
        const page = await context.newPage()
        check('isolatedContext', browser.contexts().length === 1 && page.context() === context)
        const cdp = await context.newCDPSession(page)
        const frame = new Promise(resolve => {
          const timer = setTimeout(() => resolve(false), 3000)
          cdp.once('Page.screencastFrame', async ({data,sessionId}) => {
            clearTimeout(timer)
            await cdp.send('Page.screencastFrameAck', {sessionId})
            resolve(Buffer.from(data, 'base64').subarray(0,8).toString('hex') === '89504e470d0a1a0a')
          })
        })
        await cdp.send('Page.startScreencast', {format:'png'})
        await page.setContent('<html lang="en"><title>Faber</title><button>Canary</button></html>')
        check('cdpScreencast', await frame)
        await cdp.send('Page.stopScreencast')
        check('dom', await page.locator('button').count() === 1)
        const {nodes} = await cdp.send('Accessibility.getFullAXTree')
        check('ax', nodes.some(n => n.role?.value === 'button' && n.name?.value === 'Canary'))
        await page.addScriptTag({path:process.argv[3]})
        check('axeCore', await page.evaluate(async () => (await axe.run(document)).passes.length > 0))
        await context.close()
      } finally {
        await browser.close()
        check('verifiedStop', !browser.isConnected())
      }
      process.stdout.write(JSON.stringify({passed,failed}))
    })().catch(() => { process.exitCode = 3 })
    """#
}
