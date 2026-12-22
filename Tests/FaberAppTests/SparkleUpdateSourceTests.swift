#if DirectStudio
import FaberCore
import Foundation
import Sparkle
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

@MainActor
struct SparkleUpdateSourceTests {
    private let url = URL(string: "https://github.com/xiaolai/faber/releases/download/v0.4.0-build.11/Faber-0.4.0-macos-arm64.zip")!
    private let signature = Data(repeating: 42, count: 64).base64EncodedString()
    private let digest = String(repeating: "ab", count: 32)

    @Test func signedReleaseUsesBuildNumberAndEnclosure() throws {
        let update = try SparkleUpdateSource.update(
            signed: true, version: "0.4.0", build: "11", url: url, length: 987,
            enclosure: ["sparkle:edSignature": signature, "sha256": digest]
        )
        #expect(update.identity.isNewer(than: .init(version: "0.4.0", build: 10)))
        #expect(update.downloadURL == url)
        #expect(update.sha256 == digest)
        #expect(update.edSignature == signature)
        #expect(update.archiveLength == 987)
        #expect(update.releasePageURL?.lastPathComponent == "v0.4.0-build.11")
    }

    @Test func invalidOrUnsignedMetadataFailsClosed() {
        let valid = ["sparkle:edSignature": signature, "sha256": digest]
        for (signed, build, location, length, attrs) in [
            (false, "11", url, UInt64(987), valid),
            (true, "11", url, 987, [:]),
            (true, "11", url, 987, ["sparkle:edSignature": "bad", "sha256": digest]),
            (true, "11", url, 987, ["sparkle:edSignature": signature, "sha256": "bad"]),
            (true, "10", url, 987, valid),
            (true, "11", URL(string: "https://example.org/archive.zip")!, 987, valid),
            (true, "11", url, 0, valid),
            (true, "11", url, UInt64.max, valid)
        ] {
            #expect(throws: FaberUpdateError.self) {
                try SparkleUpdateSource.update(
                    signed: signed, version: "0.4.0", build: build, url: location,
                    length: length, enclosure: attrs
                )
            }
        }
    }

    @Test func delegateImplementsSparkleProbeCallbacks() {
        let source = SparkleUpdateSource()
        #expect(source.responds(to: #selector(SPUUpdaterDelegate.updater(_:mayPerform:))))
        #expect(source.responds(to: #selector(SPUUpdaterDelegate.updater(_:didFindValidUpdate:))))
        #expect(source.responds(to: #selector(SPUUpdaterDelegate.updaterDidNotFindUpdate(_:))))
        #expect(source.responds(to: #selector(SPUUpdaterDelegate.updater(_:didFinishUpdateCycleFor:error:))))
    }
}
#endif
