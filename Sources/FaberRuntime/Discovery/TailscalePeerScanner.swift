import Foundation

/// Optional read-only `tailscale status --json` peer scanner.
/// Gracefully returns `[]` when `tailscale` is absent, logged out, or unreachable.
/// Never stores or emits tailnet IP addresses, never calls `tailscale up`, and never auto-connects.
public struct TailscalePeerScanner: Sendable {
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func scanPeers() -> [DiscoveredPeer] {
        guard let out = try? executor.execute(RuntimeCommandSpec(executable: "tailscale", arguments: ["status", "--json"])),
              out.exitCode == 0,
              !out.stdout.isEmpty else {
            return []
        }
        return Self.parseStatusJSON(out.stdout)
    }

    public static func parseStatusJSON(_ data: Data) -> [DiscoveredPeer] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let peerMap = root["Peer"] as? [String: [String: Any]] else {
            return []
        }
        var peers: [DiscoveredPeer] = []
        for (_, entry) in peerMap {
            let rawDNS = (entry["DNSName"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let rawHostName = (entry["HostName"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let chosenHost = [rawDNS, rawHostName]
                .compactMap { $0 }
                .first { !$0.isEmpty && (try? RuntimeInputSanitizer.validateRemoteHost($0)) != nil }
            guard let host = chosenHost else { continue }
            let display = (rawHostName?.isEmpty == false ? rawHostName! : host)
            let osHint = (entry["OS"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let online = (entry["Online"] as? Bool) ?? false

            peers.append(DiscoveredPeer(
                id: "tailscale:\(host.lowercased())",
                displayName: display,
                host: host,
                hostName: rawDNS?.isEmpty == false ? rawDNS : nil,
                osHint: osHint?.isEmpty == false ? osHint : nil,
                source: .tailscale,
                services: ["_ssh._tcp"],
                online: online
            ))
        }
        return peers.sorted { $0.host.lowercased() < $1.host.lowercased() }
    }
}
