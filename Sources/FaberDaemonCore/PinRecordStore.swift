import FaberProtocol
import Foundation

/// Canonical JSON-backed store for local (non-daemon) `PinRecord` persistence
/// (`FABER_PINS_PATH` override or `~/.faber/pins.json`). Daemon-owned sessions
/// persist pins in `SQLiteLedger`.
public enum PinRecordStore {
    public static func fileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let raw = environment["FABER_PINS_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw)
        }
        return DaemonPaths.standard.rootURL.appendingPathComponent("pins.json")
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> [PinRecord] {
        let url = fileURL(environment: environment)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([PinRecord].self, from: Data(contentsOf: url))
    }

    public static func save(
        _ pins: [PinRecord],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        let url = fileURL(environment: environment)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(pins).write(to: url)
    }

    public static func update(
        id: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        _ body: (PinRecord) throws -> PinRecord
    ) throws -> PinRecord? {
        var pins = try load(environment: environment)
        guard let index = pins.firstIndex(where: { $0.pinId == id }) else {
            return nil
        }
        let updated = try body(pins[index])
        pins[index] = updated
        try save(pins, environment: environment)
        return updated
    }
}
