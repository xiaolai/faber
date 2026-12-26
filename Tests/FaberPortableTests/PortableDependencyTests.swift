import FaberPortableCore
import FaberSpecEngine
import Foundation
import Testing

@Suite("Portable Dependency & Zero-Symlink Gate")
struct PortableDependencyTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static let forbiddenTargetsAndModules: Set<String> = [
        "SwiftUI",
        "AppKit",
        "CoreGraphics",
        "Virtualization",
        "CryptoKit",
        "Darwin",
        "Cocoa",
        "UIKit",
        "WebKit",
        "FaberRuntime",
        "FaberDaemonCore",
        "FaberConformance",
        "FaberCore",
        "FaberCLI",
        "FaberApp",
    ]

    /// Parses target dependency edges from `Package.swift` and computes the transitive closure
    /// reachable from `rootTarget`.
    private static func parsePackageTargetDependencies() throws -> [String: [String]] {
        let packageURL = repoRoot.appendingPathComponent("Package.swift")
        let source = try String(contentsOf: packageURL, encoding: .utf8)

        let targetPattern = #"\.(?:executableTarget|target)\(\s*name:\s*"([^"]+)"([\s\S]*?)\n\s*\),"#
        let targetRegex = try NSRegularExpression(pattern: targetPattern)
        let depBlockRegex = try NSRegularExpression(pattern: #"dependencies:\s*\[([\s\S]*?)\]"#)
        let quotedRegex = try NSRegularExpression(pattern: #""([^"]+)""#)
        let targetDepRegex = try NSRegularExpression(pattern: #"\.target\(\s*name:\s*"([^"]+)""#)

        var graph: [String: [String]] = [:]
        let nsRange = NSRange(source.startIndex..., in: source)
        for match in targetRegex.matches(in: source, range: nsRange) {
            guard let nameRange = Range(match.range(at: 1), in: source),
                  let bodyRange = Range(match.range(at: 2), in: source)
            else { continue }
            let name = String(source[nameRange])
            let body = String(source[bodyRange])
            var deps: [String] = []
            let bodyNSRange = NSRange(body.startIndex..., in: body)
            if let depMatch = depBlockRegex.firstMatch(in: body, range: bodyNSRange),
               let innerRange = Range(depMatch.range(at: 1), in: body)
            {
                let inner = String(body[innerRange])
                let innerNSRange = NSRange(inner.startIndex..., in: inner)
                var seen: Set<String> = []
                for m in targetDepRegex.matches(in: inner, range: innerNSRange) {
                    if let r = Range(m.range(at: 1), in: inner) {
                        let d = String(inner[r])
                        if seen.insert(d).inserted { deps.append(d) }
                    }
                }
                for m in quotedRegex.matches(in: inner, range: innerNSRange) {
                    if let r = Range(m.range(at: 1), in: inner) {
                        let d = String(inner[r])
                        if !d.isEmpty && seen.insert(d).inserted {
                            deps.append(d)
                        }
                    }
                }
            }
            graph[name] = deps
        }
        return graph
    }

    private static func reachableTargets(from root: String, in graph: [String: [String]]) -> Set<String> {
        var visited: Set<String> = []
        var stack = [root]
        while let current = stack.popLast() {
            if !visited.insert(current).inserted { continue }
            for dep in graph[current] ?? [] {
                stack.append(dep)
            }
        }
        return visited
    }

    @Test("Transitive Package.swift DAG for FaberPortableProbe and FaberPortableCore rejects all forbidden targets")
    func portableTargetDAGRejectsForbiddenTargets() throws {
        let graph = try Self.parsePackageTargetDependencies()
        #expect(graph["FaberPortableProbe"] != nil, "Package.swift must declare FaberPortableProbe")
        #expect(graph["FaberPortableCore"] != nil, "Package.swift must declare FaberPortableCore")
        #expect(graph["FaberSpecRegistry"] != nil, "Package.swift must declare FaberSpecRegistry")

        let probeClosure = Self.reachableTargets(from: "FaberPortableProbe", in: graph)
        let coreClosure = Self.reachableTargets(from: "FaberPortableCore", in: graph)
        let specRegistryClosure = Self.reachableTargets(from: "FaberSpecRegistry", in: graph)
        let cliClosure = Self.reachableTargets(from: "FaberCLI", in: graph)

        #expect(specRegistryClosure == Set(["FaberSpecRegistry"]))
        #expect(!cliClosure.contains("FaberPluginIconStudio"))
        #expect(!cliClosure.contains("FaberStageUI"))

        #expect(probeClosure == Set(["FaberPortableProbe", "FaberPortableCore", "FaberSpecEngine", "FaberSpecRegistry", "FaberNativeBridge", "FaberRust"]))
        #expect(coreClosure == Set(["FaberPortableCore", "FaberSpecEngine", "FaberSpecRegistry", "FaberNativeBridge", "FaberRust"]))

        let probeViolations = probeClosure.intersection(Self.forbiddenTargetsAndModules)
        let coreViolations = coreClosure.intersection(Self.forbiddenTargetsAndModules)
        #expect(probeViolations.isEmpty, "FaberPortableProbe transitively depends on forbidden targets: \(probeViolations.sorted())")
        #expect(coreViolations.isEmpty, "FaberPortableCore transitively depends on forbidden targets: \(coreViolations.sorted())")
    }

    @Test("Portable Rust ABI depends only on fixed-width C types and sibling headers")
    func portableRustHeaders() throws {
        let include = Self.repoRoot.appendingPathComponent("Sources/FaberRust/include")
        let files = try FileManager.default.contentsOfDirectory(at: include, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "h" }
        let allowed = Set(files.map { "\"" + $0.lastPathComponent + "\"" })
            .union(["<stdint.h>", "<stdbool.h>", "<stddef.h>"])
        #expect(!files.isEmpty)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n") where line.hasPrefix("#include") {
                let imported = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                #expect(allowed.contains(imported), "Nonportable header in \(file.lastPathComponent)")
            }
        }
    }

    @Test("Every Swift source file reachable from FaberPortableProbe has zero Apple/Darwin/CryptoKit/Daemon imports")
    func portableSourcesHaveZeroForbiddenImports() throws {
        let graph = try Self.parsePackageTargetDependencies()
        let reachable = Self.reachableTargets(from: "FaberPortableProbe", in: graph)
        let fm = FileManager.default
        let importRegex = try NSRegularExpression(pattern: #"(?m)^\s*(?:@_exported\s+)?import\s+([A-Za-z0-9_]+)"#)

        var scannedFiles = 0
        for target in reachable.sorted() {
            let dir = Self.repoRoot.appendingPathComponent("Sources/\(target)")
            guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                scannedFiles += 1
                let contents = try String(contentsOf: fileURL, encoding: .utf8)
                let nsRange = NSRange(contents.startIndex..., in: contents)
                for match in importRegex.matches(in: contents, range: nsRange) {
                    if let modRange = Range(match.range(at: 1), in: contents) {
                        let module = String(contents[modRange])
                        #expect(
                            !Self.forbiddenTargetsAndModules.contains(module),
                            "Forbidden import '\(module)' in portable source '\(fileURL.lastPathComponent)'"
                        )
                    }
                }
            }
        }
        #expect(scannedFiles >= 8, "Expected to scan all portable Swift source files, scanned \(scannedFiles)")
    }

    @Test("Sources/FaberSpecRegistry/Bundled contains zero symlinks and matches authoritative sources byte-for-byte")
    func bundledAssetsArePlainFilesWithZeroSymlinks() throws {
        let bundledDir = Self.repoRoot.appendingPathComponent("Sources/FaberSpecRegistry/Bundled")
        let fm = FileManager.default
        let entries = try fm.contentsOfDirectory(
            at: bundledDir,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey]
        )
        #expect(entries.count == 16, "Expected 16 bundled spec/guideline files, found \(entries.count)")

        for entry in entries {
            let values = try entry.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            #expect(values.isSymbolicLink == false, "Bundled asset '\(entry.lastPathComponent)' must be a plain file, not a symlink")
            #expect(values.isRegularFile == true, "Bundled asset '\(entry.lastPathComponent)' must be a regular file")
        }

        // Verify byte-for-byte identity against authoritative disk root via pure-Swift SHA-256 lock verification.
        let bundled = try FaberSpecRegistry.resolve()
        let disk = try FaberSpecRegistry.resolve(root: Self.repoRoot, expected: bundled.pin)
        #expect(bundled.pin == disk.pin)
        #expect(bundled.rulePacks == disk.rulePacks)
    }

    @Test("PureSwiftSHA256 matches FIPS 180-4 test vectors")
    func pureSwiftSHA256Vectors() {
        #expect(
            PureSwiftSHA256.hexDigest(of: Data()) ==
                "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        #expect(
            PureSwiftSHA256.hexDigest(of: Data("abc".utf8)) ==
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        #expect(
            PureSwiftSHA256.hexDigest(of: Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)) ==
                "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
    }
}
