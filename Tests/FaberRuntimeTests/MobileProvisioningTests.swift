import Foundation
import Testing
@testable import FaberRuntime

@Suite("Mobile runtime acquisition and qualification")
struct MobileProvisioningTests {
    private final class Commands: RuntimeCommandExecutor, @unchecked Sendable {
        var calls: [RuntimeCommandSpec] = []
        var run: (RuntimeCommandSpec) throws -> RuntimeCommandOutput = { _ in .init(exitCode: 0) }
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            calls.append(spec)
            return try run(spec)
        }
    }

    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "faber-provision-\(UUID().uuidString)")
        let commands = Commands()
        var downloads: URL { root.appending(path: "Downloads") }
        var vms: URL { root.appending(path: "vms") }
        var sdk: URL { root.appending(path: "Library/Huawei/Sdk") }
        var app: URL { root.appending(path: "Applications/DevEco-Studio.app") }
        var android: URL { root.appending(path: "Library/Android/sdk") }
        var config: TargetProvisioner {
            var config = TargetProvisioner(executor: commands, vmRoot: vms, downloadsDirectory: downloads, availableBytes: { .max })
            config.mobile.home = root
            config.mobile.androidRoot = android.path
            config.mobile.avdHome = root.appending(path: ".android/avd").path
            config.mobile.applications = app.deletingLastPathComponent()
            config.mobile.governor = ResourceGovernor(physicalRAM: 64 << 30, volume: vms, capacity: { _ in .max })
            config.mobile.verify = { _ in (0, String(repeating: "b", count: 64), nil) }
            config.mobile.waitForDownload = { _, _, _ in [] }
            return config
        }
        func write(_ path: URL, _ text: String = "bytes") throws {
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: path)
        }
        func remove() { try? FileManager.default.removeItem(at: root) }
        func makeApp(_ base: URL, version: String = "6.1.1.200") throws {
            try write(base.appending(path: "Contents/tools/emulator/Emulator"))
            try write(base.appending(path: "Contents/sdk/default/openharmony/toolchains/hdc"))
            try write(base.appending(path: "Contents/tools/emulator/sdk-pkg.json"), #"{"data":{"version":"\#(version)"}}"#)
        }
        func makeHarmonyImage(_ folder: URL, osFolder: String = "HarmonyOS-5.0.5", apiVersion: String = "17") throws {
            let phone = folder.appending(path: "\(osFolder)/phone_arm")
            try write(phone.appending(path: "system.img"))
            try write(phone.appending(path: "info.json"), #"{"apiVersion":"\#(apiVersion)","abi":"arm","version":"5.0.1.120"}"#)
        }
    }

    @Test("Dry plans use bundled stack pins, two AVD profiles and FSEvents without opening a portal")
    func plans() throws {
        let f = Fixture()
        defer { f.remove() }
        let ios = f.config.provision(platform: "ios")
        #expect(ios.steps.contains { $0.command?.contains("-downloadPlatform iOS -buildVersion 26.0") == true })
        let android = f.config.provision(platform: "android")
        #expect(android.steps.contains { $0.command?.contains("system-images;android-36;google_apis;arm64-v8a") == true })
        #expect(android.steps.filter { $0.command?.contains("create avd") == true }.count == 2)
        let harmony = f.config.provision(platform: "harmony")
        #expect(harmony.steps.contains { $0.id == "fsevents" && $0.detail.contains("API 13-24") && $0.detail.contains("API 17") })
        #expect(harmony.steps.filter { $0.id == "hvd-create" }.count == 2)
        #expect(f.commands.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.root.path))
    }

    @Test("Mobile preflight refuses missing files, symlinks, invalid LAN/era options and low disk before any command")
    func preflight() throws {
        let f = Fixture()
        defer { f.remove() }
        let image = f.root.appending(path: "simruntime.dmg")
        let link = f.root.appending(path: "link.dmg")
        try f.write(image)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: image)
        for os in ["ios", "android", "harmony"] {
            #expect(f.config.importImage(platform: os, path: link.path, execute: true).exitCode == 5)
            #expect(f.config.provision(platform: os, channel: "nightly").exitCode == 2)
            #expect(f.config.provision(platform: os, fromLan: "unused").exitCode == 2)
            var poor = f.config
            poor.availableBytes = { 16 << 30 }
            #expect(poor.provision(platform: os, execute: true, activeHeavyClones: 1).source == "disk-gate")
        }
        #expect(f.commands.calls.isEmpty)
    }

    @Test("Scan ignores symlinks, unfinished browser files and incompatible builds")
    func scan() throws {
        let f = Fixture()
        defer { f.remove() }
        let keep = ["deveco-studio-6.1-mac-aarch64.dmg", "devecostudio-v6.zip", "commandline-tools-6.zip", "system-image-phone.zip"]
        for file in keep + ["devecostudio-x86.dmg", "commandline-tools-linux.zip", "devecostudio-x.dmg.crdownload", "Other.zip"] {
            try f.write(f.downloads.appending(path: file))
        }
        try FileManager.default.createSymbolicLink(at: f.downloads.appending(path: "devecostudio-link.dmg"),
                                                    withDestinationURL: f.downloads.appending(path: keep[0]))
        #expect(Set(HarmonyDownloads.scan(f.downloads).map(\.lastPathComponent)) == Set(keep))
    }

    #if !FABER_APP_STORE
    @Test("The native FSEvents watcher resumes on a completed download in an isolated directory")
    func watchDownloads() throws {
        let f = Fixture()
        defer { f.remove() }
        try FileManager.default.createDirectory(at: f.downloads, withIntermediateDirectories: true)
        let target = f.downloads.appending(path: "devecostudio-6.1-arm64.zip")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            try? Data([1, 2, 3]).write(to: target, options: .atomic)
        }
        let found = try HarmonyDownloads.wait(f.downloads, seconds: 6)
        #expect(found.map { $0.resolvingSymlinksInPath() } == [target.resolvingSymlinksInPath()])
    }

    @Test("The image watcher waits for the digest even when a ZIP already exists")
    func watchImageDigest() throws {
        let f = Fixture()
        defer { f.remove() }
        let zip = f.downloads.appending(path: "system-image-arm64.zip")
        let checksum = URL(fileURLWithPath: zip.path + ".sha256")
        try f.write(zip)
        try f.write(f.downloads.appending(path: "devecostudio-mac-arm64.dmg"))
        #expect(!HarmonyDownloads.hasChecksum(zip))
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.25) {
            try? Data(repeating: 97, count: 64).write(to: checksum, options: .atomic)
        }
        let found = try HarmonyDownloads.wait(f.downloads, seconds: 7, imageOnly: true)
        #expect(HarmonyDownloads.hasChecksum(zip))
        #expect(found.map { $0.resolvingSymlinksInPath() } == [zip.resolvingSymlinksInPath()])
    }

    @Test("A real verified image ZIP is staged, extracted, registered and cleaned up")
    func importHarmonyZip() throws {
        let f = Fixture()
        defer { f.remove() }
        try f.makeApp(f.app)
        let content = f.root.appending(path: "zip-input")
        try f.makeHarmonyImage(content.appending(path: "system-image"))
        let archive = f.root.appending(path: "system-image-phone-arm.zip")
        let runner = ProcessCommandExecutor()
        try runner.executeChecked(.init(executable: "/usr/bin/ditto", arguments: ["-c", "-k", content.path, archive.path]))
        var config = f.config
        config.mobile.expectedSHA256 = try TargetProvisioner.sha256File(archive)
        f.commands.run = { spec in
            if spec.executable == "/usr/bin/tar" { return try runner.execute(spec) }
            return .init(exitCode: 0, stdoutString: spec.arguments == ["-help"] ? "-list -start -create" : "")
        }
        let result = config.importImage(platform: "harmony", path: archive.path, execute: true)
        #expect(result.ok)
        #expect(result.steps.contains { $0.id == "sha256" })
        #expect(result.steps.contains { $0.id == "extract" })
        let items = try FileManager.default.contentsOfDirectory(atPath: f.sdk.path)
        #expect(items == ["system-image"])
        let installed = f.sdk.appending(path: "system-image/HarmonyOS-5.0.5/phone_arm/system.img")
        #expect(FileManager.default.fileExists(atPath: installed.path))
        let retry = config.importImage(platform: "harmony", path: archive.path, execute: true)
        #expect(retry.ok && retry.steps.contains { $0.id == "image-reuse" })
        try f.write(installed, "different local image")
        let conflict = config.importImage(platform: "harmony", path: archive.path, execute: true)
        #expect(conflict.exitCode == 5, "Unexpected import outcome: \(conflict.remediation ?? conflict.status)")
        #expect(conflict.remediation?.contains("Refusing to overwrite") == true)
        #expect(try String(contentsOf: installed, encoding: .utf8) == "different local image")
    }

    @Test("Only a successful disposable canary can replace an installation record")
    func ios() throws {
        let f = Fixture()
        defer { f.remove() }
        let runtime = f.root.appending(path: "iOS.simruntime")
        let runner = f.root.appending(path: "WebDriverAgentRunner.xctestrun")
        let input = f.root.appending(path: "runtime.dmg")
        try f.write(input)
        try f.write(runner)
        try f.write(runtime.appending(path: "Contents/Info.plist"))
        let udid = UUID().uuidString
        let runtimeID = "com.apple.CoreSimulator.SimRuntime.iOS-26-0"
        f.commands.run = { spec in
            let text = switch spec.arguments {
            case ["simctl", "list", "-j"]:
                #"{"runtimes":[{"identifier":"\#(runtimeID)","version":"26.0","isAvailable":true,"bundlePath":"\#(runtime.path)","supportedDeviceTypes":[{"identifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"}]}],"devices":{}}"#
            case ["--find", "simctl"]: "/usr/bin/simctl"
            default: udid
            }
            return .init(exitCode: 0, stdoutString: text)
        }
        var config = f.config
        config.mobile.wdaAgent = runner.path
        let result = config.importImage(platform: "ios", path: input.path, execute: true)
        #expect(result.status == "imported")
        #expect(result.sha256 == String(repeating: "b", count: 64))
        let previous = try MobileTargetInstallation.load(root: f.vms, platform: .ios)
        #expect(previous.phone == udid && previous.runtimeID == runtimeID)
        #expect(f.commands.calls.contains { $0.arguments.contains("com.apple.CoreSimulator.SimDeviceType.iPhone-Duo") })
        config.mobile.verify = { _ in (5, nil, "Unavailable MJPEG") }
        let refused = config.provision(platform: "ios", name: "other", execute: true)
        #expect(refused.exitCode == 5 && refused.remediation == "Unavailable MJPEG")
        #expect(try MobileTargetInstallation.load(root: f.vms, platform: .ios) == previous)
        #expect(f.commands.calls.first?.arguments == ["simctl", "runtime", "add", input.path])
    }

    @Test("Missing WDA verifies pinned bytes before extraction and reuses the installed iOS runtime")
    func untrustedWDA() throws {
        let f = Fixture()
        defer { f.remove() }
        let runtime = f.root.appending(path: "iOS.simruntime")
        try f.write(runtime.appending(path: "Contents/Info.plist"))
        f.commands.run = { spec in
            if spec.arguments == ["simctl", "list", "-j"] {
                let inventory = #"{"runtimes":[{"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-26-0","version":"26.0","isAvailable":true,"bundlePath":"\#(runtime.path)"}],"devices":{}}"#
                return .init(exitCode: 0, stdoutString: inventory)
            }
            if spec.arguments == ["--find", "simctl"] { return .init(exitCode: 0, stdoutString: "/usr/bin/simctl") }
            if spec.arguments == ["-version"] { return .init(exitCode: 0, stdoutString: "Xcode 27.1\nBuild version 18B1") }
            if spec.executable == "/usr/bin/curl", let index = spec.arguments.firstIndex(of: "-o") {
                try f.write(URL(fileURLWithPath: spec.arguments[index + 1]), "untrusted archive")
            }
            return .init(exitCode: 0)
        }
        var config = f.config
        config.mobile.wdaAgent = nil
        let result = config.provision(platform: "ios", execute: true)
        #expect(result.exitCode == 5)
        #expect(result.steps.last?.id == "wda-sha256")
        #expect(!f.commands.calls.contains { $0.arguments.contains("-downloadPlatform") })
        #expect(f.commands.calls.last?.arguments.last == ManagedWebDriverAgent.source)
        #expect(!f.commands.calls.contains { $0.arguments.contains("build-for-testing") || $0.executable == "/usr/bin/tar" })
    }

    @Test("Managed WDA builds only the Simulator scheme, rejects external actions and checks the generated plan")
    func managedWDABuild() throws {
        let f = Fixture()
        defer { f.remove() }
        let archive = f.root.appending(path: "source.tgz")
        let stage = f.root.appending(path: "stage")
        let output = f.root.appending(path: "derived")
        let scheme = stage.appending(path: ManagedWebDriverAgent.schemePath)
        try f.write(stage.appending(path: ManagedWebDriverAgent.project + "/project.pbxproj"), "WebDriverAgentRunner.xctest")
        try f.write(scheme, "WebDriverAgentRunner.xctest PostActions")
        let run = MobileProvisioning(f.config, .ios, "testphone", "stable", execute: true)
        #expect(throws: MobileProvisioning.Failure.self) {
            try run.buildWebDriverAgent(verifiedArchive: archive, stage: stage, output: output)
        }
        #expect(f.commands.calls.count == 1 && f.commands.calls[0].executable == "/usr/bin/tar")
        #expect(!f.commands.calls[0].arguments.contains { $0.contains("Scripts") || $0.contains("WebDriverAgentRunner.xcscheme") })
        try f.write(scheme, "WebDriverAgentRunner.xctest")
        f.commands.run = { spec in
            if spec.arguments.contains("build-for-testing") {
                let plan = output.appending(path: "Build/Products/WebDriverAgentRunner-nodebug_iphonesimulator27.1-arm64-x86_64.xctestrun")
                let bytes = try PropertyListSerialization.data(fromPropertyList: ["TestBundlePath": "__TESTHOST__/PlugIns/WebDriverAgentRunner.xctest"], format: .xml, options: 0)
                try f.write(plan, String(decoding: bytes, as: UTF8.self))
            }
            return .init(exitCode: 0)
        }
        let plan = try run.buildWebDriverAgent(verifiedArchive: archive, stage: stage, output: output)
        #expect(plan.pathExtension == "xctestrun")
        let build = try #require(f.commands.calls.last)
        #expect(build.arguments.contains("CODE_SIGNING_ALLOWED=NO"))
        #expect(build.arguments.contains("generic/platform=iOS Simulator"))
        #expect(build.arguments.contains("WebDriverAgentRunner-nodebug"))
        #expect(build.arguments.contains("-disableAutomaticPackageResolution"))
        #expect(!build.arguments.contains("test-without-building"))
    }

    @Test("Android selects an advertised foldable and never overwrites a mismatched AVD",
          arguments: ["pixel_fold", "7.6in Foldable"])
    func android(foldable: String) throws {
        let f = Fixture()
        defer { f.remove() }
        let relative = "system-images/android-36/google_apis/arm64-v8a"
        let image = f.android.appending(path: relative)
        let avds = f.root.appending(path: ".android/avd")
        try f.write(image.appending(path: "source.properties"), "AndroidVersion.ApiLevel=36\nSystemImage.TagId=google_apis\nSystemImage.Abi=arm64-v8a")
        try f.write(image.appending(path: "system.img"))
        for (name, profile) in [("faber-android", "pixel_7"), ("faber-android-fold", foldable)] {
            try f.write(avds.appending(path: "\(name).avd/config.ini"), "abi.type=arm64-v8a\nhw.device.name=\(profile)\nimage.sysdir.1=\(relative)/")
        }
        f.commands.run = { spec in
            let out = switch spec.arguments {
            case ["list", "device"]: "id: 31 or \"pixel_7\"\nid: 62 or \"\(foldable)\""
            case ["scrcpy"]: "/opt/homebrew/bin/scrcpy"
            case ["ffmpeg"]: "/opt/homebrew/bin/ffmpeg"
            default: ""
            }
            return .init(exitCode: 0, stdoutString: out)
        }
        let result = f.config.provision(platform: "android", execute: true)
        #expect(result.ok)
        #expect(f.commands.calls.filter { $0.arguments.contains("create") }.count == 2)
        #expect(f.commands.calls.contains { $0.arguments.last == foldable })
        #expect(f.commands.calls.allSatisfy { !$0.arguments.contains("--force") })
        #expect(try MobileTargetInstallation.load(root: f.vms, platform: .android).foldable == "faber-android-fold")
        for tool in ["emulator/emulator", "platform-tools/adb"] {
            let file = f.android.appending(path: tool)
            try f.write(file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        f.commands.calls.removeAll()
        f.commands.run = { spec in
            let output = spec.arguments == ["-list-avds"] ? "faber-android\nfaber-android-fold" : "/opt/homebrew/bin/\(spec.arguments[0])"
            return .init(exitCode: 0, stdoutString: output)
        }
        #expect(f.config.provision(platform: "android", execute: true).ok)
        #expect(!f.commands.calls.contains { $0.executable.hasSuffix("manager") })
        try f.write(avds.appending(path: "faber-android-fold.avd/config.ini"), "abi.type=x86")
        #expect(f.config.importImage(platform: "android", path: image.path, execute: true).exitCode == 5)
        try f.write(image.appending(path: "source.properties"), "SystemImage.Abi=x86")
        #expect(f.config.provision(platform: "android", execute: true).exitCode == 5)
    }

    @Test("Harmony verifies the installed DevEco app, finds the matching image and seeds both profiles")
    func localHarmony() throws {
        let f = Fixture()
        defer { f.remove() }
        try f.makeApp(f.app)
        try f.makeHarmonyImage(f.sdk.appending(path: "system-image"))
        f.commands.run = { spec in
            .init(exitCode: 0, stdoutString: spec.arguments == ["-help"] ? "-list -start -create" : "")
        }
        let result = f.config.provision(platform: "harmony", execute: true)
        #expect(result.ok && result.source == "local")
        #expect(f.commands.calls.first?.executable == "/usr/bin/codesign")
        #expect(!f.commands.calls.contains { $0.executable == "/usr/bin/open" })
        #expect(f.commands.calls.filter { $0.arguments.contains("-create") }.count == 2)
        #expect(f.commands.calls.contains { $0.arguments.contains("foldable") })
        let selected = try MobileTargetInstallation.load(root: f.vms, platform: .harmony)
        #expect(selected.runtimeID == "HarmonyOS 5.0.5(17)")
        #expect(selected.sdkVersion == "api-17")
        let validHVDPattern = /^[A-Za-z0-9_]+$/
        #expect(selected.phone.wholeMatch(of: validHVDPattern) != nil)
        #expect(selected.foldable?.wholeMatch(of: validHVDPattern) != nil)
        #expect(selected.phone == "faber_harmony")
        #expect(selected.foldable == "faber_harmony_fold")
        let createdNames = f.commands.calls.compactMap { call -> String? in
            guard let idx = call.arguments.firstIndex(of: "-create"), call.arguments.indices.contains(idx + 1) else { return nil }
            return call.arguments[idx + 1]
        }
        #expect(createdNames == ["faber_harmony", "faber_harmony_fold"])
        #expect(createdNames.allSatisfy { $0.wholeMatch(of: validHVDPattern) != nil })
        f.commands.run = { _ in .init(exitCode: 0, stdoutString: "Unknown option") }
        #expect(f.config.provision(platform: "harmony", execute: true).exitCode == 5)
    }

    @Test("Harmony prefers installed API 17 (HarmonyOS-5.0.5), else highest API 13-24, rejecting out-of-range images")
    func harmonyAPIRangeSelection() throws {
        // 1. Both API 15 and API 17 installed -> prefers API 17 (HarmonyOS-5.0.5)
        do {
            let f = Fixture()
            defer { f.remove() }
            try f.makeApp(f.app)
            try f.makeHarmonyImage(f.sdk.appending(path: "system-image"), osFolder: "HarmonyOS-5.0.3", apiVersion: "15")
            try f.makeHarmonyImage(f.sdk.appending(path: "system-image"), osFolder: "HarmonyOS-5.0.5", apiVersion: "17")
            f.commands.run = { spec in
                .init(exitCode: 0, stdoutString: spec.arguments == ["-help"] ? "-list -start -create" : "")
            }
            let result = f.config.provision(platform: "harmony", execute: true)
            #expect(result.ok)
            let selected = try MobileTargetInstallation.load(root: f.vms, platform: .harmony)
            #expect(selected.runtimeID == "HarmonyOS 5.0.5(17)")
            #expect(selected.sdkVersion == "api-17")
        }

        // 2. API 15 and API 21 installed without API 17 -> selects highest compatible API (21)
        do {
            let f = Fixture()
            defer { f.remove() }
            try f.makeApp(f.app)
            try f.makeHarmonyImage(f.sdk.appending(path: "system-image"), osFolder: "HarmonyOS-5.0.3", apiVersion: "15")
            try f.makeHarmonyImage(f.sdk.appending(path: "system-image"), osFolder: "HarmonyOS-6.0.1", apiVersion: "21")
            f.commands.run = { spec in
                .init(exitCode: 0, stdoutString: spec.arguments == ["-help"] ? "-list -start -create" : "")
            }
            let result = f.config.provision(platform: "harmony", execute: true)
            #expect(result.ok)
            let selected = try MobileTargetInstallation.load(root: f.vms, platform: .harmony)
            #expect(selected.runtimeID == "HarmonyOS 6.0.1(21)")
            #expect(selected.sdkVersion == "api-21")
        }

        // 3. Only unsupported API 12 and API 25 installed -> rejected, prompts portal
        do {
            let f = Fixture()
            defer { f.remove() }
            try f.makeApp(f.app)
            try f.makeHarmonyImage(f.sdk.appending(path: "system-image"), osFolder: "HarmonyOS-5.0.0", apiVersion: "12")
            try f.makeHarmonyImage(f.sdk.appending(path: "system-image"), osFolder: "HarmonyOS-7.0.0", apiVersion: "25")
            f.commands.run = { spec in
                .init(exitCode: 0, stdoutString: spec.arguments == ["-help"] ? "-list -start -create" : "[]")
            }
            let result = f.config.provision(platform: "harmony", execute: true)
            #expect(result.exitCode == 3)
            #expect(result.remediation?.contains("API 13-24") == true)
        }
    }

    @Test("An absent supported image prompts the official portal without substituting out-of-range APIs")
    func missingHarmonyImage() throws {
        let f = Fixture()
        defer { f.remove() }
        try f.makeApp(f.app)
        f.commands.run = { spec in
            let text = spec.arguments == ["-help"] ? "-list -start -create" : "HarmonyOS 6.0.1(21)"
            return .init(exitCode: 0, stdoutString: text)
        }
        var config = f.config
        config.mobile.waitForDownload = { _, _, imageOnly in
            #expect(imageOnly)
            return []
        }
        let result = config.provision(platform: "harmony", execute: true)
        #expect(result.exitCode == 3)
        #expect(f.commands.calls.last?.arguments == [HarmonyDownloads.portal])
        #expect(!f.commands.calls.contains { $0.arguments.contains("-install") || $0.arguments.contains("-create") })
        #expect(result.remediation?.contains("API 13-24") == true)
    }

    @Test("DevEco catalog selects preferred API 17 release phone image over betas, tablets, and other APIs")
    func harmonyCatalog() throws {
        let f = Fixture()
        defer { f.remove() }
        try f.makeApp(f.app)
        f.commands.run = { spec in
            if spec.arguments.first == "-imageList" {
                let catalog = """
                [
                  {"deviceType":"phone","osVersion":"HarmonyOS 5.0.5(17) Beta1","releaseType":"Beta"},
                  {"deviceType":"tablet","osVersion":"HarmonyOS 5.0.5(17)","releaseType":"Release"},
                  {"deviceType":"phone","osVersion":"HarmonyOS 5.0.0(12)","releaseType":"Release"},
                  {"deviceType":"phone","osVersion":"HarmonyOS 5.0.3(15)","releaseType":"Release"},
                  {"deviceType":"phone","osVersion":"HarmonyOS 5.0.5(17)","releaseType":"Release"}
                ]
                """
                return .init(exitCode: 0, stdoutString: catalog)
            }
            if spec.arguments.first == "-install" {
                #expect(spec.arguments == ["-install", "-deviceType", "phone", "-osVersion", "HarmonyOS 5.0.5(17)", "-imageRoot", f.sdk.path])
                try f.makeHarmonyImage(f.sdk.appending(path: "system-image"))
            }
            return .init(exitCode: 0, stdoutString: spec.arguments == ["-help"] ? "-list -start -create" : "")
        }
        #expect(f.config.provision(platform: "harmony", execute: true).ok)
        #expect(!f.commands.calls.contains { $0.executable == "/usr/bin/open" })
    }

    @Test("Image imports reject redirected companion files before touching the SDK")
    func companionSymlink() throws {
        let f = Fixture()
        defer { f.remove() }
        let image = f.root.appending(path: "user-image")
        try f.write(image.appending(path: "source.properties"), "AndroidVersion.ApiLevel=36\nSystemImage.TagId=google_apis\nSystemImage.Abi=arm64-v8a")
        try f.write(image.appending(path: "system.img"))
        try FileManager.default.createSymbolicLink(at: image.appending(path: "ramdisk.img"), withDestinationURL: f.root)
        let receipt = f.config.importImage(platform: "android", path: image.path, execute: true)
        #expect(receipt.exitCode == 5)
        #expect(!FileManager.default.fileExists(atPath: f.android.path))
        #expect(f.commands.calls.isEmpty)
    }

    @Test("A completed portal download is mounted read-only and detached even on rejected signature")
    func portal() throws {
        let f = Fixture()
        defer { f.remove() }
        var config = f.config
        let archive = f.downloads.appending(path: "devecostudio-arm64.dmg")
        config.mobile.waitForDownload = { directory, _, _ in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data([1,2,3]).write(to: archive)
            return [archive]
        }
        f.commands.run = { spec in
            if spec.arguments.first == "attach", let mount = spec.arguments.dropLast().last {
                try f.makeApp(URL(fileURLWithPath: mount).appending(path: "DevEco-Studio.app"))
            }
            return .init(exitCode: spec.executable == "/usr/bin/codesign" ? 1 : 0)
        }
        let receipt = config.provision(platform: "harmony", execute: true)
        #expect(receipt.exitCode == 5)
        #expect(f.commands.calls.first?.arguments == [HarmonyDownloads.portal])
        #expect(f.commands.calls.contains { $0.arguments.contains("-readonly") })
        #expect(f.commands.calls.last?.arguments.first == "detach")
        #expect(!f.commands.calls.contains { $0.arguments == ["-help"] })
    }

    @Test("Unsigned image ZIP imports need a matching published checksum before extraction")
    func zipDigest() throws {
        let f = Fixture()
        defer { f.remove() }
        let archive = f.root.appending(path: "arm64.zip")
        try f.write(archive)
        var config = f.config
        config.mobile.expectedSHA256 = String(repeating: "0", count: 64)
        #expect(config.importImage(platform: "android", path: archive.path, execute: true).exitCode == 5)
        #expect(f.commands.calls.isEmpty)
    }
    #endif
}
