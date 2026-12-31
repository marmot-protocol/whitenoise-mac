import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing
import os

@testable import whitenoise_mac

@MainActor
struct ExplicitNIP05LookupTests: WorkspaceTestSupport {
    private nonisolated final class RecordingNIP05Resolver: NIP05Resolving, @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock<[String]>(initialState: [])
        private let accountReferences: [String: String]
        private let gate: AsyncFfiGate?

        init(accountReferences: [String: String], gate: AsyncFfiGate? = nil) {
            self.accountReferences = accountReferences
            self.gate = gate
        }

        var queriedIdentifiers: [String] {
            lock.withLock { $0 }
        }

        func accountReference(for rawIdentifier: String) async throws -> String {
            lock.withLock { $0.append(rawIdentifier) }
            if let gate {
                await gate.passIfArmed()
            }
            guard let parsed = NIP05Identifier(rawIdentifier) else {
                throw NIP05ResolutionError.invalidIdentifier
            }
            guard let ref = accountReferences[parsed.canonicalAddress] else {
                throw NIP05ResolutionError.notFound
            }
            return ref
        }
    }

    @Test func explicitLookupParsesBareDomainsAndNameAtDomainAddresses() {
        let bare = NIP05Identifier.explicitLookup(for: "example.com")
        #expect(bare?.isBareDomain == true)
        #expect(bare?.identifier.name == "_")
        #expect(bare?.identifier.domain == "example.com")
        #expect(bare?.identifier.canonicalAddress == "_@example.com")
        #expect(bare?.displayAddress == "example.com")

        let upperTrailing = NIP05Identifier.explicitLookup(for: "  EXAMPLE.COM.  ")
        #expect(upperTrailing?.isBareDomain == true)
        #expect(upperTrailing?.identifier.canonicalAddress == "_@example.com")
        #expect(upperTrailing?.displayAddress == "example.com")

        let idn = NIP05Identifier.explicitLookup(for: "münchen.de")
        #expect(idn?.isBareDomain == true)
        #expect(idn?.identifier.canonicalAddress == "_@xn--mnchen-3ya.de")

        let cyrillicTLD = NIP05Identifier.explicitLookup(for: "example.рф")
        #expect(cyrillicTLD?.isBareDomain == true)
        #expect(cyrillicTLD?.identifier.domain == "example.xn--p1ai")

        let named = NIP05Identifier.explicitLookup(for: "Alice@Example.COM")
        #expect(named?.isBareDomain == false)
        #expect(named?.identifier.canonicalAddress == "alice@example.com")
        #expect(named?.displayAddress == "alice@example.com")

        let explicitRoot = NIP05Identifier.explicitLookup(for: "_@example.com")
        #expect(explicitRoot?.isBareDomain == false)
        #expect(explicitRoot?.identifier.canonicalAddress == "_@example.com")
        #expect(explicitRoot?.displayAddress == "_@example.com")
    }

    @Test func explicitLookupRejectsInvalidDomainsSchemesPortsPathsLocalhostIPsAndNostrRefs() {
        let rejected = [
            "",
            "   ",
            "example",
            "localhost",
            "sub.localhost",
            "printer.local",
            "127.0.0.1",
            "1.1.1.1",
            "192.168.1.1",
            "alice@1.1.1.1",
            "alice@127.0.0.1",
            "[::1]",
            "::1",
            "1.2",
            "example.123",
            "example.com:8443",
            "https://example.com",
            "http://example.com",
            "example.com/alice",
            "example.com?name=_",
            "example.com#top",
            "foo..bar.com",
            "-example.com",
            "example.com..",
            "npub1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq5h568y",
            "nostr:npub1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq5h568y",
            "nprofile1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq",
            "marmot://profile/abc",
            String(repeating: "a", count: 64),
            "npub1embedded@example.com",
        ]
        for input in rejected {
            #expect(NIP05Identifier.explicitLookup(for: input) == nil, "expected rejection for '\(input)'")
        }
    }

    @Test func typingBareDomainOrNip05TriggersZeroOutboundRequestsAndPreservesLocalSearch() async throws {
        let account = desktopAccount()
        let bobHex = String(repeating: "2", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [account])
        let resolver = RecordingNIP05Resolver(accountReferences: [
            "_@example.com": bobHex,
            "alice@example.com": bobHex,
        ])
        let state = WorkspaceState(nip05Resolver: resolver, clientFactory: { runtime })
        await state.bootstrap()
        state.composeContacts = [
            ComposeContact(
                accountIdHex: bobHex,
                npub: "npub1bob",
                displayName: "Example Support",
                publishedDisplayName: "Example Support",
                displayNameIsPrivate: false,
                pictureURL: nil,
                lastActivity: nil
            )
        ]

        for query in ["example.com", "alice@example.com", "_@example.com", "münchen.de"] {
            state.newChatQuery = query
            #expect(!state.looksLikeMemberRef(query))
            let autoResolution = await state.resolveNewChatQueryIfReady()
            #expect(autoResolution == .ignored)
        }
        // Typing or pasting must never contact any domain automatically.
        #expect(resolver.queriedIdentifiers.isEmpty)

        // Live local name search still works for domain-like queries.
        state.composeContacts = [
            ComposeContact(
                accountIdHex: bobHex,
                npub: "npub1bob",
                displayName: "example.com Team",
                publishedDisplayName: "example.com Team",
                displayNameIsPrivate: false,
                pictureURL: nil,
                lastActivity: nil
            )
        ]
        state.newChatQuery = "example.com"
        let localResults = state.composeSearchResults(matching: "example.com")
        #expect(localResults.known.map(\.accountIdHex) == [bobHex])
        #expect(resolver.queriedIdentifiers.isEmpty)
    }

    @Test func explicitUserLookupResolvesBareDomainAsRootAndNameAtDomain() async throws {
        let account = desktopAccount()
        let rootHex = String(repeating: "3", count: 64)
        let aliceHex = String(repeating: "4", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installNormalizedMemberRef(query: rootHex, accountIdHex: rootHex, npub: "npub1root")
        runtime.installNormalizedMemberRef(query: aliceHex, accountIdHex: aliceHex, npub: "npub1alice")
        let resolver = RecordingNIP05Resolver(accountReferences: [
            "_@example.com": rootHex,
            "alice@example.com": aliceHex,
        ])
        let state = WorkspaceState(nip05Resolver: resolver, clientFactory: { runtime })
        await state.bootstrap()

        // Bare domain explicit lookup sends `_@example.com` only after explicit action.
        state.newChatQuery = "Example.COM"
        #expect(resolver.queriedIdentifiers.isEmpty)
        let bareResolution = await state.resolveNewChatQuery()
        #expect(bareResolution.recipient?.accountIdHex == rootHex)
        #expect(resolver.queriedIdentifiers == ["_@example.com"])

        // `name@domain` explicit lookup sends `alice@example.com` only after explicit action.
        state.newChatQuery = "Alice@Example.com"
        let namedResolution = await state.resolveNewChatQuery()
        #expect(namedResolution.recipient?.accountIdHex == aliceHex)
        #expect(resolver.queriedIdentifiers == ["_@example.com", "alice@example.com"])
    }

    @Test func failedRemoteLookupPreservesLocalMatchesAndDoesNotLeakLastError() async throws {
        let account = desktopAccount()
        let localHex = String(repeating: "5", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [account])
        let resolver = RecordingNIP05Resolver(accountReferences: [:])
        let state = WorkspaceState(nip05Resolver: resolver, clientFactory: { runtime })
        await state.bootstrap()
        state.composeContacts = [
            ComposeContact(
                accountIdHex: localHex,
                npub: "npub1local",
                displayName: "example.org Bot",
                publishedDisplayName: "example.org Bot",
                displayNameIsPrivate: false,
                pictureURL: nil,
                lastActivity: nil
            )
        ]

        state.newChatQuery = "example.org"
        let resolution = await state.resolveNewChatQuery()
        #expect(
            resolution
                == .invalid(String(format: L10n.string("No Nostr address found for %@."), "example.org")))
        #expect(state.resolvedNewChatRecipient == nil)
        #expect(state.lastError == nil)
        #expect(state.composeSearchResults(matching: "example.org").known.map(\.accountIdHex) == [localHex])
    }

    @Test func staleExplicitLookupIsDiscardedAfterQueryEditOrAccountSwitch() async throws {
        let accountA = desktopAccount()
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: String(repeating: "b", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let resolvedHex = String(repeating: "6", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        defer { gate.release() }
        let resolver = RecordingNIP05Resolver(accountReferences: ["_@example.com": resolvedHex], gate: gate)
        let state = WorkspaceState(nip05Resolver: resolver, clientFactory: { runtime })
        await state.bootstrap()

        // Query edit mid-flight discards stale result.
        state.newChatQuery = "example.com"
        let inFlight = Task { await state.resolveNewChatQuery() }
        await gate.waitUntilReached()
        state.newChatQuery = "other.org"
        state.invalidateNewChatLookup()
        gate.release()
        let outcome = await inFlight.value
        #expect(outcome == .ignored)
        #expect(state.resolvedNewChatRecipient == nil)

        // Account switch mid-flight discards stale result too.
        let secondGate = AsyncFfiGate()
        secondGate.isEnabled = true
        defer { secondGate.release() }
        let secondResolver = RecordingNIP05Resolver(
            accountReferences: ["_@example.com": resolvedHex], gate: secondGate)
        let secondState = WorkspaceState(nip05Resolver: secondResolver, clientFactory: { runtime })
        await secondState.bootstrap()
        secondState.newChatQuery = "example.com"
        let switchInFlight = Task { await secondState.resolveNewChatQuery() }
        await secondGate.waitUntilReached()
        let backup = try #require(secondState.accounts.first { $0.id == "Backup Account" })
        secondState.selectAccountFromSettings(backup)
        secondGate.release()
        let switchOutcome = await switchInFlight.value
        #expect(switchOutcome == .ignored)
        #expect(secondState.resolvedNewChatRecipient == nil)
    }

    @Test func profileEditDoesNotImplicitlyNormalizeBareDomains() async throws {
        // Explicit requirement from #1388 / #1396: keep bare-domain normalization out of Profile Edit.
        #expect(NIP05Identifier("example.com") == nil)
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        state.profileDraft.nip05 = "example.com"
        #expect(!state.isProfileNostrAddressDraftValid)
        #expect(WorkspaceState.normalizedNostrAddress("example.com") == "example.com")

        state.profileDraft.nip05 = "_@example.com"
        #expect(state.isProfileNostrAddressDraftValid)
        #expect(WorkspaceState.normalizedNostrAddress("_@EXAMPLE.COM") == "_@example.com")
    }

    @Test func explicitLookupSectionRendersLookUpActionAndTriggersOnlyOnClick() async throws {
        let candidate = try #require(NIP05Identifier.explicitLookup(for: "example.com"))
        var lookupClicks = 0
        let view = VStack(alignment: .leading, spacing: 4) {
            ComposeNIP05LookupSection(
                candidate: candidate,
                isResolving: false,
                resolvedRecipient: nil,
                isBlocked: false,
                lookupError: nil,
                onLookup: { lookupClicks += 1 },
                onSelect: { _ in }
            )
        }
        .padding(12)
        .frame(width: 320, height: 120)

        let host = HostedViewWindow(view, size: CGSize(width: 320, height: 120))
        defer { host.close() }
        let rep = try #require(await host.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Nostr Address", in: rep))
        #expect(DrawnText.contains("Look up example.com", in: rep))
        #expect(lookupClicks == 0)

        let clicked = await host.clickLabel("Look up example.com")
        #expect(clicked)
        #expect(lookupClicks == 1)
    }

    @Test func resolvedRecipientIsExcludedCaseInsensitivelySoKeyboardNavigationReachesLaterRows() {
        let resolvedHex = String(repeating: "a", count: 64)
        let otherKnownHex = String(repeating: "b", count: 64)
        let discoveredHex = String(repeating: "c", count: 64)

        let raw = MergedComposeResults(
            known: [
                ComposeContact(
                    accountIdHex: otherKnownHex,
                    npub: "npub1b",
                    displayName: "Example Alpha",
                    publishedDisplayName: "Example Alpha",
                    displayNameIsPrivate: false,
                    pictureURL: nil,
                    lastActivity: nil
                ),
                ComposeContact(
                    accountIdHex: resolvedHex.uppercased(),
                    npub: "npub1a",
                    displayName: "Example Team",
                    publishedDisplayName: "Example Team",
                    displayNameIsPrivate: false,
                    pictureURL: nil,
                    lastActivity: nil
                ),
            ],
            discovered: [
                DiscoveredPerson(
                    accountIdHex: resolvedHex,
                    npub: "npub1a",
                    radius: 1,
                    providerRank: nil,
                    matchQualityRank: 0,
                    matchedFieldRank: 0,
                    displayName: "Example Duplicate",
                    pictureURL: nil
                ),
                DiscoveredPerson(
                    accountIdHex: discoveredHex,
                    npub: "npub1c",
                    radius: 2,
                    providerRank: nil,
                    matchQualityRank: 0,
                    matchedFieldRank: 0,
                    displayName: "Example Later",
                    pictureURL: nil
                ),
            ]
        )

        let deduplicated = ComposeNIP05LookupSection.excludingResolvedRecipient(
            from: raw,
            resolvedAccountIdHex: resolvedHex
        )
        #expect(deduplicated.known.map(\.accountIdHex) == [otherKnownHex])
        #expect(deduplicated.discovered.map(\.accountIdHex) == [discoveredHex])

        // Keyboard traversal across [resolved, otherKnown, discovered] advances cleanly to the last row.
        let entries = [resolvedHex, otherKnownHex, discoveredHex].map { id in
            ComposeKeyboardEntry(id: id) {}
        }
        var highlighted: String?
        #expect(ComposeKeyboardNavigation.handle(.down, entries: entries, highlighted: &highlighted))
        #expect(highlighted == resolvedHex)
        #expect(ComposeKeyboardNavigation.handle(.down, entries: entries, highlighted: &highlighted))
        #expect(highlighted == otherKnownHex)
        #expect(ComposeKeyboardNavigation.handle(.down, entries: entries, highlighted: &highlighted))
        #expect(highlighted == discoveredHex)
    }

    @Test func blockedResolvedRecipientHidesLookUpButton() async throws {
        let candidate = try #require(NIP05Identifier.explicitLookup(for: "example.com"))
        let blockedRecipient = NewChatRecipient(
            sourceQuery: "example.com",
            memberRef: String(repeating: "d", count: 64),
            accountIdHex: String(repeating: "d", count: 64),
            npub: "npub1blocked",
            displayName: "Blocked User",
            pictureURL: nil
        )
        var lookupClicks = 0
        let view = VStack(alignment: .leading, spacing: 4) {
            ComposeNIP05LookupSection(
                candidate: candidate,
                isResolving: false,
                resolvedRecipient: blockedRecipient,
                isBlocked: true,
                lookupError: nil,
                onLookup: { lookupClicks += 1 },
                onSelect: { _ in }
            )
        }
        .padding(12)
        .frame(width: 320, height: 120)

        let host = HostedViewWindow(view, size: CGSize(width: 320, height: 120))
        defer { host.close() }
        let rep = try #require(await host.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("This person is blocked.", in: rep))
        #expect(!DrawnText.contains("Look up example.com", in: rep))
        #expect(lookupClicks == 0)
    }
}
