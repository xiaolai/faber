import Foundation
import Testing
@testable import FaberSpecEngine
@testable import FaberSpecRegistry

@Suite("Guidelines v2")
struct GuidelinesLockTests {
    private let repo = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func bundledInputsMatchEverySourceByte() throws {
        let bundled = try FaberSpecRegistry.resolve()
        let disk = try FaberSpecRegistry.resolve(root: repo, expected: bundled.pin)
        #expect(disk.lock.schemaVersion == 2)
        #expect(disk.registryVersion == disk.pin.guidelinesRelease)
        #expect(disk.lock.platforms.count == 7)
        #expect(disk.lock.platforms["harmony"] != nil)
        #expect(disk.stackPins.count == 7)
        #expect(disk.stackPins == bundled.stackPins)
        #expect(disk.rulePacks == bundled.rulePacks)
        #expect(Set(disk.rulePacks.keys) == Set(PlatformID.allCases))
        #expect(disk.allIconSpecs == bundled.allIconSpecs)
        #expect(disk.allUISpecs == bundled.allUISpecs)
        #expect(disk.stackPins[.android]?.runtimePins["material3"] == "1.4.0")
    }

    @Test(arguments: ["guidelines/web/rules.yaml", "guidelines/harmony/rules.yaml", "guidelines/linux/rules.yaml", "guidelines/registry.json",
                      "stacks/android/pins.lock.json", "guidelines/pins.lock.json"])
    func tamperingFailsClosed(_ path: String) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var inputs = PlatformID.allCases.map { "stacks/\($0.rawValue)/pins.lock.json" }
        inputs += ["guidelines/pins.lock.json", "guidelines/registry.json"]
        inputs += PlatformID.allCases.map { "guidelines/\($0.guidelinesKey)/rules.yaml" }
        for input in inputs {
            let file = root.appending(path: input)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: repo.appending(path: input), to: file)
        }
        let expected = try FaberSpecRegistry.resolve(root: root).pin
        let file = root.appending(path: path)
        try (Data(contentsOf: file) + Data(" ".utf8)).write(to: file)
        #expect(throws: GuidelinesLockError.self) { try FaberSpecRegistry.resolve(root: root, expected: expected) }
    }

    @Test func missingEvidenceKeysAndUnknownPlatformsFailClosed() throws {
        let raw = try Data(contentsOf: repo.appending(path: "guidelines/pins.lock.json"))
        let document = try #require(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        var missing = document
        missing.removeValue(forKey: "corpusSHA256")
        #expect(throws: GuidelinesLockError.self) { try RegistryInputs.decodeLock(JSONSerialization.data(withJSONObject: missing)) }
        var invalid = document
        var platforms = try #require(invalid["platforms"] as? [String: Any])
        platforms["extra"] = platforms["ios"]
        invalid["platforms"] = platforms
        #expect(throws: GuidelinesLockError.self) { try RegistryInputs.decodeLock(JSONSerialization.data(withJSONObject: invalid)) }
    }

    @Test func previousReleaseReplaysOnlyFromVerifiedObjects() throws {
        let objects = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: objects) }
        let bundled = FaberSpecRegistry.shared
        for (digest, data) in FaberSpecRegistry.bundledObjects {
            try data.write(to: objects.appending(path: digest))
        }
        let original = try #require(FaberSpecRegistry.bundledObjects[bundled.pin.guidelinesSHA256])
        var manifest = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        manifest["release"] = "test-previous"
        let historic = try JSONSerialization.data(withJSONObject: manifest)
        let expected = GuidelinesPin(guidelinesRelease: "test-previous", guidelinesSHA256: RegistryInputs.digest(historic))
        #expect(throws: GuidelinesLockError.unavailable(expected)) { try FaberSpecRegistry.resolve(expected: expected) }
        try historic.write(to: objects.appending(path: expected.guidelinesSHA256))
        let resolved = try FaberSpecRegistry.resolve(pin: expected, objects: objects)
        #expect(resolved.registryVersion == "test-previous")
        #expect(resolved.stackPins == bundled.stackPins)
        try Data().write(to: objects.appending(path: resolved.lock.registrySHA256))
        #expect(throws: GuidelinesLockError.self) { try FaberSpecRegistry.resolve(pin: expected, objects: objects) }
        let bad = GuidelinesPin(guidelinesRelease: "unsafe", guidelinesSHA256: "../other")
        #expect(throws: GuidelinesLockError.self) { try FaberSpecRegistry.resolve(pin: bad, objects: objects) }
    }
}
