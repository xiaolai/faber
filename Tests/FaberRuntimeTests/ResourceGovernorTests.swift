import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberRuntime

@Suite("Resource admission and pressure policy")
struct ResourceGovernorTests {
    private let gib = ResourceGovernor.gib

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
}
