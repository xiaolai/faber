#if !FABER_APP_STORE
import Foundation
#if FABER_RUST_CORE
import FaberRust

private final class ReviewTransactionPort {
    let perform: (UInt32) throws -> Void
    var failure: Error?

    init(_ perform: @escaping (UInt32) throws -> Void) { self.perform = perform }

    static func step(_ context: UnsafeMutableRawPointer?, _ code: UInt32) -> UInt32 {
        guard let context else { return 0 }
        let port = Unmanaged<ReviewTransactionPort>.fromOpaque(context).takeUnretainedValue()
        do {
            try port.perform(code)
            return 1
        } catch {
            // A failed rollback must surface even when the original error was a domain rejection.
            port.failure = error
            return 0
        }
    }
}
#endif

extension SQLiteLedger {
    func reviewTransaction<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            let before = reviewActivity
            do {
                #if FABER_RUST_CORE
                return try withoutActuallyEscaping(body) { apply in
                    var value: T?
                    let port = ReviewTransactionPort { [self] step in
                        switch step {
                        case 0: try query("BEGIN IMMEDIATE")
                        case 1: value = .some(try apply())
                        case 2: try query("COMMIT")
                        case 3: try query("ROLLBACK")
                        default: throw Failure.corruptRecord
                        }
                    }
                    let committed = withExtendedLifetime(port) {
                        faber_review_transaction_v1(Unmanaged.passUnretained(port).toOpaque(), { ReviewTransactionPort.step($0, $1) })
                    }
                    if let error = port.failure { throw error }
                    guard committed == 1, let value else { throw Failure.corruptRecord }
                    return value
                }
                #else
                try query("BEGIN IMMEDIATE")
                do {
                    let value = try body()
                    try query("COMMIT")
                    return value
                } catch {
                    try query("ROLLBACK")
                    throw error
                }
                #endif
            } catch {
                reviewActivity = before
                throw error
            }
        }
    }
}
#endif
