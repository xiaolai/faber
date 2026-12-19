import FaberRust
import Foundation

extension MobileProvisioning {
    private static let supportedAPIRange: ClosedRange<Int> = 13...24
    private var sdk: URL { options.home.appending(path: "Library/Huawei/Sdk") }
    private var api: String { String(version.dropFirst("api-".count)) }
    private var preferredAPI: Int { Int(api) ?? 17 }
    private var guidance: String {
        "Download DevEco Studio 6.1+ for macOS ARM64 and a HarmonyOS NEXT API \(Self.supportedAPIRange.lowerBound)-\(Self.supportedAPIRange.upperBound) (default API \(preferredAPI)) ARM phone image from \(HarmonyDownloads.portal). Resume with faber target import harmony <path>."
    }

    private struct HuaweiTools {
        let emulator, hdc: URL
        let app: URL?
    }

    private func locateTools(in location: URL) -> HuaweiTools? {
        let app = location.pathExtension.lowercased() == "app"
        let contents = app ? location.appending(path: "Contents") : location
        let emulator = contents.appending(path: app ? "tools/emulator/Emulator" : "emulator/Emulator")
        let paths = ["sdk/default/openharmony/toolchains/hdc", "sdk/default/hms/toolchains/hdc",
                     "toolchains/hdc", "openharmony/toolchains/hdc", "hdc"]
        guard regular(emulator), let hdc = paths.map({ contents.appending(path: $0) }).first(where: regular) else { return nil }
        return HuaweiTools(emulator: emulator, hdc: hdc, app: app ? location : nil)
    }

    private func packageVersion(_ tools: HuaweiTools) -> String? {
        let json = tools.emulator.deletingLastPathComponent().appending(path: "sdk-pkg.json")
        return (try? Data(contentsOf: json)).flatMap(HarmonyOSLiveAdapter.parseEmulatorSDKPackageVersion)
    }

    private func verifyTools(_ tools: HuaweiTools) throws {
        // A checksum downloaded beside an installer cannot establish publisher
        // identity. Validate Huawei's Developer ID before running any new tool.
        let requirement = "=anchor apple generic and certificate leaf[subject.OU] = \"TZEA3TN37Q\""
        let binaries: [URL]
        if faber_provision_harmony_verify_v1(tools.app != nil) == 1, let app = tools.app {
            binaries = [app]
        } else {
            binaries = [tools.emulator, tools.hdc]
        }
        for binary in binaries {
            try command("huawei-signature", "Verify Huawei Developer ID.", "/usr/bin/codesign",
                        ["--verify", "--deep", "--strict", "-R", requirement, binary.path],
                        remedy: "The selected DevEco tools failed Huawei signature validation.", failureCode: 5)
        }
        try command("huawei-arm", "Verify the ARM64 emulator slice.", "/usr/bin/lipo", ["-verify_arch", "arm64", tools.emulator.path],
                    remedy: "DevEco Emulator requires the Apple silicon build.", failureCode: 5)
    }

    private func localTools() -> HuaweiTools? {
        let installed = children(options.applications).filter {
            $0.lastPathComponent.lowercased().hasPrefix("deveco-studio") && $0.pathExtension == "app"
        }
        return (installed + [sdk] + children(sdk)).compactMap(locateTools).first { tools in
            guard let version = packageVersion(tools) else { return true }
            return HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: nil, sdkPackageVersion: version)
        }
    }

    private func installTools(_ archive: URL) throws -> HuaweiTools {
        func install(from stage: URL) throws -> HuaweiTools {
            let roots = [stage] + children(stage)
            guard let candidate = roots.first(where: { locateTools(in: $0) != nil }) else { throw Failure(5, guidance) }
            let app = candidate.pathExtension.lowercased() == "app"
            let parent = app ? options.applications : sdk
            let name = app ? "DevEco-Studio" : "commandline-tools"
            let suffix = app ? ".app" : ""
            let digest = try TargetProvisioner.sha256File(archive)
            let target = parent.appending(path: "\(name)-\(digest.prefix(12))\(suffix)")
            if let existing = locateTools(in: target) { try verifyTools(existing); return existing }
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let copy = parent.appending(path: ".faber-\(UUID().uuidString)\(suffix)")
            defer { try? fm.removeItem(at: copy) }
            try fm.copyItem(at: candidate, to: copy)
            guard let tools = locateTools(in: copy) else { throw Failure(5, guidance) }
            try verifyTools(tools)
            try fm.moveItem(at: copy, to: target)
            guard let result = locateTools(in: target) else { throw Failure(3, guidance) }
            step("deveco-register", "Installed the signed DevEco package side by side.", target.path)
            return result
        }
        if archive.pathExtension.lowercased() == "zip" {
            return try unpack(archive, under: directory, signedTools: true, then: install)
        }
        try checkDigest(archive, required: false)
        try command("dmg-check", "Verify the DevEco disk image.", "/usr/bin/hdiutil", ["verify", archive.path], failureCode: 5)
        let mount = directory.appending(path: ".deveco-\(UUID().uuidString)")
        try command("dmg-attach", "Mount the disk image read-only.", "/usr/bin/hdiutil",
                    ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, archive.path])
        let result = Result { try install(from: mount) }
        try command("dmg-detach", "Detach the temporary volume.", "/usr/bin/hdiutil", ["detach", mount.path])
        return try result.get()
    }

    private struct HuaweiImage {
        let system: URL
        let osVersion: String
        let apiLevel: Int
    }

    private func image(in root: URL) -> HuaweiImage? {
        var candidates: [HuaweiImage] = []
        for os in children(root) where os.lastPathComponent.wholeMatch(of: /HarmonyOS-[0-9]+(\.[0-9]+){1,3}/) != nil {
            for phone in children(os) where ProvisionText.harmonyPhone.accepts(phone.lastPathComponent) {
                let system = phone.appending(path: "system.img")
                let info = phone.appending(path: "info.json")
                guard regular(system), regular(info), let bytes = try? Data(contentsOf: info),
                      let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      let value = json["apiVersion"],
                      let apiLevel = Int(String(describing: value)),
                      faber_provision_harmony_api_v1(apiLevel),
                      let abi = json["abi"] as? String, ProvisionText.harmonyABI.accepts(abi) else { continue }
                let label = os.lastPathComponent.replacingOccurrences(of: "-", with: " ")
                candidates.append(HuaweiImage(system: system, osVersion: "\(label)(\(apiLevel))", apiLevel: apiLevel))
            }
        }
        guard !candidates.isEmpty else { return nil }
        return candidates.max { lhs, rhs in
            faber_provision_harmony_less_v1(lhs.apiLevel, rhs.apiLevel, preferredAPI,
                lhs.osVersion.localizedStandardCompare(rhs.osVersion) == .orderedAscending)
        }
    }

    private func installImage(_ zip: URL) throws -> HuaweiImage {
        try unpack(zip, under: sdk) { stage in
            guard let selected = image(in: stage.appending(path: "system-image")) ?? image(in: stage) else {
                throw Failure(5, guidance)
            }
            let phone = selected.system.deletingLastPathComponent()
            let slot = sdk.appending(path: "system-image").appending(path: phone.deletingLastPathComponent().lastPathComponent)
            let target = slot.appending(path: phone.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                try validateImageTree(target)
                guard fm.contentsEqual(atPath: phone.path, andPath: target.path) else {
                    throw Failure(5, "Refusing to overwrite an existing HarmonyOS image. Use faber target provision harmony to check it.")
                }
                step("image-reuse", "The installed image already matches the import.", target.path)
            } else {
                try fm.createDirectory(at: slot, withIntermediateDirectories: true)
                try fm.moveItem(at: phone, to: target)
                step("image-register", "Registered the ARM API \(selected.apiLevel) image.", target.path)
            }
            return HuaweiImage(system: target.appending(path: "system.img"), osVersion: selected.osVersion, apiLevel: selected.apiLevel)
        }
    }

    private func portal(imageOnly: Bool) throws -> [URL] {
        let action = faber_provision_harmony_portal_v1(path != nil, execute)
        if action == 1 || action == 2 {
            if action == 1 { throw Failure(3, guidance) }
            step("missing-package", guidance)
            return []
        }
        source = "portal"
        if execute {
            let expected = imageOnly ? "system-image ZIP with its .sha256 checksum" : "DevEco installer"
            options.progress?(guidance + " Watching Downloads for a completed \(expected).")
        }
        if !steps.contains(where: { $0.id == "portal" }) {
            try command("portal", "Open the official DevEco portal for user sign-in.", "/usr/bin/open", [HarmonyDownloads.portal])
        }
        step("fsevents", "Watch Downloads using FSEvents. \(guidance)")
        guard action == 3 else { return [] }
        let packages = try options.waitForDownload(owner.downloadsDirectory, options.watchSeconds, imageOnly)
        guard !packages.isEmpty else { throw Failure(3, guidance) }
        return packages
    }

    private struct CatalogImage: Decodable {
        let deviceType, osVersion, releaseType: String
    }

    private func acquireImage(_ tools: HuaweiTools, downloads: [URL]) throws -> HuaweiImage {
        // The installer and the image may finish in either order.
        let candidates = downloads + HarmonyDownloads.scan(owner.downloadsDirectory)
        if let zip = candidates.first(where: {
            faber_provision_harmony_candidate_v1(HarmonyDownloads.kind($0) == .image, $0 == input, HarmonyDownloads.hasChecksum($0))
        }) {
            return try installImage(zip)
        }
        // Accept only a released phone image in the supported DevEco 6.1+ API range
        // from the SDK's JSON inventory. A label in prose, a beta or a tablet is not evidence.
        let catalog = try? command("image-list", "Find a supported API image in DevEco's image catalog.", tools.emulator.path,
                                   ["-imageList", "-deviceType", "phone"], remedy: guidance)
        let records = catalog.flatMap { try? JSONDecoder().decode([CatalogImage].self, from: Data($0.utf8)) }
        let matchingCatalog: [(osVersion: String, apiLevel: Int)] = (records ?? []).compactMap { record in
            guard record.deviceType.lowercased() == "phone",
                  record.releaseType.lowercased() == "release",
                  let match = record.osVersion.wholeMatch(of: /HarmonyOS [0-9]+(?:\.[0-9]+){1,3}\(([0-9]+)\)/),
                  let level = Int(match.1),
                  faber_provision_harmony_api_v1(level) else { return nil }
            return (record.osVersion, level)
        }
        let chosen = matchingCatalog.first(where: { $0.apiLevel == preferredAPI })
            ?? matchingCatalog.max(by: { lhs, rhs in
                if lhs.apiLevel != rhs.apiLevel { return lhs.apiLevel < rhs.apiLevel }
                return lhs.osVersion.localizedStandardCompare(rhs.osVersion) == .orderedAscending
            })
        let label = chosen?.osVersion
        let reason: String
        if let label {
            if (try? command("image-install", "Install the supported phone image.", tools.emulator.path,
                ["-install", "-deviceType", "phone", "-osVersion", label, "-imageRoot", sdk.path], remedy: guidance)) != nil,
               let installed = image(in: sdk.appending(path: "system-image")), installed.osVersion == label {
                return installed
            }
            reason = "DevEco did not install the \(label) ARM phone image."
        } else {
            reason = "DevEco did not offer a stable API \(Self.supportedAPIRange.lowerBound)-\(Self.supportedAPIRange.upperBound) phone image."
        }
        options.progress?(reason)
        let archive: URL
        do {
            guard let zip = try portal(imageOnly: true).first(where: { HarmonyDownloads.kind($0) == .image })
            else { throw Failure(3, guidance) }
            archive = zip
        } catch {
            throw Failure(3, "\(reason) Import its verified system-image ZIP with faber target import harmony <path> --sha256 <digest>.")
        }
        return try installImage(archive)
    }

    func harmony() throws -> MobileTargetInstallation? {
        let imageRoot = sdk.appending(path: "system-image")
        var selected = image(in: imageRoot)
        var tools = localTools()
        var downloads = HarmonyDownloads.scan(owner.downloadsDirectory)
        if let input {
            if input.hasDirectoryPath {
                guard let local = locateTools(in: input) else { throw Failure(5, guidance) }
                tools = local
            } else {
                guard let kind = HarmonyDownloads.kind(input) else { throw Failure(5, guidance) }
                if kind == .image { selected = nil } else { tools = nil }
                downloads = [input] + downloads.filter { $0 != input && HarmonyDownloads.kind($0) != kind }
            }
        }
        step("scan", "Inspect installed DevEco Studio, Huawei SDK and Downloads for ARM64 packages.")
        switch faber_provision_harmony_source_v1(tools != nil, downloads.contains { HarmonyDownloads.kind($0) != .image }, input != nil) {
        case 1: downloads = try portal(imageOnly: false)
        case 3: source = "local"
        case 4: source = "downloads"
        default: break // Explicit import retains its source.
        }
        if !execute {
            if tools == nil { step("deveco-unpack", "Validate Huawei's signature, mount DMG or extract ZIP and install DevEco Studio 6.1+ ARM64.") }
            step("cli-proof", "Require DevEco Studio 6.1+, -list, -start and -create.", "Emulator -help")
            if selected == nil { step("image-register", "Install an ARM64 HarmonyOS NEXT API \(Self.supportedAPIRange.lowerBound)-\(Self.supportedAPIRange.upperBound) (default API \(preferredAPI)) image.") }
        } else {
            if tools == nil, let archive = downloads.first(where: { HarmonyDownloads.kind($0) != .image }) {
                tools = try installTools(archive)
            }
            guard let tools else { throw Failure(3, guidance) }
            try verifyTools(tools)
            let help = try command("cli-proof", "Confirm headless DevEco 6.1+ CLI capabilities.", tools.emulator.path, ["-help"])
            guard faber_provision_harmony_cli_v1(
                HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: help, sdkPackageVersion: packageVersion(tools)),
                help.localizedCaseInsensitiveContains("-list"), help.localizedCaseInsensitiveContains("-start"),
                help.localizedCaseInsensitiveContains("-create")) else {
                throw Failure(5, guidance)
            }
            if selected == nil {
                selected = try acquireImage(tools, downloads: downloads)
            }
            guard selected != nil else { throw Failure(5, guidance) }
        }
        let label = selected?.osVersion ?? "HarmonyOS (API \(api))"
        let emulator = tools?.emulator.path ?? "Emulator"
        let list = try command("hvd-list", "List managed HarmonyOS emulators.", emulator, ["-list"])
        let names = Set(HarmonyOSLiveAdapter.emulatorNames(list))
        let phone = Self.sanitizeHVDName(name)
        let fold = Self.sanitizeHVDName(name + "_fold")
        for (device, type) in [(phone, "phone"), (fold, "foldable")] where !names.contains(device) {
            // Let this installed release select its own supported screen model.
            try command("hvd-create", "Create the \(type) emulator.", emulator,
                ["-create", device, "-deviceType", type, "-osVersion", label, "-imageRoot", sdk.path])
        }
        guard let tools, let selected, execute else { return nil }
        return .init(platform: .harmony, name: name, sdkVersion: "api-\(selected.apiLevel)", runtimeID: label, phone: phone,
            foldable: fold, sdkRoot: sdk.path, emulator: tools.emulator.path, hdc: tools.hdc.path,
            imageEvidence: selected.system.path, toolchain: tools.emulator.path, agent: tools.hdc.path)
    }

    /// DevEco Studio `Emulator -create` rejects hyphens (`-`) and other non-identifier characters
    /// with `Device create fail`. Restrict generated HVD names strictly to `[A-Za-z0-9_]`.
    static func sanitizeHVDName(_ raw: String) -> String {
        guard !raw.utf8.contains(0), let name = faber_provision_hvd_v1(raw) else { return "faber_harmony" }
        defer { faber_provision_release_v1(name) }
        return String(cString: name)
    }
}
