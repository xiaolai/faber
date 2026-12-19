import Dispatch
import FaberProtocol
import Foundation
import Synchronization
#if FABER_RUST_CORE
import FaberRust
#endif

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

        public static func defaultInternalRAM(for kind: WorkloadKind) -> UInt64 {
            switch kind {
            case .browserSafari, .browserChrome, .browserFirefox:
                return 1 * ResourceGovernor.gib
            case .browserPreview:
                return 768 * ResourceGovernor.mib
            case .native:
                return 512 * ResourceGovernor.mib
            case .vmGuest:
                return 256 * ResourceGovernor.mib
            }
        }

        public static func defaultInternalDisk(for kind: WorkloadKind) -> UInt64 {
            switch kind {
            case .browserSafari, .browserChrome, .browserFirefox:
                return 512 * ResourceGovernor.mib
            case .browserPreview:
                return 384 * ResourceGovernor.mib
            case .native:
                return 256 * ResourceGovernor.mib
            case .vmGuest:
                return 256 * ResourceGovernor.mib
            }
        }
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
        public var heavy: Bool { ramBytes > 0 && [.macos, .windows, .linux].contains(platform) }

        public init(platform: FaberPlatform, guestRAMBytes: UInt64? = nil, remoteDesktop: Bool = false) {
            self.platform = platform
            // An SSH desktop still owns a foreground lease and workload budget,
            // but it neither boots a local VM nor grows a local VM image.
            if remoteDesktop && (platform == .macos || platform == .windows) {
                ramBytes = 0
                growthBytes = 0
                return
            }
            switch platform {
            case .macos, .windows, .linux:
                ramBytes = (guestRAMBytes ?? 8 * gib).addingSaturated(gib)
                growthBytes = 10 * gib
            case .ios, .android, .harmony:
                ramBytes = (guestRAMBytes ?? 2 * gib).addingSaturated(gib / 2)
                growthBytes = 4 * gib
            case .web:
                // Conservative non-zero reservation ceiling for browser workloads; never zero-cost.
                ramBytes = guestRAMBytes ?? WorkloadBudget.defaultInternalRAM(for: .browserPreview)
                growthBytes = WorkloadBudget.defaultInternalDisk(for: .browserPreview)
            }
        }
    }

    /// Exact host RAM budget policy:
    /// limit = max(0, min(ram * 0.6, ram - 10 GiB)),
    /// 2 GiB base overhead, 9 GiB per default 8 GiB desktop guest, max 2 heavy concurrent guests.
    /// Produces [0, 1, 1, 2, 2, 2] for 16, 24, 32, 48, 64, 128 GiB.
    public static func memoryCeilingBytes(for physicalRAM: UInt64) -> UInt64 {
        min(physicalRAM / 5 * 3 + physicalRAM % 5 * 3 / 5, physicalRAM - min(physicalRAM, 10 * gib))
    }

    public static func defaultDesktopGuestSlots(physicalRAM: UInt64, maxActiveHeavyVMs: Int = 2) -> Int {
        let cap = min(2, max(0, maxActiveHeavyVMs))
        let limit = memoryCeilingBytes(for: physicalRAM)
        guard limit > baselineBytes else { return 0 }
        let usable = limit - baselineBytes
        let slots = Int(usable / defaultDesktopGuestBytes)
        return min(cap, max(0, slots))
    }

    public var defaultDesktopGuestSlots: Int {
        let limit = ceilingBytes
        guard limit > Self.baselineBytes else { return 0 }
        let usable = limit - Self.baselineBytes
        return min(maxActiveHeavyVMs, max(0, Int(usable / Self.defaultDesktopGuestBytes)))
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
        self.maxActiveHeavyVMs = min(2, max(1, maxActiveHeavyVMs))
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
            if entry.state != .suspended {
                ram = ram.addingSaturated(entry.workload.guestInternalRAMBytes)
            }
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
            if id == excludingGuest { continue }
            if entry.state == .running || entry.state == .paused {
                items.append(ReclaimableItem(
                    id: id,
                    guestId: id,
                    action: entry.background ? "suspend" : "stop",
                    reclaimableRAMBytes: entry.reservation.ramBytes,
                    reclaimableDiskBytes: entry.background ? 0 : entry.reservation.growthBytes
                ))
            } else if entry.state == .suspended, entry.reservation.growthBytes > 0 {
                items.append(ReclaimableItem(
                    id: id,
                    guestId: id,
                    action: "stop",
                    reclaimableRAMBytes: 0,
                    reclaimableDiskBytes: entry.reservation.growthBytes
                ))
            }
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

        // Incremental host cost: counted ONCE per physical guest.
        let incrementalHostRAM: UInt64
        let incrementalHostDisk: UInt64
        let addsHeavyVM: Bool
        if let existing = existingGuest {
            switch existing.state {
            case .running, .paused:
                incrementalHostRAM = 0
                incrementalHostDisk = 0
                addsHeavyVM = false
            case .suspended:
                incrementalHostRAM = existing.reservation.ramBytes
                incrementalHostDisk = 0
                addsHeavyVM = existing.reservation.heavy
            }
        } else {
            incrementalHostRAM = workload.hostGuestReservation.ramBytes
            incrementalHostDisk = workload.hostGuestReservation.growthBytes
            addsHeavyVM = workload.hostGuestReservation.heavy
        }

        let reclaimable = reclaimableItems(state, excludingGuest: reusedGuestId)

        // 1. Unmeasured workload must never pretend to be zero-cost.
        if !workload.measured && (workload.guestInternalRAMBytes == 0 || workload.guestInternalDiskBytes == 0) {
            return PreflightResult(
                availability: .unavailable,
                displayState: .unavailable,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: nil,
                remediation: "Unmeasured workload requires a non-zero conservative RAM and disk ceiling before admission.",
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }

        // 2. Permanent hard-ceiling rejections (must reject immediately, never queue).
        let hostUsableRAM = ceilingBytes > Self.baselineBytes ? ceilingBytes - Self.baselineBytes : 0
        if existingGuest == nil {
            if workload.hostGuestReservation.ramBytes > hostUsableRAM {
                return PreflightResult(
                    availability: .rejected,
                    displayState: .unavailable,
                    reusedGuestId: nil,
                    incrementalHostRAMBytes: incrementalHostRAM,
                    incrementalHostDiskBytes: incrementalHostDisk,
                    incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                    incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                    exclusiveDisplayLockedBy: activeForegroundJob,
                    queueReason: nil,
                    remediation: "Requested guest RAM (\(workload.hostGuestReservation.ramBytes) bytes) permanently exceeds host usable RAM ceiling (\(hostUsableRAM) bytes). Reduce guest memory or use a host with more RAM.",
                    reclaimable: reclaimable,
                    usageSnapshot: current
                )
            }
            if workload.hostGuestReservation.heavy && maxActiveHeavyVMs == 0 {
                return PreflightResult(
                    availability: .rejected,
                    displayState: .unavailable,
                    reusedGuestId: nil,
                    incrementalHostRAMBytes: incrementalHostRAM,
                    incrementalHostDiskBytes: incrementalHostDisk,
                    incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                    incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                    exclusiveDisplayLockedBy: activeForegroundJob,
                    queueReason: nil,
                    remediation: "Host policy allows 0 heavy desktop VMs.",
                    reclaimable: reclaimable,
                    usageSnapshot: current
                )
            }
        }
        if workload.guestInternalRAMBytes > guestInternal.internalRAMBudgetBytes {
            return PreflightResult(
                availability: .rejected,
                displayState: .unavailable,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: nil,
                remediation: "Workload internal RAM (\(workload.guestInternalRAMBytes) bytes) exceeds guest hard ceiling (\(guestInternal.internalRAMBudgetBytes) bytes).",
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }
        if workload.guestInternalDiskBytes > guestInternal.internalDiskBudgetBytes {
            return PreflightResult(
                availability: .rejected,
                displayState: .unavailable,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: nil,
                remediation: "Workload temp disk (\(workload.guestInternalDiskBytes) bytes) exceeds guest temp disk ceiling (\(guestInternal.internalDiskBudgetBytes) bytes).",
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }

        // 3. Disk headroom MUST be known and sufficient before admitting heavy or formal workloads.
        let requiredDisk = Self.diskFloorBytes
            .addingSaturated(current.cloneGrowthBytes)
            .addingSaturated(incrementalHostDisk)
            .addingSaturated(workload.guestInternalDiskBytes)
        let availableDisk = capacity(url ?? volume)
        guard let availableDisk else {
            return PreflightResult(
                availability: .unavailable,
                displayState: .unavailable,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: nil,
                remediation: "Disk headroom is unknown; verify APFS volume availability before launching heavy or browser jobs.",
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }
        if availableDisk < requiredDisk {
            return PreflightResult(
                availability: .unavailable,
                displayState: .unavailable,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: nil,
                remediation: "Insufficient disk headroom (\(availableDisk) < \(requiredDisk) bytes). Free disk space or stop suspended clones.",
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }

        // 4. Critical memory pressure blocks new starts.
        let admission = hostDecision(current, heavy: addsHeavyVM, adding: incrementalHostRAM)
        if admission == .pressure {
            return PreflightResult(
                availability: .unavailable,
                displayState: .unavailable,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: nil,
                remediation: "Critical host memory pressure; suspend or stop active guests and retry.",
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }

        // 5. Temporary shortages -> queue (never preempt active session).
        if workload.requiresExclusiveForeground, let holder = activeForegroundJob, holder != workload.workloadId {
            return PreflightResult(
                availability: .queued,
                displayState: .queued,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: holder,
                queueReason: "Foreground display lock on guest '\(workload.guestId)' is held by '\(holder)'",
                remediation: nil,
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }
        if admission == .slots {
            return PreflightResult(
                availability: .queued,
                displayState: .queued,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: "Heavy VM concurrency limit (\(maxActiveHeavyVMs)) temporarily reached",
                remediation: nil,
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }
        if admission == .memory {
            return PreflightResult(
                availability: .queued,
                displayState: .queued,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: "Host RAM ceiling temporarily reached by other active guests",
                remediation: nil,
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }
        if guestInternal.internalRAMReservedBytes.addingSaturated(workload.guestInternalRAMBytes) > guestInternal.internalRAMBudgetBytes {
            return PreflightResult(
                availability: .queued,
                displayState: .queued,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: "Guest '\(workload.guestId)' internal RAM budget temporarily exhausted",
                remediation: nil,
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }
        if guestInternal.internalDiskReservedBytes.addingSaturated(workload.guestInternalDiskBytes) > guestInternal.internalDiskBudgetBytes {
            return PreflightResult(
                availability: .queued,
                displayState: .queued,
                reusedGuestId: reusedGuestId,
                incrementalHostRAMBytes: incrementalHostRAM,
                incrementalHostDiskBytes: incrementalHostDisk,
                incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
                incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
                exclusiveDisplayLockedBy: activeForegroundJob,
                queueReason: "Guest '\(workload.guestId)' temp disk budget temporarily exhausted",
                remediation: nil,
                reclaimable: reclaimable,
                usageSnapshot: current
            )
        }

        // 6. Ready for immediate atomic admission.
        return PreflightResult(
            availability: .available,
            displayState: existingGuest?.state == .suspended ? .suspended : .live,
            reusedGuestId: reusedGuestId,
            incrementalHostRAMBytes: incrementalHostRAM,
            incrementalHostDiskBytes: incrementalHostDisk,
            incrementalGuestRAMBytes: workload.guestInternalRAMBytes,
            incrementalGuestDiskBytes: workload.guestInternalDiskBytes,
            exclusiveDisplayLockedBy: activeForegroundJob,
            queueReason: nil,
            remediation: nil,
            reclaimable: reclaimable,
            usageSnapshot: current
        )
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
    public func recoverWorkload(_ workload: WorkloadBudget, state status: State) {
        inventory.withLock { state in
            state.clock &+= 1
            if let existing = state.entries[workload.guestId] {
                // Keep the more resource-conservative host state (running/paused over suspended)
                // and preserve the higher configured RAM/disk reservation so warm reuse never
                // downgrades a custom-memory guest (e.g. 16 GiB) back to default (8 GiB).
                let mergedState: State = (existing.state == .running || status == .running) ? .running
                    : (existing.state == .paused || status == .paused) ? .paused : .suspended
                let keepIncoming = workload.hostGuestReservation.ramBytes > existing.reservation.ramBytes
                    || workload.hostGuestReservation.growthBytes > existing.reservation.growthBytes
                var updated = Entry(
                    reservation: keepIncoming ? workload.hostGuestReservation : existing.reservation,
                    state: mergedState,
                    background: existing.background,
                    priority: existing.priority,
                    lastUse: state.clock
                )
                updated.state = mergedState
                state.entries[workload.guestId] = updated
            } else {
                state.entries[workload.guestId] = Entry(
                    reservation: workload.hostGuestReservation,
                    state: status,
                    lastUse: state.clock
                )
            }
            var guestMap = state.guestWorkloads[workload.guestId] ?? [:]
            guestMap[workload.workloadId] = WorkloadEntry(workload: workload, state: status)
            state.guestWorkloads[workload.guestId] = guestMap
        }
    }

    /// Idempotently recover an active physical host guest (even if currently idle with 0 active workloads)
    /// so custom-RAM warm VMs retain their configured host reservation across restarts.
    public func recoverHostGuest(_ guestId: String, reservation: Reservation, state status: State) {
        inventory.withLock { state in
            state.clock &+= 1
            if let existing = state.entries[guestId] {
                let mergedState: State = (existing.state == .running || status == .running) ? .running
                    : (existing.state == .paused || status == .paused) ? .paused : .suspended
                let keepIncoming = reservation.ramBytes > existing.reservation.ramBytes
                    || reservation.growthBytes > existing.reservation.growthBytes
                state.entries[guestId] = Entry(
                    reservation: keepIncoming ? reservation : existing.reservation,
                    state: mergedState,
                    background: existing.background,
                    priority: existing.priority,
                    lastUse: state.clock
                )
            } else {
                state.entries[guestId] = Entry(
                    reservation: reservation,
                    state: status,
                    lastUse: state.clock
                )
            }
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
                let allSuspended = guestMap.values.allSatisfy { $0.state == .suspended }
                let anyRunning = guestMap.values.contains { $0.state == .running }
                if allSuspended {
                    state.entries[guestId]?.state = .suspended
                } else if anyRunning {
                    state.entries[guestId]?.state = .running
                } else {
                    state.entries[guestId]?.state = .paused
                }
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

    package func diskBudget(at url: URL?) -> UInt64 {
        guard let available = capacity(url ?? volume), available >= Self.diskFloorBytes else { return 0 }
        return available - Self.diskFloorBytes
    }

    public var usage: Usage { inventory.withLock { usage($0) } }

    private enum HostDecision: UInt8 {
        case allow = 0, pressure, slots, memory, unknownDisk, disk
    }

    #if FABER_RUST_CORE
    private static func pressureCode(_ pressure: Pressure) -> UInt8 {
        switch pressure {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }
    #endif

    // Keep the lock, inventory and volume probes in Swift. The preflight flow
    // checks disk first and queues shortages, whereas direct admission refuses.
    private func hostDecision(_ current: Usage, heavy: Bool, adding ram: UInt64,
                              checkDisk: Bool = false, available: UInt64? = nil,
                              required: UInt64 = 0) -> HostDecision {
        #if FABER_RUST_CORE
        let code = faber_admission_v1(
            Self.pressureCode(current.pressure), heavy ? 1 : 0,
            UInt64(current.activeHeavyVMs), UInt64(current.maxActiveHeavyVMs),
            current.reservedBytes, ram, current.memoryCeilingBytes,
            checkDisk ? (available == nil ? 1 : 2) : 0, available ?? 0, required)
        return HostDecision(rawValue: code) ?? .pressure
        #else
        if current.pressure == .critical { return .pressure }
        if heavy && current.activeHeavyVMs >= current.maxActiveHeavyVMs { return .slots }
        if current.reservedBytes.addingSaturated(ram) > current.memoryCeilingBytes { return .memory }
        if checkDisk && available == nil { return .unknownDisk }
        if let available, available < required { return .disk }
        return .allow
        #endif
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
            #if FABER_RUST_CORE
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
            #else
            guard pressure != .normal else { return nil }
            let candidate = state.entries.filter {
                $0.value.background && $0.value.state != .suspended && $0.value.reservation.platform != .web
            }.min { lhs, rhs in
                if pressure == .critical, lhs.value.priority != rhs.value.priority {
                    return lhs.value.priority < rhs.value.priority
                }
                return lhs.value.lastUse < rhs.value.lastUse
            }
            #endif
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
}

private extension UInt64 {
    func addingSaturated(_ rhs: UInt64) -> UInt64 {
        let (result, overflow) = addingReportingOverflow(rhs)
        return overflow ? .max : result
    }
}
