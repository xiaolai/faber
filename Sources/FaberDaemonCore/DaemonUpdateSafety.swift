#if !FABER_APP_STORE
import FaberCore
import Foundation

public enum DaemonUpdateSafety {
    public static func blocker(paths: DaemonPaths = .standard) async -> String? {
        await Task.detached(priority: .utility) {
            UpdateSafety.blocker(
                ledger: paths.databaseURL,
                reservations: paths.rootURL.appendingPathComponent("state/guest-reservations.sqlite")
            ) {
                try FaberDaemonClient(paths: paths, timeout: 2).call("session.list", params: nil, autoLaunch: false)
            }
        }.value
    }
}
#endif
