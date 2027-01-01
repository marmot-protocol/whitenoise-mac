import AVFoundation
import AppKit
import MarmotKit
import OSLog
import SwiftUI

/// Where the jump-to-latest button floats over the transcript's trailing corner.
private enum JumpToLatestLayout {
    static let size: CGFloat = 36
    /// On the conversation's side line, with the composer's end and the sent bubbles.
    static let trailing: CGFloat = TranscriptRowHighlight.transcriptSideMargin
    /// Above the composer's top edge.
    static let composerGap: CGFloat = 12
    /// The least room above the window's bottom edge, when nothing is measured below the transcript.
    static let minimumBottomInset: CGFloat = 18

    /// The same in selection mode: the marks sit at the leading edge (M-213), so nothing on the
    /// trailing side needs clearing.
    static func trailingInset(isSelecting: Bool) -> CGFloat {
        trailing
    }

    /// Above the footer: the composer, or whatever stands in its place.
    static func bottomInset(isSelecting: Bool, composerHeight: CGFloat) -> CGFloat {
        // The footer is measured in every mode, selection's own bar included, so the button clears
        // whatever stands in the composer's place.
        max(minimumBottomInset, composerHeight + composerGap)
    }

    /// The button's place over the transcript, for the hover actions it covers.
    static func floatingControl(isSelecting: Bool, composerHeight: CGFloat) -> TranscriptFloatingControl {
        TranscriptFloatingControl(
            size: CGSize(width: size, height: size),
            trailingInset: trailingInset(isSelecting: isSelecting),
            bottomInset: bottomInset(isSelecting: isSelecting, composerHeight: composerHeight))
    }
}

/// How bringing a message on screen ended.
private enum MessageRevealOutcome: Equatable {
    /// Scrolling to it; the id is the scroll request's.
    case shown(requestId: UUID)
    /// The message is gone, or the transcript does not draw it.
    case unavailable
    /// The window could not move there right now; the message may still exist.
    case failed
}

/// What an open search must re-read the chat's history for: a change to its newest message.
private struct ConversationSearchHistoryKey: Equatable {
    let updatedAt: Date?
    let preview: String
}

private struct TranscriptOpeningKey: Equatable {
    let chatId: String
    let model: ObjectIdentifier
    /// The window was presented and its messages are in. A chat brought in twice, as on a profile
    /// switch, counts as presented after the first pass, whose messages only the second puts in.
    let isShown: Bool
}

private struct PendingNavigationKey: Equatable {
    let requestId: UUID?
    let hasPresentedWindow: Bool
}

struct ConversationView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(\.locale) private var locale
    @Environment(\.timestampReferenceDate) private var timestampReferenceDate
    @Environment(\.openURL) private var openURL
    @Environment(SessionState.self) private var session
    @Environment(\.endingGroupIds) private var endingGroupIds
    @Environment(\.isBulkLeavingChats) private var isBulkLeavingChats
    /// The window's policy, whose Lockdown Mode is the Mac's own.
    @Environment(\.mediaAutoDownloadPolicy) private var windowMediaPolicy
    /// Whether the transcript is scrolled to the foot of its content, as the table reports it.
    @State private var isPinnedToBottom = false
    /// Whether an open subagent thread is scrolled to its own foot. Kept apart from
    /// `isPinnedToBottom`, the main chat's, which a thread never moves.
    @State private var isThreadAtBottom = false
    /// The floating date at the top of the transcript (iOS's pinned date).
    @State private var pinnedDate = TranscriptPinnedDate()
    /// The open's starting scroll (the unread divider, the newest message, or a search target).
    /// The open has landed once the table confirms it applied this request; until then neither
    /// paging nor read marking acts on what is on screen.
    @State private var openingRequestId: UUID?
    @State private var hasLanded = false
    @State private var coveredFindToRefresh: ObjectIdentifier?
    /// The model whose opening position has been applied; a new open gets its own.
    @State private var openedModel: ObjectIdentifier?
    @State private var isFileImporterPresented = false
    @State private var isPollComposerPresented = false
    /// The open "Forward To" sheet's model, built when the workspace opens a forward and dropped
    /// when it closes one.
    @State private var forwardModel: MessageForwardViewModel?
    @State private var isFileDropTargeted = false
    /// The files staging batches could not attach, shown as failed tiles in the staging strip.
    /// Each batch adds to them (`ComposerAttachmentRejections.merging`), so a later pick of other
    /// files does not take away the reason an earlier file was refused; a tile goes when it is
    /// dismissed, the message is sent, or a later batch stages that same file. Batches overlap (a
    /// second drop while the first is still preparing) and finish in any order, which merging makes
    /// harmless: tiles follow the order batches finish in, not the order they were picked, and no
    /// generation token is wanted to put them back in pick order.
    @State private var attachmentRejections: ComposerAttachmentRejections?
    /// Isolated composer panel/overlay state (mentions, emoji picker, `+` menu, expand pill,
    /// dictation insertion). Mutated by composer controls and read only by composer leaves so
    /// typing, voice ticks, and panel toggles never invalidate `ConversationView.body`.
    @State private var composerPanels = ComposerPanelState()
    /// The transcript's own photo gallery, for a photo the window-wide viewer cannot show: an
    /// own send still going out, which MDK holds no slot for yet.
    @State private var imageGallery: MessageImageGalleryPresentation?
    /// A video opened from a bubble, while the chat's shared media is read to open it in the
    /// window-wide viewer. Leaving the chat drops it, which cancels the read.
    @State private var pendingBubbleMedia: MessageImageGalleryPresentation?
    /// The Shared Media library is pushed over Chat Info in the inspector.
    @State private var isSharedMediaLibraryPresented = false
    /// Chat Info has finished sliding in; the toolbar's ✕ waits for it (M-148).
    @State private var isChatInfoSettledOpen = false
    @State private var sharedMediaCategory: SharedMediaLibraryCategory = .media
    /// Hover-scoped text-selection gate for chat bubbles. Not read by `body` — bubbles
    /// register local `isSelectable` state so hover only updates the previous and active row
    /// (whitenoise-mac#397).
    @State private var hoverSelectionCoordinator = ConversationHoverSelectionCoordinator()
    @State private var composerFocusRequester = ComposerFocusRequester()
    /// True during a live scroll (the user dragging or flinging). Read marking waits for it to end.
    @State private var isActivelyScrolling = false
    /// Edge-triggered paging state so a stationary viewport cannot oscillate between older and
    /// newer pages in a bounded sparse window.
    @State private var pagingState = TimelinePaginationEdgeState()
    /// Revision generation of the window `pagingState` belongs to; a replaced window resets it.
    @State private var pagingWindowGeneration: String?
    /// A viewport or foot report arrived while `model.isPaging` was true (for example when
    /// MarmotKit delivered the page snapshot on the stream before returning the command reply) and
    /// needs one post-page re-evaluation once `model.isPaging` clears.
    @State private var deferredViewportCheckDuringPaging = false
    /// Whether `reachedFoot` flipped true while `model.isPaging` was true.
    @State private var deferredReachedFootDuringPaging = false
    /// Synchronous token for an active `requestPageIfNeeded` task, closing the pre-`Task` window
    /// before `model.isPaging` flips true.
    @State private var activePageTaskToken: UUID?
    /// Synchronous token for an active `returnToLatest()` task, preventing duplicate tail
    /// re-attachments.
    @State private var activeReturnToLatestToken: UUID?
    /// Brings the latest search match on screen. Each one waits for the one before it, because two
    /// window jumps quoting the same revision would leave the loser stale.
    @State private var searchRevealTask: Task<Void, Never>?
    /// The search this view opened. Conversation models outlive a chat switch, so the switch ends
    /// it: coming back reopens the transcript at its landing, where a stale cursor would mislead.
    @State private var openedSearch: ConversationSearchViewModel?
    /// Measured height of the conversation footer (composer and notices), fed into
    /// `TranscriptRow.footer` so the newest message rests above the composer while scrolled
    /// messages pass behind it.
    @State private var floatingComposerHeight: CGFloat = 68
    /// How far the window's toolbar reaches over the top of the transcript, measured against the
    /// window (`WindowToolbarOverlapReader`); nil until first measured. macOS 26 and later only.
    @State private var transcriptToolbarOverlap: CGFloat?
    @State private var inspectorPresentation = ConversationInspectorPresentation()
    let chat: ChatItem
    let model: ConversationViewModel
    let chatListModel: ChatListViewModel
    let attachmentModel: AttachmentViewModel
    let safetyModel: GroupSafetyViewModel
    let disbandModel: GroupDisbandViewModel
    let accountDevicesModel: GroupAccountDevicesViewModel
    /// For the "bringing earlier messages from another device" notice over the composer.
    let deviceLinking: DeviceLinkingViewModel
    let blockedUsersModel: BlockedUsersViewModel
    /// Avatar bytes for the snapshot's identities, so the mention picker draws the same pictures
    /// the transcript does.
    let avatarAssets: AvatarAssetStore
    /// Owned by `MessengerShellView` so it outlives this view.
    @Binding var isDeletingMessageSelection: Bool
    /// The window's one media viewer, drawn over the whole window (M-155); none outside it.
    @Environment(SharedMediaViewerHost.self) private var mediaViewer: SharedMediaViewerHost?

    /// Chat Info is asked for: the window's minimum makes room for it from this moment.
    private var wantsInspector: Bool {
        workspace.wantsChatInfoPane
    }

    /// Opens Settings → Preferences, where the Quick Reactions the emoji panel offers are edited.
    /// Set with `onOpenPreferences(_:)`, so it rides along whichever initializer builds the view.
    var openPreferences: () -> Void = {}
    /// The selection the open Delete confirmation describes: asked for by the selection bar,
    /// shown by the toolbar, which stays when the bar leaves with selection mode (M-1).
    @State private var pendingSelectionDeletion: SelectedMessagesDeletion?

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { inspectorPresentation.isShown },
            set: { presented in
                if presented {
                    // Chat Info opens only from its toolbar and menu actions, which open it
                    // directly. This setter is reached when AppKit shows the collapsed column on its
                    // own: a drag from the window's edge where its hidden divider sits, or the window
                    // growing again after a resize collapsed it. That opened Chat Info by accident,
                    // so the column is put back instead.
                    guard !wantsInspector, let window = ConversationWindowIdentity.window else { return }
                    DispatchQueue.main.async { [weak window] in
                        guard !wantsInspector else { return }
                        InspectorCollapse.collapseNow(in: window)
                    }
                } else if wantsInspector {
                    // At once, not sliding: the pane's content is gone on the first frame of a
                    // slide, which would only widen the chat over an empty strip (M-148).
                    inspectorPresentation.dismissVisibleInspector(
                        in: ConversationWindowIdentity.window, workspace: workspace)
                }
            }
        )
    }

    private var mediaAutoDownloadPolicy: MediaAutoDownloadPolicy {
        MediaAutoDownloadPolicy(
            isPendingInvitation: chat.pendingConfirmation,
            blockedAccountIDs: blockedUsersModel.blockedAccountIDs,
            isBlockListKnown: blockedUsersModel.isKnown,
            automaticPermission: session.accountScope?.attachmentPolicy.effectivePermission
                ?? AttachmentAutomaticPermissionFfi(images: false, videos: false, audio: false, files: false),
            isLockdownModeEnabled: windowMediaPolicy.isLockdownModeEnabled || LockdownModeMonitor.shared.isEnabled
        )
    }

    private var isBlockedDirectPeer: Bool {
        chat.directPeerAccountIdHex.map {
            blockedUsersModel.isBlocked(accountID: $0)
        } ?? false
    }

    private var canUseComposer: Bool {
        chat.canUseComposer && !isBlockedDirectPeer
    }

    /// Whether a file dropped on the conversation would join the draft: never behind a notice
    /// that replaces the composer, and never into an edit, which keeps the message's media.
    private var canAcceptFileDrop: Bool {
        canUseComposer && !model.isSendingRecordedTake && workspace.editingMessageContext == nil
    }

    private var messengerContext: MessengerCommandContext {
        MessengerCommandContext(
            workspace: workspace,
            accountID: workspace.activeAccountId ?? "",
            chatNotifications: session.accountScope?.chatNotifications,
            selectedConversation: { model },
            isMessengerWindowTarget: { true }
        )
    }

    /// Escape ends message selection unless the sidebar's chat selection, focused sidebar search,
    /// or an open media viewer owns Escape first.
    private var escapeEndsMessageSelection: Bool {
        session.accountScope?.chatListSelection.isActive != true
            && session.accountScope?.globalMessageSearch.isFieldFocused != true
            && imageGallery == nil
            && mediaViewer?.content == nil
    }

    var body: some View {
        @Bindable var workspace = workspace
        // Agent items in a loaded subagent thread go to that thread, and every agent row carries
        // its presses and its thread's state (`AgentTranscript`).
        let agentTranscript = model.agents.transcript(
            displayItems: workspace.transcript.displayItems,
            localAccountIdHex: model.account.accountIdHex
        )
        let displayItems = agentTranscript.mainItems
        // A subagent's thread fills the pane in the main chat's place (`AgentThreadBar`).
        let openThreadId = model.agents.threadPath.last
        let agentSlashCommands = slashCommands(in: agentTranscript)
        let agentActions = model.agents.actions(
            memberCount: model.snapshot?.header.memberCount,
            isDirect: chat.isDirect,
            directPeerAccountIdHex: chat.directPeerAccountIdHex,
            localAccountIdHex: model.account.accountIdHex,
            uninterruptibleAgents: agentTranscript.uninterruptibleAgents,
            navigateToMessage: { targetMessageId in
                Task { await revealMessage(targetMessageId) }
            },
            insertCommand: { name, agentAccountIdHex in
                composerPanels.prependSlashCommand(
                    commandName: name,
                    agentAccountIdHex: agentAccountIdHex,
                    candidates: slashCommands(in: self.agentTranscript()),
                    isDirectChat: chat.isDirect,
                    in: workspace
                )
            },
            copyText: { workspace.copyText($0) }
        )
        let cellContext = TranscriptCellContext(
            conversationModel: ObjectIdentifier(model),
            mediaAutoDownloadPolicy: mediaAutoDownloadPolicy,
            canAnswerSecret: agentActions.canAnswerSecret,
            uninterruptibleAgents: agentActions.uninterruptibleAgents
        )
        let messageIDs = workspace.transcript.messageIDs
        let paging = workspace.transcript.paging
        let isLoadingInitialPage = !workspace.transcript.isLoaded
        let openingKey = TranscriptOpeningKey(
            chatId: chat.id, model: ObjectIdentifier(model),
            isShown: model.hasPresentedWindow && !isLoadingInitialPage)
        let pendingOutgoingRows = workspace.selectedOutgoingMessages
        let hasTranscriptMessages = !messageIDs.isEmpty || !pendingOutgoingRows.isEmpty
        let canOpenFind =
            (hasTranscriptMessages || paging.hasMoreBefore || paging.hasMoreAfter)
            && !workspace.isTimelineSelectionMode
        let rowContext = TranscriptRowContext(
            canVoteInPolls: canUseComposer,
            showsDebugMetadata: workspace.streamingDebugEnabled,
            isSelectionMode: workspace.isTimelineSelectionMode,
            localeIdentifier: locale.identifier,
            referenceDay: Calendar.current.ordinality(of: .day, in: .era, for: timestampReferenceDate) ?? 0,
            isDirect: chat.isDirect,
            directPeerAccountIdHex: chat.directPeerAccountIdHex
        )
        let searchMatchMessageId = model.search.isActive ? model.search.currentMatchMessageId : nil
        let searchHighlight = model.search.isActive ? MessageSearchHighlight(query: model.search.query) : nil
        let nativeScrollEdges = ConversationScrollEdges.areNative
        let transcriptRows = TranscriptRow.rows(
            displayItems: displayItems,
            paging: paging,
            pendingOutgoingRows: pendingOutgoingRows,
            unreadDividerMessageId: model.unreadDivider.map { agentTranscript.mainChatRow(for: $0.messageIdHex) },
            searchMatchMessageId: searchMatchMessageId,
            searchHighlight: searchHighlight,
            context: rowContext,
            expandedBodies: model.expandedBodies,
            footerHeight: max(28, floatingComposerHeight + TranscriptEdgeFadeContainer.composerClearance)
        )
        let threadRows = openThreadId.map { id in
            TranscriptRow.threadRows(
                agentTranscript.threads[id] ?? [],
                searchMatchMessageId: searchMatchMessageId,
                searchHighlight: searchHighlight,
                context: rowContext,
                expandedBodies: model.expandedBodies,
                footerHeight: max(28, floatingComposerHeight + TranscriptEdgeFadeContainer.composerClearance)
            )
        }
        let footer = ConversationFooter(
            chat: chat,
            model: model,
            deviceLinking: deviceLinking,
            blockedUsersModel: blockedUsersModel,
            moderationReporter: session.accountScope?.moderationReporter,
            isSelectionMode: workspace.isTimelineSelectionMode,
            isBlockedDirectPeer: isBlockedDirectPeer,
            declineInvite: { [workspace, chat, model, advisory = session.accountScope?.groupChangeAdvisory] confirm in
                await model.attempt {
                    await workspace.declineGroupInvite(for: chat, confirmAdminStepDown: confirm, advisory: advisory)
                }
            },
            isDecliningInvite: workspace.isDecliningGroupInvite,
            isAcceptingInvite: workspace.isAcceptingGroupInvite,
            measuredHeight: $floatingComposerHeight,
            selectionBar: workspace.isTimelineSelectionMode
                ? ConversationSelectionBar(
                    messenger: messengerContext,
                    chat: chat,
                    isDeletingSelection: isDeletingMessageSelection,
                    escapeEndsMessageSelection: escapeEndsMessageSelection,
                    requestDeletion: { pendingSelectionDeletion = $0 }
                )
                : nil,
            composer: {
                if isShowingThread {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.caption)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                        Text(L10n.string("Viewing a subagent’s thread. Messages sent here go to the main chat."))
                            .font(.caption)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                        Button(L10n.string("Back to Main Chat")) {
                            model.agents.scroll(TranscriptScrollRequest(target: .bottom), inThreads: [])
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background { GlassCapsuleBackground() }
                }
                if agentTranscript.hasAgentActivity || model.agents.failure != nil {
                    AgentActivityBar(
                        transcript: agentTranscript,
                        failure: model.agents.failure,
                        actions: agentActions,
                        onDismissFailure: model.agents.dismissFailure
                    )
                }
                ConversationComposerControls(
                    workspace: workspace,
                    chat: chat,
                    model: model,
                    avatarAssets: avatarAssets,
                    canUseComposer: canUseComposer,
                    isBlockedDirectPeer: isBlockedDirectPeer,
                    composerFocusRequester: composerFocusRequester,
                    attachmentRejections: $attachmentRejections,
                    onAttachFiles: { isFileImporterPresented = true },
                    onCreatePoll: { isPollComposerPresented = true },
                    onStageMediaAttachments: { stage in await stageMediaAttachments(stage) },
                    onJumpToNewest: jumpToNewest,
                    panels: composerPanels,
                    blockedUsersModel: blockedUsersModel,
                    composerOwnsEscape: composerOwnsEscape,
                    canShowEmojiPicker: canShowEmojiPicker,
                    agentSlashCommands: agentSlashCommands
                )
                .background {
                    SidebarSelectionComposerSurface().frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                }
            }
        )

        let showsJumpToLatest = hasLanded && !isPinnedToBottom && !isShowingThread
        let isSelecting = workspace.isTimelineSelectionMode
        ZStack {
            VStack(spacing: 0) {
                if model.search.isActive {
                    // No divider: the transcript's faded top band separates the bar from the rows.
                    ConversationSearchBar(model: model.search, onClose: closeSearch)
                }
                if let openThreadId {
                    AgentThreadBar(
                        task: agentTranscript.mainItems.first { $0.id == openThreadId }?.message
                            ?? agentTranscript.threads.values.lazy.flatMap { $0 }.first { $0.id == openThreadId },
                        isEmpty: (agentTranscript.threads[openThreadId] ?? []).isEmpty,
                        actions: agentActions,
                        onBack: model.agents.closeThread
                    )
                }

                let transcript = Group {
                    // From macOS 26 the table also stands behind an empty or loading chat: it
                    // hosts the composer, which has to be there before the first message is.
                    if hasTranscriptMessages || nativeScrollEdges {
                        ZStack {
                            // Behind the (then empty, transparent) table, so the footer and its
                            // pickers draw over it, and centred in the space above the footer.
                            if !hasTranscriptMessages {
                                ConversationPlaceholder(
                                    failure: model.openingFailure, isLoading: isLoadingInitialPage,
                                    isAwaitingInvitation: chat.pendingConfirmation
                                )
                                .padding(.bottom, nativeScrollEdges ? floatingComposerHeight : 0)
                                .allowsHitTesting(false)
                            }

                            // From macOS 26 the table runs under the toolbar, so messages scroll
                            // beneath its glass (M-20, M-38). A probe measures how far the
                            // toolbar reaches over it, against the window itself: this reader
                            // ignores the top safe area, so its own inset covers only part of a
                            // toolbar with a two-line title. A short ramp is added below that; rows
                            // are hidden under the toolbar and fade in across the ramp, and the
                            // table keeps the band out of what it reports as visible and lands
                            // below it. The pinned date's strip is faded only while the date shows.
                            // Under the Find or thread bar the table starts below them: the same
                            // ramp fades rows in right below the bar, so none is cut off by it.
                            GeometryReader { proxy in
                                // An `NSTableView`: rows measured once and cached, only visible rows
                                // hosted, and the reader's row held in place by explicit offset
                                // arithmetic whenever the window changes — see `TranscriptTableView`.
                                TranscriptTableView(
                                    rows: hasTranscriptMessages ? (threadRows ?? transcriptRows) : [],
                                    // The model changes this with the view it scrolls (`AgentChatModel`).
                                    // An empty table has nowhere to land; the open lands once the
                                    // first rows arrive, as it did when the table mounted with them.
                                    scrollRequest: hasTranscriptMessages ? model.agents.scrollRequest : nil,
                                    // Pin the foot only while the reader follows the live edge; a
                                    // thread holds its newest row in view as the subagent adds to it.
                                    followsBottom: threadRows != nil || (hasLanded && !paging.hasMoreAfter),
                                    onViewportChanged: viewportChanged,
                                    onLiveScrollChanged: { isScrolling in
                                        isActivelyScrolling = isScrolling
                                        pinnedDate.liveScrollChanged(isScrolling)
                                        if !isScrolling { markVisibleMessagesRead() }
                                    },
                                    onReaderScrolled: { deltaY, viewport in
                                        pinnedDate.readerScrolled()
                                        readerScrolled(deltaY: deltaY, viewport: viewport)
                                    },
                                    onScrollRequestApplied: scrollRequestApplied,
                                    bottomBar: nativeScrollEdges ? AnyView(footer) : nil,
                                    topObscuredHeight: nativeScrollEdges
                                        ? (transcriptToolbarOverlap ?? proxy.safeAreaInsets.top)
                                            + transcriptTopGap + TranscriptPinnedDateView.restingRampHeight : 0,
                                    topFadeRampHeight: nativeScrollEdges
                                        ? TranscriptPinnedDateView.restingRampHeight : 0,
                                    // Rows fade out before the footer's top edge, so none shows
                                    // through its glass. The footer is measured in every mode, so
                                    // a notice that remains visible during selection is cleared too.
                                    bottomObscuredHeight: floatingComposerHeight,
                                    // The jump button floats over the rows like the composer's
                                    // glass; only hover actions beneath it are withheld.
                                    floatingControl: showsJumpToLatest
                                        ? JumpToLatestLayout.floatingControl(
                                            isSelecting: isSelecting, composerHeight: floatingComposerHeight)
                                        : nil,
                                    // ⌘F with the transcript focused opens the same Find as the
                                    // header's button; not while selecting, which has its own Done
                                    // and Escape.
                                    onFind: {
                                        guard !isSelecting else { return false }
                                        openSearch()
                                        return true
                                    },
                                    // Chat Info's slide re-wraps the bubbles once, at the width
                                    // they end at, rather than on every step (M-148).
                                    trailingPaneWidth: inspectorPresented.wrappedValue
                                        ? MessagesLayout.chatInfoColumnWidth : 0,
                                    // The main chat and each thread get a table of their own, so
                                    // going into a thread and back starts each from its own scroll
                                    // request.
                                    contentID: openThreadId.map { "\(chat.id)/\($0)" } ?? chat.id,
                                    anchorsPosition: \.anchorsPosition,
                                    onTopRowChanged: { row, startsAbove in
                                        pinnedDate.day = row?.pinnedDay(startsAboveViewport: startsAbove)
                                    },
                                    holdsTop: TranscriptRow.holdsTop(from:to:),
                                    cellContext: cellContext,
                                    cell: { row in
                                        TranscriptRowCell(
                                            row: row,
                                            workspace: workspace,
                                            session: session,
                                            safetyModel: safetyModel,
                                            conversationModel: model,
                                            agentActions: agentActions,
                                            locale: locale,
                                            timestampReferenceDate: timestampReferenceDate,
                                            openURL: openURL,
                                            hoverSelectionCoordinator: hoverSelectionCoordinator,
                                            composerFocusRequester: composerFocusRequester,
                                            onOpenImageGallery: { gallery in
                                                openBubbleMedia(gallery)
                                            },
                                            onNavigateToMessage: { targetMessageId in
                                                Task { await revealMessage(targetMessageId) }
                                            },
                                            mediaAutoDownloadPolicy: mediaAutoDownloadPolicy
                                        )
                                    }
                                )
                                // Before macOS 26 the same, by identity: a fresh table per thread.
                                .id(nativeScrollEdges ? nil : openThreadId ?? "")
                                // A recording deleted, hidden from this device or moved out of the
                                // window stops being transcribed, and its transcript goes with it.
                                .background {
                                    AudioTranscriptionWindowObserver(
                                        workspace: workspace, transcriptions: model.audioTranscriptions)
                                }
                                .background {
                                    if nativeScrollEdges {
                                        WindowToolbarOverlapReader(overlap: $transcriptToolbarOverlap)
                                    }
                                }
                                .overlay(alignment: .top) {
                                    // Centred in the strip below the toolbar, over rows still
                                    // fading in, so it never covers a row at full contrast.
                                    if nativeScrollEdges {
                                        TranscriptPinnedDateView(model: pinnedDate, now: timestampReferenceDate)
                                            .frame(height: TranscriptPinnedDateView.bandHeight)
                                            .padding(
                                                .top, transcriptToolbarOverlap ?? proxy.safeAreaInsets.top)
                                    }
                                }
                            }
                            .ignoresSafeArea(.container, edges: nativeScrollEdges ? .top : [])
                            // The transcript under the toolbar would take clicks on its empty
                            // space; the band gives them back to the window, to drag it.
                            .overlay {
                                if nativeScrollEdges { WindowDragBand().ignoresSafeArea() }
                            }
                        }
                    } else {
                        ConversationPlaceholder(
                            failure: model.openingFailure, isLoading: isLoadingInitialPage,
                            isAwaitingInvitation: chat.pendingConfirmation)
                    }
                }
                .accessibilityIdentifier("conversation.transcript")
                // Before macOS 26 each chat gets a fresh table. From 26 the representable also
                // hosts the footer, whose composer keeps its identity across chats as it did as an
                // overlay, so it stays and builds a fresh table inside for each chat (`contentID`).
                .id(nativeScrollEdges ? nil : chat.id)
                // An arrival into a window the reader is at the foot of can change only
                // `hasMoreAfter`, with no row or viewport change to react to.
                .onChange(of: paging.hasMoreAfter) { _, _ in
                    handleFoot(reachedFoot: false)
                }
                .onChange(of: blockedUsersModel.blockedAccountIDs) { previous, current in
                    if !previous.subtracting(current).isEmpty {
                        model.customEmojiImages.clearBlockedHolds()
                    }
                }
                // Switching chats resets the per-chat state in the same handler that opens the
                // new window: a cached model can arrive already presented, in the same update as
                // the new chat id, and SwiftUI does not order two `onChange` handlers, so a
                // separate reset could run after the opening and leave the chat unlanded.
                .onChange(of: openingKey, initial: true) { previous, key in
                    if previous.chatId != key.chatId { resetForNewChat() }
                    applyOpeningPosition(key)
                }
                // Opening a chat puts the caret in its composer, ready to type — but only once the
                // saved draft is in place: a keystroke into the still-empty field would count as a
                // live edit and the restore would discard the saved draft for it. A chat with no
                // composer (pending invite, membership ended) leaves the request pending until
                // one appears.
                .task(
                    id: session.accountScope.map {
                        "\($0.chatNotifications.accountId):\(chat.id):\(ChatNotificationMode.isSupported(for: chat))"
                    }
                ) {
                    guard ChatNotificationMode.isSupported(for: chat) else { return }
                    await session.accountScope?.chatNotifications.loadIfNeeded(
                        groupIdHex: chat.id, expectedMuted: chat.muted)
                }
                .task(id: chat.id) {
                    if let accountId = workspace.activeAccountId {
                        await workspace.restoreComposerDraftIfNeeded(accountId: accountId, groupIdHex: chat.id)
                    }
                    guard !Task.isCancelled else { return }
                    // Keep keyboard focus in the sidebar list during arrow-key navigation (N03).
                    if !SettingsWindowIdentity.isKey,
                        ChatListRowClickPolicy.shouldFocusComposerOnChatOpen(
                            firstResponder: NSApp.keyWindow?.firstResponder
                        )
                    {
                        composerFocusRequester.request()
                    }
                }
                // Pressing Send scrolls to the live edge, off the send itself rather than off
                // the message it produces. Arrivals while following are pinned by the table, and
                // a new last row is not a send: a newer history page can end in an old message of
                // the reader's own. A window detached from the live edge is re-attached first,
                // the same path the jump-to-latest button takes. GIF and poll sends bypass
                // `sendDraft()` and call `jumpToNewest()` themselves.
                .onChange(of: workspace.outgoingSendScrollGeneration) { _, _ in
                    guard workspace.selectedChat?.id == chat.id else { return }
                    // The refused tiles belonged to the message that just went out. Cleared on
                    // the send rather than when the staged files leave the strip, which also
                    // happens when every file was refused and the failed tiles are all the user
                    // has. A batch still preparing keeps its claim: its result is about the next
                    // message.
                    if attachmentRejections?.chatId == chat.id {
                        attachmentRejections = nil
                    }
                    Task { await jumpToNewest() }
                }
                // Keyed on the window being presented too: a search can open a chat whose
                // projection has not delivered its first window, and the jump to the target
                // needs that window's revision. The task reruns once it is on screen.
                .task(
                    id: PendingNavigationKey(
                        requestId: workspace.pendingMessageNavigation?.requestId,
                        hasPresentedWindow: model.hasPresentedWindow
                    )
                ) {
                    guard model.hasPresentedWindow,
                        let target = workspace.pendingMessageNavigation,
                        target.groupId == chat.id
                    else { return }
                    mediaViewer?.dismiss()
                    imageGallery = nil
                    let outcome = await revealMessage(target.messageId)
                    guard !Task.isCancelled, workspace.pendingMessageNavigation == target else { return }
                    if !hasLanded {
                        if case .shown(let requestId) = outcome {
                            openingRequestId = requestId
                        } else {
                            // The jump could not bring the target into the window; the open
                            // stands where it is.
                            land()
                        }
                    }
                    if let query = target.searchQuery, case .shown = outcome {
                        openSearch(withQuery: query, anchorMessageId: target.messageId)
                    }
                    workspace.completePendingMessageNavigation(target)
                }
                // Find and message selection never stack. Find is
                // off while selecting, and entering selection puts an open Find bar away.
                .modifier(
                    ConversationSearchCommandModifier(
                        accountID: model.account.id,
                        chatID: chat.id,
                        model: model.search,
                        open: openSearch,
                        hasMessages: canOpenFind,
                        useSelectionForFind: { query in
                            openSearch(withQuery: query)
                        }
                    )
                )
                .onChange(of: workspace.isTimelineSelectionMode) { _, isSelecting in
                    if isSelecting, model.search.isActive { endSearch() }
                }
                .onChange(of: model.search.isActive ? model.search.currentMatchMessageId : nil) { _, messageId in
                    model.searchMatchDidChange(to: messageId)
                }
                .onChange(of: model.search.navigation) { _, navigation in
                    guard let navigation else { return }
                    revealSearchMatch(navigation)
                }
                .onChange(of: ConversationSearchHistoryKey(updatedAt: chat.updatedAt, preview: chat.preview)) {
                    guard model.search.isActive else { return }
                    if workspace.showsMessengerChrome {
                        coveredFindToRefresh = nil
                        model.search.historyDidChange()
                    } else {
                        // Keep only the identity of the Find whose history changed under Add Profile.
                        coveredFindToRefresh = ObjectIdentifier(model.search)
                    }
                }
                .onChange(of: workspace.showsMessengerChrome) { _, isVisible in
                    guard isVisible, let pending = coveredFindToRefresh else { return }
                    coveredFindToRefresh = nil
                    if pending == ObjectIdentifier(model.search) { model.search.historyDidChange() }
                }
                .onChange(of: model.search.isActive ? searchExclusions : nil) { _, exclusions in
                    if let exclusions { model.search.exclusions = exclusions }
                }
                .overlay(alignment: .top) {
                    // On earlier macOS the date floats over the unchanged transcript edge (T04, T12).
                    if !nativeScrollEdges {
                        TranscriptPinnedDateView(model: pinnedDate, now: timestampReferenceDate)
                            .frame(height: TranscriptPinnedDateView.bandHeight)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if showsJumpToLatest {
                        Button {
                            Task { await jumpToNewest() }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                                .frame(width: JumpToLatestLayout.size, height: JumpToLatestLayout.size)
                                .contentShape(Circle())
                                .wnFloatingGlass(in: Circle(), interactive: true)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("Jump to latest message"))
                        .padding(.trailing, JumpToLatestLayout.trailingInset(isSelecting: isSelecting))
                        .padding(
                            .bottom,
                            JumpToLatestLayout.bottomInset(
                                isSelecting: isSelecting, composerHeight: floatingComposerHeight)
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .overlay(alignment: .bottom) {
                    // From macOS 26 the footer is in the transcript's bottom accessory instead.
                    if !nativeScrollEdges {
                        footer
                    }
                }

                transcript.modifier(
                    ConversationComposerOverlays(
                        workspace: workspace,
                        session: session,
                        chat: chat,
                        model: model,
                        avatarAssets: avatarAssets,
                        panels: composerPanels,
                        isBlockedDirectPeer: isBlockedDirectPeer,
                        floatingComposerHeight: floatingComposerHeight,
                        canShowEmojiPicker: canShowEmojiPicker,
                        canShowAttachmentMenu: canShowAttachmentMenu,
                        agentSlashCommands: agentSlashCommands,
                        openPreferences: openPreferences
                    )
                )
            }
            .overlay {
                if let imageGallery {
                    MessageImageGalleryOverlay(presentation: imageGallery) {
                        self.imageGallery = nil
                    }
                    .transition(.opacity)
                    .zIndex(2)
                }
            }
            .task(id: pendingBubbleMedia) {
                guard let gallery = pendingBubbleMedia else { return }
                await resolveBubbleMedia(gallery)
            }
            .fileImporter(
                isPresented: $isFileImporterPresented,
                allowedContentTypes: OutgoingMediaAttachmentPolicy.fileImporterAllowedTypes,
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task { await stageMediaAttachments { await workspace.addMediaAttachments(from: urls) } }
                case .failure(let error):
                    model.actionFailure = UserFacingError.message(for: error)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                // Refuse drops whenever the composer is hidden: accepted files would
                // accumulate invisibly behind the replacement notice and could never be
                // sent. `addMediaAttachments` re-checks via
                // the same composer gate as defense in depth. An edit can't take attachments
                // either (its + menu and paste refuse them too), so it neither highlights nor
                // accepts a drop.
                guard canAcceptFileDrop else { return false }
                Task { await stageMediaAttachments { await workspace.addMediaAttachments(from: urls) } }
                return !urls.isEmpty
            } isTargeted: { isTargeted in
                isFileDropTargeted = isTargeted && canAcceptFileDrop
            }
            .overlay {
                if isFileDropTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(WNColor.borderPrimary, lineWidth: 2)
                        .padding(10)
                        .allowsHitTesting(false)
                }
            }
        }
        .background {
            if mediaViewer?.content != nil || imageGallery != nil {
                SidebarSelectionViewerAnchor {
                    if mediaViewer?.content != nil {
                        mediaViewer?.dismiss()
                        return true
                    }
                    guard imageGallery != nil else { return false }
                    imageGallery = nil
                    return true
                }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
        }
        // The conversation's one translation session, here rather than on the reused rows.
        .background { MessageTranslationHost(translation: model.translation, downloads: model.translationDownloads) }
        // The composer's, for drafts, into the language chosen for them.
        .background {
            ComposerTranslationHost(
                translation: model.composerTranslation, downloads: model.translationDownloads)
        }
        .conversationToolbar(
            messenger: messengerContext,
            chat: chatWithHeaderAvatar,
            model: model,
            metadata: workspace.conversationMetadataByChat[chat.id],
            isCatchingUp: session.accountScope?.recoveryStatus.isCatchingUp(groupIdHex: chat.id) == true,
            isGroupDetailsPresented: workspace.isGroupDetailsPresented,
            isDetailsPanePresented: workspace.isGroupDetailsPresented || workspace.contactDetailsTarget != nil,
            showsChatInfoClose: inspectorPresented.wrappedValue && isChatInfoSettledOpen,
            pushedChatInfoPage: ChatInfoPushedPage.current(
                in: workspace, sharedMedia: $isSharedMediaLibraryPresented, locale: locale),
            blockedUsersModel: blockedUsersModel,
            isGroupImagePickerPresented: $workspace.isGroupImagePickerPresented,
            onSearch: openSearch,
            onCloseSearch: closeSearch,
            // Find is off while selecting; the two never stack (see `searchCommand` above).
            canSearch: canOpenFind,
            pendingSelectionDeletion: $pendingSelectionDeletion,
            isDeletingSelection: $isDeletingMessageSelection
        )
        // Native trailing inspector beside the selected conversation (N06, #1042). Attached after
        // `.conversationToolbar` so the conversation toolbar stays cleanly scoped to the chat pane
        // and never triggers macOS toolbar overflow when the inspector animates open or closed.
        .onChange(of: wantsInspector, initial: true) { wasWanted, wants in
            inspectorPresentation.update(from: wasWanted, to: wants, in: ConversationWindowIdentity.window)
        }
        .inspector(isPresented: inspectorPresented) {
            // A member opened from chat info is pushed over it (N07), so Back returns to chat
            // info as it was left; a profile opened on its own is the root and closes instead.
            ChatInfoNavigationStack(
                contact: { workspace.contactDetailsTarget },
                showsChatInfo: workspace.isGroupDetailsPresented,
                chatInfoRestsAtTop: isSharedMediaLibraryPresented,
                chatInfo: {
                    GroupDetailsPane(
                        chat: chat,
                        conversationModel: model,
                        attachmentModel: attachmentModel,
                        safetyModel: safetyModel,
                        disbandModel: disbandModel,
                        accountDevicesModel: accountDevicesModel,
                        blockedUsersModel: blockedUsersModel,
                        isSharedMediaLibraryPresented: Binding(
                            get: { isSharedMediaLibraryPresented },
                            set: { isPresented in
                                if isPresented {
                                    pendingBubbleMedia = nil
                                    imageGallery = nil
                                }
                                isSharedMediaLibraryPresented = isPresented
                            }
                        ),
                        libraryEscapeAction: libraryEscapeAction,
                        viewerOrigin: mediaViewer?.content?.presentation.origin,
                        allowsEntryFocus: libraryAllowsEntryFocus,
                        sharedMediaCategory: $sharedMediaCategory,
                        onOpenSharedMediaViewer: { openSharedMediaViewer($0) }
                    )
                },
                contactDetails: { contact, isPushed in
                    ContactDetailsPane(
                        contact: contact,
                        blockedUsersModel: blockedUsersModel,
                        returnsToGroupInfo: isPushed
                    )
                }
            )
            // Chat Info's rows scroll under the toolbar and would take clicks on its empty space;
            // the band gives them back to the window, to drag it.
            .overlay { WindowDragBand().ignoresSafeArea() }
            .background(SplitColumnThicknessPin())
            .inspectorColumnWidth(MessagesLayout.chatInfoColumnWidth)
            .background {
                if inspectorPresented.wrappedValue && !isChatInfoSettledOpen {
                    ChatInfoSettledOpenProbe {
                        if inspectorPresented.wrappedValue { isChatInfoSettledOpen = true }
                    }
                }
            }
        }
        // The ✕ leaves with the first frame of closing, not the last.
        .onChange(of: inspectorPresented.wrappedValue) { _, isPresented in
            if !isPresented { isChatInfoSettledOpen = false }
        }
        .modifier(FollowsGroupChanges(workspace: workspace, chat: chat, model: model))
        .modifier(voicePlaybackLifecycleModifier(messageIDs: messageIDs))
        // Chat Info opens again at its root, and the window's viewer never outlives this chat.
        .onChange(of: workspace.isGroupDetailsPresented) { _, isPresented in
            if !isPresented { isSharedMediaLibraryPresented = false }
        }
        .onDisappear {
            model.voicePlayback.stop()
            mediaViewer?.dismiss()
        }
        .sheet(
            item: Binding(
                get: { workspace.messageInfoTarget },
                set: { workspace.messageInfoTarget = $0 }
            )
        ) { message in
            MessageInfoSheet(message: message)
        }
        .sheet(item: $forwardModel, onDismiss: { workspace.cancelForwarding() }) { forwardModel in
            MessageForwardSheet(
                model: forwardModel,
                chats: chatListModel.chats(
                    view: .chats,
                    nicknames: workspace.activeContactNicknames,
                    useWindow: false
                ),
                onClose: { workspace.cancelForwarding() }
            )
        }
        .onChange(of: workspace.isForwardPickerPresented, initial: true) { _, isPresented in
            forwardModel?.cancel()
            forwardModel = isPresented ? MessageForwardViewModel.live(workspace: workspace) : nil
            // Nothing left to forward (the messages scrolled out of the window, or the account
            // went away): close the forward rather than leave it open with no sheet.
            if isPresented, forwardModel == nil { workspace.cancelForwarding() }
        }
        .sheet(isPresented: $isPollComposerPresented) {
            PollComposerSheet(
                onSend: { submission in
                    try await ComposerPickerSend(workspace: workspace, conversation: model).poll(submission)
                    isPollComposerPresented = false
                    // Not a `sendDraft()`, so the send signal never moves; scroll to it here.
                    Task { await jumpToNewest() }
                },
                onCancel: { isPollComposerPresented = false }
            )
            .environment(\.locale, locale)
        }
        // Switching conversations or accounts must not leave the previous chat's overlays or
        // editors targeting a stale conversation (P07, #1042).
        .onChange(of: model.agents.threadPath.last) { pinnedDate.reset() }
        .onChange(of: chat.id) { _, _ in
            invalidateConversationPresentation()
        }
        .onChange(of: workspace.activeAccountId) { _, _ in
            invalidateConversationPresentation()
        }
        // New Chat replaces the sidebar but leaves this conversation mounted. Its Escape (back in
        // the compose flow) would lose to the selection's cancel shortcut, so the selection ends
        // as the user moves to the sidebar, the way chat-list selection ends when the list goes.
        .onChange(of: workspace.isNewChatComposerVisible) { _, isVisible in
            if isVisible {
                composerPanels.dismissAttachmentMenu()
                composerPanels.isComposerEmojiPickerPresented = false
                workspace.cancelMessageSelection()
            }
        }

    }

    private var composerOwnsEscape: Bool {
        !model.search.isActive && !workspace.isNewChatComposerVisible
            && session.accountScope?.globalMessageSearch.isFieldFocused != true && imageGallery == nil
            && mediaViewer?.content == nil && !workspace.isTimelineSelectionMode
    }

    private var canShowAttachmentMenu: Bool {
        canShowEmojiPicker && workspace.editingMessageContext == nil
    }

    private var canShowEmojiPicker: Bool {
        imageGallery == nil && mediaViewer?.content == nil
            && !workspace.isTimelineSelectionMode && !workspace.isRecordingVoiceMessage && !model.isSendingRecordedTake
            && workspace.stagedVoiceMessage == nil
            && ConversationFooterLayout.showsComposer(for: chat, isBlockedDirectPeer: isBlockedDirectPeer)
    }

    private func voicePlaybackLifecycleModifier(messageIDs: [String]) -> some ViewModifier {
        ConversationVoicePlaybackLifecycleModifier(
            modelIdentifier: ObjectIdentifier(model),
            mediaAutoDownloadPolicy: mediaAutoDownloadPolicy,
            isRecordingVoiceMessage: workspace.isRecordingVoiceMessage,
            isDictating: model.dictation.isActive,
            agentThreadPath: model.agents.threadPath,
            messageIDs: messageIDs,
            isImageGalleryPresented: imageGallery != nil,
            mediaViewerID: mediaViewer?.content?.id,
            configureVoicePlayback: configureVoicePlayback,
            stopVoicePlayback: { model.voicePlayback.stop() },
            reconcileVoicePlayback: { model.voicePlayback.reconcile(presentMessageIDs: $0) },
            markVisibleMessagesRead: markVisibleMessagesRead
        )
    }

    private func configureVoicePlayback() {
        let groupIdHex = model.groupIdHex
        let accountId = model.account.id
        let policy = mediaAutoDownloadPolicy
        model.voicePlayback.configure(
            entriesProvider: { [weak workspace, weak model] in
                guard let workspace, let model,
                    workspace.activeAccountId == accountId,
                    workspace.selectedChat?.id == groupIdHex
                else { return [] }
                let transcript = model.agents.transcript(
                    displayItems: workspace.transcript.displayItems,
                    localAccountIdHex: model.account.accountIdHex
                )
                let messages: [MessageItem]
                if let openThreadId = model.agents.threadPath.last {
                    messages = transcript.threads[openThreadId] ?? []
                } else {
                    messages = transcript.mainItems.map(\.message)
                }
                let deletedSnapshotIDs = Set(
                    (model.snapshot?.messages ?? []).compactMap { $0.timeline.deleted ? $0.timeline.messageIdHex : nil }
                )
                return VoiceNoteAutoplayPolicy.entries(from: messages, deletedMessageIDs: deletedSnapshotIDs)
            },
            payloadLoader: { [weak workspace, weak model] itemID in
                let isDeletedInSnapshot: () -> Bool = {
                    model?.snapshot?.messages.contains(where: {
                        $0.timeline.messageIdHex == itemID.messageId && $0.timeline.deleted
                    }) ?? false
                }
                guard let workspace,
                    workspace.activeAccountId == accountId,
                    workspace.selectedChat?.id == groupIdHex,
                    !isDeletedInSnapshot(),
                    let message = workspace.transcript.lookup[itemID.messageId],
                    !message.isDeleted,
                    let attachment = message.contentMediaAttachments.first(where: { $0.id == itemID.attachmentId }),
                    attachment.kind == .audio,
                    attachment.rejectionMessage == nil
                else { return nil }

                let stateStore = workspace.mediaDownloadStateStore(for: message, attachment: attachment)
                return await VoiceNoteAutoplayPayloadLoader.resolve(
                    stateStore: stateStore,
                    allowsAutomaticDownload: !policy.requiresManualDownload(for: attachment, in: message),
                    isStillValid: { [weak workspace] in
                        guard let workspace else { return false }
                        return workspace.activeAccountId == accountId
                            && workspace.selectedChat?.id == groupIdHex
                            && !isDeletedInSnapshot()
                    },
                    startDownload: { [weak workspace] in
                        guard let workspace else { return }
                        await workspace.loadMediaAttachment(attachment, for: message)
                    }
                )
            }
        )
    }

    /// Photos open immediately, using library order when the clicked photo is already loaded.
    /// Video Full Screen keeps its own history lookup.
    private func openBubbleMedia(_ gallery: MessageImageGalleryPresentation) {
        let attachment = gallery.imageAttachments[gallery.initialIndex]
        if attachment.kind == .video {
            guard attachment.localTarget(in: gallery.message) != nil else { return }
            var request = gallery
            if case .loaded(let download) = workspace.mediaDownloadState(for: gallery.message, attachment: attachment) {
                request.transcriptVideo = download
            }
            pendingBubbleMedia = request
            return
        }

        pendingBubbleMedia = nil
        if let target = attachment.localTarget(in: gallery.message), mediaViewer != nil,
            var presentation = SharedMediaViewerPresentation.loaded(target, in: attachmentModel)
        {
            if case .loaded(let download) = workspace.mediaDownloadState(for: gallery.message, attachment: attachment) {
                presentation.initialDownload = download
            }
            openSharedMediaViewer(presentation, clickedIn: gallery.message)
        } else {
            openTranscriptGallery(gallery)
        }
    }

    private func resolveBubbleMedia(_ gallery: MessageImageGalleryPresentation) async {
        let attachment = gallery.imageAttachments[gallery.initialIndex]
        guard let target = attachment.localTarget(in: gallery.message) else { return }
        let presentation = await SharedMediaViewerPresentation.opening(target, in: attachmentModel)
        guard !Task.isCancelled, pendingBubbleMedia == gallery else { return }
        pendingBubbleMedia = nil
        if var presentation, mediaViewer != nil {
            presentation.initialDownload = gallery.transcriptVideo
            if let player = gallery.inlineVideoPlayer {
                let seconds = player.currentTime().seconds
                presentation.initialPlayback = .init(
                    seconds: seconds.isFinite ? max(0, seconds) : 0, isPaused: player.timeControlStatus == .paused)
                player.pause()
            }
            openSharedMediaViewer(presentation, clickedIn: gallery.message)
        } else {
            openTranscriptGallery(gallery)
        }
    }

    /// The fallback when the viewer can't open the item: the transcript's gallery, for photos
    /// only. A video it can't find stays playable in its bubble; the gallery shows no video.
    private func openTranscriptGallery(_ gallery: MessageImageGalleryPresentation) {
        guard gallery.imageAttachments[gallery.initialIndex].kind != .video else { return }
        imageGallery = gallery
    }

    /// Opens the viewer over the whole window, naming each item's sender as the transcript does
    /// for the chat's loaded messages (and the message a photo was clicked in), then from Chat
    /// Info's roster where that is loaded for this chat.
    private func openSharedMediaViewer(
        _ presentation: SharedMediaViewerPresentation,
        clickedIn message: MessageItem? = nil
    ) {
        pendingBubbleMedia = nil
        imageGallery = nil
        var senders: [String: SharedMediaViewerSender] = [:]
        func addSender(of message: MessageItem, replacing: Bool) {
            let key = message.senderAccountIdHex.lowercased()
            guard replacing || senders[key] == nil else { return }
            let pictureURL =
                message.isOutgoing
                ? workspace.activeAccount?.sanitizedPictureURL
                : RemoteImageURLPolicy.sanitizedURL(from: message.senderPictureURL)
            senders[key] = SharedMediaViewerSender(
                accountIdHex: message.senderAccountIdHex, displayName: message.senderName, pictureURL: pictureURL)
        }
        if workspace.selectedChat?.id == chat.id {
            for loaded in workspace.transcript.messages { addSender(of: loaded, replacing: false) }
        }
        if let message { addSender(of: message, replacing: true) }
        if let snapshot = workspace.groupDetailsSnapshot, snapshot.groupIdHex == chat.id {
            for member in snapshot.members {
                let pictureURL =
                    member.isSelf
                    ? workspace.activeAccount?.sanitizedPictureURL
                    : RemoteImageURLPolicy.sanitizedURL(
                        from: workspace.peerProfileFFICache[member.id]?.resolved.profilePicture)
                senders[member.id.lowercased()] = SharedMediaViewerSender(
                    accountIdHex: member.id, displayName: member.displayName,
                    pictureURL: pictureURL ?? senders[member.id.lowercased()]?.pictureURL)
            }
        }
        mediaViewer?.present(presentation, model: attachmentModel, senders: senders)
    }

    private func invalidateConversationPresentation() {
        composerPanels.reset(in: workspace, model: model)
        isPollComposerPresented = false
        imageGallery = nil
        pendingBubbleMedia = nil
        isSharedMediaLibraryPresented = false
        sharedMediaCategory = .media
        mediaViewer?.dismiss()
        workspace.cancelMessageSelection()
        workspace.cancelForwarding()
        workspace.messageInfoTarget = nil
        workspace.closeGroupImagePicker()
        workspace.closeContactDetails()
        if workspace.isGroupDetailsPresented {
            workspace.closeGroupDetails()
        }
    }

    /// Prefer the live header's selected avatar, keeping the row's picture only for the same target.
    private var chatWithHeaderAvatar: ChatItem {
        guard let header = model.snapshot?.header, let asset = header.avatarAsset,
            !(header.selected.avatarSource == .peerProfile && !chat.isDirect)
        else { return chat }
        var result = chat
        result.avatarAsset = ChatAvatarAsset(asset, selected: header.selected.avatar, pending: chat.pendingConfirmation)
        if chat.avatarAsset?.metadata.target != asset.target {
            return result.replacingGroupImagePayload(nil)
        }
        return result
    }

    /// Runs one staging batch and keeps what it refused next to the composer it was meant for.
    private func stageMediaAttachments(_ stage: () async -> AttachmentStagingResult) async {
        let chatId = chat.id
        await model.attempt {
            let result = await stage()
            // `chat` is this view value's copy; the workspace knows which chat is on screen now. A
            // batch whose chat was switched away must not put its tiles over the new chat's.
            guard workspace.selectedChat?.id == chatId else { return nil }
            attachmentRejections = ComposerAttachmentRejections.merging(
                result, forChat: chatId, into: attachmentRejections)
            return result.failure
        }
    }

    /// What the transcript hides from this chat, which search must skip as well.
    private var searchExclusions: ConversationSearchExclusions {
        ConversationSearchExclusions(
            blockedSenders: blockedUsersModel.blockedAccountIDs,
            hiddenMessageIds: workspace.activeAccountId.map {
                workspace.hiddenMessageIds(accountId: $0, groupIdHex: chat.id)
            } ?? []
        )
    }

    /// Keep input in a foreground viewer, Find, the recipient picker or message selection.
    /// Sending and dictation can own Escape without leaving the covered composer focused.
    private var libraryAllowsEntryFocus: Bool {
        imageGallery == nil && !model.search.isActive && !workspace.isNewChatComposerVisible
            && !workspace.isTimelineSelectionMode && session.accountScope?.globalMessageSearch.isActive != true
    }

    private var libraryEscapeAction: (() -> Void)? {
        guard mediaViewer?.content == nil, libraryAllowsEntryFocus, !model.dictation.isActive else { return nil }

        // While the library has focus, the composer field cannot receive its editor commands.
        // One Escape handles one draft action before the sidebar selection or navigation.
        if workspace.editingMessageContext != nil {
            guard !workspace.isSending else { return nil }
            return { workspace.cancelEditingMessage() }
        }
        if workspace.replyDraftContext != nil {
            guard !workspace.isSending else { return nil }
            return { workspace.cancelReply() }
        }
        if workspace.isRecordingVoiceMessage {
            return { Task { await model.attempt { await workspace.finishVoiceRecording() } } }
        }
        guard session.accountScope?.chatListSelection.isActive != true else { return nil }
        return { isSharedMediaLibraryPresented = false }
    }

    private func openSearch() {
        guard !workspace.isTimelineSelectionMode else { return }
        model.search.exclusions = searchExclusions
        model.search.activate()
        openedSearch = model.search
    }

    private func openSearch(withQuery query: String, anchorMessageId: String? = nil) {
        guard !workspace.isTimelineSelectionMode else { return }
        model.search.exclusions = searchExclusions
        model.search.activate(withQuery: query, anchorMessageId: anchorMessageId)
        openedSearch = model.search
    }

    private func closeSearch() {
        endSearch()
        composerFocusRequester.request()
    }

    /// Puts Find away without returning focus to the composer, which selection mode hides.
    private func endSearch() {
        coveredFindToRefresh = nil
        searchRevealTask?.cancel()
        searchRevealTask = nil
        model.search.end()
        openedSearch = nil
    }

    private func revealSearchMatch(_ navigation: ConversationSearchNavigation) {
        let previous = searchRevealTask
        let search = model.search
        searchRevealTask = Task {
            await previous?.value
            // A later step superseded this one while the previous jump ran.
            guard !Task.isCancelled, search.navigation == navigation else { return }
            // Only a message that is gone drops the match. A failed jump (stale twice, storage
            // busy) or a chat switch mid-jump leaves it counted for the next step to retry.
            if await revealMessage(navigation.messageId) == .unavailable, !Task.isCancelled,
                search.navigation == navigation
            {
                search.matchUnavailable(navigation.messageId)
            }
        }
    }

    /// Scrolls to a message, jumping the window to it first when it is not loaded.
    @discardableResult
    private func revealMessage(_ messageId: String) async -> MessageRevealOutcome {
        if !workspace.transcript.containsMessage(id: messageId) {
            switch await model.jump(to: messageId) {
            case .landed: break
            case .notFound: return .unavailable
            case .failed: return .failed
            }
        }
        guard workspace.selectedChat?.id == chat.id else { return .failed }
        // The window holds the message but the transcript does not draw it (hidden, blocked).
        guard workspace.transcript.containsMessage(id: messageId) else { return .unavailable }
        resetPagingState(generation: model.snapshot?.revision.generation)
        // A message in a subagent's thread opens that thread (and the ones around it) at it; one in
        // the main chat closes any thread open in its place.
        let request = TranscriptScrollRequest(target: .center(id: messageId))
        model.agents.scroll(request, inThreads: agentTranscript().threadPath(to: messageId) ?? [])
        return .shown(requestId: request.id)
    }

    /// The conversation's agent rows, as the body reads them.
    private func agentTranscript() -> AgentTranscript {
        model.agents.transcript(
            displayItems: workspace.transcript.displayItems,
            localAccountIdHex: model.account.accountIdHex
        )
    }

    private func slashCommands(in transcript: AgentTranscript) -> [AgentSlashCommandCandidate] {
        AgentSlashCommandQuery.candidates(
            from: transcript.agents,
            npubForAccountIdHex: { session.accountScope?.runtime.npub(accountIdHex: $0) }
        )
    }

    /// Re-attaches any window that does not follow the tail, not only one with newer history: an
    /// unread open can hold the newest row yet stop taking arrivals, so a GIF or poll sent from
    /// it (which inserts no pending row) would otherwise land below the old foot.
    private func jumpToNewest() async {
        if !model.isFollowingTail {
            await model.returnToLatest()
        }
        guard workspace.selectedChat?.id == chat.id else { return }
        resetPagingState(generation: model.snapshot?.revision.generation)
        model.agents.scroll(TranscriptScrollRequest(target: .bottom), inThreads: [])
    }

    private func resetForNewChat() {
        pinnedDate.reset()
        resetPagingState(generation: nil)
        coveredFindToRefresh = nil
        searchRevealTask?.cancel()
        searchRevealTask = nil
        if let openedSearch, openedSearch !== model.search { openedSearch.end() }
        openedSearch = nil
        isPinnedToBottom = false
        isThreadAtBottom = false
        model.agents.leavePane()
        openingRequestId = nil
        hasLanded = false
        openedModel = nil
        isActivelyScrolling = false
        hoverSelectionCoordinator.reset()
        composerPanels.composerMentionContext = nil
        composerPanels.composerMentionInsertion = nil
    }

    /// Starts a newly presented window where this open should begin, once per model: at the
    /// unread divider (the first unread message's row draws it at its top), at a pending
    /// navigation target (the navigation task scrolls there), or at the newest message.
    private func applyOpeningPosition(_ key: TranscriptOpeningKey) {
        guard key.isShown, openedModel != key.model else { return }
        openedModel = key.model
        hasLanded = false
        resetPagingState(generation: model.snapshot?.revision.generation)
        if let navigation = workspace.pendingMessageNavigation, navigation.groupId == chat.id {
            return
        }
        let target: TranscriptScrollTarget
        if let divider = model.unreadDivider, workspace.transcript.containsMessage(id: divider.messageIdHex) {
            // A first unread message in a subagent's thread draws its divider on the thread's
            // outermost task row, which the main chat shows.
            target = .top(id: agentTranscript().mainChatRow(for: divider.messageIdHex), inset: 8)
        } else {
            target = .bottom
        }
        let request = TranscriptScrollRequest(target: target)
        openingRequestId = request.id
        // Every open starts in the main chat.
        model.agents.scroll(request, inThreads: [])
    }

    private func scrollRequestApplied(_ id: UUID) {
        guard id == openingRequestId else { return }
        land()
    }

    /// The open is where it should start: from here what is on screen counts.
    private func land() {
        openingRequestId = nil
        hasLanded = true
        resetPagingState(generation: model.snapshot?.revision.generation)
        readingPositionChanged()
    }

    /// Applies a viewport report to visible-row and foot state, returning whether the main chat
    /// just transitioned onto its foot.
    @discardableResult
    private func applyViewport(_ viewport: TranscriptViewport) -> Bool {
        let ids = Set(viewport.visibleRowIds)
        model.setVisibleMessageIds(
            ids.filter(workspace.transcript.containsMessage),
            isAtBottom: viewport.isAtBottom && !isShowingThread
        )
        let wasPinnedToBottom = isPinnedToBottom
        if isShowingThread {
            isThreadAtBottom = viewport.isAtBottom
        } else {
            isPinnedToBottom = viewport.isAtBottom
        }
        return !isShowingThread && !wasPinnedToBottom && isPinnedToBottom
    }

    /// Genuine reader scrolling applies the updated viewport first, then re-arms paging toward
    /// the direction the reader moved so large jumps page from the rows they actually reached.
    private func readerScrolled(deltaY: CGFloat, viewport: TranscriptViewport) {
        let reachedFoot = applyViewport(viewport)
        guard hasLanded else { return }
        syncPagingWindowGeneration()
        if !isShowingThread, deltaY != 0 {
            let direction: ConversationPageDirectionFfi = deltaY < 0 ? .older : .newer
            pagingState.readerScrolled(toward: direction)
            let handledByFoot = handleFoot(reachedFoot: reachedFoot || (direction == .newer && isPinnedToBottom))
            readingPositionChanged(pages: !handledByFoot)
        } else {
            let handledByFoot = handleFoot(reachedFoot: reachedFoot)
            readingPositionChanged(pages: !handledByFoot)
        }
    }

    /// Resets edge-pagination and deferred-replay state for a fresh or replaced window.
    private func resetPagingState(generation: String?) {
        pagingState.reset()
        pagingWindowGeneration = generation
        deferredViewportCheckDuringPaging = false
        deferredReachedFootDuringPaging = false
        activePageTaskToken = nil
        activeReturnToLatestToken = nil
    }

    /// Resets paging state when MarmotKit replaces the conversation window behind the same model.
    private func syncPagingWindowGeneration() {
        let generation = model.snapshot?.revision.generation
        if pagingWindowGeneration != generation {
            resetPagingState(generation: generation)
        }
    }

    /// True while a page or tail re-attachment is already in flight (synchronously before its
    /// `Task` starts as well as while MarmotKit is answering it).
    private var isPaginationBusy: Bool {
        model.isPaging || activePageTaskToken != nil || activeReturnToLatestToken != nil
    }

    /// Unfiltered MarmotKit snapshot message IDs for raw window edge and capacity checks (including
    /// blocked and locally hidden rows stripped from `workspace.transcript.messageIDs`).
    private var rawSnapshotMessageIDs: [String] {
        model.snapshot?.messages.map(\.timeline.messageIdHex) ?? workspace.transcript.messageIDs
    }

    private var currentHasMoreBefore: Bool {
        model.snapshot?.hasMoreBefore ?? workspace.transcript.paging.hasMoreBefore
    }

    private var currentHasMoreAfter: Bool {
        model.snapshot?.hasMoreAfter ?? workspace.transcript.paging.hasMoreAfter
    }

    /// The table's visible rows or foot changed.
    private func viewportChanged(_ viewport: TranscriptViewport) {
        let reachedFoot = applyViewport(viewport)
        guard hasLanded else { return }
        syncPagingWindowGeneration()
        // A foot that re-attaches the window or starts a newer page must not also start a
        // competing page in the same turn.
        let handledByFoot = handleFoot(reachedFoot: reachedFoot)
        readingPositionChanged(pages: !handledByFoot)
    }

    /// A subagent's thread fills the pane. Its rows are a gap-filled subset of the window, so the
    /// window's paging and foot never act on it, and its own rows and foot set what is read.
    private var isShowingThread: Bool { !model.agents.threadPath.isEmpty }

    /// The hidden margin kept below the toolbar's measured overlap before rows start to fade in,
    /// so no text reads right under the chat's subtitle. None under the Find or thread bar: the
    /// table starts below the bar, and rows fade in right below it.
    private var transcriptTopGap: CGFloat {
        model.search.isActive || isShowingThread ? 0 : TranscriptPinnedDateView.toolbarGap
    }

    /// The reader's position counts from here: page toward the edge they are near and mark what
    /// they have reached.
    private func readingPositionChanged(pages: Bool = true) {
        updateReadableMessages()
        if pages, !isShowingThread { requestPageIfNeeded() }
        if !isActivelyScrolling { markVisibleMessagesRead() }
    }

    private func updateReadableMessages() {
        guard hasLanded else {
            model.setReadableMessageIds([])
            return
        }
        // In a thread, the thread's own order and foot: its lowest visible row is read once the
        // reader reaches its bottom or a later row, as in the main chat.
        let threadMessageIds = model.agents.threadPath.last.map { agentTranscript().threads[$0]?.map(\.id) ?? [] }
        model.setReadableMessageIds(
            timelineReadableMessageIds(
                visibleMessageIds: model.visibleMessageIds,
                messageIDs: threadMessageIds ?? workspace.transcript.messageIDs,
                isAtBottom: threadMessageIds == nil ? isPinnedToBottom : isThreadAtBottom
            )
        )
    }

    /// Loads history toward the edge the visible messages are near (`TimelinePaginationEdgeState`). The
    /// table keeps the reader's row in place as the page lands, so nothing is restored afterwards.
    /// A stationary edge arrival starts one page and rests until the reader scrolls, except while
    /// initial viewport fill is still growing the raw window below its cap or foot `.newer` paging
    /// is advancing through hidden rows.
    @discardableResult
    private func requestPageIfNeeded(allowFootLoadNewer: Bool = false) -> Bool {
        guard hasLanded, !isShowingThread else { return false }
        if isPaginationBusy {
            deferredViewportCheckDuringPaging = true
            return false
        }
        syncPagingWindowGeneration()
        let rawIDsBefore = rawSnapshotMessageIDs
        let hasMoreBefore = currentHasMoreBefore
        let hasMoreAfter = currentHasMoreAfter
        let drawnMessageIDsBefore = agentTranscript().mainMessageIds
        let visibleBefore = model.visibleMessageIds
        let visibleIndicesBefore = drawnMessageIDsBefore.indices.filter {
            visibleBefore.contains(drawnMessageIDsBefore[$0])
        }
        let wasUnfilledBeforePage =
            visibleIndicesBefore.first == 0 && visibleIndicesBefore.last == drawnMessageIDsBefore.count - 1
        guard
            let request = pagingState.nextRequest(
                visibleMessageIds: visibleBefore,
                // The rows the main chat shows: a run of subagent thread rows at the window's edge
                // is not drawn there, so the reader is at that edge sooner than the window says.
                messageIDs: drawnMessageIDsBefore,
                hasMoreBefore: hasMoreBefore,
                hasMoreAfter: hasMoreAfter,
                allowFootLoadNewer: allowFootLoadNewer
            )
        else { return false }
        TimelineSignpost.scroll.emitEvent(request.direction == .older ? "loadOlderTriggered" : "loadNewerTriggered")
        let groupIdHex = model.groupIdHex
        let rawFirstBefore = rawIDsBefore.first
        let rawLastBefore = rawIDsBefore.last
        let hadMoreAfterBefore = hasMoreAfter
        let generationBefore = pagingWindowGeneration
        let token = UUID()
        activePageTaskToken = token
        deferredViewportCheckDuringPaging = false
        deferredReachedFootDuringPaging = false
        Task {
            let succeeded = await model.page(
                request.direction,
                visibleAnchorMessageIdHex: request.visibleAnchorMessageId
            )
            if activePageTaskToken == token {
                activePageTaskToken = nil
            }
            guard workspace.selectedChat?.id == groupIdHex,
                model.snapshot?.revision.generation == generationBefore
            else { return }
            let rawIDsAfter = rawSnapshotMessageIDs
            let hasMoreAfterNow = currentHasMoreAfter
            let completionAction = pagingState.pageCompleted(
                direction: request.direction,
                rawFirstBefore: rawFirstBefore,
                rawLastBefore: rawLastBefore,
                rawMessageIDsAfter: rawIDsAfter,
                hasMoreAfter: hasMoreAfterNow,
                isFollowingTail: model.isFollowingTail,
                isAtBottom: isPinnedToBottom,
                wasUnfilledBeforePage: wasUnfilledBeforePage,
                drawnMessageIDsBefore: drawnMessageIDsBefore,
                drawnMessageIDsAfter: agentTranscript().mainMessageIds,
                visibleMessageIds: model.visibleMessageIds,
                succeeded: succeeded
            )
            let replayDeferred = deferredViewportCheckDuringPaging
            let replayReachedFoot = deferredReachedFootDuringPaging
            deferredViewportCheckDuringPaging = false
            deferredReachedFootDuringPaging = false

            switch completionAction {
            case .returnToLatest:
                startReturnToLatest()
            case .continueFootNewer:
                requestPageIfNeeded(allowFootLoadNewer: true)
            case .continueFill:
                let handledByFoot = handleFoot(reachedFoot: replayReachedFoot)
                if !handledByFoot {
                    requestPageIfNeeded()
                }
            case .none:
                // Replay a foot load only when `hasMoreAfter` freshly flipped true during this page
                // (a live arrival while the reader sat at the foot without newer eviction), never for
                // an already-true `hasMoreAfter` left behind by a failed or no-progress newer page.
                let hasFreshLiveFootArrival =
                    !hadMoreAfterBefore && hasMoreAfterNow
                    && !pagingState.didEvictNewerOnLastPage && isPinnedToBottom
                if replayDeferred || hasFreshLiveFootArrival {
                    let handledByFoot = handleFoot(reachedFoot: replayReachedFoot)
                    if !handledByFoot {
                        requestPageIfNeeded()
                    }
                }
            }
        }
        return true
    }

    /// Re-attaches a retained window to the tail once, guarded against duplicate concurrent calls.
    private func startReturnToLatest() {
        guard activeReturnToLatestToken == nil else { return }
        let groupIdHex = model.groupIdHex
        let token = UUID()
        activeReturnToLatestToken = token
        Task {
            defer {
                if activeReturnToLatestToken == token {
                    activeReturnToLatestToken = nil
                }
            }
            await model.returnToLatest()
            guard workspace.selectedChat?.id == groupIdHex else { return }
            resetPagingState(generation: model.snapshot?.revision.generation)
        }
    }

    /// At the foot of the window: load the next page, or re-attach a retained window to the tail
    /// (`timelineFootAction`). Returns whether it started a foot action (`.returnToLatest` or
    /// `.loadNewer`) so callers do not issue a competing page in the same turn.
    @discardableResult
    private func handleFoot(reachedFoot: Bool) -> Bool {
        guard hasLanded, !isShowingThread else { return false }
        if isPaginationBusy {
            deferredViewportCheckDuringPaging = true
            if reachedFoot { deferredReachedFootDuringPaging = true }
            return activeReturnToLatestToken != nil
        }
        syncPagingWindowGeneration()
        switch timelineFootAction(
            isAtBottom: isPinnedToBottom,
            hasMoreAfter: currentHasMoreAfter,
            isFollowingTail: model.isFollowingTail
        ) {
        case .none:
            _ = pagingState.consumePendingFootNewer(isAtBottom: false)
            _ = pagingState.consumePendingReturnToLatest(isAtBottom: false)
            return false
        case .loadNewer:
            _ = pagingState.consumePendingFootNewer(isAtBottom: isPinnedToBottom)
            guard !pagingState.didEvictNewerOnLastPage else { return false }
            return requestPageIfNeeded(allowFootLoadNewer: true)
        case .returnToLatest:
            let allowReturn =
                reachedFoot || pagingState.consumePendingReturnToLatest(isAtBottom: isPinnedToBottom)
            guard allowReturn else { return false }
            startReturnToLatest()
            return true
        }
    }

    /// Marks the newest reached activity row read, while the conversation is actually on screen.
    private func markVisibleMessagesRead() {
        let visible = model.readableMessageIds
        guard hasLanded, !visible.isEmpty, workspace.selectedConversationIsVisible(),
            let client = workspace.client, let account = workspace.activeAccount
        else { return }
        let groupIdHex = chat.id
        Task {
            await workspace.markLatestVisibleMessageRead(
                groupIdHex: groupIdHex,
                account: account,
                client: client,
                within: visible
            )
        }
    }
}

extension ConversationView {
    /// Where the emoji panel's Quick Reactions **Edit…** goes: Settings → Preferences.
    func onOpenPreferences(_ action: @escaping () -> Void) -> ConversationView {
        var view = self
        view.openPreferences = action
        return view
    }
}

private struct ConversationVoicePlaybackLifecycleModifier<MediaViewerID: Equatable>: ViewModifier {
    let modelIdentifier: ObjectIdentifier
    let mediaAutoDownloadPolicy: MediaAutoDownloadPolicy
    let isRecordingVoiceMessage: Bool
    let isDictating: Bool
    let agentThreadPath: [String]
    let messageIDs: [String]
    let isImageGalleryPresented: Bool
    let mediaViewerID: MediaViewerID?
    let configureVoicePlayback: () -> Void
    let stopVoicePlayback: () -> Void
    let reconcileVoicePlayback: (Set<String>) -> Void
    let markVisibleMessagesRead: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: modelIdentifier, initial: true) { _, _ in
                configureVoicePlayback()
            }
            .onChange(of: mediaAutoDownloadPolicy) { _, _ in
                configureVoicePlayback()
            }
            .onChange(of: isRecordingVoiceMessage) { _, isRecording in
                if isRecording { stopVoicePlayback() }
            }
            .onChange(of: isDictating) { _, isDictating in
                if isDictating { stopVoicePlayback() }
            }
            .onChange(of: agentThreadPath) { _, _ in
                stopVoicePlayback()
            }
            .onChange(of: messageIDs) { _, ids in
                reconcileVoicePlayback(Set(ids))
            }
            .onChange(of: isImageGalleryPresented) { _, isPresented in
                if isPresented { stopVoicePlayback() }
            }
            .onChange(of: mediaViewerID) { _, viewerID in
                if viewerID != nil {
                    stopVoicePlayback()
                } else {
                    markVisibleMessagesRead()
                }
            }
    }
}
