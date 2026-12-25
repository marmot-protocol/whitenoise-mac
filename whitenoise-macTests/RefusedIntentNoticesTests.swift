import MarmotKit
import Testing

@testable import whitenoise_mac

/// A send or group change of the user's that MDK dropped, gave up or took back after the call that made
/// it had returned. Nothing retries it, so the user gets a toast, once for each and for this account only.
@MainActor
struct RefusedIntentNoticesTests: WorkspaceTestSupport {
    private static let account = AccountItem.samples[0]

    private static func refused(
        account: AccountItem? = nil, intentId: String = "intent-1", kind: String = "invite",
        reason: String = "not_group_admin", artifact: OversizedArtifactFfi? = nil,
        sizeClass: EventSizeClassFfi? = nil
    ) -> MarmotEventFfi {
        .groupEvent(
            accountIdHex: (account ?? Self.account).accountIdHex,
            accountLabel: "jeff",
            groupIdHex: "group",
            event: .queuedIntentRefused(
                intentIdHex: intentId, intentKind: kind, reason: reason, artifact: artifact, sizeClass: sizeClass)
        )
    }

    private static func superseded(
        account: AccountItem? = nil, kind: String = "group_profile", outcome: String = "conflict"
    ) -> MarmotEventFfi {
        .groupChangeSuperseded(
            accountIdHex: (account ?? Self.account).accountIdHex, accountLabel: "jeff", groupIdHex: "group",
            commitIdHex: "commit-1", kind: kind, outcome: outcome, reason: "the winning branch changed it")
    }

    @Test func aRefusalShowsItsKindAndReason() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: runtime)
        model.start()
        defer { model.stop() }

        runtime.eventHub.emit(Self.refused())
        await Self.waitUntil { model.notice != nil }

        #expect(model.notice?.title == RefusedIntentPresentation.title(intentKind: "invite"))
        #expect(model.notice?.message == RefusedIntentPresentation.message(reason: "not_group_admin"))
    }

    /// 0.18.0 gives up a direct group change whose call answered `CompletionUnknown`; nothing sends
    /// it again, so it gets the same toast as a refused queued change.
    @Test func aGroupChangeThatWasGivenUpIsAnnounced() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: runtime)
        model.start()
        defer { model.stop() }

        runtime.eventHub.emit(
            .groupEvent(
                accountIdHex: Self.account.accountIdHex, accountLabel: "jeff", groupIdHex: "group",
                event: .groupChangeNotDelivered(
                    commitIdHex: "commit-1", intentKind: "update_group_data", reason: "not_delivered")))
        await Self.waitUntil { model.notice != nil }

        #expect(model.notice?.title == RefusedIntentPresentation.title(intentKind: "update_group_data"))
        #expect(model.notice?.message == RefusedIntentPresentation.message(reason: "not_delivered"))
    }

    /// Another member's change can win over ours after the call that made ours succeeded, and MDK then
    /// takes ours back. Unless it sends ours again itself, only this tells the user that it is gone.
    @Test func aChangeThatLostToAnotherMembersIsAnnounced() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: runtime)
        model.start()
        defer { model.stop() }

        // Both name one commit, so announcing the first would keep the second from showing.
        runtime.eventHub.emit(Self.superseded(kind: "remove_members", outcome: "reissued"))
        runtime.eventHub.emit(Self.superseded(kind: "remove_members", outcome: "not_member"))
        await Self.waitUntil { model.notice != nil }

        #expect(
            model.notice?.message
                == RefusedIntentPresentation.supersededMessage(changeKind: "remove_members", outcome: "not_member"))
    }

    /// What to look at depends on the change, unless how it ended says more.
    @Test func aLostChangeSaysWhatToCheck() {
        let message = RefusedIntentPresentation.supersededMessage(changeKind:outcome:)
        let byKind = ["invite", "remove_members", "group_profile"].map { message($0, "conflict") }
        let alreadyDone = message("remove_members", "already_satisfied")
        let left = message("remove_members", "not_member")

        #expect(Set(byKind + [alreadyDone, left]).count == 5)
        #expect(message("invite", "already_satisfied") == alreadyDone)
        #expect(message("invite", "not_member") == left)
        #expect(message("something_new", "something_new") == message("group_profile", "conflict"))
    }

    @Test func aRepeatedDeliveryOfTheSameIntentIsAnnouncedOnce() {
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: nil)

        #expect(model.announce(intentIdHex: "ABC", title: "Title", message: "Message"))
        let first = model.notice
        #expect(!model.announce(intentIdHex: "abc", title: "Title", message: "Message"))
        #expect(model.notice == first)
        #expect(model.announce(intentIdHex: "def", title: "Title", message: "Message"))
    }

    @Test func otherAccountsAndOtherGroupEventsAreIgnored() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: runtime)
        model.start()
        defer { model.stop() }

        runtime.eventHub.emit(Self.refused(account: AccountItem.samples[1], intentId: "other"))
        runtime.eventHub.emit(Self.superseded(account: AccountItem.samples[1]))
        // A matching event after the ignored one proves it was consumed and skipped.
        runtime.eventHub.emit(Self.refused(intentId: "mine", kind: "app_message"))
        await Self.waitUntil { model.notice != nil }

        #expect(model.notice?.title == RefusedIntentPresentation.title(intentKind: "app_message"))
    }

    @Test func unknownKindsAndReasonsFallBackToGeneralWording() {
        #expect(
            RefusedIntentPresentation.title(intentKind: "something_new")
                == RefusedIntentPresentation.title(intentKind: "another_new"))
        #expect(
            RefusedIntentPresentation.message(reason: "something_new")
                != RefusedIntentPresentation.message(reason: "not_a_member"))
    }

    /// MarmotKit 0.16.0: a change no relay would take for size is retired once, naming the
    /// artifact. A Welcome refused by the invitee's inbox relays reads differently from a commit.
    @Test func anOversizedRefusalNamesWhatWasTooLarge() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: runtime)
        model.start()
        defer { model.stop() }

        runtime.eventHub.emit(
            Self.refused(reason: "event_too_large", artifact: .welcome, sizeClass: .from64To128Kib))
        await Self.waitUntil { model.notice != nil }

        let welcome = RefusedIntentPresentation.message(reason: "event_too_large", artifact: .welcome)
        let commit = RefusedIntentPresentation.message(reason: "event_too_large", artifact: .commit)
        #expect(model.notice?.message == welcome)
        #expect(welcome != commit)
        #expect(commit != RefusedIntentPresentation.message(reason: "something_new"))
    }
}
