import FaberCore
import FaberProtocol
import Foundation

extension DaemonRouter {
    private static let allowedWorkbenchOpenKeys: Set<String> = [
        "manifestPath", "workspace", "lens", "requestId", "source",
    ]

    private var workbenchStateURL: URL {
        paths.rootURL.appendingPathComponent(WorkbenchStateStore.fileName, isDirectory: false)
    }

    func workbenchOpen(_ value: JSONValue) throws -> JSONValue {
        guard case .object(let fields) = value else {
            throw JSONRPCError.invalid("workbench.open expects an object")
        }
        if let unexpected = fields.keys.first(where: { !Self.allowedWorkbenchOpenKeys.contains($0) }) {
            throw JSONRPCError.invalid("Unexpected field '\(unexpected)' for workbench.open")
        }
        guard case .string(let rawPath) = fields["manifestPath"] else {
            throw JSONRPCError.invalid("workbench.open requires string 'manifestPath'")
        }
        let manifestPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !manifestPath.isEmpty, !manifestPath.utf8.contains(0) else {
            throw JSONRPCError.invalid("Invalid manifestPath for workbench.open")
        }

        func optionalString(_ key: String) throws -> String? {
            guard let raw = fields[key], raw != .null else { return nil }
            guard case .string(let str) = raw else {
                throw JSONRPCError.invalid("Field '\(key)' must be a string")
            }
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.utf8.contains(0) else {
                throw JSONRPCError.invalid("Field '\(key)' contains NUL byte")
            }
            return trimmed.isEmpty ? nil : trimmed
        }

        let workspace = try optionalString("workspace")
        let lens = try optionalString("lens")
        let requestId = try optionalString("requestId")
        let source = try optionalString("source") ?? "rpc"

        do {
            try WorkbenchStateStore.validate(workspace: workspace, lens: lens)
        } catch {
            throw JSONRPCError.invalid(error.localizedDescription)
        }

        let inputURL = URL(fileURLWithPath: manifestPath).standardizedFileURL
        let document = ProjectDocument(inputURL)
        let loaded: FaberManifest
        do {
            loaded = try document.load()
        } catch {
            throw JSONRPCError.invalid("Cannot load project manifest at '\(manifestPath)': \(error.localizedDescription)")
        }

        let canonicalPath = (document.source ?? document.root.appendingPathComponent(FaberManifest.defaultRelativePath)).path
        let record = try WorkbenchStateStore.publish(
            manifestPath: canonicalPath,
            workspace: workspace,
            lens: lens,
            source: source,
            requestId: requestId,
            projectId: loaded.project.id,
            projectName: loaded.project.name,
            owner: .daemon,
            to: workbenchStateURL
        )

        var response: [String: JSONValue] = [
            "ok": .bool(true),
            "seq": record.seq <= UInt64(Int64.max) ? .integer(Int64(record.seq)) : .unsigned(record.seq),
            "requestId": .string(record.requestId),
            "manifestPath": .string(record.manifestPath),
            "projectId": .string(loaded.project.id),
            "projectName": .string(loaded.project.name),
            "statePath": .string(workbenchStateURL.path),
            "deliveredTo": .string("state-file"),
        ]
        if let workspace = record.workspace { response["workspace"] = .string(workspace) }
        if let lens = record.lens { response["lens"] = .string(lens) }
        return .object(response)
    }

    func workbenchState() throws -> JSONValue {
        let stateURL = workbenchStateURL
        let record = try WorkbenchStateStore.readIfPresent(from: stateURL)
        guard let record else {
            return .object([
                "ok": .bool(true),
                "present": .bool(false),
                "statePath": .string(stateURL.path),
            ])
        }
        return .object([
            "ok": .bool(true),
            "present": .bool(true),
            "statePath": .string(stateURL.path),
            "state": try JSONValue(encoding: record),
        ])
    }
}
