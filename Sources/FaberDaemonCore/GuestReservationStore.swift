import FaberProtocol
import FaberRuntime
import Foundation
import FaberRust

/// Dedicated crash-safe SQLite store for two-layer host/guest resource reservations.
/// Kept separate from `SQLiteLedger` and `DesignLedger` so scheduling & recovery
/// never contend on design-operation or session-event locks.
public final class GuestReservationStore: @unchecked Sendable {
    public enum ReservationState: String, Codable, Equatable, Sendable, CaseIterable {
        case queued
        case reserving
        case running
        case paused
        case suspended
        case unverified
        case reprobeRequired
        case cancelled
        case released

        var wireCode: UInt8 {
            switch self {
            case .queued: 0
            case .reserving: 1
            case .running: 2
            case .paused: 3
            case .suspended: 4
            case .unverified: 5
            case .reprobeRequired: 6
            case .cancelled: 7
            case .released: 8
            }
        }
        public var isActive: Bool { faber_occupancy_v1(wireCode) & 1 != 0 }
        public var holdsResources: Bool { faber_occupancy_v1(wireCode) & 2 != 0 }
        public var holdsForeground: Bool { faber_occupancy_v1(wireCode) & 4 != 0 }
    }

    public struct Record: Codable, Equatable, Sendable {
        public let host: String
        public let guest: String
        public let platform: FaberPlatform
        public let workloadKind: ResourceGovernor.WorkloadKind
        public let bootGeneration: UInt64
        var pendingVMStart: Bool {
            host == "local" && workloadKind == .vmGuest && jobId == "vm-start-\(guest)" && state == .reserving
        }
        public let jobId: String
        public let leaseId: String
        public var ramReservedBytes: UInt64
        public var diskReservedBytes: UInt64
        public var guestInternalRAMBytes: UInt64
        public var guestInternalDiskBytes: UInt64
        public let requiresForeground: Bool
        public var measured: Bool
        public var state: ReservationState
        public let createdAtMs: Int64
        public var updatedAtMs: Int64
        public var configuredHostRAMBytes: UInt64?
        public var processId: Int32?
        public var processIdentity: String?
        public var cancelRequested: Bool

        public init(
            host: String = "local",
            guest: String,
            platform: FaberPlatform,
            workloadKind: ResourceGovernor.WorkloadKind,
            bootGeneration: UInt64,
            jobId: String,
            leaseId: String,
            ramReservedBytes: UInt64,
            diskReservedBytes: UInt64,
            guestInternalRAMBytes: UInt64,
            guestInternalDiskBytes: UInt64,
            requiresForeground: Bool = true,
            measured: Bool = false,
            state: ReservationState,
            createdAtMs: Int64 = 0,
            updatedAtMs: Int64 = 0,
            configuredHostRAMBytes: UInt64? = nil,
            processId: Int32? = nil,
            processIdentity: String? = nil,
            cancelRequested: Bool = false
        ) {
            self.host = host
            self.guest = guest
            self.platform = platform
            self.workloadKind = workloadKind
            self.bootGeneration = bootGeneration
            self.jobId = jobId
            self.leaseId = leaseId
            self.ramReservedBytes = ramReservedBytes
            self.diskReservedBytes = diskReservedBytes
            self.guestInternalRAMBytes = guestInternalRAMBytes
            self.guestInternalDiskBytes = guestInternalDiskBytes
            self.requiresForeground = requiresForeground
            self.measured = measured
            self.state = state
            self.createdAtMs = createdAtMs
            self.updatedAtMs = updatedAtMs
            self.configuredHostRAMBytes = configuredHostRAMBytes
            self.processId = processId
            self.processIdentity = processIdentity
            self.cancelRequested = cancelRequested
        }
    }

    /// Durable physical VM guest instance record persisted independently of individual job leases,
    /// so custom configured RAM (e.g. 16 GiB) and process identity survive job exits, warm reuse,
    /// and daemon restarts without reverting to default 8 GiB.
    public struct GuestInstance: Codable, Equatable, Sendable {
        public let host: String
        public let guest: String
        public let platform: FaberPlatform
        public let bootGeneration: UInt64
        public var configuredRAMBytes: UInt64
        public var hostRAMReservedBytes: UInt64
        public var hostDiskReservedBytes: UInt64
        public var processId: Int32?
        public var processIdentity: String?
        public var state: ReservationState
        public var updatedAtMs: Int64

        public init(
            host: String = "local",
            guest: String,
            platform: FaberPlatform,
            bootGeneration: UInt64,
            configuredRAMBytes: UInt64,
            hostRAMReservedBytes: UInt64,
            hostDiskReservedBytes: UInt64,
            processId: Int32? = nil,
            processIdentity: String? = nil,
            state: ReservationState,
            updatedAtMs: Int64 = 0
        ) {
            self.host = host
            self.guest = guest
            self.platform = platform
            self.bootGeneration = bootGeneration
            self.configuredRAMBytes = configuredRAMBytes
            self.hostRAMReservedBytes = hostRAMReservedBytes
            self.hostDiskReservedBytes = hostDiskReservedBytes
            self.processId = processId
            self.processIdentity = processIdentity
            self.state = state
            self.updatedAtMs = updatedAtMs
        }
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case sqlite(String)
        case capacityInsufficient(String)
        case staleStopReceipt
        case notFound(String)
        case invalidRecord(String)
        case foregroundContended(host: String, guest: String, holderLeaseId: String?)

        public var errorDescription: String? {
            switch self {
            case .sqlite(let detail):
                return detail
            case .capacityInsufficient(let reason):
                return reason
            case .staleStopReceipt:
                return "Guest stop receipt is stale and no longer matches the active reservation."
            case .notFound(let id):
                return "Guest reservation '\(id)' was not found."
            case .invalidRecord(let detail):
                return "Invalid guest reservation record: \(detail)"
            case .foregroundContended(let host, let guest, _):
                return "Foreground guest '\(guest)' on '\(host)' is already held by another active lease."
            }
        }
    }

    public enum PromotionOutcome: Equatable, Sendable {
        case promoted(Record)
        case notEligible
        case foregroundContended(host: String, guest: String, holderLeaseId: String?)
        case capacityInsufficient(reason: String)
    }

    private let db: SQLStore
    private let lock = NSLock()
    private let nowMs: @Sendable () -> Int64

    public init(
        url: URL,
        nowMs: @escaping @Sendable () -> Int64 = {
            Int64(Date.now.timeIntervalSince1970 * 1_000)
        }
    ) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard let parent = realpath(directory.path, nil) else {
            throw Failure.sqlite("Invalid reservation store directory")
        }
        defer { free(parent) }
        let file = String(cString: parent) + "/" + url.lastPathComponent
        self.db = try SQLStore(file, guest: true, failure: Failure.sqlite)
        self.nowMs = nowMs
    }


    public func currentBootGeneration() throws -> UInt64 {
        try lock.withLock { try bootGenerationUnlocked() }
    }

    private func bootGenerationUnlocked() throws -> UInt64 {
        guard let raw = try query(.bootGeneration).first?.first.flatMap({ $0 }),
              let value = UInt64(raw) else {
            throw Failure.invalidRecord("Missing boot_generation")
        }
        return value
    }

    @discardableResult
    public func advanceBootGeneration() throws -> UInt64 {
        try transaction {
            guard let raw = try query(.bootGeneration).first?.first.flatMap({ $0 }),
                  let current = UInt64(raw) else {
                throw Failure.invalidRecord("Missing boot_generation")
            }
            let next = current &+ 1
            try query(.setBootGeneration, [String(next)])
            // A CLI launch can straddle daemon boot. Move both rows together so
            // the launcher can acknowledge the same lease without a fencing gap.
            let generation = [String(next), String(current)]
            try query(.carryPendingStarts, generation)
            try query(.carryStartingInstances, generation)
            return next
        }
    }

    @discardableResult
    public func insert(_ record: Record) throws -> Record {
        try insert(record, admission: nil)
    }

    /// A physical host charge is shared by all jobs on one guest. A separate
    /// process can have an empty governor even when the guest is already warm.
    struct Admission {
        let instance: GuestInstance
        let ramLimit: UInt64
        let diskLimit: UInt64
        let heavyLimit: Int
        let guestRAMLimit: UInt64
        let guestDiskLimit: UInt64
        let guestRAM: UInt64
        let guestDisk: UInt64
    }

    func checkCapacity(_ admission: Admission) throws {
        try lock.withLock { _ = try checkedInstanceUnlocked(admission) }
    }

    private func checkedInstanceUnlocked(_ admission: Admission) throws -> GuestInstance {
        var instance = admission.instance
        if let prior = try fetchGuestInstanceUnlocked(host: instance.host, guest: instance.guest) {
            instance.configuredRAMBytes = faber_retained_v1(prior.state.holdsResources, prior.configuredRAMBytes, instance.configuredRAMBytes)
            instance.hostRAMReservedBytes = faber_retained_v1(prior.state.holdsResources, prior.hostRAMReservedBytes, instance.hostRAMReservedBytes)
            instance.hostDiskReservedBytes = faber_retained_v1(prior.state.holdsResources, prior.hostDiskReservedBytes, instance.hostDiskReservedBytes)
            if prior.state.holdsForeground { instance.state = prior.state }
        }
        let totals = try query(.hostTotals, [instance.host, instance.guest])
        guard let row = totals.first, row.count == 6 else { throw Failure.invalidRecord("Missing capacity totals") }
        func used(_ index: Int) throws -> UInt64 {
            guard let value = row[index].flatMap(UInt64.init) else { throw Failure.invalidRecord("Invalid capacity total") }
            return value
        }
        let verdict = try faber_capacity_v1(
            faber_capacity_fits_v1(admission.ramLimit, used(0), instance.hostRAMReservedBytes, 0, 0),
            faber_capacity_fits_v1(admission.diskLimit, used(1), instance.hostDiskReservedBytes, used(5), admission.guestDisk),
            instance.host == "local", ProjectTargetPolicy.platformID(instance.platform),
            used(2) >= UInt64(clamping: admission.heavyLimit),
            faber_capacity_fits_v1(admission.guestRAMLimit, used(3), admission.guestRAM, 0, 0),
            faber_capacity_fits_v1(admission.guestDiskLimit, used(4), admission.guestDisk, 0, 0)
        )
        if verdict != 0 {
            let labels = ["", "Host RAM", "Host disk", "Heavy VM limit", "Guest RAM", "Guest disk"]
            guard labels.indices.contains(Int(verdict)) else { throw Failure.invalidRecord("Unknown capacity decision") }
            throw Failure.capacityInsufficient(labels[Int(verdict)] + " exhausted in reservation store")
        }
        return instance
    }

    /// Claim the suspended guest and its original foreground lock before
    /// dispatching the resume. A crash after this commit retains the RAM.
    func reserveResume(_ record: Record, admission: Admission) throws {
        try transaction {
            guard faber_resource_resume_claim_v1(record.state == .suspended,
                  try fetchRecordUnlocked(leaseId: record.leaseId) == record,
                  try bootGenerationUnlocked() == record.bootGeneration) else {
                throw Failure.invalidRecord("Suspended lease changed during resume")
            }
            if record.requiresForeground, let holder = try activeForegroundRecordUnlocked(
                host: record.host, guest: record.guest, bootGeneration: nil
            ) {
                throw Failure.foregroundContended(host: record.host, guest: record.guest, holderLeaseId: holder.leaseId)
            }
            var instance = try checkedInstanceUnlocked(admission)
            instance.state = .unverified
            _ = try upsertGuestInstanceUnlocked(instance)
            try query(.markReservationUnverified, [String(instance.hostRAMReservedBytes), String(admission.guestRAM), String(nowMs()), record.leaseId])
        }
    }

    @discardableResult
    func insert(_ record: Record, admission: Admission?) throws -> Record {
        guard faber_resource_lease_fields_v1(!record.host.isEmpty, !record.guest.isEmpty, !record.jobId.isEmpty, !record.leaseId.isEmpty) else {
            throw Failure.invalidRecord("Reservation host, guest, jobId, and leaseId must be non-empty")
        }
        return try transaction {
            if faber_resource_foreground_claim_v1(record.requiresForeground, record.state.holdsForeground) {
                if let holder = try activeForegroundRecordUnlocked(
                    host: record.host,
                    guest: record.guest,
                    bootGeneration: admission == nil ? record.bootGeneration : nil
                ), holder.leaseId != record.leaseId {
                    throw Failure.foregroundContended(
                        host: record.host,
                        guest: record.guest,
                        holderLeaseId: holder.leaseId
                    )
                }
            }
            if let admission {
                guard try bootGenerationUnlocked() == record.bootGeneration else {
                    throw Failure.capacityInsufficient("Daemon boot changed during admission. Retry.")
                }
                _ = try upsertGuestInstanceUnlocked(checkedInstanceUnlocked(admission))
            }
            let now = nowMs()
            let created = record.createdAtMs > 0 ? record.createdAtMs : now
            let updated = record.updatedAtMs > 0 ? record.updatedAtMs : now
            do {
                try query(.insertReservation, [
                    record.leaseId,
                    record.host,
                    record.guest,
                    record.platform.rawValue,
                    record.workloadKind.rawValue,
                    String(record.bootGeneration),
                    record.jobId,
                    String(record.ramReservedBytes),
                    String(record.diskReservedBytes),
                    String(record.guestInternalRAMBytes),
                    String(record.guestInternalDiskBytes),
                    record.requiresForeground ? "1" : "0",
                    record.measured ? "1" : "0",
                    record.state.rawValue,
                    String(created),
                    String(updated),
                    record.configuredHostRAMBytes.map(String.init),
                    record.processId.map(String.init),
                    record.processIdentity,
                    record.cancelRequested ? "1" : "0",
                ])
            } catch Failure.sqlite(let message) where message.contains("UNIQUE constraint failed") &&
                faber_resource_foreground_claim_v1(record.requiresForeground, record.state.holdsForeground) {
                let holder = try? activeForegroundRecordUnlocked(
                    host: record.host,
                    guest: record.guest,
                    bootGeneration: record.bootGeneration
                )
                throw Failure.foregroundContended(
                    host: record.host,
                    guest: record.guest,
                    holderLeaseId: holder?.leaseId
                )
            }
            return Record(
                host: record.host,
                guest: record.guest,
                platform: record.platform,
                workloadKind: record.workloadKind,
                bootGeneration: record.bootGeneration,
                jobId: record.jobId,
                leaseId: record.leaseId,
                ramReservedBytes: record.ramReservedBytes,
                diskReservedBytes: record.diskReservedBytes,
                guestInternalRAMBytes: record.guestInternalRAMBytes,
                guestInternalDiskBytes: record.guestInternalDiskBytes,
                requiresForeground: record.requiresForeground,
                measured: record.measured,
                state: record.state,
                createdAtMs: created,
                updatedAtMs: updated,
                configuredHostRAMBytes: record.configuredHostRAMBytes,
                processId: record.processId,
                processIdentity: record.processIdentity,
                cancelRequested: record.cancelRequested
            )
        }
    }

    @discardableResult
    public func updateState(
        leaseId: String,
        state: ReservationState,
        bootGeneration: UInt64? = nil,
        ramReservedBytes: UInt64? = nil,
        diskReservedBytes: UInt64? = nil,
        guestInternalRAMBytes: UInt64? = nil,
        guestInternalDiskBytes: UInt64? = nil,
        measured: Bool? = nil,
        guest: String? = nil,
        configuredHostRAMBytes: UInt64? = nil,
        processId: Int32? = nil,
        processIdentity: String? = nil,
        cancelRequested: Bool? = nil,
        expectedLiveStop: Record? = nil
    ) throws -> Record {
        try writeState(
            leaseId: leaseId,
            state: state,
            bootGeneration: bootGeneration,
            ramReservedBytes: ramReservedBytes,
            diskReservedBytes: diskReservedBytes,
            guestInternalRAMBytes: guestInternalRAMBytes,
            guestInternalDiskBytes: guestInternalDiskBytes,
            measured: measured,
            guest: guest,
            configuredHostRAMBytes: configuredHostRAMBytes,
            processId: processId,
            processIdentity: processIdentity,
            cancelRequested: cancelRequested,
            expectedLiveStop: expectedLiveStop
        )
    }

    /// Keep a hypervisor acknowledgement and its lease in one commit. A late
    /// callback must never resurrect a lease already released by another writer.
    @discardableResult
    func acknowledge(leaseId: String, state: ReservationState, processId: Int32? = nil,
                     processIdentity: String? = nil) throws -> Record {
        try writeState(leaseId: leaseId, state: state,
                       ramReservedBytes: state == .suspended ? 0 : nil,
                       guestInternalRAMBytes: state == .suspended ? 0 : nil,
                       processId: processId, processIdentity: processIdentity, syncGuest: true)
    }

    @discardableResult
    private func writeState(
        leaseId: String,
        state: ReservationState,
        bootGeneration: UInt64? = nil,
        ramReservedBytes: UInt64? = nil,
        diskReservedBytes: UInt64? = nil,
        guestInternalRAMBytes: UInt64? = nil,
        guestInternalDiskBytes: UInt64? = nil,
        measured: Bool? = nil,
        guest: String? = nil,
        configuredHostRAMBytes: UInt64? = nil,
        processId: Int32? = nil,
        processIdentity: String? = nil,
        cancelRequested: Bool? = nil,
        expectedLiveStop: Record? = nil,
        syncGuest: Bool = false
    ) throws -> Record {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: leaseId) else {
                throw Failure.notFound(leaseId)
            }
            if syncGuest {
                guard faber_resource_synchronize_v1(current.state.holdsResources, try bootGenerationUnlocked() == current.bootGeneration) else {
                    throw Failure.invalidRecord("Guest acknowledgement refers to a closed lease or prior boot")
                }
                try query(.updateInstanceProcess, [state.rawValue, processId.map(String.init), processIdentity, String(nowMs()),
                           current.host, current.guest, String(current.bootGeneration)])
                if db.changes == 0, try fetchGuestInstanceUnlocked(host: current.host, guest: current.guest) != nil {
                    throw Failure.invalidRecord("Guest acknowledgement belongs to a different boot")
                }
            }
            if let expectedLiveStop {
                try validateLiveStopUnlocked(expectedLiveStop, current: current, next: state)
            }
            let nextGuest = guest ?? current.guest
            let nextBoot = bootGeneration ?? current.bootGeneration
            if faber_resource_foreground_claim_v1(current.requiresForeground, state.holdsForeground) {
                if let holder = try activeForegroundRecordUnlocked(
                    host: current.host,
                    guest: nextGuest,
                    bootGeneration: nextBoot
                ), holder.leaseId != leaseId {
                    throw Failure.foregroundContended(
                        host: current.host,
                        guest: nextGuest,
                        holderLeaseId: holder.leaseId
                    )
                }
            }
            let now = nowMs()
            let nextRAM = ramReservedBytes ?? current.ramReservedBytes
            let nextDisk = diskReservedBytes ?? current.diskReservedBytes
            let nextGuestRAM = guestInternalRAMBytes ?? current.guestInternalRAMBytes
            let nextGuestDisk = guestInternalDiskBytes ?? current.guestInternalDiskBytes
            let nextMeasured = measured ?? current.measured
            let nextConfiguredRAM = configuredHostRAMBytes ?? current.configuredHostRAMBytes
            let nextPID = processId ?? current.processId
            let nextIdentity = processIdentity ?? current.processIdentity
            let nextCancel = cancelRequested ?? current.cancelRequested
            do {
                try query(.updateReservation, [
                    nextGuest,
                    state.rawValue,
                    String(nextBoot),
                    String(nextRAM),
                    String(nextDisk),
                    String(nextGuestRAM),
                    String(nextGuestDisk),
                    nextMeasured ? "1" : "0",
                    nextConfiguredRAM.map(String.init),
                    nextPID.map(String.init),
                    nextIdentity,
                    nextCancel ? "1" : "0",
                    String(now),
                    leaseId,
                ])
            } catch Failure.sqlite(let message) where message.contains("UNIQUE constraint failed") &&
                faber_resource_foreground_claim_v1(current.requiresForeground, state.holdsForeground) {
                let holder = try? activeForegroundRecordUnlocked(
                    host: current.host,
                    guest: nextGuest,
                    bootGeneration: nextBoot
                )
                throw Failure.foregroundContended(
                    host: current.host,
                    guest: nextGuest,
                    holderLeaseId: holder?.leaseId
                )
            }
            return Record(
                host: current.host,
                guest: nextGuest,
                platform: current.platform,
                workloadKind: current.workloadKind,
                bootGeneration: nextBoot,
                jobId: current.jobId,
                leaseId: current.leaseId,
                ramReservedBytes: nextRAM,
                diskReservedBytes: nextDisk,
                guestInternalRAMBytes: nextGuestRAM,
                guestInternalDiskBytes: nextGuestDisk,
                requiresForeground: current.requiresForeground,
                measured: nextMeasured,
                state: state,
                createdAtMs: current.createdAtMs,
                updatedAtMs: now,
                configuredHostRAMBytes: nextConfiguredRAM,
                processId: nextPID,
                processIdentity: nextIdentity,
                cancelRequested: nextCancel
            )
        }
    }

    private func validateLiveStopUnlocked(_ expectedLiveStop: Record, current: Record, next: ReservationState) throws {
        guard faber_resource_stop_claim_v1(expectedLiveStop == current, try bootGenerationUnlocked() == current.bootGeneration,
                  current.state.holdsResources, !next.holdsResources), let identity = current.processIdentity else {
            throw Failure.staleStopReceipt
        }
        let matches = try query(.processLeases, [identity, current.platform.rawValue])
        guard faber_resource_stop_owner_v1(!identity.isEmpty, matches.count == 1) else { throw Failure.staleStopReceipt }
    }

    /// Inspect sibling charges and commit both tiers under one SQLite writer
    /// lock. A crash cannot leave a released lease paired with an active VM
    /// solely because the process died between two independent commits.
    func settle(_ record: Record, verified: Bool, releaseHostIfIdle: Bool,
                expectedLiveStop: Record?, preLaunch: Bool = false) throws -> GuestScheduling.Exit? {
        try transaction {
            let existing = try fetchRecordUnlocked(leaseId: record.leaseId)
            guard faber_resource_settle_target_v1(existing != nil, existing?.bootGeneration == record.bootGeneration),
                  let current = existing,
                  faber_resource_settle_claim_v1(current.host == record.host, current.guest == record.guest,
                    current.processIdentity == record.processIdentity, current.processId == record.processId) else {
                throw Failure.staleStopReceipt
            }
            // A refusal only proves this job never launched. Read ownership under the
            // same SQLite write lock as settlement so another client cannot race it.
            let cold = try preLaunch && fetchGuestInstanceUnlocked(host: current.host, guest: current.guest)?.state == .reserving
            let release = faber_resource_release_idle_v1(releaseHostIfIdle, preLaunch, cold)
            return try settleUnlocked(current, verified: verified, releaseHostIfIdle: release,
                                      expectedLiveStop: expectedLiveStop)
        }
    }

    enum StartupRecovery: UInt8 { case ordinary, pending, dead, superseded }

    func reconcileStartup(_ snapshot: Record, exited: Bool) throws -> StartupRecovery {
        guard snapshot.pendingVMStart else { return .ordinary }
        return try transaction {
            let current = try fetchRecordUnlocked(leaseId: snapshot.leaseId)
            let action = faber_startup_recover_v1(snapshot.pendingVMStart, current == snapshot, exited)
            guard let result = StartupRecovery(rawValue: action) else {
                throw Failure.invalidRecord("Invalid startup recovery decision")
            }
            if result == .dead {
                _ = try settleUnlocked(snapshot, verified: true, releaseHostIfIdle: true, expectedLiveStop: nil)
            }
            return result
        }
    }

    struct StartupSnapshot {
        let original: Record?
        let owner: Record?
        let instance: GuestInstance?
    }

    /// Read all three rows at one SQLite revision. The owner can change again
    /// after this returns, so the write transaction still fences admission.
    func startupSnapshot(leaseId: String, host: String, guest: String) throws -> StartupSnapshot {
        try transaction {
            try StartupSnapshot(original: fetchRecordUnlocked(leaseId: leaseId),
                owner: activeForegroundRecordUnlocked(host: host, guest: guest, bootGeneration: nil),
                instance: fetchGuestInstanceUnlocked(host: host, guest: guest))
        }
    }

    /// Make guest readiness and the release of the launch display one commit.
    func completeStartup(leaseId: String, guest: String, ram: UInt64, pid: Int32?, identity: String?) throws -> GuestInstance {
        try transaction {
            guard let launch = try fetchRecordUnlocked(leaseId: leaseId), launch.pendingVMStart,
                  launch.guest == guest, !launch.cancelRequested,
                  launch.bootGeneration == (try bootGenerationUnlocked()),
                  var instance = try fetchGuestInstanceUnlocked(host: launch.host, guest: guest),
                  instance.bootGeneration == launch.bootGeneration, instance.state.holdsResources else {
                throw Failure.invalidRecord("Expected the guest's pending VM start reservation.")
            }
            instance.state = .running
            instance.configuredRAMBytes = ram
            instance.hostRAMReservedBytes = ResourceGovernor.Reservation(platform: launch.platform, guestRAMBytes: ram).ramBytes
            instance.processId = pid
            instance.processIdentity = identity
            instance.updatedAtMs = nowMs()
            _ = try upsertGuestInstanceUnlocked(instance)
            _ = try settleUnlocked(launch, verified: true, releaseHostIfIdle: false, expectedLiveStop: nil)
            return instance
        }
    }

    private func settleUnlocked(_ current: Record, verified: Bool, releaseHostIfIdle: Bool,
                                expectedLiveStop: Record?) throws -> GuestScheduling.Exit? {
        guard current.state.holdsResources else { return nil }
        let siblings = try query(.siblingStates, [current.host, current.guest, current.leaseId]).map { row -> ReservationState in
                guard let raw = row[0], let state = ReservationState(rawValue: raw) else {
                    throw Failure.invalidRecord("Invalid guest reservation state")
                }
                return state
            }
        let plan = try GuestScheduling.exit(verified: verified, cancelled: current.cancelRequested,
            release: releaseHostIfIdle, queued: siblings.contains(.queued),
            occupied: siblings.contains(where: \.holdsResources))
        if let expectedLiveStop {
            try validateLiveStopUnlocked(expectedLiveStop, current: current, next: plan.state)
        }
        let now = String(nowMs())
        if plan == .retain {
            try query(.flagUnverified,
                      [now, current.leaseId])
        } else {
            try query(.clearReservationResources, [plan.state.rawValue, now, current.leaseId])
        }
        let update = faber_resource_sync_instance_v1(plan == .retain, plan.releaseHostIfIdle)
        if update != 0 {
            try query(.setInstanceState,
                      [update == 1 ? "unverified" : "released", now, current.host, current.guest])
        }
        return plan
    }

    @discardableResult
    public func markCancelRequested(leaseId: String) throws -> Record {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: leaseId) else {
                throw Failure.notFound(leaseId)
            }
            let now = nowMs()
            try query(.requestCancellation, [String(now), leaseId])
            var updated = current
            updated.cancelRequested = true
            updated.updatedAtMs = now
            return updated
        }
    }

    /// Atomically cancel a still-queued lease inside `BEGIN IMMEDIATE`.
    /// Returns the updated `.cancelled` record if and only if `sqlite3_changes == 1`
    /// (i.e. the row was still in `'queued'` state); returns `nil` if another connection
    /// already promoted or transitioned the row out of `'queued'`.
    public func cancelQueuedRecord(leaseId: String) throws -> Record? {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: leaseId) else {
                throw Failure.notFound(leaseId)
            }
            guard current.state == .queued else { return nil }
            let now = nowMs()
            try query(.cancelReservation, [String(now), leaseId])
            guard db.changes == 1 else {
                return nil
            }
            var updated = current
            updated.state = .cancelled
            updated.ramReservedBytes = 0
            updated.diskReservedBytes = 0
            updated.guestInternalRAMBytes = 0
            updated.guestInternalDiskBytes = 0
            updated.cancelRequested = true
            updated.updatedAtMs = now
            return updated
        }
    }

    /// Atomically promote a queued reservation to `.reserving` inside one `BEGIN IMMEDIATE`
    /// transaction. Verifies `state = 'queued'`, `cancel_requested = 0`, `boot_generation`,
    /// foreground exclusivity, and capacity inside the same transaction; only the caller
    /// whose conditional `UPDATE` yields `sqlite3_changes == 1` may launch the workload.
    public func promoteQueuedRecord(
        leaseId: String,
        expectedBootGeneration: UInt64,
        targetBootGeneration: UInt64? = nil,
        ramReservedBytes: UInt64,
        diskReservedBytes: UInt64,
        guestInternalRAMBytes: UInt64,
        guestInternalDiskBytes: UInt64,
        hostPlatform: FaberPlatform? = nil,
        configuredHostRAMBytes: UInt64? = nil,
        hostInstanceRAMBytes: UInt64? = nil,
        hostInstanceDiskBytes: UInt64? = nil,
        reusedGuest: Bool = false,
        hostRAMCeilingBytes: UInt64? = nil,
        guestInternalRAMCeilingBytes: UInt64? = nil,
        guestInternalDiskCeilingBytes: UInt64? = nil,
        hostDiskCeilingBytes: UInt64? = nil,
        heavyLimit: Int? = nil
    ) throws -> PromotionOutcome {
        try transaction {
            guard let current = try fetchRecordUnlocked(leaseId: leaseId) else {
                return .notEligible
            }
            guard faber_resource_promote_claim_v1(current.state == .queued, !current.cancelRequested,
                  current.bootGeneration == expectedBootGeneration) else {
                return .notEligible
            }
            let nextBoot = targetBootGeneration ?? expectedBootGeneration
            if current.requiresForeground {
                if let holder = try activeForegroundRecordUnlocked(
                    host: current.host,
                    guest: current.guest,
                    bootGeneration: nextBoot
                ) {
                    return .foregroundContended(
                        host: current.host,
                        guest: current.guest,
                        holderLeaseId: holder.leaseId
                    )
                }
            }
            let proposal = GuestInstance(
                host: current.host, guest: current.guest, platform: hostPlatform ?? current.platform,
                bootGeneration: nextBoot, configuredRAMBytes: configuredHostRAMBytes ?? 0,
                hostRAMReservedBytes: hostInstanceRAMBytes ?? ramReservedBytes,
                hostDiskReservedBytes: hostInstanceDiskBytes ?? diskReservedBytes,
                state: reusedGuest ? .running : .reserving
            )
            let instance: GuestInstance
            do {
                instance = try checkedInstanceUnlocked(Admission(
                    instance: proposal, ramLimit: hostRAMCeilingBytes ?? .max,
                    diskLimit: hostDiskCeilingBytes ?? .max, heavyLimit: heavyLimit ?? .max,
                    guestRAMLimit: guestInternalRAMCeilingBytes ?? .max,
                    guestDiskLimit: guestInternalDiskCeilingBytes ?? .max,
                    guestRAM: guestInternalRAMBytes, guestDisk: guestInternalDiskBytes
                ))
            } catch Failure.capacityInsufficient(let reason) {
                return .capacityInsufficient(reason: reason)
            }

            let now = nowMs()
            do {
                try query(.promoteReservation, [
                    String(nextBoot),
                    String(ramReservedBytes),
                    String(diskReservedBytes),
                    String(guestInternalRAMBytes),
                    String(guestInternalDiskBytes),
                    String(now),
                    leaseId,
                    String(expectedBootGeneration),
                ])
            } catch Failure.sqlite(let message) where message.contains("UNIQUE constraint failed") &&
                current.requiresForeground {
                let holder = try? activeForegroundRecordUnlocked(
                    host: current.host,
                    guest: current.guest,
                    bootGeneration: nextBoot
                )
                return .foregroundContended(
                    host: current.host,
                    guest: current.guest,
                    holderLeaseId: holder?.leaseId
                )
            }
            guard db.changes == 1 else {
                return .notEligible
            }

            if faber_resource_instance_fields_v1(hostPlatform != nil, configuredHostRAMBytes != nil,
               hostInstanceRAMBytes != nil, hostInstanceDiskBytes != nil) {
                _ = try upsertGuestInstanceUnlocked(instance)
            }

            let updated = Record(
                host: current.host,
                guest: current.guest,
                platform: current.platform,
                workloadKind: current.workloadKind,
                bootGeneration: nextBoot,
                jobId: current.jobId,
                leaseId: current.leaseId,
                ramReservedBytes: ramReservedBytes,
                diskReservedBytes: diskReservedBytes,
                guestInternalRAMBytes: guestInternalRAMBytes,
                guestInternalDiskBytes: guestInternalDiskBytes,
                requiresForeground: current.requiresForeground,
                measured: current.measured,
                state: .reserving,
                createdAtMs: current.createdAtMs,
                updatedAtMs: now,
                configuredHostRAMBytes: current.configuredHostRAMBytes,
                processId: current.processId,
                processIdentity: current.processIdentity,
                cancelRequested: current.cancelRequested
            )
            return .promoted(updated)
        }
    }

    public func activeForegroundRecord(
        host: String,
        guest: String,
        bootGeneration: UInt64? = nil
    ) throws -> Record? {
        try lock.withLock {
            try activeForegroundRecordUnlocked(host: host, guest: guest, bootGeneration: bootGeneration)
        }
    }

    public func record(leaseId: String) throws -> Record? {
        try lock.withLock {
            try fetchRecordUnlocked(leaseId: leaseId)
        }
    }

    public func records(forJobId jobId: String) throws -> [Record] {
        try lock.withLock {
            let rows = try query(.reservationsForJob, [jobId])
            return try rows.map(decodeRow)
        }
    }

    public func activeRecords(host: String? = nil, guest: String? = nil) throws -> [Record] {
        try lock.withLock {
            let rows = try query(.activeReservations, [host, guest])
            return try rows.map(decodeRow)
        }
    }

    public func queuedRecords() throws -> [Record] {
        try lock.withLock {
            let rows = try query(.queuedReservations)
            return try rows.map(decodeRow)
        }
    }

    public func allRecords() throws -> [Record] {
        try lock.withLock {
            let rows = try query(.allReservations)
            return try rows.map(decodeRow)
        }
    }

    // MARK: - Durable Guest Instance Persistence

    @discardableResult
    public func upsertGuestInstance(_ instance: GuestInstance) throws -> GuestInstance {
        guard !instance.host.isEmpty, !instance.guest.isEmpty else {
            throw Failure.invalidRecord("Guest instance host and guest must be non-empty")
        }
        return try transaction { try upsertGuestInstanceUnlocked(instance) }
    }

    private func upsertGuestInstanceUnlocked(_ instance: GuestInstance) throws -> GuestInstance {
        let now = nowMs()
        let updatedAt = instance.updatedAtMs > 0 ? instance.updatedAtMs : now
        try query(.upsertInstance, [
            instance.host,
            instance.guest,
            instance.platform.rawValue,
            String(instance.bootGeneration),
            String(instance.configuredRAMBytes),
            String(instance.hostRAMReservedBytes),
            String(instance.hostDiskReservedBytes),
            instance.processId.map(String.init),
            instance.processIdentity,
            instance.state.rawValue,
            String(updatedAt),
        ])
        var stored = instance
        stored.updatedAtMs = updatedAt
        return stored
    }

    public func guestInstance(host: String = "local", guest: String) throws -> GuestInstance? {
        try lock.withLock {
            try fetchGuestInstanceUnlocked(host: host, guest: guest)
        }
    }

    public func activeGuestInstances(host: String? = nil) throws -> [GuestInstance] {
        try lock.withLock {
            let rows = try query(.listInstances, [host])
            return try rows.map(decodeGuestInstanceRow)
        }
    }

    @discardableResult
    /// Atomically releases a settled startup guest instance only if the exact per-lease
    /// processIdentity still owns it and zero active reservation holders exist.
    public func releaseSettledStartupInstance(
        leaseId: String,
        host: String = "local",
        guest: String,
        expectedProcessIdentity: String
    ) throws -> Bool {
        try transaction {
            guard let launch = try fetchRecordUnlocked(leaseId: leaseId),
                  launch.host == host,
                  launch.guest == guest,
                  launch.workloadKind == .vmGuest,
                  launch.jobId == "vm-start-\(guest)",
                  !launch.state.holdsResources,
                  let instance = try fetchGuestInstanceUnlocked(host: host, guest: guest),
                  instance.state.holdsResources,
                  instance.bootGeneration == launch.bootGeneration,
                  instance.processIdentity == expectedProcessIdentity else {
                return false
            }
            let holders = try query(.instanceHolders, [host, guest])
            guard holders.isEmpty else { return false }
            try query(.setInstanceState, ["released", String(nowMs()), host, guest])
            return true
        }
    }

    public func updateGuestInstanceState(
        host: String = "local",
        guest: String,
        state: ReservationState,
        bootGeneration: UInt64? = nil,
        configuredRAMBytes: UInt64? = nil,
        hostRAMReservedBytes: UInt64? = nil,
        hostDiskReservedBytes: UInt64? = nil,
        processId: Int32? = nil,
        processIdentity: String? = nil
    ) throws -> GuestInstance? {
        try transaction {
            guard let current = try fetchGuestInstanceUnlocked(host: host, guest: guest) else {
                return nil
            }
            let now = nowMs()
            if state == .released {
                let holders = try query(.instanceHolders, [host, guest])
                if faber_resource_release_fenced_v1(state == .released, !holders.isEmpty) { return current }
            }
            let nextBoot = bootGeneration ?? current.bootGeneration
            let nextConfigured = configuredRAMBytes ?? current.configuredRAMBytes
            let nextHostRAM = hostRAMReservedBytes ?? current.hostRAMReservedBytes
            let nextHostDisk = hostDiskReservedBytes ?? current.hostDiskReservedBytes
            let nextPID = processId ?? current.processId
            let nextIdentity = processIdentity ?? current.processIdentity
            try query(.updateInstance, [
                state.rawValue,
                String(nextBoot),
                String(nextConfigured),
                String(nextHostRAM),
                String(nextHostDisk),
                nextPID.map(String.init),
                nextIdentity,
                String(now),
                host,
                guest,
            ])
            return GuestInstance(
                host: current.host,
                guest: current.guest,
                platform: current.platform,
                bootGeneration: nextBoot,
                configuredRAMBytes: nextConfigured,
                hostRAMReservedBytes: nextHostRAM,
                hostDiskReservedBytes: nextHostDisk,
                processId: nextPID,
                processIdentity: nextIdentity,
                state: state,
                updatedAtMs: now
            )
        }
    }

    public func rebindGuestInstance(
        host: String = "local",
        from oldGuest: String,
        to newGuest: String,
        processIdentity: String? = nil
    ) throws {
        guard oldGuest != newGuest else { return }
        try transaction {
            guard let existing = try fetchGuestInstanceUnlocked(host: host, guest: oldGuest) else { return }
            let now = nowMs()
            try query(.deleteInstance, [host, oldGuest])
            try query(.mergeInstance, [
                existing.host,
                newGuest,
                existing.platform.rawValue,
                String(existing.bootGeneration),
                String(existing.configuredRAMBytes),
                String(existing.hostRAMReservedBytes),
                String(existing.hostDiskReservedBytes),
                existing.processId.map(String.init),
                processIdentity ?? existing.processIdentity,
                existing.state.rawValue,
                String(now),
            ])
        }
    }

    // MARK: - Private SQLite Helpers

    private func activeForegroundRecordUnlocked(
        host: String,
        guest: String,
        bootGeneration: UInt64?
    ) throws -> Record? {
        let generation = bootGeneration.map { [String($0)] } ?? []
        let rows = try query(.foregroundReservation, [host, guest] + generation)
        guard let first = rows.first else { return nil }
        return try decodeRow(first)
    }

    private func fetchRecordUnlocked(leaseId: String) throws -> Record? {
        let rows = try query(.reservation, [leaseId])
        guard let first = rows.first else { return nil }
        return try decodeRow(first)
    }

    private func fetchGuestInstanceUnlocked(host: String, guest: String) throws -> GuestInstance? {
        let rows = try query(.guestInstance, [host, guest])
        guard let first = rows.first else { return nil }
        return try decodeGuestInstanceRow(first)
    }

    private func decodeRow(_ row: [String?]) throws -> Record {
        guard row.count == 20,
              let leaseId = row[0],
              let host = row[1],
              let guest = row[2],
              let platform = row[3].flatMap(FaberPlatform.init),
              let workloadKind = row[4].flatMap(ResourceGovernor.WorkloadKind.init),
              let bootGeneration = row[5].flatMap(UInt64.init),
              let jobId = row[6],
              let ram = row[7].flatMap(UInt64.init),
              let disk = row[8].flatMap(UInt64.init),
              let guestRAM = row[9].flatMap(UInt64.init),
              let guestDisk = row[10].flatMap(UInt64.init),
              let reqFG = row[11],
              let measured = row[12],
              let state = row[13].flatMap(ReservationState.init),
              let created = row[14].flatMap(Int64.init),
              let updated = row[15].flatMap(Int64.init) else {
            throw Failure.invalidRecord("Corrupt guest_reservations row")
        }
        let configuredHostRAM = row[16].flatMap(UInt64.init)
        let processId = row[17].flatMap(Int32.init)
        let processIdentity = row[18]
        let cancelRequested = row[19] == "1"
        return Record(
            host: host,
            guest: guest,
            platform: platform,
            workloadKind: workloadKind,
            bootGeneration: bootGeneration,
            jobId: jobId,
            leaseId: leaseId,
            ramReservedBytes: ram,
            diskReservedBytes: disk,
            guestInternalRAMBytes: guestRAM,
            guestInternalDiskBytes: guestDisk,
            requiresForeground: reqFG == "1",
            measured: measured == "1",
            state: state,
            createdAtMs: created,
            updatedAtMs: updated,
            configuredHostRAMBytes: configuredHostRAM,
            processId: processId,
            processIdentity: processIdentity,
            cancelRequested: cancelRequested
        )
    }

    private func decodeGuestInstanceRow(_ row: [String?]) throws -> GuestInstance {
        guard row.count == 11,
              let host = row[0],
              let guest = row[1],
              let platform = row[2].flatMap(FaberPlatform.init),
              let bootGeneration = row[3].flatMap(UInt64.init),
              let configuredRAM = row[4].flatMap(UInt64.init),
              let hostRAM = row[5].flatMap(UInt64.init),
              let hostDisk = row[6].flatMap(UInt64.init),
              let state = row[9].flatMap(ReservationState.init),
              let updatedAt = row[10].flatMap(Int64.init) else {
            throw Failure.invalidRecord("Corrupt guest_instances row")
        }
        return GuestInstance(
            host: host,
            guest: guest,
            platform: platform,
            bootGeneration: bootGeneration,
            configuredRAMBytes: configuredRAM,
            hostRAMReservedBytes: hostRAM,
            hostDiskReservedBytes: hostDisk,
            processId: row[7].flatMap(Int32.init),
            processIdentity: row[8],
            state: state,
            updatedAtMs: updatedAt
        )
    }

    private func transaction<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock { try db.transaction(body) }
    }

    @discardableResult
    private func query(_ statement: LedgerStatement, _ params: [String?] = []) throws -> [[String?]] {
        try db.query(statement, params)
    }
}
