import CryptoKit
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

extension ReviewV2Engine {
    func openArtifact(_ request: ReviewV2Request) throws -> ReviewV2Receipt {
        guard let rawPath = request.path, rawPath.hasPrefix("/"), !rawPath.utf8.contains(0) else {
            return .failure("invalidRequest", "open requires an absolute local path.")
        }
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure("gap", "Artifact does not exist at \(url.path).", retry: true)
        }
        let projectRoot = request.projectRoot.map { URL(fileURLWithPath: $0) }
        guard let (blade, mediaType, entryMode, singleBinding) = resolveBlade(requestedId: request.bladeId, artifactURL: url, projectRoot: projectRoot) else {
            return .failure("gap", "No trusted blade matched \(url.lastPathComponent).", recovery: "List blades with 'faber review blades --json'.")
        }

        // Enforce Rust magic-byte & capability lattice gate on BOTH auto-match and explicit bladeId dispatch.
        var isDirOpen: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirOpen)
        var magicOK = true
        if !isDirOpen.boolValue {
            let head: Data
            do {
                head = try ArtifactStore.readRegularFilePrefix(at: url.path, maxBytes: 4096)
            } catch ArtifactStore.Failure.corruptObject {
                return .failure("denied", "Refusing to open non-regular artifact '\(url.lastPathComponent)'.")
            } catch let err as POSIXError where err.code == .ELOOP {
                return .failure("denied", "Refusing to open symlink artifact '\(url.lastPathComponent)'.")
            } catch {
                return .failure("gap", "Unable to read artifact header for '\(url.lastPathComponent)'.")
            }
            if let deniedReason = Self.checkMagicGate(header: head, mediaType: mediaType, trusted: blade.trusted) {
                magicOK = false
                _ = registry.evaluateAdmission(blade: blade, entryMode: entryMode, singleBinding: singleBinding, magicOK: false)
                return .failure("denied", deniedReason)
            }
        }

        // Unified Rattle T2-4 admission gate (`op: 0`) for BOTH auto-match (`entry_mode = 0`) and explicit `bladeId` (`entry_mode = 1`).
        if case .failure(let admErr) = registry.evaluateAdmission(
            blade: blade,
            entryMode: entryMode,
            singleBinding: singleBinding,
            magicOK: magicOK
        ) {
            return .failure("denied", admErr.localizedDescription)
        }

        // Canonical source bytes hashed and stored in CAS ArtifactStore (or generalized directory bundle manifest).
        let storedSource = try storeSource(
            url: url,
            mediaType: mediaType,
            quota: blade.manifest.quotaPolicy,
            trusted: blade.trusted
        )
        let sourceDigest = storedSource.digest
        let byteCount = storedSource.totalBytes
        let outputId = request.outputId ?? "out_\(sourceDigest.prefix(12))"
        let seq = try nextSequence(outputId: outputId)
        let revisionId = "rev_\(seq)_\(sourceDigest.prefix(8))"
        let packetId = "pkt_\(UUID().uuidString.prefix(12).lowercased())"

        // Stage 1: inspect (fail-honest SKIPPED on missing tool / error; preserve structured findings[]).
        let checkReceipt: ReviewCheckReceiptV2
        if let inspRaw = try? registry.admitAndInvoke(
            blade: blade,
            entryMode: entryMode,
            method: "inspect",
            params: ["sourcePath": .string(url.path)],
            singleBinding: singleBinding,
            magicOK: magicOK
        ) {
            let statusStr = Self.str(inspRaw["status"]) ?? "SKIPPED"
            let status = ReviewCheckStatus(rawValue: statusStr) ?? .skipped
            let parsedFindings = Self.parseFindings(inspRaw["findings"])
            let fallbackAdvisory = parsedFindings.all.filter { $0.severity.lowercased() != "blocking" }.count
            let counts = Self.tallyCheckCounts(
                findings: parsedFindings.all,
                claimedBlocking: Self.int(inspRaw["blocking"]),
                claimedAdvisory: Self.int(inspRaw["advisory"]) ?? fallbackAdvisory
            )
            checkReceipt = ReviewCheckReceiptV2(
                source: Self.str(inspRaw["source"]) ?? blade.manifest.id,
                status: status,
                blocking: counts.blocking,
                advisory: counts.advisory,
                digest: Self.str(inspRaw["digest"]) ?? sourceDigest,
                summary: Self.str(inspRaw["summary"]),
                findings: parsedFindings.capped,
                truncated: parsedFindings.truncated ? true : nil
            )
        } else {
            checkReceipt = ReviewCheckReceiptV2(
                source: blade.manifest.id,
                status: .skipped,
                blocking: 0,
                advisory: 0,
                digest: sourceDigest,
                summary: "Blade inspect unavailable"
            )
        }

        // Stage 2: render Tier-1 review-view.v1 declarative IR and snapshot it immutably in CAS.
        var packet = ReviewPacketV2(
            packetId: packetId,
            outputId: outputId,
            revisionId: revisionId,
            sequence: seq,
            bladeId: blade.manifest.id,
            slot: "main",
            round: 1,
            sourceRef: ReviewArtifactRef(digest: sourceDigest, mediaType: mediaType, bytes: byteCount),
            sourceTitle: url.lastPathComponent,
            derivedArtifacts: storedSource.derivedArtifacts,
            checkReceipts: [checkReceipt]
        )

        let viewIR = try renderView(
            blade: blade,
            packet: packet,
            sourceURL: url,
            viewMode: request.viewMode,
            entryMode: entryMode,
            singleBinding: singleBinding,
            magicOK: magicOK
        )
        let viewIRMediaType = "application/vnd.faber.review-view.v1+json"
        let viewIRData = Data(try encodeJSON(viewIR).utf8)
        let viewIRDigest = try artifacts.put(viewIRData)
        packet.derivedArtifacts.append(
            ReviewDerivedArtifact(
                role: "view_ir",
                digest: viewIRDigest,
                mediaType: viewIRMediaType,
                bytes: viewIRData.count
            )
        )
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let payloadJSON = try encodeJSON(packet)
        var protectedDigests: Set<String> = [sourceDigest, viewIRDigest]
        for ref in packet.derivedArtifacts where ref.role == "source" || ref.role == "view_ir" || ref.role == "bundle_manifest" {
            protectedDigests.insert(ref.digest)
        }

        try ledger.reviewTransaction {
            try ledger.query(sql(10), [
                packet.packetId, packet.outputId, packet.revisionId, String(packet.sequence),
                packet.bladeId, packet.slot, String(packet.round), packet.sourceRef.digest,
                packet.sourceRef.mediaType, payloadJSON, String(nowMs),
            ])
            try ledger.query(sql(23), [
                sourceDigest, packet.outputId, packet.packetId, storedSource.primaryDerivedRole,
                storedSource.primaryDerivedMediaType, String(storedSource.primaryDerivedBytes), String(nowMs),
            ])
            for leaf in storedSource.leafDerivedRows where leaf.digest != sourceDigest {
                try ledger.query(sql(23), [
                    leaf.digest, packet.outputId, packet.packetId, leaf.role,
                    leaf.mediaType, String(leaf.bytes), String(nowMs),
                ])
            }
            if viewIRDigest != sourceDigest && !storedSource.leafDerivedRows.contains(where: { $0.digest == viewIRDigest }) {
                try ledger.query(sql(23), [
                    viewIRDigest, packet.outputId, packet.packetId, "view_ir",
                    viewIRMediaType, String(viewIRData.count), String(nowMs),
                ])
            }
            try enforceDerivedQuotaLocked(
                outputId: packet.outputId,
                maxFolderBytes: blade.manifest.quotaPolicy.maxFolderBytes,
                protectedPacketId: packet.packetId,
                protectedDigests: protectedDigests
            )
        }

        return ReviewV2Receipt(
            message: "Opened \(url.lastPathComponent) with \(blade.manifest.id).",
            packet: packet,
            view: viewIR
        )
    }


    func resolveBlade(requestedId: String?, artifactURL: URL, projectRoot: URL?) -> (RegisteredBlade, String, UInt64, Bool)? {
        if let id = requestedId {
            let matching = registry.discover(projectRoot: projectRoot).filter { $0.manifest.id == id }
            guard let blade = matching.first else {
                return nil
            }
            let singleBinding = (matching.count == 1)
            let mediaType = blade.manifest.match.mediaTypes?.first ?? "application/octet-stream"
            return (blade, mediaType, 1, singleBinding)
        }
        guard let (blade, mediaType) = registry.match(artifactURL: artifactURL, projectRoot: projectRoot) else {
            return nil
        }
        return (blade, mediaType, 0, true)
    }

    static let maxFindingsPerReceipt = 500
    static let maxBundleFiles = 1024

    struct BundleManifestFileV1: Codable, Equatable, Sendable {
        var path: String
        var bytes: Int
        var sha256: String
    }

    struct BundleManifestV1: Codable, Equatable, Sendable {
        var schema: String = "faber-bundle-manifest.v1"
        var files: [BundleManifestFileV1]
        var totalBytes: Int
    }

    struct DerivedRowEntry {
        var digest: String
        var role: String
        var mediaType: String
        var bytes: Int
    }

    struct StoredSourceResult {
        var digest: String
        var totalBytes: Int
        var primaryDerivedRole: String
        var primaryDerivedMediaType: String
        var primaryDerivedBytes: Int
        var derivedArtifacts: [ReviewDerivedArtifact]
        var leafDerivedRows: [DerivedRowEntry]
    }

    func storeSource(
        url: URL,
        mediaType: String,
        quota: BladeManifestV1.QuotaPolicy,
        trusted: Bool
    ) throws -> StoredSourceResult {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            return try storeBundleDirectory(url: url, mediaType: mediaType, quota: quota, trusted: trusted)
        }
        let maxBytes = Int(min(quota.maxArtifactBytes, UInt64(Int.max)))
        let data: Data
        do {
            (data, _) = try ArtifactStore.readRegularFile(at: url.path, maxBytes: maxBytes)
        } catch ArtifactStore.Failure.objectTooLarge {
            throw ReviewV2Failure(receipt: .failure("gap", "Artifact exceeds blade maxArtifactBytes quota."))
        } catch ArtifactStore.Failure.corruptObject {
            throw ReviewV2Failure(receipt: .failure("denied", "Refusing to open non-regular artifact '\(url.lastPathComponent)'."))
        } catch let err as POSIXError where err.code == .ELOOP {
            throw ReviewV2Failure(receipt: .failure("denied", "Refusing to open symlink artifact '\(url.lastPathComponent)'."))
        }
        guard faber_review_v2_quota_fits(0, max(UInt64(data.count), 1), quota.maxArtifactBytes) == 1 else {
            throw ReviewV2Failure(receipt: .failure("gap", "Artifact exceeds blade maxArtifactBytes quota."))
        }
        let digest = try artifacts.put(data)
        let stream = data.count > 262_144 ? "mediaURL" : nil
        return StoredSourceResult(
            digest: digest,
            totalBytes: data.count,
            primaryDerivedRole: "source",
            primaryDerivedMediaType: mediaType,
            primaryDerivedBytes: data.count,
            derivedArtifacts: [
                ReviewDerivedArtifact(
                    role: "source",
                    digest: digest,
                    mediaType: mediaType,
                    bytes: data.count,
                    stream: stream
                ),
            ],
            leafDerivedRows: []
        )
    }

    func storeBundleDirectory(
        url: URL,
        mediaType: String = "application/octet-stream",
        quota: BladeManifestV1.QuotaPolicy,
        trusted: Bool = true
    ) throws -> StoredSourceResult {
        let rootReal = url.standardizedFileURL.resolvingSymlinksInPath()
        let rootPrefix = rootReal.path.hasSuffix("/") ? rootReal.path : rootReal.path + "/"
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: rootReal,
            includingPropertiesForKeys: nil,
            options: [],
            errorHandler: { _, err in
                enumerationError = err
                return false
            }
        ) else {
            throw ReviewV2Failure(receipt: .failure("gap", "Unable to enumerate directory bundle at \(url.lastPathComponent)."))
        }

        var collected: [(relPath: String, entryURL: URL)] = []
        while let next = enumerator.nextObject() as? URL {
            if let err = enumerationError {
                throw ReviewV2Failure(receipt: .failure("gap", "Failed reading directory bundle: \(err.localizedDescription)"))
            }
            if next.lastPathComponent == ".DS_Store" { continue }
            let standardized = next.standardizedFileURL
            let relPath: String
            if standardized.path.hasPrefix(rootPrefix) {
                relPath = String(standardized.path.dropFirst(rootPrefix.count))
            } else {
                let realEntry = standardized.resolvingSymlinksInPath()
                guard realEntry.path.hasPrefix(rootPrefix) else {
                    throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: entry escapes bundle root."))
                }
                relPath = String(realEntry.path.dropFirst(rootPrefix.count))
            }

            var st = stat()
            guard lstat(next.path, &st) == 0 else {
                throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: unable to inspect '\(relPath)'."))
            }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                let resolved = next.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path == rootReal.path || resolved.path.hasPrefix(rootPrefix) else {
                    throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: symlink '\(relPath)' escapes bundle root."))
                }
                var targetStat = stat()
                guard lstat(resolved.path, &targetStat) == 0 else {
                    throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: dangling symlink '\(relPath)'."))
                }
                let targetMode = targetStat.st_mode & S_IFMT
                guard targetMode == S_IFREG else {
                    throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: symlink '\(relPath)' must target a regular file inside bundle root."))
                }
                collected.append((relPath: relPath, entryURL: resolved))
            } else if mode == S_IFDIR {
                continue
            } else if mode == S_IFREG {
                collected.append((relPath: relPath, entryURL: next))
            } else {
                throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: unsupported special file '\(relPath)'."))
            }
            if collected.count > Self.maxBundleFiles {
                throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds \(Self.maxBundleFiles) files limit."))
            }
        }
        if let err = enumerationError {
            throw ReviewV2Failure(receipt: .failure("gap", "Failed reading directory bundle: \(err.localizedDescription)"))
        }

        collected.sort { $0.relPath.utf8.lexicographicallyPrecedes($1.relPath.utf8) }

        var totalBytes: UInt64 = 0
        var manifestFiles: [BundleManifestFileV1] = []
        var seenLeafDigests: Set<String> = []
        var leafRows: [DerivedRowEntry] = []

        for entry in collected {
            guard totalBytes <= quota.maxArtifactBytes else {
                throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds blade maxArtifactBytes quota."))
            }
            let remaining = Int(min(quota.maxArtifactBytes - totalBytes, UInt64(Int.max)))
            let data: Data
            do {
                (data, _) = try ArtifactStore.readRegularFile(at: entry.entryURL.path, maxBytes: remaining)
            } catch ArtifactStore.Failure.objectTooLarge {
                throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds blade maxArtifactBytes quota."))
            } catch ArtifactStore.Failure.corruptObject {
                throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: leaf '\(entry.relPath)' is no longer a regular file."))
            } catch let err as POSIXError where err.code == .ELOOP {
                throw ReviewV2Failure(receipt: .failure("denied", "Rejected directory bundle: leaf '\(entry.relPath)' is a symlink."))
            }
            let actualSize = UInt64(data.count)
            if actualSize > 0 {
                guard faber_review_v2_quota_fits(totalBytes, actualSize, quota.maxArtifactBytes) == 1 else {
                    throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds blade maxArtifactBytes quota."))
                }
            } else if quota.maxArtifactBytes == 0 {
                throw ReviewV2Failure(receipt: .failure("gap", "Directory bundle exceeds blade maxArtifactBytes quota."))
            }

            let leafMedia = Self.inferredLeafMediaType(for: entry.relPath)
            if let denied = Self.checkMagicGate(header: data.prefix(4096), mediaType: leafMedia, trusted: trusted) {
                throw ReviewV2Failure(receipt: .failure("denied", "Bundle leaf '\(entry.relPath)': \(denied)"))
            }

            let leafDigest = try artifacts.put(data)
            totalBytes += actualSize
            manifestFiles.append(BundleManifestFileV1(path: entry.relPath, bytes: data.count, sha256: leafDigest))
            if seenLeafDigests.insert(leafDigest).inserted {
                leafRows.append(DerivedRowEntry(digest: leafDigest, role: "bundle_leaf", mediaType: leafMedia, bytes: data.count))
            }
        }

        let totalInt = Int(clamping: totalBytes)
        let manifest = BundleManifestV1(files: manifestFiles, totalBytes: totalInt)
        let manifestData = Data(try encodeJSON(manifest).utf8)
        let manifestDigest = try artifacts.put(manifestData)
        let manifestMediaType = "application/vnd.faber.bundle-manifest.v1+json"
        return StoredSourceResult(
            digest: manifestDigest,
            totalBytes: totalInt,
            primaryDerivedRole: "bundle_manifest",
            primaryDerivedMediaType: manifestMediaType,
            primaryDerivedBytes: manifestData.count,
            derivedArtifacts: [
                ReviewDerivedArtifact(
                    role: "source",
                    digest: manifestDigest,
                    mediaType: mediaType,
                    bytes: totalInt,
                    stream: totalInt > 262_144 ? "mediaURL" : nil
                ),
                ReviewDerivedArtifact(
                    role: "bundle_manifest",
                    digest: manifestDigest,
                    mediaType: manifestMediaType,
                    bytes: manifestData.count
                ),
            ],
            leafDerivedRows: leafRows
        )
    }


    static func checkMagicGate(header: Data, mediaType: String, trusted: Bool) -> String? {
        let bytes = Array(header.prefix(4096))
        let packed: UInt32 = bytes.withUnsafeBufferPointer { ptr in
            faber_blade_magic_gate_v2(ptr.baseAddress, ptr.count, 0, trusted ? 2 : 0, 1, trusted ? 1 : 0)
        }
        let magic = packed >> 8
        let decision = packed & 0xFF
        if magic == 255 {
            return "Rejected fail-closed by faber_blade_magic_gate_v2: polyglot payload detected."
        }
        if decision != 5 && decision != 0 {
            return "Rejected fail-closed by faber_blade_magic_gate_v2 (magic=\(magic), decision=\(decision))."
        }
        let isExec = bytes.starts(with: [0x7F, 0x45, 0x4C, 0x46])
            || bytes.starts(with: [0xFE, 0xED, 0xFA, 0xCE])
            || bytes.starts(with: [0xFE, 0xED, 0xFA, 0xCF])
            || bytes.starts(with: [0xCF, 0xFA, 0xED, 0xFE])
            || bytes.starts(with: [0xCA, 0xFE, 0xBA, 0xBE])
            || bytes.starts(with: [0x4D, 0x5A])
            || bytes.starts(with: [0x23, 0x21])
        if isExec {
            return "Rejected fail-closed by faber_blade_magic_gate_v2: executable header is not an admissible review artifact."
        }
        let strictMagicMedia: Set<String> = [
            "image/png", "application/pdf", "audio/midi", "model/gltf-binary",
            "application/zip", "application/vnd.musicxml+zip",
        ]
        if decision == 0 && strictMagicMedia.contains(mediaType) {
            return "Rejected fail-closed by faber_blade_magic_gate_v2: bytes do not match declared media type '\(mediaType)'."
        }
        return nil
    }

}
