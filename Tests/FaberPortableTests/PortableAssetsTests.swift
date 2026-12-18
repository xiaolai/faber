import FaberPortableCore
import FaberSpecRegistry
import Foundation
import Testing

@Suite("Portable Assets, Symlink-Free Checkout & Tamper Rejection (WI-011)")
struct PortableAssetsTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static var allLockedRelativePaths: [String] {
        var paths = ["guidelines/pins.lock.json", "guidelines/registry.json"]
        paths += PlatformID.allCases.map { "stacks/\($0.rawValue)/pins.lock.json" }
        paths += PlatformID.allCases.map { "guidelines/\($0.guidelinesKey)/rules.yaml" }
        return paths
    }

    private func stagePlainResourceCheckout(directoryName: String) throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(directoryName, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for rel in Self.allLockedRelativePaths {
            let src = Self.repoRoot.appendingPathComponent(rel)
            let dst = root.appendingPathComponent(rel)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: dst)
        }
        return root
    }

    // MARK: - Symlink-Free Checkout

    @Test("Bundled and locked resource trees contain zero symlinks and match authoritative SHA-256 digests")
    func symlinkFreeResourceCheckoutAndHashIdentity() throws {
        let fm = FileManager.default
        let bundledDir = Self.repoRoot.appendingPathComponent("Sources/FaberSpecRegistry/Bundled")
        let bundledEntries = try fm.contentsOfDirectory(
            at: bundledDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey]
        )
        #expect(bundledEntries.count == Self.allLockedRelativePaths.count)
        for url in bundledEntries {
            let vals = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            #expect(vals.isSymbolicLink == false, "Bundled asset must not be a symlink: \(url.lastPathComponent)")
            #expect(vals.isRegularFile == true, "Bundled asset must be a regular file: \(url.lastPathComponent)")
        }

        for rel in Self.allLockedRelativePaths {
            let url = Self.repoRoot.appendingPathComponent(rel)
            let vals = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            #expect(vals.isSymbolicLink == false, "Locked source file must not be a symlink: \(rel)")
            #expect(vals.isRegularFile == true, "Locked source file must be a regular file: \(rel)")
        }

        let embedded = try FaberSpecRegistry.resolve()
        let disk = try FaberSpecRegistry.resolve(root: Self.repoRoot, expected: embedded.pin)
        #expect(embedded.pin == disk.pin)
        #expect(embedded.lock == disk.lock)
        #expect(embedded.rulePacks == disk.rulePacks)
    }

    // MARK: - Spaces & Chinese Characters in Path

    @Test("Isolated plain-file checkout under path with spaces and Chinese characters ('测试 路径') loads and matches embedded store")
    func loadsFromPathWithSpacesAndChineseCharacters() throws {
        let fm = FileManager.default
        let stagedRoot = try stagePlainResourceCheckout(directoryName: "faber portable 测试 路径 \(UUID().uuidString)")
        defer { try? fm.removeItem(at: stagedRoot) }

        // Confirm zero symlinks exist anywhere inside the staged checkout.
        if let enumerator = fm.enumerator(
            at: stagedRoot,
            includingPropertiesForKeys: [.isSymbolicLinkKey]
        ) {
            for case let item as URL in enumerator {
                let vals = try item.resourceValues(forKeys: [.isSymbolicLinkKey])
                #expect(vals.isSymbolicLink == false, "Unexpected symlink in staged checkout: \(item.path)")
            }
        }

        let embeddedStore = PortableGuidelinesStore()
        let stagedStore = try PortableGuidelinesStore.load(root: stagedRoot, expected: embeddedStore.registry.pin)

        #expect(stagedStore.registry.pin == embeddedStore.registry.pin)
        let embeddedReceipt = try embeddedStore.listCompact(platform: .macos, limit: 5, offset: 0)
        let stagedReceipt = try stagedStore.listCompact(platform: .macos, limit: 5, offset: 0)
        #expect(stagedReceipt == embeddedReceipt)

        // CLI and MCP backed by the CJK/space staged store must produce identical JSON.
        let cliOut = PortableProbeCLI.run(
            arguments: ["hig", "list", "--platform", "macos", "--limit", "5", "--offset", "5", "--json"],
            store: stagedStore
        )
        #expect(cliOut.exitCode == 0)

        let mcpServer = PortableMCPServer(store: stagedStore)
        let mcpResp = mcpServer.callTool(
            name: "faber_hig",
            arguments: ["op": .string("list"), "platform": .string("macos"), "limit": .int(5), "offset": .int(5)]
        )
        #expect(mcpResp.objectValue?["isError"]?.boolValue == false)
        let mcpText = try #require(mcpResp.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)

        let cliReceipt = try JSONDecoder().decode(PortableCompactHIGListReceipt.self, from: Data(cliOut.stdout.utf8))
        let mcpReceipt = try JSONDecoder().decode(PortableCompactHIGListReceipt.self, from: Data(mcpText.utf8))
        #expect(cliReceipt == mcpReceipt)
    }

    // MARK: - Missing Resources Fail Closed

    @Test("Missing lock, registry, stack pin, or platform rules.yaml fails closed without cwd/home fallback")
    func missingResourcesFailClosed() throws {
        let fm = FileManager.default
        let removableTargets = [
            "guidelines/pins.lock.json",
            "guidelines/registry.json",
            "guidelines/macos/rules.yaml",
            "stacks/macos/pins.lock.json",
        ]

        for targetRel in removableTargets {
            let stagedRoot = try stagePlainResourceCheckout(directoryName: "faber-missing-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: stagedRoot) }

            let fileURL = stagedRoot.appendingPathComponent(targetRel)
            try fm.removeItem(at: fileURL)

            #expect(throws: (any Error).self, "Expected load failure when '\(targetRel)' is missing") {
                _ = try PortableGuidelinesStore.load(root: stagedRoot)
            }
        }
    }

    // MARK: - Tampered Byte Rejection (SHA-256 Mismatch)

    @Test("Tampering any byte in rules.yaml, registry.json, stack pins, or pins.lock.json is rejected by SHA-256 verification")
    func tamperedBytesRejectedBySHA256() throws {
        let fm = FileManager.default
        let expectedPin = FaberSpecRegistry.shared.pin

        // 1. Flip a byte inside guidelines/macos/rules.yaml
        do {
            let root = try stagePlainResourceCheckout(directoryName: "faber-tamper-rules-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: root) }
            let target = root.appendingPathComponent("guidelines/macos/rules.yaml")
            var data = try Data(contentsOf: target)
            #expect(!data.isEmpty)
            data[data.count - 1] ^= 0x01
            try data.write(to: target)

            #expect(throws: GuidelinesLockError.self) {
                _ = try PortableGuidelinesStore.load(root: root)
            }
        }

        // 2. Append whitespace to guidelines/registry.json
        do {
            let root = try stagePlainResourceCheckout(directoryName: "faber-tamper-registry-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: root) }
            let target = root.appendingPathComponent("guidelines/registry.json")
            let data = try Data(contentsOf: target) + Data("\n".utf8)
            try data.write(to: target)

            #expect(throws: GuidelinesLockError.self) {
                _ = try PortableGuidelinesStore.load(root: root)
            }
        }

        // 3. Append byte to stacks/linux/pins.lock.json
        do {
            let root = try stagePlainResourceCheckout(directoryName: "faber-tamper-stack-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: root) }
            let target = root.appendingPathComponent("stacks/linux/pins.lock.json")
            let data = try Data(contentsOf: target) + Data(" ".utf8)
            try data.write(to: target)

            #expect(throws: GuidelinesLockError.self) {
                _ = try PortableGuidelinesStore.load(root: root)
            }
        }

        // 4. Modify pins.lock.json while passing expected pin -> unavailable/mismatch
        do {
            let root = try stagePlainResourceCheckout(directoryName: "faber-tamper-lock-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: root) }
            let target = root.appendingPathComponent("guidelines/pins.lock.json")
            let data = try Data(contentsOf: target) + Data(" ".utf8)
            try data.write(to: target)

            #expect(throws: GuidelinesLockError.self) {
                _ = try PortableGuidelinesStore.load(root: root, expected: expectedPin)
            }
        }
    }

    // MARK: - Unknown Platform Handling & Windows CRLF Line Endings

    @Test("Unknown platform names are rejected cleanly across Store, CLI, and MCP")
    func unknownPlatformRejectedEverywhere() throws {
        let server = PortableMCPServer()
        let unknownPlatforms = ["solaris", "freebsd", "win32", "macos-arm64", "", "   "]

        for bad in unknownPlatforms {
            #expect(throws: PortableGuidelinesError.invalidPlatform(bad)) {
                _ = try PortableGuidelinesStore.parsePlatform(bad)
            }

            let cliOut = PortableProbeCLI.run(arguments: ["hig", "list", "--platform", bad, "--json"])
            #expect(cliOut.exitCode == 2)
            let cliErr = try JSONDecoder().decode(PortableCLIErrorReceipt.self, from: Data(cliOut.stdout.utf8))
            #expect(!cliErr.ok)
            #expect(cliErr.error.code == "USAGE_ERROR")

            let mcpResp = server.callTool(
                name: "faber_hig",
                arguments: ["op": .string("list"), "platform": .string(bad)]
            )
            #expect(mcpResp.objectValue?["isError"]?.boolValue == true)
            let mcpText = try #require(mcpResp.objectValue?["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
            let mcpErr = try JSONDecoder().decode(PortableCLIErrorReceipt.self, from: Data(mcpText.utf8))
            #expect(!mcpErr.ok)
            #expect(mcpErr.error.code == "USAGE_ERROR")
        }
    }

    @Test("Portable YAML parser handles Windows CRLF line endings identically to LF")
    func crlfLineEndingsParseIdenticallyToLF() throws {
        let macBytes = try #require(FaberSpecRegistry.shared.rulePacks[.macos])
        let lfText = try #require(String(data: macBytes, encoding: .utf8))
        let crlfText = lfText.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")

        let lfRules = try PortableGuidelinesStore.parseRules(from: Data(lfText.utf8), platformKey: "macos")
        let crlfRules = try PortableGuidelinesStore.parseRules(from: Data(crlfText.utf8), platformKey: "macos")
        #expect(crlfRules == lfRules)
        #expect(!crlfRules.isEmpty)
    }
}
