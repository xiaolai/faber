import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberRuntime

@Suite("Resource admission and pressure policy")
struct ResourceGovernorTests {
    private let gib = ResourceGovernor.gib

    @Test func recoveryPreservesIndependentHighWaterMarks() throws {
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in .max })
        func reservation(_ ram: UInt64, _ disk: UInt64) throws -> ResourceGovernor.Reservation {
            let data = try JSONSerialization.data(withJSONObject: ["platform": "linux", "ramBytes": ram, "growthBytes": disk])
            return try JSONDecoder().decode(ResourceGovernor.Reservation.self, from: data)
        }
        governor.recoverHostGuest("guest", reservation: try reservation(16 * gib, gib), state: .paused)
        governor.recoverHostGuest("guest", reservation: try reservation(8 * gib, 2 * gib), state: .suspended)
        #expect(governor.usage.reservedBytes == ResourceGovernor.baselineBytes + 16 * gib)
        #expect(governor.usage.cloneGrowthBytes == 2 * gib)
        #expect(governor.hostGuestState("guest") == .paused)
    }

    @Test func pressureUsesSignedPriorityAndOnlyEligibleGuests() throws {
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in .max })
        for (id, platform) in [("web", FaberPlatform.web), ("older", .linux), ("newer", .macos)] {
            try governor.admit(.init(platform: platform), id: id)
            governor.touch(id, background: true, priority: id == "older" ? Int.max : Int.min)
        }
        #expect(governor.pressureChanged(.normal) == nil)
        #expect(governor.pressureChanged(.warning)?.id == "older")
        let token = try #require(governor.pressureChanged(.critical))
        #expect(token.id == "newer")
        governor.touch("newer", background: false)
        #expect(!governor.isCurrent(token))
        governor.markSuspended("older")
        #expect(governor.pressureChanged(.critical) == nil)
    }

    @Test func ceilingAndPausedGuests() throws {
        for (memory, expected) in [(8, 0), (10, 0), (16, 6 * gib), (32, 96 * gib / 5), (64, 192 * gib / 5)] {
            #expect(ResourceGovernor(physicalRAM: UInt64(memory) * gib).ceilingBytes == expected)
        }
        let governor = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in .max })
        let vm = ResourceGovernor.Reservation(platform: .macos)
        #expect(governor.usage.reservedBytes == 2 * gib)
        try governor.admit(vm, id: "a")
        governor.markPaused("a")
        #expect(governor.usage.reservedBytes == 11 * gib)
        #expect(throws: ResourceGovernor.Refusal.self) { try governor.admit(vm, id: "b") }
        try governor.reserveResume("a")
        #expect(governor.usage.reservedBytes == 11 * gib)
        governor.markSuspended("a")
        #expect(governor.usage.reservedBytes == 2 * gib)
        #expect(governor.usage.cloneGrowthBytes == 10 * gib)
        try governor.admit(vm, id: "b")
        #expect(throws: ResourceGovernor.Refusal.self) { try governor.reserveResume("a") }
        governor.release("b")
        try governor.reserveResume("a")
        #expect(governor.usage.activeHeavyVMs == 1)
        #expect(governor.usage.cloneGrowthBytes == 10 * gib)
    }

    @Test func diskBoundaryAndTemporaryClones() throws {
        let available = Mutex<UInt64?>(26 * gib)
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in available.withLock { $0 } })
        try governor.admit(.init(platform: .linux, guestRAMBytes: 6 * gib), id: "a")
        let avd = ResourceGovernor.Reservation(platform: .android, guestRAMBytes: 2 * gib)
        #expect(avd.ramBytes == 5 * gib / 2 && avd.growthBytes == 4 * gib)
        available.withLock { $0 = 30 * gib - 1 }
        #expect(throws: ResourceGovernor.Refusal.self) { try governor.admit(avd, id: "b") }
        available.withLock { $0 = 30 * gib }
        #expect(throws: CancellationError.self) {
            try governor.withTemporaryReservation(platform: .ios) {
                #expect(governor.usage.cloneGrowthBytes == 14 * gib)
                throw CancellationError()
            }
        }
        #expect(governor.usage.cloneGrowthBytes == 10 * gib)
        available.withLock { $0 = nil }
        #expect(throws: ResourceGovernor.Refusal.self) { try governor.admit(avd, id: "c") }
        #expect(throws: ResourceGovernor.Refusal.self) { try governor.checkDiskHeadroom(additionalGrowth: .max) }
    }

    @Test func concurrentAdmission() async throws {
        let governor = ResourceGovernor(physicalRAM: 64 * gib, maxActiveHeavyVMs: 9, capacity: { _ in .max })
        await withTaskGroup(of: Void.self) { tasks in
            for index in 0..<30 {
                tasks.addTask { try? governor.admit(.init(platform: .windows), id: String(index)) }
            }
        }
        #expect(governor.usage.activeHeavyVMs == 2)
        #expect(governor.usage.reservedBytes == 20 * gib)
        let smaller = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in .max })
        for id in ["a", "b"] { try smaller.admit(.init(platform: .linux, guestRAMBytes: 6 * gib), id: id) }
        #expect(smaller.usage.reservedBytes == 16 * gib)
        #expect(throws: ResourceGovernor.Refusal.self) {
            try smaller.admit(.init(platform: .android, guestRAMBytes: .max), id: "overflow")
        }
    }

    @Test func pressureSelection() throws {
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in .max })
        for id in ["foreground", "a", "b"] { try governor.admit(.init(platform: .ios), id: id) }
        #expect(governor.pressureChanged(.warning) == nil)
        governor.touch("a", background: true, priority: 10)
        governor.touch("b", background: true, priority: 1)
        let candidate = try #require(governor.pressureChanged(.warning))
        #expect(candidate.id == "a")
        governor.touch("a")
        #expect(!governor.isCurrent(candidate))
        governor.touch("b")
        #expect(governor.pressureChanged(.critical)?.id == "b")
        #expect(throws: ResourceGovernor.Refusal.self) { try governor.admit(.init(platform: .web), id: "d") }
        #expect(governor.pressureChanged(.normal) == nil)
        try governor.admit(.init(platform: .web), id: "d")
    }

    @Test func setupAndStartRefuseBeforeWritingImages() throws {
        struct NoCommands: RuntimeCommandExecutor {
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                Issue.record("Attempted to start a tool before admission")
                throw CancellationError()
            }
        }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 0 })
        let manager = LocalVMManager(executor: NoCommands(), vmRootDirectory: root, governor: governor)
        for platform in LocalVMManager.supportedPlatforms {
            #expect(throws: ResourceGovernor.Refusal.self) { try manager.setup(platform: platform) }
            #expect(throws: ResourceGovernor.Refusal.self) { try manager.start(platform: platform) }
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func sixTierRAMCapacitySlots() throws {
        let tiers: [(UInt64, Int)] = [
            (16, 0),
            (24, 1),
            (32, 1),
            (48, 2),
            (64, 2),
            (128, 2),
        ]
        // 1. Formula verification across all 6 tiers.
        let computed = tiers.map { ResourceGovernor.defaultDesktopGuestSlots(physicalRAM: $0.0 * gib) }
        #expect(computed == [0, 1, 1, 2, 2, 2])

        // 2. Live admission verification: admit default 8 GiB macOS guests until refused.
        for (ramGiB, expectedSlots) in tiers {
            let governor = ResourceGovernor(physicalRAM: ramGiB * gib, capacity: { _ in .max })
            #expect(governor.defaultDesktopGuestSlots == expectedSlots)
            var admitted = 0
            for idx in 0..<4 {
                if (try? governor.admit(.init(platform: .macos), id: "guest-\(idx)")) != nil {
                    admitted += 1
                }
            }
            #expect(admitted == expectedSlots)
        }
    }

    @Test func diskUnknownAndUnmeasuredZeroWebRejected() throws {
        // Unknown disk capacity must fail closed with .unavailable + remediation.
        let unknownDiskGovernor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in nil })
        let native = ResourceGovernor.WorkloadBudget(
            workloadId: "w-native",
            guestId: "faber-macos",
            kind: .native
        )
        let preflight = unknownDiskGovernor.dryRun(native)
        #expect(preflight.availability == .unavailable)
        #expect(preflight.displayState == .unavailable)
        #expect(preflight.remediation?.isEmpty == false)
        #expect(throws: ResourceGovernor.Refusal.self) {
            try unknownDiskGovernor.admitWorkload(native)
        }

        // Unmeasured Web workload must NEVER pretend to be zero-cost.
        let healthyGovernor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 100 * gib })
        let zeroWeb = ResourceGovernor.WorkloadBudget(
            workloadId: "w-zero-web",
            guestId: "faber-macos",
            kind: .browserSafari,
            guestInternalRAMBytes: 0,
            guestInternalDiskBytes: 0,
            measured: false
        )
        let webPreflight = healthyGovernor.dryRun(zeroWeb)
        #expect(webPreflight.availability == .unavailable)
        #expect(webPreflight.remediation?.isEmpty == false)
        #expect(throws: ResourceGovernor.Refusal.self) {
            try healthyGovernor.admitWorkload(zeroWeb)
        }
    }

    @Test func dryRunZeroSideEffectsAndTwoLayerAccounting() throws {
        let governor = ResourceGovernor(physicalRAM: 32 * gib, capacity: { _ in 100 * gib })
        let usageBefore = governor.usage
        let guestBefore = governor.guestInternalUsage(for: "faber-macos")

        let native = ResourceGovernor.WorkloadBudget(
            workloadId: "job-native",
            guestId: "faber-macos",
            kind: .native
        )
        let firstDry = governor.dryRun(native)
        #expect(firstDry.availability == .available)
        #expect(firstDry.reusedGuestId == nil)
        #expect(firstDry.incrementalHostRAMBytes == 9 * gib)
        #expect(firstDry.incrementalHostDiskBytes == 10 * gib)
        #expect(firstDry.incrementalGuestRAMBytes == 512 * ResourceGovernor.mib)
        #expect(firstDry.incrementalGuestDiskBytes == 256 * ResourceGovernor.mib)

        // Zero side effects proof: governor state is completely unchanged after dryRun.
        #expect(governor.usage == usageBefore)
        #expect(governor.guestInternalUsage(for: "faber-macos") == guestBefore)
        #expect(!governor.hasHostGuest("faber-macos"))

        // Admit native workload on faber-macos (host charges 9 GiB once, guest internal charges 512 MiB).
        _ = try governor.admitWorkload(native)
        #expect(governor.usage.reservedBytes == 11 * gib) // 2 GiB base + 9 GiB VM (NOT 11.5 GiB!)
        #expect(governor.usage.activeHeavyVMs == 1)
        #expect(governor.guestInternalUsage(for: "faber-macos").internalRAMReservedBytes == 512 * ResourceGovernor.mib)

        // Dry-run Safari on the SAME guest while native holds foreground:
        // must show reusedGuestId, 0 incremental host RAM/disk, and queued due to foreground lock.
        let safari = ResourceGovernor.WorkloadBudget(
            workloadId: "job-safari",
            guestId: "faber-macos",
            kind: .browserSafari
        )
        let safariDry = governor.dryRun(safari, activeForegroundJob: "job-native")
        #expect(safariDry.availability == .queued)
        #expect(safariDry.reusedGuestId == "faber-macos")
        #expect(safariDry.incrementalHostRAMBytes == 0)
        #expect(safariDry.incrementalHostDiskBytes == 0)
        #expect(safariDry.exclusiveDisplayLockedBy == "job-native")
        #expect(safariDry.queueReason != nil)

        // Still zero side effects from safariDry.
        #expect(governor.guestInternalUsage(for: "faber-macos").activeWorkloadIds == ["job-native"])

        // Pause keeps host RAM + guest internal RAM; suspend refunds RAM while keeping disk.
        governor.updateWorkloadState("job-native", on: "faber-macos", state: .paused)
        #expect(governor.usage.reservedBytes == 11 * gib)
        #expect(governor.usage.cloneGrowthBytes == 10 * gib)
        governor.updateWorkloadState("job-native", on: "faber-macos", state: .suspended)
        #expect(governor.usage.reservedBytes == 2 * gib)
        #expect(governor.usage.cloneGrowthBytes == 10 * gib)
    }

    @Test func legacyWebReservationHasNonZeroBudgetAndChecksDisk() throws {
        let webRes = ResourceGovernor.Reservation(platform: .web)
        #expect(webRes.ramBytes == ResourceGovernor.WorkloadBudget.defaultInternalRAM(for: .browserPreview))
        #expect(webRes.growthBytes == ResourceGovernor.WorkloadBudget.defaultInternalDisk(for: .browserPreview))
        #expect(webRes.ramBytes > 0)
        #expect(webRes.growthBytes > 0)

        // Unknown disk capacity must fail closed for .web too (never skip disk check).
        let unknownDisk = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in nil })
        #expect(throws: ResourceGovernor.Refusal.self) {
            try unknownDisk.admit(webRes, id: "web-unknown-disk")
        }

        // Insufficient disk headroom must refuse .web.
        let lowDisk = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in ResourceGovernor.diskFloorBytes })
        #expect(throws: ResourceGovernor.Refusal.self) {
            try lowDisk.admit(webRes, id: "web-low-disk")
        }

        // Healthy disk admits .web and accounts for both RAM and disk growth.
        let healthy = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 100 * gib })
        try healthy.admit(webRes, id: "web-ok")
        #expect(healthy.usage.reservedBytes == 2 * gib + webRes.ramBytes)
        #expect(healthy.usage.cloneGrowthBytes == webRes.growthBytes)
    }

    @Test func localVMManagerRoutesThroughUnifiedReservationCoordinator() throws {
        final class SpyCoordinator: VMReservationCoordinator {
            let events = Mutex<[String]>([])
            func reserveVMStart(
                platform: FaberPlatform,
                guestId: String,
                hostGuestRAMBytes: UInt64?,
                at volumeURL: URL
            ) throws -> String {
                events.withLock { $0.append("reserve:\(platform.rawValue)") }
                return "lease-spy-1"
            }
            func confirmVMStarted(
                leaseId: String,
                guestId: String,
                configuredRAMBytes: UInt64,
                processId: Int32?,
                processIdentity: String?
            ) throws {
                events.withLock { $0.append("confirm:\(leaseId)") }
                throw LiveRuntimeError.invalidInput("Acknowledgement rejected after launch")
            }
            func failVMStart(leaseId: String, confirmedNotRunning: Bool) throws {
                events.withLock { $0.append("fail:\(leaseId):\(confirmedNotRunning)") }
            }
            func confirmVMStopped(platform: FaberPlatform, guestId: String, verified: Bool) throws {
                events.withLock { $0.append("stop:\(platform.rawValue):\(verified)") }
            }
        }
        struct FailingLaunchExecutor: RuntimeCommandExecutor {
            let coordinator: SpyCoordinator
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                // By the time any backend command runs, reserveVMStart MUST already have committed!
                if spec.arguments.contains("run") || spec.arguments.contains("start") {
                    coordinator.events.withLock { $0.append("exec:\(spec.executable)") }
                    return RuntimeCommandOutput(exitCode: 1, stdout: Data(), stderr: Data("boom".utf8))
                }
                return RuntimeCommandOutput(exitCode: 0, stdout: Data("[]".utf8), stderr: Data())
            }
        }

        let root = FileManager.default.temporaryDirectory.appending(path: "faber-vm-coord-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let spy = SpyCoordinator()
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in 200 * gib })
        let manager = LocalVMManager(
            executor: FailingLaunchExecutor(coordinator: spy),
            vmRootDirectory: root,
            governor: governor,
            reservationCoordinator: spy
        )
        _ = try? manager.start(platform: .windows, name: "faber-windows")
        let recorded = spy.events.withLock { $0 }
        #expect(recorded.first == "reserve:windows")
        #expect(recorded.contains("fail:lease-spy-1:true"))

        spy.events.withLock { $0.removeAll() }
        #expect(throws: LiveRuntimeError.self) {
            try manager.admittingVM(.windows, name: "started", ram: nil) {}
        }
        #expect(spy.events.withLock { $0 } == ["reserve:windows", "confirm:lease-spy-1", "fail:lease-spy-1:false"])

        spy.events.withLock { $0.removeAll() }
        #expect(throws: LiveRuntimeError.self) {
            try manager.admittingVM(.windows, name: "unknown", ram: nil) {
                throw LiveRuntimeError.ioFailed("Lost launch reply")
            }
        }
        #expect(spy.events.withLock { $0 } == ["reserve:windows", "fail:lease-spy-1:false"])

        spy.events.withLock { $0.removeAll() }
        try manager.admittingVM(.windows, name: "temporary", ram: nil, temporary: true) {}
        #expect(spy.events.withLock { $0 } == ["reserve:windows", "fail:lease-spy-1:true"])
    }

    @Test func availableCapacityResolvesSymlinksMissingAncestorsAndFallbacks() throws {
        // 1. /tmp symlink and non-existent nested --root paths under /tmp must report real volume headroom.
        let tmpRoot = URL(fileURLWithPath: "/tmp")
        let tmpCapacity = try #require(ResourceGovernor.availableCapacity(at: tmpRoot))
        #expect(tmpCapacity > 0)

        let nonexistentNested = URL(fileURLWithPath: "/tmp/faber-missing-\(UUID().uuidString)/nested/daemon-root")
        let nestedCapacity = try #require(ResourceGovernor.availableCapacity(at: nonexistentNested))
        #expect(nestedCapacity > 0)

        // 2. Custom symlink to a temporary directory + non-existent child beneath the symlink.
        let baseDir = FileManager.default.temporaryDirectory
            .appending(path: "faber-cap-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        let realTarget = baseDir.appending(path: "real-root", directoryHint: .isDirectory)
        let symlinkDir = baseDir.appending(path: "link-root", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: realTarget, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: baseDir) }
        try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: realTarget)

        let symlinkCapacity = try #require(ResourceGovernor.availableCapacity(at: symlinkDir))
        #expect(symlinkCapacity > 0)
        let symlinkNestedCapacity = try #require(
            ResourceGovernor.availableCapacity(at: symlinkDir.appending(path: "future/vms/root"))
        )
        #expect(symlinkNestedCapacity > 0)

        // 3. Fallback chain must never spuriously return 0 when a fallback probe reports real free space.
        #expect(ResourceGovernor.resolveAvailableCapacity(
            important: 0, available: Int(50 * gib), fileSystemFree: 60 * gib
        ) == 50 * gib)
        #expect(ResourceGovernor.resolveAvailableCapacity(
            important: nil, available: 0, fileSystemFree: 60 * gib
        ) == 60 * gib)
        #expect(ResourceGovernor.resolveAvailableCapacity(
            important: 0, available: 0, fileSystemFree: 60 * gib
        ) == 60 * gib)
        #expect(ResourceGovernor.resolveAvailableCapacity(
            important: 0, available: 0, fileSystemFree: 0
        ) == 0)
        #expect(ResourceGovernor.resolveAvailableCapacity(
            important: nil, available: nil, fileSystemFree: nil
        ) == nil)
    }
}
