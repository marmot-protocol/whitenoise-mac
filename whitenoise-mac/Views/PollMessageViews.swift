import MarmotKit
import SwiftUI

/// Per-option confirmation and in-flight vote state derived purely from MDK's confirmed selection
/// and an optional pending local selection (T10, #1113).
nonisolated struct PollOptionVisualState: Equatable, Sendable {
    let isConfirmedSelection: Bool
    let isPendingChange: Bool

    static func resolve(
        optionID: String,
        confirmedSelection: Set<String>,
        pendingSelection: [String]?,
        isOpen: Bool
    ) -> Self {
        let isConfirmed = confirmedSelection.contains(optionID)
        guard isOpen, let pendingSelection else {
            return Self(isConfirmedSelection: isConfirmed, isPendingChange: false)
        }
        let isPending = pendingSelection.contains(optionID) != isConfirmed
        return Self(isConfirmedSelection: isConfirmed, isPendingChange: isPending)
    }
}

/// A poll in the transcript: its card on the author's side, with the sender's name above an
/// incoming one. Everything it draws arrives through `init`, so it previews without a workspace.
struct PollMessageRow: View {
    let poll: MessagePoll
    let isOutgoing: Bool
    /// Nil for an outgoing poll, which never names its sender.
    let senderName: String?
    let timeLabel: String
    /// Unconfirmed local vote selection currently in flight; nil when no vote is pending.
    var pendingSelection: [String]? = nil
    /// Nil when this account cannot vote here — the composer is closed, or the row never reached
    /// the group.
    let onVote: ((String) -> Void)?
    /// Opens the "View Votes" sheet from the card's right-click menu. Nil while nobody has voted,
    /// which leaves the item out.
    var onViewVotes: (() -> Void)? = nil
    /// The poll's message actions, including Message Info or Remove for a failed send.
    var menuActions: () -> [MessageRowAction] = { [] }
    /// The own poll's delivery mark (`MessageItem.pollDeliveryIndicator`); `.none` draws nothing.
    var deliveryIndicator: MessageDeliveryIndicator = .none
    /// The send time's full date, for hover help (`MessageItem.timestampHelp`).
    var timeHelp: String? = nil
    /// An incoming group poll's sender, drawn in the same leading gutter as a bubble's. Nil for an
    /// own poll and in a direct chat, which reserve no gutter.
    var senderAvatar: PollSenderAvatar? = nil
    /// The transcript is in selection mode: an own poll steps in with the sent bubbles.
    var isSelecting = false

    var body: some View {
        MessageRowContentStack(isOutgoing: isOutgoing, spacing: 6) {
            if let senderName, !isOutgoing {
                Text(senderName)
                    .font(MessageTypography.senderName)
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                    .padding(.horizontal, 4)
            }
            PollMessageCard(
                poll: poll,
                isOutgoing: isOutgoing,
                pendingSelection: pendingSelection,
                onVote: onVote
            )
            // The card's right-click menu is the message menu every row has, led by the voter list,
            // so the card itself carries only the poll.
            .contextMenu {
                if let onViewVotes {
                    Section {
                        Button(action: onViewVotes) {
                            Label(L10n.string("View Votes…"), systemImage: "person.2")
                        }
                    }
                }
                MessageOverflowMenu(actions: menuActions())
            }
            // View Votes… shows its symbol as the rest of the menu does.
            .menuLabelIcons()
            .layoutValue(key: MessageRowBodyKey.self, value: true)
            // Under the card on its outer side, as every message's footer (M-196).
            PollFooterTime(
                timeLabel: timeLabel,
                timeHelp: timeHelp,
                deliveryIndicator: deliveryIndicator
            )
            .layoutValue(key: MessageRowFooterKey.self, value: true)
        }
        .frame(maxWidth: .infinity, alignment: isOutgoing ? .trailing : .leading)
        .padding(isOutgoing ? .leading : .trailing, MessageBubble.openSideReserve)
        // An own poll keeps the same trailing edge as a sent bubble.
        .padding(.trailing, isOutgoing ? MessageSelectionMark.contentClearance(isSelecting: isSelecting) : 0)
        // Every row of a run keeps the gutter so its cards line up with the run's bubbles; only the
        // run's last row fills it, level with the card's bottom as a bubble's avatar is.
        .padding(.leading, senderAvatar == nil ? 0 : PollSenderAvatar.gutterWidth)
        .overlay(alignment: Alignment(horizontal: .leading, vertical: .messageRowContentBottom)) {
            if let senderAvatar, senderAvatar.isVisible {
                PollSenderAvatarButton(sender: senderAvatar)
                    .padding(.bottom, 2)
            }
        }
    }
}

/// What an incoming group poll needs to draw its sender's avatar: the same 28 pt avatar, gutter
/// and contact action as a text bubble's.
struct PollSenderAvatar {
    static let gutterWidth: CGFloat = 36

    let seed: String
    let name: String
    let sanitizedPictureURL: URL?
    let imagePayload: DownloadedMediaPayload?
    /// Only the last row of a run shows the avatar; the others keep its gutter empty.
    let isVisible: Bool
    /// Opens the sender's contact details; nil while messages are being selected.
    let onShowContact: (() -> Void)?
}

private struct PollSenderAvatarButton: View {
    let sender: PollSenderAvatar

    var body: some View {
        Button {
            sender.onShowContact?()
        } label: {
            ProfileImageAvatarView(
                seed: sender.seed,
                initials: sender.name,
                sanitizedPictureURL: sender.sanitizedPictureURL,
                localImagePayload: sender.imagePayload,
                profileID: sender.seed,
                size: 28,
                isSelected: false
            )
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityLabel(String(format: L10n.string("View contact %@"), sender.name))
        .allowsHitTesting(sender.onShowContact != nil)
    }
}

/// The poll bubble. Redraws once at the deadline so an on-screen poll closes on time.
struct PollMessageCard: View {
    let poll: MessagePoll
    let isOutgoing: Bool
    var pendingSelection: [String]? = nil
    let onVote: ((String) -> Void)?

    private var deadlineSchedule: [Date] {
        guard let endsAt = poll.endsAt, PollPresentation.isOpen(poll, now: .now) else { return [] }
        return [Date(timeIntervalSince1970: TimeInterval(endsAt) + 1)]
    }

    var body: some View {
        // The context date can be a future schedule entry, so read the real clock.
        TimelineView(.explicit(deadlineSchedule)) { _ in
            PollMessageCardContent(
                poll: poll,
                isOpen: PollPresentation.isOpen(poll, now: .now),
                isOutgoing: isOutgoing,
                pendingSelection: pendingSelection,
                onVote: onVote
            )
        }
    }
}

/// The poll as iOS's `PollMessageContent`: a chart glyph beside the question, the options with
/// their tallies, then the vote count, how to vote and the deadline. As wide as an
/// album (`MessageVisualMediaGrid.width`) inside the bubble's 6 pt shell, plus iOS's own 6 pt.
private struct PollMessageCardContent: View {
    let poll: MessagePoll
    let isOpen: Bool
    let isOutgoing: Bool
    let pendingSelection: [String]?
    let onVote: ((String) -> Void)?

    private var polarity: MessageBubblePolarity { MessageBubblePolarity(isOutgoing: isOutgoing) }

    var body: some View {
        let confirmed = Set(poll.localSelection)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "chart.bar.xaxis")
                    .foregroundStyle(polarity.secondaryContent)
                    .accessibilityLabel(L10n.string("Poll"))
                Text(PeerDisplayText.strippingBidiControls(poll.question))
                    .font(MessageTypography.bodySemibold)
                    .foregroundStyle(polarity.content)
                    .fixedSize(horizontal: false, vertical: true)
                // Not selectable: a selectable question would take the right-click for its own
                // Copy / Look Up menu, and the card's menu (View Votes…, Message Info…) never open.
            }
            .font(MessageTypography.body)

            // 10 pt between options, more than a bar's 6 pt to its own label, so each bar reads as
            // its option's and the next circle stands clear of it.
            VStack(spacing: PollOptionRowContent.optionSpacing) {
                ForEach(poll.options) { option in
                    PollOptionRow(
                        option: option,
                        visualState: PollOptionVisualState.resolve(
                            optionID: option.id,
                            confirmedSelection: confirmed,
                            pendingSelection: pendingSelection,
                            isOpen: isOpen
                        ),
                        fraction: PollPresentation.fraction(votes: option.votes, participants: poll.participants),
                        polarity: polarity,
                        onVote: isOpen ? onVote : nil
                    )
                }
            }

            PollFooterStatus(
                poll: poll,
                isOpen: isOpen,
                canVote: onVote != nil && pendingSelection == nil,
                showsPendingProgress: isOpen && pendingSelection != nil,
                polarity: polarity
            )
            .font(.subheadline)
            .foregroundStyle(polarity.secondaryContent)
        }
        .padding(2 * MessageReplyMediaLayout.outerInset)
        .frame(width: MessageVisualMediaGrid.width + 2 * MessageReplyMediaLayout.outerInset, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: MessageBubbleShape.cornerRadius, style: .continuous)
                .fill(polarity.fill)
        }
    }
}

/// The footer's vote count, how to vote and deadline (or "Poll closed"), with the in-flight vote's
/// progress. The deadline is the short form; its full date and time are the hover help.
private struct PollFooterStatus: View {
    let poll: MessagePoll
    let isOpen: Bool
    let canVote: Bool
    let showsPendingProgress: Bool
    let polarity: MessageBubblePolarity

    var body: some View {
        // The vote in flight shows at the line's end, so the text keeps its width and wrapping.
        Text(PollFooter.text(poll: poll, isOpen: isOpen, canVote: canVote))
            .help(PollFooter.deadlineHelp(poll: poll, isOpen: isOpen) ?? "")
            .padding(.trailing, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                if showsPendingProgress {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(polarity.secondaryContent)
                        .accessibilityLabel(L10n.string("Sending…"))
                }
            }
    }
}

/// The poll's send time with its delivery mark, dated in the hover help like a bubble's time: the
/// shared footer under the card, in a bubble footer's order, type and transcript ink. A disappearing poll’s
/// expiry stays available in Message Info.
private struct PollFooterTime: View {
    let timeLabel: String
    let timeHelp: String?
    let deliveryIndicator: MessageDeliveryIndicator

    var body: some View {
        // The bubble footer's spacing and centring between the delivery mark and the time.
        HStack(spacing: 3) {
            // On the transcript, so in the received side's inks whoever sent it.
            PollDeliveryMark(indicator: deliveryIndicator, polarity: .received)
            // A failed send says so in the time's place, as a failed bubble does (M-196).
            if deliveryIndicator == .failed {
                Text(L10n.string("Not delivered"))
                    .foregroundStyle(WNColor.backgroundContentDestructiveSecondary)
                    .help(timeHelp ?? "")
            } else {
                Text(timeLabel)
                    .monospacedDigit()
                    .help(timeHelp ?? "")
            }
        }
        .font(MessageTypography.footer)
        .foregroundStyle(WNColor.messageReceivedSecondaryContent)
    }
}

/// The delivery glyph ahead of an own poll's time, in the bubble footer's colors: the card's
/// secondary ink while it goes out or once it has, warning and failure tints otherwise.
private struct PollDeliveryMark: View {
    let indicator: MessageDeliveryIndicator
    let polarity: MessageBubblePolarity

    private var tint: Color {
        switch indicator {
        case .failed:
            WNColor.backgroundContentDestructiveSecondary
        case .warning:
            polarity == .sent ? WNColor.intentionWarningContentOnFill : WNColor.intentionWarningContent
        case .none, .sending, .delivered:
            polarity.secondaryContent
        }
    }

    private var label: String? {
        switch indicator {
        case .none: nil
        case .sending: L10n.string("Sending")
        case .delivered: L10n.string("Sent")
        case .warning: L10n.string("May not have reached everyone")
        case .failed: L10n.string("Not delivered")
        }
    }

    var body: some View {
        if let label {
            MessageDeliveryMarker(indicator: indicator)
                .foregroundStyle(tint)
                .help(label)
                .accessibilityLabel(label)
        }
    }
}

extension MessageItem {
    /// The mark an own poll card wears, read from the same fields as a bubble's
    /// (`deliveryIndicator(at:)`). A poll has no Retry, so a send the relays have not taken yet
    /// stays "Sending" rather than escalating to a failure on a timer it could not act on.
    nonisolated var pollDeliveryIndicator: MessageDeliveryIndicator {
        guard presentation == .poll, isOutgoing, !isDeleted else { return .none }
        if isLocalPublishFailure { return .failed }
        if invalidationStatus != nil { return .warning }
        let isPending = sourceMessageIdHex == nil && !recipientConfirmed && !isImportedHistory
        return isPending ? .sending : .delivered
    }
}

/// The quiet hover feedback of the card's clickable parts.
private enum PollHover {
    /// The wash behind an option row under the pointer, in the card's own ink.
    static let optionWashOpacity: Double = 0.06
}

private struct PollOptionRow: View {
    @Environment(\.initialRowHover) private var initialRowHover
    @State private var isHovering = false
    let option: MessagePoll.Option
    let visualState: PollOptionVisualState
    let fraction: Double
    let polarity: MessageBubblePolarity
    let onVote: ((String) -> Void)?

    private var labelText: String {
        PeerDisplayText.strippingBidiControls(option.label)
    }

    private var accessibilityValueText: String {
        if visualState.isPendingChange {
            return "\(PollFooter.votes(option.votes)), \(L10n.string("Sending…"))"
        }
        return PollFooter.votes(option.votes)
    }

    var body: some View {
        let content = PollOptionRowContent(
            label: labelText,
            votes: option.votes,
            visualState: visualState,
            fraction: fraction,
            polarity: polarity
        )
        if let onVote {
            Button {
                onVote(option.id)
            } label: {
                content
                    .background {
                        // A quiet wash in the card's ink, reaching a little past the row, so the
                        // option under the pointer reads as the one a click votes for.
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(polarity.content.opacity(isHovering ? PollHover.optionWashOpacity : 0))
                            .padding(.horizontal, -6)
                            // A little past the row, well inside the gap between options.
                            .padding(.vertical, -2)
                    }
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onAppear { if initialRowHover == option.label { isHovering = true } }
            .onHover { isHovering = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(labelText)
            .accessibilityValue(accessibilityValueText)
            .accessibilityAddTraits(visualState.isConfirmedSelection ? [.isButton, .isSelected] : .isButton)
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(labelText)
                .accessibilityValue(accessibilityValueText)
                .accessibilityAddTraits(visualState.isConfirmedSelection ? .isSelected : [])
        }
    }
}

/// One option as iOS draws it, sized for the Mac: a 17 pt circle, filled with a check once chosen,
/// for single and multiple choice alike; the label and its tally; a 10 pt result bar 6 pt under
/// them; at least 36 pt tall.
private struct PollOptionRowContent: View {
    static let minimumHeight: CGFloat = 36
    static let optionSpacing: CGFloat = 10
    /// Where a 17 pt circle's middle sits above the body text's baseline: the middle of its caps.
    static let glyphCapCentre: CGFloat = 4.5

    let label: String
    let votes: UInt64
    let visualState: PollOptionVisualState
    let fraction: Double
    let polarity: MessageBubblePolarity

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // Keep the confirmed check until the new vote lands. Only an unconfirmed
                // target swaps its circle for progress; neither mark moves the label.
                Group {
                    if visualState.isPendingChange && !visualState.isConfirmedSelection {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(polarity.content)
                    } else {
                        Image(systemName: visualState.isConfirmedSelection ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17))
                            .foregroundStyle(
                                visualState.isConfirmedSelection ? polarity.content : polarity.secondaryContent
                            )
                    }
                }
                .frame(width: 17, height: 17)
                // Centred on the first line's caps rather than sitting on its baseline.
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.glyphCapCentre }
                .accessibilityHidden(true)
                Text(label)
                    .foregroundStyle(polarity.content)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(votes, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(polarity.secondaryContent)
                    .accessibilityHidden(true)
            }
            .font(MessageTypography.body)

            ProgressView(value: min(1, max(0, fraction)), total: 1)
                .progressViewStyle(PollResultProgressStyle(polarity: polarity))
                .accessibilityHidden(true)
        }
        .frame(minHeight: Self.minimumHeight)
        .contentShape(Rectangle())
    }
}

/// iOS's result bar: 10 pt, the card's ink over a track of its secondary ink at 0.25.
private struct PollResultProgressStyle: ProgressViewStyle {
    let polarity: MessageBubblePolarity

    func makeBody(configuration: Configuration) -> some View {
        let fraction = configuration.fractionCompleted ?? 0
        Capsule()
            .fill(polarity.secondaryContent.opacity(0.25))
            .frame(height: 10)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(polarity.content)
                        .frame(width: proxy.size.width * fraction)
                }
            }
    }
}

nonisolated enum PollFooter {
    static func votes(_ count: UInt64, locale: Locale = AppLanguage.currentLocale) -> String {
        L10n.plural("%lld votes", count, locale: locale)
    }

    static func text(
        poll: MessagePoll, isOpen: Bool, canVote: Bool, locale: Locale = AppLanguage.currentLocale
    ) -> String {
        let votes = votes(poll.participants)
        if !isOpen {
            return "\(votes) · \(L10n.string("Poll closed", locale: locale))"
        }
        var parts = [votes]
        if canVote && poll.localSelection.isEmpty {
            parts.append(L10n.string(poll.isMultipleChoice ? "Select one or more" : "Select one", locale: locale))
        }
        if let endsAt = poll.endsAt {
            let date = Date(timeIntervalSince1970: TimeInterval(endsAt))
            let deadline = DisplayText.shortDeadline(for: date, locale: locale)
            parts.append(String(format: L10n.string("Ends %@", locale: locale), deadline))
        }
        return parts.joined(separator: " · ")
    }

    /// The deadline's full date and time, for hover help on the footer's short one. Nil when the
    /// footer names no deadline.
    static func deadlineHelp(poll: MessagePoll, isOpen: Bool, locale: Locale = AppLanguage.currentLocale)
        -> String?
    {
        guard isOpen, let endsAt = poll.endsAt else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(endsAt))
        return String(
            format: L10n.string("Ends %@", locale: locale),
            DisplayText.longDayTimestamp(for: date, locale: locale)
        )
    }
}

extension EnvironmentValues { @Entry var initialPollDraft: PollDraft? = nil }

/// Sheet for composing a group poll. It dismisses only after MDK accepts the poll.
struct PollComposerSheet: View {
    @Environment(\.initialPollDraft) private var initialDraft
    let onSend: (PollDraft.Submission) async throws -> Void
    let onCancel: () -> Void

    @State private var draft = PollDraft()
    @State private var issue: PollDraft.Issue?
    @State private var sendError: String?
    @State private var isSending = false
    @State private var operation: Task<Void, Never>?
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case question
        case option(Int)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("New Poll"))
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 8)

            // The question stands on the sheet itself, not in a grouped card: its title and field
            // run from the sheet's 20 pt margin to the other, on the cards' edges (M-195).
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.string("Question"))
                    .font(.headline)
                TextField(L10n.string("Ask a question"), text: $draft.question, axis: .vertical)
                    .labelsHidden()
                    .lineLimit(1...4)
                    .wnRoundedField()
                    .focused($focusedField, equals: .question)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)

            Form {
                Section {
                    ForEach(draft.options.indices, id: \.self) { index in
                        HStack(spacing: 8) {
                            TextField(
                                String(format: L10n.string("Option %lld"), Int64(index + 1)),
                                text: $draft.options[index]
                            )
                            .labelsHidden()
                            .wnRoundedField()
                            .focused($focusedField, equals: .option(index))
                            Button {
                                draft.removeOption(at: index)
                            } label: {
                                Label(L10n.string("Remove"), systemImage: "minus.circle")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                            .disabled(!draft.canRemoveOption)
                            .help(L10n.string("Remove"))
                            .accessibilityLabel(L10n.string("Remove"))
                        }
                    }
                    if draft.canAddOption {
                        Button {
                            draft.addOption()
                            focusedField = .option(draft.options.count - 1)
                        } label: {
                            Label(L10n.string("Add Option"), systemImage: "plus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                } header: {
                    Text(L10n.string("Options"))
                }

                Section {
                    WNToggle(L10n.string("Allow Multiple Answers"), isOn: $draft.allowsMultipleAnswers)

                    Picker(L10n.string("Ends"), selection: $draft.duration) {
                        ForEach(PollDraft.Duration.allCases) { duration in
                            Text(PollComposerCopy.title(for: duration)).tag(duration)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            // The footer floats over the form's end, which fades under it in the system's soft
            // scroll edge instead of stopping at a rule (M-195).
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    if let footerError = sendError ?? questionIssueMessage ?? optionsIssueMessage {
                        Text(footerError)
                            .font(.subheadline)
                            .foregroundStyle(WNColor.intentionErrorContent)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                    }
                    PollComposerFooterButtons(isSending: isSending, onCancel: onCancel, onSend: send)
                }
                .pollComposerFooterBackground()
            }
            .pollComposerSoftBottomEdge()
            .frame(minHeight: 320, idealHeight: 360, maxHeight: 520)
        }
        .disabled(isSending)
        // A focused field swallows Return before the Send button's default-action shortcut sees
        // it, so every field submits the poll itself; Tab moves between fields.
        .onSubmit(send)
        .frame(width: 440)
        .opensWithoutFieldFocus()
        .onAppear { if let initialDraft { draft = initialDraft } }
        .interactiveDismissDisabled(isSending)
        .onChange(of: draft) {
            issue = nil
            sendError = nil
        }
        .onDisappear {
            operation?.cancel()
            operation = nil
        }
    }
    private func send() {
        guard !isSending else { return }
        switch draft.validated(now: .now) {
        case .failure(let failure):
            issue = failure
            switch failure {
            case .missingQuestion, .questionTooLong:
                focusedField = .question
            case .tooFewOptions, .optionTooLong, .duplicateOption:
                break
            }
        case .success(let submission):
            isSending = true
            sendError = nil
            operation = Task {
                defer { isSending = false }
                do {
                    try await onSend(submission)
                } catch is CancellationError {
                    return
                } catch MarmotKitError.NoUsableRelay {
                    // Not worth retrying: it fails the same way until the chat's relays change.
                    sendError = UserFacingError.message(for: MarmotKitError.NoUsableRelay)
                } catch {
                    sendError = L10n.string("Couldn’t send the poll. Try again.")
                }
            }
        }
    }

    private var questionIssueMessage: String? {
        switch issue {
        case .missingQuestion: L10n.string("Enter a question.")
        case .questionTooLong: L10n.string("This question is too long.")
        default: nil
        }
    }

    private var optionsIssueMessage: String? {
        switch issue {
        case .tooFewOptions: L10n.string("Add at least two options.")
        case .optionTooLong: L10n.string("One of the options is too long.")
        case .duplicateOption: L10n.string("Each option must be different.")
        default: nil
        }
    }
}

nonisolated enum PollComposerCopy {
    static func title(for duration: PollDraft.Duration) -> String {
        switch duration {
        case .none: L10n.string("Never")
        case .oneHour: L10n.string("1 Hour")
        case .oneDay: L10n.string("1 Day")
        case .oneWeek: L10n.string("1 Week")
        }
    }
}

#Preview("Poll rows") {
    let poll = MessagePoll(
        question: "Where should we have lunch on Friday?",
        options: [
            .init(id: "0", label: "Tacos", votes: 3),
            .init(id: "1", label: "Ramen", votes: 1),
            .init(id: "2", label: "Pizza", votes: 0),
        ],
        kind: .singleChoice,
        participants: 4,
        localSelection: ["0"],
        endsAt: nil,
        isOpen: true
    )
    VStack(spacing: 12) {
        PollMessageRow(
            poll: poll,
            isOutgoing: false,
            senderName: "Alice",
            timeLabel: "12:04",
            onVote: { _ in },
            onViewVotes: {},
            timeHelp: "Friday, 4 December 2026 at 12:04",
            senderAvatar: PollSenderAvatar(
                seed: "alice",
                name: "Alice",
                sanitizedPictureURL: nil,
                imagePayload: nil,
                isVisible: true,
                onShowContact: {}
            )
        )
        PollMessageRow(
            poll: poll,
            isOutgoing: true,
            senderName: nil,
            timeLabel: "12:05",
            onVote: nil,
            deliveryIndicator: .delivered
        )
    }
    .padding()
    .frame(width: 640)
}

#Preview("Poll composer") {
    PollComposerSheet(onSend: { _ in }, onCancel: {})
}

/// Cancel and Send at the foot of the New Poll sheet.
private struct PollComposerFooterButtons: View {
    let isSending: Bool
    let onCancel: () -> Void
    let onSend: () -> Void

    var body: some View {
        HStack {
            Spacer()
            if isSending {
                ProgressView()
                    .controlSize(.small)
            }
            Button(L10n.string("Cancel"), action: onCancel)
                .wnSecondaryButtonStyle()
                .disabled(isSending)
                .keyboardShortcut(.cancelAction)
            Button(L10n.string("Send"), action: onSend)
                .wnPrimaryButtonStyle()
                .disabled(isSending)
                .keyboardShortcut(.defaultAction)
        }
        .wnSheetFooterButtons()
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

#Preview("Poll composer footer") {
    PollComposerFooterButtons(isSending: false, onCancel: {}, onSend: {})
        .frame(width: 440)
}

extension View {
    /// The system's soft scroll edge under the New Poll footer on macOS 26 and later.
    @ViewBuilder
    fileprivate func pollComposerSoftBottomEdge() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            self
        }
    }

    /// Earlier systems draw no scroll edge effect, so the footer takes the sheet's background and
    /// a rule to keep the form from showing through it.
    @ViewBuilder
    fileprivate func pollComposerFooterBackground() -> some View {
        if #available(macOS 26.0, *) {
            self
        } else {
            background(Color(nsColor: .windowBackgroundColor))
                .overlay(alignment: .top) { Divider() }
        }
    }
}
