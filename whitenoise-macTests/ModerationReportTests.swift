import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Reporting users to the White Noise team (MDK's `submitModerationReport`), ported from
/// whitenoise-ios: the build's reports key, which menu actions a message offers, the Report Message
/// sheet's destinations and retry, and Block and Report.
@MainActor
private final class ReportCalls {
    var group = 0
    var team = 0
    var notices: [ModerationReportNotice] = []
}

@MainActor
struct ModerationReportTests {
    private static let me = String(repeating: "1", count: 64)
    nonisolated private static let alice = String(repeating: "a", count: 64)

    private static func message(
        sender: String? = alice,
        isOutgoing: Bool = false,
        isDeleted: Bool = false,
        hasReports: Bool = false
    ) -> MessageItem {
        MessageItem(
            id: "message",
            groupIdHex: "group",
            senderAccountIdHex: sender,
            senderName: "Alice",
            body: "content",
            sentAt: .now,
            isDeleted: isDeleted,
            hasReports: hasReports,
            isOutgoing: isOutgoing
        )
    }

    private static func eligibility(
        _ message: MessageItem,
        isDirectChat: Bool = false,
        teamReportingAvailable: Bool = true
    ) -> MessageModerationEligibility {
        .resolve(
            for: message,
            isDirectChat: isDirectChat,
            teamReportingAvailable: teamReportingAvailable,
            activeAccountIdHex: me,
            canBlock: true
        )
    }

    private static func loadedReporter(
        _ runtime: FakeMarmotRuntime
    ) async -> ModerationReporter {
        let blockedUsers = BlockedUsersViewModel(accountRef: "account", runtime: runtime)
        blockedUsers.start()
        #expect(await waitFor { blockedUsers.isLoaded })
        return ModerationReporter(
            accountRef: "account",
            accountIdHex: me,
            runtime: runtime,
            blockedUsers: blockedUsers
        )
    }

    // MARK: Build configuration

    @Test func buildConfigIgnoresAMissingOrUnexpandedKey() {
        let key = ModerationReportBuildConfig.infoDictionaryKey
        #expect(ModerationReportBuildConfig.current(infoDictionary: [:]) == nil)
        #expect(ModerationReportBuildConfig.current(infoDictionary: [key: "  "]) == nil)
        #expect(
            ModerationReportBuildConfig.current(infoDictionary: [key: "$(WN_MODERATION_REPORT_PUBKEY)"]) == nil)
    }

    @Test func buildConfigPublishesOnlyToTheSeedRelays() {
        let config = ModerationReportBuildConfig.current(
            infoDictionary: [ModerationReportBuildConfig.infoDictionaryKey: " npub1example \n"]
        )
        #expect(config?.recipientPubkey == "npub1example")
        #expect(config?.ffi.relays == MarmotClient.seedRelays)
    }

    // MARK: Eligibility

    @Test func groupMessagesReportToTheGroupAndTheTeam() {
        let result = Self.eligibility(Self.message())
        #expect(result.reportsToGroup)
        #expect(result.reportsToTeam)
        #expect(result.canBlockAuthor)
        #expect(result.authorAccountIdHex == Self.alice)
    }

    @Test func directChatsHaveNoGroupReport() {
        let result = Self.eligibility(Self.message(), isDirectChat: true)
        #expect(!result.reportsToGroup)
        #expect(result.reportsToTeam)
        #expect(result.canReport)

        let withoutTeam = Self.eligibility(Self.message(), isDirectChat: true, teamReportingAvailable: false)
        #expect(!withoutTeam.canReport)
        // Blocking needs no report destination.
        #expect(withoutTeam.canBlockAuthor)
    }

    @Test func ownDeletedAndUnresolvedMessagesHaveNobodyToReport() {
        #expect(Self.eligibility(Self.message(isOutgoing: true)) == .none)
        #expect(Self.eligibility(Self.message(isDeleted: true)) == .none)
        #expect(Self.eligibility(Self.message(sender: Self.me)).reportsToTeam == false)

        // A row without a resolved author falls back to the display name: no key to report or block.
        let unresolved = Self.eligibility(Self.message(sender: nil))
        #expect(unresolved.reportsToGroup)
        #expect(!unresolved.reportsToTeam)
        #expect(!unresolved.canBlockAuthor)
    }

    @Test func authorKeysAreNormalized() {
        let result = Self.eligibility(Self.message(sender: Self.alice.uppercased()))
        #expect(result.authorAccountIdHex == Self.alice)
    }

    @Test func anAlreadyReportedMessageStillReachesTheTeam() {
        let result = Self.eligibility(Self.message(hasReports: true))
        #expect(!result.reportsToGroup)
        #expect(result.reportsToTeam)
    }

    // MARK: Submission plan

    @Test func aRetryAfterTheGroupReportOnlyFinishesTheTeamCopy() {
        #expect(
            ReportSubmissionPlan.plan(
                reportsToGroup: true, reportsToTeam: true, groupOutcomeRecorded: false, committedToTeam: nil)
                == ReportSubmissionPlan(toGroup: true, toTeam: true))
        #expect(
            ReportSubmissionPlan.plan(
                reportsToGroup: true, reportsToTeam: true, groupOutcomeRecorded: true, committedToTeam: true)
                == ReportSubmissionPlan(toGroup: false, toTeam: true))
        #expect(
            ReportSubmissionPlan.plan(
                reportsToGroup: true, reportsToTeam: false, groupOutcomeRecorded: true, committedToTeam: false)
                == nil)
        #expect(
            ReportSubmissionPlan.plan(
                reportsToGroup: false, reportsToTeam: false, groupOutcomeRecorded: false, committedToTeam: nil)
                == nil)
    }

    // MARK: Report Message sheet

    @Test func reportingAGroupMessageSendsToTheGroupAndTheTeam() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.isModerationReportingAvailable = true
        let reporter = await Self.loadedReporter(runtime)
        let safety = GroupSafetyViewModel(
            accountRef: "account", groupIdHex: "group", runtime: runtime, moderation: reporter)
        let message = Self.message()
        let eligibility = safety.moderationEligibility(for: message, isDirectChat: false)
        let model = ReportMessageViewModel(
            eligibility: eligibility,
            dependencies: .live(
                messageId: message.id,
                authorAccountIdHex: eligibility.authorAccountIdHex,
                safety: safety,
                reporter: reporter
            )
        )
        model.reason = .impersonation
        model.explanation = "pretends to be me"

        await model.submit()

        #expect(model.isSubmitted)
        #expect(runtime.reportRequests.map(\.messageId) == ["message"])
        #expect(runtime.moderationReportRequests.count == 1)
        #expect(runtime.moderationReportRequests[0].reportedPubkey == Self.alice)
        #expect(runtime.moderationReportRequests[0].reason == .impersonation)
        #expect(runtime.moderationReportRequests[0].explanation == "pretends to be me")
        #expect(runtime.moderationReportRequests[0].origin == .report)
        #expect(reporter.notice?.kind == .success)
        #expect(
            reporter.notice?.message
                == ReportPresentation.outcome(
                    groupOutcome: ReportPresentation.groupOutcome(.published),
                    teamDisposition: .published
                ))
    }

    @Test func turningTheTeamCopyOffReportsOnlyToTheGroup() async {
        let calls = ReportCalls()
        let model = ReportMessageViewModel(
            eligibility: Self.eligibility(Self.message()),
            dependencies: ReportMessageDependencies(
                reportToGroup: { _, _ in
                    calls.group += 1
                    return .published
                },
                reportToTeam: { _, _ in
                    calls.team += 1
                    return .published
                },
                present: { _ in }
            )
        )
        model.sendsToTeam = false

        await model.submit()

        #expect(model.isSubmitted)
        #expect(calls.group == 1)
        #expect(calls.team == 0)
    }

    @Test func aDirectChatReportGoesOnlyToTheTeamWhateverTheToggleSays() async {
        let calls = ReportCalls()
        let model = ReportMessageViewModel(
            eligibility: Self.eligibility(Self.message(), isDirectChat: true),
            dependencies: ReportMessageDependencies(
                reportToGroup: { _, _ in
                    calls.group += 1
                    return .published
                },
                reportToTeam: { _, _ in
                    calls.team += 1
                    return .acceptedPending
                },
                present: { _ in }
            )
        )
        model.sendsToTeam = false
        #expect(model.reportsToTeam)

        await model.submit()

        #expect(calls.group == 0)
        #expect(calls.team == 1)
    }

    @Test func aFailedTeamCopyLocksTheReportAndRetriesWithoutReportingToTheGroupTwice() async {
        let calls = ReportCalls()
        let model = ReportMessageViewModel(
            eligibility: Self.eligibility(Self.message()),
            dependencies: ReportMessageDependencies(
                reportToGroup: { _, _ in
                    calls.group += 1
                    return .acceptedPending
                },
                reportToTeam: { _, _ in
                    calls.team += 1
                    if calls.team == 1 { throw MarmotKitError.ModerationReportRateLimited }
                    return .published
                },
                present: { calls.notices.append($0) }
            )
        )

        await model.submit()

        #expect(!model.isSubmitted)
        #expect(model.isLocked)
        #expect(
            model.error
                == ReportPresentation.teamFailure(
                    groupOutcome: ReportPresentation.groupOutcome(.acceptedPending),
                    failure: L10n.string("You’ve sent a lot of reports recently. Try again later.")
                ))
        #expect(calls.notices.isEmpty)

        await model.submit()

        #expect(model.isSubmitted)
        #expect(calls.group == 1)
        #expect(calls.team == 2)
        #expect(calls.notices.count == 1)
    }

    /// The sheet cancels its task when the message row is torn down mid-send, but a UniFFI call keeps
    /// going: a report the group already accepted must still be recorded, the team copy the user asked
    /// for must still go out, and the outcome must still be announced.
    @Test func aReportThatOutlivesItsSheetStillRecordsAndFinishesBothCopies() async {
        let calls = ReportCalls()
        let (groupStarted, groupStartedContinuation) = AsyncStream<CheckedContinuation<SendAcceptDispositionFfi, Never>>
            .makeStream()
        let model = ReportMessageViewModel(
            eligibility: Self.eligibility(Self.message()),
            dependencies: ReportMessageDependencies(
                reportToGroup: { _, _ in
                    calls.group += 1
                    return await withCheckedContinuation { groupStartedContinuation.yield($0) }
                },
                reportToTeam: { _, _ in
                    calls.team += 1
                    return .published
                },
                present: { calls.notices.append($0) }
            )
        )

        let task = Task { await model.submit() }
        var started = groupStarted.makeAsyncIterator()
        guard let groupCall = await started.next() else {
            Issue.record("The group report never started")
            return
        }
        task.cancel()
        groupCall.resume(returning: .published)
        await task.value

        #expect(calls.group == 1)
        #expect(calls.team == 1)
        #expect(model.isSubmitted)
        #expect(calls.notices.count == 1)
        #expect(model.groupOutcome == ReportPresentation.groupOutcome(.published))
    }

    @Test func explanationsAreCappedAtOneThousandCharacters() {
        let model = ReportMessageViewModel(eligibility: Self.eligibility(Self.message()), dependencies: .inert)
        model.explanation = String(repeating: "x", count: 1_200)
        #expect(model.explanation.count == ReportMessageViewModel.explanationLimit)
    }

    // MARK: Block and Report

    private struct BlockConfirmationHost: View {
        @State var reporter: ModerationReporter?
        var onReporterReady: ((Binding<ModerationReporter?>) -> Void)?
        let onAppear: (Binding<MessageBlockTarget?>) -> Void
        @State private var target: MessageBlockTarget?

        var body: some View {
            Color.clear
                .messageModerationPresentations(report: .constant(nil), blockTarget: $target, reporter: reporter)
                .onAppear {
                    onReporterReady?($reporter)
                    onAppear($target)
                }
        }
    }

    @Test func replacingTheMessageAuthorInvalidatesTheOpenBlockConfirmation() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.isModerationReportingAvailable = true
        let reporter = await Self.loadedReporter(runtime)
        var target: Binding<MessageBlockTarget?>?
        let host = HostedViewWindow(
            BlockConfirmationHost(reporter: reporter) { target = $0 },
            size: CGSize(width: 420, height: 320))
        defer {
            if let sheet = host.window.attachedSheet { host.window.endSheet(sheet, returnCode: .cancel) }
            host.close()
        }

        func button(_ title: String, in view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == L10n.string(title) { return button }
            for child in view.subviews {
                if let match = button(title, in: child) { return match }
            }
            return nil
        }

        try #require(await host.settle { target != nil })
        let selection = try #require(target)
        selection.wrappedValue = MessageBlockTarget(accountIdHex: Self.alice, reporter: reporter)
        try #require(await host.settle { host.window.attachedSheet != nil })
        let firstSheet = try #require(host.window.attachedSheet)
        // Check AppKit's own alert presentation as well as the sheets the tests attach directly.
        let screens = NSScreen.screens.map(\.frame)
        for window in [firstSheet, host.window] where screens.contains(where: { $0.intersects(window.frame) }) {
            #expect(window.alphaValue == 0)
            #expect(window.ignoresMouseEvents)
        }
        let firstContent = try #require(firstSheet.contentView)
        let oldReport = try #require(button("Block and Report", in: firstContent))
        let firstBlock = try #require(button("Block User", in: firstContent))
        #expect(oldReport.keyEquivalent.isEmpty)
        #expect(firstBlock.keyEquivalent.isEmpty)
        #expect(button("Cancel", in: firstContent)?.keyEquivalent == "\u{1b}")

        let bob = String(repeating: "b", count: 64)
        selection.wrappedValue = MessageBlockTarget(accountIdHex: bob, reporter: reporter)
        oldReport.performClick(nil)
        try #require(await host.settle { host.window.attachedSheet != nil && host.window.attachedSheet !== firstSheet })
        #expect(!reporter.blockedUsers.isBlocked(accountID: Self.alice))
        #expect(runtime.moderationReportRequests.isEmpty)

        let current = try #require(host.window.attachedSheet?.contentView)
        let block = try #require(button("Block User", in: current))
        block.performClick(nil)
        try #require(
            await host.settle { reporter.blockedUsers.isBlocked(accountID: bob) && selection.wrappedValue == nil })
        #expect(!reporter.blockedUsers.isBlocked(accountID: Self.alice))
        #expect(runtime.moderationReportRequests.isEmpty)
    }

    enum BlockAlertInterruption: CaseIterable {
        case accountChanged, rowDetached
    }

    @Test(arguments: BlockAlertInterruption.allCases)
    func changingAccountScopeOrDetachingTheMessageRowClosesItsBlockAlert(_ interruption: BlockAlertInterruption)
        async throws
    {
        let firstRuntime = FakeMarmotRuntime(accounts: [])
        let secondRuntime = FakeMarmotRuntime(accounts: [])
        let first = await Self.loadedReporter(firstRuntime)
        let second = await Self.loadedReporter(secondRuntime)
        var target: Binding<MessageBlockTarget?>?
        var account: Binding<ModerationReporter?>?
        let host = HostedViewWindow(
            BlockConfirmationHost(reporter: first, onReporterReady: { account = $0 }) { target = $0 },
            size: CGSize(width: 420, height: 320))
        defer {
            if let sheet = host.window.attachedSheet { host.window.endSheet(sheet, returnCode: .cancel) }
            host.close()
        }
        try #require(await host.settle { target != nil && account != nil })
        let selection = try #require(target)
        let scope = try #require(account)
        selection.wrappedValue = MessageBlockTarget(accountIdHex: Self.alice, reporter: first)
        try #require(await host.settle { host.window.attachedSheet != nil })
        switch interruption {
        case .accountChanged:
            scope.wrappedValue = second
            try #require(await host.settle { host.window.attachedSheet == nil && selection.wrappedValue == nil })
        case .rowDetached:
            // A transcript cell in the reuse queue retains its hosting view after it leaves the window.
            let row = try #require(host.window.contentView)
            host.window.contentView = nil
            try #require(await host.settle { host.window.attachedSheet == nil })
            host.window.contentView = row
            try #require(await host.settle { selection.wrappedValue == nil })
            #expect(host.window.attachedSheet == nil)
        }
        #expect(!first.blockedUsers.isBlocked(accountID: Self.alice))
        #expect(!second.blockedUsers.isBlocked(accountID: Self.alice))
    }

    @Test func blockAndReportReportsOnlyAfterTheBlockIsConfirmed() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.isModerationReportingAvailable = true
        let reporter = await Self.loadedReporter(runtime)

        await reporter.block(accountIdHex: Self.alice, reporting: true)

        #expect(reporter.blockedUsers.isBlocked(accountID: Self.alice))
        #expect(runtime.moderationReportRequests.count == 1)
        let request = try #require(runtime.moderationReportRequests.first)
        #expect(request.reportedPubkey == Self.alice)
        #expect(request.reason == .other)
        #expect(request.explanation.isEmpty)
        #expect(request.origin == .blockAndReport)
        #expect(reporter.notice?.kind == .success)
    }

    @Test func aFailedBlockSendsNoReport() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.isModerationReportingAvailable = true
        let reporter = await Self.loadedReporter(runtime)
        runtime.blockUserError = MarmotKitError.StorageClosed(details: "closed")

        await reporter.block(accountIdHex: Self.alice, reporting: true)

        #expect(!reporter.blockedUsers.isBlocked(accountID: Self.alice))
        #expect(runtime.moderationReportRequests.isEmpty)
        #expect(reporter.notice?.kind == .failure)
        #expect(reporter.notice?.title == L10n.string("Couldn't block user"))
    }

    @Test func blockingWithoutAReportsKeyOnlyBlocks() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let reporter = await Self.loadedReporter(runtime)
        #expect(!reporter.isAvailable)

        await reporter.block(accountIdHex: Self.alice, reporting: true)

        #expect(reporter.blockedUsers.isBlocked(accountID: Self.alice))
        #expect(runtime.moderationReportRequests.isEmpty)
        #expect(reporter.notice == nil)
    }

    @Test func aRefusedBlockReportIsFeedbackNotAnUndo() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.isModerationReportingAvailable = true
        runtime.moderationReportError = MarmotKitError.CannotReportSelf
        let reporter = await Self.loadedReporter(runtime)

        await reporter.block(accountIdHex: Self.alice, reporting: true)

        #expect(reporter.blockedUsers.isBlocked(accountID: Self.alice))
        #expect(reporter.notice?.kind == .failure)
        #expect(reporter.notice?.message == L10n.string("You can’t report yourself."))
    }

    @Test func anOlderNoticeTimerNeverHidesANewerNotice() async {
        let reporter = await Self.loadedReporter(FakeMarmotRuntime(accounts: []))
        let first = ModerationReportNotice(kind: .success, title: "first", message: nil)
        let second = ModerationReportNotice(kind: .success, title: "second", message: nil)
        reporter.present(first)
        reporter.present(second)

        reporter.dismissNotice(first.id)
        #expect(reporter.notice == second)

        reporter.dismissNotice(second.id)
        #expect(reporter.notice == nil)
    }
}
