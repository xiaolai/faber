#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Unified guest lease serialization, contention, and cancellation")
struct GuestLeaseTests {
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

    @Test func concurrentContentionAdmitsExactlyOneForegroundJob() async throws {
        let (scheduler, dir) = try makeScheduler(physicalRAMGiB: 64)
        defer { try? FileManager.default.removeItem(at: dir) }

        let admittedCount = Mutex<Int>(0)
        let queuedCount = Mutex<Int>(0)

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<12 {
                group.addTask {
                    let req = GuestJobRequest(
                        guest: "faber-macos",
                        platform: idx % 2 == 0 ? .macos : .web,
                        workloadKind: idx % 2 == 0 ? .native : .browserChrome,
                        jobId: "concurrent-\(idx)"
                    )
                    if let decision = try? scheduler.submit(req) {
                        switch decision {
                        case .admitted:
                            admittedCount.withLock { $0 += 1 }
                        case .queued:
                            queuedCount.withLock { $0 += 1 }
                        case .unavailable, .rejected:
                            break
                        }
                    }
                }
            }
        }

        #expect(admittedCount.withLock { $0 } == 1)
        #expect(queuedCount.withLock { $0 } == 11)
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
}
#endif
