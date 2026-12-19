#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import SQLite3
import Testing
@testable import FaberDaemonCore

@Suite("Guest settlement and recovery decisions")
struct GuestSchedulingTests {
    @Test func resumeCompensationPreservesUncertainCharges() throws {
        typealias Effect = GuestScheduling.Effect
        func trace(_ step: Effect, _ outcome: GuestScheduling.Outcome) throws -> [Effect] {
            var effect = try GuestScheduling.checkpoint(.resume, status: "suspended", after: step, outcome: outcome)
            var steps = [effect]
            while [.undoLedger, .undoLease, .undoRAM].contains(effect), steps.count <= 4 {
                effect = try GuestScheduling.checkpoint(.resume, status: "suspended", after: effect)
                steps.append(effect)
            }
            return steps
        }
        #expect(try trace(.reserveLease, .failure) == [.undoRAM, .failed])
        #expect(try trace(.beginResume, .failure) == [.undoLease, .undoRAM, .failed])
        #expect(try trace(.invoke, .failure) == [.undoLedger, .undoLease, .undoRAM, .failed])
        #expect(try trace(.invoke, .uncertain) == [.unverified])
        #expect(try trace(.confirmLaunch, .failure) == [.failed])
        #expect(try trace(.undoLease, .failure) == [.failed])
        #expect(try GuestScheduling.checkpoint(.resume, status: "running") == .invalidState)
    }

    @Test func recoveryUsesOnlyRequiredProbes() throws {
        for state in GuestReservationStore.ReservationState.allCases {
            for web in [false, true] {
                for zero in [false, true] {
                    for cancelled in [false, true] {
                        let reprobe = web && (state == .reprobeRequired || zero)
                        var probes = 0
                        let actual = try GuestScheduling.recover(state, web: web, zero: zero, cancelled: cancelled) {
                            probes += 1
                            return .exited
                        }
                        if !state.holdsResources {
                            #expect(actual == state && probes == 0)
                        } else if reprobe {
                            #expect(actual == .reprobeRequired && probes == 0)
                        } else if state == .paused || state == .suspended {
                            #expect(actual == state && probes == 0)
                        } else {
                            #expect(actual == (cancelled ? .cancelled : .released) && probes == 1)
                        }
                    }
                }
            }
        }
    }

    @Test func failedSecondWriteRollsBackLeaseAndHostTogether() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("leases.sqlite")
        let store = try GuestReservationStore(url: url)
        let governor = ResourceGovernor(physicalRAM: 32 * ResourceGovernor.gib, capacity: { _ in .max })
        let scheduler = GuestScheduler(governor: governor, store: store)
        guard case .admitted(let lease) = try scheduler.submit(GuestJobRequest(guest: "isolated", jobId: "job"))
        else { Issue.record("Test lease should be admitted"); return }
        let id = lease.leaseId
        _ = try scheduler.confirmLaunched(leaseId: id)
        let charge = governor.usage.reservedBytes
        var db: OpaquePointer?
        try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, """
            CREATE TRIGGER stop_fault BEFORE UPDATE ON guest_instances
            WHEN NEW.state='released' BEGIN SELECT RAISE(ABORT, 'injected failure'); END
            """, nil, nil, nil) == SQLITE_OK)
        #expect(throws: GuestReservationStore.Failure.self) {
            try scheduler.confirmExit(leaseId: id, verified: true, releaseHostIfIdle: true)
        }
        let reopened = try GuestReservationStore(url: url)
        #expect(try reopened.record(leaseId: id)?.state == .running)
        #expect(try reopened.guestInstance(guest: "isolated")?.state == .running)
        #expect(governor.usage.reservedBytes == charge)
        try #require(sqlite3_exec(db, "DROP TRIGGER stop_fault", nil, nil, nil) == SQLITE_OK)
        _ = try scheduler.confirmExit(leaseId: id, verified: true, releaseHostIfIdle: true)
        _ = try scheduler.failLaunch(leaseId: id, confirmedNotRunning: false)
        #expect(throws: GuestReservationStore.Failure.self) {
            _ = try scheduler.confirmLaunched(leaseId: id)
        }
        #expect(try reopened.record(leaseId: id)?.state == .released)
        #expect(try reopened.guestInstance(guest: "isolated")?.state == .released)
    }
}
#endif
