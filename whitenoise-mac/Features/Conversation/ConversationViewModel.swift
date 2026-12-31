import Foundation
import MarmotKit
import Observation

enum ConversationFeatureError: Equatable {
    case unavailable(String)
    case staleWindow
}

private struct PollVoteAttempt {
    let id: UUID
    let selection: [String]
}

/// Where the "New messages" divider sits: the first row MarmotKit reported unread when the
/// conversation opened. Captured once per open and never moved, so marking rows read while the
/// user reads does not slide the divider down under them.
struct ConversationUnreadDivider: Equatable {
    let messageIdHex: String
    let unreadCount: UInt64
}

/// How a `ConversationViewModel.jump(to:)` ended. Only `notFound` says the message itself is gone;
/// `failed` is the window or storage failing, and a retry later can still land.
enum ConversationJumpOutcome: Equatable {
    case landed
    /// MarmotKit no longer holds the target (deleted or expired since it was found), or never did.
    case notFound
    /// Stale twice, cancelled, closed, busy: the message may well still exist.
    case failed
}

nonisolated enum BlockedConversationPresentation {
    /// Removes rows authored by blocked accounts and strips a blocked author's quoted content
    /// from otherwise-visible replies. The complete MarmotKit snapshot remains untouched so an
    /// unblock can immediately re-project the same window without another database read.
    static func timelineRecords(
        snapshot: ConversationWindowSnapshotFfi,
        blockedAccountIDs: Set<String>
    ) -> [TimelineMessageRecordFfi] {
        guard !blockedAccountIDs.isEmpty else { return snapshot.messages.map(\.timeline) }
        return snapshot.messages.compactMap { message in
            var timeline = message.timeline
            guard !blockedAccountIDs.contains(timeline.sender.lowercased()) else { return nil }
            if let replyAuthor = message.references.replyAuthor?.lowercased(),
                blockedAccountIDs.contains(replyAuthor)
            {
                timeline.replyPreview = nil
            }
            return timeline
        }
    }
}

/// A weak path back to a `ConversationViewModel` for the models it builds in its own `init`,
/// before `self` can be captured.
@MainActor
private final class ConversationWindowReference {
    weak var model: ConversationViewModel?
}

/// One screen-scoped, complete conversation projection. Every accepted update replaces the
/// snapshot wholesale; the view never assembles a transcript from independently timed reads.
@MainActor
@Observable
final class ConversationViewModel {
    let account: AccountItem
    let groupIdHex: String
    /// Images for this conversation's NIP-30 custom emoji, in message text and reactions.
    let customEmojiImages: CustomEmojiImageStore
    /// The public Nostr events this conversation's messages link, for their preview cards.
    let nostrEventPreviews: NostrEventPreviewStore
    /// The account's sticker packs and images; nil only where no account scope built this model.
    let stickers: StickerLibrary?
    /// The account's emoji sets, whose installed emoji the pickers offer.
    let emojiSets: EmojiSetLibrary?
    /// Sends custom emoji messages and reactions into this chat.
    let customEmojiSender: ConversationCustomEmojiSender
    /// AI agents in this chat: their items, the answers and controls sent to them, open threads.
    let agents: AgentChatModel
    /// Search within this conversation's history; ends when the conversation goes away.
    let search: ConversationSearchViewModel
    /// Dictation into this conversation's composer; cancelled when the conversation goes away,
    /// so words spoken for one chat never land in another's draft.
    let dictation: ComposerDictationController
    /// Translate / Show Original for this chat's messages. Goes with the conversation, so a result
    /// still on its way when the chat closes or the account switches is never applied.
    let translation: MessageTranslationViewModel
    /// Single active voice-note playback owner for this conversation; advances only on natural
    /// completion and tears down cleanly when the conversation closes or switches.
    let voicePlayback: ConversationVoicePlaybackCoordinator
    /// Translate for this chat's composer draft. Goes with the conversation, so a translation still
    /// on its way when the chat closes or the account switches is never offered or applied.
    let composerTranslation: ComposerTranslationViewModel
    /// The account's language downloads, which outlive this conversation.
    let translationDownloads: TranslationDownloadsViewModel?
    /// On-device transcripts of this conversation's received recordings; cancelled and dropped when
    /// the conversation goes away, so no transcript outlives its chat or its account.
    let audioTranscriptions: AudioTranscriptionsViewModel
    /// The one thing in the account's chats that may be making sound: Read Aloud or a voice message.
    let playbackFocus: MessagePlaybackFocus
    /// The account's Read Aloud, shared by its chats so a passage goes on when its chat is left.
    let readAloud: ReadAloudViewModel
    /// No account scope handed one over, so this conversation made its own, which goes with it.
    @ObservationIgnored private let ownsReadAloud: Bool
    /// Keep this chat’s editor unavailable while the recording’s Send action prepares its take.
    var isSendingRecordedTake = false
    /// Why the last press of the composer's mic did not start a recording, until dismissed or the
    /// next press. Scoped to this conversation, so it goes away with the chat it was said in.
    private(set) var voiceRecordingNotice: VoiceRecordingStartFailure?
    /// Why the last thing asked for in this conversation did not happen (a reaction, an edit, an
    /// answered invitation), shown above the composer or whatever stands in its place.
    var actionFailure: String?
    private(set) var snapshot: ConversationWindowSnapshotFfi?
    /// Rows observe just the identity assets, not every timeline or reaction update.
    private(set) var identityAvatars: [String: AvatarAssetFfi] = [:]
    private(set) var isLoading = false
    /// True while a page, a jump, or a return to the latest is in flight on the active
    /// subscription. Keyed by `ObjectIdentifier(subscription)` because `page`, `jump`, and
    /// `returnToLatest` run on caller-owned tasks (`MessengerShellView` / transcript) that
    /// `stopWindow()` cannot cancel: a subscription-blind counter would leave `isPaging == true`
    /// and block paging in a reopened window while the superseded command unwinds.
    var isPaging: Bool {
        let counts = windowCommandsInFlightBySubscription
        guard let subscription else { return false }
        return (counts[ObjectIdentifier(subscription)] ?? 0) > 0
    }

    private var windowCommandsInFlightBySubscription: [ObjectIdentifier: Int] = [:]
    private(set) var error: ConversationFeatureError?
    /// Why a chat that has shown nothing yet could not be opened. The model keeps trying, so this
    /// goes away by itself.
    var openingFailure: String? {
        guard !hasPresentedWindow, case .unavailable(let reason) = error else { return nil }
        return reason
    }
    /// Set from the first snapshot of an open that MarmotKit anchored on the first unread row.
    private(set) var unreadDivider: ConversationUnreadDivider?
    /// True once a snapshot has been handed to the snapshot observer, i.e. the transcript renders
    /// this window's rows rather than whatever it showed before.
    private(set) var hasPresentedWindow = false
    /// The messages the transcript currently reports on screen, for paging. Ignored by
    /// observation: the transcript writes it as it scrolls and no view renders from it.
    @ObservationIgnored private(set) var visibleMessageIds: Set<String> = []
    /// Whether the transcript is scrolled to its end, as the transcript measures it: neither a tall last
    /// message partly on screen nor a hidden row after the last one shown can be told from the ids. Nil until
    /// the transcript shows the window.
    @ObservationIgnored private var isAtBottom: Bool?
    /// The visible messages the reader has actually reached (`timelineReadableMessageIds`), empty
    /// until the open has landed. Read marking, including when the app regains focus, uses these.
    @ObservationIgnored private(set) var readableMessageIds: Set<String> = []
    /// In-flight votes keyed by poll message id, drawn over MDK's tally until a snapshot projects
    /// the same selection or the vote fails.
    private(set) var pendingPollSelections: [String: [String]] = [:]
    /// Every vote per poll message that has not failed or been confirmed by a snapshot, oldest
    /// first. A failed vote falls back to the newest survivor rather than to whatever it replaced,
    /// which may itself have failed in the meantime.
    @ObservationIgnored private var pollVoteAttempts: [String: [PollVoteAttempt]] = [:]
    /// The open "View votes" sheet's model, if any. Re-read from the start whenever a snapshot
    /// reprojects its poll's row.
    private(set) var pollVotes: PollVotesViewModel?
    /// The poll row as the last installed snapshot projected it, to tell a reprojection of that
    /// row from a snapshot that left it unchanged.
    @ObservationIgnored private var pollVotesRecord: TimelineMessageRecordFfi?
    /// The open reaction details popover's model, if any. Re-read on every installed revision,
    /// because the window carries only a bounded reactor preview: a changed reactor list need not
    /// change the row.
    private(set) var reactionDetails: MessageReactionsViewModel?
    /// Long messages the reader opened with "Read more". Kept here rather than in the bubble, whose
    /// state goes with its table cell when the row scrolls away.
    private(set) var expandedBodies = ExpandedMessageBodies()
    /// User-toggled Markdown `<details>` disclosure states, kept per message id so they survive
    /// hover-driven `.textSelectable` rebuilds and transcript cell recycling without widening
    /// observation across unrelated bubbles.
    @ObservationIgnored let markdownDetailsExpansion = MarkdownDetailsExpansionStore()
    /// A blocked leave's cancel in flight (MarmotKit 0.15 `cancelLeave`), and why the last one failed.
    private(set) var isCancellingLeave = false
    /// Failed sends with a discard in flight, so a second click on Remove is dropped.
    @ObservationIgnored private var discardingMessageIds: Set<String> = []
    private(set) var cancelLeaveFailure: String?
    /// ReInit post-quantum successor status for a reinitialized chat, read on chat open because
    /// MDK computes the day-elapsed transition on read.
    private(set) var reinitSuccessorStatus: ReInitSuccessorStatusFfi?
    private(set) var isDismissingReinitNotice = false
    private(set) var dismissReinitNoticeFailure: String?

    @ObservationIgnored private let runtime: any MarmotRuntime
    @ObservationIgnored private let productAnalytics: ProductAnalyticsRecorder?
    @ObservationIgnored private var subscription: ConversationWindowSubscription?
    @ObservationIgnored private var subscriptionTask: Task<Void, Never>?
    @ObservationIgnored private var reinitStatusTask: Task<Void, Never>?
    @ObservationIgnored private var snapshotObserver: (@MainActor (ConversationWindowSnapshotFfi) async -> Void)?
    @ObservationIgnored private var capturesUnreadDivider = false
    @ObservationIgnored private var agentAutoExpand = AgentAutoExpandTracker()
    /// Subscription-scoped counts for in-flight history navigation commands (`page(.older)` and
    /// `jump(to:)`) run on caller-owned tasks that `stopWindow()` cannot cancel, so a stream echo
    /// still suppresses agent auto-expand within the active opening without leaking into a reopen.
    @ObservationIgnored private var historyNavigationCommandsInFlightBySubscription: [ObjectIdentifier: Int] = [:]

    init(
        account: AccountItem,
        groupIdHex: String,
        runtime: any MarmotRuntime,
        productAnalytics: ProductAnalyticsRecorder? = nil,
        stickers: StickerLibrary? = nil,
        emojiSets: EmojiSetLibrary? = nil,
        isBlocked: @escaping @MainActor (_ accountIdHex: String) -> Bool = { _ in false },
        mayFetchLinkPreviews: @escaping @MainActor () -> Bool = { LinkPreviewPreference.shared.showsPreviews },
        agentRequests: AgentRequestLedger? = nil,
        dictationEngine: DictationEngine = .live,
        dictationSettlements: DictationSettlements? = nil,
        translationSettings: MessageTranslationSettingsViewModel? = nil,
        translationDownloads: TranslationDownloadsViewModel? = nil,
        audioTranscriptionEngine: AudioTranscriptionEngine = .live,
        audioTranscriptions: AudioTranscriptionsViewModel? = nil,
        readAloud: ReadAloudViewModel? = nil,
        playbackFocus: MessagePlaybackFocus? = nil,
        makeReadAloudSpeaker: @escaping @MainActor () -> any ReadAloudSpeaking = { SystemReadAloudSpeaker() },
        readAloudVoices: @escaping @MainActor () -> [ReadAloudVoice] = { ReadAloudVoice.installed() },
        isRecordingVoiceMessage: @escaping @MainActor () -> Bool = { false }
    ) {
        self.account = account
        self.groupIdHex = groupIdHex
        self.runtime = runtime
        self.productAnalytics = productAnalytics
        self.stickers = stickers
        self.emojiSets = emojiSets
        let customEmojiImages = CustomEmojiImageStore(
            accountId: account.id,
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            runtime: runtime
        )
        self.customEmojiImages = customEmojiImages
        self.nostrEventPreviews = NostrEventPreviewStore(
            accountRef: account.accountRef,
            runtime: runtime,
            mayFetch: mayFetchLinkPreviews,
            isBlocked: isBlocked
        )
        self.customEmojiSender = ConversationCustomEmojiSender(
            accountRef: account.accountRef, groupIdHex: groupIdHex, runtime: runtime, images: customEmojiImages)
        self.search = ConversationSearchViewModel(
            runtime: runtime,
            accountRef: account.accountRef,
            groupIdHex: groupIdHex
        )
        let dictation = ComposerDictationController(engine: dictationEngine, settlements: dictationSettlements)
        self.dictation = dictation
        self.audioTranscriptions = audioTranscriptions ?? AudioTranscriptionsViewModel(engine: audioTranscriptionEngine)
        self.agents = AgentChatModel(groupIdHex: groupIdHex, ledger: agentRequests)
        // The translation model reads each message's current revision from this model's window;
        // the reference is filled in once `self` exists.
        let windowReference = ConversationWindowReference()
        self.translation = MessageTranslationViewModel(
            target: translationSettings?.targetLanguage ?? MessageTranslationSettingsViewModel.appLanguage(),
            isAvailable: { [weak translationSettings] in translationSettings?.isAvailable ?? true },
            isAutomatic: { [weak translationSettings] in
                translationSettings?.isAutomatic(inChat: groupIdHex) ?? false
            },
            visibleMessageIds: { windowReference.model?.visibleMessageIds ?? [] },
            source: { messageId in windowReference.model?.translationSource(messageId: messageId) }
        )
        let playbackFocus = playbackFocus ?? MessagePlaybackFocus()
        self.playbackFocus = playbackFocus
        self.voicePlayback = ConversationVoicePlaybackCoordinator(playbackFocus: playbackFocus)
        self.ownsReadAloud = readAloud == nil
        self.readAloud =
            readAloud
            ?? ReadAloudViewModel(
                source: { messageId in windowReference.model?.translationSource(messageId: messageId) },
                playbackFocus: playbackFocus,
                voices: readAloudVoices,
                makeSpeaker: makeReadAloudSpeaker,
                // The microphone would take the spoken passage into the take or the transcript.
                isMicrophoneBusy: { dictation.isActive || isRecordingVoiceMessage() }
            )
        self.composerTranslation = ComposerTranslationViewModel(settings: translationSettings)
        self.translationDownloads = translationDownloads
        windowReference.model = self
    }

    /// The revision of a message the window holds, for translation's stale-result check.
    func translationSource(messageId: String) -> MessageTranslationSource? {
        guard let record = snapshot?.messages.first(where: { $0.timeline.messageIdHex == messageId })?.timeline
        else { return nil }
        return MessageTranslationSource(plaintext: record.plaintext, isDeleted: record.deleted)
    }

    /// What the pickers and composer can send here: the built-ins, the account's installed set
    /// emoji, then emoji this window already holds, each shortcode once.
    var customEmojiSendables: [CustomEmojiSendable] {
        CustomEmojiSendCatalog.sendables(
            installed: emojiSets?.installedEmoji ?? [],
            chat: CustomEmojiChatCatalog.entries(snapshot?.messages.map(\.timeline) ?? [])
        )
    }

    /// Whether the header says this chat's leave is blocked and MDK will cancel it here.
    var canCancelBlockedLeave: Bool {
        snapshot?.header.capabilities.canCancelLeave == true
    }

    /// Cancels a blocked leave on this device. The conversation subscription delivers the rejoined
    /// state; `refresh` re-reads anything else that shows the leave (group info).
    func cancelBlockedLeave(refresh: () async -> Void = {}) async {
        guard !isCancellingLeave else { return }
        isCancellingLeave = true
        cancelLeaveFailure = nil
        defer { isCancellingLeave = false }
        let outcome = await BlockedLeaveCancellation.perform(
            cancelLeave: { [runtime, account, groupIdHex] in
                try await runtime.cancelLeave(accountRef: account.accountRef, groupIdHex: groupIdHex)
            },
            refresh: refresh
        )
        cancelLeaveFailure = BlockedLeaveCancellation.failureMessage(for: outcome)
    }

    func refreshReinitSuccessorStatus() async {
        guard let details = try? await runtime.groupDetails(accountRef: account.accountRef, groupIdHex: groupIdHex)
        else { return }
        reinitSuccessorStatus = details.group.successorStatus
    }

    func dismissReinitSuccessorNotice() async {
        guard !isDismissingReinitNotice else { return }
        isDismissingReinitNotice = true
        dismissReinitNoticeFailure = nil
        defer { isDismissingReinitNotice = false }
        do {
            try await runtime.dismissReinitSuccessorNotice(accountRef: account.accountRef, groupIdHex: groupIdHex)
            await refreshReinitSuccessorStatus()
        } catch {
            dismissReinitNoticeFailure = UserFacingError.message(for: error)
        }
    }

    func start(mode: ConversationOpenModeFfi = .automatic, messageIdHex: String? = nil) {
        stopWindow()
        isLoading = snapshot == nil
        unreadDivider = nil
        capturesUnreadDivider = true
        agentAutoExpand = AgentAutoExpandTracker()
        let timing = productAnalytics?.beginTiming()
        subscriptionTask = Task { [weak self] in
            await self?.runSubscription(
                mode: mode,
                messageIdHex: messageIdHex,
                timing: timing
            )
        }
    }

    /// The conversation is going away: its window, the custom emoji images and event previews
    /// still loading, and any recording still being transcribed.
    func stop() {
        stopWindow()
        reactionDetails?.cancel()
        reactionDetails = nil
        customEmojiImages.cancelAll()
        nostrEventPreviews.cancelAll()
        customEmojiSender.stop()
        search.end()
        // Words the person already stopped dictating keep settling into this chat's draft.
        dictation.leave()
        translation.stop()
        voicePlayback.stop()
        composerTranslation.stop()
        audioTranscriptions.cancelAll()
        if ownsReadAloud {
            readAloud.end()
        } else {
            readAloud.conversationDidClose(groupIdHex: groupIdHex)
        }
    }

    /// Ends the window subscription only, so `start` can reopen it without restarting emoji loads.
    private func stopWindow() {
        if !windowCommandsInFlightBySubscription.isEmpty {
            windowCommandsInFlightBySubscription.removeAll()
        }
        historyNavigationCommandsInFlightBySubscription.removeAll()
        subscriptionTask?.cancel()
        subscriptionTask = nil
        reinitStatusTask?.cancel()
        reinitStatusTask = nil
        if let subscription {
            self.subscription = nil
            let runtime = runtime
            Task { await runtime.cancelConversationWindow(subscription: subscription) }
        }
    }

    func setSnapshotObserver(
        _ observer: (@MainActor (ConversationWindowSnapshotFfi) async -> Void)?
    ) async {
        let observedSubscription = subscription
        snapshotObserver = observer
        if let snapshot, let observer {
            await observer(snapshot)
            guard !Task.isCancelled, self.subscription === observedSubscription else { return }
            hasPresentedWindow = true
        }
    }

    /// Shows the window this model holds once more, after a change that MarmotKit sends no new window
    /// for: another nickname, or someone blocked or unblocked.
    func presentAgain() async {
        guard let snapshot, let snapshotObserver else { return }
        await snapshotObserver(snapshot)
    }

    func setVisibleMessageIds(_ ids: Set<String>, isAtBottom: Bool) {
        visibleMessageIds = ids
        self.isAtBottom = isAtBottom
    }

    /// Whether MarmotKit's window follows the tail. An unread open, a jump and any page that
    /// reported a visible anchor retain their anchor instead, and a retained window can stop
    /// taking arrivals even when its newest row is the conversation's newest message; the
    /// transcript re-attaches it with `returnToLatest` once the reader reaches that foot.
    var isFollowingTail: Bool {
        snapshot?.anchor.kind == .latest
    }

    func setReadableMessageIds(_ ids: Set<String>) {
        readableMessageIds = ids
    }

    /// Pages the window. `visibleAnchorMessageIdHex`, a message the reader can see, is reported
    /// first with `set_visible_anchor`: MarmotKit keeps the window around that row when a page
    /// passes its 200-row cap, and without it a capped page keeps the opening anchor and stops
    /// advancing while the has-more flag stays true. The transcript keeps the reader's place
    /// itself, by message identity, so nothing here depends on how the window grew.
    @discardableResult
    func page(
        _ direction: ConversationPageDirectionFfi,
        count: UInt32 = 50,
        visibleAnchorMessageIdHex: String? = nil
    ) async -> Bool {
        guard !isPaging, let subscription, let initialSnapshot = snapshot else { return false }
        if direction == .older, initialSnapshot.hasMoreBefore != true { return false }
        if direction == .newer, initialSnapshot.hasMoreAfter != true { return false }
        let streamGeneration = initialSnapshot.revision.generation
        let isOlderPage = direction == .older
        beginWindowCommand(for: subscription, isHistoryNavigation: isOlderPage)
        defer { endWindowCommand(for: subscription, isHistoryNavigation: isOlderPage) }
        // Commands run while the subscription's receive loop keeps installing replacements, so
        // each step quotes the newest installed revision rather than the reply it awaited: a
        // background update that landed in between supersedes that reply. One stale reply is
        // retried from the current snapshot, unless the window was re-anchored meanwhile (the
        // reader returned to the latest): paging that window would undo the move. Cancelling the
        // Swift caller does not undo an accepted MDK move, so a received reply still installs as
        // long as `subscription` remains active.
        let anchorKind = initialSnapshot.anchor.kind
        var remainingStaleRetries = 1
        while !Task.isCancelled, self.subscription === subscription {
            do {
                if let visibleAnchorMessageIdHex, let revision = snapshot?.revision {
                    // A viewport move over the same rows: install it for its revision, but do not
                    // re-present 200 unchanged rows — the page reply right after carries the rows.
                    let anchorSnapshot = try await subscription.setVisibleAnchor(
                        revision: revision,
                        messageIdHex: visibleAnchorMessageIdHex,
                        timeoutMs: 0
                    )
                    guard self.subscription === subscription else { return false }
                    await install(
                        anchorSnapshot,
                        for: subscription,
                        presents: false,
                        isHistoryNavigation: isOlderPage,
                        expectedStreamGeneration: streamGeneration
                    )
                }
                guard !Task.isCancelled, self.subscription === subscription, let revision = snapshot?.revision else {
                    return false
                }
                let pageSnapshot = try await subscription.page(
                    revision: revision,
                    direction: direction,
                    count: count,
                    timeoutMs: 0
                )
                guard self.subscription === subscription else { return false }
                await install(
                    pageSnapshot,
                    for: subscription,
                    isHistoryNavigation: isOlderPage,
                    expectedStreamGeneration: streamGeneration
                )
                return true
            } catch is CancellationError {
                return false
            } catch MarmotKitError.ConversationWindowStale {
                guard self.subscription === subscription else { return false }
                guard snapshot?.anchor.kind == anchorKind else { return false }
                guard remainingStaleRetries > 0 else {
                    if !Task.isCancelled { self.error = .staleWindow }
                    return false
                }
                remainingStaleRetries -= 1
            } catch {
                guard self.subscription === subscription else { return false }
                if !Task.isCancelled {
                    self.error = .unavailable(UserFacingError.message(for: error))
                }
                return false
            }
        }
        return false
    }

    /// Moves the window to a message. A stale reply (an arrival replaced the window meanwhile,
    /// likeliest while searching a busy chat) is retried once from the current snapshot, as
    /// `returnToLatest` does. Counts as a window command, so a page cannot start over it: holding
    /// ⌘G in a search fires a jump per step, and a page quoting the same revision would leave one
    /// of the two stale. Cancelling the caller's task stops stale retries, but an accepted jump
    /// reply still installs onto the live subscription because MDK has already moved the window.
    @discardableResult
    func jump(to messageIdHex: String) async -> ConversationJumpOutcome {
        guard let subscription else { return .failed }
        let streamGeneration = snapshot?.revision.generation
        beginWindowCommand(for: subscription, isHistoryNavigation: true)
        defer { endWindowCommand(for: subscription, isHistoryNavigation: true) }
        var remainingStaleRetries = 1
        while !Task.isCancelled, self.subscription === subscription, let revision = snapshot?.revision {
            do {
                let jumpedSnapshot = try await subscription.jumpToMessage(
                    revision: revision,
                    messageIdHex: messageIdHex,
                    timeoutMs: 0
                )
                guard self.subscription === subscription else { return .failed }
                await install(
                    jumpedSnapshot,
                    for: subscription,
                    isHistoryNavigation: true,
                    expectedStreamGeneration: streamGeneration
                )
                guard self.subscription === subscription else { return .failed }
                return .landed
            } catch is CancellationError {
                return .failed
            } catch MarmotKitError.ConversationWindowStale {
                guard self.subscription === subscription else { return .failed }
                guard remainingStaleRetries > 0 else {
                    if !Task.isCancelled { self.error = .staleWindow }
                    return .failed
                }
                remainingStaleRetries -= 1
            } catch {
                guard self.subscription === subscription else { return .failed }
                if !Task.isCancelled {
                    self.error = .unavailable(UserFacingError.message(for: error))
                }
                return Self.isMissingTarget(error) ? .notFound : .failed
            }
        }
        return .failed
    }

    /// The errors MarmotKit raises for a jump target it does not hold: one that disappeared
    /// (deleted, expired) and one that was never a message of this window.
    private static func isMissingTarget(_ error: Error) -> Bool {
        switch error as? MarmotKitError {
        case .ConversationWindowMessageNotRetained, .ConversationWindowInvalidTarget: true
        default: false
        }
    }

    /// Re-attaches the window to the tail. Not gated on `isPaging`: it is the reader's explicit
    /// move (a send, the jump-to-latest button), and a page racing it will not retry over it. A
    /// stale reply is retried once from the current snapshot, as a page's is.
    func returnToLatest() async {
        guard let subscription else { return }
        let streamGeneration = snapshot?.revision.generation
        beginWindowCommand(for: subscription, isHistoryNavigation: false)
        defer { endWindowCommand(for: subscription, isHistoryNavigation: false) }
        var remainingStaleRetries = 1
        while !Task.isCancelled, self.subscription === subscription, let revision = snapshot?.revision {
            do {
                let latestSnapshot = try await subscription.returnToLatest(revision: revision, timeoutMs: 0)
                guard self.subscription === subscription else { return }
                await install(
                    latestSnapshot,
                    for: subscription,
                    expectedStreamGeneration: streamGeneration
                )
                return
            } catch is CancellationError {
                return
            } catch MarmotKitError.ConversationWindowStale {
                guard self.subscription === subscription else { return }
                guard remainingStaleRetries > 0 else {
                    if !Task.isCancelled { self.error = .staleWindow }
                    return
                }
                remainingStaleRetries -= 1
            } catch {
                guard self.subscription === subscription else { return }
                if !Task.isCancelled {
                    self.error = .unavailable(UserFacingError.message(for: error))
                }
                return
            }
        }
    }

    private func beginWindowCommand(for subscription: ConversationWindowSubscription, isHistoryNavigation: Bool) {
        let id = ObjectIdentifier(subscription)
        windowCommandsInFlightBySubscription[id, default: 0] += 1
        if isHistoryNavigation {
            historyNavigationCommandsInFlightBySubscription[id, default: 0] += 1
        }
    }

    private func endWindowCommand(for subscription: ConversationWindowSubscription, isHistoryNavigation: Bool) {
        let id = ObjectIdentifier(subscription)
        if let count = windowCommandsInFlightBySubscription[id] {
            windowCommandsInFlightBySubscription[id] = count > 1 ? count - 1 : nil
        }
        if isHistoryNavigation, let count = historyNavigationCommandsInFlightBySubscription[id] {
            historyNavigationCommandsInFlightBySubscription[id] = count > 1 ? count - 1 : nil
        }
    }

    /// Sends a text of its own, as a reply to `replyingTo` when one is open.
    func sendText(_ text: String, replyingTo targetMessageId: String? = nil) async throws {
        let clientToken = UUID().uuidString.lowercased()
        if let targetMessageId {
            _ = try await runtime.replyToMessageWithClientToken(
                accountRef: account.accountRef,
                groupIdHex: groupIdHex,
                targetMessageId: targetMessageId,
                text: text,
                clientToken: clientToken
            )
        } else {
            _ = try await runtime.sendTextWithClientToken(
                accountRef: account.accountRef,
                groupIdHex: groupIdHex,
                text: text,
                clientToken: clientToken
            )
        }
    }

    /// Sends a new poll, as a reply to `replyingTo` when one is open. MDK 0.13 accepts polls in
    /// direct conversations as well as groups; 0.17 carries the reply's `e`/`q` tags on the poll.
    func createPoll(_ submission: PollDraft.Submission, replyingTo targetMessageId: String? = nil) async throws {
        _ = try await runtime.createTaggedPoll(
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            question: submission.question,
            options: submission.options,
            pollType: submission.pollType,
            endsAt: submission.endsAt,
            messageTags: MessageReplyTags.tags(replyingTo: targetMessageId)
        )
    }

    /// Removes a failed own send from this device. Nothing is published: a delete would tell the
    /// group about a message nobody received. The row leaves the timeline through the window's
    /// next snapshot.
    ///
    /// `purgeMedia` receives the ciphertext hashes of the send's encrypted media, so the host's
    /// decrypted copies go with it. Returns the message to show when the send could not be
    /// discarded, or `nil`.
    func discardFailedSend(messageIdHex: String, purgeMedia: ([String]) async -> Void) async -> String? {
        guard !discardingMessageIds.contains(messageIdHex) else { return nil }
        discardingMessageIds.insert(messageIdHex)
        defer { discardingMessageIds.remove(messageIdHex) }
        do {
            let result = try await runtime.discardFailedSend(
                accountRef: account.accountRef, groupIdHex: groupIdHex, messageIdHex: messageIdHex)
            switch result.outcome {
            case .discarded:
                if !result.mediaCiphertextSha256.isEmpty { await purgeMedia(result.mediaCiphertextSha256) }
                return nil
            case .stillSending:
                return L10n.string("This message may still be sending. Try again in a moment.")
            case .notFailedSend:
                // It was retried or delivered after the menu opened; there is nothing to discard.
                return nil
            }
        } catch is CancellationError {
            return nil
        } catch {
            return UserFacingError.message(for: error)
        }
    }

    /// Toggles `optionId` in this account's selection and publishes the whole new selection. The
    /// choice is tracked as pending until MDK confirms it; a failed vote restores whatever pending
    /// selection was active before it and rethrows.
    func votePoll(option optionId: String, messageIdHex: String, poll: MessagePoll, now: Date = .now) async throws {
        guard !messageIdHex.isEmpty, PollPresentation.isOpen(poll, now: now) else { return }
        let currentSelection = pendingPollSelections[messageIdHex] ?? poll.localSelection
        guard
            let selection = PollPresentation.toggledSelection(
                current: currentSelection,
                option: optionId,
                kind: poll.kind,
                optionOrder: poll.options.map(\.id)
            )
        else { return }
        let attempt = PollVoteAttempt(id: UUID(), selection: selection)
        pollVoteAttempts[messageIdHex, default: []].append(attempt)
        pendingPollSelections[messageIdHex] = selection
        do {
            _ = try await runtime.castPollVote(
                accountRef: account.accountRef,
                groupIdHex: groupIdHex,
                pollEventId: messageIdHex,
                optionIds: selection
            )
        } catch {
            discardFailedPollVote(attempt, messageIdHex: messageIdHex)
            throw error
        }
    }

    /// Opens the "View votes" sheet for one poll. `poll` is MDK's tally for the row, without any
    /// in-flight local vote drawn over it: the sheet lists what MDK has projected.
    func showPollVotes(messageIdHex: String, poll: MessagePoll) {
        pollVotes?.cancel()
        pollVotesRecord = snapshot?.messages.first { $0.timeline.messageIdHex == messageIdHex }?.timeline
        let model = PollVotesViewModel(
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            pollEventId: messageIdHex,
            poll: poll,
            runtime: runtime
        )
        // Started before the sheet is presented, so its first frame shows the read in flight
        // rather than an empty list.
        model.start()
        pollVotes = model
    }

    func dismissPollVotes() {
        pollVotes?.cancel()
        pollVotes = nil
        pollVotesRecord = nil
    }

    /// Opens the reaction details popover for one message, discarding the model (and any read in
    /// flight) of a popover opened for another message.
    func showReactionDetails(messageIdHex: String) {
        guard reactionDetails?.messageIdHex != messageIdHex else { return }
        reactionDetails?.cancel()
        let model = MessageReactionsViewModel(
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            messageIdHex: messageIdHex,
            viewerAccountIdHex: account.accountIdHex,
            runtime: runtime
        )
        // Started before the popover is presented, so its first frame shows the read in flight.
        model.start()
        reactionDetails = model
    }

    /// Opens a collapsed message in place, for as long as this conversation's transcript lives.
    func expandBody(messageIdHex: String) {
        expandedBodies.insert(messageIdHex)
    }

    /// The search's current match is drawn whole so its marked words are on screen; it stays open
    /// once the search moves on or closes, rather than collapsing again and re-heighting under the
    /// reader. A match short enough to be drawn whole anyway is recorded too, which changes nothing.
    func searchMatchDidChange(to messageIdHex: String?) {
        guard let messageIdHex else { return }
        expandBody(messageIdHex: messageIdHex)
    }

    /// Closes the popover for `messageIdHex`. A close for a message whose popover was already
    /// replaced by another one leaves that other one alone.
    func dismissReactionDetails(messageIdHex: String) {
        guard reactionDetails?.messageIdHex == messageIdHex else { return }
        reactionDetails?.cancel()
        reactionDetails = nil
    }

    func localSendStatus(clientToken: String) async throws -> LocalSendStatusFfi? {
        try await FFIExecutor.run { [runtime, account, groupIdHex] in
            try runtime.localSendStatus(
                accountRef: account.accountRef,
                groupIdHex: groupIdHex,
                clientToken: clientToken
            )
        }
    }

    /// Loads accepted edit versions from the durable projection. The cursor is the oldest
    /// version already shown, matching MarmotKit's stable `(edited_at, message_id)` ordering.
    func editHistory(
        messageIdHex: String,
        before: TimelineEditVersionFfi?,
        limit: UInt32 = 100
    ) async throws -> TimelineEditHistoryPageFfi {
        try await FFIExecutor.run { [runtime, account, groupIdHex] in
            try runtime.messageEditHistory(
                accountRef: account.accountRef,
                groupIdHex: groupIdHex,
                targetMessageIdHex: messageIdHex,
                beforeEditedAt: before?.editedAt,
                beforeMessageIdHex: before?.messageIdHex,
                limit: limit
            )
        }
    }

    /// Follows MarmotKit's window for as long as the conversation is open. MarmotKit ends a window for
    /// good when it replaces the worker behind it, and an open can fail, so this keeps opening another.
    /// The rows already shown stay on screen meanwhile.
    private func runSubscription(
        mode: ConversationOpenModeFfi,
        messageIdHex: String?,
        timing: ProductAnalyticsRecorder.Timing?
    ) async {
        var target = (mode: mode, messageIdHex: messageIdHex)
        var rows = 50
        // Times the wait for the chat to open, so only the first attempt counts.
        var timing = timing
        var isTargetMissing = false
        var retry = StreamRetryDelay()
        while !Task.isCancelled {
            do {
                try await followWindow(mode: target.mode, messageIdHex: target.messageIdHex, rows: rows) {
                    productAnalytics?.recordTiming(.timelineWindow, since: timing)
                    timing = nil
                    isTargetMissing = false
                    retry.reset()
                }
            } catch {
                guard !Task.isCancelled else { return }
                productAnalytics?.recordTiming(.timelineWindow, since: timing, outcome: .failure)
                timing = nil
                self.error = .unavailable(UserFacingError.message(for: error))
                isLoading = false
                isTargetMissing = isTargetMissing || Self.isMissingTarget(error)
            }
            guard !Task.isCancelled else { return }
            if let ended = subscription {
                subscription = nil
                await runtime.cancelConversationWindow(subscription: ended)
            }
            try? await retry.wait()
            if isTargetMissing {
                target = (.latest, nil)
            } else if let readerPlace {
                target = readerPlace
            }
            // As large as the window that closed: an open agent thread is drawn from the rows under its
            // task, whose own row can be far above the ones on screen.
            rows = max(rows, snapshot?.messages.count ?? 0)
        }
    }

    /// Where to reopen the window so the rows it had are in the new one too: the newest messages when
    /// the reader is at the end of the chat, else around its middle row, since MarmotKit puts the message
    /// it opens at in the middle. Nil until the transcript shows the window, which then opens where it was
    /// first asked to.
    private var readerPlace: (mode: ConversationOpenModeFfi, messageIdHex: String?)? {
        guard let snapshot, !snapshot.messages.isEmpty, let isAtBottom else { return nil }
        if isAtBottom, !snapshot.hasMoreAfter { return (.latest, nil) }
        return (.message, snapshot.messages[(snapshot.messages.count - 1) / 2].timeline.messageIdHex)
    }

    /// Opens one window and installs its snapshots until MarmotKit ends it. `didOpen` runs once the
    /// first one is installed.
    private func followWindow(
        mode: ConversationOpenModeFfi,
        messageIdHex: String?,
        rows: Int,
        didOpen: () -> Void
    ) async throws {
        let subscription = try await runtime.openConversationWindow(
            accountRef: account.accountRef,
            groupIdHex: groupIdHex,
            mode: mode,
            messageIdHex: messageIdHex,
            initialRows: UInt32(rows),
            timeoutMs: 0
        )
        // `subscriptionTask` is owned and cancelled synchronously by `stopWindow()`.
        guard !Task.isCancelled else {
            await runtime.cancelConversationWindow(subscription: subscription)
            return
        }
        self.subscription = subscription
        guard let initial = runtime.conversationWindowSnapshot(subscription: subscription) else {
            // It closed before it could be read.
            throw MarmotKitError.ConversationWindowClosed
        }
        let streamGeneration = initial.revision.generation
        await install(
            initial,
            for: subscription,
            expectedStreamGeneration: streamGeneration
        )
        guard !Task.isCancelled, self.subscription === subscription else { return }
        didOpen()

        while let replacement = try await runtime.nextConversationWindowSnapshot(subscription: subscription) {
            guard !Task.isCancelled, self.subscription === subscription else { return }
            guard replacement.revision.generation == streamGeneration else { return }
            await install(
                replacement,
                for: subscription,
                expectedStreamGeneration: streamGeneration
            )
            guard !Task.isCancelled, self.subscription === subscription else { return }
        }
    }

    private func install(
        _ replacement: ConversationWindowSnapshotFfi,
        for subscription: ConversationWindowSubscription,
        presents: Bool = true,
        isHistoryNavigation: Bool = false,
        expectedStreamGeneration: String? = nil
    ) async {
        guard self.subscription === subscription else { return }
        if let expectedStreamGeneration, replacement.revision.generation != expectedStreamGeneration {
            return
        }
        let subscriptionID = ObjectIdentifier(subscription)
        // MarmotKit delivers a command's result both as its reply and as a stream echo, in either
        // order. Each `openConversationWindow` carries a fresh `revision.generation`, so equal or
        // older sequences are dropped within the same generation while a reopened subscription with
        // a new generation replaces the previous window.
        if let current = snapshot, current.revision.generation == replacement.revision.generation {
            guard replacement.revision.sequence > current.revision.sequence else { return }
        }
        snapshot = replacement
        var avatars: [String: AvatarAssetFfi] = [:]
        for identity in replacement.identities {
            avatars[identity.accountIdHex] = identity.avatarAsset
        }
        if avatars != identityAvatars { identityAvatars = avatars }
        voicePlayback.reconcile(presentMessageIDs: Self.liveMessageIDs(in: replacement))
        if capturesUnreadDivider {
            capturesUnreadDivider = false
            unreadDivider = Self.unreadDivider(in: replacement)
            readAloud.conversationDidOpen(
                groupIdHex: groupIdHex,
                firstUnreadMessageId: replacement.readState.unreadCount > 0
                    ? replacement.readState.firstUnreadMessageIdHex : nil)
        }
        let hasHistoryCommand = (historyNavigationCommandsInFlightBySubscription[subscriptionID] ?? 0) > 0
        let autoExpandedIds = agentAutoExpand.messageIdsToExpand(
            from: replacement,
            localAccountIdHex: account.accountIdHex,
            isHistoryNavigation: isHistoryNavigation || hasHistoryCommand
        )
        for messageIdHex in autoExpandedIds {
            expandedBodies.insert(messageIdHex)
        }
        if replacement.header.lifecycle == .reinitialized {
            reinitStatusTask?.cancel()
            reinitStatusTask = Task { [weak self] in
                await self?.refreshReinitSuccessorStatus()
            }
        }
        clearProjectedPollSelections(in: replacement)
        reprojectPollVotes(in: replacement)
        reactionDetails?.refresh()
        translation.reconcile()
        readAloud.reconcile()
        error = nil
        isLoading = false
        if presents, let snapshotObserver {
            await snapshotObserver(replacement)
            guard self.subscription === subscription else { return }
            if let latestSnapshot = snapshot {
                voicePlayback.reconcile(presentMessageIDs: Self.liveMessageIDs(in: latestSnapshot))
            }
            hasPresentedWindow = true
        }
    }

    private static func liveMessageIDs(in snapshot: ConversationWindowSnapshotFfi) -> Set<String> {
        Set(snapshot.messages.compactMap { $0.timeline.deleted ? nil : $0.timeline.messageIdHex })
    }

    private static func unreadDivider(in snapshot: ConversationWindowSnapshotFfi) -> ConversationUnreadDivider? {
        guard snapshot.anchor.kind == .firstUnread,
            snapshot.readState.unreadCount > 0,
            let messageIdHex = snapshot.readState.firstUnreadMessageIdHex
        else { return nil }
        return ConversationUnreadDivider(messageIdHex: messageIdHex, unreadCount: snapshot.readState.unreadCount)
    }

    /// Forgets one failed vote. Only the newest vote owns the overlay, so an older failure leaves
    /// it alone; the newest failing hands the overlay to the latest vote still standing, or clears
    /// it so MDK's own tally shows.
    private func discardFailedPollVote(_ attempt: PollVoteAttempt, messageIdHex: String) {
        guard var attempts = pollVoteAttempts[messageIdHex],
            let index = attempts.firstIndex(where: { $0.id == attempt.id })
        else { return }
        let wasCurrent = index == attempts.index(before: attempts.endIndex)
        attempts.remove(at: index)
        pollVoteAttempts[messageIdHex] = attempts.isEmpty ? nil : attempts
        if wasCurrent {
            pendingPollSelections[messageIdHex] = attempts.last?.selection
        }
    }

    /// Drops each in-flight vote once MDK projects the same selection, so the overlay never
    /// outlives the vote it stands in for.
    private func clearProjectedPollSelections(in snapshot: ConversationWindowSnapshotFfi) {
        guard !pendingPollSelections.isEmpty else { return }
        for message in snapshot.messages {
            let id = message.timeline.messageIdHex
            guard let pending = pendingPollSelections[id], let poll = message.timeline.poll,
                Set(poll.localSelection) == Set(pending)
            else { continue }
            pendingPollSelections[id] = nil
            pollVoteAttempts[id] = nil
        }
    }

    /// Refreshes the open "View votes" list when this snapshot carries its poll's row and the row
    /// changed. A snapshot whose window no longer holds the row says nothing about it, so the list
    /// stays as it is. An unchanged row can still hide a change in who voted for what (two voters
    /// swapping options), which the model's own poll-response observation covers.
    private func reprojectPollVotes(in snapshot: ConversationWindowSnapshotFfi) {
        guard let pollVotes,
            let record = snapshot.messages.first(where: { $0.timeline.messageIdHex == pollVotes.pollEventId })?
                .timeline,
            record != pollVotesRecord
        else { return }
        pollVotesRecord = record
        pollVotes.reproject(poll: record.deleted ? nil : record.poll.map(MessagePoll.init(projection:)))
    }
}

extension ConversationViewModel {
    /// Shows why a recording did not start, or clears an earlier notice once one does.
    func showVoiceRecordingNotice(_ notice: VoiceRecordingStartFailure?) {
        voiceRecordingNotice = notice
    }

    func dismissVoiceRecordingNotice() {
        voiceRecordingNotice = nil
    }

    /// Runs something the user asked for here and shows the failure it returns, if any. Asking for
    /// something new clears the last failure; finishing it does not, so an action that succeeds
    /// cannot take down the failure of another that was running beside it.
    func attempt(_ action: () async -> String?) async {
        actionFailure = nil
        if let failure = await action() { actionFailure = failure }
    }
}

/// Decides which long agent responses stay unfolded ("Read more" bypassed) for one open of a
/// conversation:
/// - On opening a chat, unread agent responses (`readState`) start unfolded while already-viewed
///   responses stay folded.
/// - While the chat stays open, newly arriving agent responses at the tail (live arrivals or
///   paging newer) start unfolded, while older rows loaded by paging up or jumping to history stay
///   folded.
/// - Returning to the chat opens a fresh `ConversationViewModel` whose `readState` has those rows
///   marked read, so everything previously viewed folds automatically.
nonisolated struct AgentAutoExpandTracker {
    private var hasObservedInitialSnapshot = false
    private var isViewingHistoricalWindow = false
    private var agentAccountIds: Set<String> = []
    private var seenMessageIds: Set<String> = []

    mutating func messageIdsToExpand(
        from snapshot: ConversationWindowSnapshotFfi,
        localAccountIdHex: String,
        isHistoryNavigation: Bool
    ) -> [String] {
        let localKey = localAccountIdHex.lowercased()
        let records = snapshot.messages.map(\.timeline)

        // Recognise any agent in this window (`D-175`: any sender of kind 1201 items or tagged
        // agent words).
        for record in records {
            let senderKey = record.sender.lowercased()
            guard senderKey != localKey else { continue }
            if record.kind == AgentItem.itemKind || record.agentItem != nil
                || MessageAgentContext.make(record: record)?.isAgentWords == true
            {
                agentAccountIds.insert(senderKey)
            }
        }

        func isAgentResponse(_ record: TimelineMessageRecordFfi) -> Bool {
            guard !record.deleted,
                record.kind != AgentItem.itemKind,
                record.kind != AgentItem.requestKind,
                record.agentItem == nil
            else { return false }
            let senderKey = record.sender.lowercased()
            guard senderKey != localKey else { return false }
            return agentAccountIds.contains(senderKey)
                || MessageAgentContext.make(record: record)?.isAgentWords == true
        }

        var expanded: [String] = []
        if !hasObservedInitialSnapshot {
            hasObservedInitialSnapshot = true
            isViewingHistoricalWindow = snapshot.anchor.kind == .message && snapshot.hasMoreAfter
            if snapshot.readState.unreadCount > 0 {
                let firstUnreadKey = snapshot.readState.firstUnreadMessageIdHex?.lowercased()
                let lastReadKey = snapshot.readState.lastReadMessageIdHex?.lowercased()
                let firstUnreadIndex = firstUnreadKey.flatMap { id in
                    records.firstIndex { $0.messageIdHex.lowercased() == id }
                }
                let lastReadIndex = lastReadKey.flatMap { id in
                    records.firstIndex { $0.messageIdHex.lowercased() == id }
                }
                for (index, record) in records.enumerated() where isAgentResponse(record) {
                    let isUnread: Bool
                    if let firstUnreadIndex {
                        isUnread = index >= firstUnreadIndex
                    } else if let lastReadIndex {
                        isUnread = index > lastReadIndex
                    } else if let lastReadTimelineAt = snapshot.readState.lastReadTimelineAt {
                        isUnread =
                            record.timelineAt >= lastReadTimelineAt
                            && record.messageIdHex.lowercased() != lastReadKey
                    } else {
                        isUnread = !snapshot.readState.initialized && !snapshot.readState.manuallyMarkedUnread
                    }
                    if isUnread {
                        expanded.append(record.messageIdHex)
                    }
                }
            }
        } else if isHistoryNavigation {
            // Once the reader jumps into or pages into older history, paging forward through
            // already-viewed history must not auto-expand old responses until the window reaches
            // the live tail again.
            if snapshot.hasMoreAfter {
                isViewingHistoricalWindow = true
            }
        } else {
            let returnedToLiveTail = snapshot.anchor.kind == .latest || !snapshot.hasMoreAfter
            let allowsAutoExpand = !isViewingHistoricalWindow || snapshot.anchor.kind == .latest
            if allowsAutoExpand {
                let firstSeenIndex = records.firstIndex { seenMessageIds.contains($0.messageIdHex) }
                for (index, record) in records.enumerated()
                where !seenMessageIds.contains(record.messageIdHex) && isAgentResponse(record) {
                    // Any newly arriving message that sits after at least one already-seen row
                    // (rather than being prepended above the oldest seen row) is a live or newer-page
                    // arrival, regardless of 1-second `timelineAt` ties, clock skew, or local pending
                    // id replacement.
                    let isPrependedOlderRow = firstSeenIndex.map { index < $0 } ?? false
                    if !isPrependedOlderRow {
                        expanded.append(record.messageIdHex)
                    }
                }
            }
            if returnedToLiveTail {
                isViewingHistoricalWindow = false
            }
        }

        for record in records {
            seenMessageIds.insert(record.messageIdHex)
        }

        return expanded
    }
}
