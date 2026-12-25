import Dispatch
import FaberProtocol
import Foundation
import Synchronization
import FaberRust

/// Admission is atomic, including starts that are still waiting for a driver.
/// The owner releases a reservation only after observing the guest's exit.
public final class ResourceGovernor: Sendable {
    public static let shared = ResourceGovernor()
    public static let gib: UInt64 = 1 << 30
    public static let mib: UInt64 = 1 << 20
    public static let baselineBytes = 2 * gib
    public static let diskFloorBytes = 16 * gib
    public static let defaultDesktopGuestBytes = 9 * gib
    public static let defaultGuestInternalRAMBudgetBytes = 4 * gib
    public static let defaultGuestInternalDiskBudgetBytes = 2 * gib

    public enum Pressure: String, Codable, Sendable { case normal, warning, critical }
    public enum State: String, Codable, Sendable { case running, paused, suspended }

    public enum DisplayState: String, Codable, Sendable {
        case live, sampled, historical, queued, suspended, unavailable
    }

    public enum Availability: String, Codable, Sendable {
        case available, queued, unavailable, rejected
    }

    public enum WorkloadKind: String, Codable, Sendable {
        case vmGuest
        case native
        case browserSafari
        case browserChrome
        case browserFirefox
        case browserPreview

        public var isBrowser: Bool {
            switch self {
            case .browserSafari, .browserChrome, .browserFirefox, .browserPreview:
                return true
            case .vmGuest, .native:
                return false
            }
        }
    }

    /// Two-layer guest-internal budget (counted inside the guest, never added onto host RAM).
    public struct GuestInternalLimits: Codable, Equatable, Sendable {
        public let ramBudgetBytes: UInt64
        public let tempDiskBudgetBytes: UInt64

        public init(
            ramBudgetBytes: UInt64 = ResourceGovernor.defaultGuestInternalRAMBudgetBytes,
            tempDiskBudgetBytes: UInt64 = ResourceGovernor.defaultGuestInternalDiskBudgetBytes
        ) {
            self.ramBudgetBytes = ramBudgetBytes
            self.tempDiskBudgetBytes = tempDiskBudgetBytes
        }
    }

    /// Guest-internal usage snapshot for a single physical guest.
    public struct GuestInternalUsage: Codable, Equatable, Sendable {
        public let guestId: String
        public let internalRAMReservedBytes: UInt64
        public let internalRAMBudgetBytes: UInt64
        public let internalDiskReservedBytes: UInt64
        public let internalDiskBudgetBytes: UInt64
        public let activeWorkloadIds: [String]
    }

    /// A workload scheduled onto a physical guest (e.g. native app or Safari/Chrome/Firefox inside a shared macOS VM).
    public struct WorkloadBudget: Codable, Equatable, Sendable {
        public let workloadId: String
        public let guestId: String
        public let kind: WorkloadKind
        public let hostGuestReservation: Reservation
        public let guestInternalRAMBytes: UInt64
        public let guestInternalDiskBytes: UInt64
        public let requiresExclusiveForeground: Bool
        public let measured: Bool

        public init(
            workloadId: String,
            guestId: String,
            kind: WorkloadKind,
            hostGuestReservation: Reservation = Reservation(platform: .macos),
            guestInternalRAMBytes: UInt64? = nil,
            guestInternalDiskBytes: UInt64? = nil,
            requiresExclusiveForeground: Bool = true,
            measured: Bool = false
        ) {
            self.workloadId = workloadId
            self.guestId = guestId
            self.kind = kind
            self.hostGuestReservation = hostGuestReservation
            self.guestInternalRAMBytes = guestInternalRAMBytes ?? Self.defaultInternalRAM(for: kind)
            self.guestInternalDiskBytes = guestInternalDiskBytes ?? Self.defaultInternalDisk(for: kind)
            self.requiresExclusiveForeground = requiresExclusiveForeground
            self.measured = measured
        }

        private static func cost(_ kind: WorkloadKind) -> FaberGuestCost {
            let tag: UInt8 = switch kind {
            case .vmGuest: 0
            case .native: 1
            case .browserSafari: 2
            case .browserChrome: 3
            case .browserFirefox: 4
            case .browserPreview: 5
            }
            return faber_workload_cost_v1(tag)
        }

        public static func defaultInternalRAM(for kind: WorkloadKind) -> UInt64 { cost(kind).ram }
        public static func defaultInternalDisk(for kind: WorkloadKind) -> UInt64 { cost(kind).disk }
    }

    public struct ReclaimableItem: Codable, Equatable, Sendable {
        public let id: String
        public let guestId: String
        public let action: String
        public let reclaimableRAMBytes: UInt64
        public let reclaimableDiskBytes: UInt64
    }

    /// Result of a zero-side-effect `dryRun` preflight check.
    public struct PreflightResult: Codable, Equatable, Sendable {
        public let availability: Availability
        public let displayState: DisplayState
        public let reusedGuestId: String?
        public let incrementalHostRAMBytes: UInt64
        public let incrementalHostDiskBytes: UInt64
        public let incrementalGuestRAMBytes: UInt64
        public let incrementalGuestDiskBytes: UInt64
        public let exclusiveDisplayLockedBy: String?
        public let queueReason: String?
        public let remediation: String?
        public let reclaimable: [ReclaimableItem]
        public let usageSnapshot: Usage

        package func denied(_ reason: String, unavailable: Bool = false) -> Self {
            Self(availability: unavailable ? .unavailable : .queued,
                 displayState: unavailable ? .unavailable : .queued, reusedGuestId: reusedGuestId,
                 incrementalHostRAMBytes: incrementalHostRAMBytes, incrementalHostDiskBytes: incrementalHostDiskBytes,
                 incrementalGuestRAMBytes: incrementalGuestRAMBytes, incrementalGuestDiskBytes: incrementalGuestDiskBytes,
                 exclusiveDisplayLockedBy: exclusiveDisplayLockedBy, queueReason: unavailable ? nil : reason,
                 remediation: unavailable ? reason : nil, reclaimable: reclaimable, usageSnapshot: usageSnapshot)
        }
    }

    public struct Reservation: Codable, Equatable, Sendable {
        public let platform: FaberPlatform
        public let ramBytes, growthBytes: UInt64
        public var heavy: Bool { faber_guest_heavy_v1(ProjectTargetPolicy.platformID(platform), ramBytes) }

        fileprivate init(retaining prior: Reservation, incoming: Reservation) {
            platform = prior.platform
            ramBytes = faber_retained_v1(true, prior.ramBytes, incoming.ramBytes)
            growthBytes = faber_retained_v1(true, prior.growthBytes, incoming.growthBytes)
        }

        public init(platform: FaberPlatform, guestRAMBytes: UInt64? = nil, remoteDesktop: Bool = false) {
            self.platform = platform
            let cost = faber_guest_cost_v1(ProjectTargetPolicy.platformID(platform), remoteDesktop,
                                            guestRAMBytes != nil, guestRAMBytes ?? 0)
            ramBytes = cost.ram
            growthBytes = cost.disk
        }
    }

    /// Exact host RAM budget policy:
    /// limit = max(0, min(ram * 0.6, ram - 10 GiB)),
    /// 2 GiB base overhead, 9 GiB per default 8 GiB desktop guest, max 2 heavy concurrent guests.
    /// Produces [0, 1, 1, 2, 2, 2] for 16, 24, 32, 48, 64, 128 GiB.
    public static func memoryCeilingBytes(for physicalRAM: UInt64) -> UInt64 {
        faber_guest_ceiling_v1(physicalRAM)
    }

    public static func defaultDesktopGuestSlots(physicalRAM: UInt64, maxActiveHeavyVMs: Int = 2) -> Int {
        faber_guest_slots_v1(memoryCeilingBytes(for: physicalRAM), Int64(maxActiveHeavyVMs))
    }

    public var defaultDesktopGuestSlots: Int {
        faber_guest_slots_v1(ceilingBytes, Int64(maxActiveHeavyVMs))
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

        public init(
            reason: String,
            usage: Usage,
            requestedBytes: UInt64,
            requiredDiskBytes: UInt64,
            availableDiskBytes: UInt64?
        ) {
            self.reason = reason
            self.usage = usage
            self.requestedBytes = requestedBytes
            self.requiredDiskBytes = requiredDiskBytes
            self.availableDiskBytes = availableDiskBytes
        }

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
    private struct WorkloadEntry {
        let workload: WorkloadBudget
        var state: State = .running
    }
    private struct Inventory {
        var entries: [String: Entry] = [:]
        var guestLimits: [String: GuestInternalLimits] = [:]
        var guestWorkloads: [String: [String: WorkloadEntry]] = [:]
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
        ceilingBytes = Self.memoryCeilingBytes(for: physicalRAM)
        self.maxActiveHeavyVMs = faber_host_slot_limit_v1(Int64(maxActiveHeavyVMs))
        self.capacity = capacity
        self.volume = volume
    }

    public func configureGuestLimits(_ limits: GuestInternalLimits, for guestId: String) {
        inventory.withLock { state in
            state.guestLimits[guestId] = limits
        }
    }

    private func guestUsage(_ state: Inventory, guestId: String) -> GuestInternalUsage {
        let limits = state.guestLimits[guestId] ?? GuestInternalLimits()
        let workloads = state.guestWorkloads[guestId] ?? [:]
        var ram: UInt64 = 0
        var disk: UInt64 = 0
        var ids: [String] = []
        for (id, entry) in workloads {
            disk = disk.addingSaturated(entry.workload.guestInternalDiskBytes)
            ram = faber_host_charge_v1(ram, entry.workload.guestInternalRAMBytes, entry.state == .suspended)
            ids.append(id)
        }
        ids.sort()
        return GuestInternalUsage(
            guestId: guestId,
            internalRAMReservedBytes: ram,
            internalRAMBudgetBytes: limits.ramBudgetBytes,
            internalDiskReservedBytes: disk,
            internalDiskBudgetBytes: limits.tempDiskBudgetBytes,
            activeWorkloadIds: ids
        )
    }

    public func guestInternalUsage(for guestId: String) -> GuestInternalUsage {
        inventory.withLock { guestUsage($0, guestId: guestId) }
    }

    public func hasHostGuest(_ guestId: String) -> Bool {
        inventory.withLock { $0.entries[guestId] != nil }
    }

    public func hostGuestState(_ guestId: String) -> State? {
        inventory.withLock { $0.entries[guestId]?.state }
    }

    private func reclaimableItems(_ state: Inventory, excludingGuest: String? = nil) -> [ReclaimableItem] {
        var items: [ReclaimableItem] = []
        for (id, entry) in state.entries {
            let plan = faber_host_reclaim_v1(id == excludingGuest, entry.state == .suspended,
                                             entry.background, entry.reservation.growthBytes > 0)
            guard plan != 0 else { continue }
            items.append(ReclaimableItem(id: id, guestId: id, action: plan == 1 ? "suspend" : "stop",
                reclaimableRAMBytes: plan == 3 ? 0 : entry.reservation.ramBytes,
                reclaimableDiskBytes: plan == 1 ? 0 : entry.reservation.growthBytes))
        }
        return items.sorted { $0.id < $1.id }
    }

    /// Pure zero-side-effect preflight. Never mutates state or holds any reservation.
    public func dryRun(
        _ workload: WorkloadBudget,
        at url: URL? = nil,
        activeForegroundJob: String? = nil
    ) -> PreflightResult {
        inventory.withLock { state in
            evaluatePreflight(state, workload: workload, at: url, activeForegroundJob: activeForegroundJob)
        }
    }

    private func evaluatePreflight(
        _ state: Inventory,
        workload: WorkloadBudget,
        at url: URL?,
        activeForegroundJob: String?
    ) -> PreflightResult {
        let current = usage(state)
        let existingGuest = state.entries[workload.guestId]
        let reusedGuestId: String? = existingGuest != nil ? workload.guestId : nil
        let guestInternal = guestUsage(state, guestId: workload.guestId)

        let host = existingGuest?.reservation ?? workload.hostGuestReservation
        let holder = activeForegroundJob ?? ""
        let plan = faber_budget_plan_v1(FaberBudgetRequest(
            existing: existingGuest != nil, suspended: existingGuest?.state == .suspended,
            heavy: host.heavy, measured: workload.measured,
            conflict: workload.requiresExclusiveForeground && activeForegroundJob != nil && holder != workload.workloadId,
            host: FaberGuestCost(ram: host.ramBytes, disk: host.growthBytes),
            guest: FaberGuestCost(ram: workload.guestInternalRAMBytes, disk: workload.guestInternalDiskBytes),
            used: FaberGuestCost(ram: guestInternal.internalRAMReservedBytes, disk: guestInternal.internalDiskReservedBytes),
            limits: FaberGuestCost(ram: guestInternal.internalRAMBudgetBytes, disk: guestInternal.internalDiskBudgetBytes),
            ceiling: ceilingBytes, growth: current.cloneGrowthBytes, slots: UInt64(maxActiveHeavyVMs)))
        let disk = plan.decision == 0 ? capacity(url ?? volume) : nil
        let admission = hostDecision(current, heavy: plan.heavy, adding: plan.incremental.ram)
        let result = faber_budget_result_v1(plan, disk != nil, disk ?? 0, admission.rawValue)
        let availability: Availability
        let display: DisplayState
        let reason: String?
        switch result {
        case 0:
            (availability, display, reason) = (.available, existingGuest?.state == .suspended ? .suspended : .live, nil)
        case 1:
            (availability, display, reason) = (.unavailable, .unavailable, "Unmeasured workload requires a non-zero conservative RAM and disk ceiling before admission.")
        case 2:
            (availability, display, reason) = (.rejected, .unavailable, "Requested guest RAM (\(workload.hostGuestReservation.ramBytes) bytes) permanently exceeds host usable RAM ceiling (\(plan.usable) bytes). Reduce guest memory or use a host with more RAM.")
        case 3:
            (availability, display, reason) = (.rejected, .unavailable, "Host policy allows 0 heavy desktop VMs.")
        case 4:
            (availability, display, reason) = (.rejected, .unavailable, "Workload internal RAM (\(workload.guestInternalRAMBytes) bytes) exceeds guest hard ceiling (\(guestInternal.internalRAMBudgetBytes) bytes).")
        case 5:
            (availability, display, reason) = (.rejected, .unavailable, "Workload temp disk (\(workload.guestInternalDiskBytes) bytes) exceeds guest temp disk ceiling (\(guestInternal.internalDiskBudgetBytes) bytes).")
        case 6:
            (availability, display, reason) = (.unavailable, .unavailable, "Disk headroom is unknown; verify APFS volume availability before launching heavy or browser jobs.")
        case 7:
            (availability, display, reason) = (.unavailable, .unavailable, "Insufficient disk headroom (\(disk ?? 0) < \(plan.required) bytes). Free disk space or stop suspended clones.")
        case 8:
            (availability, display, reason) = (.unavailable, .unavailable, "Critical host memory pressure; suspend or stop active guests and retry.")
        case 9:
            (availability, display, reason) = (.queued, .queued, "Foreground display lock on guest '\(workload.guestId)' is held by '\(holder)'")
        case 10:
            (availability, display, reason) = (.queued, .queued, "Heavy VM concurrency limit (\(maxActiveHeavyVMs)) temporarily reached")
        case 11:
            (availability, display, reason) = (.queued, .queued, "Host RAM ceiling temporarily reached by other active guests")
        case 12:
            (availability, display, reason) = (.queued, .queued, "Guest '\(workload.guestId)' internal RAM budget temporarily exhausted")
        case 13:
            (availability, display, reason) = (.queued, .queued, "Guest '\(workload.guestId)' temp disk budget temporarily exhausted")
        default:
            (availability, display, reason) = (.unavailable, .unavailable, "Unknown resource decision")
        }
        return PreflightResult(
            availability: availability, displayState: display, reusedGuestId: reusedGuestId,
            incrementalHostRAMBytes: plan.incremental.ram, incrementalHostDiskBytes: plan.incremental.disk,
            incrementalGuestRAMBytes: workload.guestInternalRAMBytes, incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
            exclusiveDisplayLockedBy: activeForegroundJob, queueReason: availability == .queued ? reason : nil,
            remediation: availability == .queued ? nil : reason,
            reclaimable: reclaimableItems(state, excludingGuest: reusedGuestId), usageSnapshot: current)
    }

    /// Atomically re-check and reserve host guest (counted once) + guest-internal workload budget.
    @discardableResult
    public func admitWorkload(
        _ workload: WorkloadBudget,
        at url: URL? = nil,
        activeForegroundJob: String? = nil
    ) throws -> PreflightResult {
        try inventory.withLock { state in
            guard !workload.workloadId.isEmpty, !workload.guestId.isEmpty else {
                throw LiveRuntimeError.invalidInput("Workload and guest IDs must be non-empty")
            }
            if state.guestWorkloads[workload.guestId]?[workload.workloadId] != nil {
                throw LiveRuntimeError.invalidInput("Duplicate workload admission")
            }
            let preflight = evaluatePreflight(state, workload: workload, at: url, activeForegroundJob: activeForegroundJob)
            guard preflight.availability == .available else {
                throw Refusal(
                    reason: preflight.remediation ?? preflight.queueReason ?? "Workload admission refused",
                    usage: preflight.usageSnapshot,
                    requestedBytes: preflight.incrementalHostRAMBytes > 0
                        ? preflight.incrementalHostRAMBytes : workload.guestInternalRAMBytes,
                    requiredDiskBytes: Self.diskFloorBytes
                        .addingSaturated(preflight.usageSnapshot.cloneGrowthBytes)
                        .addingSaturated(preflight.incrementalHostDiskBytes)
                        .addingSaturated(workload.guestInternalDiskBytes),
                    availableDiskBytes: capacity(url ?? volume)
                )
            }
            state.clock &+= 1
            if let existing = state.entries[workload.guestId] {
                if existing.state == .suspended {
                    state.entries[workload.guestId]?.state = .running
                }
                state.entries[workload.guestId]?.lastUse = state.clock
            } else {
                state.entries[workload.guestId] = Entry(
                    reservation: workload.hostGuestReservation,
                    state: .running,
                    lastUse: state.clock
                )
            }
            var guestMap = state.guestWorkloads[workload.guestId] ?? [:]
            guestMap[workload.workloadId] = WorkloadEntry(workload: workload, state: .running)
            state.guestWorkloads[workload.guestId] = guestMap
            return preflight
        }
    }

    /// Idempotently recover a workload + its host guest on daemon restart without double-deducting.
    private static func activity(running: Bool, paused: Bool) -> State {
        switch faber_host_activity_v1(running, paused) {
        case 2: .running
        case 1: .paused
        default: .suspended
        }
    }

    private static func recoverEntry(_ existing: Entry?, _ incoming: Reservation,
                                     _ status: State, _ clock: UInt64) -> Entry {
        guard let existing else { return Entry(reservation: incoming, state: status, lastUse: clock) }
        let state = activity(running: existing.state == .running || status == .running,
                             paused: existing.state == .paused || status == .paused)
        return Entry(reservation: Reservation(retaining: existing.reservation, incoming: incoming),
                     state: state, background: existing.background, priority: existing.priority, lastUse: clock)
    }

    public func recoverWorkload(_ workload: WorkloadBudget, state status: State) {
        inventory.withLock { state in
            state.clock &+= 1
            state.entries[workload.guestId] = Self.recoverEntry(state.entries[workload.guestId],
                workload.hostGuestReservation, status, state.clock)
            var guestMap = state.guestWorkloads[workload.guestId] ?? [:]
            guestMap[workload.workloadId] = WorkloadEntry(workload: workload, state: status)
            state.guestWorkloads[workload.guestId] = guestMap
        }
    }

    package func hasGuestKey(_ id: String) -> Bool {
        inventory.withLock { $0.entries[id] != nil }
    }

    /// Idempotently recover an active physical host guest (even if currently idle with 0 active workloads)
    /// so custom-RAM warm VMs retain their configured host reservation across restarts.
    public func recoverHostGuest(_ guestId: String, reservation: Reservation, state status: State) {
        inventory.withLock { state in
            state.clock &+= 1
            state.entries[guestId] = Self.recoverEntry(state.entries[guestId],
                reservation, status, state.clock)
        }
    }

    /// A committed VM configuration replaces a provisional estimate in either
    /// direction. Ordinary recovery still conservatively merges partial facts.
    package func synchronizeHostGuest(_ id: String, reservation: Reservation, state status: State) {
        inventory.withLock { state in
            let old = state.entries[id]
            state.clock &+= 1
            state.entries[id] = Entry(reservation: reservation, state: status,
                background: old?.background ?? false, priority: old?.priority ?? 0, lastUse: state.clock)
        }
    }

    /// Rebind a reserved workload and its host guest entry to an authoritative runtime session ID.
    package func rebindGuestKey(_ oldGuestId: String, to newGuestId: String, workloadId: String) throws {
        guard oldGuestId != newGuestId else { return }
        try inventory.withLock { state in
            guard state.entries[newGuestId] == nil else {
                throw LiveRuntimeError.invalidInput("Invalid admission identity")
            }
            if let entry = state.entries.removeValue(forKey: oldGuestId) {
                state.entries[newGuestId] = entry
            }
            if var oldMap = state.guestWorkloads.removeValue(forKey: oldGuestId) {
                if let existingWorkload = oldMap.removeValue(forKey: workloadId) {
                    let rebound = WorkloadBudget(
                        workloadId: existingWorkload.workload.workloadId,
                        guestId: newGuestId,
                        kind: existingWorkload.workload.kind,
                        hostGuestReservation: existingWorkload.workload.hostGuestReservation,
                        guestInternalRAMBytes: existingWorkload.workload.guestInternalRAMBytes,
                        guestInternalDiskBytes: existingWorkload.workload.guestInternalDiskBytes,
                        requiresExclusiveForeground: existingWorkload.workload.requiresExclusiveForeground,
                        measured: existingWorkload.workload.measured
                    )
                    var newMap = state.guestWorkloads[newGuestId] ?? [:]
                    newMap[workloadId] = WorkloadEntry(workload: rebound, state: existingWorkload.state)
                    state.guestWorkloads[newGuestId] = newMap
                }
                if !oldMap.isEmpty {
                    state.guestWorkloads[oldGuestId] = oldMap
                }
            }
        }
    }

    public func updateWorkloadState(_ workloadId: String, on guestId: String, state status: State) {
        inventory.withLock { state in
            state.guestWorkloads[guestId]?[workloadId]?.state = status
            if let guestMap = state.guestWorkloads[guestId], !guestMap.isEmpty {
                state.entries[guestId]?.state = Self.activity(
                    running: guestMap.values.contains { $0.state == .running },
                    paused: guestMap.values.contains { $0.state == .paused })
            }
        }
    }

    public func releaseWorkload(_ workloadId: String, on guestId: String, releaseHostIfIdle: Bool = false) {
        inventory.withLock { state in
            state.guestWorkloads[guestId]?[workloadId] = nil
            if state.guestWorkloads[guestId]?.isEmpty == true {
                state.guestWorkloads[guestId] = nil
                if releaseHostIfIdle {
                    state.entries[guestId] = nil
                }
            }
        }
    }

    package static func resolveAvailableCapacity(
        important: Int64?,
        available: Int?,
        fileSystemFree: UInt64?
    ) -> UInt64? {
        if let important, important > 0 { return UInt64(important) }
        if let available, available > 0 { return UInt64(available) }
        if let fileSystemFree { return fileSystemFree }
        if important == 0 || available == 0 { return 0 }
        return nil
    }

    public static func availableCapacity(at url: URL) -> UInt64? {
        var parent = url.standardizedFileURL.resolvingSymlinksInPath()
        while !FileManager.default.fileExists(atPath: parent.path) {
            let next = parent.deletingLastPathComponent()
            guard next.path != parent.path else { return nil }
            parent = next
        }
        parent = parent.resolvingSymlinksInPath()
        let values = try? parent.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        let important = values?.volumeAvailableCapacityForImportantUsage
        let available = values?.volumeAvailableCapacity
        if let resolved = resolveAvailableCapacity(important: important, available: available, fileSystemFree: nil),
           resolved > 0 {
            return resolved
        }
        let fileSystemFree = (try? FileManager.default.attributesOfFileSystem(forPath: parent.path))?[.systemFreeSize] as? NSNumber
        return resolveAvailableCapacity(
            important: important,
            available: available,
            fileSystemFree: fileSystemFree?.uint64Value
        )
    }

    private func usage(_ state: Inventory) -> Usage {
        var ram = Self.baselineBytes, growth: UInt64 = 0, heavy = 0
        for entry in state.entries.values {
            growth = growth.addingSaturated(entry.reservation.growthBytes)
            ram = faber_host_charge_v1(ram, entry.reservation.ramBytes, entry.state == .suspended)
            heavy = Int(faber_host_charge_v1(UInt64(heavy), entry.reservation.heavy ? 1 : 0, entry.state == .suspended))
        }
        return Usage(memoryCeilingBytes: ceilingBytes, reservedBytes: ram, cloneGrowthBytes: growth,
                     activeHeavyVMs: heavy, maxActiveHeavyVMs: maxActiveHeavyVMs, pressure: state.pressure)
    }

    package func diskBudget(at url: URL?) -> UInt64 {
        guard let available = capacity(url ?? volume), available >= Self.diskFloorBytes else { return 0 }
        return available - Self.diskFloorBytes
    }

    public var usage: Usage { inventory.withLock { usage($0) } }

    private enum HostDecision: UInt8 {
        case allow = 0, pressure, slots, memory, unknownDisk, disk
    }

    private static func pressureCode(_ pressure: Pressure) -> UInt8 {
        switch pressure {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }

    // Keep the lock, inventory and volume probes in Swift. The preflight flow
    // checks disk first and queues shortages, whereas direct admission refuses.
    private func hostDecision(_ current: Usage, heavy: Bool, adding ram: UInt64,
                              checkDisk: Bool = false, available: UInt64? = nil,
                              required: UInt64 = 0) -> HostDecision {
        let code = faber_admission_v1(
            Self.pressureCode(current.pressure), heavy ? 1 : 0,
            UInt64(current.activeHeavyVMs), UInt64(current.maxActiveHeavyVMs),
            current.reservedBytes, ram, current.memoryCeilingBytes,
            checkDisk ? (available == nil ? 1 : 2) : 0, available ?? 0, required)
        return HostDecision(rawValue: code) ?? .pressure
    }

    private func check(_ state: Inventory, adding ram: UInt64, heavy: Bool, growth: UInt64, at url: URL?,
                       checkDisk: Bool = true) throws {
        let current = usage(state)
        let required = Self.diskFloorBytes.addingSaturated(current.cloneGrowthBytes).addingSaturated(growth)
        let available = checkDisk ? capacity(url ?? volume) : nil
        let reason: String
        switch hostDecision(current, heavy: heavy, adding: ram, checkDisk: checkDisk,
                            available: available, required: required) {
        case .allow: return
        case .pressure: reason = "Critical memory pressure"
        case .slots: reason = "Heavy VM limit reached"
        case .memory: reason = "Managed RAM ceiling exceeded"
        case .unknownDisk: reason = "Cannot determine APFS capacity"
        case .disk: reason = "Insufficient APFS copy-on-write headroom"
        }
        throw Refusal(reason: reason, usage: current, requestedBytes: ram, requiredDiskBytes: required,
                      availableDiskBytes: available)
    }

    public func admit(_ reservation: Reservation, id: String, at url: URL? = nil) throws {
        try inventory.withLock { state in
            guard !id.isEmpty, state.entries[id] == nil else { throw LiveRuntimeError.invalidInput("Duplicate admission") }
            try check(state, adding: reservation.ramBytes, heavy: reservation.heavy,
                      growth: reservation.growthBytes, at: url, checkDisk: true)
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
            let existing = state.entries[id]
            let plan = faber_host_resume_v1(existing != nil, existing?.state == .running, existing?.state == .suspended)
            guard plan != 0, let entry = existing else {
                throw LiveRuntimeError.invalidInput("Guest is not paused or suspended")
            }
            if plan == 2 {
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
            let code = Self.pressureCode(pressure)
            // Flip the sign bit to encode signed priorities in unsigned sort order.
            func rank(_ priority: Int) -> UInt64 {
                UInt64(bitPattern: Int64(priority)) ^ (UInt64(1) << 63)
            }
            let candidate = state.entries.filter {
                faber_evictable_v1(code, $0.value.background ? 1 : 0,
                                   $0.value.state == .suspended ? 1 : 0,
                                   $0.value.reservation.platform == .web ? 1 : 0) == 1
            }.min { lhs, rhs in
                faber_evict_before_v1(code, rank(lhs.value.priority), lhs.value.lastUse,
                                      rank(rhs.value.priority), rhs.value.lastUse) == 1
            }
            return candidate.map { Eviction(id: $0.key, pressure: pressure, lastUse: $0.value.lastUse) }
        }
    }

    public func isCurrent(_ eviction: Eviction) -> Bool {
        inventory.withLock { state in
            guard let entry = state.entries[eviction.id] else { return false }
            return faber_host_victim_v1(state.pressure == eviction.pressure, entry.lastUse == eviction.lastUse,
                                        entry.background, entry.state == .suspended)
        }
    }
}

/// Persistent reservation coordinator hook allowing `LocalVMManager` (in `FaberRuntime`)
/// to commit durable pre-launch leases through `GuestScheduler` (in `FaberDaemonCore`).
public protocol VMReservationCoordinator: Sendable {
    func reserveVMStart(
        platform: FaberPlatform,
        guestId: String,
        hostGuestRAMBytes: UInt64?,
        at volumeURL: URL
    ) throws -> String
    func confirmVMStarted(
        leaseId: String,
        guestId: String,
        configuredRAMBytes: UInt64,
        processId: Int32?,
        processIdentity: String?
    ) throws
    func failVMStart(leaseId: String, confirmedNotRunning: Bool) throws
    func confirmVMStopped(platform: FaberPlatform, guestId: String, verified: Bool) throws
    func confirmVMStopped(
        leaseId: String,
        platform: FaberPlatform,
        guestId: String,
        verified: Bool,
        expectedProcessIdentity: String?
    ) throws
}

public extension VMReservationCoordinator {
    func confirmVMStopped(
        leaseId: String,
        platform: FaberPlatform,
        guestId: String,
        verified: Bool,
        expectedProcessIdentity: String?
    ) throws {
        try confirmVMStopped(platform: platform, guestId: guestId, verified: verified)
    }
}

private extension UInt64 {
    func addingSaturated(_ rhs: UInt64) -> UInt64 {
        let (result, overflow) = addingReportingOverflow(rhs)
        return overflow ? .max : result
    }
}
