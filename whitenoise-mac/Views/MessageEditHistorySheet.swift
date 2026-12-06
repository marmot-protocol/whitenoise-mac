//
//  MessageEditHistorySheet.swift
//  whitenoise-mac
//
//  The edit-history viewer. Prepared conversations page accepted versions directly from
//  MarmotKit, so history remains complete when its edit rows are outside the visible window.
//  The sender is named once at the top; each version is drawn as the chat bubble it was, newest
//  first, on the sender's side.
//

import MarmotKit
import SwiftUI

private struct MessageEditHistoryModifier: ViewModifier {
    @Environment(WorkspaceState.self) private var workspace
    let model: ConversationViewModel
    @State private var presented: LoadedEditHistory?

    func body(content: Content) -> some View {
        content
            // A sheet window takes its height once, when it opens, so the first page is read before
            // the sheet is shown: opening on a spinner would leave the versions clipped in a sheet
            // sized for the spinner. Changing or clearing the request cancels a read still running.
            .task(id: workspace.messagePendingEditHistory?.id) {
                guard let message = workspace.messagePendingEditHistory else {
                    presented = nil
                    return
                }
                let loaded = await LoadedEditHistory.firstPage(of: message, model: model)
                guard !Task.isCancelled else { return }
                presented = loaded
            }
            .sheet(
                item: $presented,
                onDismiss: { workspace.messagePendingEditHistory = nil }
            ) { loaded in
                MessageEditHistoryView(loaded: loaded, model: model)
            }
    }
}

/// The first page of a message's edit history, read before the sheet opens.
private struct LoadedEditHistory: Identifiable {
    let message: MessageItem
    let versions: [TimelineEditVersionFfi]
    let cursor: TimelineEditVersionFfi?
    let hasMore: Bool
    let errorMessage: String?

    var id: String { message.id }

    @MainActor
    static func firstPage(of message: MessageItem, model: ConversationViewModel) async -> LoadedEditHistory {
        do {
            let page = try await model.editHistory(messageIdHex: message.id, before: nil)
            let cursor = page.versions.first
            return LoadedEditHistory(
                message: message,
                versions: page.versions.reversed(),
                cursor: cursor,
                hasMore: page.hasMoreBefore && cursor != nil,
                errorMessage: nil
            )
        } catch {
            return LoadedEditHistory(
                message: message, versions: [], cursor: nil, hasMore: false,
                errorMessage: UserFacingError.message(for: error)
            )
        }
    }
}

extension View {
    func messageEditHistory(model: ConversationViewModel) -> some View {
        modifier(MessageEditHistoryModifier(model: model))
    }
}

private struct MessageEditHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    let message: MessageItem
    let model: ConversationViewModel
    @State private var versions: [TimelineEditVersionFfi]
    @State private var cursor: TimelineEditVersionFfi?
    @State private var hasMore: Bool
    @State private var isLoading = false
    @State private var errorMessage: String?

    init(loaded: LoadedEditHistory, model: ConversationViewModel) {
        message = loaded.message
        self.model = model
        _versions = State(initialValue: loaded.versions)
        _cursor = State(initialValue: loaded.cursor)
        _hasMore = State(initialValue: loaded.hasMore)
        _errorMessage = State(initialValue: loaded.errorMessage)
    }

    var body: some View {
        MessageEditHistoryContentView(
            sender: MessageEditHistorySender(message: message),
            versions: versions,
            isLoading: isLoading,
            errorMessage: errorMessage,
            hasMore: hasMore,
            onLoadMore: { Task { await loadNextPage() } },
            onClose: { dismiss() }
        )
    }

    @MainActor
    private func loadNextPage() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await model.editHistory(messageIdHex: message.id, before: cursor)
            try Task.checkCancellation()
            let known = Set(versions.map(\.messageIdHex))
            let next = page.versions.reversed().filter { !known.contains($0.messageIdHex) }
            versions.append(contentsOf: next)
            cursor = page.versions.first
            hasMore = page.hasMoreBefore && cursor != nil
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = UserFacingError.message(for: error)
        }
    }
}

/// Who sent the message whose versions the sheet lists, as plain values so the sheet previews and
/// tests without a workspace.
struct MessageEditHistorySender {
    let accountIdHex: String
    let name: String
    let sanitizedPictureURL: URL?
    let imagePayload: DownloadedMediaPayload?
    let isOutgoing: Bool

    init(
        accountIdHex: String,
        name: String,
        sanitizedPictureURL: URL? = nil,
        imagePayload: DownloadedMediaPayload? = nil,
        isOutgoing: Bool
    ) {
        self.accountIdHex = accountIdHex
        self.name = name
        self.sanitizedPictureURL = sanitizedPictureURL
        self.imagePayload = imagePayload
        self.isOutgoing = isOutgoing
    }

    init(message: MessageItem) {
        self.init(
            accountIdHex: message.senderAccountIdHex,
            name: message.senderName,
            sanitizedPictureURL: message.senderSanitizedPictureURL,
            imagePayload: message.senderImagePayload,
            isOutgoing: message.isOutgoing
        )
    }
}

/// What a version is called above its bubble.
nonisolated enum MessageEditHistoryVersionKind: Equatable {
    case current
    case previous
    case original

    /// The newest version is the current one. The oldest is called the original only once no
    /// earlier page remains: until then it is a page boundary, not provably the first version.
    static func kind(at index: Int, count: Int, hasMore: Bool) -> Self {
        if index == 0 { return .current }
        if index == count - 1, !hasMore { return .original }
        return .previous
    }

    var label: String {
        switch self {
        case .current: L10n.string("Current")
        case .previous: L10n.string("Previous")
        case .original: L10n.string("Original")
        }
    }
}

/// The edit-history sheet layout, taking plain state so it previews and tests without a workspace.
struct MessageEditHistoryContentView: View {
    let sender: MessageEditHistorySender
    let versions: [TimelineEditVersionFfi]
    let isLoading: Bool
    let errorMessage: String?
    let hasMore: Bool
    let onLoadMore: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.string("Edit History"))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                MessageEditHistorySenderHeader(sender: sender)
                    // On the sender's side, as the versions below are.
                    .frame(maxWidth: .infinity, alignment: sender.isOutgoing ? .trailing : .leading)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)

            FittedSheetScrollView(maximumHeight: FittedSheetSize.editHistoryMaximumScrollHeight) {
                VStack(alignment: .leading, spacing: 14) {
                    if versions.isEmpty, !isLoading, errorMessage == nil {
                        // The row is marked Edited, so "no earlier versions" would contradict it: the
                        // versions exist, this Mac just holds none of them.
                        Text(L10n.string("Earlier versions aren’t available on this Mac."))
                            .font(.subheadline)
                            .foregroundStyle(WNColor.messageReceivedSecondaryContent)
                    }
                    ForEach(Array(versions.enumerated()), id: \.element.messageIdHex) { index, version in
                        MessageEditHistoryVersionRow(
                            version: version,
                            kind: .kind(at: index, count: versions.count, hasMore: hasMore),
                            isOutgoing: sender.isOutgoing
                        )
                    }
                    if isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.subheadline)
                            .foregroundStyle(WNColor.intentionErrorContent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if errorMessage != nil || hasMore {
                        Button(
                            errorMessage != nil ? L10n.string("Retry") : L10n.string("Load More"), action: onLoadMore
                        )
                        .wnSecondaryButtonStyle()
                        .disabled(isLoading)
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }

            ReadOnlySheetFooter(onDone: onClose)
        }
        .frame(width: FittedSheetSize.editHistoryWidth)
        .presentationSizing(.fitted)
        .onExitCommand(perform: onClose)
    }
}

/// The sender's avatar and name, shown once above the versions.
private struct MessageEditHistorySenderHeader: View {
    let sender: MessageEditHistorySender

    var body: some View {
        // The avatar sits on the outer edge: "You" then the avatar for your own message, the avatar
        // then the name for someone else's.
        HStack(spacing: 8) {
            if sender.isOutgoing {
                MessageEditHistorySenderName(sender: sender)
                MessageEditHistorySenderAvatar(sender: sender)
            } else {
                MessageEditHistorySenderAvatar(sender: sender)
                MessageEditHistorySenderName(sender: sender)
            }
        }
    }
}

private struct MessageEditHistorySenderAvatar: View {
    let sender: MessageEditHistorySender

    var body: some View {
        ProfileImageAvatarView(
            seed: sender.accountIdHex,
            initials: sender.name,
            sanitizedPictureURL: sender.sanitizedPictureURL,
            localImagePayload: sender.imagePayload,
            size: 28,
            isSelected: false
        )
        .accessibilityHidden(true)
    }
}

private struct MessageEditHistorySenderName: View {
    let sender: MessageEditHistorySender

    var body: some View {
        Text(sender.isOutgoing ? L10n.string("You") : PeerDisplayText.strippingBidiControls(sender.name))
            .font(MessageTypography.senderName)
            .foregroundStyle(WNColor.textPrimary)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

/// One version: its label and full date, then its text in the message's own bubble, on the
/// sender's side as it is in the transcript.
private struct MessageEditHistoryVersionRow: View {
    let version: TimelineEditVersionFfi
    let kind: MessageEditHistoryVersionKind
    let isOutgoing: Bool

    private var polarity: MessageBubblePolarity { MessageBubblePolarity(isOutgoing: isOutgoing) }
    private var alignment: HorizontalAlignment { isOutgoing ? .trailing : .leading }
    private var frameAlignment: Alignment { isOutgoing ? .trailing : .leading }
    /// An earlier version's bubble fill, as a share of the ordinary fill: quieter than Current
    /// while still reading as a bubble on the sheet. Its text takes the bubble's secondary colour.
    static let earlierVersionFillOpacity: Double = 0.75
    private var isEarlier: Bool { kind != .current }

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            HStack(spacing: 6) {
                Text(kind.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(kind == .current ? WNColor.textPrimary : WNColor.messageReceivedSecondaryContent)
                Text(MessageEditHistoryDate.text(forUnixSeconds: version.editedAt))
                    .font(.caption)
                    .foregroundStyle(WNColor.messageReceivedSecondaryContent)
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .combine)

            Text(version.plaintext)
                .font(MessageTypography.body)
                // Earlier versions are muted with the bubble's secondary text on a quieter fill,
                // set apart rather than faded as a layer, so selection and contrast stay intact.
                .foregroundStyle(isEarlier ? polarity.secondaryContent : polarity.content)
                .tint(polarity.content)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background {
                    BubbleBackground(polarity: polarity)
                        .opacity(isEarlier ? Self.earlierVersionFillOpacity : 1)
                }
                .environment(\.messageBubblePolarity, polarity)
        }
        // The opposite side keeps a margin, as the transcript does, so the bubble reads as sent or
        // received rather than as a full-width card.
        .padding(isOutgoing ? .leading : .trailing, 40)
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    }
}

/// The full localized date with a shortened time, in the device's locale and clock: "Friday,
/// 4 December 2026 at 9:35".
nonisolated enum MessageEditHistoryDate {
    static let style = Date.FormatStyle()
        .weekday(.wide)
        .day()
        .month(.wide)
        .year()
        .hour()
        .minute()

    /// In the app's chosen language, as every other date in the transcript.
    static func text(forUnixSeconds seconds: UInt64) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(style.locale(AppLanguage.currentLocale))
    }
}

/// A read-only sheet's footer (M-9, M-31): one Done, the large primary capsule and the default
/// action. The sheet adds `.onExitCommand` so Escape still closes it.
struct ReadOnlySheetFooter: View {
    let onDone: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(L10n.string("Done"), action: onDone)
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
        }
        .wnSheetFooterButtons()
        // The content above ends in its own 20 pt padding, so the button sits 20 pt from it and
        // from the sheet's bottom edge, as it does from the sides.
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
}

#Preview("Read-only sheet footer") {
    ReadOnlySheetFooter(onDone: {})
        .frame(width: 420)
}

#if DEBUG
    #Preview("Edit history – received") {
        MessageEditHistoryContentView(
            sender: MessageEditHistorySender(
                accountIdHex: String(repeating: "b", count: 64), name: "Samir Hale", isOutgoing: false),
            versions: [
                TimelineEditVersionFfi(
                    messageIdHex: "v2",
                    editedAt: 1_760_003_600,
                    plaintext: "Meeting moved to 3pm in the north room."
                ),
                TimelineEditVersionFfi(
                    messageIdHex: "v1",
                    editedAt: 1_760_000_000,
                    plaintext: "Meeting moved to 2pm."
                ),
            ],
            isLoading: false,
            errorMessage: nil,
            hasMore: false,
            onLoadMore: {},
            onClose: {}
        )
    }

    #Preview("Edit history – sent, more to load") {
        MessageEditHistoryContentView(
            sender: MessageEditHistorySender(
                accountIdHex: String(repeating: "a", count: 64), name: "Leena Finch", isOutgoing: true),
            versions: [
                TimelineEditVersionFfi(
                    messageIdHex: "v3",
                    editedAt: 1_765_000_000,
                    plaintext: "Running ten minutes late, start without me."
                ),
                TimelineEditVersionFfi(
                    messageIdHex: "v2",
                    editedAt: 1_764_999_700,
                    plaintext: "Running five minutes late."
                ),
            ],
            isLoading: false,
            errorMessage: nil,
            hasMore: true,
            onLoadMore: {},
            onClose: {}
        )
    }

    #Preview("Edit history – none on this Mac") {
        MessageEditHistoryContentView(
            sender: MessageEditHistorySender(
                accountIdHex: String(repeating: "b", count: 64), name: "Samir Hale", isOutgoing: false),
            versions: [],
            isLoading: false,
            errorMessage: nil,
            hasMore: false,
            onLoadMore: {},
            onClose: {}
        )
    }

    #Preview("Edit history – error") {
        MessageEditHistoryContentView(
            sender: MessageEditHistorySender(
                accountIdHex: String(repeating: "b", count: 64), name: "Samir Hale", isOutgoing: false),
            versions: [],
            isLoading: false,
            errorMessage: "Storage is temporarily busy. Try again.",
            hasMore: false,
            onLoadMore: {},
            onClose: {}
        )
    }
#endif
