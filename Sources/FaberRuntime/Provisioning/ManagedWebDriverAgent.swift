import CryptoKit
import Foundation

/// The reviewed npm archive is a transport for the native Xcode sources only.
/// Its default scheme runs a shell post-action. Extract only the script-free
/// runner scheme. Do not install npm dependencies or invoke package lifecycle hooks.
enum ManagedWebDriverAgent {
    static let version = "17.3.2"
    static let source = "https://registry.npmjs.org/appium-webdriveragent/-/appium-webdriveragent-\(version).tgz"
    static let sha256 = "d4b458dd4797aa2242c6b0e97d47739ed9ab101d6c6a475f4ec1fb7f419e349f"
    static let scheme = "WebDriverAgentRunner-nodebug"
    static let project = "package/WebDriverAgent.xcodeproj"
    static let schemePath = project + "/xcshareddata/xcschemes/\(scheme).xcscheme"
    static let members = ["package/LICENSE", "package/Configurations", "package/PrivateHeaders", "package/WebDriverAgentLib",
                          "package/WebDriverAgentRunner", project + "/project.pbxproj", schemePath]
}

extension MobileProvisioning {
    func managedWebDriverAgent() throws -> URL {
        typealias WDA = ManagedWebDriverAgent
        let xcode = try command("wda-xcode", "Identify the selected Xcode.", "/usr/bin/xcodebuild", ["-version"])
        guard xcode.hasPrefix("Xcode "), xcode.contains("Build version ") else {
            throw Failure(3, "Select a full Xcode installation to build WebDriverAgent.")
        }
        let key = SHA256.hash(data: Data((WDA.sha256 + xcode).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let output = directory.appending(path: "wda-\(key)")
        if let plan = builtPlan(at: output) {
            step("wda-cached", "Use the managed WebDriverAgent \(WDA.version) build for this Xcode.")
            return plan
        }
        guard !fm.fileExists(atPath: output.path) else {
            throw Failure(5, "The managed WebDriverAgent build is incomplete. Move aside \(output.lastPathComponent) and retry.")
        }
        let stage = directory.appending(path: ".wda-\(UUID().uuidString)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        let archive = stage.appending(path: "source.tgz")
        try command("wda-download", "Fetch the pinned Appium WebDriverAgent \(WDA.version) sources.", "/usr/bin/curl",
            ["-q", "--fail", "--silent", "--show-error", "--max-time", "60", "--max-filesize", "8388608",
             "--proto", "=https", "-o", archive.path, WDA.source],
            remedy: "Cannot fetch the pinned WebDriverAgent archive. Check network access or configure FABER_WDA_AGENT.")
        guard regular(archive), try TargetProvisioner.sha256File(archive) == WDA.sha256 else {
            step("wda-sha256", "Verify the pinned source archive.", failed: true)
            throw Failure(5, "WebDriverAgent source integrity check failed. No Xcode project was opened.")
        }
        step("wda-sha256", "Verified the pinned WebDriverAgent source SHA-256.")
        return try buildWebDriverAgent(verifiedArchive: archive, stage: stage, output: output)
    }

    func buildWebDriverAgent(verifiedArchive: URL, stage: URL, output: URL) throws -> URL {
        typealias WDA = ManagedWebDriverAgent
        try command("wda-extract", "Extract the native sources and script-free runner scheme.", "/usr/bin/tar",
            ["-xkf", verifiedArchive.path, "--no-same-owner", "--no-same-permissions", "-C", stage.path] + WDA.members,
            failureCode: 5)
        let project = stage.appending(path: WDA.project)
        let buildFile = project.appending(path: "project.pbxproj")
        let schemeFile = stage.appending(path: WDA.schemePath)
        guard regular(buildFile), regular(schemeFile),
              let build = try? String(contentsOf: buildFile, encoding: .utf8),
              let scheme = try? String(contentsOf: schemeFile, encoding: .utf8),
              build.contains("WebDriverAgentRunner.xctest"), scheme.contains("WebDriverAgentRunner.xctest"),
              !["PBXShellScriptBuildPhase", "PBXBuildRule", "SwiftPackageReference", "shellScript", "scriptText",
                "ExecutionAction", "PreActions", "PostActions"].contains(where: { build.contains($0) || scheme.contains($0) })
        else { throw Failure(5, "The pinned WebDriverAgent project cannot be built without external scripts or packages.") }
        try fm.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            // Drop ambient build overrides such as XCODE_XCCONFIG_FILE. The
            // developer directory is the sole optional toolchain selector.
            var env = ["-i", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "HOME=\(options.home.path)",
                       "TMPDIR=\(fm.temporaryDirectory.path)"]
            if let selected = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], selected.hasPrefix("/") {
                env.append("DEVELOPER_DIR=\(selected)")
            }
            try command("wda-build", "Build WebDriverAgent for the Simulator without launching or signing.", "/usr/bin/env",
                env + ["/usr/bin/xcodebuild", "build-for-testing", "-project", project.path,
                       "-scheme", WDA.scheme, "-sdk", "iphonesimulator", "-destination", "generic/platform=iOS Simulator",
                       "-derivedDataPath", output.path, "-disableAutomaticPackageResolution", "-skipPackageUpdates",
                       "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "GCC_TREAT_WARNINGS_AS_ERRORS=NO",
                       "COMPILER_INDEX_STORE_ENABLE=NO"],
                remedy: "The pinned WebDriverAgent build failed. Check Xcode and the Simulator SDK or set FABER_WDA_AGENT.")
            guard let plan = builtPlan(at: output) else { throw Failure(5, "Xcode produced no WebDriverAgent Simulator test plan.") }
            return plan
        } catch {
            try? fm.removeItem(at: output)
            throw error
        }
    }

    func builtPlan(at root: URL) -> URL? {
        let products = root.appending(path: "Build/Products")
        guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return nil }
        return children(products).first { file in
            guard file.pathExtension == "xctestrun", file.lastPathComponent.hasPrefix("WebDriverAgentRunner"),
                  file.lastPathComponent.lowercased().contains("iphonesimulator"), regular(file),
                  let bytes = try? Data(contentsOf: file),
                  let plist = try? PropertyListSerialization.propertyList(from: bytes, format: nil),
                  let xml = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            else { return false }
            return xml.range(of: Data("WebDriverAgentRunner.xctest".utf8)) != nil
        }
    }
}
