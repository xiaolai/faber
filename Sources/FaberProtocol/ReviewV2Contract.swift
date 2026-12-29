import CryptoKit
import Darwin
import FaberRust
import Foundation

// MARK: - Canonical Directory Bundle Manifest Digest (`faber-bundle-manifest.v1`)

public struct ReviewBundleManifestFileV1: Codable, Equatable, Sendable {
    public var path: String
    public var bytes: Int
    public var sha256: String

    public init(path: String, bytes: Int, sha256: String) {
        self.path = path
        self.bytes = bytes
        self.sha256 = sha256
    }
}

public struct ReviewBundleManifestV1: Codable, Equatable, Sendable {
    public var schema: String = "faber-bundle-manifest.v1"
    public var files: [ReviewBundleManifestFileV1]
    public var totalBytes: Int

    public init(files: [ReviewBundleManifestFileV1], totalBytes: Int) {
        self.schema = "faber-bundle-manifest.v1"
        self.files = files
        self.totalBytes = totalBytes
    }
}

public enum ReviewBundleManifestDigest {
    public static let defaultMaxFiles = 1024

    public static func compute(
        directoryURL: URL,
        maxFiles: Int = defaultMaxFiles,
        maxTotalBytes: UInt64? = nil
    ) -> (digest: String, totalBytes: Int, manifest: ReviewBundleManifestV1)? {
        let rootReal = directoryURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = rootReal.path.hasSuffix("/") ? rootReal.path : rootReal.path + "/"
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: rootReal,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [],
            errorHandler: { _, err in
                enumerationError = err
                return false
            }
        ) else {
            return nil
        }
        var collected: [(relPath: String, entryURL: URL)] = []
        while let next = enumerator.nextObject() as? URL {
            if enumerationError != nil { return nil }
            if next.lastPathComponent == ".DS_Store" { continue }
            let standardized = next.standardizedFileURL
            let relPath: String
            if standardized.path.hasPrefix(rootPrefix) {
                relPath = String(standardized.path.dropFirst(rootPrefix.count))
            } else {
                let realEntry = standardized.resolvingSymlinksInPath()
                guard realEntry.path.hasPrefix(rootPrefix) else { return nil }
                relPath = String(realEntry.path.dropFirst(rootPrefix.count))
            }
            var st = stat()
            guard lstat(next.path, &st) == 0 else { return nil }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                let resolved = next.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path == rootReal.path || resolved.path.hasPrefix(rootPrefix) else { return nil }
                var targetStat = stat()
                guard lstat(resolved.path, &targetStat) == 0,
                      (targetStat.st_mode & S_IFMT) == S_IFREG else { return nil }
                collected.append((relPath: relPath, entryURL: resolved))
            } else if mode == S_IFDIR {
                continue
            } else if mode == S_IFREG {
                collected.append((relPath: relPath, entryURL: next))
            } else {
                return nil
            }
            if collected.count > maxFiles { return nil }
        }
        if enumerationError != nil { return nil }
        collected.sort { $0.relPath.utf8.lexicographicallyPrecedes($1.relPath.utf8) }

        var totalBytes: UInt64 = 0
        var manifestFiles: [ReviewBundleManifestFileV1] = []
        var buffer = [UInt8](repeating: 0, count: 65_536)
        for entry in collected {
            let fd = open(entry.entryURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var leafStat = stat()
            guard fstat(fd, &leafStat) == 0,
                  (leafStat.st_mode & S_IFMT) == S_IFREG,
                  leafStat.st_size >= 0 else { return nil }
            let declaredSize = UInt64(leafStat.st_size)
            if let maxTotalBytes {
                let (nextTotal, overflow) = totalBytes.addingReportingOverflow(declaredSize)
                if overflow || nextTotal > maxTotalBytes { return nil }
            }
            var data = Data()
            while true {
                let toRead: Int
                if let maxTotalBytes {
                    let remaining = maxTotalBytes - totalBytes
                    if UInt64(data.count) > remaining { return nil }
                    let allowed = remaining - UInt64(data.count)
                    toRead = allowed >= UInt64(buffer.count) ? buffer.count : Int(allowed) + 1
                } else {
                    toRead = buffer.count
                }
                let n = Darwin.read(fd, &buffer, toRead)
                if n < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if n == 0 { break }
                let (nextFileSize, fileOverflow) = UInt64(data.count).addingReportingOverflow(UInt64(n))
                if fileOverflow { return nil }
                if let maxTotalBytes {
                    let (nextTotal, totalOverflow) = totalBytes.addingReportingOverflow(nextFileSize)
                    if totalOverflow || nextTotal > maxTotalBytes { return nil }
                }
                data.append(contentsOf: buffer[0..<n])
            }
            let actualSize = UInt64(data.count)
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(actualSize)
            if overflow { return nil }
            if let maxTotalBytes, nextTotal > maxTotalBytes { return nil }
            totalBytes = nextTotal
            let leafDigest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            manifestFiles.append(ReviewBundleManifestFileV1(path: entry.relPath, bytes: data.count, sha256: leafDigest))
        }

        let manifest = ReviewBundleManifestV1(files: manifestFiles, totalBytes: Int(clamping: totalBytes))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let manifestData = try? encoder.encode(manifest) else { return nil }
        let digest = SHA256.hash(data: manifestData).map { String(format: "%02x", $0) }.joined()
        return (digest: digest, totalBytes: Int(clamping: totalBytes), manifest: manifest)
    }
}

// MARK: - Universal Artifact Reviewer v2 Contracts (`review.v2` + `review-view.v1` + `blade.v1`)

public enum ReviewAnchorScheme: String, Codable, CaseIterable, Sendable {
    case ui
    case docV1 = "doc.v1"
    case code
    case asset
    case score
    case video
    case media
    case ext

    public static func fromTag(_ tag: UInt32) -> ReviewAnchorScheme? {
        switch tag {
        case 1: .ui
        case 2: .docV1
        case 3: .code
        case 4: .asset
        case 5: .score
        case 6: .video
        case 7: .media
        case 8: .ext
        default: nil
        }
    }
}

public enum ReviewAnchorValidator {
    /// Delegates 8-scheme URI syntax, traversal denial, and rational-time validation to Rust `core/anchor`.
    public static func validate(_ uri: String) -> ReviewAnchorScheme? {
        let bytes = Array(uri.utf8)
        guard !bytes.isEmpty else { return nil }
        let tag = bytes.withUnsafeBufferPointer { buf in
            faber_anchor_validate_v2(buf.baseAddress, buf.count)
        }
        return ReviewAnchorScheme.fromTag(tag)
    }

    public static func isValidApproval(
        sameSHA: Bool,
        sameAnchor: Bool,
        reanchorState: UInt64,
        humanActor: Bool
    ) -> Bool {
        faber_anchor_approval_valid_v2(
            sameSHA ? 1 : 0, 1,
            sameAnchor ? 1 : 0, 1,
            reanchorState,
            humanActor ? 1 : 0
        ) == 1
    }
}

public enum ReviewV2Op: String, Codable, CaseIterable, Sendable {
    case blades
    case packet
    case patchPreview
    case approve
    case requestChanges
    case prefer
    case patch
    case promoteScar
    case open
    case mark
    case list
    case context
    case attention
    case trace

    public var tag: UInt8 {
        switch self {
        case .list: 2
        case .context: 6
        case .open: 8
        case .mark: 13
        case .blades: 20
        case .packet: 21
        case .patchPreview: 22
        case .approve: 23
        case .requestChanges: 24
        case .prefer: 25
        case .patch: 26
        case .promoteScar: 27
        case .attention: 28
        case .trace: 29
        }
    }

    /// `0=local-only`, `1=faber_review_read`, `2=faber_review_run`.
    public var accessClass: UInt8 { faber_review_v2_op_access(tag) }
    public var isReadOnly: Bool { accessClass == 1 }
    public var isLocalOnly: Bool { accessClass == 0 }
}

public enum ReviewCheckStatus: String, Codable, Sendable {
    case pass = "PASS"
    case fail = "FAIL"
    case skipped = "SKIPPED"
}

public struct ReviewArtifactRef: Codable, Equatable, Sendable {
    public var kind: String = "sha256"
    public var digest: String
    public var mediaType: String
    public var bytes: Int

    public init(digest: String, mediaType: String, bytes: Int) {
        self.kind = "sha256"
        self.digest = digest
        self.mediaType = mediaType
        self.bytes = bytes
    }
}

public struct ReviewDerivedArtifact: Codable, Equatable, Sendable {
    public var role: String
    public var digest: String
    public var mediaType: String
    public var bytes: Int?
    public var stream: String?

    public init(role: String, digest: String, mediaType: String, bytes: Int? = nil, stream: String? = nil) {
        self.role = role
        self.digest = digest
        self.mediaType = mediaType
        self.bytes = bytes
        self.stream = stream
    }
}

public struct ReviewFindingV2: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var severity: String
    public var ruleId: String?
    public var message: String
    public var anchor: String?
    public var excerpt: String?
    public var line: Int?
    public var file: String?
    public var remediation: String?
    public var metric: JSONValue?

    public init(
        id: String,
        severity: String,
        ruleId: String? = nil,
        message: String,
        anchor: String? = nil,
        excerpt: String? = nil,
        line: Int? = nil,
        file: String? = nil,
        remediation: String? = nil,
        metric: JSONValue? = nil
    ) {
        self.id = id
        self.severity = severity
        self.ruleId = ruleId
        self.message = message
        self.anchor = anchor
        self.excerpt = excerpt
        self.line = line
        self.file = file
        self.remediation = remediation
        self.metric = metric
    }

    private enum CodingKeys: String, CodingKey {
        case id, severity, ruleId, message, detail, anchor, excerpt, line, file, remediation, metric
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedRuleId = try c.decodeIfPresent(String.self, forKey: .ruleId)
        let decodedId = try c.decodeIfPresent(String.self, forKey: .id)
        let decodedAnchor = try c.decodeIfPresent(String.self, forKey: .anchor)
        let baseId = decodedId ?? decodedRuleId ?? ""
        if let decodedId, !decodedId.isEmpty {
            id = decodedId
        } else if let decodedAnchor, !decodedAnchor.isEmpty, !baseId.isEmpty {
            id = "\(baseId)@\(decodedAnchor)"
        } else {
            id = baseId
        }
        severity = try c.decodeIfPresent(String.self, forKey: .severity) ?? "advisory"
        ruleId = decodedRuleId ?? decodedId
        if let msg = try c.decodeIfPresent(String.self, forKey: .message) {
            message = msg
        } else {
            message = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        }
        anchor = decodedAnchor
        excerpt = try c.decodeIfPresent(String.self, forKey: .excerpt)
        line = try c.decodeIfPresent(Int.self, forKey: .line)
        file = try c.decodeIfPresent(String.self, forKey: .file)
        remediation = try c.decodeIfPresent(String.self, forKey: .remediation)
        metric = try c.decodeIfPresent(JSONValue.self, forKey: .metric)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(severity, forKey: .severity)
        try c.encodeIfPresent(ruleId, forKey: .ruleId)
        try c.encode(message, forKey: .message)
        try c.encodeIfPresent(anchor, forKey: .anchor)
        try c.encodeIfPresent(excerpt, forKey: .excerpt)
        try c.encodeIfPresent(line, forKey: .line)
        try c.encodeIfPresent(file, forKey: .file)
        try c.encodeIfPresent(remediation, forKey: .remediation)
        try c.encodeIfPresent(metric, forKey: .metric)
    }
    public static func disambiguated(_ findings: [ReviewFindingV2]) -> [ReviewFindingV2] {
        var seenIds: Set<String> = []
        var out: [ReviewFindingV2] = []
        out.reserveCapacity(findings.count)
        for (idx, var finding) in findings.enumerated() {
            let baseId: String
            if !finding.id.isEmpty {
                baseId = finding.id
            } else if let ruleId = finding.ruleId, !ruleId.isEmpty {
                baseId = ruleId
            } else {
                baseId = "finding-\(idx + 1)"
            }
            if seenIds.insert(baseId).inserted {
                finding.id = baseId
            } else {
                let anchored = (finding.anchor?.isEmpty == false)
                    ? "\(baseId)@\(finding.anchor!)"
                    : "\(baseId)#\(idx + 1)"
                if seenIds.insert(anchored).inserted {
                    finding.id = anchored
                } else {
                    let unique = "\(anchored)#\(idx + 1)"
                    seenIds.insert(unique)
                    finding.id = unique
                }
            }
            out.append(finding)
        }
        return out
    }
}

public struct ReviewCheckReceiptV2: Codable, Equatable, Sendable {
    public var source: String
    public var status: ReviewCheckStatus
    public var blocking: Int
    public var advisory: Int
    public var digest: String
    public var summary: String?
    public var findings: [ReviewFindingV2]
    public var truncated: Bool?

    public init(
        source: String,
        status: ReviewCheckStatus,
        blocking: Int,
        advisory: Int,
        digest: String,
        summary: String? = nil,
        findings: [ReviewFindingV2] = [],
        truncated: Bool? = nil
    ) {
        self.source = source
        self.status = status
        self.blocking = max(0, blocking)
        self.advisory = max(0, advisory)
        self.digest = digest
        self.summary = summary
        self.findings = findings
        self.truncated = truncated
    }

    private enum CodingKeys: String, CodingKey {
        case source, status, blocking, advisory, digest, summary, findings, truncated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decode(String.self, forKey: .source)
        status = try c.decode(ReviewCheckStatus.self, forKey: .status)
        blocking = max(0, try c.decode(Int.self, forKey: .blocking))
        advisory = max(0, try c.decode(Int.self, forKey: .advisory))
        digest = try c.decode(String.self, forKey: .digest)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        let decodedFindings = try c.decodeIfPresent([ReviewFindingV2].self, forKey: .findings) ?? []
        findings = ReviewFindingV2.disambiguated(decodedFindings)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated)
    }
}

public struct ReviewConstraintV2: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public var origin: String
    public var status: String

    public init(id: String, text: String, origin: String = "human", status: String = "active") {
        self.id = id
        self.text = text
        self.origin = origin
        self.status = status
    }
}

public struct ReviewPacketV2: Codable, Equatable, Sendable {
    public var schema: String = "review-packet.v2"
    public var packetId: String
    public var outputId: String
    public var revisionId: String
    public var sequence: Int
    public var parentRevisionIds: [String]
    public var bladeId: String
    public var slot: String
    public var round: Int
    public var sourceRef: ReviewArtifactRef
    public var sourceTitle: String?
    public var derivedArtifacts: [ReviewDerivedArtifact]
    public var checkReceipts: [ReviewCheckReceiptV2]
    public var constraints: [ReviewConstraintV2]

    public init(
        packetId: String,
        outputId: String,
        revisionId: String,
        sequence: Int,
        parentRevisionIds: [String] = [],
        bladeId: String,
        slot: String = "main",
        round: Int = 1,
        sourceRef: ReviewArtifactRef,
        sourceTitle: String? = nil,
        derivedArtifacts: [ReviewDerivedArtifact] = [],
        checkReceipts: [ReviewCheckReceiptV2] = [],
        constraints: [ReviewConstraintV2] = []
    ) {
        self.schema = "review-packet.v2"
        self.packetId = packetId
        self.outputId = outputId
        self.revisionId = revisionId
        self.sequence = sequence
        self.parentRevisionIds = parentRevisionIds
        self.bladeId = bladeId
        self.slot = slot
        self.round = round
        self.sourceRef = sourceRef
        self.sourceTitle = sourceTitle
        self.derivedArtifacts = derivedArtifacts
        self.checkReceipts = checkReceipts
        self.constraints = constraints
    }
}

public struct ReviewAnchorRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { anchorId }
    public var anchorId: String
    public var outputId: String
    public var packetId: String
    public var revisionId: String
    public var scheme: String
    public var uri: String
    public var note: String
    public var kind: String // "taste" | "ruleViolation"
    public var status: String // "open" | "resolved" | "scar"
    public var createdAtMs: Int64

    public init(
        anchorId: String,
        outputId: String,
        packetId: String,
        revisionId: String,
        scheme: String,
        uri: String,
        note: String,
        kind: String = "taste",
        status: String = "open",
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.anchorId = anchorId
        self.outputId = outputId
        self.packetId = packetId
        self.revisionId = revisionId
        self.scheme = scheme
        self.uri = uri
        self.note = note
        self.kind = kind
        self.status = status
        self.createdAtMs = createdAtMs
    }
}

public struct ReviewPatchRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { patchId }
    public var patchId: String
    public var outputId: String
    public var baseRevisionId: String
    public var baseDigest: String
    public var candidateDigest: String?
    public var anchorUri: String
    public var opName: String
    public var dryRun: Bool
    public var committed: Bool
    public var mutatedSource: Bool
    public var previewSummary: String
    public var beforeSnippet: String?
    public var afterSnippet: String?

    public init(
        patchId: String,
        outputId: String,
        baseRevisionId: String,
        baseDigest: String,
        candidateDigest: String? = nil,
        anchorUri: String,
        opName: String,
        dryRun: Bool = true,
        committed: Bool = false,
        mutatedSource: Bool = false,
        previewSummary: String,
        beforeSnippet: String? = nil,
        afterSnippet: String? = nil
    ) {
        self.patchId = patchId
        self.outputId = outputId
        self.baseRevisionId = baseRevisionId
        self.baseDigest = baseDigest
        self.candidateDigest = candidateDigest
        self.anchorUri = anchorUri
        self.opName = opName
        self.dryRun = dryRun
        self.committed = committed
        self.mutatedSource = mutatedSource
        self.previewSummary = previewSummary
        self.beforeSnippet = beforeSnippet
        self.afterSnippet = afterSnippet
    }
}

public struct ReviewScarRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { scarId }
    public var scarId: String
    public var outputId: String
    public var bladeId: String
    public var issueId: String
    public var ruleTier: String // "project_rule" | "spec_rule"
    public var ruleId: String
    public var status: String // "CANDIDATE" | "PROMOTABLE" | "PROMOTED" | "REJECTED" | "ADVISORY" | "STALE_CITATION"
    public var detail: String
    public var appliedTo: String?

    public init(
        scarId: String,
        outputId: String,
        bladeId: String,
        issueId: String,
        ruleTier: String,
        ruleId: String,
        status: String,
        detail: String,
        appliedTo: String? = nil
    ) {
        self.scarId = scarId
        self.outputId = outputId
        self.bladeId = bladeId
        self.issueId = issueId
        self.ruleTier = ruleTier
        self.ruleId = ruleId
        self.status = status
        self.detail = detail
        self.appliedTo = appliedTo
    }
}

public struct ReviewDecisionRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String { decisionId }
    public var decisionId: String
    public var outputId: String
    public var packetId: String
    public var revisionId: String
    public var action: String // "approve" | "requestChanges" | "prefer"
    public var actor: String
    public var note: String
    public var round: Int
    public var createdAtMs: Int64

    public init(
        decisionId: String,
        outputId: String,
        packetId: String,
        revisionId: String,
        action: String,
        actor: String = "human",
        note: String = "",
        round: Int = 1,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.decisionId = decisionId
        self.outputId = outputId
        self.packetId = packetId
        self.revisionId = revisionId
        self.action = action
        self.actor = actor
        self.note = note
        self.round = round
        self.createdAtMs = createdAtMs
    }
}

public enum BladeUITier: String, Codable, Equatable, CaseIterable, Sendable {
    case tier0IR = "tier0_ir"
    case tier1HTML = "tier1_html"
    case tier2Native = "tier2_native"
}

public struct BladeInspectorField: Codable, Equatable, Sendable {
    public var key: String
    public var label: String
    public var kind: String // "text" | "number" | "boolean" | "enum" | "color" | "badge" | "anchor" | "path"
    public var readOnly: Bool?
    public var unit: String?
    public var min: Double?
    public var max: Double?
    public var options: [String]?

    public init(
        key: String,
        label: String,
        kind: String,
        readOnly: Bool? = nil,
        unit: String? = nil,
        min: Double? = nil,
        max: Double? = nil,
        options: [String]? = nil
    ) {
        self.key = key
        self.label = label
        self.kind = kind
        self.readOnly = readOnly
        self.unit = unit
        self.min = min
        self.max = max
        self.options = options
    }
}

public struct BladeInspectorSection: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var fields: [BladeInspectorField]

    public init(id: String, title: String, fields: [BladeInspectorField]) {
        self.id = id
        self.title = title
        self.fields = fields
    }
}

public struct BladeInspectorSchema: Codable, Equatable, Sendable {
    public var schemaVersion: String?
    public var title: String?
    public var sections: [BladeInspectorSection]

    public init(schemaVersion: String? = nil, title: String? = nil, sections: [BladeInspectorSection]) {
        self.schemaVersion = schemaVersion
        self.title = title
        self.sections = sections
    }
}

public struct BladeActionDescriptor: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var hook: String // "match" | "inspect" | "render" | "edit" | "scar"
    public var shortcut: String?
    public var description: String?
    public var dryRunDefault: Bool?
    public var destructive: Bool?
    public var paramsSchema: [String: JSONValue]?

    public init(
        id: String,
        label: String,
        hook: String,
        shortcut: String? = nil,
        description: String? = nil,
        dryRunDefault: Bool? = nil,
        destructive: Bool? = nil,
        paramsSchema: [String: JSONValue]? = nil
    ) {
        self.id = id
        self.label = label
        self.hook = hook
        self.shortcut = shortcut
        self.description = description
        self.dryRunDefault = dryRunDefault
        self.destructive = destructive
        self.paramsSchema = paramsSchema
    }
}

public struct BladeManifestV1: Codable, Equatable, Identifiable, Sendable {
    public struct Transport: Codable, Equatable, Sendable {
        public var kind: String
        public var command: [String]?
        public var timeoutMs: Int?

        public init(kind: String, command: [String]? = nil, timeoutMs: Int? = nil) {
            self.kind = kind
            self.command = command
            self.timeoutMs = timeoutMs
        }
    }
    public struct MatchRules: Codable, Equatable, Sendable {
        public var extensions: [String]?
        public var mediaTypes: [String]?
        public var magicBytes: [String]?
        public var filenamePatterns: [String]?
        public var priority: Int

        public init(
            extensions: [String]? = nil,
            mediaTypes: [String]? = nil,
            magicBytes: [String]? = nil,
            filenamePatterns: [String]? = nil,
            priority: Int
        ) {
            self.extensions = extensions
            self.mediaTypes = mediaTypes
            self.magicBytes = magicBytes
            self.filenamePatterns = filenamePatterns
            self.priority = priority
        }
    }
    public struct Capabilities: Codable, Equatable, Sendable {
        public var inspect: Bool
        public var renderIR: String
        public var renderWebBundle: String?
        public var diff: [String]?
        public var edit: Bool
        public var scar: Bool
        public var stream: Bool

        public init(
            inspect: Bool,
            renderIR: String = "review-view.v1",
            renderWebBundle: String? = nil,
            diff: [String]? = nil,
            edit: Bool,
            scar: Bool,
            stream: Bool
        ) {
            self.inspect = inspect
            self.renderIR = renderIR
            self.renderWebBundle = renderWebBundle
            self.diff = diff
            self.edit = edit
            self.scar = scar
            self.stream = stream
        }
    }
    public struct QuotaPolicy: Codable, Equatable, Sendable {
        public var maxArtifactBytes: UInt64
        public var maxFolderBytes: UInt64

        public init(maxArtifactBytes: UInt64, maxFolderBytes: UInt64) {
            self.maxArtifactBytes = maxArtifactBytes
            self.maxFolderBytes = maxFolderBytes
        }
    }
    public struct Permissions: Codable, Equatable, Sendable {
        public var fs: String
        public var network: Bool
        public var exec: Bool
        public var execPaths: [String]?

        public init(fs: String, network: Bool, exec: Bool, execPaths: [String]? = nil) {
            self.fs = fs
            self.network = network
            self.exec = exec
            self.execPaths = execPaths
        }
    }

    public var schemaVersion: String
    public var id: String
    public var version: String
    public var displayName: String
    public var transport: Transport
    public var match: MatchRules
    public var anchorSchemes: [String]
    public var capabilities: Capabilities
    public var quotaPolicy: QuotaPolicy
    public var permissions: Permissions
    public var conformanceProfiles: [String]?
    public var uiTier: BladeUITier?
    public var inspectorSchema: BladeInspectorSchema?
    public var actions: [BladeActionDescriptor]?

    public init(
        schemaVersion: String = "1.0",
        id: String,
        version: String,
        displayName: String,
        transport: Transport,
        match: MatchRules,
        anchorSchemes: [String],
        capabilities: Capabilities,
        quotaPolicy: QuotaPolicy,
        permissions: Permissions,
        conformanceProfiles: [String]? = nil,
        uiTier: BladeUITier? = nil,
        inspectorSchema: BladeInspectorSchema? = nil,
        actions: [BladeActionDescriptor]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.version = version
        self.displayName = displayName
        self.transport = transport
        self.match = match
        self.anchorSchemes = anchorSchemes
        self.capabilities = capabilities
        self.quotaPolicy = quotaPolicy
        self.permissions = permissions
        self.conformanceProfiles = conformanceProfiles
        self.uiTier = uiTier
        self.inspectorSchema = inspectorSchema
        self.actions = actions
    }
}

// MARK: - Declarative View IR (`review-view.v1`)

public struct ReviewViewMetric: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var value: String
    public var status: String // "pass" | "fail" | "skipped" | "info"

    public init(id: String, label: String, value: String, status: String) {
        self.id = id
        self.label = label
        self.value = value
        self.status = status
    }
}

public struct ReviewViewOverlay: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var anchor: String
    public var label: String
    public var detail: String?
    public var ruleId: String?
    public var severity: String // "blocking" | "advisory" | "taste" | "info"

    public init(id: String, anchor: String, label: String, detail: String? = nil, ruleId: String? = nil, severity: String = "taste") {
        self.id = id
        self.anchor = anchor
        self.label = label
        self.detail = detail
        self.ruleId = ruleId
        self.severity = severity
    }
}

public struct ReviewViewIR: Codable, Equatable, Sendable {
    public var schema: String = "review-view.v1"
    public var bladeId: String
    public var packetId: String
    public var revisionId: String
    public var surface: String
    public var compareMode: String
    public var title: String
    public var subtitle: String?
    public var metrics: [ReviewViewMetric]
    public var items: [[String: JSONValue]]
    public var overlays: [ReviewViewOverlay]
    public var controls: [String]
    public var patchPreview: [String: JSONValue]?
    public var webBundle: String?

    public init(
        bladeId: String,
        packetId: String,
        revisionId: String,
        surface: String,
        compareMode: String,
        title: String,
        subtitle: String? = nil,
        metrics: [ReviewViewMetric] = [],
        items: [[String: JSONValue]] = [],
        overlays: [ReviewViewOverlay] = [],
        controls: [String] = [],
        patchPreview: [String: JSONValue]? = nil,
        webBundle: String? = nil
    ) {
        self.schema = "review-view.v1"
        self.bladeId = bladeId
        self.packetId = packetId
        self.revisionId = revisionId
        self.surface = surface
        self.compareMode = compareMode
        self.title = title
        self.subtitle = subtitle
        self.metrics = metrics
        self.items = items
        self.overlays = overlays
        self.controls = controls
        self.patchPreview = patchPreview
        self.webBundle = webBundle
    }
}

/// Bidirectional `Left Chat ↔ Right Faber Reviewer` anchor chip payload for Mochie Canvas hosting.
public struct MochieAnchorChip: Codable, Equatable, Sendable {
    public var schema: String = "mochie-anchor-chip.v1"
    public var packetId: String
    public var revisionId: String
    public var bladeId: String
    public var anchor: String
    public var excerpt: String
    public var note: String?

    public init(packetId: String, revisionId: String, bladeId: String, anchor: String, excerpt: String, note: String? = nil) {
        self.schema = "mochie-anchor-chip.v1"
        self.packetId = packetId
        self.revisionId = revisionId
        self.bladeId = bladeId
        self.anchor = anchor
        self.excerpt = excerpt
        self.note = note
    }
}

public struct ReviewAttentionItemV2: Codable, Equatable, Identifiable, Sendable {
    public var id: String { packet.packetId }
    public var packet: ReviewPacketV2
    public var blockingCount: Int
    public var advisoryCount: Int
    public var checkStatus: ReviewCheckStatus
    public var checkFailed: Bool
    public var approved: Bool
    public var openIssuesCount: Int
    public var reasons: [String]
    public var createdAtMs: Int64

    public init(
        packet: ReviewPacketV2,
        blockingCount: Int,
        advisoryCount: Int,
        checkStatus: ReviewCheckStatus,
        checkFailed: Bool,
        approved: Bool,
        openIssuesCount: Int,
        reasons: [String],
        createdAtMs: Int64
    ) {
        self.packet = packet
        self.blockingCount = blockingCount
        self.advisoryCount = advisoryCount
        self.checkStatus = checkStatus
        self.checkFailed = checkFailed
        self.approved = approved
        self.openIssuesCount = openIssuesCount
        self.reasons = reasons
        self.createdAtMs = createdAtMs
    }
}

public struct ReviewAttentionQueueV2: Codable, Equatable, Sendable {
    public var totalPackets: Int
    public var attentionCount: Int
    public var blockingTotal: Int
    public var openIssuesTotal: Int
    public var items: [ReviewAttentionItemV2]

    public init(
        totalPackets: Int,
        attentionCount: Int,
        blockingTotal: Int,
        openIssuesTotal: Int,
        items: [ReviewAttentionItemV2]
    ) {
        self.totalPackets = totalPackets
        self.attentionCount = attentionCount
        self.blockingTotal = blockingTotal
        self.openIssuesTotal = openIssuesTotal
        self.items = items
    }
}

public struct ReviewTraceEventV2: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var stage: String // "packet" | "revision" | "check" | "finding" | "anchor" | "patch" | "decision" | "scar"
    public var timestampMs: Int64?
    public var title: String
    public var detail: String?
    public var status: String?
    public var referenceId: String?

    public init(
        id: String,
        stage: String,
        timestampMs: Int64? = nil,
        title: String,
        detail: String? = nil,
        status: String? = nil,
        referenceId: String? = nil
    ) {
        self.id = id
        self.stage = stage
        self.timestampMs = timestampMs
        self.title = title
        self.detail = detail
        self.status = status
        self.referenceId = referenceId
    }
}

public struct ReviewTraceV2: Codable, Equatable, Sendable {
    public var queryId: String
    public var matchedBy: String // "outputId" | "packetId" | "revisionId"
    public var outputId: String
    public var packetId: String
    public var revisionId: String
    public var bladeId: String
    public var sourceTitle: String?
    public var packet: ReviewPacketV2
    public var revisions: [ReviewPacketV2]
    public var checkReceipts: [ReviewCheckReceiptV2]
    public var findings: [ReviewFindingV2]
    public var anchors: [ReviewAnchorRecord]
    public var patches: [ReviewPatchRecord]
    public var decisions: [ReviewDecisionRecord]
    public var scars: [ReviewScarRecord]
    public var timeline: [ReviewTraceEventV2]

    public init(
        queryId: String,
        matchedBy: String,
        outputId: String,
        packetId: String,
        revisionId: String,
        bladeId: String,
        sourceTitle: String? = nil,
        packet: ReviewPacketV2,
        revisions: [ReviewPacketV2] = [],
        checkReceipts: [ReviewCheckReceiptV2] = [],
        findings: [ReviewFindingV2] = [],
        anchors: [ReviewAnchorRecord] = [],
        patches: [ReviewPatchRecord] = [],
        decisions: [ReviewDecisionRecord] = [],
        scars: [ReviewScarRecord] = [],
        timeline: [ReviewTraceEventV2] = []
    ) {
        self.queryId = queryId
        self.matchedBy = matchedBy
        self.outputId = outputId
        self.packetId = packetId
        self.revisionId = revisionId
        self.bladeId = bladeId
        self.sourceTitle = sourceTitle
        self.packet = packet
        self.revisions = revisions
        self.checkReceipts = checkReceipts
        self.findings = findings
        self.anchors = anchors
        self.patches = patches
        self.decisions = decisions
        self.scars = scars
        self.timeline = timeline
    }
}

public struct ReviewV2Request: Codable, Equatable, Sendable {
    public var schema: String? = "review.v2"
    public var op: ReviewV2Op
    public var operationId: String?
    public var outputId: String?
    public var packetId: String?
    public var revisionId: String?
    public var traceId: String?
    public var issueId: String?
    public var bladeId: String?
    public var path: String?
    public var anchor: String?
    public var note: String?
    public var kind: String?
    public var dryRun: Bool?
    public var confirm: Bool?
    public var baseDigest: String?
    public var patchOp: String?
    public var patchParams: [String: JSONValue]?
    public var ruleTier: String?
    public var ruleId: String?
    public var detect: String?
    public var rationale: String?
    public var projectRoot: String?
    public var officialCitation: String?
    public var citationSha256: String?
    public var badPath: String?
    public var goodPath: String?
    public var cleanPath: String?
    public var apply: Bool?
    public var viewMode: String?
    public var actionHook: String?
    public var actionId: String?

    public init(
        op: ReviewV2Op,
        operationId: String? = nil,
        outputId: String? = nil,
        packetId: String? = nil,
        revisionId: String? = nil,
        traceId: String? = nil,
        issueId: String? = nil,
        bladeId: String? = nil,
        path: String? = nil,
        anchor: String? = nil,
        note: String? = nil,
        kind: String? = nil,
        dryRun: Bool? = nil,
        confirm: Bool? = nil,
        baseDigest: String? = nil,
        patchOp: String? = nil,
        patchParams: [String: JSONValue]? = nil,
        ruleTier: String? = nil,
        ruleId: String? = nil,
        detect: String? = nil,
        rationale: String? = nil,
        projectRoot: String? = nil,
        officialCitation: String? = nil,
        citationSha256: String? = nil,
        badPath: String? = nil,
        goodPath: String? = nil,
        cleanPath: String? = nil,
        apply: Bool? = nil,
        viewMode: String? = nil,
        actionHook: String? = nil,
        actionId: String? = nil
    ) {
        self.schema = "review.v2"
        self.op = op
        self.operationId = operationId
        self.outputId = outputId
        self.packetId = packetId
        self.revisionId = revisionId
        self.traceId = traceId
        self.issueId = issueId
        self.bladeId = bladeId
        self.path = path
        self.anchor = anchor
        self.note = note
        self.kind = kind
        self.dryRun = dryRun
        self.confirm = confirm
        self.baseDigest = baseDigest
        self.patchOp = patchOp
        self.patchParams = patchParams
        self.ruleTier = ruleTier
        self.ruleId = ruleId
        self.detect = detect
        self.rationale = rationale
        self.projectRoot = projectRoot
        self.officialCitation = officialCitation
        self.citationSha256 = citationSha256
        self.badPath = badPath
        self.goodPath = goodPath
        self.cleanPath = cleanPath
        self.apply = apply
        self.viewMode = viewMode
        self.actionHook = actionHook
        self.actionId = actionId
    }
}

public struct ReviewV2Receipt: Codable, Equatable, Sendable {
    public var schema: String = "review.v2"
    public var ok: Bool
    public var code: String
    public var message: String
    public var retry: Bool
    public var recovery: String
    public var blades: [BladeManifestV1]
    public var packet: ReviewPacketV2?
    public var packets: [ReviewPacketV2]
    public var view: ReviewViewIR?
    public var anchors: [ReviewAnchorRecord]
    public var decisions: [ReviewDecisionRecord]
    public var patch: ReviewPatchRecord?
    public var patches: [ReviewPatchRecord]
    public var scar: ReviewScarRecord?
    public var scars: [ReviewScarRecord]
    public var anchorChip: MochieAnchorChip?
    public var repairHint: String?
    public var attention: ReviewAttentionQueueV2?
    public var trace: ReviewTraceV2?

    public init(
        ok: Bool = true,
        code: String = "ok",
        message: String = "",
        retry: Bool = false,
        recovery: String = "",
        blades: [BladeManifestV1] = [],
        packet: ReviewPacketV2? = nil,
        packets: [ReviewPacketV2] = [],
        view: ReviewViewIR? = nil,
        anchors: [ReviewAnchorRecord] = [],
        decisions: [ReviewDecisionRecord] = [],
        patch: ReviewPatchRecord? = nil,
        patches: [ReviewPatchRecord] = [],
        scar: ReviewScarRecord? = nil,
        scars: [ReviewScarRecord] = [],
        anchorChip: MochieAnchorChip? = nil,
        repairHint: String? = nil,
        attention: ReviewAttentionQueueV2? = nil,
        trace: ReviewTraceV2? = nil
    ) {
        self.schema = "review.v2"
        self.ok = ok
        self.code = code
        self.message = message
        self.retry = retry
        self.recovery = recovery
        self.blades = blades
        self.packet = packet
        self.packets = packets
        self.view = view
        self.anchors = anchors
        self.decisions = decisions
        self.patch = patch
        self.patches = patches
        self.scar = scar
        self.scars = scars
        self.anchorChip = anchorChip
        self.repairHint = repairHint
        self.attention = attention
        self.trace = trace
    }

    public static func failure(_ code: String, _ message: String, retry: Bool = false, recovery: String = "") -> Self {
        Self(ok: false, code: code, message: message, retry: retry, recovery: recovery)
    }

    public var exitCode: Int32 {
        faber_review_exit_v1(ok, code == "invalidRequest" || code == "invalid",
                             code == "gap", code == "conflict")
    }
}
