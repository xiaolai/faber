import Foundation

/// Actionable diagnostic produced when partially loading a `faber.yaml` manifest.
public struct ManifestDiagnostic: Codable, Equatable, Sendable {
    public let code: String
    public let platform: FaberPlatform?
    public let message: String
    public let remediation: String
    public let suggestedPatchPath: String?
    public let suggestedPatchValue: String?

    public init(
        code: String,
        platform: FaberPlatform? = nil,
        message: String,
        remediation: String,
        suggestedPatchPath: String? = nil,
        suggestedPatchValue: String? = nil
    ) {
        self.code = code
        self.platform = platform
        self.message = message
        self.remediation = remediation
        self.suggestedPatchPath = suggestedPatchPath
        self.suggestedPatchValue = suggestedPatchValue
    }
}

/// Result of `FaberManifest.loadResilient(...)`: valid platforms remain usable while
/// invalid optional platform sections are quarantined with actionable diagnostics.
/// Strict CI/gate commands continue to use `FaberManifest.load(...)` and fail closed.
public struct ManifestLoadResult: Equatable, Sendable {
    public let manifest: FaberManifest
    public let quarantinedPlatforms: [FaberPlatform: ManifestDiagnostic]
    public let warnings: [ManifestDiagnostic]

    public var isPartial: Bool {
        !quarantinedPlatforms.isEmpty
    }

    public init(
        manifest: FaberManifest,
        quarantinedPlatforms: [FaberPlatform: ManifestDiagnostic] = [:],
        warnings: [ManifestDiagnostic] = []
    ) {
        self.manifest = manifest
        self.quarantinedPlatforms = quarantinedPlatforms
        self.warnings = warnings
    }
}

extension FaberManifest {
    /// Parses YAML resiliently: if a single platform section is invalid (such as
    /// `linux: {gtk: "4.16"}` missing `libadwaita`), only that platform and its
    /// dependent bindings are quarantined so the remaining targets still open.
    public static func parseResilient(yaml: String) throws -> ManifestLoadResult {
        do {
            let strict = try parse(yaml: yaml)
            return ManifestLoadResult(manifest: strict)
        } catch let strictError {
            guard case .object(var root) = try YAMLParser.parse(yaml) else {
                throw strictError
            }

            let encoder = JSONEncoder()
            let decoder = JSONDecoder()
            var quarantined: [FaberPlatform: ManifestDiagnostic] = [:]
            var warnings: [ManifestDiagnostic] = []

            if case .object(var platformsObj) = root["platforms"] {
                func validatePlatformEra<T: Decodable>(
                    key: String,
                    platform: FaberPlatform?,
                    as type: T.Type
                ) {
                    guard let value = platformsObj[key] else { return }
                    do {
                        let data = try encoder.encode(value)
                        _ = try decoder.decode(type, from: data)
                    } catch {
                        let diagnostic = makePlatformDiagnostic(
                            key: key,
                            platform: platform,
                            rawValue: value,
                            error: error
                        )
                        if let platform {
                            quarantined[platform] = diagnostic
                        } else {
                            warnings.append(diagnostic)
                        }
                        platformsObj.removeValue(forKey: key)
                    }
                }

                validatePlatformEra(key: "apple", platform: nil, as: PlatformEras.Apple.self)
                validatePlatformEra(key: "macos", platform: .macos, as: PlatformEras.Apple.self)
                validatePlatformEra(key: "ios", platform: .ios, as: PlatformEras.Apple.self)
                validatePlatformEra(key: "windows", platform: .windows, as: PlatformEras.Windows.self)
                validatePlatformEra(key: "android", platform: .android, as: PlatformEras.Android.self)
                validatePlatformEra(key: "harmony", platform: .harmony, as: PlatformEras.Harmony.self)
                validatePlatformEra(key: "linux", platform: .linux, as: PlatformEras.Linux.self)
                validatePlatformEra(key: "web", platform: .web, as: PlatformEras.Web.self)

                if platformsObj["apple"] != nil && (platformsObj["macos"] != nil || platformsObj["ios"] != nil) {
                    // Preserve macOS/iOS declarations over shared apple when conflicting.
                    platformsObj.removeValue(forKey: "apple")
                    warnings.append(
                        ManifestDiagnostic(
                            code: "CONFIG_APPLE_ERA_CONFLICT",
                            platform: nil,
                            message: "Both shared 'apple' and individual 'macos'/'ios' eras are declared.",
                            remediation: "Keep either 'apple' or individual 'macos' and 'ios' sections in faber.yaml."
                        )
                    )
                }

                if platformsObj.isEmpty {
                    root.removeValue(forKey: "platforms")
                } else {
                    root["platforms"] = .object(platformsObj)
                }
            }

            var quarantinedTargetIDs = Set<String>()
            if case .object(var targetsObj) = root["targets"] {
                for (targetID, targetValue) in targetsObj {
                    guard case .object(let fields) = targetValue,
                          case .string(let rawPlatform) = fields["platform"],
                          let platform = FaberPlatform(rawValue: rawPlatform) else {
                        quarantinedTargetIDs.insert(targetID)
                        targetsObj.removeValue(forKey: targetID)
                        warnings.append(
                            ManifestDiagnostic(
                                code: "CONFIG_TARGET_INVALID",
                                platform: nil,
                                message: "Target '\(targetID)' has an invalid or missing platform.",
                                remediation: "Fix or remove targets.\(targetID) in faber.yaml."
                            )
                        )
                        continue
                    }

                    if quarantined[platform] != nil {
                        quarantinedTargetIDs.insert(targetID)
                        targetsObj.removeValue(forKey: targetID)
                        continue
                    }

                    do {
                        let data = try encoder.encode(targetValue)
                        _ = try decoder.decode(FaberManifest.Target.self, from: data)
                    } catch {
                        quarantinedTargetIDs.insert(targetID)
                        targetsObj.removeValue(forKey: targetID)
                        if quarantined[platform] == nil {
                            quarantined[platform] = ManifestDiagnostic(
                                code: "CONFIG_TARGET_INVALID",
                                platform: platform,
                                message: "Target '\(targetID)' could not be loaded: \(error.localizedDescription)",
                                remediation: "Fix targets.\(targetID) in faber.yaml."
                            )
                        }
                    }
                }
                root["targets"] = .object(targetsObj)
            }

            if !quarantinedTargetIDs.isEmpty {
                if case .object(var fixturesObj) = root["fixtures"] {
                    for (fixtureName, fixtureValue) in fixturesObj {
                        guard case .object(var perTarget) = fixtureValue else { continue }
                        for targetID in quarantinedTargetIDs {
                            perTarget.removeValue(forKey: targetID)
                        }
                        fixturesObj[fixtureName] = .object(perTarget)
                    }
                    root["fixtures"] = .object(fixturesObj)
                }

                if case .object(var routesObj) = root["routes"] {
                    for (routeID, routeValue) in routesObj {
                        guard case .object(var routeFields) = routeValue else { continue }
                        for targetID in quarantinedTargetIDs {
                            routeFields.removeValue(forKey: targetID)
                        }
                        routesObj[routeID] = .object(routeFields)
                    }
                    root["routes"] = .object(routesObj)
                }

                if case .object(var matrixObj) = root["matrix"] {
                    for (scenarioID, scenarioValue) in matrixObj {
                        guard case .object(let scenarioFields) = scenarioValue,
                              case .string(let targetID) = scenarioFields["target"],
                              quarantinedTargetIDs.contains(targetID) else { continue }
                        matrixObj.removeValue(forKey: scenarioID)
                    }
                    root["matrix"] = .object(matrixObj)
                }

                if case .object(var diffObj) = root["diff"],
                   case .array(let regions) = diffObj["ignoreRegions"] {
                    let kept = regions.filter { region in
                        guard case .object(let fields) = region,
                              case .string(let targetID) = fields["target"] else { return true }
                        return !quarantinedTargetIDs.contains(targetID)
                    }
                    diffObj["ignoreRegions"] = .array(kept)
                    root["diff"] = .object(diffObj)
                }
            }

            guard !quarantined.isEmpty || !warnings.isEmpty else {
                throw strictError
            }

            let sanitizedData = try encoder.encode(JSONValue.object(root))
            let sanitizedManifest = try decoder.decode(FaberManifest.self, from: sanitizedData)
            guard !sanitizedManifest.targets.isEmpty else {
                throw strictError
            }
            return ManifestLoadResult(
                manifest: sanitizedManifest,
                quarantinedPlatforms: quarantined,
                warnings: warnings
            )
        }
    }

    public static func loadResilient(from url: URL) throws -> ManifestLoadResult {
        if url.lastPathComponent == "faber.routes.json" {
            let legacy = try Self(legacyJSON: Data(contentsOf: url))
            return ManifestLoadResult(manifest: legacy)
        }
        return try parseResilient(yaml: String(contentsOf: url, encoding: .utf8))
    }

    public static func loadResilient(fromRepo root: URL) throws -> ManifestLoadResult {
        do {
            return try loadResilient(from: root.appendingPathComponent(defaultRelativePath))
        } catch {
            let missing = (error as? CocoaError)?.code == .fileReadNoSuchFile
            guard missing else { throw error }
            return try loadResilient(from: root.appendingPathComponent(legacyRelativePath))
        }
    }

    private static func makePlatformDiagnostic(
        key: String,
        platform: FaberPlatform?,
        rawValue: JSONValue,
        error: Error
    ) -> ManifestDiagnostic {
        if platform == .linux, case .object(let fields) = rawValue {
            let hasGTK = fields["gtk"] != nil
            let hasLibadwaita = fields["libadwaita"] != nil
            let hasQt = fields["qt"] != nil
            let hasKirigami = fields["kirigami"] != nil
            if hasGTK && !hasLibadwaita {
                return ManifestDiagnostic(
                    code: "CONFIG_LINUX_MISSING_LIBADWAITA",
                    platform: .linux,
                    message: "Linux GTK config is missing its paired libadwaita version.",
                    remediation: "Add libadwaita: \"1.5\" under platforms.linux in faber.yaml.",
                    suggestedPatchPath: "platforms.linux.libadwaita",
                    suggestedPatchValue: "1.5"
                )
            }
            if !hasGTK && hasLibadwaita {
                return ManifestDiagnostic(
                    code: "CONFIG_LINUX_MISSING_GTK",
                    platform: .linux,
                    message: "Linux libadwaita config is missing its paired gtk version.",
                    remediation: "Add gtk: \"4.16\" under platforms.linux in faber.yaml.",
                    suggestedPatchPath: "platforms.linux.gtk",
                    suggestedPatchValue: "4.16"
                )
            }
            if hasQt != hasKirigami {
                return ManifestDiagnostic(
                    code: "CONFIG_LINUX_INVALID_QT_PAIR",
                    platform: .linux,
                    message: "Linux Qt config requires both qt and kirigami versions.",
                    remediation: "Declare both qt and kirigami under platforms.linux in faber.yaml.",
                    suggestedPatchPath: hasQt ? "platforms.linux.kirigami" : "platforms.linux.qt",
                    suggestedPatchValue: hasQt ? "6.6" : "6.6"
                )
            }
        }

        let desc = FaberErrorCatalog.describe(error.localizedDescription, platform: platform)
        return ManifestDiagnostic(
            code: desc.code,
            platform: platform,
            message: desc.summary,
            remediation: desc.remediation ?? "Fix platforms.\(key) in faber.yaml."
        )
    }
}
