#if DirectStudio && !FABER_APP_STORE
import FaberCore
import Foundation
import Sparkle

/// Sparkle probes the signed feed. Faber owns the schedule and the single,
/// daemon-aware installation transaction for the app, CLI and helper.
@MainActor
final class SparkleUpdateSource: NSObject, SPUUpdaterDelegate {
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil
    )
    private var started = false
    private var pending: CheckedContinuation<FaberAvailableUpdate?, Error>?
    private var result: Result<FaberAvailableUpdate?, Error>?

    func check() async throws -> FaberAvailableUpdate? {
        let updater = controller.updater
        if !started {
            try updater.start()
            started = true
        }
        guard pending == nil, !updater.sessionInProgress else {
            throw FaberUpdateError.invalidResponse
        }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            updater.checkForUpdateInformation()
        }
    }

    // Reject independently scheduled installs even if an old preference enables them.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard updateCheck == .updateInformation else { throw FaberUpdateError.invalidResponse }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        guard pending != nil else { return }
        result = Result {
            try Self.update(
                signed: item.signingValidationStatus == .succeeded,
                version: item.displayVersionString, build: item.versionString,
                url: item.fileURL, length: item.contentLength,
                enclosure: item.propertiesDictionary["enclosure"] as? [String: String],
                notes: item.itemDescription
            )
        }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        guard pending != nil else { return }
        result = .success(nil)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        guard let continuation = pending else { return }
        pending = nil
        let outcome = result ?? .failure(error ?? FaberUpdateError.invalidResponse)
        result = nil
        continuation.resume(with: outcome)
    }

    static func update(
        signed: Bool, version: String, build: String, url: URL?, length: UInt64,
        enclosure: [String: String]?, notes: String? = nil
    ) throws -> FaberAvailableUpdate {
        guard signed else {
            throw FaberUpdateError.codeSignatureInvalid("The Sparkle feed signature is missing or invalid.")
        }
        let base = "https://github.com/xiaolai/faber/releases"
        let tag = "v\(version)-build.\(build)"
        guard FaberSemver(parsing: version)?.description == version,
              let number = Int(build), number > 0, String(number) == build,
              let url, url.absoluteString == "\(base)/download/\(tag)/Faber-\(version)-macos-arm64.zip",
              let size = Int64(exactly: length), size > 0,
              let signature = enclosure?["sparkle:edSignature"], Data(base64Encoded: signature)?.count == 64,
              let digest = enclosure?["sha256"], digest.utf8.count == 64,
              digest.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { throw FaberUpdateError.invalidManifest }
        return FaberAvailableUpdate(
            version: version, build: number, notes: notes, downloadURL: url, sha256: digest,
            releasePageURL: URL(string: "\(base)/tag/\(tag)"), edSignature: signature, archiveLength: size
        )
    }
}
#endif
