#if !FABER_APP_STORE
import Darwin
import FaberProtocol
@testable import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Durable guest reservations and checkpoints")
struct ResourceControlTests {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let gib = ResourceGovernor.gib
    private final class Guest: SessionRuntime {
        let events = Mutex<[String]>([])
        let failed = Mutex<String?>(nil)
        func start(_ request: SessionStart) throws -> LiveSession {
            events.withLock { $0.append("start") }
            if failed.withLock({ $0 == "start" }) { throw JSONRPCError.invalid("Invalid boot config") }
            return LiveSession(sessionId: request.targetId, platform: .linux, device: "vm", posture: .desktop,
                               host: "local", status: "running", startedAt: "")
        }
        func stop(_ session: Session) throws -> StopOutcome {
            events.withLock { $0.append("stop") }
            if failed.withLock({ $0 == "stop" }) { throw JSONRPCError.offline("Still running") }
            if failed.withLock({ $0 == "detach" }) { return .detached }
            if failed.withLock({ $0 == "remote" }) { return .remoteDetached }
            return .stopped
        }
        func discardStart(_ live: LiveSession) throws {
            events.withLock { $0.append("discard") }
            if failed.withLock({ $0 == "discard" }) { throw JSONRPCError.offline("No teardown proof") }
        }
        func checkpoint(_ operation: CheckpointOperation, session: Session, tag: String) throws {
            events.withLock { $0.append(operation.rawValue + " " + tag) }
            if failed.withLock({ $0 == operation.rawValue }) { throw JSONRPCError.offline("No proof") }
            if failed.withLock({ $0 == "lost" }) { throw CheckpointFailure.resumeUnverified }
        }
        func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate { throw CancellationError() }
        func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation { throw CancellationError() }
        func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt { throw CancellationError() }
    }

    private func router(_ guest: Guest) throws -> DaemonRouter {
        try DaemonRouter(paths: DaemonPaths(rootURL: root), runtime: guest,
                         governor: .init(physicalRAM: 32 * gib, capacity: { _ in .max }))
    }

    private func start(_ router: DaemonRouter, _ id: String = "vm") throws -> Session {
        try router.handle("session.start", .object(["platform": .string("linux"), "targetId": .string(id)])).decode(Session.self)
    }

    private let params = JSONValue.object(["session": .string("vm")])

    @Test(arguments: [FaberPlatform.windows, .macos])
    func remoteDesktopStopReleasesOnlyAcknowledgedSession(_ platform: FaberPlatform) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let router = try router(guest)
        let scheduler = try router.guestScheduler()
        let job = GuestJobRequest(host: "desktop.example.invalid", guest: "external",
                                  platform: platform, jobId: "vm")
        guard case .admitted(let lease) = try scheduler.submit(job, enqueueOnTemporaryShortage: false) else {
            Issue.record("Remote desktop should be admitted")
            return
        }
        _ = try scheduler.confirmLaunched(leaseId: lease.leaseId, processIdentity: "vm")
        _ = try router.ledger.startSession(targetId: "vm", platform: platform, sessionId: "vm")
        guest.failed.withLock { $0 = "stop" }
        #expect(throws: JSONRPCError.self) { try router.handle("session.stop", params) }
        #expect(try router.ledger.sessions().count == 1)
        #expect(try scheduler.store.activeRecords().count == 1)
        #expect(scheduler.dryRun(job).availability != .available)
        guest.failed.withLock { $0 = "remote" }
        let result = try router.handle("session.stop", params)
        #expect(result == .object(["ok": .bool(true), "verifiedDead": .bool(false), "detached": .bool(true)]))
        #expect(try router.ledger.sessions().isEmpty)
        #expect(try scheduler.store.activeRecords().isEmpty)
        #expect(scheduler.dryRun(job).availability == .available)
        #expect(router.governor.usage.activeHeavyVMs == 0)
    }

    @Test func admissionAndRestart() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let first = try router(guest)
        guest.failed.withLock { $0 = "start" }
        #expect(throws: JSONRPCError.self) { try start(first) }
        #expect(first.governor.usage.reservedBytes == 2 * gib)
        guest.failed.withLock { $0 = nil }
        let live = try start(first)
        #expect(live.ramReservedBytes == 9 * gib && live.diskReservedBytes == 10 * gib)
        do {
            _ = try start(first, "second")
            Issue.record("Exceeded RAM")
        } catch let error as JSONRPCError {
            guard case .object(let fields) = error.data else { throw error }
            #expect(fields["exitCode"] == .integer(3))
            #expect(fields["capacity"] != nil)
        }
        #expect(guest.events.withLock { $0 } == ["start", "start"])
        _ = try first.handle("target.snapshot", params)
        _ = try first.handle("target.restore", params)
        #expect(try first.ledger.sessions().first?.epoch == live.epoch + 1)
        _ = try first.handle("target.suspend", params)
        #expect(try first.ledger.sessions().isEmpty)
        let suspended = try #require(first.ledger.sessions(includeSuspended: true).first)
        #expect(suspended.ramReservedBytes == 0 && suspended.diskReservedBytes == 10 * gib)
        let second = try router(guest)
        try second.recoverReservations()
        #expect(second.governor.usage.cloneGrowthBytes == 10 * gib)
        _ = try second.handle("target.resume", params)
        #expect(try second.ledger.sessions().first?.ramReservedBytes == 9 * gib)
        #expect(second.governor.usage.reservedBytes == 11 * gib)
        let tags = guest.events.withLock { $0.dropFirst(2).map { $0.split(separator: " ").last } }
        #expect(tags.count == 4 && tags[0] == tags[1] && tags[2] == tags[3] && tags[0] != tags[2])
        #expect(throws: JSONRPCError.self) { try second.handle("target.resume", params) }
        _ = try second.handle("session.stop", params)
        #expect(second.governor.usage.cloneGrowthBytes == 0)
    }

    @Test func pressureAndFailedEviction() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let router = try router(guest)
        _ = try start(router)
        _ = try router.handle("target.activity", .object(["session": .string("vm"), "background": .bool(true)]))
        guest.failed.withLock { $0 = "suspend" }
        router.evict(try #require(router.governor.pressureChanged(.warning)))
        #expect(router.evictionError.withLock { $0 } != nil)
        #expect(router.governor.usage.reservedBytes == 11 * gib)
        guest.failed.withLock { $0 = nil }
        router.evict(try #require(router.governor.pressureChanged(.warning)))
        #expect(router.governor.usage.reservedBytes == 2 * gib)
        _ = try router.handle("target.resume", params)
        guest.failed.withLock { $0 = "stop" }
        router.evict(try #require(router.governor.pressureChanged(.critical)))
        #expect(router.governor.usage.reservedBytes == 11 * gib)
        guest.failed.withLock { $0 = nil }
        router.evict(try #require(router.governor.pressureChanged(.critical)))
        #expect(router.governor.usage.reservedBytes == 2 * gib)
        #expect(throws: JSONRPCError.self) { try start(router, "next") }
        _ = router.governor.pressureChanged(.normal)
        _ = try start(router, "next")
    }

    @Test func ambiguousResumeRetainsRAM() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let router = try router(guest)
        _ = try start(router)
        _ = try router.handle("target.suspend", params)
        guest.failed.withLock { $0 = "resume" }
        #expect(throws: JSONRPCError.self) { try router.handle("target.resume", params) }
        #expect(router.governor.usage.reservedBytes == 2 * gib)
        guest.failed.withLock { $0 = "lost" }
        #expect(throws: JSONRPCError.self) { try router.handle("target.resume", params) }
        #expect(try router.ledger.sessions(includeSuspended: true).first?.status == "unverified")
        #expect(router.governor.usage.reservedBytes == 11 * gib)
        #expect(try router.ledger.sessions().isEmpty)
        _ = try router.handle("session.stop", params)
        #expect(router.governor.usage.reservedBytes == 2 * gib)
    }

    @Test func sessionPublishedBeforeLeaseBindingIsCountedOnceAfterTwoRestarts() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let first = try router(guest)
        let scheduler = try first.guestScheduler()
        let request = GuestJobRequest(guest: "vm:linux:faber-linux", platform: .linux, workloadKind: .vmGuest, jobId: "job")
        guard case .admitted(let lease) = try scheduler.submit(request) else {
            Issue.record("Expected initial guest reservation")
            return
        }
        _ = try first.ledger.startSession(targetId: "job", platform: .linux, device: "faber-linux",
                                          sessionId: "adapter-id", ramReservedBytes: 9 * gib, diskReservedBytes: 10 * gib)
        for _ in 0..<2 {
            let next = try router(guest)
            try next.recoverReservations()
            #expect(next.governor.usage.reservedBytes == 11 * gib)
            #expect(next.governor.usage.activeHeavyVMs == 1)
            let store = try next.guestScheduler().store
            #expect(try store.record(leaseId: lease.leaseId)?.processIdentity == "adapter-id")
        }
    }

    @Test func suspendedGuestCannotResumeOverAnotherProcessesReservation() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try router(Guest())
        _ = try start(first)
        _ = try first.handle("target.suspend", params)
        let other = try router(Guest()).guestScheduler()
        guard case .admitted = try other.submit(.init(guest: "other", jobId: "other")) else {
            Issue.record("Expected one free slot after suspension")
            return
        }
        #expect(throws: (any Error).self) { try first.handle("target.resume", params) }
        #expect(first.governor.usage.reservedBytes == 2 * gib)
        #expect(try first.ledger.sessions(includeSuspended: true).first?.status == "suspended")
        #expect(try other.store.activeRecords().filter { $0.state == .suspended }.count == 1)
    }

    @Test func committedResumeWithSuspendedStoreChargesRAMAcrossTwoRestarts() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let first = try router(guest)
        _ = try start(first)
        _ = try first.handle("target.suspend", params)
        try first.ledger.beginResume("vm")
        try first.ledger.finishResume("vm", running: true)
        for _ in 0..<2 {
            let next = try router(guest)
            try next.recoverReservations()
            #expect(next.governor.usage.reservedBytes == 11 * gib)
            #expect(next.governor.usage.activeHeavyVMs == 1)
            let store = try next.guestScheduler().store
            #expect(try store.activeRecords().first?.ramReservedBytes == 9 * gib)
        }
    }

    @Test func interruptedResumeSurvivesRestartUntilVerifiedStop() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let first = try router(guest)
        _ = try start(first)
        _ = try first.handle("target.suspend", params)
        try first.ledger.beginResume("vm")
        let second = try router(guest)
        try second.recoverReservations()
        #expect(try second.ledger.sessions(includeSuspended: true).first?.status == "unverified")
        #expect(try second.ledger.sessions().isEmpty)
        #expect(second.governor.usage.reservedBytes == 11 * gib)
        #expect(throws: JSONRPCError.self) { try second.handle("target.resume", params) }
        guest.failed.withLock { $0 = "detach" }
        #expect(throws: JSONRPCError.self) { try second.handle("session.stop", params) }
        #expect(second.governor.usage.reservedBytes == 11 * gib)
        guest.failed.withLock { $0 = nil }
        _ = try second.handle("session.stop", params)
        #expect(second.governor.usage.reservedBytes == 2 * gib)
        #expect(throws: SQLiteLedger.Failure.self) { try second.ledger.suspendedRAM("vm") }
    }

    @Test(arguments: [true, false])
    func failedMobileBootOnlyReleasesConfirmedExit(_ verified: Bool) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let router = try router(Guest())
        let scheduler = try router.guestScheduler()
        let job = GuestJobRequest(host: "local", guest: "mobile:android:phone",
                                  platform: .android, jobId: "phone", requiresExclusiveForeground: true)
        guard case .admitted(let lease) = try scheduler.submit(job, enqueueOnTemporaryShortage: false) else {
            Issue.record("Expected first boot to be admitted")
            return
        }
        let startup = MobileGuestStartup()
        startup.simulatorBooted { verified }
        let error = startup.rollback(LiveRuntimeError.ioFailed("interrupted"), reportStop: true)
        let reported = scheduler.recordStartFailure(leaseId: lease.leaseId, error: error)
        #expect(reported is LiveRuntimeError)
        #expect(try scheduler.store.activeRecords().isEmpty == verified)
        let retry = try scheduler.submit(job, enqueueOnTemporaryShortage: false)
        if case .admitted = retry { #expect(verified) } else { #expect(!verified) }
    }

    @Test func failedCompensationCannotRefundAnUnconfirmedGuest() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let router = try router(guest)
        _ = try start(router)
        _ = try router.handle("session.stop", params)
        // The adapter reuses an old ID. The ledger must preserve the old
        // session's action outcomes even if the new process cannot be stopped.
        guest.failed.withLock { $0 = "discard" }
        #expect(throws: JSONRPCError.self) { try start(router) }
        #expect(guest.events.withLock { $0.last } == "discard")
        #expect(router.governor.usage.reservedBytes == 11 * gib)
        #expect(try router.ledger.sessions().isEmpty)
    }

    @Test func registryOnlyGuestIsRecoveredWithoutStartingIt() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths),
                                      governor: .init(physicalRAM: 32 * gib, capacity: { _ in .max }))
        let registry = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("live-sessions.json")
        let orphan = LiveSession(sessionId: "orphan", platform: .android, device: "emulator-5554",
            posture: .phone, host: "local", status: "running", startedAt: "", metadata: ["targetId": "phone"])
        try JSONEncoder().encode([orphan]).write(to: registry)
        try router.recoverReservations()
        try router.recoverReservations()
        #expect(try router.ledger.sessions().isEmpty)
        let record = try #require(router.ledger.sessions(includeSuspended: true).first)
        #expect(record.status == "unverified" && record.targetId == "phone")
        #expect(router.governor.usage.reservedBytes == 4 * gib + gib / 2)
    }
}
#endif
