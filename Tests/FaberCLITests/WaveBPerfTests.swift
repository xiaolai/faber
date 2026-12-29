@testable import FaberCLI
import FaberConformance
import FaberDaemonCore
import Foundation
import Testing

@Suite("Wave B: faber check batching & FABER_CONFORMANCE_BIN propagation")
struct WaveBCheckPerfTests {
    @Test("resolveConformanceBin honors FABER_CONFORMANCE_BIN and falls back to prebuilt core/target binaries")
    func resolveConformanceBinPrecedence() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-bin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let fakeEnvBin = root.appendingPathComponent("custom-conformance")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeEnvBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeEnvBin.path)

        let resolvedEnv = CheckCommands.resolveConformanceBin(
            baseDir: root,
            environment: ["FABER_CONFORMANCE_BIN": fakeEnvBin.path]
        )
        #expect(resolvedEnv == fakeEnvBin.standardizedFileURL.path)

        let releaseBin = root.appendingPathComponent("core/target/release/faber-conformance")
        try FileManager.default.createDirectory(at: releaseBin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: releaseBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: releaseBin.path)

        let resolvedRelease = CheckCommands.resolveConformanceBin(baseDir: root, environment: [:])
        #expect(resolvedRelease != nil)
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
            #expect(receipt.staticResults.count == 1)
            #expect(receipt.staticResults[0].platform == "macos")
            #expect(receipt.staticResults[0].summary.filesScanned == 2)
        }
    }
}
