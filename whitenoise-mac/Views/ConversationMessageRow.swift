import MarmotKit
import SwiftUI

/// Per-conversation hover-selection gate. Bubbles register a local `isSelectable` binding;
/// `activate` flips only the previous and newly active bubble so hover does not invalidate
/// the non-lazy transcript `ForEach` parent (whitenoise-mac#397). SwiftUI calls this from
/// main-thread view lifecycle / hover callbacks; it intentionally publishes no observable
/// state back to `ConversationView`.
final class ConversationHoverSelectionCoordinator {
    private var activeMessageID: String?
    private var registrations: [String: Binding<Bool>] = [:]

    func register(messageID: String, isSelectable: Binding<Bool>) {
        registrations[messageID] = isSelectable
        isSelectable.wrappedValue = activeMessageID == messageID
    }

    func unregister(messageID: String) {
        if activeMessageID == messageID {
            activeMessageID = nil
        }
        registrations.removeValue(forKey: messageID)
    }

    func activate(messageID: String) {
        guard activeMessageID != messageID else { return }
        if let previousID = activeMessageID {
            registrations[previousID]?.wrappedValue = false
        }
        activeMessageID = messageID
        registrations[messageID]?.wrappedValue = true
    }

    func reset() {
        if let activeMessageID {
            registrations[activeMessageID]?.wrappedValue = false
        }
        activeMessageID = nil
    }
}

private struct ConversationHoverSelectionCoordinatorKey: EnvironmentKey {
    static let defaultValue = ConversationHoverSelectionCoordinator()
}

extension EnvironmentValues {
    var conversationHoverSelectionCoordinator: ConversationHoverSelectionCoordinator {
        get { self[ConversationHoverSelectionCoordinatorKey.self] }
        set { self[ConversationHoverSelectionCoordinatorKey.self] = newValue }
    }
}

struct ConversationMessageRow: View {
    @Environment(WorkspaceState.self) private var workspace
    let message: MessageItem
    let safetyModel: GroupSafetyViewModel
    let conversationModel: ConversationViewModel
    /// Whether this conversation is a direct chat. Passed by value from `TranscriptRowContext` so
    /// visible rows never observe `workspace.selectedChat` (which invalidates on unrelated chat
    /// list updates). Required so callers cannot silently fail open on agent secret answers or
    /// misclassify group moderation and sender chrome.
    let isDirect: Bool
    /// Whether this account can vote here; mirrors whether the composer is usable.
    var canVoteInPolls = false
    var showsDebugMetadata = false
    var timestampReferenceDate = Date()
    var timestampLocale = AppLanguage.currentLocale
    /// Where the row sits in its run of messages from one person.
    var cluster: MessageClusterPosition = .standalone
    /// The reader opened this long message with "Read more" (`ConversationViewModel.expandedBodies`).
    var isBodyExpanded = false
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void

    // Receives the resolved MessageItem by value (not via a shared @Observable lookup),
    // so SwiftUI diffs each row by value and only re-runs the rows that actually changed
    // instead of invalidating every visible row on each page load / streaming update.
    var body: some View {
        // `mediaDownloads` is observation-ignored to keep unrelated timeline rows isolated. This
        // narrow token is the explicit invalidation path when Storage clears every attachment.
        let _ = workspace.mediaCacheGeneration
        // Only chat bubbles are selectable; `toggleMessageSelection` ignores system/notice rows,
        // so they must not show a checkbox or carry button semantics in selection mode.
        if workspace.isTimelineSelectionMode, message.presentation.isChatBubble {
            let isSelected = workspace.selectedTimelineMessageIds.contains(message.id)
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(
                        isSelected ? WNColor.textPrimary : WNColor.backgroundContentTertiary
                    )
                    .frame(width: 24)
                    .padding(.leading, 14)
                rowContent
            }
            .padding(.vertical, 1)
            .background(isSelected ? WNColor.fillTertiaryHover : WNColor.fillTertiary)
            .contentShape(Rectangle())
            .onTapGesture { workspace.toggleMessageSelection(message) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityLabel(
                isSelected ? L10n.string("Deselect message") : L10n.string("Select message")
            )
        } else {
            rowContent
        }
    }

    private var rowContent: ConversationMessageRowContent {
        ConversationMessageRowContent(
            message: message,
            safetyModel: safetyModel,
            conversationModel: conversationModel,
            isDirect: isDirect,
            canVoteInPolls: canVoteInPolls,
            showsDebugMetadata: showsDebugMetadata,
            timestampReferenceDate: timestampReferenceDate,
            timestampLocale: timestampLocale,
            cluster: cluster,
            isBodyExpanded: isBodyExpanded,
            onCopyText: { workspace.copyText($0) },
            onReportError: { workspace.reportUserActionError($0) },
            onOpenImageGallery: onOpenImageGallery,
            onNavigateToMessage: onNavigateToMessage
        )
    }
}

private struct ConversationMessageRowContent: View {
    let message: MessageItem
    let safetyModel: GroupSafetyViewModel
    let conversationModel: ConversationViewModel
    let isDirect: Bool
    let canVoteInPolls: Bool
    let showsDebugMetadata: Bool
    let timestampReferenceDate: Date
    let timestampLocale: Locale
    let cluster: MessageClusterPosition
    let isBodyExpanded: Bool
    let onCopyText: (String) -> Void
    let onReportError: (String) -> Void
    let onOpenImageGallery: (MessageImageGalleryPresentation) -> Void
    let onNavigateToMessage: (String) -> Void

    var body: some View {
        if let item = message.agent?.item {
            AgentItemRow(
                message: message,
                item: item,
                timeLabel: message.timeLabel(at: timestampReferenceDate, locale: timestampLocale),
                actions: conversationModel.agents.actions(
                    memberCount: conversationModel.snapshot?.header.memberCount,
                    isDirect: isDirect,
                    copyText: onCopyText
                )
            )
        } else if message.presentation.isChatBubble {
            MessageBubble(
                message: message,
                safetyModel: safetyModel,
                customEmojiImages: conversationModel.customEmojiImages,
                conversationModel: conversationModel,
                isDirect: isDirect,
                showsDebugMetadata: showsDebugMetadata,
                timestampReferenceDate: timestampReferenceDate,
                timestampLocale: timestampLocale,
                cluster: cluster,
                isBodyExpanded: isBodyExpanded,
                onOpenImageGallery: onOpenImageGallery,
                onNavigateToMessage: onNavigateToMessage
            )
            // The agent's remark made while it works: quieter than its answer, and never alerts.
            .opacity(message.agent?.isCommentary == true ? 0.62 : 1)
        } else if message.presentation == .poll, let poll = message.poll {
            // Pass MDK's confirmed `poll` directly so bars, vote counts, and "Final results" never
            // claim an unconfirmed optimistic tally; `pendingSelection` only marks in-flight changes
            // while the poll is still open.
            PollMessageRow(
                poll: poll,
                isOutgoing: message.isOutgoing,
                senderName: showsSenderName ? message.senderName : nil,
                timeLabel: message.timeLabel(at: timestampReferenceDate, locale: timestampLocale),
                pendingSelection: conversationModel.pendingPollSelections[message.id],
                onVote: canVoteInPolls && message.invalidationStatus == nil ? vote(for: poll) : nil,
                onViewVotes: poll.participants > 0 ? viewVotes(for: poll) : nil
            )
        } else if let event = message.unsupportedEvent {
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                UnsupportedEventRow(
                    event: event,
                    isOutgoing: message.isOutgoing,
                    senderName: showsSenderName ? message.senderName : nil,
                    timeLabel: message.timeLabel(at: timestampReferenceDate, locale: timestampLocale),
                    onCopyJSON: onCopyText
                )
                if showsDebugMetadata {
                    MessageDebugMetadataView(message: message, isOutgoing: message.isOutgoing)
                }
            }
        } else {
            TimelineNoticeRow(
                message: message,
                showsDebugMetadata: showsDebugMetadata,
                timestampReferenceDate: timestampReferenceDate,
                timestampLocale: timestampLocale
            )
        }
    }

    /// A poll or unsupported-event card names its sender only at the start of a run, like a bubble.
    private var showsSenderName: Bool {
        cluster.startsCluster && MessageBubble.showsSenderIdentity(for: message, isDirect: isDirect)
    }

    /// `poll` is MDK's tally, not the in-flight overlay: the sheet lists what MDK projected.
    private func viewVotes(for poll: MessagePoll) -> () -> Void {
        { [conversationModel, message] in
            conversationModel.showPollVotes(messageIdHex: message.id, poll: poll)
        }
    }

    private func vote(for poll: MessagePoll) -> (String) -> Void {
        { [conversationModel, message, onReportError] optionId in
            Task {
                do {
                    try await conversationModel.votePoll(option: optionId, messageIdHex: message.id, poll: poll)
                } catch {
                    onReportError(
                        "\(L10n.string("Vote failed")): \(UserFacingError.message(for: error))"
                    )
                }
            }
        }
    }
}

struct TimelineNoticeRow: View {
    @Environment(WorkspaceState.self) private var workspace
    let message: MessageItem
    let showsDebugMetadata: Bool
    let timestampReferenceDate: Date
    let timestampLocale: Locale

    var body: some View {
        HStack {
            Spacer(minLength: 24)

            VStack(spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: message.presentation.systemImage)
                        .font(.caption.weight(.semibold))
                        .symbolRenderingMode(.hierarchical)

                    Text(message.body)
                        .font(.caption)
                        .lineLimit(3)
                        .multilineTextAlignment(.center)

                    Text(message.timeLabel(at: timestampReferenceDate, locale: timestampLocale))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(WNColor.backgroundContentTertiary)
                }

                if showsDebugMetadata {
                    MessageDebugMetadataView(message: message, isOutgoing: false)
                }
            }
            .foregroundStyle(WNColor.messageReceivedSecondaryContent)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background {
                GlassCapsuleBackground()
            }
            .frame(maxWidth: 520)
            .contextMenu {
                Button {
                    workspace.copyText(of: message)
                } label: {
                    Label(L10n.string("Copy Text"), systemImage: "doc.on.doc")
                }
            }

            Spacer(minLength: 24)
        }
    }
}

struct TimelineDayHeaderView: View {
    let title: String

    var body: some View {
        HStack {
            Spacer(minLength: 24)
            Text(title)
                .font(MessageTypography.dayDivider)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background { GlassCapsuleBackground() }
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 24)
        }
        .padding(.vertical, 2)
    }
}

struct MessageDebugMetadataView: View {
    let message: MessageItem
    let isOutgoing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(message.debugTitle)
                .font(.caption2.weight(.semibold).monospaced())
            Text(message.debugDetail)
                .font(.caption2.monospaced())
                .lineLimit(1)
        }
        .foregroundStyle(WNColor.backgroundContentTertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MessageReplyContextView: View {
    let context: MessageReplyContext
    let isOutgoing: Bool
    /// Stretch the card to the width it is offered — set when it heads media, so the quote spans
    /// the grid under it instead of hugging its text. A text bubble leaves it off, or a short quote
    /// would widen the bubble to its maximum.
    var fillsWidth = false
    let onOpen: () -> Void

    private var polarity: MessageBubblePolarity {
        MessageBubblePolarity(isOutgoing: isOutgoing)
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(polarity.secondaryContent)
                    .frame(width: 3)

                VStack(alignment: .leading, spacing: 2) {
                    // The quoted author at full strength and the quoted words one step down, so
                    // the quote reads as someone else's message and not as part of this one.
                    Text(context.senderName)
                        .font(MessageTypography.quoteSender)
                        .foregroundStyle(polarity.content)
                        .lineLimit(1)

                    Text(context.body)
                        .font(MessageTypography.quoteBody)
                        .foregroundStyle(polarity.secondaryContent)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
            // A plain button hit-tests only the pixels its label draws, so without this the gaps
            // between the lines and beside a short name miss — on every quote, not only a
            // stretched one.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.string("Show replied-to message"))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        // An inset one step into the bubble it sits in, not a window-colored card: on the sent
        // bubble that is the opposite polarity from the window, so the quote's text takes the
        // bubble's own pair rather than a generic label color (T02, T07).
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(polarity.quoteFill)
        }
    }
}
