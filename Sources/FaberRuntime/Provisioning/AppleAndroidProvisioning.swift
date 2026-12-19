import FaberRust
import Foundation

extension MobileProvisioning {
    private struct SimulatorInventory: Decodable {
        struct Runtime: Decodable {
            let identifier, version: String
            let bundlePath: String?
            struct DeviceType: Decodable { let identifier: String }
            let supportedDeviceTypes: [DeviceType]?
            let isAvailable: Bool
        }
        struct Device: Decodable {
            let name, udid: String
            let isAvailable: Bool
        }
        let runtimes: [Runtime]
        let devices: [String: [Device]]
    }

    func ios() throws -> MobileTargetInstallation? {
        let runtimeID = "com.apple.CoreSimulator.SimRuntime.iOS-" + version.replacingOccurrences(of: ".", with: "-")
        let preferredType = "com.apple.CoreSimulator.SimDeviceType.iPhone-16"
        func inventory() throws -> SimulatorInventory? {
            let text = try command("simctl-list", "Check available Simulator runtimes and devices.", "xcrun", ["simctl", "list", "-j"])
            guard execute else { return nil }
            guard let result = try? JSONDecoder().decode(SimulatorInventory.self, from: Data(text.utf8)) else {
                throw Failure(3, "Cannot read the selected Xcode's Simulator inventory.")
            }
            return result
        }
        func matchesPin(_ runtime: SimulatorInventory.Runtime) -> Bool {
            faber_provision_ios_pin_v1(runtime.identifier == runtimeID, runtime.version == version, runtime.isAvailable)
        }
        var selection: SimulatorInventory?
        if let input {
            let ext = input.pathExtension.lowercased()
            let format = faber_provision_runtime_format_v1(true, regular(input), input.hasDirectoryPath,
                                                          ext == "dmg", ext == "exportedbundle")
            guard format != 0 else {
                throw Failure(5, "Import an Apple iOS \(version) Simulator runtime DMG or .exportedBundle.")
            }
            if format == 1 {
                try checkDigest(input, required: false)
                try command("simctl-import", "Import the Apple-signed runtime.", "xcrun", ["simctl", "runtime", "add", input.path])
            } else {
                try command("xcode-import", "Import the Apple-signed runtime.", "xcodebuild", ["-importPlatform", input.path])
            }
        } else {
            selection = try inventory()
            if selection?.runtimes.contains(where: matchesPin) != true {
                try command("ios-download", "Install pinned iOS \(version) if missing.", "xcodebuild",
                            ["-downloadPlatform", "iOS", "-buildVersion", version, "-architectureVariant", "arm64"])
                selection = nil
            }
        }
        if selection == nil && execute { selection = try inventory() }
        let simctl = try command("simctl", "Locate simctl.", "xcrun", ["--find", "simctl"])
        func create(_ type: String) throws -> String {
            try command("ios-create", "Create a supported managed iPhone if missing.", "xcrun", ["simctl", "create", name, type, runtimeID])
        }
        guard execute else {
            _ = try create(preferredType)
            step("wda", "Locate a Simulator runner or build pinned WebDriverAgent \(ManagedWebDriverAgent.version) after SHA-256 verification.",
                 "xcodebuild build-for-testing -scheme \(ManagedWebDriverAgent.scheme) -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO")
            return nil
        }
        guard let inventory = selection,
              let runtime = inventory.runtimes.first(where: matchesPin), let bundlePath = runtime.bundlePath,
              bundlePath.hasPrefix("/"), simctl.hasPrefix("/") else {
            throw Failure(5, "No available, matching iOS \(version) Simulator runtime in the selected Xcode.")
        }
        let evidence = URL(fileURLWithPath: bundlePath).appending(path: "Contents/Info.plist")
        guard regular(evidence) else { throw Failure(3, "The selected Simulator runtime has no readable manifest.") }
        let supported = runtime.supportedDeviceTypes?.map(\.identifier).filter {
            ProvisionText.phone.accepts($0) &&
            (try? RuntimeInputSanitizer.validateDeviceIdentifier($0)) != nil
        } ?? [preferredType]
        guard let type = supported.contains(preferredType) ? preferredType : supported.first else {
            throw Failure(5, "The installed iOS runtime has no supported iPhone device type.")
        }
        let products = options.home.appending(path: "Library/Developer/Xcode/DerivedData")
        let existing = options.wdaAgent.map { URL(fileURLWithPath: $0) } ?? children(products)
            .filter { $0.lastPathComponent.hasPrefix("WebDriverAgent-") }
            .compactMap { builtPlan(at: $0) }.first
        let runner = try existing ?? managedWebDriverAgent()
        guard regular(runner), runner.pathExtension == "xctestrun" || fm.isExecutableFile(atPath: runner.path) else {
            throw Failure(3, "Point FABER_WDA_AGENT at a Simulator .xctestrun or executable launcher.")
        }
        let matches = (inventory.devices[runtimeID] ?? []).filter { $0.name == name && $0.isAvailable }
        let action = faber_provision_sim_action_v1(!matches.isEmpty, matches.count > 1)
        guard action != 0 else { throw Failure(5, "Ambiguous Simulator name. Choose a unique --name.") }
        let phone = try action == 2 ? create(type) : (matches.first?.udid ?? "")
        guard UUID(uuidString: phone) != nil else { throw Failure(5, "simctl did not return a Simulator UDID.") }
        return .init(platform: .ios, name: name, sdkVersion: version, runtimeID: runtimeID, phone: phone,
            imageEvidence: evidence.path, toolchain: simctl, agent: runner.path)
    }

    private func properties(_ url: URL) -> [String: String] {
        guard regular(url), let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var result = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { result[String(pair[0]).trimmingCharacters(in: .whitespaces)] = String(pair[1]).trimmingCharacters(in: .whitespaces) }
        }
        return result
    }

    private func checkAndroidImage(_ folder: URL) throws {
        let metadata = properties(folder.appending(path: "source.properties"))
        guard faber_provision_android_image_v1(
            metadata["AndroidVersion.ApiLevel"] == version,
            ProvisionText.androidABI.accepts(metadata["SystemImage.Abi"] ?? ""),
            ProvisionText.androidTag.accepts(metadata["SystemImage.TagId"] ?? ""),
            regular(folder.appending(path: "system.img")))
        else { throw Failure(5, "Expected an Android API \(version) Google APIs arm64-v8a system image.") }
    }

    /// Older command-line tools ship a hinged generic foldable but no Pixel
    /// Fold. Use only an advertised profile and keep an existing supported AVD
    /// when the command-line tools later gain another device definition.
    private func ensureAndroidDevices(_ sdk: URL, emulator: URL, environment: [String: String],
                                      avds: URL, package: String, fold: String) throws {
        let manager = sdk.appending(path: "cmdline-tools/latest/bin/avdmanager").path
        let list = try command("avd-list", "List available AVDs.", emulator.path, ["-list-avds"], environment: environment)
        let names = Set(list.split(whereSeparator: \.isNewline).map(String.init))
        let devices = [(name, ["pixel_7"]), (fold, ["pixel_fold", "7.6in Foldable"])]
        var profiles = Set<String>()
        if devices.contains(where: { !names.contains($0.0) }) {
            let inventory = try command("avd-profiles", "Find available phone and hinged foldable profiles.",
                                        manager, ["list", "device"], environment: environment)
            profiles = Set(inventory.matches(of: /id:\s*[0-9]+\s+or\s+"([^"\r\n]+)"/).map { String($0.1) })
        }
        for (device, allowed) in devices {
            let action = faber_provision_mobile_device_v1(names.contains(device), execute,
                profiles.contains(allowed[0]), allowed.count > 1 && profiles.contains(allowed[1]))
            if action != 1 {
                guard allowed.indices.contains(Int(action) - 2) else {
                    throw Failure(5, "Install Android command-line tools with the \(allowed.joined(separator: " or ")) profile.")
                }
                let profile = allowed[Int(action) - 2]
                try command(device == fold ? "avd-fold" : "avd-phone", "Create \(profile) AVD if absent.", manager,
                    ["create", "avd", "--name", device, "--package", package, "--device", profile], environment: environment)
            }
            if execute {
                let config = properties(avds.appending(path: "\(device).avd/config.ini"))
                let relative = package.replacingOccurrences(of: ";", with: "/")
                guard faber_provision_android_device_v1(
                    config["image.sysdir.1"]?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == relative,
                    ProvisionText.androidABI.accepts(config["abi.type"] ?? ""),
                    config["hw.device.name"].map(allowed.contains) ?? false,
                    device != fold || config["hw.sensor.hinge"] != "no") else {
                    throw Failure(5, "AVD \(device) does not match the pinned ARM64 image and device profile. Choose another --name.")
                }
            }
        }
    }

    func android() throws -> MobileTargetInstallation? {
        let sdk = options.androidRoot.map { URL(fileURLWithPath: $0) } ?? options.home.appending(path: "Library/Android/sdk")
        let avds = options.avdHome.map { URL(fileURLWithPath: $0) } ?? options.home.appending(path: ".android/avd")
        let tools = sdk.appending(path: "cmdline-tools/latest/bin")
        let emulator = sdk.appending(path: "emulator/emulator")
        let package = "system-images;android-\(version);google_apis;arm64-v8a"
        let relative = package.replacingOccurrences(of: ";", with: "/")
        let image = sdk.appending(path: relative)
        let environment = ["ANDROID_HOME": sdk.path, "ANDROID_SDK_ROOT": sdk.path, "ANDROID_AVD_HOME": avds.path]
        if let input {
            guard input.hasDirectoryPath || (input.pathExtension.lowercased() == "zip" && regular(input)) else {
                throw Failure(5, "Import an Android ARM64 system image directory or ZIP.")
            }
            if execute {
                func register(_ folder: URL) throws {
                    try checkAndroidImage(folder)
                    if image.standardizedFileURL.path != folder.standardizedFileURL.path {
                        if fm.fileExists(atPath: image.path) {
                            try validateImageTree(image)
                            guard fm.contentsEqual(atPath: folder.path, andPath: image.path) else {
                                throw Failure(5, "A different image already occupies this SDK slot. Import the installed directory or use another SDK.")
                            }
                            step("image-reuse", "The installed image already matches the import.", image.path)
                            return
                        }
                        try fm.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
                        let stage = image.deletingLastPathComponent().appending(path: ".faber-\(UUID().uuidString)")
                        defer { try? fm.removeItem(at: stage) }
                        try fm.copyItem(at: folder, to: stage)
                        try validateImageTree(stage)
                        try checkAndroidImage(stage)
                        try fm.moveItem(at: stage, to: image)
                    }
                }
                if input.hasDirectoryPath {
                    try validateImageTree(input)
                    try register(input)
                } else {
                    try unpack(input, under: sdk) { root in
                        try register(regular(root.appending(path: "system.img")) ? root : root.appending(path: "arm64-v8a"))
                    }
                }
            }
            step("android-import", "Register the validated API \(version) ARM64 image.", image.path)
        } else if execute, fm.isExecutableFile(atPath: emulator.path),
                  fm.isExecutableFile(atPath: sdk.appending(path: "platform-tools/adb").path),
                  (try? checkAndroidImage(image)) != nil {
            step("android-local", "Reuse the installed emulator, platform tools and pinned Android image.")
        } else {
            try command("sdkmanager", "Install platform tools, emulator and the pinned ARM64 system image.",
                tools.appending(path: "sdkmanager").path,
                ["--sdk_root=\(sdk.path)", "platform-tools", "emulator", package], environment: environment,
                remedy: "Install Android command-line tools and review any missing SDK licenses, then retry.")
        }
        if execute { try checkAndroidImage(image) }
        let fold = name + "-fold"
        try ensureAndroidDevices(sdk, emulator: emulator, environment: environment, avds: avds, package: package, fold: fold)
        let scrcpy = try command("scrcpy", "Locate scrcpy for the disposable canary.", "/usr/bin/which", ["scrcpy"])
        let ffmpeg = try command("ffmpeg", "Locate the scrcpy stream decoder.", "/usr/bin/which", ["ffmpeg"])
        guard execute else { return nil }
        guard scrcpy.hasPrefix("/"), ffmpeg.hasPrefix("/") else { throw Failure(3, "Install scrcpy and ffmpeg.") }
        return .init(platform: .android, name: name, sdkVersion: version, runtimeID: package,
            phone: name, foldable: fold, sdkRoot: sdk.path, emulator: emulator.path, imageEvidence: image.appending(path: "system.img").path,
            toolchain: emulator.resolvingSymlinksInPath().path, agent: URL(fileURLWithPath: scrcpy).resolvingSymlinksInPath().path)
    }
}
