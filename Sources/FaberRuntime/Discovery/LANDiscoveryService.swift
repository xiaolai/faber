import Foundation

public struct LANDiscoveryOptions: Sendable {
    public var includeBonjour: Bool
    public var includeSSHConfig: Bool
    public var includeTailscale: Bool
    public var bonjourTimeoutSeconds: TimeInterval
    public var bonjourServiceTypes: [String]
    public var sshConfigURL: URL

    public init(
        includeBonjour: Bool = true,
        includeSSHConfig: Bool = true,
        includeTailscale: Bool = true,
        bonjourTimeoutSeconds: TimeInterval = 3.0,
        bonjourServiceTypes: [String] = NWBonjourPeerBrowser.defaultServiceTypes,
        sshConfigURL: URL = SSHConfigParser.defaultConfigURL
    ) {
        self.includeBonjour = includeBonjour
        self.includeSSHConfig = includeSSHConfig
        self.includeTailscale = includeTailscale
        self.bonjourTimeoutSeconds = bonjourTimeoutSeconds
        self.bonjourServiceTypes = bonjourServiceTypes
        self.sshConfigURL = sshConfigURL
    }
}

public struct LANDiscoveryReport: Codable, Equatable, Sendable {
    public let peers: [DiscoveredPeer]
    public let sourcesQueried: [String]
    public let scannedAt: String

    public init(peers: [DiscoveredPeer], sourcesQueried: [String], scannedAt: String) {
        self.peers = peers
        self.sourcesQueried = sourcesQueried
        self.scannedAt = scannedAt
    }
}

/// Non-intrusive LAN / fleet peer discovery aggregator.
/// Never auto-connects, never scans ports, and never reads private SSH keys.
public struct LANDiscoveryService: Sendable {
    public let bonjourBrowser: any BonjourPeerBrowsing
    public let tailscaleScanner: TailscalePeerScanner
    public let clock: @Sendable () -> String

    public init(
        bonjourBrowser: any BonjourPeerBrowsing = NWBonjourPeerBrowser(),
        tailscaleScanner: TailscalePeerScanner = TailscalePeerScanner(),
        clock: (@Sendable () -> String)? = nil
    ) {
        self.bonjourBrowser = bonjourBrowser
        self.tailscaleScanner = tailscaleScanner
        self.clock = clock ?? { ISO8601DateFormatter().string(from: Date()) }
    }

    public func discover(options: LANDiscoveryOptions = LANDiscoveryOptions()) -> LANDiscoveryReport {
        var sources: [String] = []
        var merged: [String: DiscoveredPeer] = [:]

        func merge(_ peer: DiscoveredPeer) {
            let key = peer.host.lowercased()
            guard let existing = merged[key] else {
                merged[key] = peer
                return
            }
            let services = Array(Set(existing.services + peer.services)).sorted()
            // Prefer ssh_config alias metadata (user/port/proxyJump) when merging duplicate peers.
            let preferredSource: DiscoveredPeerSource = existing.source == .sshConfig ? .sshConfig : peer.source
            merged[key] = DiscoveredPeer(
                id: preferredSource == .sshConfig ? (existing.source == .sshConfig ? existing.id : peer.id) : existing.id,
                displayName: existing.displayName.isEmpty ? peer.displayName : existing.displayName,
                host: existing.source == .sshConfig ? existing.host : peer.host,
                hostName: existing.hostName ?? peer.hostName,
                user: existing.user ?? peer.user,
                port: existing.port ?? peer.port,
                proxyJump: existing.proxyJump ?? peer.proxyJump,
                osHint: existing.osHint ?? peer.osHint,
                source: preferredSource,
                services: services,
                online: existing.online || peer.online
            )
        }

        if options.includeSSHConfig {
            sources.append("ssh_config")
            for entry in SSHConfigParser.parseFile(at: options.sshConfigURL) {
                merge(DiscoveredPeer(
                    id: "ssh_config:\(entry.alias.lowercased())",
                    displayName: entry.alias,
                    host: entry.alias,
                    hostName: entry.hostName,
                    user: entry.user,
                    port: entry.port,
                    proxyJump: entry.proxyJump,
                    source: .sshConfig,
                    services: ["_ssh._tcp"],
                    online: true
                ))
            }
        }

        if options.includeBonjour {
            sources.append("bonjour")
            for peer in bonjourBrowser.browse(
                serviceTypes: options.bonjourServiceTypes,
                timeoutSeconds: options.bonjourTimeoutSeconds
            ) {
                merge(peer)
            }
        }

        if options.includeTailscale {
            sources.append("tailscale")
            for peer in tailscaleScanner.scanPeers() {
                merge(peer)
            }
        }

        let ordered = merged.values.sorted {
            if $0.source != $1.source {
                return Self.sourceRank($0.source) < Self.sourceRank($1.source)
            }
            return $0.host.lowercased() < $1.host.lowercased()
        }
        return LANDiscoveryReport(peers: ordered, sourcesQueried: sources, scannedAt: clock())
    }

    private static func sourceRank(_ source: DiscoveredPeerSource) -> Int {
        switch source {
        case .sshConfig: 0
        case .bonjour: 1
        case .tailscale: 2
        case .manual: 3
        }
    }
}
