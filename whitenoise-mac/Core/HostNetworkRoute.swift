import Foundation
import MarmotKit
import Network
import Synchronization

/// How the app's own requests (remote images, link previews, GIF and image search, NIP-05)
/// go out under the proxy setting MarmotKit routes by in this process. MarmotKit's own
/// traffic never comes through here.
///
/// - Off: direct.
/// - Tor: through the same SOCKS port, with a made-up login of their own so Tor gives them
///   circuits apart from MarmotKit's. Tor accepts any login. Names resolve through Tor.
/// - Another SOCKS5 proxy without a login: through it. Remote media dials addresses this
///   network's DNS looked up and the app checked, as MarmotKit does. The URLSession requests
///   (NIP-05, Openverse) hand the name to the proxy instead, so nothing is looked up locally;
///   a proxy that takes only numeric destinations can't serve those two.
/// - Another SOCKS5 proxy with a login: refused. MDK seals that login and never returns it,
///   and White Noise keeps no second copy.
/// - Nothing installed yet: refused, since no route has been chosen.
nonisolated enum HostNetworkRoute {
    struct Proxy: Sendable, Equatable {
        let host: String
        let port: UInt16
        let username: String?
        let password: String?
        /// Tor: the proxy resolves names, so none are looked up locally.
        let resolvesNames: Bool
    }

    enum Decision: Sendable, Equatable {
        case direct
        case proxy(Proxy)
        case refuse(RouteError)
    }

    /// Why a request didn't go out.
    enum RouteError: Error, Equatable, Sendable {
        /// The proxy in use has a login the app can't use for its own requests.
        case unavailableWithThisProxy
        /// No route is chosen in this process yet.
        case noRouteYet
    }

    /// The policy MDK routes by, as far as the app's requests need it.
    struct Status: Sendable, Equatable {
        let proxied: Bool
        let endpoint: String?
        let authenticated: Bool
        let torEgress: Bool
    }

    /// The decision for the policy MDK routes by now.
    static func current() -> Decision {
        decision(for: liveStatus())
    }

    /// Whether anything but a direct route is in force, or none is chosen yet. Sparkle and the
    /// relay probe connect on their own and can't follow a proxy, so they stay off then.
    static func keepsDirectConnectionsOff() -> Bool {
        current() != .direct
    }

    /// Cached once a policy is installed: it never changes for the life of the process.
    /// `nil` is never cached.
    private static func liveStatus() -> Status? {
        if let cached = cached.withLock({ $0 }) { return cached }
        guard let ffi = try? networkStatus() else { return nil }
        let status = Status(
            proxied: ffi.mode == .required,
            endpoint: ffi.proxyEndpoint,
            authenticated: ffi.authenticated,
            torEgress: ffi.torEgress
        )
        cached.withLock { $0 = status }
        return status
    }

    private static let cached = Mutex<Status?>(nil)

    static func decision(for status: Status?, token: String = processToken) -> Decision {
        guard let status else { return .refuse(.noRouteYet) }
        guard status.proxied else { return .direct }
        guard let endpoint = status.endpoint, let (host, port) = parseEndpoint(endpoint) else {
            return .refuse(.unavailableWithThisProxy)
        }
        if status.torEgress {
            return .proxy(
                Proxy(
                    host: host, port: port,
                    username: "wn-peer-\(token.prefix(12))", password: token,
                    resolvesNames: true
                ))
        }
        guard !status.authenticated else { return .refuse(.unavailableWithThisProxy) }
        return .proxy(Proxy(host: host, port: port, username: nil, password: nil, resolvesNames: false))
    }

    /// Throws when the decision is to refuse, else returns the proxy or `nil`.
    static func proxy(for decision: Decision) throws -> Proxy? {
        switch decision {
        case .direct: return nil
        case .proxy(let proxy): return proxy
        case .refuse(let reason): throw reason
        }
    }

    /// `ip:port` or `[ipv6]:port`, as MDK reports the endpoint.
    static func parseEndpoint(_ endpoint: String) -> (String, UInt16)? {
        let host: Substring
        let portText: Substring
        if endpoint.hasPrefix("[") {
            guard let close = endpoint.firstIndex(of: "]"),
                endpoint[endpoint.index(after: close)...].hasPrefix(":")
            else { return nil }
            host = endpoint[endpoint.index(after: endpoint.startIndex)..<close]
            portText = endpoint[endpoint.index(close, offsetBy: 2)...]
            guard IPv6Address(String(host)) != nil else { return nil }
        } else {
            let parts = endpoint.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, IPv4Address(String(parts[0])) != nil else { return nil }
            host = parts[0]
            portText = parts[1]
        }
        guard let port = UInt16(portText), port != 0 else { return nil }
        return (String(host), port)
    }

    /// `.onion` and any name under it. Only Tor can look one up; asking any other resolver
    /// tells it which hidden service is about to be visited.
    static func isOnionName(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return name == "onion" || name.hasSuffix(".onion")
    }

    /// One random token per process: the app's own requests get new circuits each launch.
    static let processToken: String = {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return status == errSecSuccess
            ? bytes.map { String(format: "%02x", $0) }.joined()
            : UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }()
}

nonisolated extension HostNetworkRoute.Proxy {
    /// A SOCKS5 hop that never falls back to a direct connection. With a hostname target the
    /// proxy resolves the name.
    nonisolated var configuration: ProxyConfiguration {
        var configuration = ProxyConfiguration(
            socksv5Proxy: .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any)
        )
        configuration.allowFailover = false
        if let username, let password {
            configuration.applyCredential(username: username, password: password)
        }
        return configuration
    }
}

nonisolated extension HostNetworkRoute {
    /// Routes a URLSession the same way; throws instead of letting a refused request go out
    /// directly.
    static func apply(_ decision: Decision, to configuration: URLSessionConfiguration) throws {
        if let proxy = try proxy(for: decision) {
            configuration.proxyConfigurations = [proxy.configuration]
        }
    }

    /// An ephemeral session on the route in force, or a throw when it refuses. Without Tor an
    /// onion host fails before anything looks it up.
    static func session(
        for url: URL,
        decision: Decision = current(),
        configure: (URLSessionConfiguration) -> Void = { _ in },
        delegate: (any URLSessionDelegate)? = nil
    ) throws -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configure(configuration)
        try apply(decision, to: configuration)
        if let host = url.host, isOnionName(host), try proxy(for: decision)?.resolvesNames != true {
            throw URLError(.cannotFindHost)
        }
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}

nonisolated extension NWParameters {
    /// Sends this connection through `proxy` as a SOCKS5 tunnel to the connection's endpoint.
    /// No failover to direct.
    nonisolated func setSOCKSProxy(_ proxy: HostNetworkRoute.Proxy) {
        let privacy = NWParameters.PrivacyContext(description: "White Noise proxy")
        privacy.proxyConfigurations = [proxy.configuration]
        setPrivacyContext(privacy)
    }
}
