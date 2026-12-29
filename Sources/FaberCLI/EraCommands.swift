import FaberCore
import FaberRust
import FaberProtocol
import FaberSpecEngine
import Foundation

enum EraCommands {
    private struct Receipt: Encodable {
        let schemaVersion = 2
        let status: String
        let guidelinesRelease: String
        let guidelinesSHA256: String
        let platforms: PlatformEras?
        let coverage: [String: String]
        let sourceDigests: [String: GuidelinesLock.Platform]
    }

    static func status(project: String?, json: Bool) throws -> CLIOutput {
        try run(project: project, write: false, json: json)
    }

    static func lock(project: String, json: Bool) throws -> CLIOutput {
        try run(project: project, write: true, json: json)
    }

    static func lockGoldenShellPlan(_ plan: GoldenShellPlan) throws -> GoldenShellPlan {
        guard plan.wroteFiles else { return plan }
        _ = try lock(project: plan.repoPath, json: true)
        var files = plan.files
        if !files.contains(GoldenShellScaffolder.lockfileRelativePath) {
            files.append(GoldenShellScaffolder.lockfileRelativePath)
            files.sort()
        }
        return GoldenShellPlan(
            repoPath: plan.repoPath,
            appName: plan.appName,
            moduleName: plan.moduleName,
            bundleID: plan.bundleID,
            archetype: plan.archetype,
            platforms: plan.platforms,
            files: files,
            wroteFiles: plan.wroteFiles,
            faberYamlPath: plan.faberYamlPath
        )
    }

    /// Read-only unless the user explicitly invokes spec lock. An existing pin
    /// always wins, even when a newer set of resources ships with the binary.
    static func run(project: String?, write: Bool, json: Bool,
                    objects: URL = FaberEnvironment.current.radarObjectsURL) throws -> CLIOutput {
        do {
            let registry: FaberSpecRegistry
            var eras: PlatformEras?
            if let project {
                let root = URL(fileURLWithPath: project, isDirectory: true)
                let manifest = try FaberManifest.load(from: root.appending(path: FaberManifest.defaultRelativePath))
                eras = try manifest.requirePlatformEras()
                registry = try resolve(lock: root.appending(path: "faber.lock.json"), write: write, objects: objects)
            } else {
                registry = try FaberSpecRegistry.resolve()
            }
            let coverage = registry.lock.platforms.mapValues { $0.rulesSHA256 == nil ? "PARTIAL" : "PRESENT" }
            let receipt = Receipt(status: project == nil ? "BUNDLED" : "LOCKED",
                                  guidelinesRelease: registry.pin.guidelinesRelease,
                                  guidelinesSHA256: registry.pin.guidelinesSHA256, platforms: eras,
                                  coverage: coverage, sourceDigests: registry.lock.platforms)
            let text = json ? try CLIRunner.encodeJSON(receipt)
                : "\(receipt.status) guidelines \(receipt.guidelinesRelease) (\(receipt.guidelinesSHA256))"
            return CLIOutput(stdout: text + "\n", stderr: "", exitCode: 0)
        } catch let error as CLIError {
            throw error
        } catch let error as ManifestError {
            throw CLIError.usage(error.localizedDescription)
        } catch let error as YAMLParseError {
            throw CLIError.usage(error.localizedDescription)
        } catch let error as DecodingError {
            throw CLIError.usage("Invalid project schema: \(error)")
        } catch {
            throw CLIError.infra(error.localizedDescription)
        }
    }

    private static func resolve(lock url: URL, write: Bool, objects: URL) throws -> FaberSpecRegistry {
        var raw: Data?
        do { raw = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile {}
        var lock = try raw.map { try JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:]
        let pin: GuidelinesPin? = {
            guard case .string(let release) = lock["guidelinesRelease"],
                  case .string(let digest) = lock["guidelinesSHA256"] else { return nil }
            return GuidelinesPin(guidelinesRelease: release, guidelinesSHA256: digest)
        }()
        let action = faber_cli_pin_v1(
            lock["guidelinesRelease"] != nil, lock["guidelinesSHA256"] != nil,
            pin != nil, write, pin == FaberSpecRegistry.shared.pin
        )
        switch action {
        case 0:
            throw CLIError.infra("No project guideline pin. Run faber spec lock --project <dir>.")
        case 1: break
        default:
            guard let pin else {
                throw CLIError.infra("Incomplete guideline pin in faber.lock.json. Restore both release and SHA-256.")
            }
            let registry = try FaberSpecRegistry.resolve(pin: pin, objects: objects)
            if action == 4 { try retainBundledRelease(in: objects) }
            return registry
        }

        let registry = try FaberSpecRegistry.resolve()
        try retainBundledRelease(in: objects)
        lock["guidelinesRelease"] = .string(registry.pin.guidelinesRelease)
        lock["guidelinesSHA256"] = .string(registry.pin.guidelinesSHA256)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let output = try encoder.encode(lock) + Data("\n".utf8)
        if let raw {
            guard try Data(contentsOf: url) == raw else { throw CLIError.infra("faber.lock.json changed during resolution") }
            try output.write(to: url, options: .atomic)
        } else {
            try output.write(to: url, options: .withoutOverwriting)
        }
        return registry
    }

    private static func retainBundledRelease(in objects: URL) throws {
        // Persist release objects before publishing the pin. A future Faber
        // release can still resolve this project entirely offline.
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        for (digest, data) in FaberSpecRegistry.bundledObjects {
            let path = objects.appending(path: digest)
            do { try data.write(to: path, options: .withoutOverwriting) }
            catch CocoaError.fileWriteFileExists {
                guard try Data(contentsOf: path) == data else { throw GuidelinesLockError.invalid(digest) }
            }
        }
    }
}
