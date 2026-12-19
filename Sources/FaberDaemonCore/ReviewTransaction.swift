import Foundation
import FaberRust

/// Typed wire adapter. Each owner serializes all calls under its connection lock.
/// Rust owns SQLite, migrations, the transaction protocol and all statement lifetimes.
final class SQLStore {
    private final class Rows {
        var result = [[String?]]()
    }
    private final class Operation {
        let apply: () throws -> Void
        var error: Error?
        init(_ apply: @escaping () throws -> Void) { self.apply = apply }
    }

    let path: String
    private let handle: OpaquePointer
    private let failure: (String) -> Error
    var changes: Int32 { faber_sql_changes_v1(handle) }
    private var sqlError: Error { failure(String(cString: faber_sql_error_v1(handle))) }

    init(_ path: String, guest: Bool, failure: @escaping (String) -> Error) throws {
        #if FABER_APP_STORE
        let ledgerKind: UInt32 = 1
        #else
        let ledgerKind: UInt32 = 0
        #endif
        guard !path.utf8.contains(0), let db = faber_sql_open_v1(path, guest ? 2 : ledgerKind) else {
            throw failure("Cannot open or migrate the SQLite database in WAL mode")
        }
        self.handle = db
        self.failure = failure
        self.path = path
    }

    deinit { faber_sql_close_v1(handle) }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try withoutActuallyEscaping(body) { apply in
            var result: T?
            let op = Operation { result = .some(try apply()) }
            let status = withExtendedLifetime(op) {
                faber_sql_transaction_v1(handle, Unmanaged.passUnretained(op).toOpaque()) { context in
                    let op = Unmanaged<Operation>.fromOpaque(context!).takeUnretainedValue()
                    do { try op.apply(); return 1 }
                    catch { op.error = error; return 0 }
                }
            }
            if status == 2, let error = op.error { throw error }
            guard status == 1, let result else { throw sqlError }
            return result
        }
    }

    enum SessionAction: UInt8 {
        case boot, reconcileDesign, suspend, prepareResume, resume, undoResume, stop
    }

    func session(_ op: SessionAction, now: Int64, id: String = "") throws {
        let key = Array(id.utf8)
        switch faber_sql_session_v1(handle, op.rawValue, now, key, key.count) {
        case 1: return
        case 2: throw SQLiteLedger.Failure.invalidSession
        default: throw sqlError
        }
    }

    func query(_ sql: String, _ values: [String?]) throws -> [[String?]] {
        guard !sql.utf8.contains(0) else { throw failure("Invalid SQL") }
        var bytes = [UInt8]()
        let lengths: [Int32] = try values.map { value in
            guard let value else { return -1 }
            guard let length = Int32(exactly: value.utf8.count) else { throw failure("Oversized SQL parameter") }
            bytes.append(contentsOf: value.utf8)
            return length
        }
        let rows = Rows()
        let ok = faber_sql_query_v1(handle, sql, bytes, bytes.count, lengths, lengths.count,
                                    Unmanaged.passUnretained(rows).toOpaque()) { context, index, ptr, length in
            let rows = Unmanaged<Rows>.fromOpaque(context!).takeUnretainedValue()
            if index == 0 { rows.result.append([]) }
            let text = length < 0 ? nil : String(decoding: UnsafeBufferPointer(start: ptr, count: Int(length)), as: UTF8.self)
            rows.result[rows.result.count - 1].append(text)
        }
        guard ok == 1 else { throw sqlError }
        return rows.result
    }
}

extension SQLiteLedger {
    func reviewTransaction<T>(_ body: () throws -> T) throws -> T { try transaction(body) }
}
