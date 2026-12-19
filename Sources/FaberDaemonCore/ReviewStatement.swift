#if !FABER_APP_STORE
import FaberRust

// IDs are stable across the SQLite adapter ABI. Bind parameters separately.
enum ReviewStatement: UInt32 {
    case schema = 1
    case createSchema = 2
    case version = 3
    case object = 4
    case usage = 5
    case charge = 6
    case output = 7
    case outputs = 8
    case lookup = 9
    case createOutput = 10
    case updateOutput = 11
    case revision = 12
    case appendRevision = 13
    case issue = 14
    case createIssue = 15
    case updateIssue = 16
    case cursor = 17
    case appendEvent = 18
    case events = 19
    case revisionsPage = 20
    case issuesPage = 21
    case eventsPage = 22
    case replay = 23
    case record = 24

    func sql() throws -> String {
        guard let statement = faber_review_sql_v1(rawValue) else { throw SQLiteLedger.Failure.corruptRecord }
        return String(cString: statement)
    }
}
#endif
