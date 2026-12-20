#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Unified guest lease serialization, contention, and cancellation")
struct GuestLeaseTests {
    @Test func dedicatedBrowserChargesOnlyItsOwnWorkload() {
        let vm = GuestScheduler.canonicalGuestDescriptor(platform: .web, targetId: "web-chrome")
        let isolated = GuestScheduler.canonicalGuestDescriptor(platform: .web, device: "chrome",
            targetId: "web-chrome", dedicatedBrowser: true)
        #expect(!vm.standaloneHostPlatform)
        #expect(isolated.standaloneHostPlatform)
        #expect(vm.guest != isolated.guest)
        #expect(isolated.workloadKind == .browserChrome)
        #expect(isolated.requiresExclusiveForeground)
    }

    @Test(arguments: [true, false])
    func browserExitPreservesOnlyTheBackingVM(_ dedicated: Bool) throws {
        for launched in [true, false] {
            let (scheduler, dir) = try makeScheduler()
            defer { try? FileManager.default.removeItem(at: dir) }
            let key = GuestScheduler.canonicalGuestDescriptor(platform: .web, targetId: "web-chrome",
                                                               dedicatedBrowser: dedicated)
            let baseline = scheduler.governor.usage.reservedBytes
            if !dedicated {
                let launch = try scheduler.reserveVMStart(platform: .macos, guestId: key.guest, hostGuestRAMBytes: 4 * gib, at: dir)
                try scheduler.confirmVMStarted(leaseId: launch, guestId: key.guest, configuredRAMBytes: 4 * gib,
                    processId: nil, processIdentity: "warm")
            }
            let expected = scheduler.governor.usage.reservedBytes
            let job = GuestJobRequest(guest: key.guest, platform: .web, workloadKind: key.workloadKind, jobId: "chrome",
                hostGuestRAMBytes: dedicated ? nil : 4 * gib, requiresExclusiveForeground: true,
                standaloneHostPlatform: key.standaloneHostPlatform)
            guard case .admitted(let lease) = try scheduler.submit(job, at: dir) else {
                Issue.record("Expected an admitted browser lease")
                return
            }
            if launched { _ = try scheduler.confirmLaunched(leaseId: lease.leaseId, processIdentity: "web-session") }
            try scheduler.confirmSessionExit(leaseId: lease.leaseId, releaseHost: true)
            #expect(scheduler.governor.usage.reservedBytes == expected)
            #expect((expected == baseline) == dedicated)
            #expect(try scheduler.store.guestInstance(guest: key.guest)?.state == (dedicated ? .released : .running))
            #expect(scheduler.activeForegroundLeaseId(on: key.guest) == nil)
        }
    }

    private let gib = ResourceGovernor.gib
    private let mib = ResourceGovernor.mib

    private func makeScheduler(
        physicalRAMGiB: UInt64 = 32,
        diskBytes: UInt64? = 100 * ResourceGovernor.gib
    ) throws -> (GuestScheduler, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "faber-lease-\(UUID().uuidString)")
        let store = try GuestReservationStore(url: dir.appendingPathComponent("guest-reservations.sqlite"))
        let governor = ResourceGovernor(physicalRAM: physicalRAMGiB * gib, capacity: { _ in diskBytes })
        return (GuestScheduler(governor: governor, store: store), dir)
    }

    @Test func launchReleasesOnlyTheDisplay() throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 16)
        defer { try? FileManager.default.removeItem(at: dir) }
        let guest = "vm:linux:faber-linux-gnome"
        let baseline = scheduler.governor.usage.reservedBytes
        let launch = try scheduler.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: gib, at: dir)
        #expect(scheduler.activeForegroundLeaseId(on: guest) == launch)
        let charged = scheduler.governor.usage.reservedBytes
        #expect(charged > baseline)
        try scheduler.confirmVMStarted(leaseId: launch, guestId: guest, configuredRAMBytes: gib,
            processId: nil, processIdentity: "managed-guest")
        #expect(try scheduler.store.guestInstance(guest: guest)?.state == .running)
        #expect(scheduler.governor.usage.reservedBytes == charged)
        #expect(scheduler.activeForegroundLeaseId(on: guest) == nil)
        #expect(try scheduler.store.activeForegroundRecord(host: "local", guest: guest) == nil)
        let job = GuestJobRequest(guest: guest, platform: .linux, workloadKind: .vmGuest,
                                  jobId: "workbench", hostGuestRAMBytes: gib, requiresExclusiveForeground: true)
        guard case .admitted(let viewer) = try scheduler.submit(job, at: dir) else {
            Issue.record("The already running VM must accept its first real viewer.")
            return
        }
        #expect(viewer.reusedGuest)
        #expect(scheduler.activeForegroundLeaseId(on: guest) == viewer.leaseId)
        #expect(scheduler.governor.usage.reservedBytes == charged)
        _ = try scheduler.confirmExit(leaseId: viewer.leaseId, verified: true, releaseHostIfIdle: false)
        #expect(scheduler.governor.usage.reservedBytes == charged)
        try scheduler.confirmVMStopped(platform: .linux, guestId: guest, verified: true)
        #expect(scheduler.governor.usage.reservedBytes == baseline)
    }

    private func peer(_ dir: URL) throws -> GuestScheduler {
        GuestScheduler(governor: ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in .max }),
            store: try GuestReservationStore(url: dir.appendingPathComponent("guest-reservations.sqlite")))
    }

    @Test(arguments: [true, false])
    func daemonRecoveryPreservesPendingCLIStart(alive: Bool) throws {
        let (cli, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let guest = "vm:linux:gnome"
        let id = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: gib, at: dir)
        let app = try peer(dir)
        _ = try app.recover(probe: { _ in alive ? .alive : .unknown })
        #expect(try cli.store.record(leaseId: id)?.state == .reserving)
        #expect(app.activeForegroundLeaseId(on: guest) == id)
        let request = GuestJobRequest(guest: guest, platform: .linux, workloadKind: .vmGuest,
            jobId: "viewer", hostGuestRAMBytes: gib, requiresExclusiveForeground: true)
        #expect(app.dryRun(request, at: dir).availability == .queued)
        try cli.confirmVMStarted(leaseId: id, guestId: guest, configuredRAMBytes: gib,
                                 processId: nil, processIdentity: guest)
        #expect(app.dryRun(request, at: dir).availability == .available)
        #expect(app.activeForegroundLeaseId(on: guest) == nil)
        guard case .admitted(let viewer) = try app.submit(request, at: dir) else {
            Issue.record("Warm guest was blocked by a finished CLI launch")
            return
        }
        #expect(viewer.reusedGuest && viewer.hostRAMReservedBytes == 0)
        #expect(app.governor.guestInternalUsage(for: guest).activeWorkloadIds == [viewer.leaseId])
        #expect(app.governor.usage.reservedBytes == cli.governor.usage.reservedBytes)
    }

    @Test func externalStopAndReplacementRefreshCachedOwner() throws {
        let (cli, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let guest = "vm:linux:kde"
        let first = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: gib, at: dir)
        let app = try peer(dir)
        _ = try app.recover(probe: { _ in .alive })
        #expect(app.activeForegroundLeaseId(on: guest) == first)
        try cli.confirmVMStopped(platform: .linux, guestId: guest, verified: true)
        let second = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: gib, at: dir)
        #expect(app.activeForegroundLeaseId(on: guest) == second)
        try cli.confirmVMStarted(leaseId: second, guestId: guest, configuredRAMBytes: gib,
                                 processId: nil, processIdentity: guest)
        #expect(app.activeForegroundLeaseId(on: guest) == nil)
        let request = GuestJobRequest(guest: guest, jobId: "viewer", hostGuestRAMBytes: gib)
        #expect(app.dryRun(request, at: dir).availability == .available)
    }

    @Test func staleProbeCannotUndoConcurrentCLIConfirmation() throws {
        let (cli, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let guest = "vm:linux:gnome"
        let id = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: gib, at: dir)
        let app = try peer(dir)
        let ram = gib
        _ = try app.recover(probe: { row in
            if row.leaseId == id {
                do {
                    try cli.confirmVMStarted(leaseId: id, guestId: guest, configuredRAMBytes: ram,
                                             processId: nil, processIdentity: guest)
                } catch { Issue.record(error) }
            }
            return .exited
        })
        #expect(try cli.store.record(leaseId: id)?.state == .released)
        #expect(try cli.store.guestInstance(guest: guest)?.state == .running)
        #expect(app.activeForegroundLeaseId(on: guest) == nil)
        #expect(app.governor.usage.reservedBytes == cli.governor.usage.reservedBytes)
    }

    @Test func confirmedDeadStartCannotBeResurrected() throws {
        let (cli, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let guest = "vm:linux:kde"
        let id = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: gib, at: dir)
        let app = try peer(dir)
        let report = try app.recover(probe: { _ in .exited })
        #expect(report.releasedConfirmedDead == [id])
        #expect(throws: GuestReservationStore.Failure.self) {
            try cli.confirmVMStarted(leaseId: id, guestId: guest, configuredRAMBytes: gib,
                                     processId: nil, processIdentity: guest)
        }
        #expect(try cli.store.guestInstance(guest: guest)?.state == .released)
        #expect(app.activeForegroundLeaseId(on: guest) == nil)
    }

    @Test(arguments: ["cancel", "unverified", "failed", "completed", "newBoot"])
    func supersededProbeProjectsCommittedLeaseState(change: String) throws {
        let (cli, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let guest = "vm:linux:gnome"
        let ram = gib
        let id = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: ram, at: dir)
        let app = try peer(dir)
        _ = try app.recover(probe: { _ in .alive })
        let report = try app.recover(probe: { _ in
            do {
                switch change {
                case "cancel": _ = try cli.store.markCancelRequested(leaseId: id)
                case "completed": try cli.confirmVMStarted(leaseId: id, guestId: guest, configuredRAMBytes: ram,
                                                           processId: nil, processIdentity: guest)
                case "newBoot": _ = try cli.store.advanceBootGeneration()
                default: try cli.failVMStart(leaseId: id, confirmedNotRunning: change == "failed")
                }
            } catch { Issue.record(error) }
            return .exited
        })
        let active = change != "failed" && change != "completed"
        #expect(app.governor.guestInternalUsage(for: guest).activeWorkloadIds == (active ? [id] : []))
        #expect(app.governor.hasHostGuest(guest) == (change != "failed"))
        #expect(report.markedUnverified == (active ? [id] : []))
        #expect(report.cancelRequested == (change == "cancel" ? [id] : []))
        #expect(app.activeForegroundLeaseId(on: guest) == (active ? id : nil))
    }

    @Test(arguments: [true, false], [true, false])
    func staleDisplayIsReplacedThenRefundedOnExternalFailure(increasing: Bool, stopped: Bool) throws {
        let (cli, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let guest = "vm:linux:kde"
        let first = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: increasing ? gib : 3 * gib, at: dir)
        let app = try peer(dir)
        _ = try app.recover(probe: { _ in .alive })
        let previous = app.governor.usage.reservedBytes
        #expect(throws: (any Error).self) {
            try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: increasing ? 2 * gib : gib, at: dir)
        }
        #expect(app.activeForegroundLeaseId(on: guest) == first)
        #expect(app.governor.usage.reservedBytes == previous)
        if stopped {
            try cli.confirmVMStopped(platform: .linux, guestId: guest, verified: true)
        } else {
            try cli.failVMStart(leaseId: first, confirmedNotRunning: true)
        }
        let next = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: increasing ? 2 * gib : gib, at: dir)
        #expect(app.activeForegroundLeaseId(on: guest) == next)
        #expect(app.governor.guestInternalUsage(for: guest).activeWorkloadIds == [next])
        #expect(app.governor.usage.reservedBytes == cli.governor.usage.reservedBytes)
        let (fresh, scratch) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: scratch) }
        _ = try fresh.reserveVMStart(platform: .linux, guestId: guest,
                                     hostGuestRAMBytes: increasing ? 2 * gib : gib, at: scratch)
        let expected = fresh.governor.usage.reservedBytes
        #expect(increasing ? previous < expected : previous > expected)
        #expect(app.governor.usage.reservedBytes == expected)
        try cli.failVMStart(leaseId: next, confirmedNotRunning: true)
        #expect(app.activeForegroundLeaseId(on: guest) == nil)
        #expect(!app.governor.hasHostGuest(guest))
    }

    @Test(arguments: [true, false])
    func confirmedGuestRAMOverridesEstimate(increased: Bool) throws {
        let (cli, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let guest = "vm:linux:kde"
        let estimate = increased ? gib : 3 * gib
        let id = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: estimate, at: dir)
        let app = try peer(dir)
        _ = try app.recover(probe: { _ in .alive })
        try cli.confirmVMStarted(leaseId: id, guestId: guest, configuredRAMBytes: 2 * gib,
                                 processId: nil, processIdentity: guest)
        #expect(app.activeForegroundLeaseId(on: guest) == nil)
        let durable = try #require(try cli.store.guestInstance(guest: guest))
        let expected = ResourceGovernor.baselineBytes + durable.hostRAMReservedBytes
        #expect(cli.governor.usage.reservedBytes == expected)
        #expect(app.governor.usage.reservedBytes == expected)
    }

    @Test func bootAdvanceDuringPreflightRefusesStaleAdmission() throws {
        let (daemon, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fired = Mutex(false)
        let cli = GuestScheduler(governor: ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in
            fired.withLock { didAdvance in
                if !didAdvance {
                    do { _ = try daemon.store.advanceBootGeneration() } catch { Issue.record(error) }
                    didAdvance = true
                }
            }
            return .max
        }), store: try GuestReservationStore(url: dir.appendingPathComponent("guest-reservations.sqlite")))
        let guest = "vm:linux:gnome"
        #expect(throws: ResourceGovernor.Refusal.self) {
            try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: gib, at: dir)
        }
        #expect(fired.withLock { $0 })
        #expect(try daemon.store.allRecords().isEmpty)
        #expect(try daemon.store.guestInstance(guest: guest) == nil)
        let id = try cli.reserveVMStart(platform: .linux, guestId: guest, hostGuestRAMBytes: gib, at: dir)
        try cli.confirmVMStarted(leaseId: id, guestId: guest, configuredRAMBytes: gib,
                                 processId: nil, processIdentity: guest)
    }

    @Test func independentWorkbenchCanReuseBothCLIGuests() throws {
        let (cli, dir) = try makeScheduler(physicalRAMGiB: 16)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pair = ["vm:linux:faber-linux-gnome", "vm:linux:faber-linux-kde"]
        for name in pair {
            let id = try cli.reserveVMStart(platform: .linux, guestId: name, hostGuestRAMBytes: gib, at: dir)
            #expect(throws: (any Error).self) {
                try cli.confirmVMStarted(leaseId: id, guestId: "wrong", configuredRAMBytes: gib,
                                         processId: nil, processIdentity: name)
            }
            #expect(cli.activeForegroundLeaseId(on: name) == id)
            try cli.confirmVMStarted(leaseId: id, guestId: name, configuredRAMBytes: gib,
                                     processId: nil, processIdentity: name)
        }
        let app = GuestScheduler(governor: ResourceGovernor(physicalRAM: 16 * gib, capacity: { _ in .max }),
            store: try GuestReservationStore(url: dir.appendingPathComponent("guest-reservations.sqlite")))
        _ = try app.recover(probe: { _ in .alive })
        #expect(app.governor.usage.reservedBytes == 6 * gib)
        for name in pair {
            let req = GuestJobRequest(guest: name, platform: .linux, workloadKind: .vmGuest, jobId: name,
                                      hostGuestRAMBytes: gib, requiresExclusiveForeground: true)
            guard case .admitted(let viewer) = try app.submit(req, at: dir) else {
                Issue.record("No foreground owner should survive a completed vm start")
                return
            }
            #expect(viewer.reusedGuest && viewer.hostRAMReservedBytes == 0)
            #expect(app.governor.usage.reservedBytes == 6 * gib)
            _ = app.recordStartFailure(leaseId: viewer.leaseId, error: JSONRPCError(code: -32602, message: "refused"))
            #expect(try app.store.guestInstance(guest: name)?.state == .running)
            #expect(try app.store.activeRecords().isEmpty)
            #expect(app.governor.usage.reservedBytes == 6 * gib)
        }
    }

    @Test func concurrentColdGuestsCompeteForOneSharedHostSlot() async throws {
        let (first, dir) = try makeScheduler()
        defer { try? FileManager.default.removeItem(at: dir) }
        let second = GuestScheduler(
            governor: ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in .max }),
            store: try GuestReservationStore(url: dir.appendingPathComponent("guest-reservations.sqlite"))
        )
        let a = GuestJobRequest(guest: "guest-a", jobId: "a", hostGuestRAMBytes: 12 * gib)
        let b = GuestJobRequest(guest: "guest-b", jobId: "b", hostGuestRAMBytes: 12 * gib)
        #expect(first.dryRun(a).availability == .available)
        #expect(second.dryRun(b).availability == .available)
        async let left = first.submit(a, enqueueOnTemporaryShortage: false)
        async let right = second.submit(b, enqueueOnTemporaryShortage: false)
        let results = try await [left, right]
        #expect(results.filter { if case .admitted = $0 { return true }; return false }.count == 1)
        #expect(results.filter { if case .rejected = $0 { return true }; return false }.count == 1)
        #expect(try first.store.activeGuestInstances().count == 1)
        #expect(try second.store.activeRecords().count == 1)
        #expect(try second.store.queuedRecords().isEmpty)
        if case .admitted = results[0] {
            #expect(second.dryRun(b).availability == .queued)
        } else {
            #expect(first.dryRun(a).availability == .queued)
        }
    }

    @Test func liveStopRefundsOnlySelectedLeaseWithVerifiedExit() throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 64)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard case .admitted(let a) = try scheduler.submit(.init(guest: "a", jobId: "standalone-vm")),
              case .admitted(let b) = try scheduler.submit(.init(guest: "b", jobId: "live")) else {
            Issue.record("Expected two leases")
            return
        }
        _ = try scheduler.confirmLaunched(leaseId: a.leaseId, processIdentity: "standalone")
        _ = try scheduler.confirmLaunched(leaseId: b.leaseId, processIdentity: "live")
        let initial = try scheduler.store.activeRecords()
        let beforeA = try scheduler.store.guestInstance(guest: "a")
        for (identity, action) in [("live", "detach"), ("unknown", "stop")] {
            try scheduler.reconcileLiveStop(
                .init(ok: true, platform: .macos, sessionId: identity, action: action, detail: ""), candidates: initial
            )
            #expect(try scheduler.store.activeRecords() == initial)
        }
        let receipt = LiveActionReceipt(ok: true, platform: .macos, sessionId: "live", action: "stop", detail: "")
        try scheduler.reconcileLiveStop(receipt, candidates: initial)
        #expect(try scheduler.store.guestInstance(guest: "a") == beforeA)
        #expect(scheduler.activeForegroundLeaseId(on: "a") == a.leaseId)
        #expect(try scheduler.store.record(leaseId: b.leaseId)?.state == .released)
        #expect(scheduler.governor.usage.reservedBytes == 11 * gib)
        _ = try scheduler.store.advanceBootGeneration()
        try scheduler.reconcileLiveStop(
            .init(ok: true, platform: .macos, sessionId: "standalone", action: "stop", detail: ""), candidates: initial
        )
        #expect(try scheduler.store.record(leaseId: a.leaseId)?.state == .running)
    }

    @Test func singleGuestSerializesNativeAndThreeBrowsers() throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 32)
        defer { try? FileManager.default.removeItem(at: dir) }

        let nativeReq = GuestJobRequest(
            guest: "faber-macos",
            platform: .macos,
            workloadKind: .native,
            jobId: "native-edit-1"
        )
        let safariReq = GuestJobRequest(
            guest: "faber-macos",
            platform: .web,
            workloadKind: .browserSafari,
            jobId: "web-safari-1"
        )
        let chromeReq = GuestJobRequest(
            guest: "faber-macos",
            platform: .web,
            workloadKind: .browserChrome,
            jobId: "web-chrome-1"
        )
        let firefoxReq = GuestJobRequest(
            guest: "faber-macos",
            platform: .web,
            workloadKind: .browserFirefox,
            jobId: "web-firefox-1"
        )

        // 1. Native job admitted immediately; host charged ONCE (9 GiB RAM + 10 GiB disk).
        guard case .admitted(let nativeLease) = try scheduler.submit(nativeReq) else {
            Issue.record("Expected native job to be admitted immediately")
            return
        }
        _ = try scheduler.confirmLaunched(leaseId: nativeLease.leaseId)
        #expect(nativeLease.reusedGuest == false)
        #expect(nativeLease.hostRAMReservedBytes == 9 * gib)
        #expect(scheduler.governor.usage.reservedBytes == 11 * gib)
        #expect(scheduler.governor.usage.activeHeavyVMs == 1)
        #expect(scheduler.activeForegroundLeaseId(on: "faber-macos") == nativeLease.leaseId)

        // 2. Three browsers submit while native editing session is active:
        //    all 3 MUST queue in strict FIFO order without preempting native.
        guard case .queued(let safariLeaseId, let p1, _) = try scheduler.submit(safariReq),
              case .queued(let chromeLeaseId, let p2, _) = try scheduler.submit(chromeReq),
              case .queued(let firefoxLeaseId, let p3, _) = try scheduler.submit(firefoxReq) else {
            Issue.record("Expected all three browsers to queue behind active native editing session")
            return
        }
        let positions: [Int] = [p1, p2, p3]
        #expect(positions == [1, 2, 3])
        #expect(scheduler.activeForegroundLeaseId(on: "faber-macos") == nativeLease.leaseId)
        #expect(scheduler.governor.usage.reservedBytes == 11 * gib) // Still only 1 physical VM!

        // 3. Native completes -> Safari promoted on the SAME warm guest (0 incremental host RAM).
        let afterNative = try scheduler.confirmExit(leaseId: nativeLease.leaseId, verified: true)
        #expect(afterNative.count == 1)
        #expect(afterNative[0].leaseId == safariLeaseId)
        #expect(afterNative[0].reusedGuest == true)
        #expect(afterNative[0].hostRAMReservedBytes == 0)
        #expect(scheduler.governor.usage.reservedBytes == 11 * gib)
        #expect(scheduler.governor.usage.activeHeavyVMs == 1)
        _ = try scheduler.confirmLaunched(leaseId: safariLeaseId)

        // 4. Safari completes -> Chrome promoted; Chrome completes -> Firefox promoted.
        let afterSafari = try scheduler.confirmExit(leaseId: safariLeaseId, verified: true)
        #expect(afterSafari.map(\.leaseId) == [chromeLeaseId])
        _ = try scheduler.confirmLaunched(leaseId: chromeLeaseId)

        let afterChrome = try scheduler.confirmExit(leaseId: chromeLeaseId, verified: true)
        #expect(afterChrome.map(\.leaseId) == [firefoxLeaseId])
        _ = try scheduler.confirmLaunched(leaseId: firefoxLeaseId)

        // 5. Firefox completes with releaseHostIfIdle: true -> host VM cleanly released!
        let afterFirefox = try scheduler.confirmExit(leaseId: firefoxLeaseId, verified: true, releaseHostIfIdle: true)
        #expect(afterFirefox.isEmpty)
        #expect(scheduler.governor.usage.reservedBytes == 2 * gib)
        #expect(scheduler.governor.usage.activeHeavyVMs == 0)
        #expect(scheduler.governor.usage.cloneGrowthBytes == 0)
    }

    private func submitConcurrently(
        count: Int, submit: @escaping @Sendable (Int) throws -> GuestLeaseDecision
    ) async throws -> (admitted: Int, queued: Int) {
        try await withThrowingTaskGroup(of: GuestLeaseDecision.self) { group in
            for index in 0..<count {
                group.addTask { try submit(index) }
            }
            var admitted = 0
            var queued = 0
            for try await decision in group {
                switch decision {
                case .admitted: admitted += 1
                case .queued: queued += 1
                case .unavailable, .rejected: break
                }
            }
            return (admitted, queued)
        }
    }

    @Test func concurrentContentionAdmitsExactlyOneForegroundJob() async throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 64)
        defer { try? FileManager.default.removeItem(at: dir) }

        let results = try await submitConcurrently(count: 12) { idx in
            try scheduler.submit(GuestJobRequest(
                guest: "faber-macos",
                platform: idx % 2 == 0 ? .macos : .web,
                workloadKind: idx % 2 == 0 ? .native : .browserChrome,
                jobId: "concurrent-\(idx)"
            ))
        }
        #expect(results.admitted == 1)
        #expect(results.queued == 11)
        #expect(scheduler.governor.usage.activeHeavyVMs == 1)
        #expect(scheduler.governor.usage.reservedBytes == 11 * gib)
    }

    @Test func browserBudgetExhaustionQueuesAndHardCeilingRejectsImmediately() throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 32)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Configure tight guest-internal RAM ceiling (2 GiB) for this guest.
        scheduler.governor.configureGuestLimits(
            .init(ramBudgetBytes: 2 * gib, tempDiskBudgetBytes: 2 * gib),
            for: "faber-macos"
        )

        // Single request exceeding hard guest ceiling (3 GiB > 2 GiB) -> REJECTED immediately, never queued!
        let oversized = GuestJobRequest(
            guest: "faber-macos",
            platform: .web,
            workloadKind: .browserChrome,
            jobId: "oversized-browser",
            guestInternalRAMBytes: 3 * gib,
            guestInternalDiskBytes: 256 * mib,
            requiresExclusiveForeground: false
        )
        guard case .rejected = try scheduler.submit(oversized) else {
            Issue.record("Expected oversized single request to reject immediately")
            return
        }
        #expect(scheduler.queuedLeaseIds(on: "faber-macos").isEmpty)

        // Two 1 GiB non-foreground browsers fill the 2 GiB guest-internal budget (host still charged ONCE: 11 GiB!).
        let b1 = GuestJobRequest(
            guest: "faber-macos",
            platform: .web,
            workloadKind: .browserSafari,
            jobId: "bg-safari",
            guestInternalRAMBytes: 1 * gib,
            guestInternalDiskBytes: 256 * mib,
            requiresExclusiveForeground: false
        )
        let b2 = GuestJobRequest(
            guest: "faber-macos",
            platform: .web,
            workloadKind: .browserChrome,
            jobId: "bg-chrome",
            guestInternalRAMBytes: 1 * gib,
            guestInternalDiskBytes: 256 * mib,
            requiresExclusiveForeground: false
        )
        let b3 = GuestJobRequest(
            guest: "faber-macos",
            platform: .web,
            workloadKind: .browserFirefox,
            jobId: "bg-firefox",
            guestInternalRAMBytes: 1 * gib,
            guestInternalDiskBytes: 256 * mib,
            requiresExclusiveForeground: false
        )

        guard case .admitted(let l1) = try scheduler.submit(b1),
              case .admitted(let l2) = try scheduler.submit(b2) else {
            Issue.record("Expected first two 1 GiB browsers to fit in 2 GiB guest budget")
            return
        }
        #expect(scheduler.governor.usage.reservedBytes == 11 * gib) // Guest internal RAM NOT double-counted on host!
        #expect(scheduler.governor.guestInternalUsage(for: "faber-macos").internalRAMReservedBytes == 2 * gib)

        // Third 1 GiB browser temporarily exhausts guest-internal budget -> QUEUED!
        guard case .queued(let l3Id, _, let reason) = try scheduler.submit(b3) else {
            Issue.record("Expected third browser to queue when guest internal budget is exhausted")
            return
        }
        #expect(reason.contains("internal RAM budget"))

        // Releasing l1 frees 1 GiB inside the guest and immediately promotes l3!
        let promoted = try scheduler.confirmExit(leaseId: l1.leaseId, verified: true)
        #expect(promoted.map(\.leaseId) == [l3Id])
        #expect(scheduler.governor.guestInternalUsage(for: "faber-macos").internalRAMReservedBytes == 2 * gib)
        _ = try scheduler.confirmExit(leaseId: l2.leaseId, verified: true)
        _ = try scheduler.confirmExit(leaseId: l3Id, verified: true, releaseHostIfIdle: true)
    }

    @Test func cancelQueuedItemLaunchesZeroProcesses() throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 32)
        defer { try? FileManager.default.removeItem(at: dir) }

        var launchedJobs: [String] = []

        guard case .admitted(let first) = try scheduler.submit(
            GuestJobRequest(guest: "faber-macos", platform: .macos, workloadKind: .native, jobId: "job-1")
        ) else {
            Issue.record("Expected job-1 admitted")
            return
        }
        launchedJobs.append(first.jobId)
        _ = try scheduler.confirmLaunched(leaseId: first.leaseId)

        guard case .queued(let secondLeaseId, _, _) = try scheduler.submit(
            GuestJobRequest(guest: "faber-macos", platform: .web, workloadKind: .browserSafari, jobId: "job-2-cancelled")
        ),
              case .queued(let thirdLeaseId, _, _) = try scheduler.submit(
            GuestJobRequest(guest: "faber-macos", platform: .web, workloadKind: .browserFirefox, jobId: "job-3")
        ) else {
            Issue.record("Expected job-2 and job-3 queued")
            return
        }

        // Cancel job-2 while still queued.
        let outcome = try scheduler.cancel(leaseId: secondLeaseId)
        #expect(outcome == .cancelledBeforeLaunch)
        #expect(try scheduler.store.record(leaseId: secondLeaseId)?.state == .cancelled)

        // When job-1 exits, job-2 MUST NOT be promoted/launched; job-3 is promoted instead.
        let promoted = try scheduler.confirmExit(leaseId: first.leaseId, verified: true)
        for lease in promoted {
            launchedJobs.append(lease.jobId)
        }
        #expect(promoted.map(\.leaseId) == [thirdLeaseId])
        #expect(launchedJobs == ["job-1", "job-3"])
        #expect(!launchedJobs.contains("job-2-cancelled"))
    }

    @Test func lostExitReceiptDoesNotPrematurelyRefund() throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 32)
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .admitted(let first) = try scheduler.submit(
            GuestJobRequest(guest: "faber-macos", platform: .macos, workloadKind: .native, jobId: "job-active")
        ) else {
            Issue.record("Expected job-active admitted")
            return
        }
        _ = try scheduler.confirmLaunched(leaseId: first.leaseId)

        guard case .queued(let waitingId, _, _) = try scheduler.submit(
            GuestJobRequest(guest: "faber-macos", platform: .web, workloadKind: .browserChrome, jobId: "job-waiting")
        ) else {
            Issue.record("Expected job-waiting queued")
            return
        }

        // Lost exit receipt (verified: false): MUST mark .unverified, keep RAM/disk/foreground lock,
        // and MUST NOT promote waitingId.
        let promotedOnLost = try scheduler.confirmExit(leaseId: first.leaseId, verified: false)
        #expect(promotedOnLost.isEmpty)
        #expect(try scheduler.store.record(leaseId: first.leaseId)?.state == .unverified)
        #expect(scheduler.governor.usage.reservedBytes == 11 * gib)
        #expect(scheduler.governor.usage.cloneGrowthBytes == 10 * gib)
        #expect(scheduler.activeForegroundLeaseId(on: "faber-macos") == first.leaseId)
        #expect(scheduler.queuedLeaseIds(on: "faber-macos") == [waitingId])

        // Once exit is genuinely verified, resources refund and waitingId is promoted cleanly.
        let promotedOnVerified = try scheduler.confirmExit(leaseId: first.leaseId, verified: true)
        #expect(promotedOnVerified.map(\.leaseId) == [waitingId])
        #expect(try scheduler.store.record(leaseId: first.leaseId)?.state == .released)
    }

    @Test func dualInstanceSharedDBContentionAdmitsOnlyOneForeground() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "faber-dual-db-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("guest-reservations.sqlite")

        // Two completely separate daemon instances (separate SQLite connections & governors) sharing ONE DB.
        let storeA = try GuestReservationStore(url: dbURL)
        let storeB = try GuestReservationStore(url: dbURL)
        let schedA = GuestScheduler(
            governor: ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib }),
            store: storeA
        )
        let schedB = GuestScheduler(
            governor: ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib }),
            store: storeB
        )

        let results = try await submitConcurrently(count: 10) { idx in
            let scheduler = idx % 2 == 0 ? schedA : schedB
            return try scheduler.submit(GuestJobRequest(
                host: "local",
                guest: "faber-macos",
                platform: .macos,
                workloadKind: .native,
                jobId: "dual-job-\(idx)"
            ))
        }

        // Both database connections contend for the same foreground lease.
        #expect(results.admitted == 1)
        #expect(results.queued == 9)

        // Direct store-level insert of a second foreground lease on the same (host, guest, boot_generation) MUST fail.
        let bootGen = try storeA.currentBootGeneration()
        let duplicate = GuestReservationStore.Record(
            host: "local",
            guest: "faber-macos",
            platform: .macos,
            workloadKind: .native,
            bootGeneration: bootGen,
            jobId: "illegal-second-fg",
            leaseId: "illegal-lease-\(UUID().uuidString)",
            ramReservedBytes: 9 * gib,
            diskReservedBytes: 10 * gib,
            guestInternalRAMBytes: 512 * mib,
            guestInternalDiskBytes: 256 * mib,
            requiresForeground: true,
            measured: false,
            state: .reserving
        )
        do {
            _ = try storeB.insert(duplicate)
            Issue.record("Expected SQLite unique foreground constraint to reject second active foreground lease")
        } catch GuestReservationStore.Failure.foregroundContended(let host, let guest, _) {
            #expect(host == "local")
            #expect(guest == "faber-macos")
        }
    }

    @Test func sameNameGuestOnDifferentHostsDoNotContend() throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 48, diskBytes: 200 * gib)
        defer { try? FileManager.default.removeItem(at: dir) }

        let reqHostA = GuestJobRequest(
            host: "mini-a",
            guest: "faber-macos",
            platform: .macos,
            workloadKind: .native,
            jobId: "job-mini-a"
        )
        let reqHostB = GuestJobRequest(
            host: "mini-b",
            guest: "faber-macos",
            platform: .macos,
            workloadKind: .native,
            jobId: "job-mini-b"
        )

        guard case .admitted(let leaseA) = try scheduler.submit(reqHostA),
              case .admitted(let leaseB) = try scheduler.submit(reqHostB) else {
            Issue.record("Expected same-name guests on different hosts to admit concurrently without foreground contention")
            return
        }
        #expect(leaseA.host == "mini-a" && leaseA.guest == "faber-macos")
        #expect(leaseB.host == "mini-b" && leaseB.guest == "faber-macos")
        #expect(scheduler.activeForegroundLeaseId(on: "faber-macos", host: "mini-a") == leaseA.leaseId)
        #expect(scheduler.activeForegroundLeaseId(on: "faber-macos", host: "mini-b") == leaseB.leaseId)
        #expect(scheduler.governor.usage.activeHeavyVMs == 0)
        for lease in [leaseA, leaseB] {
            let instance = try #require(try scheduler.store.guestInstance(host: lease.host, guest: lease.guest))
            #expect(instance.hostRAMReservedBytes == 0 && instance.hostDiskReservedBytes == 0)
            _ = try scheduler.confirmLaunched(leaseId: lease.leaseId)
        }
        let restarted = GuestScheduler(
            governor: ResourceGovernor(physicalRAM: 48 * gib, capacity: { _ in .max }),
            store: scheduler.store
        )
        try restarted.recover(probe: { _ in .alive })
        #expect(restarted.governor.usage.activeHeavyVMs == 0)
        #expect(restarted.activeForegroundLeaseId(on: leaseA.guest, host: leaseA.host) == leaseA.leaseId)
    }

    @Test func crossGuestCapacityWakeOnRelease() throws {
        // 32 GiB host allows only 1 heavy desktop VM at a time.
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 32, diskBytes: 200 * gib)
        defer { try? FileManager.default.removeItem(at: dir) }

        guard case .admitted(let leaseA) = try scheduler.submit(
            GuestJobRequest(guest: "guest-alpha", platform: .macos, workloadKind: .native, jobId: "job-alpha")
        ) else {
            Issue.record("Expected guest-alpha admitted")
            return
        }
        _ = try scheduler.confirmLaunched(leaseId: leaseA.leaseId)

        // Different guest queues because host RAM / heavy VM slot is temporarily full.
        guard case .queued(let leaseBId, _, _) = try scheduler.submit(
            GuestJobRequest(guest: "guest-beta", platform: .linux, workloadKind: .native, jobId: "job-beta")
        ) else {
            Issue.record("Expected guest-beta to queue waiting on host capacity")
            return
        }

        // Releasing guest-alpha with releaseHostIfIdle: true MUST wake guest-beta across guest queues!
        let promoted = try scheduler.confirmExit(leaseId: leaseA.leaseId, verified: true, releaseHostIfIdle: true)
        #expect(promoted.map(\.leaseId) == [leaseBId])
        #expect(promoted.first?.guest == "guest-beta")
        #expect(scheduler.activeForegroundLeaseId(on: "guest-beta") == leaseBId)
        #expect(scheduler.governor.usage.activeHeavyVMs == 1)
    }

    @Test func daemonRouterStartSessionPersistsReservationBeforeRuntimeStart() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "faber-router-pre-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let dbURL = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("guest-reservations.sqlite")

        final class ProbingRuntime: SessionRuntime {
            let dbURL: URL
            let sawReserving = Mutex<Bool>(false)
            init(dbURL: URL) {
                self.dbURL = dbURL
            }
            func start(_ request: SessionStart) throws -> LiveSession {
                let store = try GuestReservationStore(url: dbURL)
                let active = try store.activeRecords()
                if active.contains(where: { $0.jobId == request.targetId && $0.state == .reserving }) {
                    sawReserving.withLock { $0 = true }
                }
                return LiveSession(
                    sessionId: request.targetId,
                    platform: .linux,
                    device: "vm",
                    posture: .desktop,
                    host: "local",
                    status: "running",
                    startedAt: ""
                )
            }
            func stop(_ session: Session) throws -> StopOutcome { .stopped }
            func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate { throw CancellationError() }
            func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation { throw CancellationError() }
            func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt { throw CancellationError() }
        }

        let runtime = ProbingRuntime(dbURL: dbURL)
        let router = try DaemonRouter(
            paths: paths,
            runtime: runtime,
            governor: ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        )
        _ = try router.handle("session.start", JSONValue.object(["platform": .string("linux"), "targetId": .string("pre-check-vm")]))
        #expect(runtime.sawReserving.withLock { $0 } == true)

        let store = try GuestReservationStore(url: dbURL)
        let running = try store.records(forJobId: "pre-check-vm")
        #expect(running.first?.state == .running)

        _ = try router.handle("session.stop", JSONValue.object(["session": .string("pre-check-vm")]))
        let stopped = try store.records(forJobId: "pre-check-vm")
        #expect(stopped.first?.state == .released)
    }

    @Test func canonicalGuestIdentityPreventsDoubleForegroundAndSetsCaptureKind() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "faber-canon-id-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let dbURL = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("guest-reservations.sqlite")

        final class CanonicalCheckingRuntime: SessionRuntime {
            let dbURL: URL
            let counter = Mutex<Int>(0)
            let observedPreLaunchGuests = Mutex<[String]>([])

            init(dbURL: URL) { self.dbURL = dbURL }

            func start(_ request: SessionStart) throws -> LiveSession {
                let store = try GuestReservationStore(url: dbURL)
                let reserving = try store.activeRecords().filter { $0.state == .reserving }.map(\.guest)
                observedPreLaunchGuests.withLock { $0.append(contentsOf: reserving) }
                let idx = counter.withLock { c -> Int in c += 1; return c }
                let platform = LivePlatform(rawValue: request.platform.rawValue) ?? .macos
                var metadata: [String: String] = [:]
                if request.platform == .web {
                    metadata["captureMode"] = WebBrowserCaptureMode.screenshotOnly.rawValue
                }
                return LiveSession(
                    sessionId: "ephemeral-session-\(idx)",
                    platform: platform,
                    device: request.device ?? "faber-macos",
                    posture: .desktop,
                    host: "local",
                    status: "running",
                    startedAt: "",
                    metadata: metadata
                )
            }
            func stop(_ session: Session) throws -> StopOutcome { .stopped }
            func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate { throw CancellationError() }
            func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation { throw CancellationError() }
            func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt { throw CancellationError() }
        }

        let runtime = CanonicalCheckingRuntime(dbURL: dbURL)
        let router = try DaemonRouter(
            paths: paths,
            runtime: runtime,
            governor: ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        )

        // 1. Start first macOS session targeting faber-macos: MUST reserve canonical `vm:macos:faber-macos`
        //    BEFORE runtime.start (never `pending-<UUID>`), and keep it after launch.
        _ = try router.handle("session.start", JSONValue.object([
            "platform": .string("macos"),
            "targetId": .string("mac-job-1"),
            "device": .string("faber-macos"),
        ]))
        let preGuests = runtime.observedPreLaunchGuests.withLock { $0 }
        #expect(preGuests == ["vm:macos:faber-macos"])
        #expect(!preGuests.contains { $0.hasPrefix("pending-") })

        let store = try GuestReservationStore(url: dbURL)
        let macRec = try #require(try store.records(forJobId: "mac-job-1").first)
        #expect(macRec.guest == "vm:macos:faber-macos")
        #expect(macRec.processIdentity == "ephemeral-session-1")
        #expect(macRec.state == .running)

        // 2. Second macOS session targeting the SAME VM MUST be refused even though runtime would emit a different sessionId!
        do {
            _ = try router.handle("session.start", JSONValue.object([
                "platform": .string("macos"),
                "targetId": .string("mac-job-2"),
                "device": .string("faber-macos"),
            ]))
            Issue.record("Expected second foreground session on vm:macos:faber-macos to be refused")
        } catch let rpc as JSONRPCError {
            #expect(rpc.message.contains("vm:macos:faber-macos"))
        } catch is ResourceGovernor.Refusal {
            // Expected foreground contention on canonical guest key.
        }

        // Formal browsers contend for the same isolated guest as a native job.
        for product in ["safari", "chrome", "firefox"] {
            #expect(throws: JSONRPCError.self) {
                try router.handle("session.start", JSONValue.object([
                    "platform": .string("web"), "targetId": .string("web-" + product),
                    "device": .string(product),
                ]))
            }
        }
        #expect(try store.activeRecords().count == 1)
        _ = try router.handle("session.stop", .object(["session": .string("ephemeral-session-1")]))
        let webResult = try router.handle("session.start", JSONValue.object([
            "platform": .string("web"),
            "targetId": .string("web-safari"),
            "device": .string("safari"),
        ]))
        let webRec = try #require(try store.records(forJobId: "web-safari").first)
        #expect(webRec.guest == macRec.guest)
        #expect(webRec.requiresForeground == true)
        #expect(webRec.workloadKind == .browserSafari)
        if case .object(let dict) = webResult, case .string(let captureKindRaw) = dict["captureKind"] {
            #expect(captureKindRaw == CaptureKind.settledStill.rawValue)
        } else {
            Issue.record("Expected captureKind in session.start response")
        }
    }

    @Test func launchSucceededButRegisterFailedKeepsUnverifiedReservation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "faber-postlaunch-fail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let dbURL = paths.databaseURL.deletingLastPathComponent().appendingPathComponent("guest-reservations.sqlite")

        final class FailingRuntime: SessionRuntime {
            let errorToThrow: Mutex<Error>
            init(_ error: Error) { self.errorToThrow = Mutex(error) }
            func start(_ request: SessionStart) throws -> LiveSession {
                throw errorToThrow.withLock { $0 }
            }
            func stop(_ session: Session) throws -> StopOutcome { .stopped }
            func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate { throw CancellationError() }
            func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation { throw CancellationError() }
            func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt { throw CancellationError() }
        }

        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let runtime = FailingRuntime(LiveRuntimeError.ioFailed("VM booted but session registration write failed"))
        let router = try DaemonRouter(paths: paths, runtime: runtime, governor: governor)

        // Post-launch / ambiguous error: MUST keep `.unverified` reservation and NOT release RAM/foreground!
        do {
            _ = try router.handle("session.start", JSONValue.object([
                "platform": .string("linux"),
                "targetId": .string("ambiguous-launch-job"),
                "device": .string("faber-linux"),
            ]))
            Issue.record("Expected launch failure to throw")
        } catch {
            // Expected
        }
        let store = try GuestReservationStore(url: dbURL)
        let unverifiedRec = try #require(try store.records(forJobId: "ambiguous-launch-job").first)
        #expect(unverifiedRec.state == .unverified)
        #expect(unverifiedRec.guest == "vm:linux:faber-linux")
        #expect(governor.usage.activeHeavyVMs == 1)
        #expect(governor.usage.reservedBytes == 11 * gib)

        // Provable pre-launch refusal (`invalidInput`): SHOULD release cleanly without leaking RAM.
        runtime.errorToThrow.withLock { $0 = LiveRuntimeError.invalidInput("Unprovisioned VM") }
        do {
            _ = try router.handle("session.start", JSONValue.object([
                "platform": .string("windows"),
                "targetId": .string("prelaunch-refusal-job"),
                "device": .string("faber-windows"),
            ]))
            Issue.record("Expected pre-launch refusal to throw")
        } catch {
            // Expected
        }
        let releasedRec = try #require(try store.records(forJobId: "prelaunch-refusal-job").first)
        #expect(releasedRec.state == .released)
        #expect(governor.usage.activeHeavyVMs == 1) // Only the unverified linux VM remains charged!
    }

    @Test func dualConnectionBarrierRaceToPromoteGrantsExactlyOneWinner() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "faber-barrier-promote-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        for round in 0..<10 {
            let dbURL = dir.appendingPathComponent("guest-reservations-\(round).sqlite")
            let storeA = try GuestReservationStore(url: dbURL)
            let storeB = try GuestReservationStore(url: dbURL)
            let schedA = GuestScheduler(
                governor: ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib }),
                store: storeA
            )
            let schedB = GuestScheduler(
                governor: ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib }),
                store: storeB
            )

            let guestName = "race-guest-\(round)"
            let bootGen = try storeA.currentBootGeneration()
            let queuedLeaseId = "queued-race-\(round)-\(UUID().uuidString)"
            try storeA.insert(GuestReservationStore.Record(
                host: "local",
                guest: guestName,
                platform: .macos,
                workloadKind: .native,
                bootGeneration: bootGen,
                jobId: "race-job-\(round)",
                leaseId: queuedLeaseId,
                ramReservedBytes: 0,
                diskReservedBytes: 0,
                guestInternalRAMBytes: 512 * mib,
                guestInternalDiskBytes: 256 * mib,
                requiresForeground: true,
                measured: false,
                state: .queued
            ))

            let ready = DispatchGroup()
            let go = DispatchSemaphore(value: 0)
            let done = DispatchGroup()
            let winners = Mutex<[String]>([])

            for (label, sched) in [("A", schedA), ("B", schedB)] {
                ready.enter()
                done.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    ready.leave()
                    go.wait()
                    if let promoted = try? sched.promoteEligibleQueuedWorkloads(),
                       promoted.contains(where: { $0.leaseId == queuedLeaseId }) {
                        winners.withLock { $0.append(label) }
                    }
                    done.leave()
                }
            }

            ready.wait()
            go.signal()
            go.signal()
            done.wait()

            let roundWinners = winners.withLock { $0 }
            #expect(roundWinners.count == 1, "Round \(round): expected exactly 1 promotion winner, got \(roundWinners)")
            let finalRec = try #require(try storeA.record(leaseId: queuedLeaseId))
            #expect(finalRec.state == .reserving)
        }
    }

    @Test func dualConnectionBarrierCancelVsPromoteNeverLaunchesCancelledLease() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "faber-barrier-cancel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        for round in 0..<10 {
            let dbURL = dir.appendingPathComponent("guest-reservations-\(round).sqlite")
            let storeA = try GuestReservationStore(url: dbURL)
            let storeB = try GuestReservationStore(url: dbURL)
            let schedA = GuestScheduler(
                governor: ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib }),
                store: storeA
            )
            let schedB = GuestScheduler(
                governor: ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib }),
                store: storeB
            )

            let guestName = "cancel-race-guest-\(round)"
            let bootGen = try storeA.currentBootGeneration()
            let queuedLeaseId = "queued-cancel-\(round)-\(UUID().uuidString)"
            try storeA.insert(GuestReservationStore.Record(
                host: "local",
                guest: guestName,
                platform: .linux,
                workloadKind: .native,
                bootGeneration: bootGen,
                jobId: "cancel-race-job-\(round)",
                leaseId: queuedLeaseId,
                ramReservedBytes: 0,
                diskReservedBytes: 0,
                guestInternalRAMBytes: 512 * mib,
                guestInternalDiskBytes: 256 * mib,
                requiresForeground: true,
                measured: false,
                state: .queued
            ))

            let ready = DispatchGroup()
            let go = DispatchSemaphore(value: 0)
            let done = DispatchGroup()
            let cancelOutcome = Mutex<GuestCancelOutcome?>(nil)
            let promotedIds = Mutex<[String]>([])

            ready.enter()
            done.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                ready.leave()
                go.wait()
                let outcome = try? schedA.cancel(leaseId: queuedLeaseId)
                cancelOutcome.withLock { $0 = outcome }
                done.leave()
            }

            ready.enter()
            done.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                ready.leave()
                go.wait()
                let promoted = (try? schedB.promoteEligibleQueuedWorkloads()) ?? []
                promotedIds.withLock { $0 = promoted.map(\.leaseId) }
                done.leave()
            }

            ready.wait()
            go.signal()
            go.signal()
            done.wait()

            let outcome = cancelOutcome.withLock { $0 }
            let promoted = promotedIds.withLock { $0 }.contains(queuedLeaseId)
            let finalRec = try #require(try storeA.record(leaseId: queuedLeaseId))

            if outcome == .cancelledBeforeLaunch {
                #expect(promoted == false, "Round \(round): cancelled-before-launch lease MUST NEVER be promoted!")
                #expect(finalRec.state == .cancelled)
                #expect(finalRec.cancelRequested == true)
            } else {
                #expect(promoted == true, "Round \(round): if not cancelledBeforeLaunch, promote must have won")
                #expect(outcome == .cancellationRequestedWhileActive)
                #expect(finalRec.state == .reserving)
                #expect(finalRec.cancelRequested == true)
            }
        }
    }
}
#endif
