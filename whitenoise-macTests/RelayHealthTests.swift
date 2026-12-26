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

    @Test func theSidebarShowsOnlyWarningsThatNeedAttentionNow() async {
        func shown(_ warnings: AccountRelayWarningFfi...) async -> RelayWarningKindFfi? {
            let runtime = FakeMarmotRuntime(accounts: [])
            runtime.relayHealthRecord = Self.health(warnings)
            let model = makeModel(runtime)
            await model.refresh()
            return model.sidebarWarning?.kind
        }

        #expect(await shown() == nil)
        #expect(await shown(Self.warning(.inboxListEmpty, .critical, relays: [])) == .inboxListEmpty)
        #expect(await shown(Self.warning(.singleInboxRelay, .notice)) == nil)
        #expect(await shown(Self.warning(.relayEventLimitTooSmall, .warning)) == .relayEventLimitTooSmall)
        // The relays a new account starts with raise this one on the profile list alone (mdk#4947).
        #expect(await shown(Self.warning(.relayEventLimitTooSmall, .warning, relays: [Self.profileURL])) == nil)
        #expect(
            await shown(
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

    @Test func anOlderAnswerNeverReplacesANewerOne() async {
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

        #expect(model.sidebarWarning?.kind == .inboxRelayFailing)
    }

    /// The fix sheet goes on with what this read brought, while the page behind it starts one of its own.
    @Test func whoeverAskedFirstWaitsForTheNewerAnswer() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let gates = [AsyncFfiGate(), AsyncFfiGate()]
        for gate in gates { gate.isEnabled = true }
        defer { for gate in gates { gate.release() } }
        runtime.relayHealthHandler = { call in await gates[call - 1].passIfArmed() }
        let model = makeModel(runtime)
        let first = Task {
            await model.refresh()
            return model.sidebarWarning?.kind
        }
        await gates[0].waitUntilReached()
        runtime.relayHealthRecord = Self.health([Self.warning(.inboxRelayFailing, .warning)])
        let second = Task { await model.refresh() }
        await gates[1].waitUntilReached()

        gates[0].release()
        // Time for the first caller to go on too early, which it must not.
        for _ in 0..<50 { await Task.yield() }
        gates[1].release()

        #expect(await first.value == .inboxRelayFailing)
        await second.value
    }

    @Test func aStoppedModelReadsNothingMore() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = makeModel(runtime)
        model.stop()

        await model.refresh()

        #expect(runtime.relayHealthCallCount == 0)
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

    // MARK: - The proposed fix

    private static func repair(_ mode: RelayRepairModeFfi = .applicable, id: String = "fix") -> RelayRepairProposalFfi {
        RelayRepairProposalFfi(
            scope: .inboxOnly, mode: mode, proposalId: id, baseInboxEventId: nil, baseNip65EventId: nil,
            baseInboxCreatedAt: nil, baseNip65CreatedAt: nil, inboxChanges: [], nip65Changes: [],
            adding: [
                RelayRepairEntryFfi(url: "wss://new.example.com", roles: [.inbox], reason: .restoresMinimumRedundancy)
            ],
            removing: [RelayRepairEntryFfi(url: inboxURL, roles: [.inbox], reason: .eventLimitTooSmall)],
            retaining: [RelayRepairEntryFfi(url: "wss://kept.example.com", roles: [.inbox], reason: nil)])
    }

    @Test func aFixIsOfferedOnlyWhenMDKHasASafeOneForTheInboxList() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = makeModel(runtime)
        runtime.relayRepair = Self.repair()
        await model.refresh()
        #expect(model.inboxRepair == nil && runtime.relayRepairScopes.isEmpty)

        runtime.relayHealthRecord = Self.health([Self.warning(.relayEventLimitTooSmall, .warning)])
        for mode in [RelayRepairModeFfi.manualReview, .noChanges] {
            runtime.relayRepair = Self.repair(mode)
            await model.refresh()
            #expect(model.inboxRepair == nil)
        }
        runtime.relayRepair = Self.repair()
        await model.refresh()
        #expect(model.inboxRepair == Self.repair())
        // A failed read is no evidence that the fix went away.
        runtime.relayRepairError = FakeMarmotRuntimeError.unused
        await model.refresh()
        #expect(model.inboxRepair == Self.repair())
        // Unless the health it was worked out from has changed.
        runtime.relayHealthRecord = Self.health([Self.warning(.inboxRelayFailing, .warning)])
        await model.refresh()
        #expect(model.inboxRepair == nil)
        // The other list keeps the relays every new account starts with (mdk#4947).
        #expect(runtime.relayRepairScopes == Array(repeating: .inboxOnly, count: 5))
    }

    @Test func aConfirmedFixIsPublishedAndTheListsAreReadAgain() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayRepair = Self.repair()
        var changes = 0
        let settings = RelaySettingsViewModel(
            accountRef: Self.account.accountRef, runtime: runtime, relayListsDidChange: { changes += 1 })
        await settings.load()

        let failure = await settings.applyRepair(Self.repair())

        #expect(failure == nil && settings.error == nil && !settings.isSaving)
        #expect(settings.settings?.inbox == ["wss://kept.example.com", "wss://new.example.com"])
        #expect(changes == 1)
    }

    @Test func aFixRefusedAsStaleSaysSoAndShowsTheListsAsTheyAreNow() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayRepair = Self.repair(id: "newer")
        let settings = RelaySettingsViewModel(accountRef: Self.account.accountRef, runtime: runtime)
        await settings.load()
        runtime.relayLists.inbox = RelayListFfi(kind: 10050, relays: ["wss://other-device.example.com"])

        let failure = await settings.applyRepair(Self.repair())

        #expect(failure?.message == UserFacingError.message(for: MarmotKitError.StaleRelayRepairProposal))
        #expect(settings.settings?.inbox == ["wss://other-device.example.com"] && !settings.isSaving)
        #expect(settings.error == nil)
    }

    /// MDK throws only when it published neither list.
    @Test func aFixPublishedInPartIsReportedAsFailed() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayRepair = Self.repair()
        runtime.applyRelayRepairHandler = { "rejected" }
        var changes = 0
        let settings = RelaySettingsViewModel(
            accountRef: Self.account.accountRef, runtime: runtime, relayListsDidChange: { changes += 1 })
        await settings.load()

        let failure = await settings.applyRepair(Self.repair())

        #expect(failure != nil && settings.error == nil && changes == 1)
        #expect(settings.settings?.inbox == ["wss://kept.example.com", "wss://new.example.com"])
    }

    @Test func aFixThatEndsAfterAnAccountSwitchTouchesNothing() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        var changes = 0
        let settings = RelaySettingsViewModel(
            accountRef: Self.account.accountRef, runtime: runtime, relayListsDidChange: { changes += 1 })
        await settings.load()
        let before = settings.settings
        let gate = AsyncFfiGate()
        gate.isEnabled = true
        defer { gate.release() }
        runtime.applyRelayRepairHandler = {
            await gate.passIfArmed()
            return nil
        }
        // The fake holds no fix, so this one is refused.
        let fix = Task { await settings.applyRepair(Self.repair()) }
        await gate.waitUntilReached()
        let reads = runtime.accountRelayListsCallCount

        settings.deactivate()
        gate.release()
        _ = await fix.value

        #expect(settings.settings == before && settings.error == nil && changes == 0)
        #expect(runtime.accountRelayListsCallCount == reads)
    }

    /// An edit of the lists from before the fix would publish them again and undo it. Why the fix failed
    /// and why the lists are missing are told apart: the sheet shows one, the page the other.
    @Test(arguments: [true, false])
    func listsThatCannotBeReadAfterAFixAreNotLeftToEdit(isRefused: Bool) async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayRepair = Self.repair(id: isRefused ? "newer" : "fix")
        var changes = 0
        let settings = RelaySettingsViewModel(
            accountRef: Self.account.accountRef, runtime: runtime, relayListsDidChange: { changes += 1 })
        await settings.load()
        runtime.relayListsError = FakeMarmotRuntimeError.unused

        let failure = await settings.applyRepair(Self.repair())

        #expect(settings.settings == nil)
        #expect(settings.error?.message == UserFacingError.message(for: FakeMarmotRuntimeError.unused))
        #expect(
            failure?.message
                == (isRefused ? UserFacingError.message(for: MarmotKitError.StaleRelayRepairProposal) : nil))
        #expect(changes == (isRefused ? 0 : 1))
    }

    @Test func theSheetNamesEachRelayAndStaysBoundedForALongFix() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        func sheet(_ repair: RelayRepairProposalFfi) -> some View {
            RelayRepairSheet(
                model: RelaySettingsViewModel(accountRef: Self.account.accountRef, runtime: runtime),
                relayHealth: makeModel(runtime), repair: repair
            )
            .environment(\.locale, Self.english)
        }
        let window = HostedViewWindow(sheet(Self.repair()), size: CGSize(width: 460, height: 420))
        defer { window.close() }
        for text in [
            "Remove", "wss://inbox.example.com", "Relay Message Size Limit Is Low", "wss://new.example.com",
            "Added to restore reliable relay coverage", "wss://kept.example.com",
        ] {
            #expect(await window.settleDrawing { DrawnText.contains(text, in: $0) } != nil, "\(text)")
        }

        var long = Self.repair()
        long.removing = (1...40).map {
            RelayRepairEntryFfi(url: "wss://relay\($0).example.com", roles: [.inbox], reason: .excessCount)
        }
        #expect((400..<500).contains(NSHostingView(rootView: sheet(long)).fittingSize.height))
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
                    && DrawnText.contains("Edit Relays", in: $0)
            } != nil)

        runtime.relayRepair = Self.repair()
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
        for text in [
            "Relay Message Size Limit Is Low", "Only One Working Inbox Relay", "inbox.example.com", "Suggest a Fix",
        ] {
            #expect(await settings.settleDrawing { DrawnText.contains(text, in: $0) } != nil)
        }
    }
}
