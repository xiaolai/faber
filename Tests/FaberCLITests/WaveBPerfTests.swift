@testable import FaberCLI
import FaberConformance
import FaberDaemonCore
import FaberProtocol
import Foundation
import Testing

@Suite("Wave B: faber check batching & FABER_CONFORMANCE_BIN propagation")
struct WaveBCheckPerfTests {
    private static func makeFakeConformanceBin(at url: URL, protocolVersion: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        if [ "$1" = "protocol" ] && [ "$2" = "--json" ]; then
          printf '{"protocol":%d}\\n' \(protocolVersion)
          exit 0
        fi
        exit 0
        """
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test("resolveConformanceBin checks protocol compatibility, honors dev profile, and never trusts target repos")
    func resolveConformanceBinPrecedenceAndSecurity() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-bin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // 1. Compatible explicit FABER_CONFORMANCE_BIN resolves to the exact fixture path.
        let goodEnvBin = root.appendingPathComponent("good-conformance")
        try Self.makeFakeConformanceBin(at: goodEnvBin, protocolVersion: CheckCommands.expectedConformanceProtocol)
        let resolvedGood = CheckCommands.resolveConformanceBin(
            environment: ["FABER_CONFORMANCE_BIN": goodEnvBin.path],
            profile: .stable
        )
        #expect(resolvedGood == goodEnvBin.standardizedFileURL.path)

        // 2. Stale explicit FABER_CONFORMANCE_BIN is rejected (never returned).
        let staleEnvBin = root.appendingPathComponent("stale-conformance")
        try Self.makeFakeConformanceBin(at: staleEnvBin, protocolVersion: 1)
        let resolvedStale = CheckCommands.resolveConformanceBin(
            environment: ["FABER_CONFORMANCE_BIN": staleEnvBin.path],
            profile: .stable
        )
        #expect(resolvedStale != staleEnvBin.standardizedFileURL.path)

        // 3. Untrusted target repo `core/target/release/faber-conformance` is never selected.
        let untrustedRepo = root.appendingPathComponent("untrusted-target-repo", isDirectory: true)
        let untrustedBin = untrustedRepo.appendingPathComponent("core/target/release/faber-conformance")
        try Self.makeFakeConformanceBin(at: untrustedBin, protocolVersion: CheckCommands.expectedConformanceProtocol)
        let prevCwd = FileManager.default.currentDirectoryPath
        FileManager.default.changeCurrentDirectoryPath(untrustedRepo.path)
        defer { FileManager.default.changeCurrentDirectoryPath(prevCwd) }
        let resolvedFromCwd = CheckCommands.resolveConformanceBin(environment: [:], profile: .stable)
        #expect(resolvedFromCwd != untrustedBin.standardizedFileURL.path)
    }

    @Test("CheckCommands batches multiple sourcePaths for the same platform into one static receipt")
    func batchesMultipleSourcePathsPerPlatform() throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-batch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        let dirA = repo.appendingPathComponent("Sources/FeatureA", isDirectory: true)
        let dirB = repo.appendingPathComponent("Sources/FeatureB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        try Data("import SwiftUI\nstruct AView: View { var body: some View { Text(\"A\") } }\n".utf8)
            .write(to: dirA.appendingPathComponent("AView.swift"))
        try Data("import SwiftUI\nstruct BView: View { var body: some View { Text(\"B\") } }\n".utf8)
            .write(to: dirB.appendingPathComponent("BView.swift"))

        let manifest = """
        version: 1
        project:
          id: wb-batch
          name: WaveB Batch
        platforms:
          macos: { minOS: "26.0", targetOS: "26.0" }
        targets:
          mac:
            platform: macos
            sourcePaths:
              - Sources/FeatureA
              - Sources/FeatureB
        """
        try Data(manifest.utf8).write(to: repo.appendingPathComponent("faber.yaml"))

        try FaberDaemonClient.$controlModeOverride.withValue("local") {
            let lockOut = CLIRunner.run(arguments: ["spec", "lock", "--project", repo.path, "--json"])
            #expect(lockOut.exitCode == 0, "lock stdout: \(lockOut.stdout) stderr: \(lockOut.stderr)")

            let out = CheckCommands.run(CheckCommand(
                directory: repo.path,
                platform: nil,
                noAssets: true,
                json: true
            ))
            let receipt = try JSONDecoder().decode(FaberCheckReceipt.self, from: Data(out.stdout.utf8))
            try #require(receipt.staticResults.count == 1)
            let first = try #require(receipt.staticResults.first)
            #expect(first.platform == "macos")
            #expect(first.summary.filesScanned == 2)
        }
    }
}
