#if !FABER_APP_STORE
import FaberProtocol
import FaberRust
import Foundation

/// Headless preflight shared by callers that can supply a non-launching session.list probe.
public enum UpdateSafety {
    public static func blocker(ledger: URL, reservations: URL, list: () throws -> JSONValue) -> String? {
        let probe: UInt32
        do {
            if case .object(let response) = try list(), case .array(let sessions) = response["sessions"] {
                probe = sessions.isEmpty ? 0 : 1
            } else {
                probe = 2
            }
        } catch let error as POSIXError where error.code == .ENOENT || error.code == .ECONNREFUSED {
            probe = 0
        } catch {
            probe = 2
        }
        switch faber_update_gate_v1(ledger.path, reservations.path, probe) {
        case 0: return nil
        case 1: return "Active faberd design jobs are in flight. Wait for them to finish before restarting."
        case 2: return "Active faberd sessions are running. Stop active sessions before installing the update and restarting."
        case 3: return "A guest VM or runtime launch is active. Wait for it to finish before restarting."
        case 4: return "Unable to verify faberd ledger or guest reservation state before restarting. Retry shortly."
        default: return "Unable to confirm faberd is idle before restarting. Retry after current daemon work completes."
        }
    }

    enum Check: UInt32 {
        case jobs, sessions, guests
        var schema: String { String(cString: faber_update_sql_v1(rawValue * 2)) }
        var active: String { String(cString: faber_update_sql_v1(rawValue * 2 + 1)) }
    }
}
#endif
