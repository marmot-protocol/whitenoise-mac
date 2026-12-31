import MarmotKit
import SwiftUI

/// An open "@query" left of the caret, published by the text view so the shell can show the
/// mention picker. `tokenRange` is the "@…caret" span to replace when a candidate is chosen.
struct ComposerMentionContext: Equatable {
    let query: String
    let tokenRange: NSRange
}

/// A key the text view hands the mention picker while an "@query" is open: Tab or Return takes
/// the highlighted candidate, the arrows move the highlight, and Escape closes the picker.
nonisolated enum ComposerMentionCommand: Equatable {
    case accept
    case moveUp
    case moveDown
    case dismiss

    /// Where the highlight lands after this key among `count` rows. The arrows stop at either
    /// end rather than wrapping.
    func movingHighlight(_ index: Int, among count: Int) -> Int {
        switch self {
        case .accept, .dismiss: index
        case .moveUp: max(index - 1, 0)
        case .moveDown: min(index + 1, count - 1)
        }
    }
}

/// A caret-preserving mention insertion the text view applies on the next update, mirroring
/// `ComposerEmojiInsertion` but replacing the "@query" token rather than the current selection.
struct ComposerMentionInsertion: Equatable {
    let id = UUID()
    let scope: WorkspaceState.ComposerDraftKey
    let range: NSRange
    let expectedText: String
    let displayText: String
    let npub: String

    init(
        scope: WorkspaceState.ComposerDraftKey,
        context: ComposerMentionContext,
        candidate: ComposerMentionCandidate
    ) {
        self.scope = scope
        range = context.tokenRange
        expectedText = "@\(context.query)"
        displayText = "@\(candidate.displayName)"
        npub = candidate.npub
    }

    var replacement: String { "\(displayText) " }
}

/// Autocomplete list of mentionable group members, shown above the composer while an "@query"
/// is open. One row is always highlighted — the top one to begin with; Up, Down and the pointer
/// move it. Click a row, or press Tab or Return to take the highlighted one; the caret stays in
/// the text field. Escape closes it.
///
/// Sized to its rows rather than the composer (`ComposerMentionPickerMetrics.width`, narrower when
/// the pane is), and taller lists scroll after a few rows so a large group never pushes the
/// transcript away.
struct ComposerMentionPicker: View {
    let candidates: [ComposerMentionCandidate]
    let highlightedIndex: Int
    let onHighlight: (Int) -> Void
    let onSelect: (ComposerMentionCandidate) -> Void

    var body: some View {
        // Only a name shared by two candidates needs a second line to tell them apart.
        let collidingNames = ComposerMentionPickerMetrics.collidingNames(in: candidates)
        let ambiguousNames = ComposerMentionPickerMetrics.candidatesSharingBothNames(in: candidates)
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                        ComposerMentionRow(
                            candidate: candidate,
                            showsIdentity: collidingNames.contains(candidate.displayName),
                            identifiesByAccount: ambiguousNames.contains(candidate.id),
                            isHighlighted: index == highlightedIndex,
                            onHover: { onHighlight(index) },
                            onSelect: { onSelect(candidate) }
                        )
                        .id(candidate.id)
                    }
                }
                .padding(.vertical, ComposerMentionPickerMetrics.verticalInset)
            }
            .scrollIndicators(.automatic)
            .scrollDisabled(candidates.count <= ComposerMentionPickerMetrics.visibleRows)
            .frame(height: ComposerMentionPickerMetrics.height(forRows: candidates.count))
            .onChange(of: highlightedIndex) { _, index in
                // The keyboard highlight stays on screen as the arrows walk past the visible rows.
                guard candidates.indices.contains(index) else { return }
                proxy.scrollTo(candidates[index].id)
            }
        }
        .frame(maxWidth: ComposerMentionPickerMetrics.width)
        .modifier(
            ComposerMentionPickerSurface(
                shape: RoundedRectangle(cornerRadius: ComposerMentionPickerMetrics.cornerRadius, style: .continuous)
            )
        )
        .accessibilityIdentifier("composer.mentionPicker")
    }
}

/// The list floats over the transcript, so its glass is tinted with the window background (as the
/// profile switcher's panel is) and bubbles behind it, dark outgoing ones included, don't read
/// through the names.
struct ComposerMentionPickerSurface<S: Shape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.6)), in: shape)
        } else {
            content
                .background(.thickMaterial, in: shape)
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        }
    }
}

enum ComposerMentionPickerMetrics {
    static let width: CGFloat = 300
    /// A completion list's row: one line of text beside a small avatar.
    static let rowHeight: CGFloat = 28
    static let avatarSize: CGFloat = 20
    static let visibleRows = 5
    static let verticalInset: CGFloat = 4
    static let cornerRadius: CGFloat = 12
    static let highlightInset: CGFloat = 4
    /// Concentric with the list's corners: the outer radius less the highlight's inset.
    static let highlightCornerRadius = cornerRadius - highlightInset

    /// The list's height: every row up to `visibleRows`, then a fixed window that scrolls.
    static func height(forRows count: Int) -> CGFloat {
        CGFloat(min(max(count, 1), visibleRows)) * rowHeight + verticalInset * 2
    }

    static func collidingNames(in candidates: [ComposerMentionCandidate]) -> Set<String> {
        var seen = Set<String>()
        var colliding = Set<String>()
        for candidate in candidates where !seen.insert(candidate.displayName).inserted {
            colliding.insert(candidate.displayName)
        }
        return colliding
    }

    /// The candidates whose label and published name both match another candidate's, so only
    /// their account tells them apart.
    static func candidatesSharingBothNames(in candidates: [ComposerMentionCandidate]) -> Set<String> {
        let counts = Dictionary(grouping: candidates) { [$0.displayName, $0.publishedDisplayName ?? ""] }
        return Set(counts.values.filter { $0.count > 1 }.flatMap { $0.map(\.id) })
    }
}

private struct ComposerMentionRow: View {
    let candidate: ComposerMentionCandidate
    /// Whether a second line names who this is, for a display name another candidate shares.
    let showsIdentity: Bool
    /// Whether the published name would repeat another row's too, so the account is shown instead.
    let identifiesByAccount: Bool
    let isHighlighted: Bool
    let onHover: () -> Void
    let onSelect: () -> Void

    /// Under a private nickname, who the person actually publishes as says more about which of two
    /// same-named contacts this is than their npub, unless that name is shared as well.
    private var identity: String? {
        guard showsIdentity else { return nil }
        if !identifiesByAccount, let published = candidate.publishedDisplayName {
            return published
        }
        return DisplayText.short(candidate.npub.isEmpty ? candidate.memberIdHex : candidate.npub)
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                ProfileImageAvatarView(
                    seed: candidate.accountIdHex,
                    initials: candidate.displayName,
                    sanitizedPictureURL: candidate.sanitizedPictureURL,
                    localImagePayload: candidate.imagePayload,
                    profileID: candidate.accountIdHex,
                    size: ComposerMentionPickerMetrics.avatarSize,
                    isSelected: false
                )
                // One line, as a completion list has: a shared name is told apart by who it is,
                // after it in secondary ink. The shared name is the same on every colliding row,
                // so it gives way first when the row runs short and the part that tells the rows
                // apart stays readable; it keeps a few characters so the row still has a name.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(candidate.displayName)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(minWidth: identity == nil ? nil : 48, alignment: .leading)
                        .layoutPriority(identity == nil ? 1 : 0)
                    if let identity {
                        Text(identity)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: ComposerMentionPickerMetrics.rowHeight)
            .contentShape(Rectangle())
            .background {
                // The quiet keyboard-target fill the sidebar uses: Tab and Return act on this
                // row, and the text keeps its own colour on it.
                if isHighlighted {
                    RoundedRectangle(
                        cornerRadius: ComposerMentionPickerMetrics.highlightCornerRadius, style: .continuous
                    )
                    .fill(Color.primary.opacity(0.11))
                    .padding(.horizontal, ComposerMentionPickerMetrics.highlightInset)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { if $0 { onHover() } }
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}

#Preview("Mention picker") {
    @Previewable @State var highlightedIndex = 0
    let candidates = ["Alice", "Bob", "Carol"].enumerated().map { index, name in
        ComposerMentionCandidate(
            details: GroupMemberDetailsFfi(
                memberIdHex: String(repeating: "\(index + 1)", count: 64),
                account: nil,
                local: false,
                isAdmin: false,
                isSelf: false,
                npub: "npub1\(name.lowercased())",
                displayName: name
            )
        )
    }
    ComposerMentionPicker(
        candidates: candidates,
        highlightedIndex: highlightedIndex,
        onHighlight: { highlightedIndex = $0 },
        onSelect: { _ in }
    )
    .padding()
}
