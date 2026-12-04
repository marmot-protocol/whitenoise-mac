//
//  RemoteMediaTransportTests.swift
//  whitenoise-macTests
//
//  `RemoteMediaTransport` driven entirely by fakes: virtual time, a holdable resolver, and
//  scripted connections. Every race is sequenced explicitly — no test sleeps, polls a real
//  clock, resolves a name, or opens a socket.
//

import Foundation
import Network
import Testing

@testable import whitenoise_mac

@Suite struct RemoteMediaCompletionGateTests {
    private static func waitOnGate(
        _ gate: RemoteMediaCompletionGate<Int>,
        start: () -> Void
    ) async -> Result<Int, RemoteMediaTransportError> {
        do {
            let value = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Int, any Error>) in
                if gate.install(continuation) {
                    start()
                }
            }
            return .success(value)
        } catch let error as RemoteMediaTransportError {
            return .failure(error)
        } catch {
            Issue.record("unexpected error \(error)")
            return .failure(.malformedResponse)
        }
    }

    /// A timeout or cancellation that lands before the waiter installs is delivered on install,
    /// and the operation is never started.
    @Test func outcomeRecordedBeforeInstallIsDeliveredWithoutStarting() async {
        let gate = RemoteMediaCompletionGate<Int>()
        #expect(gate.complete(.failure(RemoteMediaTransportError.deadlineExceeded)))
        #expect(!gate.complete(.success(1)))

        var started = false
        let result = await Self.waitOnGate(gate) { started = true }

        #expect(result == .failure(.deadlineExceeded))
        #expect(!started)
    }

    @Test func firstCompletionAfterInstallWinsAndLaterOnesAreDropped() async {
        let gate = RemoteMediaCompletionGate<Int>()

        let result = await Self.waitOnGate(gate) {
            #expect(gate.complete(.success(7)))
            #expect(!gate.complete(.failure(RemoteMediaTransportError.cancelled)))
        }

        #expect(result == .success(7))
        #expect(!gate.complete(.success(8)))
    }
}

/// The Network.framework adapter's pure configuration. Nothing here starts a connection.
@Suite struct NetworkRemoteMediaConnectionFactoryTests {
    @Test func endpointHostsAreBuiltFromTypedAddressBytes() throws {
        let v4 = try #require(RemoteMediaAddress(ipv4: [8, 8, 8, 8]))
        let mapped = try #require(RemoteMediaAddress(canonical: "::ffff:8.8.8.8"))
        let v6 = try #require(RemoteMediaAddress(canonical: "2606:4700:4700::1111"))

        let expectedV4 = NWEndpoint.Host.ipv4(try #require(IPv4Address("8.8.8.8")))
        #expect(NetworkRemoteMediaConnectionFactory.host(for: v4) == expectedV4)
        #expect(NetworkRemoteMediaConnectionFactory.host(for: mapped) == expectedV4)
        #expect(
            NetworkRemoteMediaConnectionFactory.host(for: v6)
                == .ipv6(try #require(IPv6Address("2606:4700:4700::1111"))))
    }

    /// The user's system proxy must still carry peer-controlled fetches, as it did under
    /// `URLSession`; going direct would expose their address to a peer-chosen host.
    @Test func parametersHonorSystemProxiesOverTLSAndTCP() throws {
        for name in ["cdn.example.com", nil] as [String?] {
            let parameters = NetworkRemoteMediaConnectionFactory.parameters(tlsServerName: name)
            #expect(!parameters.preferNoProxies)
            let tcp = try #require(parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)
            #expect(tcp.connectionTimeout == Int(RemoteImageURLPolicy.downloadStallTimeout))
            #expect(parameters.defaultProtocolStack.applicationProtocols.first is NWProtocolTLS.Options)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct RemoteMediaTransportTests {
    private static let publicV4 = "93.184.216.34"
    private static let publicV4Bytes: [UInt8] = [93, 184, 216, 34]

    private static func url(_ raw: String) throws -> URL {
        try #require(URL(string: raw))
    }

    // MARK: Pinning

    @Test func hostnameOriginDialsTheAdmittedAddressWithTheOriginalTLSNameHostAndPort() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("cdn.example.com", .answer(.addresses([Self.publicV4])))
        harness.network.respond { _, _ in .serving(FakeHTTP.response(body: Data("pixel".utf8))) }

        let result = try await harness.transport.fetch(try Self.url("https://cdn.example.com:8443/a.png?s=1"))

        #expect(result.body == Data("pixel".utf8))
        #expect(result.head.statusCode == 200)
        #expect(harness.network.resolveCalls == ["cdn.example.com"])
        let connection = try #require(harness.network.connections.first)
        #expect(harness.network.connections.count == 1)
        #expect(
            connection.endpoint
                == RemoteMediaEndpoint(
                    address: try #require(RemoteMediaAddress(ipv4: Self.publicV4Bytes)),
                    port: 8443,
                    tlsServerName: "cdn.example.com"
                )
        )
        #expect(connection.sentText.hasPrefix("GET /a.png?s=1 HTTP/1.1\r\nHost: cdn.example.com:8443\r\n"))
        #expect(!connection.sentText.lowercased().contains("cookie"))
        #expect(!connection.sentText.lowercased().contains("authorization"))
        #expect(!connection.sentText.lowercased().contains("referer"))
        #expect(connection.cancelCount >= 1)
        #expect(harness.slots.inUseCount == 0)
    }

    @Test func literalOriginBypassesDNSAndKeepsTheLiteralForTLS() async throws {
        let harness = RemoteMediaFakeHarness()

        _ = try await harness.transport.fetch(try Self.url("https://[2606:4700:4700::1111]/x.png"))

        #expect(harness.network.resolveCalls.isEmpty)
        let connection = try #require(harness.network.connections.first)
        #expect(connection.endpoint.address.family == .ipv6)
        #expect(connection.endpoint.port == 443)
        #expect(connection.endpoint.tlsServerName == nil)
        #expect(connection.sentText.contains("\r\nHost: [2606:4700:4700::1111]\r\n"))
    }

    @Test func disallowedOriginIsRefusedBeforeAnyResolutionOrConnection() async throws {
        let harness = RemoteMediaFakeHarness()

        let refused = [
            "https://10.0.0.1/x", "https://localhost/x", "http://cdn.example.com/x", "https://a@cdn.example.com/x",
        ]
        for raw in refused {
            let outcome = await RemoteMediaFakeHarness.outcome { try await harness.transport.fetch(try Self.url(raw)) }
            #expect(outcome.transportError == .disallowedURL, "\(raw)")
        }
        #expect(harness.network.resolveCalls.isEmpty)
        #expect(harness.network.connections.isEmpty)
    }

    @Test(arguments: [["10.0.0.7", "93.184.216.34"], ["93.184.216.34", "10.0.0.7"]])
    func mixedAnswerSetNeverConnects(answers: [String]) async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("rebind.example", .answer(.addresses(answers)))

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://rebind.example/x.png"))
        }

        #expect(outcome.transportError == .unsafeResolution)
        #expect(harness.network.connections.isEmpty)
        #expect(harness.slots.inUseCount == 0)
    }

    // MARK: DNS bounds

    @Test func deadlineDuringDNSReturnsPromptlyAndTheLateAnswerNeverConnects() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("slow.example", .hold)

        let fetch = harness.startFetch(try Self.url("https://slow.example/x.png"))
        await harness.wait { harness.network.heldResolutionCount == 1 }
        #expect(harness.slots.inUseCount == 1)

        harness.clock.advance(by: .seconds(59))
        #expect(harness.network.heldResolutionCount == 1)
        harness.clock.advance(by: .seconds(1))

        // Returns while getaddrinfo is still "blocked" — nobody waits for the worker.
        #expect(await fetch.value.transportError == .deadlineExceeded)
        #expect(harness.slots.inUseCount == 1)

        harness.network.completeHeldResolution(with: .addresses([Self.publicV4]))
        #expect(harness.slots.inUseCount == 0)
        #expect(harness.network.connections.isEmpty)
    }

    @Test func cancellationDuringDNSReturnsPromptlyAndTheSlotIsHeldUntilTheWorkerReturns() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("slow.example", .hold)

        let fetch = harness.startFetch(try Self.url("https://slow.example/x.png"))
        await harness.wait { harness.network.heldResolutionCount == 1 }
        fetch.cancel()

        #expect(await fetch.value.transportError == .cancelled)
        #expect(harness.slots.inUseCount == 1)
        #expect(harness.clock.pendingTimerCount == 0)

        harness.network.completeHeldResolution(with: .addresses([Self.publicV4]))
        #expect(harness.slots.inUseCount == 0)
        #expect(harness.network.connections.isEmpty)
    }

    @Test func preCancelledFetchNeverResolvesOrClaimsASlot() async throws {
        let harness = RemoteMediaFakeHarness()
        let url = try Self.url("https://cdn.example.com/x.png")
        let transport = harness.transport

        let outcome = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await RemoteMediaFakeHarness.outcome { try await transport.fetch(url) }
        }.value

        #expect(outcome.transportError == .cancelled)
        #expect(harness.network.resolveCalls.isEmpty)
        #expect(harness.network.connections.isEmpty)
        #expect(harness.slots.inUseCount == 0)
    }

    @Test func cancelledQueuedDNSDoesNotStartAnotherWorker() async throws {
        let harness = RemoteMediaFakeHarness()
        let limit = RemoteMediaDNSSlots.maximumConcurrentResolutions
        var fetches: [Task<Result<RemoteMediaFetchResult, RemoteMediaTransportError>, Never>] = []
        for index in 0..<limit {
            harness.network.setDNS("slow\(index).example", .hold)
            fetches.append(harness.startFetch(try Self.url("https://slow\(index).example/x.png")))
        }
        await harness.wait { harness.network.heldResolutionCount == limit }

        let queued = harness.startFetch(try Self.url("https://another.example/x.png"))
        queued.cancel()
        #expect(await queued.value.transportError == .cancelled)
        #expect(harness.slots.queuedCount == 0)
        #expect(harness.network.resolveCalls.count == limit)

        // Abandoned callers do not give their slots back; only returning workers do.
        fetches.forEach { $0.cancel() }
        for fetch in fetches {
            #expect(await fetch.value.transportError == .cancelled)
        }
        #expect(harness.slots.inUseCount == limit)
        for _ in 0..<limit {
            harness.network.completeHeldResolution(with: .addresses([Self.publicV4]))
        }
        #expect(harness.slots.inUseCount == 0)
        #expect(harness.network.connections.isEmpty)
    }

    @Test func dnsBurstWaitsInBoundedFIFOWithoutStartingExtraWorkers() async throws {
        let slots = RemoteMediaDNSSlots(limit: 1)
        #expect(slots.request { _ in } == nil)  // admitted at once, so no queue ticket
        // Tickets and callbacks are observed through a lock-protected existing completion gate.
        var gates: [RemoteMediaCompletionGate<Bool>] = []
        var tickets: [UUID] = []
        for _ in 0..<RemoteMediaDNSSlots.maximumQueuedResolutions {
            let gate = RemoteMediaCompletionGate<Bool>()
            gates.append(gate)
            if let ticket = slots.request({ admitted in gate.complete(.success(admitted)) }) {
                tickets.append(ticket)
            }
        }
        #expect(tickets.count == RemoteMediaDNSSlots.maximumQueuedResolutions)
        #expect(slots.queuedCount == tickets.count)
        let refused = RemoteMediaCompletionGate<Bool>()
        #expect(slots.request({ admitted in refused.complete(.success(admitted)) }) == nil)
        #expect(!refused.isPending)
        let wasAdmitted = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Bool, any Error>) in
            _ = refused.install(continuation)
        }
        #expect(!wasAdmitted)
        // Cancelled waiters are removed, and remaining callers are admitted in insertion order.
        slots.cancelWaiter(tickets[0])
        for index in 1..<gates.count {
            slots.release()
            #expect(!gates[index].isPending)
            if index + 1 < gates.count { #expect(gates[index + 1].isPending) }
            #expect(slots.inUseCount == 1)
        }
        slots.release()
        #expect(slots.inUseCount == 0)
        #expect(slots.queuedCount == 0)
        #expect(gates[0].isPending)
    }

    @Test(arguments: [
        "198.18.0.1", "198.19.255.254", "192.0.0.8", "192.0.0.170", "192.0.2.1",
        "192.88.99.2", "198.51.100.1", "203.0.113.1", "fec0::1", "feff::1",
        "100::1", "100:0:0:1::1", "2001:2::1", "2001:10::1", "3fff::1", "5f00::1",
        "::ffff:198.18.0.1", "64:ff9b::198.18.0.1", "2002:c612:1::1",
    ])
    func specialUseAddressesAreRejectedForLiteralsAndDNS(address: String) async throws {
        #expect(RemoteImageURLPolicy.isDisallowedHost(address))
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("special.example", .answer(.addresses([Self.publicV4, address])))
        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://special.example/x.png"))
        }
        #expect(outcome.transportError == .unsafeResolution)
        #expect(harness.network.connections.isEmpty)
    }

    @Test(arguments: [
        "192.0.0.9", "192.0.0.10", "192.31.196.1", "192.52.193.1", "192.175.48.1",
        "2001:1::1", "2001:1::2", "2001:1::3", "2001:3::1", "2001:4:112::1",
        "2001:20::1", "2001:30::1", "2620:4f:8000::1",
    ])
    func globalSpecialUseExceptionsRemainAdmitted(address: String) throws {
        #expect(!RemoteImageURLPolicy.isDisallowedHost(address))
        #expect(try RemoteMediaResolution.admittedAddresses(.addresses([address])).count == 1)
    }

    @Test func dnsWaitTicketCancellationBeforeInstallationRemovesQueueEntry() throws {
        let slots = RemoteMediaDNSSlots(limit: 1)
        #expect(slots.request { _ in } == nil)  // admitted at once, so no queue ticket
        let ticket = RemoteMediaDNSWaitTicket()
        ticket.cancel(slots: slots)
        let queued = try #require(slots.request { _ in Issue.record("Cancelled waiter ran") })
        ticket.install(queued, slots: slots)
        #expect(slots.queuedCount == 0)
        slots.release()
        #expect(slots.inUseCount == 0)
    }

    @Test func lateDNSAnswerCannotWinWhenDeadlineTimerDeliveryIsDelayed() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("slow.example", .hold)
        let pending = harness.startFetch(try Self.url("https://slow.example/x.png"))
        await harness.wait { harness.network.heldResolutionCount == 1 }
        harness.clock.advance(by: RemoteMediaTransport.totalDeadline, fireTimers: false)
        harness.network.completeHeldResolution(with: .addresses([Self.publicV4]))
        #expect(await pending.value.transportError == .deadlineExceeded)
        #expect(harness.network.connections.isEmpty)
        #expect(harness.clock.pendingTimerCount == 0)
    }

    @Test func lateReceiveCannotWinWhenIdleTimerDeliveryIsDelayed() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in .held }
        let pending = harness.startFetch(try Self.url("https://cdn.example.com/x.png"))
        await harness.wait { harness.network.connections.first?.hasPendingReceive == true }
        harness.clock.advance(by: RemoteMediaTransport.idleTimeout, fireTimers: false)
        try #require(harness.network.connections.first).deliver(FakeHTTP.response(body: Data("late".utf8)))
        #expect(await pending.value.transportError == .idleTimeout)
        #expect(harness.network.connections.first?.cancelCount ?? 0 > 0)
        #expect(harness.clock.pendingTimerCount == 0)
    }

    // MARK: Network bounds

    @Test func stalledReceiveTimesOutAfterTheIdleWindowAndClosesTheSocket() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in .held }

        let fetch = harness.startFetch(try Self.url("https://cdn.example.com/x.png"))
        await harness.wait { harness.network.connections.first?.hasPendingReceive == true }
        let connection = try #require(harness.network.connections.first)

        harness.clock.advance(by: .seconds(14))
        #expect(connection.cancelCount == 0)
        harness.clock.advance(by: .seconds(1))

        #expect(await fetch.value.transportError == .idleTimeout)
        #expect(connection.cancelCount >= 1)
    }

    @Test func stalledConnectTimesOutAndClosesTheSocket() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in RemoteMediaConnectionScript(start: .hold) }

        let fetch = harness.startFetch(try Self.url("https://cdn.example.com/x.png"))
        await harness.wait { harness.network.connections.first?.hasPendingStart == true }
        harness.clock.advance(by: RemoteMediaTransport.idleTimeout)

        #expect(await fetch.value.transportError == .idleTimeout)
        #expect(try #require(harness.network.connections.first).cancelCount >= 1)
    }

    /// Each byte is real progress and resets the idle window, but the drip cannot outlive the
    /// one deadline established before DNS.
    @Test func slowDripIsBoundedByTheTotalDeadline() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in .held }

        let fetch = harness.startFetch(try Self.url("https://cdn.example.com/x.png"))
        let head = Data("HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n".utf8)
        await harness.wait { harness.network.connections.first?.hasPendingReceive == true }
        let connection = try #require(harness.network.connections.first)

        connection.deliver(head)
        for step in 1...5 {
            await harness.wait { connection.hasPendingReceive && connection.receiveCount == step + 1 }
            harness.clock.advance(by: .seconds(10))
            connection.deliver(Data("x".utf8))
        }
        await harness.wait { connection.hasPendingReceive && connection.receiveCount == 7 }
        #expect(connection.cancelCount == 0)
        harness.clock.advance(by: .seconds(10))

        #expect(await fetch.value.transportError == .deadlineExceeded)
        #expect(connection.cancelCount >= 1)
    }

    @Test func cancellationDuringReceiveClosesTheSocketWithoutWaitingForIt() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in .held }

        let fetch = harness.startFetch(try Self.url("https://cdn.example.com/x.png"))
        await harness.wait { harness.network.connections.first?.hasPendingReceive == true }
        fetch.cancel()

        #expect(await fetch.value.transportError == .cancelled)
        #expect(try #require(harness.network.connections.first).cancelCount >= 1)
        #expect(harness.clock.pendingTimerCount == 0)
    }

    // MARK: Address retry

    @Test func connectFailureMovesToTheNextAdmittedAddress() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("cdn.example.com", .answer(.addresses(["93.184.216.34", "93.184.216.35"])))
        harness.network.respond { _, index in
            index == 0
                ? RemoteMediaConnectionScript(start: .fail)
                : .serving(FakeHTTP.response(body: Data("ok".utf8)))
        }

        let result = try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))

        #expect(result.body == Data("ok".utf8))
        #expect(
            harness.network.connections.map(\.endpoint.address.bytes)
                == [[93, 184, 216, 34], [93, 184, 216, 35]])
    }

    @Test func failureAfterHTTPProcessingBeganIsNotRetried() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("cdn.example.com", .answer(.addresses(["93.184.216.34", "93.184.216.35"])))
        harness.network.respond { _, _ in .serving(Data("HTTP/9 200 OK\r\n\r\n".utf8)) }

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
        }

        #expect(outcome.transportError == .malformedResponse)
        #expect(harness.network.connections.count == 1)
    }

    @Test func oversizedBodyFailsClosedOverTheWire() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("cdn.example.com", .answer(.addresses(["93.184.216.34", "93.184.216.35"])))
        let oversized = Data(count: RemoteMediaHTTPResponseParser.maximumBodyBytes + 1)
        harness.network.respond { _, _ in
            .serving(FakeHTTP.response(body: oversized))
        }

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
        }

        #expect(outcome.transportError == .bodyTooLarge)
        #expect(harness.network.connections.count == 1)
    }

    @Test func unframedBodyIsRefusedWithoutRetryingOrReturningBytes() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("cdn.example.com", .answer(.addresses(["93.184.216.34", "93.184.216.35"])))
        harness.network.respond { _, _ in
            .serving(FakeHTTP.response(body: Data("pixel".utf8), contentLength: false))
        }

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
        }

        #expect(outcome.transportError == .unsupportedFraming)
        #expect(harness.network.connections.count == 1)
    }

    @Test func nonSuccessStatusesFailWithoutReadingTheBody() async throws {
        for status in [404, 500, 206, 304] {
            let harness = RemoteMediaFakeHarness()
            harness.network.respond { _, _ in
                RemoteMediaConnectionScript(
                    chunks: [Data("HTTP/1.1 \(status) X\r\nContent-Length: 999999\r\n\r\n".utf8)],
                    end: .hold
                )
            }
            let outcome = await RemoteMediaFakeHarness.outcome {
                try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
            }
            #expect(outcome.transportError == .httpStatus(status))
            #expect(harness.network.connections.first?.receiveCount == 1)
        }
    }

    // MARK: Redirects

    @Test func redirectToAPrivateLiteralIsRefusedBeforeConnecting() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in .serving(FakeHTTP.redirect(to: "https://10.0.0.1/x.png")) }

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
        }

        #expect(outcome.transportError == .disallowedURL)
        #expect(harness.network.connections.count == 1)
    }

    @Test func redirectToCleartextIsRefused() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in .serving(FakeHTTP.redirect(status: 301, to: "http://cdn.example.com/x.png")) }

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
        }

        #expect(outcome.transportError == .disallowedURL)
        #expect(harness.network.connections.count == 1)
    }

    @Test func redirectToAHostnameResolvingPrivateIsRefusedBeforeConnecting() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("internal.example", .answer(.addresses(["10.0.0.5"])))
        harness.network.respond { _, _ in .serving(FakeHTTP.redirect(status: 307, to: "https://internal.example/x")) }

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
        }

        #expect(outcome.transportError == .unsafeResolution)
        #expect(harness.network.resolveCalls == ["cdn.example.com", "internal.example"])
        #expect(harness.network.connections.count == 1)
    }

    @Test func sameHostRedirectIsResolvedAndAdmittedAgain() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, index in
            index == 0
                ? .serving(FakeHTTP.redirect(status: 308, to: "/moved.png?v=2"))
                : .serving(FakeHTTP.response(body: Data("moved".utf8)))
        }

        let result = try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))

        #expect(result.body == Data("moved".utf8))
        #expect(result.url.absoluteString == "https://cdn.example.com/moved.png?v=2")
        #expect(harness.network.resolveCalls == ["cdn.example.com", "cdn.example.com"])
        #expect(harness.network.connections.count == 2)
        #expect(harness.network.connections[1].sentText.hasPrefix("GET /moved.png?v=2 HTTP/1.1\r\n"))
    }

    @Test func redirectChainIsCappedAtFive() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in .serving(FakeHTTP.redirect(to: "/again")) }

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
        }

        #expect(outcome.transportError == .tooManyRedirects)
        #expect(harness.network.connections.count == RemoteMediaTransport.maximumRedirects + 1)
    }

    @Test func redirectWithoutAUsableLocationFails() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in
            .serving(
                FakeHTTP.response(status: 302, reason: "Found", headers: [("Location", "/a"), ("Location", "/b")]))
        }

        let outcome = await RemoteMediaFakeHarness.outcome {
            try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))
        }

        #expect(outcome.transportError == .invalidRedirect)
    }

    /// The redirect head is acted on as soon as it arrives; its (here endless) body is never read.
    @Test func redirectClosesAfterTheHeadWithoutDrainingTheBody() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, index in
            index == 0
                ? RemoteMediaConnectionScript(
                    chunks: [Data("HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 100000000\r\n\r\n".utf8)],
                    end: .hold
                )
                : .serving(FakeHTTP.response(body: Data("next".utf8)))
        }

        let result = try await harness.transport.fetch(try Self.url("https://cdn.example.com/x.png"))

        #expect(result.body == Data("next".utf8))
        let first = harness.network.connections[0]
        #expect(first.receiveCount == 1)
        #expect(first.cancelCount >= 1)
    }

    @Test func redirectHopsShareTheDeadlineEstablishedBeforeTheFirstResolution() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("first.example", .hold)
        harness.network.respond { _, index in
            index == 0 ? .serving(FakeHTTP.redirect(to: "https://second.example/x.png")) : .held
        }

        let fetch = harness.startFetch(try Self.url("https://first.example/x.png"))
        await harness.wait { harness.network.heldResolutionCount == 1 }
        harness.clock.advance(by: .seconds(50))
        harness.network.completeHeldResolution(with: .addresses([Self.publicV4]))

        await harness.wait {
            harness.network.connections.count == 2 && harness.network.connections[1].hasPendingReceive
        }
        // The second hop has used nothing of its own idle window, but only 10s of the total.
        harness.clock.advance(by: .seconds(10))

        #expect(await fetch.value.transportError == .deadlineExceeded)
        #expect(harness.network.connections[1].cancelCount >= 1)
    }

    /// A screen of 50 avatars from one host must never exceed the per-host concurrency cap, and
    /// every queued fetch completes once earlier connections finish.
    @Test func concurrentFetchesToOneHostStayWithinTheConcurrencyCap() async throws {
        let cap = RemoteMediaFetchSlots.maximumConcurrentFetchesPerHost
        let total = 50
        let origin = RemoteMediaRequestTarget.Origin.name("cdn.example.com")
        let harness = RemoteMediaFakeHarness()
        harness.network.respond { _, _ in .held }

        let tasks = try (0..<total).map { index in
            harness.startFetch(try Self.url("https://cdn.example.com/avatar-\(index).png"))
        }

        await harness.wait {
            harness.network.connections.filter(\.hasPendingReceive).count == cap
                && harness.fetchSlots.queuedCount(for: origin) == total - cap
        }
        #expect(harness.network.connections.count == cap)
        #expect(harness.fetchSlots.inUseCount(for: origin) == cap)

        var delivered = 0
        var maxInFlight = 0
        while delivered < total {
            await harness.wait {
                harness.network.connections.count > delivered
                    && harness.network.connections[delivered].hasPendingReceive
            }
            let active = harness.network.connections.filter { $0.cancelCount == 0 }.count
            maxInFlight = max(maxInFlight, active)
            #expect(active <= cap)
            harness.network.connections[delivered].deliver(
                FakeHTTP.response(body: Data("ok-\(delivered)".utf8))
            )
            delivered += 1
        }

        var succeeded = 0
        for task in tasks {
            if case .success(let result) = await task.value, result.head.statusCode == 200 {
                succeeded += 1
            }
        }
        #expect(succeeded == total)
        #expect(maxInFlight <= cap)
        #expect(harness.fetchSlots.inUseCount(for: origin) == 0)
        #expect(harness.fetchSlots.queuedCount(for: origin) == 0)
    }

    @Test func cancellingQueuedOrActiveFetchReleasesPerHostSlotsCleanly() async throws {
        let origin = RemoteMediaRequestTarget.Origin.name("cdn.example.com")
        let harness = RemoteMediaFakeHarness(fetchSlotLimitPerHost: 2)
        harness.network.respond { _, _ in .held }

        let first = harness.startFetch(try Self.url("https://cdn.example.com/1.png"))
        await harness.wait {
            harness.network.connections.count == 1 && harness.network.connections[0].hasPendingReceive
        }
        let second = harness.startFetch(try Self.url("https://cdn.example.com/2.png"))
        await harness.wait {
            harness.network.connections.count == 2 && harness.network.connections[1].hasPendingReceive
        }

        let cancelledQueued = harness.startFetch(try Self.url("https://cdn.example.com/3.png"))
        let waiting = harness.startFetch(try Self.url("https://cdn.example.com/4.png"))
        await harness.wait { harness.fetchSlots.queuedCount(for: origin) == 2 }

        // Cancelling a queued waiter drops it from the queue without freeing an active slot.
        cancelledQueued.cancel()
        #expect(await cancelledQueued.value.transportError == .cancelled)
        #expect(harness.fetchSlots.inUseCount(for: origin) == 2)
        #expect(harness.fetchSlots.queuedCount(for: origin) == 1)

        // Cancelling an active fetch frees its slot so the remaining waiter proceeds immediately.
        first.cancel()
        #expect(await first.value.transportError == .cancelled)
        await harness.wait {
            harness.network.connections.count == 3 && harness.network.connections[2].hasPendingReceive
        }

        harness.network.connections[1].deliver(FakeHTTP.response(body: Data("two".utf8)))
        harness.network.connections[2].deliver(FakeHTTP.response(body: Data("four".utf8)))

        if case .success(let result) = await second.value {
            #expect(result.body == Data("two".utf8))
        } else {
            Issue.record("expected second fetch to succeed")
        }
        if case .success(let result) = await waiting.value {
            #expect(result.body == Data("four".utf8))
        } else {
            Issue.record("expected queued fetch to succeed after cancellation freed a slot")
        }
        #expect(harness.fetchSlots.inUseCount(for: origin) == 0)
        #expect(harness.fetchSlots.queuedCount(for: origin) == 0)
    }

    /// Waiting for a per-host slot spends no network time, so a fetch queued behind slow ones
    /// still gets its whole budget once it is granted a slot instead of timing out unconnected.
    @Test func timeQueuedForAFetchSlotDoesNotCountAgainstTheDeadline() async throws {
        let origin = RemoteMediaRequestTarget.Origin.name("cdn.example.com")
        let harness = RemoteMediaFakeHarness(fetchSlotLimitPerHost: 1)
        harness.network.setDNS("cdn.example.com", .hold)
        harness.network.respond { _, _ in .serving(FakeHTTP.response(body: Data("ok".utf8))) }

        let first = harness.startFetch(try Self.url("https://cdn.example.com/1.png"))
        await harness.wait { harness.network.heldResolutionCount == 1 }
        let queued = harness.startFetch(try Self.url("https://cdn.example.com/2.png"))
        await harness.wait { harness.fetchSlots.queuedCount(for: origin) == 1 }

        harness.clock.advance(by: .seconds(50))
        harness.network.completeHeldResolution(with: .addresses([Self.publicV4]))
        #expect(await first.value.transportError == nil)

        // The queued fetch now holds the slot; it has waited 50s but used none of its budget.
        await harness.wait { harness.network.heldResolutionCount == 1 }
        harness.clock.advance(by: .seconds(15))
        harness.network.completeHeldResolution(with: .addresses([Self.publicV4]))

        #expect(await queued.value.transportError == nil)
        #expect(harness.fetchSlots.inUseCount(for: origin) == 0)
    }

    @Test func slowHostDoesNotBlockConcurrentFetchesToAnotherHost() async throws {
        let slowOrigin = RemoteMediaRequestTarget.Origin.name("slow.example")
        let fastOrigin = RemoteMediaRequestTarget.Origin.name("fast.example")
        let harness = RemoteMediaFakeHarness(fetchSlotLimitPerHost: 2)
        harness.network.respond { endpoint, _ in
            endpoint.tlsServerName == "fast.example"
                ? .serving(FakeHTTP.response(body: Data("fast".utf8)))
                : .held
        }

        let slowTasks = try (0..<3).map { index in
            harness.startFetch(try Self.url("https://slow.example/avatar-\(index).png"))
        }
        await harness.wait {
            harness.fetchSlots.inUseCount(for: slowOrigin) == 2
                && harness.fetchSlots.queuedCount(for: slowOrigin) == 1
        }

        let fastResult = try await harness.transport.fetch(try Self.url("https://fast.example/avatar.png"))
        #expect(fastResult.body == Data("fast".utf8))
        #expect(harness.fetchSlots.inUseCount(for: fastOrigin) == 0)

        for task in slowTasks { task.cancel() }
        for task in slowTasks { _ = await task.value }
        #expect(harness.fetchSlots.inUseCount(for: slowOrigin) == 0)
        #expect(harness.fetchSlots.queuedCount(for: slowOrigin) == 0)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct RemoteImageLoaderDiagnosticsTests {
    private final class RecordedDiagnostics: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String] = []

        func append(_ entry: String) {
            lock.lock()
            entries.append(entry)
            lock.unlock()
        }

        var snapshot: [String] {
            lock.lock()
            defer { lock.unlock() }
            return entries
        }
    }

    private static func url(_ raw: String) throws -> URL {
        try #require(URL(string: raw))
    }

    /// Fake-IP DNS answers (198.18.0.0/15 and IPv6 ULA fc00::/7) remain refused by answer
    /// admission, and `RemoteImageLoader` logs a privacy-safe `unsafeResolution` reason without
    /// embedding the URL, host, or resolved IP.
    @Test(arguments: ["198.18.0.1", "198.19.255.254", "fd00::1", "fc00::42"])
    func fakeIPResolutionLogsUnsafeResolutionWithoutLeakingURLOrIPForDownload(fakeIP: String) async throws {
        let harness = RemoteMediaFakeHarness()
        let host = "avatar.secret-peer.example"
        let urlString = "https://\(host)/private/avatar.png?token=secret"
        harness.network.setDNS(host, .answer(.addresses([fakeIP])))

        let loader = RemoteImageLoader(transport: harness.transport)
        let recorded = RecordedDiagnostics()
        loader.setTransportFailureObserver { recorded.append($0) }

        let data = await loader.data(for: try Self.url(urlString))

        #expect(data == nil)
        #expect(harness.network.connections.isEmpty)
        let logs = recorded.snapshot
        #expect(logs == ["remote_media_fetch_failed operation=download reason=unsafeResolution"])
        for entry in logs {
            #expect(!entry.contains(host))
            #expect(!entry.contains(urlString))
            #expect(!entry.contains("secret"))
            #expect(!entry.contains(fakeIP))
        }
    }

    @Test func fakeIPResolutionLogsUnsafeResolutionWithoutLeakingURLOrIPForImage() async throws {
        let harness = RemoteMediaFakeHarness()
        let host = "cdn.fakeip-test.example"
        let fakeIP = "198.18.0.77"
        let urlString = "https://\(host)/group-icon.png"
        harness.network.setDNS(host, .answer(.addresses([fakeIP])))

        let loader = RemoteImageLoader(transport: harness.transport)
        let recorded = RecordedDiagnostics()
        loader.setTransportFailureObserver { recorded.append($0) }

        let image = await loader.image(for: try Self.url(urlString), maxPixelSize: 64)

        #expect(image == nil)
        #expect(harness.network.connections.isEmpty)
        #expect(recorded.snapshot == ["remote_media_fetch_failed operation=download reason=unsafeResolution"])
    }

    @Test func pageFetchLogsUnsafeResolutionAndUnsupportedFramingWithoutLeakingURLOrIP() async throws {
        let harness = RemoteMediaFakeHarness()
        let fakeIPHost = "preview-fakeip.example"
        let fakeIP = "198.18.0.42"
        harness.network.setDNS(fakeIPHost, .answer(.addresses([fakeIP])))

        let framingHost = "preview-close-delimited.example"
        harness.network.setDNS(framingHost, .answer(.addresses(["93.184.216.34"])))
        harness.network.respond { _, _ in
            .serving(Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n\r\n<html></html>".utf8))
        }

        let loader = RemoteImageLoader(transport: harness.transport)
        let recorded = RecordedDiagnostics()
        loader.setTransportFailureObserver { recorded.append($0) }

        let fakeIPResult = await loader.page(for: URLRequest(url: try Self.url("https://\(fakeIPHost)/story")))
        let framingResult = await loader.page(for: URLRequest(url: try Self.url("https://\(framingHost)/story")))

        #expect(fakeIPResult == nil)
        #expect(framingResult == nil)
        let logs = recorded.snapshot
        #expect(
            logs == [
                "remote_media_fetch_failed operation=page reason=unsafeResolution",
                "remote_media_fetch_failed operation=page reason=unsupportedFraming",
            ]
        )
        for entry in logs {
            #expect(!entry.contains(fakeIPHost))
            #expect(!entry.contains(framingHost))
            #expect(!entry.contains(fakeIP))
            #expect(!entry.contains("story"))
        }
    }

    @Test func redirectAndHTTPStatusFailuresLogPrivacySafeReasons() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("cdn.example.com", .answer(.addresses(["93.184.216.34"])))
        harness.network.respond { _, index in
            if index == 0 {
                return .serving(FakeHTTP.redirect(status: 302, to: "http://internal.secret.local/private"))
            }
            return .serving(FakeHTTP.response(status: 404, reason: "Not Found", body: Data()))
        }

        let loader = RemoteImageLoader(transport: harness.transport)
        let recorded = RecordedDiagnostics()
        loader.setTransportFailureObserver { recorded.append($0) }

        #expect(await loader.data(for: try Self.url("https://cdn.example.com/redirect")) == nil)
        #expect(await loader.data(for: try Self.url("https://cdn.example.com/missing")) == nil)

        let logs = recorded.snapshot
        #expect(
            logs == [
                "remote_media_fetch_failed operation=download reason=disallowedURL",
                "remote_media_fetch_failed operation=download reason=httpStatus(404)",
            ]
        )
        for entry in logs {
            #expect(!entry.contains("cdn.example.com"))
            #expect(!entry.contains("internal.secret.local"))
            #expect(!entry.contains("redirect"))
            #expect(!entry.contains("missing"))
        }
    }

    @Test func routineCancellationDoesNotEmitFailureDiagnostic() async throws {
        let harness = RemoteMediaFakeHarness()
        harness.network.setDNS("slow.example", .hold)

        let loader = RemoteImageLoader(transport: harness.transport)
        let recorded = RecordedDiagnostics()
        loader.setTransportFailureObserver { recorded.append($0) }

        let task = Task { await loader.data(for: try Self.url("https://slow.example/avatar.png")) }
        await harness.wait { harness.network.heldResolutionCount == 1 }
        task.cancel()

        #expect(try await task.value == nil)
        harness.network.completeHeldResolution(with: .addresses(["93.184.216.34"]))
        #expect(recorded.snapshot.isEmpty)
    }

    @Test func everyTransportErrorMapsToExpectedDiagnosticReason() {
        let cases: [(RemoteMediaTransportError, String)] = [
            (.disallowedURL, "disallowedURL"),
            (.invalidRequest, "invalidRequest"),
            (.dnsUnavailable, "dnsUnavailable"),
            (.resolutionFailed, "resolutionFailed"),
            (.malformedResolution, "malformedResolution"),
            (.tooManyAnswers, "tooManyAnswers"),
            (.unsafeResolution, "unsafeResolution"),
            (.connectionFailed, "connectionFailed"),
            (.idleTimeout, "idleTimeout"),
            (.deadlineExceeded, "deadlineExceeded"),
            (.cancelled, "cancelled"),
            (.httpStatus(503), "httpStatus(503)"),
            (.tooManyRedirects, "tooManyRedirects"),
            (.invalidRedirect, "invalidRedirect"),
            (.malformedResponse, "malformedResponse"),
            (.headersTooLarge, "headersTooLarge"),
            (.framingTooLarge, "framingTooLarge"),
            (.bodyTooLarge, "bodyTooLarge"),
            (.prematureEOF, "prematureEOF"),
            (.ambiguousFraming, "ambiguousFraming"),
            (.unsupportedFraming, "unsupportedFraming"),
            (.unsupportedContentEncoding, "unsupportedContentEncoding"),
            (.unsupportedUpgrade, "unsupportedUpgrade"),
        ]
        for (error, expected) in cases {
            #expect(error.diagnosticReason == expected)
        }
    }
}
