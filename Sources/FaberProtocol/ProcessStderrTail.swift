import Darwin
import Foundation

/// Thread-safe, bounded stderr pipe collector that drains concurrently to avoid
/// >64 KB pipe deadlocks and returns a redacted trailing diagnostic snippet.
public final class BoundedStderrTail: @unchecked Sendable {
    public let pipe = Pipe()
    private let maxBytes: Int
    private let lock = NSLock()
    private var buffer = Data()
    private let group = DispatchGroup()
    private var started = false
    private var finished = false

    public init(maxBytes: Int = 2048) {
        self.maxBytes = max(128, maxBytes)
    }

    /// Call immediately after `process.run()` so child writes never block on a full pipe buffer.
    public func startDraining() {
        lock.withLock {
            guard !started else { return }
            started = true
        }
        try? pipe.fileHandleForWriting.close()
        let reader = pipe.fileHandleForReading
        group.enter()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            defer {
                try? reader.close()
                self?.group.leave()
            }
            while let chunk = try? reader.read(upToCount: 4096), !chunk.isEmpty {
                guard let self else { return }
                self.lock.withLock {
                    self.buffer.append(chunk)
                    if self.buffer.count > self.maxBytes {
                        self.buffer.removeFirst(self.buffer.count - self.maxBytes)
                    }
                }
            }
        }
    }

    /// Closes the pipe handles if `process.run()` threw before `startDraining()`.
    public func cancelBeforeStart() {
        try? pipe.fileHandleForWriting.close()
        try? pipe.fileHandleForReading.close()
    }

    /// Waits briefly for EOF on the drain thread and returns a redacted UTF-8 tail string (nil if empty).
    public func finishRedacted(waitTimeout: DispatchTimeInterval = .milliseconds(250)) -> String? {
        let needsWait = lock.withLock { () -> Bool in
            if finished { return false }
            finished = true
            return started
        }
        if needsWait {
            _ = group.wait(timeout: .now() + waitTimeout)
        } else {
            cancelBeforeStart()
        }
        let rawData = lock.withLock { buffer }
        guard !rawData.isEmpty else { return nil }
        let text = String(decoding: rawData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let redacted = FaberLogRedactor().logField(text, maxBytes: maxBytes)
        return redacted.isEmpty ? nil : redacted
    }
}
