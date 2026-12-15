import FaberSpecRegistry
import FaberTokens
import Foundation

/// A single deterministically emitted file inside a standalone Faber spike.
public struct SpikeFile: Codable, Hashable, Sendable {
    public let relativePath: String
    public let content: String
    public let executable: Bool

    public init(relativePath: String, content: String, executable: Bool = false) {
        self.relativePath = relativePath
        self.content = content
        self.executable = executable
    }

    /// SHA-256 hex digest of this file's UTF-8 content.
    public var sha256: String {
        TokenLockHash.sha256Hex(of: content)
    }
}

/// Entry inside `faber.lock.json` pinning a single generated `Generated/DS.*` artifact.
public struct LockedGeneratedFile: Codable, Hashable, Sendable {
    public let sha256: String
    public let ecosystem: String

    public init(sha256: String, ecosystem: String) {
        self.sha256 = sha256
        self.ecosystem = ecosystem
    }
}

/// Provenance lockfile (`faber.lock.json`) verified by `conformance/gate.py --strict` Tier 0.
public struct FaberLockfile: Codable, Hashable, Sendable {
    public let schemaVersion: String
    public let platform: PlatformID
    public let archetype: UIArchetype
    public let tokensSHA256: String
    public let uiIRSHA256: String
    public let generated: [String: LockedGeneratedFile]

    public init(
        schemaVersion: String = "1.0",
        platform: PlatformID,
        archetype: UIArchetype,
        tokensSHA256: String,
        uiIRSHA256: String,
        generated: [String: LockedGeneratedFile]
    ) {
        self.schemaVersion = schemaVersion
        self.platform = platform
        self.archetype = archetype
        self.tokensSHA256 = tokensSHA256
        self.uiIRSHA256 = uiIRSHA256
        self.generated = generated
    }

    /// Deterministically serializes `faber.lock.json` with sorted keys.
    public func canonicalJSONString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard let str = String(data: data, encoding: .utf8) else {
            throw FaberUIError.invalidJSON("Failed to encode FaberLockfile as UTF-8.")
        }
        return str + "\n"
    }
}

/// Complete standalone zero-Faber-runtime native spike emitted for one target platform.
public struct EmittedSpike: Hashable, Sendable {
    public let platform: PlatformID
    public let archetype: UIArchetype
    /// Files sorted deterministically by `relativePath`.
    public let files: [SpikeFile]
    public let generatedDSArtifact: EmittedTokenArtifact
    public let lockfile: FaberLockfile

    public init(
        platform: PlatformID,
        archetype: UIArchetype,
        files: [SpikeFile],
        generatedDSArtifact: EmittedTokenArtifact,
        lockfile: FaberLockfile
    ) {
        self.platform = platform
        self.archetype = archetype
        self.files = files.sorted { $0.relativePath < $1.relativePath }
        self.generatedDSArtifact = generatedDSArtifact
        self.lockfile = lockfile
    }

    public func file(at relativePath: String) -> SpikeFile? {
        files.first { $0.relativePath == relativePath }
    }

    /// Writes all spike files atomically into `directory`, creating parent directories and setting executable permissions.
    public func write(to directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        for file in files {
            let dest = directory.appendingPathComponent(file.relativePath)
            let parent = dest.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            try Data(file.content.utf8).write(to: dest, options: .atomic)
            if file.executable {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
            }
        }
    }
}

/// Result of compiling a `FaberUIDocument` for a single target platform.
public enum SpikeCompilationResult: Hashable, Sendable {
    case emitted(EmittedSpike)
    case unsupported(platform: PlatformID, archetype: UIArchetype, reason: String)

    public var isUnsupported: Bool {
        if case .unsupported = self { return true }
        return false
    }

    public var emittedSpike: EmittedSpike? {
        if case .emitted(let spike) = self { return spike }
        return nil
    }
}

/// Platform backend contract emitting standalone zero-Faber-runtime native UI spikes.
public protocol SpikeEmitter: Sendable {
    var platform: PlatformID { get }

    func emit(
        document: FaberUIDocument,
        tokens: ResolvedTokenSet,
        rawTokensJSON: String
    ) throws -> SpikeCompilationResult
}

/// Shared deterministic assembler for the canonical spike root layout:
/// `<spike-root>/{tokens.json, faber.ui.json, faber.lock.json, Generated/DS.*, App/, Harness/, verify.sh}`.
public enum CanonicalSpikeBuilder {
    public static func assemble(
        platform: PlatformID,
        document: FaberUIDocument,
        tokens: ResolvedTokenSet,
        rawTokensJSON: String,
        extraFiles: [SpikeFile],
        secondaryTokenEcosystems: [TokenEcosystem] = []
    ) throws -> EmittedSpike {
        let scopedDoc = try document.scoped(to: platform)
        let uiIRJSON = try scopedDoc.canonicalJSONString()
        let normalizedTokensJSON = rawTokensJSON.hasSuffix("\n") ? rawTokensJSON : rawTokensJSON + "\n"

        let emitter = TokenEmitter()
        let ecosystem = platform.primaryTokenEcosystem
        let dsArtifact = emitter.emit(tokens: tokens, ecosystem: ecosystem)
        let generatedRelPath = "Generated/\(dsArtifact.fileName)"

        var lockedGenerated: [String: LockedGeneratedFile] = [
            generatedRelPath: LockedGeneratedFile(
                sha256: dsArtifact.sha256,
                ecosystem: ecosystem.rawValue
            ),
        ]
        var generatedSpikeFiles: [SpikeFile] = [
            SpikeFile(relativePath: generatedRelPath, content: dsArtifact.content),
        ]

        for extraEco in secondaryTokenEcosystems where extraEco != ecosystem {
            let extraArtifact = emitter.emit(tokens: tokens, ecosystem: extraEco)
            let relPath = "Generated/\(extraArtifact.fileName)"
            lockedGenerated[relPath] = LockedGeneratedFile(
                sha256: extraArtifact.sha256,
                ecosystem: extraEco.rawValue
            )
            generatedSpikeFiles.append(SpikeFile(relativePath: relPath, content: extraArtifact.content))
        }

        let lockfile = FaberLockfile(
            platform: platform,
            archetype: document.archetype,
            tokensSHA256: TokenLockHash.sha256Hex(of: normalizedTokensJSON),
            uiIRSHA256: TokenLockHash.sha256Hex(of: uiIRJSON),
            generated: lockedGenerated
        )
        let lockfileJSON = try lockfile.canonicalJSONString()

        var allFiles: [SpikeFile] = [
            SpikeFile(relativePath: "tokens.json", content: normalizedTokensJSON),
            SpikeFile(relativePath: "faber.ui.json", content: uiIRJSON),
            SpikeFile(relativePath: "faber.lock.json", content: lockfileJSON),
        ]
        allFiles.append(contentsOf: generatedSpikeFiles)
        allFiles.append(contentsOf: extraFiles)

        return EmittedSpike(
            platform: platform,
            archetype: document.archetype,
            files: allFiles,
            generatedDSArtifact: dsArtifact,
            lockfile: lockfile
        )
    }

    /// Sanitizes an app name into a valid PascalCase Swift/TypeScript type identifier.
    public static func typeIdentifier(from rawName: String) -> String {
        let parts = rawName.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
        let joined = parts.map { seg -> String in
            guard let first = seg.first else { return "" }
            return first.uppercased() + seg.dropFirst()
        }.joined()
        if joined.isEmpty { return "FaberApp" }
        if joined.first?.isNumber == true { return "App\(joined)" }
        return joined
    }
}
