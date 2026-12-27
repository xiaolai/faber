import FaberProtocol
import Foundation

/// Canonical JSON-backed store for local (non-daemon) `PinRecord` persistence
/// (`FABER_PINS_PATH` override or `<root>/pins.json`). Daemon-owned sessions
/// persist pins exclusively in `SQLiteLedger`.
public enum PinRecordStore {
    @TaskLocal public static var pathOverride: URL?

    public static func fileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let override = pathOverride {
            return override.standardizedFileURL
        }
        if let raw = environment["FABER_PINS_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: raw).standardizedFileURL
        }
        return FaberEnvironment.current.pinsURL
    }

    private static func store(environment: [String: String]) -> AtomicLockedJSONStore<[PinRecord]> {
        AtomicLockedJSONStore<[PinRecord]>(
            fileURL: fileURL(environment: environment),
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
    }

    private static func assertDaemonDoesNotOwnPins(environment: [String: String]) throws {
        if pathOverride != nil { return }
        if let raw = environment["FABER_PINS_PATH"], !raw.isEmpty { return }
        let lockURL = FaberProcessLeases.writerLockURL(forDataRoot: DaemonPaths.standard.rootURL)
        if FaberProcessLeases.isLeaseHeld(at: lockURL) {
            throw AtomicStoreError.ioFailed(
                "Refused direct pins.json write while faberd holds writer.lock. Route pin mutations through pins.op RPC."
            )
        }
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> [PinRecord] {
        try store(environment: environment).loadIfPresent() ?? []
    }

    public static func save(
        _ pins: [PinRecord],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        try assertDaemonDoesNotOwnPins(environment: environment)
        try store(environment: environment).save(pins)
    }

    public static func update(
        id: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        _ body: (PinRecord) throws -> PinRecord
    ) throws -> PinRecord? {
        try assertDaemonDoesNotOwnPins(environment: environment)
        let s = store(environment: environment)
        return try s.withLock(exclusive: true) {
            var pins = try s.readUnlocked() ?? []
            guard let index = pins.firstIndex(where: { $0.pinId == id }) else {
                return nil
            }
            let updated = try body(pins[index])
            pins[index] = updated
            try s.writeUnlocked(pins)
            return updated
        }
    }
}
