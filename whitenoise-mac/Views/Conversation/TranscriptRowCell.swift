import SwiftUI

/// What `TranscriptRowCell` captures that can change while its row stays the same. A cell on screen
/// keeps what it was last configured with, so anything of that kind belongs here: a change
/// configures the cells again (`TranscriptTableView.cellContext`).
struct TranscriptCellContext: Hashable {
    /// The model the rows' actions go to; opening the chat again makes a new one.
    let conversationModel: ObjectIdentifier
    let mediaAutoDownloadPolicy: MediaAutoDownloadPolicy
    let canAnswerSecret: Bool
    /// The agents that take no interrupts, whose rows offer no Stop.
    let uninterruptibleAgents: Set<String>
}

/// One transcript row's SwiftUI content, hosted in a table cell. A cell's `NSHostingView` does not
/// inherit the conversation's environment, so everything the rows read is passed in and applied
/// here — including the transcript's `.textSelection(.disabled)`, which bubbles re-enable on hover.
struct TranscriptRowCell: View {
    let row: TranscriptRow
    let workspace: WorkspaceState
    let session: SessionState
    let safetyModel: GroupSafetyViewModel
    let conversationModel: ConversationViewModel
    let agentActions: AgentRowActions
    let locale: Locale
    let timestampReferenceDate: Date
    let openURL: OpenURLAction
    let hoverSelectionCoordinator: ConversationHoverSelectionCoordinator
    let composerFocusRequester: ComposerFocusRequester
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void
    /// Whether this chat's media loads as it scrolls into view (not in a pending invitation, nor
    /// from a blocked sender).
    let mediaAutoDownloadPolicy: MediaAutoDownloadPolicy

    var body: some View {
        Group {
            switch row {
            case .loadingOlder, .loadingNewer:
                TimelinePageLoadingRow()
            case .message(
                let item, let showsUnreadDivider, let searchHighlight, let context, let importedAbove, let cluster,
                let isBodyExpanded
            ):
                VStack(spacing: 12) {
                    if let importedAbove {
                        ImportedHistoryDivider(
                            source: importedAbove,
                            deviceName: session.accountScope?.deviceLinking.deviceName(for: importedAbove)
                        )
                    }
                    if showsUnreadDivider {
                        UnreadMessagesDivider()
                    }
                    if let dayLabel = item.dayLabel {
                        TimelineDayHeaderView(title: dayLabel)
                    }
                    ConversationMessageRow(
                        message: item.message,
                        safetyModel: safetyModel,
                        conversationModel: conversationModel,
                        isDirect: context.isDirect,
                        directPeerAccountIdHex: context.directPeerAccountIdHex,
                        canVoteInPolls: context.canVoteInPolls,
                        // Observed here, not part of the row: it changes no row's height.
                        isSearchActive: conversationModel.search.isActive,
                        showsDebugMetadata: context.showsDebugMetadata,
                        timestampReferenceDate: timestampReferenceDate,
                        timestampLocale: locale,
                        cluster: cluster,
                        isBodyExpanded: isBodyExpanded,
                        agentActions: agentActions,
                        onOpenImageGallery: onOpenImageGallery,
                        onNavigateToMessage: onNavigateToMessage
                    )
                    .environment(\.messageSearchHighlight, searchHighlight)
                }
            // While selecting, a pending or failed send's Retry and recovery menu stay visible but
            // take no clicks, like every other row's actions.
            case .pending(.text(let message), _):
                PendingOutgoingTextBubble(
                    message: message,
                    timestampReferenceDate: timestampReferenceDate,
                    timestampLocale: locale
                )
                .modifier(PendingSendMenuTarget(rowID: row.id))
                .allowsHitTesting(!workspace.isTimelineSelectionMode)
            case .pending(.media(let message), _):
                PendingOutgoingMessageBubble(
                    message: message,
                    timestampReferenceDate: timestampReferenceDate,
                    timestampLocale: locale,
                    onNavigateToMessage: onNavigateToMessage
                )
                .modifier(PendingSendMenuTarget(rowID: row.id))
                .allowsHitTesting(!workspace.isTimelineSelectionMode)
            case .footer(let height):
                Color.clear.frame(height: height)
            }
        }
        // On the conversation's side line, with the header's avatar and the composer's ends.
        .padding(.horizontal, TranscriptRowHighlight.transcriptSideMargin)
        .padding(.top, row.verticalInsets.top)
        .padding(.bottom, row.verticalInsets.bottom)
        .frame(maxWidth: .infinity)
        .textSelection(.disabled)
        .environment(workspace)
        .environment(session)
        .environment(\.locale, locale)
        .environment(\.timestampReferenceDate, timestampReferenceDate)
        .environment(\.openURL, openURL)
        .environment(\.conversationHoverSelectionCoordinator, hoverSelectionCoordinator)
        .environment(\.composerFocusRequester, composerFocusRequester)
        // The hover strip's and context menu's Download report to the account's toast.
        .environment(\.mediaDownloadNotices, session.accountScope?.mediaDownloadNotices)
        .environment(\.mediaAutoDownloadPolicy, mediaAutoDownloadPolicy)
        // A cell is its own hosting view, so the conversation's picture hold does not reach it:
        // an invitation's sender avatars are held here too (`InviteImageReveals`).
        .holdingInviteImages(
            chatID: conversationModel.groupIdHex, isPendingInvitation: mediaAutoDownloadPolicy.isPendingInvitation
        )
        .environment(\.inviteImageReveals, session.accountScope?.inviteImageReveals)
        .environment(\.lockdownAvatarReveals, session.accountScope?.lockdownAvatarReveals)
    }
}
