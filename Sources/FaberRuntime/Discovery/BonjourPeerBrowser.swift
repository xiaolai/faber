import Foundation
#if canImport(Network)
import Network
#endif

// MARK: - Discovered LAN / Fleet Peer Models

public enum DiscoveredPeerSource: String, Codable, Equatable, Hashable, Sendable {
    case bonjour
    case sshConfig = "ssh_config"
    case tailscale
    case manual
}

/// Non-intrusively discovered remote host candidate.
/// Never stores private SSH keys, credentials, or raw tailnet/private IP addresses.
public struct DiscoveredPeer: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let host: String
    public let hostName: String?
    public let user: String?
    public let port: Int?
    public let proxyJump: String?
    public let osHint: String?
    public let source: DiscoveredPeerSource
    public let services: [String]
    public let online: Bool

    public init(
        id: String,
        displayName: String,
        host: String,
        hostName: String? = nil,
        user: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        osHint: String? = nil,
        source: DiscoveredPeerSource,
        services: [String] = [],
        online: Bool = true
    ) {
        self.id = id
        self.displayName = displayName
        self.host = host
        self.hostName = hostName
        self.user = user
        self.port = port
        self.proxyJump = proxyJump
        self.osHint = osHint
        self.source = source
        self.services = services
        self.online = online
    }
}

public protocol BonjourPeerBrowsing: Sendable {
    func browse(serviceTypes: [String], timeoutSeconds: TimeInterval) -> [DiscoveredPeer]
}

// MARK: - Default Network.framework Bonjour Browser (Read-Only, Never Auto-Connects)

public struct NWBonjourPeerBrowser: BonjourPeerBrowsing {
    public static let defaultServiceTypes = ["_ssh._tcp", "_rfb._tcp"]

    public init() {}

    public func browse(
        serviceTypes: [String] = NWBonjourPeerBrowser.defaultServiceTypes,
        timeoutSeconds: TimeInterval = 3.0
    ) -> [DiscoveredPeer] {
        #if canImport(Network)
        let boundedTimeout = max(0.2, min(timeoutSeconds, 10.0))
        final class ResultsBox: @unchecked Sendable {
            let lock = NSLock()
            var peersByKey: [String: DiscoveredPeer] = [:]

            func record(name: String, serviceType: String, domain: String) {
                let sanitized = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !sanitized.isEmpty else { return }
                let hostBase = sanitized
                    .lowercased()
                    .replacingOccurrences(of: " ", with: "-")
                    .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
                guard !hostBase.isEmpty else { return }
                let fqdn = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let host = fqdn.isEmpty ? "\(hostBase).local" : "\(hostBase).\(fqdn)"
                let key = host.lowercased()
                lock.withLock {
                    if let existing = peersByKey[key] {
                        let mergedServices = Array(Set(existing.services + [serviceType])).sorted()
                        peersByKey[key] = DiscoveredPeer(
                            id: existing.id,
                            displayName: existing.displayName,
                            host: existing.host,
                            hostName: existing.hostName,
                            user: existing.user,
                            port: existing.port,
                            proxyJump: existing.proxyJump,
                            osHint: existing.osHint,
                            source: existing.source,
                            services: mergedServices,
                            online: true
                        )
                    } else {
                        peersByKey[key] = DiscoveredPeer(
                            id: "bonjour:\(key)",
                            displayName: sanitized,
                            host: host,
                            hostName: host,
                            source: .bonjour,
                            services: [serviceType],
                            online: true
                        )
                    }
                }
            }

            func snapshot() -> [DiscoveredPeer] {
                lock.withLock {
                    peersByKey.values.sorted { $0.host < $1.host }
                }
            }
        }

        let box = ResultsBox()
        let queue = DispatchQueue(label: "com.lixiaolai.faber.bonjour-discovery")
        var browsers: [NWBrowser] = []

        for serviceType in serviceTypes {
            let params = NWParameters()
            params.includePeerToPeer = false
            let browser = NWBrowser(for: .bonjour(type: serviceType, domain: "local."), using: params)
            browser.browseResultsChangedHandler = { results, _ in
                for result in results {
                    if case .service(let name, let type, let domain, _) = result.endpoint {
                        box.record(name: name, serviceType: type, domain: domain)
                    }
                }
            }
            browsers.append(browser)
            browser.start(queue: queue)
        }

        let deadline = DispatchTime.now() + boundedTimeout
        let waiter = DispatchSemaphore(value: 0)
        _ = waiter.wait(timeout: deadline)

        for browser in browsers {
            browser.cancel()
        }
        return box.snapshot()
        #else
        return []
        #endif
    }
}
