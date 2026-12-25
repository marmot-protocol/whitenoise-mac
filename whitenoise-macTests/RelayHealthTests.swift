import MarmotKit
import SwiftUI
import Testing
import os

@testable import whitenoise_mac

/// MDK's relay warnings: which one reaches the sidebar, how it is dismissed, and what it says.
@MainActor
struct RelayHealthTests: WorkspaceTestSupport {
    private static let account = AccountItem.samples[0]
    private nonisolated static let inboxURL = "wss://inbox.example.com"
    private nonisolated static let profileURL = "wss://profile.example.com"
    private static let english = Locale(identifier: "en")

    private static func warning(
        _ kind: RelayWarningKindFfi, _ severity: RelayWarningSeverityFfi, relays: [String] = [inboxURL],
        observed: UInt64? = nil, recommended: UInt64? = nil, dismissed: Bool = false
    ) -> AccountRelayWarningFfi {
        AccountRelayWarningFfi(
            kind: kind, severity: severity, relays: relays, actions: [], observedValue: observed,
            recommendedValue: recommended, dismissed: dismissed,
            affectedRelaysFingerprint: relays.joined(), dismissedUntilUnix: nil)
    }

    private static func row(_ url: String, _ roles: [RelayRoleFfi]) -> RelayHealthRowFfi {
        RelayHealthRowFfi(
            url: url, roles: roles, state: .healthy, fault: nil, liveness: .connected, checkedAtUnix: nil,
            checking: false, lastHealthyUnix: nil, unhealthySinceUnix: nil, consecutiveFailures: 0,
            capabilities: RelayCapabilitiesSummaryFfi(
                nip11Status: .available, effectiveMaxEventBytes: nil, maxContentLength: nil,
                minPowDifficulty: nil, authRequired: false, paymentRequired: false, restrictedWrites: false,
                supportsNegentropy: false, name: nil, software: nil, version: nil))
    }

    private static func health(_ warnings: [AccountRelayWarningFfi]) -> AccountRelayHealthFfi {
        AccountRelayHealthFfi(
            inboxList: .published, rows: [row(inboxURL, [.inbox, .write]), row(profileURL, [.write, .read])],
            warnings: warnings, highestSeverity: nil, fallsBackToDefaults: false, activeHighestSeverity: nil)
    }

    private func makeModel(_ runtime: FakeMarmotRuntime) -> RelayHealthViewModel {
        RelayHealthViewModel(
            accountRef: Self.account.accountRef, accountIdHex: Self.account.accountIdHex, runtime: runtime)
    }

    @Test func theSidebarShowsOnlyWarningsThatNeedAttentionNow() {
        func shown(_ warnings: AccountRelayWarningFfi...) -> RelayWarningKindFfi? {
            RelayHealthViewModel.preview(health: Self.health(warnings)).sidebarWarning?.kind
        }

        #expect(shown() == nil)
        #expect(shown(Self.warning(.inboxListEmpty, .critical, relays: [])) == .inboxListEmpty)
        #expect(shown(Self.warning(.singleInboxRelay, .notice)) == nil)
        #expect(shown(Self.warning(.relayEventLimitTooSmall, .warning)) == .relayEventLimitTooSmall)
        // The relays a new account starts with raise this one on the profile list alone (mdk#4947).
        #expect(shown(Self.warning(.relayEventLimitTooSmall, .warning, relays: [Self.profileURL])) == nil)
        #expect(
            shown(
                Self.warning(.inboxRelayFailing, .warning, dismissed: true),
                Self.warning(.inboxRelayRestrictsSenders, .warning)) == .inboxRelayRestrictsSenders)
    }

    @Test func dismissingLeavesTheSidebarButNotTheSettingsList() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayHealthRecord = Self.health([Self.warning(.inboxRelayRestrictsSenders, .warning)])
        let model = makeModel(runtime)
        await model.refresh()

        await model.dismiss(try #require(model.sidebarWarning))

        #expect(model.sidebarWarning == nil)
        #expect(model.warnings.map(\.dismissed) == [true])
        #expect(!model.isDismissing)
    }

    @Test func aRefusedDismissalKeepsTheWarning() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayHealthRecord = Self.health([Self.warning(.inboxListEmpty, .critical, relays: [])])
        let model = makeModel(runtime)
        await model.refresh()

        await model.dismiss(try #require(model.sidebarWarning))

        #expect(model.sidebarWarning?.kind == .inboxListEmpty)
        #expect(!model.isDismissing)
    }

    @Test func anOlderAnswerNeverReplacesANewerOneAndNothingIsReadAfterStop() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        defer { gate.release() }
        runtime.relayHealthHandler = { call in if call == 1 { await gate.passIfArmed() } }
        let model = makeModel(runtime)
        let older = Task { await model.refresh() }
        await gate.waitUntilReached()

        runtime.relayHealthRecord = Self.health([Self.warning(.inboxRelayFailing, .warning)])
        await model.refresh()
        gate.release()
        await older.value

        let warning = try #require(model.sidebarWarning)
        model.stop()
        await model.dismiss(warning)
        #expect(runtime.relayHealthCallCount == 2)
    }

    @Test func aFailedReadKeepsTheShownWarning() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayHealthRecord = Self.health([Self.warning(.inboxRelayFailing, .warning)])
        let model = makeModel(runtime)
        await model.refresh()
        runtime.relayHealthHandler = { _ in throw FakeMarmotRuntimeError.unused }

        await model.refresh()

        #expect(model.sidebarWarning?.kind == .inboxRelayFailing)
    }

    @Test func onlyThisAccountsChangeEventReReads() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let eventsAskedFor = OSAllocatedUnfairLock(initialState: 0)
        runtime.nextEventHandler = { subscription in
            eventsAskedFor.withLock { $0 += 1 }
            return await subscription.next()
        }
        let model = makeModel(runtime)
        model.start()
        defer { model.stop() }
        await Self.waitUntil { eventsAskedFor.withLock { $0 } == 1 }

        runtime.relayHealthRecord = Self.health([Self.warning(.inboxRelayFailing, .warning)])
        runtime.eventHub.emit(
            .relayHealthChanged(accountIdHex: AccountItem.samples[1].accountIdHex, accountLabel: "lab"))
        await Self.waitUntil { eventsAskedFor.withLock { $0 } == 2 }
        #expect(runtime.relayHealthCallCount == 1)

        runtime.eventHub.emit(
            .relayHealthChanged(accountIdHex: Self.account.accountIdHex.uppercased(), accountLabel: "jeff"))
        await Self.waitUntil { eventsAskedFor.withLock { $0 } == 3 }
        #expect(runtime.relayHealthCallCount == 2)
        #expect(model.sidebarWarning?.kind == .inboxRelayFailing)
    }

    @Test func theSizeLimitWordingNamesTheSizesAndMentionsInvitationsOnlyForInboxRelays() {
        func message(_ observed: UInt64, affectsInbox: Bool) -> String {
            RelayWarningPresentation.message(
                for: Self.warning(.relayEventLimitTooSmall, .warning, observed: observed, recommended: 131_072),
                affectsInbox: affectsInbox, locale: Self.english)
        }

        let small = message(65_536, affectsInbox: true)
        #expect(small.contains("64 kB") && small.contains("128 kB"))
        #expect(small.contains("invitations"))
        #expect(!message(65_536, affectsInbox: false).contains("invitations"))
        // Ten bytes under the recommendation: both would read "128 kB".
        #expect(message(131_062, affectsInbox: true).contains("131,062"))
    }

    @Test func aRelayThatIsNoValidAddressIsNamedAsPublished() {
        let detail = RelayWarningPresentation.detail(
            for: Self.warning(.inboxRelaysNotAllowed, .warning, relays: ["wss://", Self.inboxURL]),
            affectsInbox: true, locale: Self.english)

        #expect(detail.hasSuffix("\nwss:// and inbox.example.com"))
    }

    @Test func theSidebarDrawsTheWarningAndSettingsListsEveryOneWithItsRelay() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayHealthRecord = Self.health([
            Self.warning(.relayEventLimitTooSmall, .warning, observed: 65_526, recommended: 131_072),
            Self.warning(.singleInboxRelay, .notice, dismissed: true),
        ])
        let model = makeModel(runtime)
        await model.refresh()

        let sidebar = HostedViewWindow(
            ChatListDrawerView(relayHealth: model).environment(WorkspaceState.preview()),
            size: CGSize(width: 300, height: 500))
        defer { sidebar.close() }
        #expect(
            await sidebar.settleDrawing {
                DrawnText.contains("Relay Message Size Limit Is Low", in: $0)
                    && DrawnText.contains("Open Relays", in: $0)
            } != nil)

        // Opening the page reads by itself.
        let unread = makeModel(runtime)
        let settings = HostedViewWindow(
            RelaySettingsView(
                model: RelaySettingsViewModel(accountRef: Self.account.accountRef, runtime: runtime),
                relayHealth: unread
            )
            .environment(WorkspaceState.preview()),
            size: CGSize(width: 760, height: 640))
        defer { settings.close() }
        for text in ["Relay Message Size Limit Is Low", "Only One Working Inbox Relay", "inbox.example.com"] {
            #expect(await settings.settleDrawing { DrawnText.contains(text, in: $0) } != nil)
        }
    }
}
