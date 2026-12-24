import Darwin
import FaberRuntime
import Foundation
import Testing

@Suite("RuntimeCommandRunner Pipe FD Regression", .serialized)
struct RuntimeCommandRunnerPipeTests {
    private static func openPipeFDCount() throws -> Int {
        let entries = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd")
        var pipeCount = 0
        for name in entries {
            guard let fd = Int32(name) else { continue }
            var st = stat()
            if fstat(fd, &st) == 0 && (st.st_mode & S_IFMT) == S_IFIFO {
                pipeCount += 1
            }
        }
        return pipeCount
    }

    @Test("Repeated ProcessCommandExecutor runs (success and launch failure) do not leak pipe FDs")
    func repeatedExecuteDoesNotLeakPipeFDs() throws {
        let executor = ProcessCommandExecutor()
        let queue = DispatchQueue(label: "faber.test.pipe-leak", qos: .utility)

        // Warm up the serial worker queue and Foundation task machinery before taking the baseline.
        let warmupDone = DispatchSemaphore(value: 0)
        queue.async {
            _ = try? executor.execute(RuntimeCommandSpec(executable: "/bin/echo", arguments: ["warmup"]))
            _ = try? executor.execute(RuntimeCommandSpec(executable: "/nonexistent/faber-missing-binary-2981", arguments: []))
            warmupDone.signal()
        }
        warmupDone.wait()

        let baselinePipes = try Self.openPipeFDCount()

        let iterations = 120
        let loopDone = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var loopError: (any Error)?
        queue.async {
            do {
                for idx in 0..<iterations {
                    if idx % 4 == 0 {
                        let failOut = try executor.execute(
                            RuntimeCommandSpec(
                                executable: "/nonexistent/faber-missing-binary-2981",
                                arguments: ["probe-\(idx)"]
                            )
                        )
                        #expect(failOut.exitCode == 127)
                    } else {
                        let okOut = try executor.execute(
                            RuntimeCommandSpec(
                                executable: "/bin/echo",
                                arguments: ["faber-pipe-\(idx)"]
                            )
                        )
                        #expect(okOut.exitCode == 0)
                        #expect(okOut.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines) == "faber-pipe-\(idx)")
                    }
                }
            } catch {
                loopError = error
            }
            loopDone.signal()
        }
        loopDone.wait()
        if let loopError { throw loopError }

        let afterPipes = try Self.openPipeFDCount()
        let delta = afterPipes - baselinePipes
        // 120 invocations would open 480 pipe FDs if leaked (120+ even for 1 FD/run); bounded delta tolerates parallel suites.
        #expect(
            delta <= 48,
            "Leaked pipe FDs across \(iterations) ProcessCommandExecutor runs: baseline=\(baselinePipes), after=\(afterPipes), delta=\(delta)"
        )
    }
}
