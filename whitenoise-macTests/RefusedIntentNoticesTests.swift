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
    /// takes ours back. What to look at depends on the change, unless how it ended says more.
    @Test(arguments: [
        LostChange(
            "invite", "reinvite_required",
            "A group invitation was superseded. Check the chat members before inviting again."),
        LostChange(
            "remove_members", "abandoned",
            "A member removal was superseded. Check the chat members before trying again."),
        LostChange(
            "group_profile", "conflict",
            "A group update was superseded. Check the current chat details before trying again."),
        LostChange(
            "something_new", "something_new",
            "A group update was superseded. Check the current chat details before trying again."),
        LostChange(
            "remove_members", "already_satisfied",
            "Another group update replaced your change. Check the current chat details."),
        LostChange(
            "invite", "not_member",
            "A group change could not be kept because you are no longer a member of that chat."),
    ])
    func aChangeThatLostToAnotherMembersIsAnnounced(_ change: LostChange) async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: runtime)
        model.start()
        defer { model.stop() }

        runtime.eventHub.emit(Self.superseded(kind: change.kind, outcome: change.outcome))
        await Self.waitUntil { model.notice != nil }

        #expect(model.notice?.title == L10n.string("Review group changes"))
        #expect(model.notice?.message == L10n.string(change.message))
    }

    struct LostChange: CustomTestStringConvertible {
        let kind: String
        let outcome: String
        let message: String
        var testDescription: String { "\(kind) \(outcome)" }

        init(_ kind: String, _ outcome: String, _ message: String) {
            self.kind = kind
            self.outcome = outcome
            self.message = message
        }
    }

    /// MDK makes such a change again by itself.
    @Test func aChangeMDKSendsAgainIsNotAnnounced() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: runtime)
        model.start()
        defer { model.stop() }

        runtime.eventHub.emit(Self.superseded(outcome: "reissued"))
        // A later event proves the first was consumed and skipped.
        runtime.eventHub.emit(Self.refused(kind: "app_message"))
        await Self.waitUntil { model.notice != nil }

        #expect(model.notice?.title == RefusedIntentPresentation.title(intentKind: "app_message"))
    }

    /// MDK can report several at once and a toast holds one, so each waits its turn. One that says the
    /// same as another still waiting adds nothing.
    @Test func noticesThatArriveTogetherAreShownInTurn() throws {
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: nil)
        model.announce(intentIdHex: "1", title: "Member not removed", message: "Reason")
        model.announce(intentIdHex: "2", title: "Message not sent", message: "Reason")
        model.announce(intentIdHex: "3", title: "Message not sent", message: "Reason")

        var shown: [String] = []
        while let notice = model.notice, shown.count < 5 {
            shown.append(notice.title)
            model.dismissNotice(notice.id)
        }

        #expect(shown == ["Member not removed", "Message not sent"])
    }

    @Test func aRepeatedDeliveryOfTheSameIntentIsAnnouncedOnce() throws {
        let model = RefusedIntentNoticesViewModel(accountIdHex: Self.account.accountIdHex, runtime: nil)
        model.announce(intentIdHex: "ABC", title: "Title", message: "Message")
        model.dismissNotice(try #require(model.notice).id)

        model.announce(intentIdHex: "abc", title: "Title", message: "Message")
        #expect(model.notice == nil)

        model.announce(intentIdHex: "def", title: "Title", message: "Message")
        #expect(model.notice != nil)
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
