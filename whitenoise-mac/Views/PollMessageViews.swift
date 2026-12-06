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
    /// Opens the "View Votes" sheet. Nil while nobody has voted, which hides the affordance.
    var onViewVotes: (() -> Void)? = nil
    /// The own poll's delivery mark (`MessageItem.pollDeliveryIndicator`); `.none` draws nothing.
    var deliveryIndicator: MessageDeliveryIndicator = .none
    /// The send time's full date, for hover help (`MessageItem.timestampHelp`).
    var timeHelp: String? = nil
    /// An incoming group poll's sender, drawn in the same leading gutter as a bubble's. Nil for an
    /// own poll and in a direct chat, which reserve no gutter.
    var senderAvatar: PollSenderAvatar? = nil
    /// The transcript is in selection mode: an own poll steps in with the sent bubbles.
    var isSelecting = false
    /// The poll's own disappearing countdown, drawn after its time as a bubble's is.
    var retention: PollFooterRetention? = nil

    var body: some View {
        VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 6) {
            if let senderName, !isOutgoing {
                Text(senderName)
                    .font(MessageTypography.senderName)
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                    .padding(.horizontal, 4)
            }
            PollMessageCard(
                poll: poll,
                isOutgoing: isOutgoing,
                timeLabel: timeLabel,
                pendingSelection: pendingSelection,
                onVote: onVote,
                onViewVotes: onViewVotes,
                deliveryIndicator: deliveryIndicator,
                timeHelp: timeHelp,
                retention: retention
            )
        }
        .frame(maxWidth: .infinity, alignment: isOutgoing ? .trailing : .leading)
        .padding(isOutgoing ? .leading : .trailing, MessageBubble.openSideReserve)
        // An own poll keeps the same trailing edge as a sent bubble.
        .padding(.trailing, isOutgoing ? MessageSelectionMark.contentClearance(isSelecting: isSelecting) : 0)
        // Every row of a run keeps the gutter so its cards line up with the run's bubbles; only the
        // run's last row fills it, level with the card's bottom as a bubble's avatar is.
        .padding(.leading, senderAvatar == nil ? 0 : PollSenderAvatar.gutterWidth)
        .overlay(alignment: .bottomLeading) {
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
    let timeLabel: String
    var pendingSelection: [String]? = nil
    let onVote: ((String) -> Void)?
    var onViewVotes: (() -> Void)? = nil
    var deliveryIndicator: MessageDeliveryIndicator = .none
    var timeHelp: String? = nil
    var retention: PollFooterRetention? = nil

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
                timeLabel: timeLabel,
                pendingSelection: pendingSelection,
                onVote: onVote,
                onViewVotes: onViewVotes,
                deliveryIndicator: deliveryIndicator,
                timeHelp: timeHelp,
                retention: retention
            )
        }
    }
}

private struct PollMessageCardContent: View {
    let poll: MessagePoll
    let isOpen: Bool
    let isOutgoing: Bool
    let timeLabel: String
    let pendingSelection: [String]?
    let onVote: ((String) -> Void)?
    let onViewVotes: (() -> Void)?
    let deliveryIndicator: MessageDeliveryIndicator
    let timeHelp: String?
    let retention: PollFooterRetention?

    private var polarity: MessageBubblePolarity { MessageBubblePolarity(isOutgoing: isOutgoing) }

    /// Once this account has voted, or a vote is on its way, the card no longer says how to vote:
    /// the marked option already shows the choice, and clicking another still changes it.
    private var hasVoted: Bool {
        !poll.localSelection.isEmpty || pendingSelection?.isEmpty == false
    }

    private var instruction: String {
        guard isOpen, onVote != nil, !hasVoted else { return L10n.string("Poll") }
        return poll.isMultipleChoice
            ? L10n.string("Poll · Select one or more") : L10n.string("Poll · Select one")
    }

    var body: some View {
        let confirmed = Set(poll.localSelection)
        let showsPendingProgress = isOpen && pendingSelection != nil
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(PeerDisplayText.strippingBidiControls(poll.question))
                    .font(MessageTypography.bodySemibold)
                    .foregroundStyle(polarity.content)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                // How to vote only while this account can; a closed or read-only poll is just a
                // poll, and its footer says how it ended.
                Label(instruction, systemImage: "chart.bar.xaxis")
                    .font(.caption)
                    .foregroundStyle(polarity.secondaryContent)
            }

            ForEach(poll.options) { option in
                let visualState = PollOptionVisualState.resolve(
                    optionID: option.id,
                    confirmedSelection: confirmed,
                    pendingSelection: pendingSelection,
                    isOpen: isOpen
                )
                PollOptionRow(
                    option: option,
                    visualState: visualState,
                    isMultipleChoice: poll.isMultipleChoice,
                    fraction: PollPresentation.fraction(votes: option.votes, participants: poll.participants),
                    polarity: polarity,
                    onVote: isOpen ? onVote : nil
                )
            }

            if let onViewVotes, poll.participants > 0 {
                PollViewVotesButton(polarity: polarity, action: onViewVotes)
            }

            // One line while the status and the time both fit; otherwise the status keeps its own
            // line and the time and delivery mark close the card on the next, never splitting a
            // deadline across lines.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    PollFooterStatus(
                        poll: poll,
                        isOpen: isOpen,
                        showsPendingProgress: showsPendingProgress,
                        polarity: polarity
                    )
                    .fixedSize()
                    Spacer(minLength: 8)
                    PollFooterTime(
                        timeLabel: timeLabel,
                        timeHelp: timeHelp,
                        deliveryIndicator: deliveryIndicator,
                        retention: retention,
                        polarity: polarity
                    )
                }
                VStack(alignment: .leading, spacing: 4) {
                    PollFooterStatus(
                        poll: poll,
                        isOpen: isOpen,
                        showsPendingProgress: showsPendingProgress,
                        polarity: polarity
                    )
                    PollFooterTime(
                        timeLabel: timeLabel,
                        timeHelp: timeHelp,
                        deliveryIndicator: deliveryIndicator,
                        retention: retention,
                        polarity: polarity
                    )
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .font(MessageTypography.footer)
            .foregroundStyle(polarity.secondaryContent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 300, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: MessageBubbleShape.cornerRadius, style: .continuous)
                .fill(polarity.fill)
        }
    }
}

/// The footer's vote count and deadline (or "Final results"), with the in-flight vote's progress.
/// The deadline is the short form; its full date and time are the hover help.
private struct PollFooterStatus: View {
    let poll: MessagePoll
    let isOpen: Bool
    let showsPendingProgress: Bool
    let polarity: MessageBubblePolarity

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if showsPendingProgress {
                ProgressView()
                    .controlSize(.mini)
                    .tint(polarity.secondaryContent)
                    .accessibilityLabel(L10n.string("Sending…"))
            }
            Text(PollFooter.text(poll: poll, isOpen: isOpen))
                .help(PollFooter.deadlineHelp(poll: poll, isOpen: isOpen) ?? "")
        }
    }
}

/// A poll's disappearing countdown and the expiry its hover help names.
struct PollFooterRetention {
    let countdown: MessageRetentionCountdown
    /// The exact expiry (`MessageItem.retentionExpirationLabel`).
    let help: String?
}

/// The poll's send time with its delivery mark, dated in the hover help like a bubble's time, and
/// the poll's own disappearing countdown after it, in the same order as a bubble's footer.
private struct PollFooterTime: View {
    let timeLabel: String
    let timeHelp: String?
    let deliveryIndicator: MessageDeliveryIndicator
    let retention: PollFooterRetention?
    let polarity: MessageBubblePolarity

    var body: some View {
        // The bubble footer's spacing between the delivery mark and the time.
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            PollDeliveryMark(indicator: deliveryIndicator, polarity: polarity)
            Text(timeLabel)
                .monospacedDigit()
                .help(timeHelp ?? "")
            if let retention {
                MessageRetentionIndicator(countdown: retention.countdown)
                    .help(retention.help ?? "")
            }
        }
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

/// The card's way into the voter list. Polls are not anonymous, so this shows who picked what.
private struct PollViewVotesButton: View {
    @State private var isHovering = false
    let polarity: MessageBubblePolarity
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(L10n.string("View Votes"), systemImage: "person.2")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(polarity.content)
                // Pointing at it dims the label a step, as a link in the bubble does.
                .opacity(isHovering ? PollHover.dimmedOpacity : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { isHovering = $0 }
    }
}

/// The quiet hover feedback of the card's clickable parts.
private enum PollHover {
    /// A text control under the pointer.
    static let dimmedOpacity: Double = 0.7
    /// The wash behind an option row under the pointer, in the card's own ink.
    static let optionWashOpacity: Double = 0.06
}

private struct PollOptionRow: View {
    @State private var isHovering = false
    let option: MessagePoll.Option
    let visualState: PollOptionVisualState
    let isMultipleChoice: Bool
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
            isMultipleChoice: isMultipleChoice,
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
                            .padding(.vertical, -4)
                    }
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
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

private struct PollOptionRowContent: View {
    let label: String
    let votes: UInt64
    let visualState: PollOptionVisualState
    let isMultipleChoice: Bool
    let fraction: Double
    let polarity: MessageBubblePolarity

    private var symbol: String {
        switch (isMultipleChoice, visualState.isConfirmedSelection) {
        case (true, true): "checkmark.square.fill"
        case (true, false): "square"
        case (false, true): "checkmark.circle.fill"
        case (false, false): "circle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(
                        visualState.isConfirmedSelection ? polarity.content : polarity.secondaryContent
                    )
                    .accessibilityHidden(true)
                Text(label)
                    .foregroundStyle(polarity.content)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if visualState.isPendingChange {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(polarity.content)
                        .accessibilityHidden(true)
                }
                Text(votes, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(polarity.secondaryContent)
                    .accessibilityHidden(true)
            }
            .font(.subheadline)

            ProgressView(value: min(1, max(0, fraction)), total: 1)
                .progressViewStyle(PollResultProgressStyle(polarity: polarity))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

private struct PollResultProgressStyle: ProgressViewStyle {
    let polarity: MessageBubblePolarity

    func makeBody(configuration: Configuration) -> some View {
        let fraction = configuration.fractionCompleted ?? 0
        Capsule()
            .fill(AttachmentRowPalette.controlFill(isOutgoing: polarity == .sent))
            .frame(height: 4)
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
    static func votes(_ count: UInt64) -> String {
        L10n.plural("%lld votes", count)
    }

    static func text(poll: MessagePoll, isOpen: Bool, locale: Locale = AppLanguage.currentLocale) -> String {
        let votes = votes(poll.participants)
        if !isOpen {
            return "\(votes) · \(L10n.string("Final results"))"
        }
        if let endsAt = poll.endsAt {
            let date = Date(timeIntervalSince1970: TimeInterval(endsAt))
            let deadline = DisplayText.shortDeadline(for: date, locale: locale)
            return "\(votes) · \(String(format: L10n.string("Ends %@", locale: locale), deadline))"
        }
        return votes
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

/// Sheet for composing a group poll. It dismisses only after MDK accepts the poll.
struct PollComposerSheet: View {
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

            Form {
                Section {
                    TextField(L10n.string("Ask a question"), text: $draft.question, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(1...4)
                        .focused($focusedField, equals: .question)
                } header: {
                    Text(L10n.string("Question"))
                }

                Section {
                    ForEach(draft.options.indices, id: \.self) { index in
                        HStack(spacing: 8) {
                            TextField(
                                String(format: L10n.string("Option %lld"), Int64(index + 1)),
                                text: $draft.options[index]
                            )
                            .labelsHidden()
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
            .frame(minHeight: 320, idealHeight: 360, maxHeight: 520)

            if let footerError = sendError ?? questionIssueMessage ?? optionsIssueMessage {
                Text(footerError)
                    .font(.subheadline)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }

            Divider()

            HStack {
                Button(L10n.string("Cancel"), action: onCancel)
                    .wnSecondaryButtonStyle()
                    .disabled(isSending)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                }
                Button(L10n.string("Send"), action: send)
                    .wnPrimaryButtonStyle()
                    .disabled(isSending)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .disabled(isSending)
        // A focused field swallows Return before the Send button's default-action shortcut sees
        // it, so every field submits the poll itself; Tab moves between fields.
        .onSubmit(send)
        .frame(width: 440)
        .interactiveDismissDisabled(isSending)
        .onChange(of: draft) {
            issue = nil
            sendError = nil
        }
        .onAppear { focusedField = .question }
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
            deliveryIndicator: .delivered,
            retention: MessageRetentionCountdown(
                retentionSeconds: 3_600,
                retentionExpiresAt: UInt64(Date.now.timeIntervalSince1970) + 1_800
            ).map { PollFooterRetention(countdown: $0, help: nil) }
        )
    }
    .padding()
    .frame(width: 640)
}

#Preview("Poll composer") {
    PollComposerSheet(onSend: { _ in }, onCancel: {})
}
