import Dispatch
import FaberProtocol
import Foundation
import Synchronization

/// Admission is atomic, including starts that are still waiting for a driver.
/// The owner releases a reservation only after observing the guest's exit.
public final class ResourceGovernor: Sendable {
    public static let shared = ResourceGovernor()
    public static let gib: UInt64 = 1 << 30
    public static let baselineBytes = 2 * gib
    public static let diskFloorBytes = 16 * gib

    public enum Pressure: String, Codable, Sendable { case normal, warning, critical }
    public enum State: String, Codable, Sendable { case running, paused, suspended }
    public struct Reservation: Equatable, Sendable {
        public let platform: FaberPlatform
        public let ramBytes, growthBytes: UInt64
        public var heavy: Bool { [.macos, .windows, .linux].contains(platform) }

        public init(platform: FaberPlatform, guestRAMBytes: UInt64? = nil) {
            self.platform = platform
            switch platform {
            case .macos, .windows, .linux:
                ramBytes = (guestRAMBytes ?? 8 * gib).addingSaturated(gib)
                growthBytes = 10 * gib
            case .ios, .android, .harmony:
                ramBytes = (guestRAMBytes ?? 2 * gib).addingSaturated(gib / 2)
                growthBytes = 4 * gib
            case .web:
                // Shared Playwright process is included in the daemon baseline.
                ramBytes = 0
                growthBytes = 0
            }
        }
    }

    public struct Usage: Codable, Equatable, Sendable {
        public let memoryCeilingBytes, reservedBytes, cloneGrowthBytes: UInt64
        public let activeHeavyVMs, maxActiveHeavyVMs: Int
        public let pressure: Pressure
    }

    public struct Refusal: LocalizedError, Codable, Sendable {
        public let reason: String
        public let usage: Usage
        public let requestedBytes, requiredDiskBytes: UInt64
        public let availableDiskBytes: UInt64?
        public var errorDescription: String? {
            "\(reason). RAM \(usage.reservedBytes) + \(requestedBytes) / \(usage.memoryCeilingBytes) bytes, " +
            "heavy VMs \(usage.activeHeavyVMs)/\(usage.maxActiveHeavyVMs), disk required \(requiredDiskBytes) bytes. " +
            "Stop or suspend an idle guest, reduce guest memory, or free disk space and retry."
        }
    }

    private struct Entry {
        let reservation: Reservation
        var state: State = .running
        var background = false
        var priority = 0
        var lastUse: UInt64 = 0
    }
    private struct Inventory {
        var entries: [String: Entry] = [:]
        var pressure: Pressure = .normal
        var clock: UInt64 = 0
    }
    private let inventory = Mutex(Inventory())
    private let capacity: @Sendable (URL) -> UInt64?
    private let volume: URL
    public let ceilingBytes: UInt64
    public let maxActiveHeavyVMs: Int

    public init(physicalRAM: UInt64 = ProcessInfo.processInfo.physicalMemory, maxActiveHeavyVMs: Int = 2,
                volume: URL = LocalVMManager.defaultVMRootDirectory,
                capacity: @escaping @Sendable (URL) -> UInt64? = ResourceGovernor.availableCapacity) {
        ceilingBytes = min(physicalRAM / 5 * 3 + physicalRAM % 5 * 3 / 5, physicalRAM - min(physicalRAM, 10 * Self.gib))
        self.maxActiveHeavyVMs = min(2, max(1, maxActiveHeavyVMs))
        self.capacity = capacity
        self.volume = volume
    }

    public static func availableCapacity(at url: URL) -> UInt64? {
        var parent = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: parent.path) {
            guard parent.path != "/" else { return nil }
            parent.deleteLastPathComponent()
        }
        guard let value = try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, value >= 0 else { return nil }
        return UInt64(value)
    }

    private func usage(_ state: Inventory) -> Usage {
        var ram = Self.baselineBytes, growth: UInt64 = 0, heavy = 0
        for entry in state.entries.values {
            growth = growth.addingSaturated(entry.reservation.growthBytes)
            if entry.state == .suspended { continue }
            ram = ram.addingSaturated(entry.reservation.ramBytes)
            if entry.reservation.heavy { heavy += 1 }
        }
        return Usage(memoryCeilingBytes: ceilingBytes, reservedBytes: ram, cloneGrowthBytes: growth,
                     activeHeavyVMs: heavy, maxActiveHeavyVMs: maxActiveHeavyVMs, pressure: state.pressure)
    }

    public var usage: Usage { inventory.withLock { usage($0) } }

    private func check(_ state: Inventory, adding ram: UInt64, heavy: Bool, growth: UInt64, at url: URL?,
                       checkDisk: Bool = true) throws {
        let current = usage(state)
        let required = Self.diskFloorBytes.addingSaturated(current.cloneGrowthBytes).addingSaturated(growth)
        let available = checkDisk ? capacity(url ?? volume) : nil
        let reason: String
        if state.pressure == .critical { reason = "Critical memory pressure" }
        else if heavy && current.activeHeavyVMs >= maxActiveHeavyVMs { reason = "Heavy VM limit reached" }
        else if current.reservedBytes.addingSaturated(ram) > ceilingBytes { reason = "Managed RAM ceiling exceeded" }
        else if checkDisk && available == nil { reason = "Cannot determine APFS capacity" }
        else if let available, available < required { reason = "Insufficient APFS copy-on-write headroom" }
        else { return }
        throw Refusal(reason: reason, usage: current, requestedBytes: ram, requiredDiskBytes: required,
                      availableDiskBytes: available)
    }

    public func admit(_ reservation: Reservation, id: String, at url: URL? = nil) throws {
        try inventory.withLock { state in
            guard !id.isEmpty, state.entries[id] == nil else { throw LiveRuntimeError.invalidInput("Duplicate admission") }
            try check(state, adding: reservation.ramBytes, heavy: reservation.heavy,
                      growth: reservation.growthBytes, at: url, checkDisk: reservation.platform != .web)
            state.clock &+= 1
            state.entries[id] = Entry(reservation: reservation, lastUse: state.clock)
        }
    }

    /// Bind a pending start to the driver's authoritative session identifier.
    package func bind(_ pending: String, to session: String) throws {
        try inventory.withLock { state in
            guard state.entries[session] == nil, let entry = state.entries.removeValue(forKey: pending)
            else { throw LiveRuntimeError.invalidInput("Invalid admission identity") }
            state.entries[session] = entry
        }
    }

    /// A restarted daemon must account for surviving processes even if already over budget.
    package func recover(_ reservation: Reservation, id: String, state status: State) {
        inventory.withLock { state in
            state.clock &+= 1
            state.entries[id] = Entry(reservation: reservation, state: status, lastUse: state.clock)
        }
    }

    public func withTemporaryReservation<T>(platform: FaberPlatform, guestRAMBytes: UInt64? = nil,
                                            at url: URL? = nil, _ operation: () throws -> T) throws -> T {
        let id = UUID().uuidString
        try admit(Reservation(platform: platform, guestRAMBytes: guestRAMBytes), id: id, at: url)
        defer { release(id) }
        return try operation()
    }

    public func checkDiskHeadroom(at url: URL? = nil, additionalGrowth: UInt64 = 0) throws {
        try inventory.withLock { state in
            let current = usage(state)
            let required = Self.diskFloorBytes.addingSaturated(current.cloneGrowthBytes).addingSaturated(additionalGrowth)
            let available = capacity(url ?? volume)
            guard let available, available >= required else {
                throw Refusal(reason: available == nil ? "Cannot determine APFS capacity" : "Insufficient APFS copy-on-write headroom",
                              usage: current, requestedBytes: 0, requiredDiskBytes: required, availableDiskBytes: available)
            }
        }
    }

    public func release(_ id: String) { inventory.withLock { $0.entries[id] = nil } }
    public func markPaused(_ id: String) { inventory.withLock { $0.entries[id]?.state = .paused } }
    public func markSuspended(_ id: String) { inventory.withLock { $0.entries[id]?.state = .suspended } }

    public func reserveResume(_ id: String) throws {
        try inventory.withLock { state in
            guard let entry = state.entries[id], entry.state != .running else {
                throw LiveRuntimeError.invalidInput("Guest is not paused or suspended")
            }
            if entry.state == .suspended {
                try check(state, adding: entry.reservation.ramBytes, heavy: entry.reservation.heavy, growth: 0, at: nil)
            }
            state.entries[id]?.state = .running
        }
    }

    public func touch(_ id: String, background: Bool? = nil, priority: Int? = nil) {
        inventory.withLock { state in
            state.clock &+= 1
            state.entries[id]?.lastUse = state.clock
            if let background { state.entries[id]?.background = background }
            if let priority { state.entries[id]?.priority = priority }
        }
    }

    /// A session lane must recheck this token before evicting. Foreground and
    /// in-flight requests may have superseded the selection while it waited.
    public struct Eviction: Equatable, Sendable {
        public let id: String
        public let pressure: Pressure
        fileprivate let lastUse: UInt64
    }

    public func pressureChanged(_ pressure: Pressure) -> Eviction? {
        inventory.withLock { state in
            state.pressure = pressure
            guard pressure != .normal else { return nil }
            let candidate = state.entries.filter {
                $0.value.background && $0.value.state != .suspended && $0.value.reservation.platform != .web
            }.min { lhs, rhs in
                if pressure == .critical, lhs.value.priority != rhs.value.priority {
                    return lhs.value.priority < rhs.value.priority
                }
                return lhs.value.lastUse < rhs.value.lastUse
            }
            return candidate.map { Eviction(id: $0.key, pressure: pressure, lastUse: $0.value.lastUse) }
        }
    }

    public func isCurrent(_ eviction: Eviction) -> Bool {
        inventory.withLock { state in
            guard let entry = state.entries[eviction.id] else { return false }
            return state.pressure == eviction.pressure && entry.lastUse == eviction.lastUse
                && entry.background && entry.state != .suspended
        }
    }
}

private extension UInt64 {
    func addingSaturated(_ rhs: UInt64) -> UInt64 {
        let (result, overflow) = addingReportingOverflow(rhs)
        return overflow ? .max : result
    }
}
