#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Crash-safe guest reservation recovery and idempotency")
struct ReservationRecoveryTests {
    private let gib = ResourceGovernor.gib

    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "faber-recovery-\(UUID().uuidString)")
    }

    @Test func crashBeforeLaunchReconcilesExitedUnknownAndAlive() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("guest-reservations.sqlite")

        // Daemon boot #1: reserve 3 jobs (persist .reserving BEFORE launch), then crash before confirmLaunched!
        let store1 = try GuestReservationStore(url: dbURL)
        let gov1 = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let sched1 = GuestScheduler(governor: gov1, store: store1)

        guard case .admitted(let deadBeforeLaunch) = try sched1.submit(
            GuestJobRequest(guest: "guest-a", platform: .macos, workloadKind: .native, jobId: "never-started")
        ),
              case .admitted(let unknownBeforeLaunch) = try sched1.submit(
            GuestJobRequest(guest: "guest-b", platform: .linux, workloadKind: .native, jobId: "ambiguous-start")
        ) else {
            Issue.record("Expected both reservations admitted")
            return
        }
        #expect(try store1.record(leaseId: deadBeforeLaunch.leaseId)?.state == .reserving)
        #expect(try store1.record(leaseId: unknownBeforeLaunch.leaseId)?.state == .reserving)

        // Daemon boot #2: fresh Governor + GuestScheduler reading the persisted SQLite store.
        let store2 = try GuestReservationStore(url: dbURL)
        let gov2 = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let sched2 = GuestScheduler(governor: gov2, store: store2)

        let report = try sched2.recover(probe: { record in
            if record.jobId == "never-started" { return .exited }
            return .unknown
        })

        #expect(report.bootGeneration == 2)
        #expect(report.releasedConfirmedDead == [deadBeforeLaunch.leaseId])
        #expect(report.markedUnverified == [unknownBeforeLaunch.leaseId])
        #expect(try store2.record(leaseId: deadBeforeLaunch.leaseId)?.state == .released)
        #expect(try store2.record(leaseId: unknownBeforeLaunch.leaseId)?.state == .unverified)

        // guest-a was confirmed dead -> refunded; guest-b is unknown -> still occupies 9 GiB + 10 GiB disk!
        #expect(gov2.usage.reservedBytes == 11 * gib)
        #expect(gov2.usage.activeHeavyVMs == 1)
        #expect(gov2.usage.cloneGrowthBytes == 10 * gib)
        #expect(sched2.activeForegroundLeaseId(on: "guest-b") == unknownBeforeLaunch.leaseId)
    }

    @Test func crashAfterLaunchKeepsRunningAndPausedAndSuspendedState() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("guest-reservations.sqlite")

        let store1 = try GuestReservationStore(url: dbURL)
        let gov1 = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let sched1 = GuestScheduler(governor: gov1, store: store1)

        guard case .admitted(let runningLease) = try sched1.submit(
            GuestJobRequest(guest: "guest-run", platform: .macos, workloadKind: .native, jobId: "live-job")
        ),
              case .admitted(let suspendedLease) = try sched1.submit(
            GuestJobRequest(guest: "guest-susp", platform: .linux, workloadKind: .native, jobId: "susp-job")
        ) else {
            Issue.record("Expected both leases admitted")
            return
        }
        _ = try sched1.confirmLaunched(leaseId: runningLease.leaseId)
        _ = try sched1.confirmLaunched(leaseId: suspendedLease.leaseId)
        try sched1.confirmSuspended(leaseId: suspendedLease.leaseId)

        // Daemon crashes and restarts.
        let store2 = try GuestReservationStore(url: dbURL)
        let gov2 = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let sched2 = GuestScheduler(governor: gov2, store: store2)

        let report = try sched2.recover(probe: { _ in .alive })
        #expect(report.keptRunning == [runningLease.leaseId])
        #expect(report.keptSuspended == [suspendedLease.leaseId])

        // Running keeps 9 GiB RAM + 10 GiB disk; suspended keeps 0 RAM + 10 GiB disk.
        #expect(gov2.usage.reservedBytes == 11 * gib)
        #expect(gov2.usage.activeHeavyVMs == 1)
        #expect(gov2.usage.cloneGrowthBytes == 20 * gib)
    }

    @Test func legacyZeroReservationWebRecordIsFlaggedForReprobeWithNonZeroBudget() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("guest-reservations.sqlite")
        let ledgerURL = dir.appendingPathComponent("ledger.sqlite")

        // Create a legacy zero-reservation Web session in SQLiteLedger.
        let ledger = try SQLiteLedger(url: ledgerURL)
        let legacySession = try ledger.startSession(
            targetId: "web-legacy",
            platform: .web,
            device: "faber-macos",
            captureKind: .sampledPreview,
            sessionId: "s-web-legacy",
            ramReservedBytes: 0,
            diskReservedBytes: 0
        )

        let store = try GuestReservationStore(url: dbURL)
        let gov = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched = GuestScheduler(governor: gov, store: store)

        let report = try sched.recover(
            probe: { _ in .unknown },
            legacyWebSessions: [legacySession]
        )

        #expect(report.markedReprobeRequired == ["legacy-web-s-web-legacy"])
        let rec = try #require(try store.record(leaseId: "legacy-web-s-web-legacy"))
        #expect(rec.state == .reprobeRequired)
        #expect(rec.guestInternalRAMBytes > 0)
        #expect(rec.guestInternalDiskBytes > 0)
        #expect(gov.guestInternalUsage(for: "faber-macos").internalRAMReservedBytes == rec.guestInternalRAMBytes)
        #expect(gov.guestInternalUsage(for: "faber-macos").internalDiskReservedBytes == rec.guestInternalDiskBytes)
    }

    @Test func doubleDaemonRestartIsStrictlyIdempotentWithZeroDoubleDeduction() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("guest-reservations.sqlite")

        // Boot #1: native + background browser sharing one physical guest.
        let store1 = try GuestReservationStore(url: dbURL)
        let gov1 = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched1 = GuestScheduler(governor: gov1, store: store1)

        guard case .admitted(let native) = try sched1.submit(
            GuestJobRequest(guest: "faber-macos", platform: .macos, workloadKind: .native, jobId: "native-1")
        ),
              case .admitted(let safari) = try sched1.submit(
            GuestJobRequest(
                guest: "faber-macos",
                platform: .web,
                workloadKind: .browserSafari,
                jobId: "safari-1",
                requiresExclusiveForeground: false
            )
        ) else {
            Issue.record("Expected native and non-foreground safari admitted on shared guest")
            return
        }
        _ = try sched1.confirmLaunched(leaseId: native.leaseId)
        _ = try sched1.confirmLaunched(leaseId: safari.leaseId)
        let expectedHostRAM = gov1.usage.reservedBytes
        let expectedHostDisk = gov1.usage.cloneGrowthBytes
        let expectedGuestInternal = gov1.guestInternalUsage(for: "faber-macos")

        #expect(expectedHostRAM == 11 * gib)
        #expect(expectedHostDisk == 10 * gib)

        // Restart #1 (fresh governor + scheduler):
        let store2 = try GuestReservationStore(url: dbURL)
        let gov2 = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched2 = GuestScheduler(governor: gov2, store: store2)
        _ = try sched2.recover(probe: { _ in .alive })
        // Also call recover a second time on the SAME instance to prove in-process idempotency.
        _ = try sched2.recover(probe: { _ in .alive })

        #expect(gov2.usage.reservedBytes == expectedHostRAM)
        #expect(gov2.usage.cloneGrowthBytes == expectedHostDisk)
        #expect(gov2.usage.activeHeavyVMs == 1)
        #expect(gov2.guestInternalUsage(for: "faber-macos") == expectedGuestInternal)

        // Restart #2 (another fresh governor + scheduler):
        let store3 = try GuestReservationStore(url: dbURL)
        let gov3 = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched3 = GuestScheduler(governor: gov3, store: store3)
        let report3 = try sched3.recover(probe: { _ in .alive })

        #expect(report3.bootGeneration == 4)
        #expect(gov3.usage.reservedBytes == expectedHostRAM)
        #expect(gov3.usage.cloneGrowthBytes == expectedHostDisk)
        #expect(gov3.usage.activeHeavyVMs == 1)
        #expect(gov3.guestInternalUsage(for: "faber-macos") == expectedGuestInternal)
    }

    @Test func custom16GiBWarmGuestRetains17GiBAcrossJobExitAndDaemonRestart() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("guest-reservations.sqlite")

        // Boot #1: launch a custom 16 GiB macOS guest (16 GiB + 1 GiB overhead = 17 GiB host RAM).
        let store1 = try GuestReservationStore(url: dbURL)
        let gov1 = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let sched1 = GuestScheduler(governor: gov1, store: store1)

        guard case .admitted(let native16G) = try sched1.submit(
            GuestJobRequest(
                guest: "faber-macos-16g",
                platform: .macos,
                workloadKind: .native,
                jobId: "native-16g",
                hostGuestRAMBytes: 16 * gib
            )
        ) else {
            Issue.record("Expected 16 GiB guest admitted")
            return
        }
        _ = try sched1.confirmLaunched(leaseId: native16G.leaseId, processId: 4242, processIdentity: "tart-16g")
        #expect(native16G.hostRAMReservedBytes == 17 * gib)
        #expect(gov1.usage.reservedBytes == 19 * gib) // 2 GiB base + 17 GiB guest

        // Submit a warm-reusing browser job (0 incremental host RAM), then exit the first job!
        guard case .admitted(let warmSafari) = try sched1.submit(
            GuestJobRequest(
                guest: "faber-macos-16g",
                platform: .web,
                workloadKind: .browserSafari,
                jobId: "warm-safari",
                requiresExclusiveForeground: false
            )
        ) else {
            Issue.record("Expected warm Safari admitted on running 16 GiB guest")
            return
        }
        #expect(warmSafari.reusedGuest == true)
        #expect(warmSafari.hostRAMReservedBytes == 0)
        _ = try sched1.confirmLaunched(leaseId: warmSafari.leaseId)

        // Exit native16G (zeros its job row), leaving ONLY warmSafari (ramReservedBytes == 0) active!
        _ = try sched1.confirmExit(leaseId: native16G.leaseId, verified: true, releaseHostIfIdle: false)
        #expect(gov1.usage.reservedBytes == 19 * gib)

        // Restart daemon #2: MUST recover 17 GiB (19 GiB total), NEVER default 9 GiB (11 GiB total)!
        let store2 = try GuestReservationStore(url: dbURL)
        let gov2 = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let sched2 = GuestScheduler(governor: gov2, store: store2)
        _ = try sched2.recover(probe: { _ in .alive })

        #expect(gov2.usage.reservedBytes == 19 * gib)
        #expect(gov2.usage.activeHeavyVMs == 1)
        let persistedInst = try #require(try store2.guestInstance(host: "local", guest: "faber-macos-16g"))
        #expect(persistedInst.configuredRAMBytes == 16 * gib)
        #expect(persistedInst.hostRAMReservedBytes == 17 * gib)
        #expect(persistedInst.processId == 4242)
        #expect(persistedInst.processIdentity == "tart-16g")

        // Even if warmSafari exits with releaseHostIfIdle: false (idle warm 16 GiB VM), restart #3 STILL recovers 17 GiB!
        _ = try sched2.confirmExit(leaseId: warmSafari.leaseId, verified: true, releaseHostIfIdle: false)
        let store3 = try GuestReservationStore(url: dbURL)
        let gov3 = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let sched3 = GuestScheduler(governor: gov3, store: store3)
        _ = try sched3.recover(probe: { _ in .alive })
        #expect(gov3.usage.reservedBytes == 19 * gib)
        #expect(gov3.usage.activeHeavyVMs == 1)
    }

    @Test func cancelIntentPersistsAcrossDaemonRestart() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("guest-reservations.sqlite")

        let store1 = try GuestReservationStore(url: dbURL)
        let gov1 = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched1 = GuestScheduler(governor: gov1, store: store1)

        guard case .admitted(let activeLease) = try sched1.submit(
            GuestJobRequest(guest: "faber-macos", platform: .macos, workloadKind: .native, jobId: "cancellable-job")
        ) else {
            Issue.record("Expected job admitted")
            return
        }
        _ = try sched1.confirmLaunched(leaseId: activeLease.leaseId)

        // Cancel active job: must persist cancel_requested=1 in SQLite and NOT prematurely refund!
        let outcome = try sched1.cancel(leaseId: activeLease.leaseId)
        #expect(outcome == .cancellationRequestedWhileActive)
        #expect(try store1.record(leaseId: activeLease.leaseId)?.cancelRequested == true)
        #expect(gov1.usage.reservedBytes == 11 * gib)

        // Restart #1 while process is still alive: cancel intent MUST survive restart!
        let store2 = try GuestReservationStore(url: dbURL)
        let gov2 = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched2 = GuestScheduler(governor: gov2, store: store2)
        let reportAlive = try sched2.recover(probe: { _ in .alive })
        #expect(reportAlive.cancelRequested == [activeLease.leaseId])
        #expect(try store2.record(leaseId: activeLease.leaseId)?.cancelRequested == true)
        #expect(gov2.usage.reservedBytes == 11 * gib)

        // Restart #2 once process exits: transitions to terminal `.cancelled` and frees resources!
        let store3 = try GuestReservationStore(url: dbURL)
        let gov3 = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched3 = GuestScheduler(governor: gov3, store: store3)
        let reportExited = try sched3.recover(probe: { _ in .exited })
        #expect(reportExited.releasedConfirmedDead == [activeLease.leaseId])
        #expect(try store3.record(leaseId: activeLease.leaseId)?.state == .cancelled)
        #expect(gov3.usage.reservedBytes == 2 * gib)
    }

    @Test func crossGuestQueueWakesOnDaemonRestartWhenDeadGuestReleasesCapacity() throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("guest-reservations.sqlite")

        // 32 GiB host (1 heavy VM slot): guest-a running, guest-b queued waiting on capacity.
        let store1 = try GuestReservationStore(url: dbURL)
        let gov1 = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched1 = GuestScheduler(governor: gov1, store: store1)

        guard case .admitted(let leaseA) = try sched1.submit(
            GuestJobRequest(guest: "guest-a", platform: .macos, workloadKind: .native, jobId: "job-a")
        ) else {
            Issue.record("Expected guest-a admitted")
            return
        }
        _ = try sched1.confirmLaunched(leaseId: leaseA.leaseId)

        guard case .queued(let leaseBId, _, _) = try sched1.submit(
            GuestJobRequest(guest: "guest-b", platform: .linux, workloadKind: .native, jobId: "job-b")
        ) else {
            Issue.record("Expected guest-b queued")
            return
        }

        // Daemon crashes and restarts; guest-a is confirmed dead -> recover() MUST wake guest-b!
        let store2 = try GuestReservationStore(url: dbURL)
        let gov2 = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 200 * gib })
        let sched2 = GuestScheduler(governor: gov2, store: store2)

        let report = try sched2.recover(probe: { rec in
            rec.jobId == "job-a" ? .exited : .alive
        })
        #expect(report.releasedConfirmedDead == [leaseA.leaseId])
        #expect(report.promotedFromQueue.map(\.leaseId) == [leaseBId])
        #expect(report.queuedCount == 0)
        #expect(try store2.record(leaseId: leaseBId)?.state == .reserving)
        #expect(sched2.activeForegroundLeaseId(on: "guest-b") == leaseBId)
        #expect(gov2.usage.activeHeavyVMs == 1)
    }
}
#endif
