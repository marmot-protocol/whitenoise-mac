import Foundation
import Network
import Testing

@testable import whitenoise_mac

struct HostNetworkRouteTests {
    private func status(
        _ endpoint: String = "192.168.1.20:9050",
        authenticated: Bool = false,
        torEgress: Bool
    ) -> HostNetworkRoute.Status {
        .init(proxied: true, endpoint: endpoint, authenticated: authenticated, torEgress: torEgress)
    }

    private func decide(_ status: HostNetworkRoute.Status?) -> HostNetworkRoute.Decision {
        HostNetworkRoute.decision(for: status, token: "0123456789abcdef")
    }

    @Test func offGoesDirect() {
        #expect(decide(.init(proxied: false, endpoint: nil, authenticated: false, torEgress: false)) == .direct)
    }

    @Test func nothingInstalledYetRefuses() {
        #expect(decide(nil) == .refuse(.noRouteYet))
    }

    @Test(arguments: [false, true])
    func torGetsAMadeUpLoginOfItsOwn(userHasLogin: Bool) throws {
        let decision = decide(status(authenticated: userHasLogin, torEgress: true))
        let proxy = try #require(try HostNetworkRoute.proxy(for: decision))

        #expect(proxy.host == "192.168.1.20" && proxy.port == 9050 && proxy.resolvesNames)
        #expect(proxy.username == "wn-peer-0123456789ab" && proxy.password == "0123456789abcdef")
    }

    @Test func anotherProxyWithoutALoginIsUsedWithLocalLookups() {
        #expect(
            decide(status("[fd00::20]:1080", torEgress: false))
                == .proxy(.init(host: "fd00::20", port: 1080, username: nil, password: nil, resolvesNames: false)))
    }

    @Test func anotherProxyWithALoginRefusesRatherThanKeepASecondCopy() {
        #expect(decide(status(authenticated: true, torEgress: false)) == .refuse(.unavailableWithThisProxy))
    }

    @Test(arguments: ["relay.example:9050", "192.168.1.20", "192.168.1.20:0", "[fd00::20]9050", ""])
    func anEndpointItCantReadRefuses(endpoint: String) {
        #expect(decide(status(endpoint, torEgress: true)) == .refuse(.unavailableWithThisProxy))
    }

    @Test func onionNamesAreRecognizedInAnySpelling() {
        #expect(HostNetworkRoute.isOnionName("abc.ONION."))
        #expect(HostNetworkRoute.isOnionName("onion"))
        #expect(!HostNetworkRoute.isOnionName("onion.example.com"))
    }

    @Test func aRefusedRouteThrowsAndNeverConfiguresDirect() {
        let configuration = URLSessionConfiguration.ephemeral

        #expect(throws: HostNetworkRoute.RouteError.unavailableWithThisProxy) {
            try HostNetworkRoute.apply(.refuse(.unavailableWithThisProxy), to: configuration)
        }
        #expect(configuration.proxyConfigurations.isEmpty)
        #expect(throws: HostNetworkRoute.RouteError.noRouteYet) {
            _ = try HostNetworkRoute.session(
                for: URL(string: "https://example.com")!, decision: .refuse(.noRouteYet))
        }
    }

    @Test func aProxiedRouteConfiguresTheSessionWithoutFailover() throws {
        let configuration = URLSessionConfiguration.ephemeral
        let proxy = HostNetworkRoute.Proxy(
            host: "192.168.1.20", port: 9050, username: nil, password: nil, resolvesNames: true)

        try HostNetworkRoute.apply(.proxy(proxy), to: configuration)

        let applied = try #require(configuration.proxyConfigurations.first)
        #expect(configuration.proxyConfigurations.count == 1)
        #expect(!applied.allowFailover)
    }

    @Test func anOnionHostNeedsTor() throws {
        let onion = try #require(URL(string: "https://abcdef.onion/.well-known/nostr.json"))
        let tor = HostNetworkRoute.Proxy(
            host: "192.168.1.20", port: 9050, username: "a", password: "b", resolvesNames: true)
        let socks = HostNetworkRoute.Proxy(
            host: "192.168.1.30", port: 1080, username: nil, password: nil, resolvesNames: false)

        for decision in [HostNetworkRoute.Decision.direct, .proxy(socks)] {
            #expect(throws: URLError.self) { _ = try HostNetworkRoute.session(for: onion, decision: decision) }
            #expect(NIP05RedirectPolicy.isOnionWithoutTor(onion, decision: decision))
        }
        let session = try HostNetworkRoute.session(for: onion, decision: .proxy(tor))
        session.invalidateAndCancel()
        #expect(!NIP05RedirectPolicy.isOnionWithoutTor(onion, decision: .proxy(tor)))
    }

    @Test func refusalsReadAsSentences() {
        #expect(
            UserFacingError.message(for: HostNetworkRoute.RouteError.unavailableWithThisProxy)
                == "This isn’t available while White Noise uses a proxy with a login.")
        #expect(
            UserFacingError.message(for: HostNetworkRoute.RouteError.noRouteYet)
                == "This isn’t available until White Noise connects.")
    }
}

@Suite(.timeLimit(.minutes(1)))
struct RemoteMediaTransportRouteTests {
    private static let tor = HostNetworkRoute.Proxy(
        host: "192.168.1.20", port: 9050, username: "wn-peer-x", password: "x", resolvesNames: true)
    private static let socks = HostNetworkRoute.Proxy(
        host: "192.168.1.30", port: 1080, username: nil, password: nil, resolvesNames: false)

    private static func url(_ raw: String) throws -> URL {
        try #require(URL(string: raw))
    }

    @Test func torDialsTheOriginNameThroughTorAndLooksNothingUp() async throws {
        let harness = RemoteMediaFakeHarness(route: { .proxy(Self.tor) })

        let result = try await harness.transport.fetch(try Self.url("https://cdn.example.com/a.png"))

        #expect(result.head.statusCode == 200)
        #expect(harness.network.resolveCalls.isEmpty)
        let connection = try #require(harness.network.connections.first)
        #expect(harness.network.connections.count == 1)
        #expect(
            connection.dial
                == .proxied(
                    RemoteMediaProxiedEndpoint(
                        origin: .name("cdn.example.com"), port: 443, tlsServerName: "cdn.example.com",
                        proxy: Self.tor)))
    }

    @Test func anotherProxyGetsTheCheckedAddress() async throws {
        let harness = RemoteMediaFakeHarness(route: { .proxy(Self.socks) })
        harness.network.setDNS("cdn.example.com", .answer(.addresses(["93.184.216.34"])))

        _ = try await harness.transport.fetch(try Self.url("https://cdn.example.com/a.png"))

        #expect(harness.network.resolveCalls == ["cdn.example.com"])
        let connection = try #require(harness.network.connections.first)
        #expect(connection.endpoint.proxy == Self.socks)
        #expect(connection.endpoint.tlsServerName == "cdn.example.com")
    }

    @Test func aPrivateAnswerStillFailsUnderAnotherProxy() async throws {
        let harness = RemoteMediaFakeHarness(route: { .proxy(Self.socks) })
        harness.network.setDNS("cdn.example.com", .answer(.addresses(["192.168.1.5"])))

        let outcome = await harness.startFetch(try Self.url("https://cdn.example.com/a.png")).value

        #expect(outcome.transportError == .unsafeResolution)
        #expect(harness.network.connections.isEmpty)
    }

    @Test(arguments: [HostNetworkRoute.RouteError.unavailableWithThisProxy, .noRouteYet])
    func aRefusedRouteNeverLooksUpOrConnects(reason: HostNetworkRoute.RouteError) async throws {
        let harness = RemoteMediaFakeHarness(route: { .refuse(reason) })

        let outcome = await harness.startFetch(try Self.url("https://cdn.example.com/a.png")).value

        #expect(outcome.transportError == .routeRefused)
        #expect(harness.network.resolveCalls.isEmpty)
        #expect(harness.network.connections.isEmpty)
    }

    @Test(arguments: [HostNetworkRoute.Decision.direct, .proxy(RemoteMediaTransportRouteTests.socks)])
    func anOnionNameIsNeverLookedUpOutsideTor(route: HostNetworkRoute.Decision) async throws {
        let harness = RemoteMediaFakeHarness(route: { route })

        let outcome = await harness.startFetch(try Self.url("https://abcdef.onion/a.png")).value

        #expect(outcome.transportError == .disallowedURL)
        #expect(harness.network.resolveCalls.isEmpty)
        #expect(harness.network.connections.isEmpty)
    }

    @Test func aRedirectUnderTorStaysOnTor() async throws {
        let harness = RemoteMediaFakeHarness(route: { .proxy(Self.tor) })
        harness.network.respondThroughTor { endpoint in
            endpoint.origin == .name("a.example")
                ? .serving(FakeHTTP.response(status: 302, headers: [("Location", "https://b.example/x.png")]))
                : .serving(FakeHTTP.response(body: Data("ok".utf8)))
        }

        let result = try await harness.transport.fetch(try Self.url("https://a.example/x.png"))

        #expect(result.url.host == "b.example")
        #expect(harness.network.resolveCalls.isEmpty)
        #expect(harness.network.connections.map(\.dial).allSatisfy { if case .proxied = $0 { true } else { false } })
    }
}

struct RoutedRelayHostProbeTests {
    private final class CountingProbe: RelayHostReachabilityProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var calls: Int { lock.withLock { count } }

        func canReachAnyHost(_ endpoints: [RelayHostEndpoint]) async -> Bool {
            lock.withLock { count += 1 }
            return false
        }
    }

    @Test func aDirectRouteProbesTheRelays() async {
        let base = CountingProbe()
        let probe = RoutedRelayHostProbe(base: base, probesDirectly: { true })

        #expect(await probe.canReachAnyHost(RelayHostEndpoint.endpoints(from: MarmotClient.seedRelays)) == false)
        #expect(base.calls == 1)
    }

    @Test func otherwiseNoRelaySeesThisMacAndTheInterfaceAnswers() async {
        let base = CountingProbe()
        let probe = RoutedRelayHostProbe(base: base, probesDirectly: { false })

        #expect(await probe.canReachAnyHost(RelayHostEndpoint.endpoints(from: MarmotClient.seedRelays)))
        #expect(base.calls == 0)
    }
}
