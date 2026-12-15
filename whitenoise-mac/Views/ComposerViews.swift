//
//  ComposerViews.swift
//  whitenoise-mac
//
//  Composition surface: the conversation header, pending-media draft strip
//  and thumbnail decoding, voice-recording composer and audio waveform,
//  timeline loading rows, reply context, the new-chat column/form/recipient
//  card, and the profile-image avatar. Extracted verbatim from
//  MessengerShellView.swift (no behavior change).
//

import AVFoundation
import AppKit
import ImageIO
import MarmotKit
import SwiftUI
import UniformTypeIdentifiers

/// AppKit ranges index UTF-16 code units. Canonically equivalent spellings can have different
/// boundaries, so edits guarded by an NSRange need the exact representation of the draft.
nonisolated struct ComposerEditorText: Equatable {
    let string: String

    init(_ string: String) {
        self.string = string
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.string.utf16.elementsEqual(rhs.string.utf16)
    }
}

/// Text the field inserts on its next update without moving the caret elsewhere: an emoji at the
/// selection, or dictated words at the caret dictation started from (`range`). A `range` no longer
/// inside the text falls back to the selection.
struct ComposerEmojiInsertion: Equatable {
    let id = UUID()
    let emoji: String
    var range: NSRange?
    var draftKey: WorkspaceState.ComposerDraftKey?
    var editedMessageID: String?
    var expectedText: ComposerEditorText?
    /// An emoji pick returns to typing. A speech update respects the current first responder.
    var requestsFocus = true
    /// Escape reinstates selected identities together with the text it restores.
    var restoredMentions: [ComposerMentionSelection]?
    /// An optional mention marker added inside the inserted text (its `range` is relative to the
    /// start of `emoji`), e.g. `@Agent /command` inserted in a group chat.
    var addedMention: ComposerMentionSelection?
}

/// Where the field's caret is, kept outside SwiftUI's observation: it changes with every caret move
/// and nothing redraws from it. Dictation reads it when it starts: its words go in there (M-180).
@MainActor
final class ComposerCaretTracker {
    weak var textView: NSTextView?

    func focusPreservingSelection() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }

    private var selection = NSRange(location: NSNotFound, length: 0)
    private var textLength = 0

    func reset() {
        selection = NSRange(location: NSNotFound, length: 0)
        textLength = 0
    }

    func update(selection: NSRange, textLength: Int) {
        self.selection = selection
        self.textLength = textLength
    }

    /// The caret's range in `text`, or the end of it when the caret was never placed or `text` is
    /// no longer the text it was placed in.
    func selection(in text: String) -> NSRange {
        let length = (text as NSString).length
        guard selection.location != NSNotFound, textLength == length,
            NSMaxRange(selection) <= length
        else { return NSRange(location: length, length: 0) }
        return selection
    }
}

/// Where a draft taller than the field is scrolled to, for the field's own scroll knob: the text
/// view's system scroller is off, because it would take a column beside the text and draw a track.
/// The text view reports here; the knob reads it and drags through it.
@MainActor @Observable
final class ComposerTextScroll {
    /// The draft is taller than the field.
    private(set) var overflows = false
    /// Expanding can reveal more lines, even if the expanded field currently shows the full draft.
    var exceedsCollapsedHeight = false
    /// The scrolled offset, 0 at the top of the draft and 1 at its end.
    private(set) var position: CGFloat = 0
    /// The share of the draft in view, 0 to 1.
    private(set) var proportion: CGFloat = 1
    @ObservationIgnored private weak var scrollView: NSScrollView?

    func update(from scrollView: NSScrollView) {
        self.scrollView = scrollView
        let content = scrollView.documentView?.frame.height ?? 0
        let visible = scrollView.contentView.bounds.height
        let overflows = content > visible + 0.5
        let proportion = overflows ? max(0, min(1, visible / content)) : 1
        let position = overflows ? max(0, min(1, scrollView.contentView.bounds.minY / (content - visible))) : 0
        if overflows != self.overflows { self.overflows = overflows }
        if abs(proportion - self.proportion) > 0.001 { self.proportion = proportion }
        if abs(position - self.position) > 0.001 { self.position = position }
    }

    /// Scrolls the draft so `position` (0 top, 1 end) is in view.
    func scroll(to position: CGFloat) {
        guard let scrollView, let content = scrollView.documentView?.frame.height else { return }
        let visible = scrollView.contentView.bounds.height
        guard content > visible else { return }
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, min(1, position)) * (content - visible)))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// The field's scroll knob while the draft is taller than the field: a thin gray capsule on
/// the field's trailing edge, no track, 4 pt in from the edge like the attachment tiles. Dragging
/// it, or clicking where it runs, scrolls the draft.
struct ComposerScrollKnob: View {
    static let width: CGFloat = 4
    static let minLength: CGFloat = 16

    let position: CGFloat
    let proportion: CGFloat
    let onScroll: (CGFloat) -> Void

    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let length = max(Self.minLength, proxy.size.height * proportion)
            let travel = max(0, proxy.size.height - length)
            Capsule()
                .fill(Color.primary.opacity(0.3))
                .frame(width: Self.width, height: length)
                .offset(y: travel * position)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard travel > 0 else { return }
                            let start =
                                dragStart
                                ?? {
                                    // A press off the knob first brings its centre under the pointer.
                                    let knob = travel * position
                                    let onKnob = value.startLocation.y >= knob && value.startLocation.y <= knob + length
                                    let origin = onKnob ? position : (value.startLocation.y - length / 2) / travel
                                    return max(0, min(1, origin))
                                }()
                            dragStart = start
                            onScroll(start + value.translation.height / travel)
                        }
                        .onEnded { _ in dragStart = nil }
                )
        }
        .frame(width: Self.width + 4)
        .accessibilityHidden(true)
    }
}

#Preview("Composer scroll knob") {
    HStack(spacing: 24) {
        ComposerScrollKnob(position: 0, proportion: 0.4) { _ in }
        ComposerScrollKnob(position: 0.6, proportion: 0.4) { _ in }
        ComposerScrollKnob(position: 1, proportion: 0.15) { _ in }
    }
    .frame(height: 96)
    .padding()
}

/// Lets a transcript control (Reply, Edit) hand keyboard focus to the composer. One per
/// conversation, held in `ConversationView` state and passed down through the environment:
/// rows only call `request()` and never read `requestID`, so a request re-renders the composer
/// alone, not the transcript.
///
/// A request stays pending until the text view actually takes focus and consumes it. Retiring it
/// here rather than in the text view's coordinator is what stops a composer rebuilt later in the
/// same chat (after selection mode, a voice recording, …) from mistaking an old request for a
/// new one.
@Observable
final class ComposerFocusRequester {
    private(set) var requestID: UUID?

    func request() {
        requestID = UUID()
    }

    /// Retires `id` if it is still the pending request; a newer request is left alone.
    func consume(_ id: UUID) {
        guard requestID == id else { return }
        requestID = nil
    }
}

private struct ComposerFocusRequesterKey: EnvironmentKey {
    static let defaultValue = ComposerFocusRequester()
}

extension EnvironmentValues {
    var composerFocusRequester: ComposerFocusRequester {
        get { self[ComposerFocusRequesterKey.self] }
        set { self[ComposerFocusRequesterKey.self] = newValue }
    }
}

/// The window's selection fallback can hand Escape to the same editor even when the sidebar
/// or inspector has focus. The window owns the reference and the composer owns the text view.
@MainActor
final class SidebarSelectionComposerEditor {
    weak var view: ComposerPasteInterceptingTextView?
    weak var composerSurface: NSView?
    weak var foregroundViewer: SidebarSelectionViewerAnchor.AnchorView?

    func dismissForegroundViewer(in window: NSWindow?) -> Bool {
        guard let window, window === NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil,
            let foregroundViewer, foregroundViewer.window === window
        else { return false }
        return foregroundViewer.dismiss()
    }

    var isVisible: Bool {
        guard let composerSurface, let window = composerSurface.window else { return false }
        return window === NSApp.keyWindow && !composerSurface.isHiddenOrHasHiddenAncestor
    }
}

struct SidebarSelectionEscape {
    let editor: SidebarSelectionComposerEditor
    let afterComposer: @MainActor () -> Bool

    @MainActor func perform() {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil, window.sheetParent == nil else { return }
        if (window.firstResponder as? ComposerPasteInterceptingTextView)?.isHandlingKeyFromComposition == true {
            return
        }
        if let textView = window.firstResponder as? NSTextView, textView.hasMarkedText() {
            if let event = NSApp.currentEvent, event.type == .keyDown, event.keyCode == 53 {
                textView.interpretKeyEvents([event])
            }
            return
        }
        if editor.dismissForegroundViewer(in: window) { return }
        if editor.isVisible, let view = editor.view, view.window === window, !view.isHiddenOrHasHiddenAncestor {
            if view.delegate?.textView?(view, doCommandBy: #selector(NSResponder.cancelOperation(_:))) == true {
                return
            }
        }
        _ = afterComposer()
    }
}

extension EnvironmentValues {
    @Entry var sidebarSelectionEscape: SidebarSelectionEscape?
}

/// Keep track of the rendered composer even while a recording or dictation bar replaces its
/// text field. An unmounted composer leaves its per-chat draft alone.
struct SidebarSelectionComposerSurface: NSViewRepresentable {
    @Environment(\.sidebarSelectionEscape) private var escape

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        escape?.editor.composerSurface = view
    }
}

/// Lets the sidebar’s window command and the composer’s responder dismiss the same foreground viewer.
struct SidebarSelectionViewerAnchor: NSViewRepresentable {
    @Environment(\.sidebarSelectionEscape) private var escape
    var dismiss: () -> Bool

    final class AnchorView: NSView {
        var dismiss: () -> Bool = { false }
    }

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.dismiss = dismiss
        escape?.editor.foregroundViewer = view
    }
}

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

struct ComposerMessageInputView: View {
    @Binding var text: String
    let placeholder: String
    let emojiInsertion: ComposerEmojiInsertion?
    var validateInsertion: (ComposerEmojiInsertion, String) -> Bool = { _, _ in true }
    let onEmojiInsertionConsumed: (UUID) -> Void
    let mentionInsertion: ComposerMentionInsertion?
    let onMentionInsertionConsumed: (UUID) -> Void
    @Binding var mentionSelections: [ComposerMentionSelection]
    let mentionContextScope: WorkspaceState.ComposerDraftKey?
    let onMentionContextChange: (ComposerMentionContext?) -> Void
    /// Applies a picker key to the open "@query". Returns whether it was handled, so Tab, Return
    /// and the arrows keep their ordinary meaning when there is nothing to complete.
    let onMentionCommand: (ComposerMentionCommand) -> Bool
    /// Tracks the open leading "/query" for agent slash-command autocomplete.
    var onSlashContextChange: (ComposerSlashCommandContext?) -> Void = { _ in }
    /// Applies a picker key to the open "/query" when no mention picker is handling it.
    var onSlashCommand: (ComposerMentionCommand) -> Bool = { _ in false }
    /// Applies Up in an empty composer or Escape to message editing. Returns whether it was
    /// handled, so the key keeps its ordinary meaning when there is nothing to edit or cancel.
    var onEditCommand: (ComposerEditCommand) -> Bool = { _ in false }
    let onPasteMedia: ([OutgoingMediaPasteboardAttachment]) -> Void
    let onSend: () -> Void
    var focusRequestID: UUID?
    var onFocusRequestConsumed: (UUID) -> Void = { _ in }
    var caret: ComposerCaretTracker?
    /// Receives the draft's scroll position for the field's knob.
    var scroll: ComposerTextScroll?
    /// Expanded with the field's pill, the draft grows to 16 lines before it scrolls, or half the
    /// window in a short one (M-184, M-190).
    var isExpanded = false

    @State private var measuredHeight = ComposerMessageInputMetrics.minHeight

    var body: some View {
        ZStack(alignment: .topLeading) {
            ComposerMessageTextViewRepresentable(
                text: $text,
                measuredHeight: $measuredHeight,
                emojiInsertion: emojiInsertion,
                validateInsertion: validateInsertion,
                onEmojiInsertionConsumed: onEmojiInsertionConsumed,
                mentionInsertion: mentionInsertion,
                onMentionInsertionConsumed: onMentionInsertionConsumed,
                mentionSelections: $mentionSelections,
                mentionContextScope: mentionContextScope,
                onMentionContextChange: onMentionContextChange,
                onMentionCommand: onMentionCommand,
                onSlashContextChange: onSlashContextChange,
                onSlashCommand: onSlashCommand,
                onEditCommand: onEditCommand,
                onPasteMedia: onPasteMedia,
                onSend: onSend,
                focusRequestID: focusRequestID,
                onFocusRequestConsumed: onFocusRequestConsumed,
                caret: caret,
                scroll: scroll,
                maxHeight: isExpanded
                    ? ComposerMessageInputMetrics.expandedMaxHeight : ComposerMessageInputMetrics.maxHeight
            )
            .frame(height: measuredHeight)

            if text.isEmpty {
                Text(placeholder)
                    .font(.body)
                    .foregroundStyle(Color(nsColor: .placeholderTextColor))
                    .padding(.top, 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: ComposerMessageInputMetrics.minHeight)
    }
}

#Preview("Message input") {
    @Previewable @State var text = ""
    @Previewable @State var mentions: [ComposerMentionSelection] = []
    ComposerMessageInputView(
        text: $text,
        placeholder: L10n.string("Message"),
        emojiInsertion: nil,
        onEmojiInsertionConsumed: { _ in },
        mentionInsertion: nil,
        onMentionInsertionConsumed: { _ in },
        mentionSelections: $mentions,
        mentionContextScope: nil,
        onMentionContextChange: { _ in },
        onMentionCommand: { _ in false },
        onPasteMedia: { _ in },
        onSend: {}
    )
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .background { MessagesComposerFieldBackground() }
    .frame(width: 420)
    .padding()
}

private enum ComposerMessageInputMetrics {
    static let minHeight: CGFloat = 20
    static let maxHeight: CGFloat = 96
    /// Sixteen lines of the typing font, plus the text container's insets (M-190).
    @MainActor static var expandedMaxHeight: CGFloat {
        ceil(NSLayoutManager().defaultLineHeight(for: ComposerMessageTextViewRepresentable.typingFont) * 16) + 2
    }
}

/// The composer field's columns. `+` is a glass circle of its own beside the field (M-179); inside
/// the field the text, and everything stacked above it (attachments, the mention picker), starts on
/// one text column, and Emoji, Voice or Send and Dictate sit in the trailing control column.
enum ComposerFieldLayout {
    /// From the field's trailing edge to the control column.
    static let edgeInset: CGFloat = 4
    /// Between the text and the trailing controls, and between the controls.
    static let columnSpacing: CGFloat = 4
    /// Above and below the text inside its line, so one line centres on the 28-pt controls and a
    /// taller draft keeps the same clearance from the field's edge.
    static let textVerticalInset: CGFloat =
        (MessagesLayout.composerInlineControlSize - ComposerMessageInputMetrics.minHeight) / 2
    /// From the field's leading edge to the text column: inside the capsule's round end.
    static let textColumn: CGFloat = 14
    /// Between the `+` circle and the field.
    static let attachmentButtonSpacing: CGFloat = 8
    /// From the field's edges to every block inside it (attachments, the reply and edit cards):
    /// the Send disc's own clearance, so all of them sit alike (M-188).
    static let innerInset: CGFloat = 4
    /// Corners of the blocks inside the field: concentric with the field's.
    static let innerCornerRadius: CGFloat = MessagesLayout.composerFieldCornerRadius - innerInset
    /// Above and below the text line inside the field.
    static let textLineInset: CGFloat = 4
    /// From the composer's leading edge to the field's, while the `+` circle is beside it.
    static let fieldLeadingWithAttachmentButton: CGFloat = MessagesLayout.composerControlSize + attachmentButtonSpacing
}

/// The tab above the composer field that expands an overflowing draft and folds it back
/// (M-184, M-190), after Signal's: a small flat pill of translucent gray with a chevron, centred
/// over the field and clear of it. Flat, because glass over the field's glass reads as mud.
struct ComposerExpandPill: View {
    /// Between the pill and the field's top edge.
    static let fieldGap: CGFloat = 4
    /// The click area's margin around the drawn pill.
    static let hitPadding: CGFloat = 4

    let isExpanded: Bool
    /// The pointer on the pill's click area, which keeps it up once the pointer leaves the field.
    var onHoverChange: (Bool) -> Void = { _ in }
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        let title = isExpanded ? L10n.string("Collapse Message Field") : L10n.string("Expand Message Field")
        Button(action: action) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 14)
                .background(Color(nsColor: .secondarySystemFill), in: Capsule())
                // The composer controls' hover wash, laid over the pill's own fill.
                .background(Color.primary.opacity(isHovering ? 0.07 : 0), in: Capsule())
                // A larger target than the drawn pill, as the composer's ✕ has.
                .padding(Self.hitPadding)
                .contentShape(Capsule())
                // AppKit's tracking, not `onHover`, which never fires here: the pill stands over
                // the transcript's table view.
                .background {
                    ComposerHoverTracker { hovering in
                        withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
                        onHoverChange(hovering)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("composer.expand")
    }
}

#Preview("Composer expand pill") {
    HStack(spacing: 12) {
        ComposerExpandPill(isExpanded: false) {}
        ComposerExpandPill(isExpanded: true) {}
    }
    .padding()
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

nonisolated enum ComposerReturnKeyAction: Equatable {
    case send
    case insertLineBreak
    case deferToSystem
}

nonisolated enum ComposerKeyboardShortcutPolicy {
    static func returnKeyAction(for modifierFlags: NSEvent.ModifierFlags) -> ComposerReturnKeyAction {
        let meaningfulFlags =
            modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .intersection([.shift, .control, .option, .command])
        if meaningfulFlags.isEmpty {
            return .send
        }
        if meaningfulFlags == .shift {
            return .insertLineBreak
        }
        return .deferToSystem
    }
}

struct ComposerMessageTextViewRepresentable: NSViewRepresentable {
    @Environment(\.sidebarSelectionEscape) private var sidebarSelectionEscape
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let emojiInsertion: ComposerEmojiInsertion?
    var validateInsertion: (ComposerEmojiInsertion, String) -> Bool = { _, _ in true }
    let onEmojiInsertionConsumed: (UUID) -> Void
    let mentionInsertion: ComposerMentionInsertion?
    let onMentionInsertionConsumed: (UUID) -> Void
    @Binding var mentionSelections: [ComposerMentionSelection]
    let mentionContextScope: WorkspaceState.ComposerDraftKey?
    let onMentionContextChange: (ComposerMentionContext?) -> Void
    /// Applies a picker key to the open "@query". Returns whether it was handled, so Tab, Return
    /// and the arrows keep their ordinary meaning when there is nothing to complete.
    let onMentionCommand: (ComposerMentionCommand) -> Bool
    var onSlashContextChange: (ComposerSlashCommandContext?) -> Void = { _ in }
    var onSlashCommand: (ComposerMentionCommand) -> Bool = { _ in false }
    var onEditCommand: (ComposerEditCommand) -> Bool = { _ in false }
    let onPasteMedia: ([OutgoingMediaPasteboardAttachment]) -> Void
    let onSend: () -> Void
    /// A pending request moves keyboard focus into the text view, caret at the end of the draft,
    /// then is reported through `onFocusRequestConsumed` so the owner can retire it.
    var focusRequestID: UUID?
    var onFocusRequestConsumed: (UUID) -> Void = { _ in }
    var caret: ComposerCaretTracker?
    var scroll: ComposerTextScroll?
    var maxHeight: CGFloat = ComposerMessageInputMetrics.maxHeight
    /// Native macOS semantic body font shared by displayed text, placeholder, and height
    /// measurement (F04, T08).
    static var typingFont: NSFont {
        NSFont.preferredFont(forTextStyle: .body, options: [:])
    }

    /// Bold face at the typing font's own size, so a mention token and the words around it stay
    /// on one baseline and one measure.
    static var mentionFont: NSFont {
        NSFont.systemFont(ofSize: typingFont.pointSize, weight: .bold)
    }

    /// Attributes typed text should carry when it is not part of a mention token. Reapplied after a
    /// mention is inserted so the token's chip and identity markers cannot bleed into what follows.
    static var plainTypingAttributes: [NSAttributedString.Key: Any] {
        [
            .font: Self.typingFont,
            .foregroundColor: WNNSColor.textPrimary,
        ]
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            measuredHeight: $measuredHeight,
            mentionSelections: $mentionSelections,
            mentionContextScope: mentionContextScope,
            onPasteMedia: onPasteMedia,
            onSend: onSend,
            onMentionContextChange: onMentionContextChange,
            onMentionCommand: onMentionCommand,
            onSlashContextChange: onSlashContextChange,
            onSlashCommand: onSlashCommand,
            onEditCommand: onEditCommand
        )
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        // No system scroller: the field draws its own knob on its trailing edge. The
        // draft still scrolls with the wheel, the trackpad and the caret.
        scrollView.hasVerticalScroller = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.clipViewChanged(_:)),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.clipViewChanged(_:)),
            name: NSView.frameDidChangeNotification, object: scrollView.contentView)

        let textView = ComposerPasteInterceptingTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.font = Self.typingFont
        textView.textColor = WNNSColor.textPrimary
        textView.insertionPointColor = WNNSColor.textPrimary
        // Selection in ink: black under white text in Light, white under black in Dark.
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor(name: nil) {
                $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
            },
            .foregroundColor: NSColor(name: nil) {
                $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black : .white
            },
        ]
        // Plain text is the baseline; only a mention marker adds attributes on top of it.
        textView.typingAttributes = Self.plainTypingAttributes
        textView.textContainerInset = NSSize(width: 0, height: 1)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: ComposerMessageInputMetrics.minHeight)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        configureHandlers(for: textView, coordinator: context.coordinator)
        // Selection stops at each line's last character, as in Signal, instead of running to the
        // field's edge on every line but the last.
        textView.textContainer?.replaceLayoutManager(ComposerTightSelectionLayoutManager())

        scrollView.documentView = textView
        DispatchQueue.main.async {
            context.coordinator.updateMeasuredHeight(for: textView)
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.measuredHeight = $measuredHeight
        context.coordinator.onPasteMedia = onPasteMedia
        context.coordinator.onSend = onSend
        context.coordinator.onEmojiInsertionConsumed = onEmojiInsertionConsumed
        context.coordinator.onFocusRequestConsumed = onFocusRequestConsumed
        context.coordinator.onMentionInsertionConsumed = onMentionInsertionConsumed
        context.coordinator.mentionSelections = $mentionSelections
        context.coordinator.onMentionContextChange = onMentionContextChange
        context.coordinator.onMentionCommand = onMentionCommand
        context.coordinator.onSlashContextChange = onSlashContextChange
        context.coordinator.onSlashCommand = onSlashCommand
        context.coordinator.caret = caret
        caret?.textView = scrollView.documentView as? NSTextView
        context.coordinator.scroll = scroll
        context.coordinator.maxHeight = maxHeight

        guard let textView = scrollView.documentView as? ComposerPasteInterceptingTextView else { return }
        configureHandlers(for: textView, coordinator: context.coordinator)
        // No `textView.font =` here: the setter re-fonts the whole storage, which strips a draft
        // mention's bold on every SwiftUI update. `makeNSView` sets the typing font once.
        if ComposerEditorText(textView.string) != ComposerEditorText(text) {
            textView.string = text
        }
        context.coordinator.scheduleMentionSynchronization(
            scope: mentionContextScope,
            insertion: mentionInsertion,
            in: textView
        )
        context.coordinator.scheduleEmojiInsertion(emojiInsertion, into: textView, validate: validateInsertion)
        context.coordinator.scheduleFocus(focusRequestID, in: textView)
        DispatchQueue.main.async {
            context.coordinator.updateMeasuredHeight(for: textView)
        }
    }

    private func configureHandlers(for textView: ComposerPasteInterceptingTextView, coordinator: Coordinator) {
        sidebarSelectionEscape?.editor.view = textView
        coordinator.sidebarSelectionEditor = sidebarSelectionEscape?.editor
        coordinator.onEditCommand = { [onEditCommand, sidebarSelectionEscape] command in
            if onEditCommand(command) { return true }
            return command == .cancelEdit && sidebarSelectionEscape?.afterComposer() == true
        }
        textView.mediaPasteHandler = { [weak coordinator] in
            coordinator?.handleMediaPaste() ?? false
        }
        textView.returnKeySendHandler = { [weak coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.handleReturnKeySend(in: textView)
        }
        textView.windowResizeHandler = { [weak coordinator, weak textView] in
            guard let coordinator, let textView, coordinator.maxHeight > ComposerMessageInputMetrics.maxHeight else {
                return
            }
            coordinator.updateMeasuredHeight(for: textView)
        }
        textView.windowAttachHandler = { [weak coordinator, weak textView] in
            guard let coordinator, let textView else { return }
            coordinator.retryPendingFocus(in: textView)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var measuredHeight: Binding<CGFloat>
        var mentionSelections: Binding<[ComposerMentionSelection]>
        private var mentionContextScope: WorkspaceState.ComposerDraftKey?
        var onPasteMedia: ([OutgoingMediaPasteboardAttachment]) -> Void
        var onSend: () -> Void
        var onEmojiInsertionConsumed: (UUID) -> Void
        var onMentionInsertionConsumed: (UUID) -> Void
        var onMentionContextChange: (ComposerMentionContext?) -> Void
        var onMentionCommand: (ComposerMentionCommand) -> Bool
        var onSlashContextChange: (ComposerSlashCommandContext?) -> Void
        var onSlashCommand: (ComposerMentionCommand) -> Bool
        weak var sidebarSelectionEditor: SidebarSelectionComposerEditor?
        var onEditCommand: (ComposerEditCommand) -> Bool
        var caret: ComposerCaretTracker?
        var scroll: ComposerTextScroll?
        var maxHeight: CGFloat = ComposerMessageInputMetrics.maxHeight
        private var lastEmojiInsertionID: UUID?
        /// Dedupes the focus attempt already queued for this update pass; cleared when it runs,
        /// so a request that could not be applied is retried on the next update.
        private var inFlightFocusRequestID: UUID?
        /// The request the last update pass carried, kept so entering a window can retry it.
        private var latestFocusRequestID: UUID?
        var onFocusRequestConsumed: (UUID) -> Void = { _ in }
        private var lastMentionInsertionID: UUID?
        private var lastMentionContext: ComposerMentionContext?
        private var lastSlashContext: ComposerSlashCommandContext?
        private var mentionSynchronizationGeneration: UInt64 = 0

        init(
            text: Binding<String>,
            measuredHeight: Binding<CGFloat>,
            mentionSelections: Binding<[ComposerMentionSelection]>,
            mentionContextScope: WorkspaceState.ComposerDraftKey?,
            onPasteMedia: @escaping ([OutgoingMediaPasteboardAttachment]) -> Void,
            onSend: @escaping () -> Void,
            onEmojiInsertionConsumed: @escaping (UUID) -> Void = { _ in },
            onMentionInsertionConsumed: @escaping (UUID) -> Void = { _ in },
            onMentionContextChange: @escaping (ComposerMentionContext?) -> Void = { _ in },
            onMentionCommand: @escaping (ComposerMentionCommand) -> Bool = { _ in false },
            onSlashContextChange: @escaping (ComposerSlashCommandContext?) -> Void = { _ in },
            onSlashCommand: @escaping (ComposerMentionCommand) -> Bool = { _ in false },
            onEditCommand: @escaping (ComposerEditCommand) -> Bool = { _ in false }
        ) {
            self.text = text
            self.measuredHeight = measuredHeight
            self.mentionSelections = mentionSelections
            self.mentionContextScope = mentionContextScope
            self.onPasteMedia = onPasteMedia
            self.onSend = onSend
            self.onEmojiInsertionConsumed = onEmojiInsertionConsumed
            self.onMentionInsertionConsumed = onMentionInsertionConsumed
            self.onMentionContextChange = onMentionContextChange
            self.onMentionCommand = onMentionCommand
            self.onSlashContextChange = onSlashContextChange
            self.onSlashCommand = onSlashCommand
            self.onEditCommand = onEditCommand
        }

        func scheduleEmojiInsertion(
            _ insertion: ComposerEmojiInsertion?, into textView: NSTextView,
            validate: @escaping (ComposerEmojiInsertion, String) -> Bool = { _, _ in true }
        ) {
            guard let insertion, insertion.id != lastEmojiInsertionID else { return }
            lastEmojiInsertionID = insertion.id
            DispatchQueue.main.async { [self] in
                guard validate(insertion, textView.string) else { return }
                let length = (textView.string as NSString).length
                let selectedRange =
                    insertion.range.flatMap { NSMaxRange($0) <= length ? $0 : nil }
                    ?? textView.selectedRange()
                // Reset typing attributes before inserting so prepending ahead of an existing
                // mention at location 0 never smears the mention's bold/identity attributes onto
                // the inserted prefix.
                textView.typingAttributes = ComposerMessageTextViewRepresentable.plainTypingAttributes
                textView.insertText(insertion.emoji, replacementRange: selectedRange)
                if let restored = insertion.restoredMentions {
                    ComposerMentionMarkerStore.replaceAll(with: restored, in: textView)
                }
                if let added = insertion.addedMention {
                    let anchored = ComposerMentionSelection(
                        range: NSRange(
                            location: selectedRange.location + added.location,
                            length: added.length
                        ),
                        displayText: added.displayText,
                        npub: added.npub
                    )
                    ComposerMentionMarkerStore.add(anchored, to: textView)
                    textView.typingAttributes = ComposerMessageTextViewRepresentable.plainTypingAttributes
                }
                text.wrappedValue = textView.string
                publishMentionSelections(for: textView)
                updateMeasuredHeight(for: textView)
                if insertion.requestsFocus { textView.window?.makeFirstResponder(textView) }
                onEmojiInsertionConsumed(insertion.id)
            }
        }

        func scheduleFocus(_ requestID: UUID?, in textView: NSTextView) {
            latestFocusRequestID = requestID
            guard let requestID, requestID != inFlightFocusRequestID else { return }
            inFlightFocusRequestID = requestID
            // Deferred past the update pass: the text view may not be in a window yet when the
            // composer is rebuilt by the same change that asked for focus, and consuming the
            // request writes observable state that must not change during a view update.
            DispatchQueue.main.async { [self] in
                inFlightFocusRequestID = nil
                guard let window = textView.window else { return }
                // An action finishing while Settings is in front must not move the background
                // conversation's insertion point; any other non-key moment focuses as before.
                guard !SettingsWindowIdentity.isKey else {
                    if latestFocusRequestID == requestID { latestFocusRequestID = nil }
                    onFocusRequestConsumed(requestID)
                    return
                }
                guard window.makeFirstResponder(textView) else { return }
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
                if latestFocusRequestID == requestID { latestFocusRequestID = nil }
                onFocusRequestConsumed(requestID)
            }
        }

        /// A focus attempt that ran before the text view had a window gave up without consuming
        /// its request; nothing else re-runs it unless SwiftUI happens to update the view again.
        func retryPendingFocus(in textView: NSTextView) {
            guard textView.window != nil else { return }
            scheduleFocus(latestFocusRequestID, in: textView)
        }

        func scheduleMentionSynchronization(
            scope: WorkspaceState.ComposerDraftKey?,
            insertion: ComposerMentionInsertion?,
            in textView: NSTextView
        ) {
            mentionSynchronizationGeneration &+= 1
            let generation = mentionSynchronizationGeneration
            DispatchQueue.main.async { [self] in
                guard generation == mentionSynchronizationGeneration else { return }
                synchronizeMentionMarkers(in: textView)
                synchronizeMentionContextScope(scope, in: textView)
                insertMentionIfNeeded(insertion, into: textView)
            }
        }

        func insertMentionIfNeeded(_ insertion: ComposerMentionInsertion?, into textView: NSTextView) {
            guard let insertion, insertion.id != lastMentionInsertionID else { return }
            lastMentionInsertionID = insertion.id
            guard insertion.scope == mentionContextScope else {
                onMentionInsertionConsumed(insertion.id)
                return
            }
            let bounds = NSRange(location: 0, length: (textView.string as NSString).length)
            // The token range was captured on an earlier text snapshot; drop it if the text has
            // since shrunk past it rather than inserting at a stale offset.
            guard NSMaxRange(insertion.range) <= bounds.length else {
                onMentionInsertionConsumed(insertion.id)
                return
            }
            guard (textView.string as NSString).substring(with: insertion.range) == insertion.expectedText else {
                onMentionInsertionConsumed(insertion.id)
                return
            }
            textView.insertText(insertion.replacement, replacementRange: insertion.range)
            let mentionRange = NSRange(
                location: insertion.range.location,
                length: (insertion.displayText as NSString).length
            )
            ComposerMentionMarkerStore.add(
                ComposerMentionSelection(
                    range: mentionRange,
                    displayText: insertion.displayText,
                    npub: insertion.npub
                ),
                to: textView
            )
            // The caret is left just past the token, so pin the attributes the next keystroke
            // continues with: without this, NSTextView carries on with whatever it derived at the
            // insertion point and the first character typed after a mention could pick up the
            // chip and the identity markers with it. (A chip smeared on by clicking into an
            // existing token instead is undone by the repair pass in
            // `ComposerMentionMarkerStore.selections(in:)`.)
            textView.typingAttributes = ComposerMessageTextViewRepresentable.plainTypingAttributes
            text.wrappedValue = textView.string
            publishMentionSelections(for: textView)
            updateMeasuredHeight(for: textView)
            textView.window?.makeFirstResponder(textView)
            publishMentionContext(for: textView)
            onMentionInsertionConsumed(insertion.id)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
            publishMentionSelections(for: textView)
            updateMeasuredHeight(for: textView)
            publishMentionContext(for: textView)
            publishSlashContext(for: textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            caret?.update(selection: textView.selectedRange(), textLength: (textView.string as NSString).length)
            publishMentionContext(for: textView)
            publishSlashContext(for: textView)
        }

        private static let mentionCommands: [Selector: ComposerMentionCommand] = [
            #selector(NSResponder.insertTab(_:)): .accept,
            #selector(NSResponder.moveUp(_:)): .moveUp,
            #selector(NSResponder.moveDown(_:)): .moveDown,
        ]

        /// Tab completes an open "@query" with the highlighted candidate, and Up and Down move the
        /// highlight. Only when the picker is showing is the key consumed; otherwise Up in an empty
        /// composer edits the user's latest message, and every other key inserts its tab or moves
        /// the caret as before. Arrives as a command, so it never fires mid-composition — the input
        /// context keeps these keys while text is marked.
        ///
        /// Escape takes one step per press, innermost first: a marked composition finishes in the
        /// input context, then an open mention picker closes, then the owner ends the edit or the
        /// reply (`ComposerEditCommand.cancelEdit`).
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // A key that ended a composition was the input context's, not a picker or edit command.
            let isFromComposition =
                (textView as? ComposerPasteInterceptingTextView)?.isHandlingKeyFromComposition == true
            guard !isFromComposition, !textView.hasMarkedText() else { return false }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if sidebarSelectionEditor?.dismissForegroundViewer(in: textView.window) == true { return true }
                if applyMentionCommand(.dismiss, in: textView) { return true }
                return onEditCommand(.cancelEdit)
            }
            if let command = Self.mentionCommands[commandSelector], applyMentionCommand(command, in: textView) {
                return true
            }
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                // Only an empty composer: with a draft, Up moves the caret between its lines.
                guard textView.string.isEmpty else { return false }
                return onEditCommand(.editLastMessage)
            default:
                return false
            }
        }

        /// The send shortcut. While an "@query" is open and has a candidate, Return completes the
        /// mention instead — a lone "@" must not go out as the message. Otherwise it sends.
        func handleReturnKeySend(in textView: NSTextView) {
            guard !applyMentionCommand(.accept, in: textView) else { return }
            onSend()
        }

        private func applyMentionCommand(_ command: ComposerMentionCommand, in textView: NSTextView) -> Bool {
            publishMentionContext(for: textView)
            if lastMentionContext != nil, onMentionCommand(command) {
                return true
            }
            publishSlashContext(for: textView)
            if lastSlashContext != nil, onSlashCommand(command) {
                return true
            }
            return false
        }

        /// Recompute the open mention query left of the caret and forward it upward when it
        /// changes, so the picker tracks both typing and caret moves.
        private func publishMentionContext(for textView: NSTextView) {
            let context = Self.mentionContext(in: textView)
            guard context != lastMentionContext else { return }
            lastMentionContext = context
            onMentionContextChange(context)
        }

        /// Recompute the open leading `/command` query when the caret sits inside it.
        private func publishSlashContext(for textView: NSTextView) {
            let context = Self.slashContext(in: textView)
            guard context != lastSlashContext else { return }
            lastSlashContext = context
            onSlashContextChange(context)
        }

        func synchronizeMentionContextScope(
            _ scope: WorkspaceState.ComposerDraftKey?,
            in textView: NSTextView
        ) {
            guard mentionContextScope != scope else { return }
            mentionContextScope = scope
            lastMentionContext = nil
            lastSlashContext = nil
            publishMentionContext(for: textView)
            publishSlashContext(for: textView)
        }

        private static func slashContext(in textView: NSTextView) -> ComposerSlashCommandContext? {
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return nil }
            let full = textView.string
            guard let caret = Range(NSRange(location: selection.location, length: 0), in: full)?.lowerBound,
                let session = AgentSlashCommandQuery.active(in: full, upTo: caret)
            else { return nil }
            return ComposerSlashCommandContext(
                query: session.query,
                tokenRange: NSRange(session.tokenRange, in: full),
                followedByWhitespace: session.followedByWhitespace
            )
        }

        private static func mentionContext(in textView: NSTextView) -> ComposerMentionContext? {
            let selection = textView.selectedRange()
            guard selection.length == 0 else { return nil }
            let full = textView.string
            guard let caret = Range(NSRange(location: selection.location, length: 0), in: full)?.lowerBound,
                let session = ComposerMentionQuery.active(in: full, upTo: caret),
                !ComposerMentionQuery.looksLikeCompleteNpub(session.query)
            else { return nil }
            return ComposerMentionContext(query: session.query, tokenRange: NSRange(session.range, in: full))
        }

        func synchronizeMentionMarkers(in textView: NSTextView) {
            let desired = mentionSelections.wrappedValue
            guard ComposerMentionMarkerStore.selections(in: textView) != desired else { return }
            ComposerMentionMarkerStore.replaceAll(with: desired, in: textView)
            publishMentionSelections(for: textView)
        }

        private func publishMentionSelections(for textView: NSTextView) {
            let selections = ComposerMentionMarkerStore.selections(in: textView)
            if mentionSelections.wrappedValue != selections {
                mentionSelections.wrappedValue = selections
            }
        }

        func handleMediaPaste() -> Bool {
            let attachments = OutgoingMediaPasteboardReader.attachments(from: .general)
            guard !attachments.isEmpty else { return false }
            onPasteMedia(attachments)
            return true
        }

        @objc func clipViewChanged(_ notification: Notification) {
            guard let clip = notification.object as? NSClipView,
                let scrollView = clip.enclosingScrollView ?? (clip.superview as? NSScrollView)
            else { return }
            if notification.name == NSView.frameDidChangeNotification,
                let textView = scrollView.documentView as? NSTextView
            {
                // SwiftUI has applied the new viewport. Remeasure at its width and reconcile the
                // document height after the field shrinks, outside the representable update.
                DispatchQueue.main.async { [weak self, weak textView] in
                    guard let self, let textView else { return }
                    self.updateMeasuredHeight(for: textView)
                }
            } else {
                scroll?.update(from: scrollView)
            }
        }

        func updateMeasuredHeight(for textView: NSTextView) {
            guard let layoutManager = textView.layoutManager,
                let textContainer = textView.textContainer
            else { return }

            layoutManager.ensureLayout(for: textContainer)
            let usedHeight = layoutManager.usedRect(for: textContainer).height
            let insetHeight = textView.textContainerInset.height * 2
            let contentHeight = ceil(usedHeight + insetHeight)
            let exceedsCollapsedHeight = contentHeight > ComposerMessageInputMetrics.maxHeight
            if let scroll, scroll.exceedsCollapsedHeight != exceedsCollapsedHeight {
                scroll.exceedsCollapsedHeight = exceedsCollapsedHeight
            }
            // An overflowing draft can expand up to 16 lines or half the window (T08, M-190).
            let isExpandedField = maxHeight > ComposerMessageInputMetrics.maxHeight
            var cap = maxHeight
            if isExpandedField, let window = textView.window {
                cap = max(ComposerMessageInputMetrics.maxHeight, min(maxHeight, window.contentLayoutRect.height / 2))
            }
            let height = min(cap, max(ComposerMessageInputMetrics.minHeight, contentHeight))
            if abs(measuredHeight.wrappedValue - height) > 0.5 {
                measuredHeight.wrappedValue = height
            }
            // Past the cap the draft scrolls inside the field, and the field's knob says there is
            // more above or below.
            if let scrollView = textView.enclosingScrollView {
                let documentHeight = max(contentHeight, scrollView.contentView.bounds.height)
                if abs(textView.frame.height - documentHeight) > 0.5 {
                    textView.setFrameSize(NSSize(width: textView.frame.width, height: documentHeight))
                }
                scroll?.update(from: scrollView)
            }
        }
    }
}

@MainActor
enum ComposerMentionMarkerStore {
    private struct Repair {
        let oldRange: NSRange
        let selection: ComposerMentionSelection
    }

    static func add(_ selection: ComposerMentionSelection, to textView: NSTextView) {
        guard isExact(selection, in: textView.string), let storage = textView.textStorage else { return }
        storage.addAttribute(.composerMentionNpub, value: selection.npub, range: selection.range)
        storage.addAttribute(.composerMentionDisplayText, value: selection.displayText, range: selection.range)
        // The same treatment a rendered mention gets — bold, in the surrounding content color —
        // so a token looks the same while you are typing it as it will once it is sent.
        storage.addAttribute(
            .foregroundColor,
            value: WNNSColor.textPrimary,
            range: selection.range
        )
        storage.addAttribute(
            .font,
            value: ComposerMessageTextViewRepresentable.mentionFont,
            range: selection.range
        )
    }

    static func replaceAll(with selections: [ComposerMentionSelection], in textView: NSTextView) {
        guard let storage = textView.textStorage else { return }
        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        removeMarkers(in: fullRange, from: storage)
        for selection in selections {
            add(selection, to: textView)
        }
    }

    /// Reverts a range to plain typed text: the identity markers come off, and the styling `add`
    /// laid over them is *restored to the plain values* rather than removed.
    ///
    /// Restoring rather than removing is the whole point. With no `.foregroundColor` attribute at
    /// all, TextKit draws the run in opaque black — it does not fall back to the text view's
    /// `textColor` — which is invisible on the composer's `backgroundPrimary` field in dark
    /// appearance and fine in light, so the damage only shows in one of the two. `replaceAll`
    /// sweeps the *entire* storage before re-adding tokens, so one mention anywhere in a draft was
    /// enough to blank every character of it.
    ///
    /// The styling is still never maintained on its own: it is written only by `add` and reset
    /// wherever the markers are dropped, so it cannot drift from identity. Resetting these keys is
    /// safe over any range because the composer text view is plain text (`isRichText = false`), so
    /// the plain attributes are what every unstyled character already carries.
    private static func removeMarkers(in range: NSRange, from storage: NSTextStorage) {
        storage.removeAttribute(.composerMentionNpub, range: range)
        storage.removeAttribute(.composerMentionDisplayText, range: range)
        guard range.length > 0 else { return }
        storage.addAttributes(ComposerMessageTextViewRepresentable.plainTypingAttributes, range: range)
    }

    static func selections(in textView: NSTextView) -> [ComposerMentionSelection] {
        guard let storage = textView.textStorage else { return [] }
        let text = textView.string
        let fullRange = NSRange(location: 0, length: (text as NSString).length)
        guard fullRange.length > 0 else { return [] }
        var selections: [ComposerMentionSelection] = []
        var invalidRanges: [NSRange] = []
        var repairs: [Repair] = []
        storage.enumerateAttribute(.composerMentionNpub, in: fullRange) { value, range, _ in
            guard let npub = value as? String,
                let displayText = storage.attribute(
                    .composerMentionDisplayText,
                    at: range.location,
                    effectiveRange: nil
                ) as? String,
                let normalizedRange = normalizedRange(
                    for: displayText,
                    within: range,
                    in: text
                )
            else {
                invalidRanges.append(range)
                return
            }
            let selection = ComposerMentionSelection(
                range: normalizedRange,
                displayText: displayText,
                npub: npub
            )
            selections.append(selection)
            if normalizedRange != range {
                repairs.append(Repair(oldRange: range, selection: selection))
            }
        }
        guard !invalidRanges.isEmpty || !repairs.isEmpty else {
            return selections.sorted { $0.location < $1.location }
        }
        storage.beginEditing()
        for range in invalidRanges + repairs.map(\.oldRange) {
            removeMarkers(in: range, from: storage)
        }
        for repair in repairs {
            add(repair.selection, to: textView)
        }
        storage.endEditing()
        return selections.sorted { $0.location < $1.location }
    }

    private static func normalizedRange(
        for displayText: String,
        within attributedRange: NSRange,
        in text: String
    ) -> NSRange? {
        let nsText = text as NSString
        guard attributedRange.location >= 0,
            attributedRange.length > 0,
            NSMaxRange(attributedRange) <= nsText.length
        else { return nil }
        if nsText.substring(with: attributedRange) == displayText,
            ComposerMentionCanonicalizer.isValidVisibleMention(attributedRange, in: text)
        {
            return attributedRange
        }
        let first = nsText.range(of: displayText, options: [], range: attributedRange)
        guard first.location != NSNotFound,
            ComposerMentionCanonicalizer.isValidVisibleMention(first, in: text)
        else { return nil }
        let remainingLocation = NSMaxRange(first)
        if remainingLocation < NSMaxRange(attributedRange) {
            let remaining = NSRange(
                location: remainingLocation,
                length: NSMaxRange(attributedRange) - remainingLocation
            )
            guard nsText.range(of: displayText, options: [], range: remaining).location == NSNotFound else {
                return nil
            }
        }
        return first
    }

    private static func isExact(_ selection: ComposerMentionSelection, in text: String) -> Bool {
        selection.location >= 0
            && selection.length > 0
            && NSMaxRange(selection.range) <= (text as NSString).length
            && (text as NSString).substring(with: selection.range) == selection.displayText
            && ComposerMentionCanonicalizer.isValidVisibleMention(selection.range, in: text)
    }
}

private extension NSAttributedString.Key {
    static let composerMentionNpub = NSAttributedString.Key("whitenoise.composerMentionNpub")
    static let composerMentionDisplayText = NSAttributedString.Key("whitenoise.composerMentionDisplayText")
}

@MainActor
/// Draws a selection (and any background) only as far as the text on each line runs: a selected
/// line break no longer fills the rest of its line. An empty line keeps a sliver so it still reads
/// as selected.
final class ComposerTightSelectionLayoutManager: NSLayoutManager {
    private static let emptyLineWidth: CGFloat = 4

    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<NSRect>, count rectCount: Int, forCharacterRange charRange: NSRange,
        color: NSColor
    ) {
        guard let container = textContainers.first, numberOfGlyphs > 0 else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        let origin = container.textView?.textContainerOrigin ?? .zero
        var rects: [NSRect] = []
        for index in 0..<rectCount {
            var rect = rectArray[index]
            let point = NSPoint(x: rect.minX - origin.x + 0.5, y: rect.midY - origin.y)
            if extraLineFragmentTextContainer === container, extraLineFragmentRect.contains(point) {
                rect.size.width = min(rect.width, Self.emptyLineWidth)
                rects.append(rect)
                continue
            }
            let glyph = glyphIndex(for: point, in: container)
            let used = lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let textEnd = used.maxX + origin.x
            let width = textEnd - rect.minX
            rect.size.width = min(rect.width, width > 0.5 ? width : Self.emptyLineWidth)
            rects.append(rect)
        }
        rects.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            super.fillBackgroundRectArray(base, count: buffer.count, forCharacterRange: charRange, color: color)
        }
    }
}

final class ComposerPasteInterceptingTextView: NSTextView {
    var mediaPasteHandler: (() -> Bool)?
    var returnKeySendHandler: (() -> Void)?
    var windowAttachHandler: (() -> Void)?
    var windowResizeHandler: (() -> Void)?
    /// Whether the key being handled arrived while text was marked. The input context ends the
    /// composition before the key's command reaches the delegate, so `hasMarkedText()` is
    /// already false by then.
    private(set) var isHandlingKeyFromComposition = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowResized), name: NSWindow.didResizeNotification, object: window)
        }
        windowAttachHandler?()
    }

    @objc private func windowResized() {
        windowResizeHandler?()
    }

    override func paste(_ sender: Any?) {
        if mediaPasteHandler?() == true {
            return
        }
        super.paste(sender)
    }

    override func keyDown(with event: NSEvent) {
        isHandlingKeyFromComposition = hasMarkedText()
        defer { isHandlingKeyFromComposition = false }
        guard event.charactersIgnoringModifiers == "\r" || event.charactersIgnoringModifiers == "\n" else {
            super.keyDown(with: event)
            return
        }

        // While a composition is marked, Return belongs to the input context — it commits the
        // pending candidate, so forwarding it must win over the send shortcut.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        switch ComposerKeyboardShortcutPolicy.returnKeyAction(for: event.modifierFlags) {
        case .send:
            returnKeySendHandler?()
        case .insertLineBreak:
            insertNewlineIgnoringFieldEditor(nil)
        case .deferToSystem:
            super.keyDown(with: event)
        }
    }
}

/// Send (or Save, while editing) at the trailing end of the composer field. It appears once
/// there is something to send, as on iOS: a filled monochrome disc when the message can go, and a
/// quiet disc with a secondary glyph while it can't (an unchanged edit) or while the send runs, so
/// the control keeps one shape and a bare checkmark never reads as "sent". Return still sends from
/// the field; this is the pointer route.
struct ComposerInlineSendButton: View {
    /// iOS's dimming for a submit button that can't act yet.
    static let disabledOpacity: Double = 0.45

    let title: String
    let systemImage: String
    let isSending: Bool
    let canSend: Bool
    /// The voice bars reuse this disc for Stop and for sending a recording, under their own names.
    var accessibilityIdentifier = "composer.send"
    var keyboardShortcut: KeyboardShortcut?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label(title, systemImage: systemImage)
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.semibold))
                }
            }
            // Send and Save are the same black disc (M-183); one that can't act yet (an edit not
            // changed, a send going out) keeps it, dimmed, as iOS dims its submit button.
            .foregroundStyle(WNColor.fillContentPrimary)
            .tint(WNColor.fillContentPrimary)
            .frame(width: MessagesLayout.composerInlineControlSize, height: MessagesLayout.composerInlineControlSize)
            .background {
                Circle().fill(WNColor.fillPrimary)
            }
            .opacity(canSend || isSending ? 1 : ComposerInlineSendButton.disabledOpacity)
            .contentShape(Circle())
        }
        .buttonStyle(ComposerSendDiscButtonStyle())
        .keyboardShortcut(keyboardShortcut)
        .disabled(!canSend)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Plain, except that it leaves a disabled disc as drawn: the button already dims its own off
/// state, and the system's extra dimming on top would fade it away.
private struct ComposerSendDiscButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

#Preview("Composer send button") {
    HStack {
        ComposerInlineSendButton(title: "Send", systemImage: "arrow.up", isSending: false, canSend: true) {}
        ComposerInlineSendButton(title: "Save edit", systemImage: "checkmark", isSending: false, canSend: false) {}
        ComposerInlineSendButton(title: "Send", systemImage: "arrow.up", isSending: true, canSend: false) {}
    }
    .padding()
}

/// The files staged for the next message, followed by any the last selection refused. A refused
/// file stays in line with the ones that made it, as a failed tile, until the user dismisses it,
/// stages again, or sends.
struct PendingMediaDraftStrip: View {
    let attachments: [PendingMediaAttachment]
    let isSending: Bool
    let onRemove: (PendingMediaAttachment.ID) -> Void
    var rejections: [ComposerAttachmentRejections.Item] = []
    var onDismissRejection: (ComposerAttachmentRejections.Item.ID) -> Void = { _ in }

    private let tileSize = CGSize(width: 74, height: 74)

    var body: some View {
        ScrollView(.horizontal) {
            // Tiles stand as far apart as the strip stands from the field's edge.
            HStack(spacing: ComposerFieldLayout.innerInset) {
                ForEach(attachments) { attachment in
                    ZStack(alignment: .topTrailing) {
                        PendingMediaDraftTile(
                            attachment: attachment,
                            tileSize: tileSize
                        )

                        if !isSending {
                            PendingMediaDraftRemoveButton(help: L10n.string("Remove attachment")) {
                                onRemove(attachment.id)
                            }
                        }
                    }
                }

                ForEach(rejections) { item in
                    ZStack(alignment: .topTrailing) {
                        RejectedAttachmentTile(rejection: item.rejection, tileSize: tileSize)
                        PendingMediaDraftRemoveButton(help: L10n.string("Dismiss"), isDestructive: true) {
                            onDismissRejection(item.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.top, 4)
            .padding(.bottom, 2)
        }
        .scrollIndicators(.automatic)
    }
}

/// The small disc inside a strip tile's top-trailing corner that takes it out of the draft. Kept
/// within the tile so it never clips against the field's edge or touches the next tile. A refused
/// file's tile wears it red, matching the tile it dismisses.
private struct PendingMediaDraftRemoveButton: View {
    let help: String
    var isDestructive = false
    let action: () -> Void

    var body: some View {
        ComposerDismissDisc(
            help: help,
            style: isDestructive ? .destructive : .standard,
            hitSize: PendingMediaDraftTileMetrics.cornerControlSize,
            action: action
        )
        .padding(PendingMediaDraftTileMetrics.cornerControlInset)
    }
}

/// The composer's one ✕ (M-182, M-188): a 16 pt disc of translucent white with no outline, inside
/// a larger click area, on the staged attachments and the reply card alike.
struct ComposerDismissDisc: View {
    enum Style {
        /// Translucent white with a gray glyph in Light; in Dark a near-opaque gray with a light glyph,
        /// since translucent white vanishes over a bright photo.
        case standard
        /// A refused file's red.
        case destructive
    }

    static let discSize: CGFloat = 16

    let help: String
    var style: Style = .standard
    /// The click area around the disc.
    var hitSize: CGFloat = 20
    var keyboardShortcut: KeyboardShortcut?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var glyphStyle: Color {
        switch style {
        case .destructive: WNColor.fillContentQuaternary
        case .standard: colorScheme == .dark ? Color.white.opacity(0.9) : Color.secondary
        }
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(glyphStyle)
                .frame(width: Self.discSize, height: Self.discSize)
                .background {
                    switch style {
                    case .destructive:
                        Circle().fill(WNColor.fillDestructive)
                    case .standard:
                        Circle().fill(
                            colorScheme == .dark ? Color(white: 0.32, opacity: 0.9) : Color.white.opacity(0.85))
                    }
                }
                .frame(width: hitSize, height: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(keyboardShortcut)
        .help(help)
        .accessibilityLabel(help)
    }
}

#Preview("Composer dismiss disc") {
    HStack(spacing: 12) {
        ComposerDismissDisc(help: "Remove attachment") {}
        ComposerDismissDisc(help: "Dismiss", style: .destructive) {}
        ComposerDismissDisc(help: "Cancel reply", hitSize: 28) {}
    }
    .padding()
}

/// The size and inset of a draft tile's corner control (Remove, top trailing).
enum PendingMediaDraftTileMetrics {
    static let cornerControlSize: CGFloat = 20
    /// Puts the 16 pt disc 4 pt from the tile's top and trailing edges, the tile's own inset in the
    /// field.
    static let cornerControlInset: CGFloat =
        ComposerFieldLayout.innerInset - (cornerControlSize - ComposerDismissDisc.discSize) / 2
}

struct PendingMediaDraftTile: View {
    let attachment: PendingMediaAttachment
    let tileSize: CGSize

    var body: some View {
        Group {
            switch attachment.kind {
            case .image:
                PendingMediaImagePreview(attachment: attachment, tileSize: tileSize)
            case .audio, .video, .file:
                PendingMediaFilePreview(attachment: attachment)
            }
        }
        .frame(width: tileSize.width, height: tileSize.height)
        // One surface for every kind: a photo covers the fill edge to edge, while a file or a
        // recording sits on it, and the same hairline outlines both. A system fill, not the
        // white media-chrome wash, so a tile reads as a tile on the field's glass.
        .background {
            RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous)
                .fill(Color(nsColor: .quaternarySystemFill))
        }
        .overlay {
            RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous))
        // Thumbnails can look alike and a long name is cut short on the tile.
        .help(attachment.fileName)
    }
}

private struct PendingMediaImagePreview: View {
    let attachment: PendingMediaAttachment
    let tileSize: CGSize

    @State private var decodedImagePreview: NSImage?
    @State private var decodedImageTaskID: String?

    var body: some View {
        Group {
            if let image = decodedImagePreview {
                AttachmentGIFPlayback(
                    contentID: attachment.id.uuidString,
                    data: AttachmentGIF.isGIF(mediaType: attachment.mediaType) ? attachment.data : nil,
                    isActive: true
                ) { frame in
                    (frame ?? Image(nsImage: image))
                        .resizable()
                        .scaledToFill()
                        .accessibilityLabel(attachment.fileName)
                }
            } else {
                Image(systemName: attachment.kind.systemImageName)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: imagePreviewTaskID) {
            await loadImagePreview()
        }
    }

    private var imagePreviewTaskID: String {
        "\(attachment.id.uuidString)|\(attachment.data.count)|\(Int(imagePreviewMaxPixelSize))"
    }

    private var imagePreviewMaxPixelSize: CGFloat {
        ceil(max(tileSize.width, tileSize.height) * 2)
    }

    @MainActor
    private func loadImagePreview() async {
        let taskID = imagePreviewTaskID
        if decodedImageTaskID == taskID {
            return
        }

        decodedImageTaskID = taskID
        decodedImagePreview = nil

        let data = attachment.data
        let maxPixelSize = imagePreviewMaxPixelSize
        let decoded = await Task.detached(priority: .utility) {
            PendingMediaDraftThumbnailDecoder.image(from: data, maxPixelSize: maxPixelSize)
        }.value

        guard decodedImageTaskID == taskID else { return }
        decodedImagePreview = decoded
    }
}

/// A file, video or recording as an icon tile: the document's own icon (or the kind's symbol)
/// centred in the space above its name, with the size, or a recording's duration, under the name.
private struct PendingMediaFilePreview: View {
    let attachment: PendingMediaAttachment

    private var systemFileIcon: NSImage? {
        guard attachment.kind == .file else { return nil }
        let ext = (attachment.fileName as NSString).pathExtension
        guard
            let type = UTType(mimeType: attachment.mediaType)
                ?? (ext.isEmpty ? nil : UTType(filenameExtension: ext))
        else { return nil }
        return NSWorkspace.shared.icon(for: type)
    }

    private var detail: String {
        if attachment.kind == .audio {
            return attachment.durationLabel ?? attachment.sizeLabel
        }
        return Int64(attachment.data.count).formatted(.byteCount(style: .file))
    }

    /// Large enough to recognise the document type at a glance, small enough that with
    /// `iconTopClearance` the artwork stays clear of Remove and the status badge in the corners.
    private static let iconSize: CGFloat = 27
    private static let iconTopClearance: CGFloat = 6

    var body: some View {
        VStack(spacing: 2) {
            Group {
                if let systemFileIcon {
                    Image(nsImage: systemFileIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: Self.iconSize, height: Self.iconSize)
                } else {
                    Image(systemName: attachment.kind.systemImageName)
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, Self.iconTopClearance)
            .accessibilityHidden(true)

            VStack(spacing: 1) {
                Text(attachment.fileName)
                    .font(.caption2)
                    .foregroundStyle(WNColor.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .padding(.bottom, 6)
        .frame(maxHeight: .infinity)
    }
}

#Preview("Pending media draft strip") {
    let pdf = PendingMediaAttachment(
        id: UUID(),
        fileName: "Quarterly-Report.pdf",
        mediaType: "application/pdf",
        data: Data(repeating: 0, count: 4096),
        dim: nil
    )
    let video = PendingMediaAttachment(
        id: UUID(),
        fileName: "clip.mp4",
        mediaType: "video/mp4",
        data: Data(repeating: 0, count: 8192),
        dim: nil
    )
    PendingMediaDraftStrip(
        attachments: [pdf, video],
        isSending: false,
        onRemove: { _ in },
        rejections: [
            ComposerAttachmentRejections.Item(
                id: UUID(),
                rejection: AttachmentRejection(source: .file(name: "archive.dmg"), reason: .unsupportedType)
            )
        ]
    )
    .padding()
    .frame(width: 420)
}

nonisolated enum PendingMediaDraftThumbnailDecoder {
    static func image(from data: Data, maxPixelSize: CGFloat) -> NSImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(max(1, maxPixelSize)),
            ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            return nil
        }
        return DownsampledImageSizing.image(fromDownsampled: cgImage)
    }
}

/// The composer while the mic is hot (M-185), laid out as Signal's: the field's capsule holds the
/// softly blinking red microphone, the elapsed time and the take, which grows across the field,
/// then two text buttons inside the field's trailing end, 4 pt from its edge like the Send disc:
/// **Cancel** (throws the take away), a flat gray capsule, and **Send** (sends it as it is), the
/// black one (M-193). Escape stops the take into the voice-draft bar, where it can be played
/// back before sending, unless the in-chat search strip's field binds Escape
/// or a reply above the bar takes it first (the reply ends before the take, as in the field's
/// Escape order).
struct VoiceRecordingComposerView: View {
    /// The visible tail of the recording, oldest first.
    let samples: [CGFloat]
    let durationSeconds: Double
    var claimsEscape = true
    /// Stops the take into the voice-draft bar (Escape).
    var onStop: () -> Void = {}
    let onCancel: () -> Void
    let onSend: () -> Void

    var body: some View {
        HStack(spacing: ComposerFieldLayout.columnSpacing) {
            HStack(spacing: VoiceComposerFieldMetrics.timerSpacing) {
                VoiceRecordingMicIndicator()
                    .accessibilityAction(named: Text(L10n.string("Finish recording")), onStop)
                VoiceComposerDurationLabel(seconds: durationSeconds)
                VoiceRecordingWaveformView(
                    levels: samples,
                    window: .liveTail,
                    // Primary content rather than destructive red: the take is the composer doing
                    // what it was asked to; the red is the microphone's alone.
                    barColor: WNColor.textPrimary
                )
                .frame(maxWidth: .infinity)
                .frame(height: VoiceComposerFieldMetrics.waveformHeight)
            }
            .padding(.leading, ComposerFieldLayout.textColumn - ComposerFieldLayout.edgeInset)
            .padding(.trailing, VoiceComposerFieldMetrics.timerSpacing)

            Button(action: onCancel) {
                Text(L10n.string("Cancel"))
                    .font(.body)
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: MessagesLayout.composerInlineControlSize)
                    .background(Color(nsColor: .secondarySystemFill), in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("composer.voiceRecording.cancel")

            Button(action: onSend) {
                Text(L10n.string("Send"))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(WNColor.fillContentPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: MessagesLayout.composerInlineControlSize)
                    .background(WNColor.fillPrimary, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("composer.voiceRecording.send")
        }
        .modifier(VoiceComposerFieldSurface())
        .background {
            // The composer footer lives in the transcript's bottom accessory `NSHostingView` on
            // macOS 26+, where a hidden `.keyboardShortcut(.cancelAction)` button does not reliably
            // reach the main window's key-equivalent loop. Monitor bare Escape on this window.
            WindowEscapeKeyMonitor(isActive: claimsEscape, onEscape: onStop)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Captures bare Escape on its own window while `isActive` is true, yielding to sheets, modal
/// windows, open in-window transient menus (Profile Switcher, Filter menu), and active IME
/// composition.
struct WindowEscapeKeyMonitor: NSViewRepresentable {
    let isActive: Bool
    let onEscape: () -> Void

    /// Active in-window transient Escape owners (such as the Profile Switcher or non-key Filter
    /// menu) keyed by window ID so this monitor deterministically yields regardless of AppKit's
    /// local-monitor dispatch order.
    @MainActor private static var transientOverlays: [ObjectIdentifier: Set<UUID>] = [:]

    @MainActor
    static func registerTransientOverlay(in window: NSWindow) -> UUID {
        let token = UUID()
        transientOverlays[ObjectIdentifier(window), default: []].insert(token)
        return token
    }

    @MainActor
    static func unregisterTransientOverlay(_ token: UUID?, in window: NSWindow?) {
        guard let token else { return }
        if let window {
            let key = ObjectIdentifier(window)
            transientOverlays[key]?.remove(token)
            if transientOverlays[key]?.isEmpty == true { transientOverlays.removeValue(forKey: key) }
            return
        }
        for key in Array(transientOverlays.keys) {
            transientOverlays[key]?.remove(token)
            if transientOverlays[key]?.isEmpty == true { transientOverlays.removeValue(forKey: key) }
        }
    }

    @MainActor
    static func hasTransientOverlay(in window: NSWindow) -> Bool {
        transientOverlays[ObjectIdentifier(window)]?.isEmpty == false
    }

    final class MonitorView: NSView {
        var isActive = false
        var onEscape: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        isolated deinit { stopMonitoring() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if window !== newWindow { stopMonitoring() }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncMonitor()
        }

        func syncMonitor() {
            guard isActive, window != nil else {
                stopMonitoring()
                return
            }
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                let handled = MainActor.assumeIsolated { self.handle(event) }
                return handled ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// Returns `true` when Escape was handled and consumed.
        func handle(_ event: NSEvent) -> Bool {
            guard isActive, let window, event.window === window,
                window.attachedSheet == nil, NSApp.modalWindow == nil,
                !WindowEscapeKeyMonitor.hasTransientOverlay(in: window),
                event.type == .keyDown, event.keyCode == ComposerSurfaceKey.escape,
                event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                (window.firstResponder as? NSTextView)?.hasMarkedText() != true
            else { return false }
            onEscape()
            return true
        }
    }

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isActive = isActive
        view.onEscape = onEscape
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.isActive = isActive
        view.onEscape = onEscape
        view.syncMonitor()
    }

    static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }
}

/// The recording's microphone: red, blinking softly on its own clock, still under Reduce Motion.
private struct VoiceRecordingMicIndicator: View {
    @State private var isDimmed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "mic.fill")
            .font(.body)
            .foregroundStyle(Color(nsColor: .systemRed))
            .opacity(isDimmed ? 0.35 : 1)
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true),
                value: isDimmed
            )
            .onAppear { isDimmed = true }
            .frame(width: 20, height: MessagesLayout.composerInlineControlSize)
            .accessibilityLabel(L10n.string("Recording"))
    }
}

/// The text field's one-line geometry and surface, for the bars that take its place while a voice
/// message is recorded or staged, so the field keeps its glass, hairline and height throughout.
struct VoiceComposerFieldSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, ComposerFieldLayout.edgeInset)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: MessagesLayout.composerControlSize)
            .background {
                MessagesComposerFieldBackground()
            }
    }
}

enum VoiceComposerFieldMetrics {
    /// The staged take's width beside its timer in the voice-draft bar, so the time stays next to
    /// the bars instead of waiting at the far end of an empty strip.
    static let waveformMaxWidth: CGFloat = 240
    static let waveformHeight: CGFloat = 20
    static let timerSpacing: CGFloat = 8
    /// Fits "0:00" through "59:59" in monospaced digits.
    static let timerMinWidth: CGFloat = 34
}

/// The take's elapsed or remaining time beside its waveform.
private struct VoiceComposerDurationLabel: View {
    let seconds: Double

    var body: some View {
        Text(MediaDurationLabel.string(for: seconds))
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: VoiceComposerFieldMetrics.timerMinWidth, alignment: .leading)
    }
}

#Preview("Voice composer duration") {
    VoiceComposerDurationLabel(seconds: 8)
        .padding()
}

#Preview("Voice recording") {
    VoiceRecordingComposerView(
        samples: [0.2, 0.5, 0.85, 0.4, 0.7, 0.3, 0.9, 0.6, 0.45, 0.55],
        durationSeconds: 12.4,
        onCancel: {},
        onSend: {}
    )
    .padding()
    .frame(width: 480)
}

/// The composer once a recording has been stopped: trash it, listen back, or send it. It stands
/// in for the whole composer row — no text field, no emoji, no paperclip — because a recording is
/// sent as a message of its own rather than staged as one more attachment.
struct VoiceMessageDraftComposerView: View {
    let attachment: PendingMediaAttachment
    let isSending: Bool
    let canSend: Bool
    /// Worded by the shell exactly as it words it for the text composer.
    let sendHelp: String
    let onDiscard: () -> Void
    let onSend: () -> Void

    @State private var player: AVAudioPlayer?
    @State private var isPlaying = false
    /// Identifies the preparation currently allowed to install a player. A bare `Bool` cannot
    /// tell two overlapping preparations apart, so a take that finished late could pass the
    /// guard opened by a newer take and play the wrong recording. Matches the transcript row's
    /// player in `MessageAudioAttachmentViews`.
    @State private var playbackPreparationID: UUID?
    @State private var playbackProgress: CGFloat = 0
    @State private var elapsedSeconds: Double = 0
    @State private var playbackMonitor: Task<Void, Never>?
    @State private var playbackDelegate = MessageAudioPlayerDelegate()

    private var isPreparingPlayback: Bool {
        playbackPreparationID != nil
    }

    var body: some View {
        HStack(spacing: ComposerFieldLayout.columnSpacing) {
            // In the + column, where the recording's pulse dot was: the same spot now plays it back.
            Button {
                Task { await togglePlayback() }
            } label: {
                Label(playbackActionLabel, systemImage: isPlaying || isPreparingPlayback ? "stop.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .composerInlineControlLabel()
            }
            .buttonStyle(.plain)
            .help(playbackActionLabel)
            // `help` becomes the tooltip, not the label: an icon-only button needs the action
            // spelled out or VoiceOver is left announcing the SF Symbol.
            .accessibilityLabel(playbackActionLabel)
            .accessibilityIdentifier("composer.voiceDraft.playback")

            HStack(spacing: VoiceComposerFieldMetrics.timerSpacing) {
                // The strip the mic was drawing a moment ago, standing still: the same view, the
                // same bar width and pitch, the same length the take had reached. The transcript's
                // playback waveform is drawn on other terms — a fixed bar count divided into
                // whatever width it is given — which across a composer-wide bar lands each bar
                // about as wide as a finger.
                //
                // Unplayed bars are de-emphasized, played bars are full-strength content — the same
                // reading the transcript's audio rows use, so progress is legible as one hue at two
                // weights rather than two competing colors.
                VoiceRecordingWaveformView(
                    levels: attachment.waveformSamples,
                    window: .stopped(recordedSeconds: attachment.durationSeconds),
                    barColor: Color(nsColor: .secondaryLabelColor),
                    playback: VoiceRecordingWaveformView.PlaybackTint(
                        progress: playbackProgress,
                        playedColor: WNColor.textPrimary
                    )
                )
                .frame(maxWidth: VoiceComposerFieldMetrics.waveformMaxWidth)
                .frame(height: VoiceComposerFieldMetrics.waveformHeight)

                // Send shows its own progress while the message goes out, so the length stays
                // readable meanwhile.
                VoiceComposerDurationLabel(
                    seconds: isPlaying ? elapsedSeconds : (attachment.durationSeconds ?? 0)
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Discard sits with Send rather than at the far left: the two decisions the bar asks
            // for — throw it away or send it — belong next to each other, past the recording.
            Button(role: .destructive, action: discard) {
                Label(L10n.string("Delete recording"), systemImage: "trash")
                    .labelStyle(.iconOnly)
                    // Secondary like the other inline controls: red here would read as an error.
                    .foregroundStyle(.secondary)
                    .composerInlineControlLabel()
            }
            .buttonStyle(.plain)
            .disabled(isSending)
            .help(L10n.string("Delete recording"))
            .accessibilityLabel(L10n.string("Delete recording"))
            .accessibilityIdentifier("composer.voiceDraft.delete")

            // The text composer's own Send: the same disc, arrow and place. Pointer only: with no
            // text field here, a window-wide Return would also fire from a field elsewhere in the
            // window (the sidebar's search, a New Chat pane) and send the recording.
            ComposerInlineSendButton(
                title: sendHelp,
                systemImage: "arrow.up",
                isSending: isSending,
                canSend: canSend,
                accessibilityIdentifier: "composer.voiceDraft.send",
                action: send
            )
        }
        .modifier(VoiceComposerFieldSurface())
        // The player is built from one recording's bytes: if this view's identity outlives a
        // re-recording, drop it so playback cannot replay the discarded take.
        .onChange(of: attachment.id) { _, _ in
            stopPlayback()
            player = nil
        }
        .onDisappear {
            stopPlayback()
        }
    }

    /// Tracks the icon: preparing counts as playing, because the tap that starts playback is
    /// already cancellable by a second tap.
    private var playbackActionLabel: String {
        isPlaying || isPreparingPlayback ? L10n.string("Stop") : L10n.string("Play")
    }

    private func discard() {
        stopPlayback()
        onDiscard()
    }

    private func send() {
        guard !isSending else { return }
        stopPlayback()
        onSend()
    }

    private func togglePlayback() async {
        if isPlaying || isPreparingPlayback {
            stopPlayback()
        } else {
            await startPlayback()
        }
    }

    private func startPlayback() async {
        var preparationID: UUID?
        do {
            if player == nil {
                let data = attachment.data
                let nextPreparationID = UUID()
                preparationID = nextPreparationID
                playbackPreparationID = nextPreparationID
                let prepared = try await Task.detached(priority: .userInitiated) {
                    let audioPlayer = try AVAudioPlayer(data: data)
                    audioPlayer.prepareToPlay()
                    return PreparedMessageAudioPlayer(player: audioPlayer)
                }.value.player
                // A newer take, a Stop, or a discard has moved the token on: this player is for a
                // recording the bar is no longer showing, so drop it rather than install it.
                guard playbackPreparationID == nextPreparationID else { return }
                playbackPreparationID = nil
                player = prepared
                prepared.delegate = playbackDelegate
            }
            playbackDelegate.onDidFinishPlaying = finishPlayback
            player?.play()
            isPlaying = true
            updatePlaybackProgress()
            monitorPlaybackProgress()
        } catch {
            // Only the still-current preparation may reset playback state; a stale failure must
            // not clear the token a live preparation is waiting on.
            if preparationID == nil || playbackPreparationID == preparationID {
                playbackPreparationID = nil
                isPlaying = false
            }
        }
    }

    private func stopPlayback() {
        playbackPreparationID = nil
        playbackDelegate.onDidFinishPlaying = nil
        player?.stop()
        finishPlayback()
    }

    /// The one rewind path, reached both by `stopPlayback()` and by the delegate when the recording
    /// plays out. Winding `currentTime` back here is what the natural end needs: `stop()` leaves the
    /// playhead where it was, so a player left at the end would make the next Play finish instantly.
    private func finishPlayback() {
        playbackMonitor?.cancel()
        playbackMonitor = nil
        player?.currentTime = 0
        isPlaying = false
        playbackProgress = 0
        elapsedSeconds = 0
    }

    private func monitorPlaybackProgress() {
        playbackMonitor?.cancel()
        playbackMonitor = Task { @MainActor in
            while !Task.isCancelled, isPlaying {
                updatePlaybackProgress()
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    private func updatePlaybackProgress() {
        guard let player, player.duration > 0 else { return }
        elapsedSeconds = player.currentTime
        playbackProgress = CGFloat(min(1, max(0, player.currentTime / player.duration)))
    }
}

#Preview("Voice message draft") {
    let recording = PendingMediaAttachment(
        id: UUID(),
        fileName: "voice-message.m4a",
        mediaType: "audio/mp4",
        data: Data(repeating: 0, count: 2048),
        dim: nil,
        durationSeconds: 7.5,
        waveformSamples: [0.2, 0.5, 0.85, 0.4, 0.7, 0.3, 0.9, 0.6],
        isVoiceMessage: true
    )
    VoiceMessageDraftComposerView(
        attachment: recording,
        isSending: false,
        canSend: true,
        sendHelp: L10n.string("Send"),
        onDiscard: {},
        onSend: {}
    )
    .padding()
    .frame(width: 480)
}

nonisolated struct ComposerAudioWaveformBar: Equatable {
    let amplitude: CGFloat
}

nonisolated enum ComposerAudioWaveformPresentation {
    static let amplitudeCurveExponent: Double = 0.45
    static let fallbackPlaybackBars = bars(for: MediaWaveformAnalyzer.fallbackSamples)

    static func visiblePlaybackBars(
        loadedBars: [ComposerAudioWaveformBar],
        metadataPayloadID: String?,
        currentPayloadID: String
    ) -> [ComposerAudioWaveformBar] {
        metadataPayloadID == currentPayloadID ? loadedBars : fallbackPlaybackBars
    }

    /// Bars for a recording that is already on disk, which is every waveform this draws. A live one
    /// needs bars that keep their identity from one metered sample to the next, so it is built by
    /// `VoiceRecordingWaveform` instead.
    static func bars(
        for samples: [CGFloat],
        count: Int = MediaWaveformAnalyzer.sampleCount
    ) -> [ComposerAudioWaveformBar] {
        let targetCount = max(0, count)
        guard targetCount > 0 else { return [] }
        return MediaWaveformAnalyzer.normalized(samples, count: targetCount)
            .map(displayAmplitude)
            .map { ComposerAudioWaveformBar(amplitude: $0) }
    }

    private static func displayAmplitude(_ sample: CGFloat) -> CGFloat {
        let bounded = min(1, max(0.05, sample))
        return min(1, max(0.05, CGFloat(pow(Double(bounded), amplitudeCurveExponent))))
    }
}

struct ComposerAudioWaveformView: View {
    let bars: [ComposerAudioWaveformBar]
    let progress: CGFloat
    let barColor: Color
    let playedColor: Color

    // Convenience path for one-shot previews. Playback rows pass precomputed bars so
    // progress ticks only recolor already-prepared amplitudes.
    init(
        samples: [CGFloat],
        progress: CGFloat,
        barColor: Color,
        playedColor: Color
    ) {
        self.init(
            bars: ComposerAudioWaveformPresentation.bars(for: samples),
            progress: progress,
            barColor: barColor,
            playedColor: playedColor
        )
    }

    init(
        bars: [ComposerAudioWaveformBar],
        progress: CGFloat,
        barColor: Color,
        playedColor: Color
    ) {
        self.bars = bars
        self.progress = progress
        self.barColor = barColor
        self.playedColor = playedColor
    }

    var body: some View {
        GeometryReader { geometry in
            let spacing: CGFloat = 2
            let barCount = max(1, bars.count)
            let availableWidth = geometry.size.width - spacing * CGFloat(max(0, barCount - 1))
            let barWidth = max(2, availableWidth / CGFloat(barCount))

            HStack(alignment: .center, spacing: spacing) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, bar in
                    Capsule()
                        .fill(fillColor(for: bar, index: index, count: bars.count))
                        .frame(
                            width: barWidth,
                            height: barHeight(for: bar, in: geometry.size.height)
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .accessibilityHidden(true)
    }

    private func fillColor(for bar: ComposerAudioWaveformBar, index: Int, count: Int) -> Color {
        // Nothing has played yet, so not even the first bar counts as passed.
        guard progress > 0 else { return barColor }
        let played = CGFloat(index) / CGFloat(max(1, count - 1)) <= progress
        return played ? playedColor : barColor
    }

    private func barHeight(for bar: ComposerAudioWaveformBar, in availableHeight: CGFloat) -> CGFloat {
        max(4, availableHeight * min(1, max(0.08, bar.amplitude)))
    }
}

struct TimelineInitialLoadingView: View {
    var body: some View {
        VStack(spacing: 10) {
            ProgressView()
                .controlSize(.regular)
            Text(L10n.string("Loading messages..."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.string("Loading messages"))
    }
}

struct TimelinePageLoadingRow: View {
    let isLoading: Bool

    var body: some View {
        HStack {
            Spacer()
            ProgressView()
                .controlSize(.small)
                .opacity(isLoading ? 1 : 0.55)
            Spacer()
        }
        .frame(height: 28)
        .padding(.vertical, 2)
    }
}

struct ReplyComposerContextView: View {
    let context: MessageReplyContext
    /// Inside the composer's field the card sits inset in the field's glass; standing on its own
    /// above a dictation or recording bar it keeps the same card with no field around it.
    var isEmbedded = false
    /// Binds Escape to the ✕ (see `ComposerDraftContextView.replyClaimsEscape`).
    var claimsEscape = false
    let cancel: () -> Void

    var body: some View {
        ComposerContextCard(
            isEmbedded: isEmbedded,
            cancelTitle: L10n.string("Cancel reply"),
            cancelShortcut: nil,
            cancel: cancel
        ) {
            // The quote bar of iOS's reply card: the muted ink of a received message's quote, so
            // the card reads as the quote it will become.
            Capsule()
                .fill(MessageBubblePolarity.received.secondaryContent)
                .frame(width: 3)
                .frame(maxHeight: .infinity)
        } content: {
            VStack(alignment: .leading, spacing: 2) {
                Text(ComposerReplyTitle.text(senderName: context.senderName))
                    .font(.subheadline)
                    .foregroundStyle(WNColor.textPrimary)
                    .lineLimit(1)

                Text(context.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .background {
            WindowEscapeKeyMonitor(isActive: claimsEscape, onEscape: cancel)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// "Replying to *name*" (M-28): only the name is emphasized, at the weight "Editing message" uses.
/// The whole sentence stays one localized key, so translations keep their own word order; the
/// emphasis goes on the substituted name itself, never on text that merely matches it.
enum ComposerReplyTitle {
    static func text(senderName: String) -> AttributedString {
        let template = L10n.string("Replying to %@")
        guard let placeholder = template.range(of: "%1$@") ?? template.range(of: "%@") else {
            return AttributedString(String(format: template, senderName))
        }
        var name = AttributedString(senderName)
        name[AttributeScopes.SwiftUIAttributes.FontAttribute.self] = .subheadline.weight(.semibold)
        return AttributedString(String(template[..<placeholder.lowerBound])) + name
            + AttributedString(String(template[placeholder.upperBound...]))
    }
}

/// The edit card names the mode and uses the same inset surface as a reply (T08). The
/// field's trailing controls own Save and Cancel (M-189).
struct EditComposerContextView: View {
    let context: MessageEditContext
    var isEmbedded = false

    var body: some View {
        ComposerContextCard(
            isEmbedded: isEmbedded,
            cancelTitle: L10n.string("Cancel edit"),
            cancel: nil
        ) {
            Image(systemName: "pencil")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        } content: {
            Text(L10n.string("Editing message"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .lineLimit(1)
        }
    }
}

/// The reply or the edit being composed, or nothing. One view, so the field container and the
/// stacked layout above a dictation or recording bar show the same thing.
struct ComposerDraftContextView: View {
    let editing: MessageEditContext?
    let reply: MessageReplyContext?
    var isEmbedded = false
    /// Escape cancels the reply, for the recording bar, which has no text field to run the
    /// composer's Escape order: the reply ends first, then the next Escape finishes the take.
    var replyClaimsEscape = false
    let onCancelReply: () -> Void

    var body: some View {
        if let editing {
            // The field's trailing ✕ ends the edit (M-189). Stacked above a dictation or recording
            // bar the card stays read-only, as before: cancelling there would also discard the
            // dictation.
            EditComposerContextView(context: editing, isEmbedded: isEmbedded)
        } else if let reply {
            ReplyComposerContextView(
                context: reply, isEmbedded: isEmbedded, claimsEscape: replyClaimsEscape, cancel: onCancelReply)
        }
    }
}

/// iOS's reply card (M-182): a filled rounded box holding the quote bar, the text, and the
/// composer's ✕ disc in the top trailing corner. Inside the field it sits 4 pt from the field's
/// edges, as the Send disc does, with corners concentric to the field's (M-188); the bar stands as
/// far from the text as from the card's edge, and the ✕ 4 pt in from its corner.
private struct ComposerContextCard<Mark: View, Content: View>: View {
    let isEmbedded: Bool
    let cancelTitle: String
    var cancelShortcut: KeyboardShortcut?
    let cancel: (() -> Void)?
    @ViewBuilder let mark: Mark
    @ViewBuilder let content: Content

    var body: some View {
        // The mark stands as far from the text as from the card's edge.
        HStack(alignment: .center, spacing: ComposerContextCardMetrics.markInset) {
            mark
                .fixedSize(horizontal: true, vertical: false)
            content
            Spacer(minLength: 8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, ComposerContextCardMetrics.markInset)
        .padding(.trailing, cancel == nil ? 10 : ComposerContextCardMetrics.cancelHitSize)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(nsColor: .secondarySystemFill),
            in: RoundedRectangle(cornerRadius: ComposerFieldLayout.innerCornerRadius, style: .continuous)
        )
        .overlay(alignment: .topTrailing) {
            if let cancel {
                ComposerDismissDisc(
                    help: cancelTitle,
                    hitSize: ComposerContextCardMetrics.cancelHitSize,
                    keyboardShortcut: cancelShortcut,
                    action: cancel
                )
            }
        }
        .padding(.horizontal, isEmbedded ? ComposerFieldLayout.innerInset : 0)
        .padding(.top, isEmbedded ? ComposerFieldLayout.innerInset : 0)
    }
}

private enum ComposerContextCardMetrics {
    /// The ✕'s click area, laid flush in the card's corner so the 16 pt disc sits 4 pt from the
    /// card's top and trailing edges, as the card sits in the field.
    static let cancelHitSize: CGFloat = ComposerDismissDisc.discSize + 2 * ComposerFieldLayout.innerInset
    /// The card's edge to the quote bar, and the bar to the text.
    static let markInset: CGFloat = ComposerFieldLayout.textColumn - ComposerFieldLayout.innerInset
}

#Preview("Reply and edit context") {
    VStack(spacing: 10) {
        ReplyComposerContextView(
            context: MessageReplyContext(
                targetMessageId: "msg-1",
                senderName: "Alice",
                body: "See you at the station around six!"
            ),
            cancel: {}
        )
        EditComposerContextView(
            context: MessageEditContext(
                targetMessageId: "msg-2",
                senderName: "You",
                originalWireBody: "Typo in the earlier note",
                preservedDraft: "",
                preservedMentionSelections: [],
                preservedReplyContext: nil,
                preservedMediaAttachments: []
            )
        )
    }
    .padding()
    .frame(width: 440)
}

#Preview("Context inside the field") {
    VStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 0) {
            ComposerDraftContextView(
                editing: nil,
                reply: MessageReplyContext(
                    targetMessageId: "msg-1",
                    senderName: "Alice",
                    body: "See you at the station around six! Bring the tickets, I left mine at home."
                ),
                isEmbedded: true,
                onCancelReply: {}
            )
            Text("Message")
                .foregroundStyle(.secondary)
                .padding(.leading, ComposerFieldLayout.textColumn)
                .padding(.vertical, 8)
        }
        .background { MessagesComposerFieldBackground() }

        VStack(alignment: .leading, spacing: 0) {
            ComposerDraftContextView(
                editing: MessageEditContext(
                    targetMessageId: "msg-2",
                    senderName: "You",
                    originalWireBody: "Typo in the earlier note",
                    preservedDraft: "",
                    preservedMentionSelections: [],
                    preservedReplyContext: nil,
                    preservedMediaAttachments: []
                ),
                reply: nil,
                isEmbedded: true,
                onCancelReply: {}
            )
            Text("Typo in the earlier note, fixed")
                .padding(.leading, ComposerFieldLayout.textColumn)
                .padding(.vertical, 8)
        }
        .background { MessagesComposerFieldBackground() }
    }
    .padding()
    .frame(width: 440)
}

/// Replaces the composer for a group the local account left or was removed from:
/// the transcript stays readable, but the core would reject any send
/// (`invalid_transition`), so no input is offered.
struct MembershipEndedComposerNotice: View {
    let membership: ChatSelfMembership

    var body: some View {
        ComposerEndedFooter(
            title: membership.endedDescription ?? "",
            systemImage: membership.endedSymbolName,
            detail: ChatSelfMembership.endedHistoryExplanation
        )
        .accessibilityIdentifier("composer.membershipEnded")
    }
}

/// The footer that stands in for the composer once this account can no longer send in a chat: a
/// centred headline, and a line on what still works when there is one. It has no card of its
/// own, like the pending invite (M-6): the footer's surface keeps scrolled messages out from
/// under it.
struct ComposerEndedFooter: View {
    let title: String
    let systemImage: String?
    var detail: String? = nil

    var body: some View {
        // At the empty states' sizes (M-186), still a content-height footer at the bottom so the
        // last messages stay readable above it.
        ComposerReplacementHeader(systemImage: systemImage, title: { Text(title) }, detail: detail)
            .padding(.top, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
    }
}

#Preview("Ended footer") {
    VStack(spacing: 12) {
        ComposerEndedFooter(
            title: ChatSelfMembership.left.endedDescription ?? "",
            systemImage: ChatSelfMembership.left.endedSymbolName,
            detail: ChatSelfMembership.endedHistoryExplanation
        )
        ComposerEndedFooter(
            title: GroupLifecycle.ended.composerNotice ?? "",
            systemImage: GroupLifecycle.ended.symbolName
        )
    }
    .padding()
    .frame(width: 480)
}

/// Replaces the composer until the user accepts or declines a pending invite (M-6).
///
/// The inviter line and envelope sit centered above the bounded Decline / Accept row. Blocking the
/// inviter is not offered here: the inviter line opens their profile, where Block User lives.
struct PendingGroupInviteComposerNotice: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session
    @Environment(\.locale) private var locale
    let chat: ChatItem

    /// Whether the conversation footer shows this prompt for `chat`: the order the footer checks
    /// in, where an ended group, an ended membership or a blocked direct peer outranks the invite.
    /// Shared so whatever else depends on "this invite is still being answered" agrees with it.
    static func isShown(for chat: ChatItem, isBlockedDirectPeer: Bool) -> Bool {
        chat.lifecycle.allowsMessaging && !chat.isNoLongerMember && !isBlockedDirectPeer
            && chat.pendingConfirmation
    }

    var body: some View {
        let alertsModel = session.accountScope?.peerPqKeyAlerts
        let welcomeAlerts = alertsModel?.welcomeAlerts(forGroupIdHex: chat.id) ?? []
        let acceptBlockedByKeyAlert = !welcomeAlerts.isEmpty

        // At the empty states' sizes (M-186): the envelope, the invitation and its consequence,
        // then the answer row a step further off.
        VStack(spacing: 20) {
            if let alertsModel, !welcomeAlerts.isEmpty {
                PeerPqKeyAlertsBanner(
                    alerts: welcomeAlerts,
                    model: alertsModel,
                    displayName: { accountIdHex in
                        alertsModel.displayName(forAccountIdHex: accountIdHex)
                    }
                )
                .frame(maxWidth: 460)
            }

            ComposerReplacementHeader(
                systemImage: "envelope",
                title: {
                    PendingInviteInviterLine(
                        message: inviteMessage,
                        inviterName: inviterName,
                        onOpenProfile: openInviterProfile
                    )
                },
                detail: acceptBlockedByKeyAlert
                    ? L10n.string(
                        "Accepting this invitation is blocked until you confirm the changed security key above.",
                        locale: locale
                    )
                    : L10n.string(
                        "If you decline, this chat will be removed from your chat list.", locale: locale)
            )

            PendingInviteActionButtons(
                accept: { await workspace.acceptGroupInvite(for: chat) },
                decline: { confirm in
                    await workspace.declineGroupInvite(
                        for: chat, confirmAdminStepDown: confirm, advisory: session.accountScope?.groupChangeAdvisory)
                },
                isAccepting: workspace.isAcceptingGroupInvite,
                isDeclining: workspace.isDecliningGroupInvite,
                isAcceptDisabled: acceptBlockedByKeyAlert,
                usesGlass: true
            )
            // M-4: the largest capsules here, where the row stands alone like a sheet footer.
            .controlSize(.extraLarge)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        // The footer's background is drawn by the host, edge to edge (M-17).
        // `.contain` keeps the identifier on the prompt: applied to the bare stack it overrode every
        // child's, so Accept and Decline both answered to "composer.pendingGroupInvite".
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.pendingGroupInvite")
        // This prompt replaces the composer, so the roster (and with it the inviter) has no
        // other reason to load for the chat that most needs it.
        .task(id: chat.id) {
            workspace.ensureGroupInviterLoaded(forGroupIdHex: chat.id)
        }
    }

    /// Opens the inviter's profile once they resolve; nil until then, so the line stays plain text.
    private var openInviterProfile: (() -> Void)? {
        guard let inviter = workspace.pendingInviteInviterIdentity(for: chat) else { return nil }
        let name = inviterName
        return { [workspace, chat] in
            Task { await workspace.showContactDetails(for: inviter, named: name, invitedTo: chat) }
        }
    }

    private var inviteMessage: String {
        String(
            format: L10n.string("%@ invited you to a secure chat.", locale: locale),
            PeerDisplayText.templateFragment(inviterName)
        )
    }

    /// Who to name as the inviter, best source first.
    ///
    /// The group record's welcome sender is the only authoritative answer — a chat-list row
    /// carries no welcomer, which is why this used to guess from the preview and land on
    /// "Someone" for the case an invite is most often seen in: a direct chat with no messages
    /// yet, whose preview is empty. `directPeerName` covers a record that kept no welcome
    /// sender: a one-to-one has exactly one other member, so they are the inviter.
    private var inviterName: String {
        workspace.inviterDisplayName(forGroupIdHex: chat.id)
            ?? directPeerName
            ?? previewSenderName
            ?? workspace.inviterIdentifierLabel(forGroupIdHex: chat.id)
            ?? L10n.string("Someone", locale: locale)
    }

    /// The other party in a direct chat, and only once a peer has actually resolved — a title
    /// standing in for an unresolved peer is the shortened group id, which names nobody.
    private var directPeerName: String? {
        guard chat.isDirect, chat.directPeerAccountIdHex != nil else { return nil }
        return chat.title.nilIfBlank
    }

    private var previewSenderName: String? {
        let preview = chat.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = preview.firstIndex(of: ":") else { return nil }
        let candidate = String(preview[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty,
            candidate != L10n.string("You", locale: locale),
            candidate != chat.title
        else { return nil }
        return candidate
    }
}

/// Decline for a direct chat that is still an invitation from someone you have since blocked.
/// The blocked notice takes the footer, so without this the invitation could only be answered
/// after unblocking them. Accept is not offered: the chat would open with sending blocked.
struct BlockedPendingInviteDecline: View {
    @Environment(\.locale) private var locale
    /// Declines the chat's invitation (`PendingInviteActionButtons.decline`).
    let decline: (_ confirmAdminStepDown: @escaping @MainActor () async -> Bool) async -> Void
    /// The decline is waiting on the core.
    let isDeclining: Bool
    /// Another invitation is being accepted; the decline waits for it.
    let isAccepting: Bool

    var body: some View {
        VStack(spacing: 8) {
            Text(L10n.string("If you decline, this chat will be removed from your chat list.", locale: locale))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            PendingInviteActionButtons(
                accept: nil, decline: decline, isAccepting: isAccepting, isDeclining: isDeclining
            )
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.blockedPendingInvite")
    }
}

/// The invite's sentence beside an envelope, centered over the answer buttons.
///
/// Once the inviter resolves, the line opens their profile — the invitee's chance to check who
/// this is, npub included, and to block them, before answering. It is a plain button with the
/// system link pointer and a tooltip, the treatment the transcript's link cards use, so the
/// sentence reads as text rather than as a third button beside Decline and Accept.
///
/// The whole sentence is the target rather than only the name: SwiftUI's in-text links draw in the
/// tint with no hover underline and leave the keyboard focus loop, so a name-only link would be
/// harder to see and reach than this.
private struct PendingInviteInviterLine: View {
    @Environment(\.locale) private var locale
    let message: String
    /// The name inside `message`, for the tooltip and VoiceOver hint.
    let inviterName: String
    /// Opens the inviter's profile; nil while the inviter is unresolved.
    let onOpenProfile: (() -> Void)?

    var body: some View {
        if let onOpenProfile {
            Button(action: onOpenProfile) {
                PendingInviteMessageLabel(message: message)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(viewContactLabel)
            .accessibilityHint(viewContactLabel)
            .accessibilityIdentifier("composer.pendingGroupInvite.inviter")
        } else {
            PendingInviteMessageLabel(message: message)
        }
    }

    private var viewContactLabel: String {
        String(format: L10n.string("View contact %@", locale: locale), inviterName)
    }
}

/// The invite sentence, in the header's title type; the envelope stands above it (M-186).
private struct PendingInviteMessageLabel: View {
    let message: String

    var body: some View {
        Text(message)
    }
}

struct ProfileImageAvatarView: View {
    let seed: String
    let initials: String
    /// Already passed through `RemoteImageURLPolicy` (https only). Drawn only when there is no
    /// `localImagePayload`, and fetched through MDK's `downloadProfileImage`, never the app's
    /// own socket.
    let sanitizedPictureURL: URL?
    let localImagePayload: DownloadedMediaPayload?
    let size: CGFloat
    let isSelected: Bool
    let accountRef: String?
    let loader: ProfileImageLoader

    init(
        seed: String,
        initials: String,
        sanitizedPictureURL: URL?,
        localImagePayload: DownloadedMediaPayload? = nil,
        size: CGFloat,
        isSelected: Bool,
        accountRef: String? = nil,
        loader: ProfileImageLoader = .shared
    ) {
        self.seed = seed
        self.initials = initials
        self.sanitizedPictureURL = sanitizedPictureURL
        self.localImagePayload = localImagePayload
        self.size = size
        self.isSelected = isSelected
        self.accountRef = accountRef
        self.loader = loader
    }

    /// Set inside a pending invitation whose pictures wait for a click (`InviteImageReveals`).
    @Environment(\.avatarImageHold) private var hold
    /// Carries the account's blocked people (set for the whole window in `ContentView`, and per
    /// conversation in each transcript cell).
    @Environment(\.mediaAutoDownloadPolicy) private var policy

    /// The URL to fetch, or nil for a person who is or may be blocked (the block list has not
    /// loaded): for a person `seed` is their account id, and fetching a picture from the server
    /// they chose would tell them this device is online. Bytes MDK already holds
    /// (`localImagePayload`) still draw.
    private var fetchedPictureURL: URL? {
        policy.mayBeBlocked(seed) ? nil : sanitizedPictureURL
    }

    var body: some View {
        if let hold {
            // Neither decoded nor fetched until the user asks. Held even with no picture in hand:
            // MDK fetches nothing of an invitation's until asked, so the click is what brings it.
            HeldAvatarImageButton(seed: seed, size: size, isSelected: isSelected, reveal: hold.reveal)
        } else {
            Group {
                if let localImagePayload {
                    DownsampledDataImage(payload: localImagePayload, maxPixelSize: size * 2) { image in
                        image
                            .resizable()
                            .scaledToFill()
                    } placeholder: {
                        AvatarView(
                            seed: seed, initials: initials, size: size, isSelected: isSelected, drawsChrome: false)
                    }
                } else if let imageURL = fetchedPictureURL {
                    // Fetched through MDK only (`ProfileImageLoader`); if it cannot serve the URL,
                    // the initials stay.
                    ProfilePictureImage(
                        url: imageURL,
                        profileAccountIdHex: seed,
                        accountRef: accountRef,
                        maxPixelSize: size * 2,
                        loader: loader
                    ) { image in
                        image
                            .resizable()
                            .scaledToFill()
                    } placeholder: {
                        AvatarView(
                            seed: seed, initials: initials, size: size, isSelected: isSelected, drawsChrome: false)
                    }
                } else {
                    AvatarView(seed: seed, initials: initials, size: size, isSelected: isSelected, drawsChrome: false)
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .modifier(AvatarChromeModifier(isSelected: isSelected, ringColor: ringColor))
        }
    }

    /// A picture keeps the neutral hairline; the initials fallback wears its accent border, whose
    /// pale fill needs the ring to read as an object. Keyed on whether an image will be *attempted*
    /// rather than on whether one has decoded, so the ring does not change color mid-load.
    private var ringColor: Color {
        let showsPicture = localImagePayload != nil || fetchedPictureURL != nil
        return showsPicture ? AvatarChromeModifier.neutralRing : AvatarPalette.colors(for: seed).border
    }
}

#Preview("Membership ended notice") {
    VStack(spacing: 12) {
        MembershipEndedComposerNotice(membership: .left)
        MembershipEndedComposerNotice(membership: .removed)
    }
    .padding()
    .frame(width: 480)
}

#Preview("Pending invite notice") {
    PendingGroupInviteComposerNotice(chat: ChatItem.samples[0])
        .environment(WorkspaceState.preview())
        .environment(SessionState())
        .padding()
        .frame(width: 520)
}

#Preview("Blocked pending invite") {
    VStack(spacing: 8) {
        BlockedConversationComposerNotice()
        BlockedPendingInviteDecline(decline: { _ in }, isDeclining: false, isAccepting: false)
    }
    .padding()
    .frame(width: 520)
}

#Preview("Pending invite inviter line") {
    VStack(spacing: 12) {
        // Resolved: the line opens the inviter's profile.
        PendingInviteInviterLine(
            message: "Alice invited you to a secure chat.",
            inviterName: "Alice",
            onOpenProfile: {}
        )
        // Unresolved: plain text.
        PendingInviteInviterLine(
            message: "Someone invited you to a secure chat.",
            inviterName: "Someone",
            onOpenProfile: nil
        )
    }
    .multilineTextAlignment(.center)
    .padding()
}

/// A message's details: a fitted read-only sheet like Edit History (M-9, M-31), with the message
/// text directly on the sheet and scrolling once it is long.
struct MessageInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let message: MessageItem

    static let width: CGFloat = 420
    static let maximumScrollHeight: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("Message Info"))
                .font(.title3.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 20)
                .padding(.top, 20)

            FittedSheetScrollView(maximumHeight: Self.maximumScrollHeight) {
                VStack(alignment: .leading, spacing: 16) {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                        MessageInfoRow(title: L10n.string("From"), value: message.senderName)
                        MessageInfoRow(
                            title: L10n.string("Sent"),
                            value: DisplayText.messageDateTime(for: message.sentAt)
                        )
                        // Message Info gives the absolute expiry behind the footer's countdown.
                        if message.hasFiniteRetentionExpiry, let expiresAt = message.retentionExpiresAt {
                            MessageInfoRow(
                                title: L10n.string("Expires"),
                                value: DisplayText.messageDateTime(
                                    for: Date(timeIntervalSince1970: TimeInterval(expiresAt)))
                            )
                        }
                        if message.isEdited {
                            MessageInfoRow(title: L10n.string("Status"), value: L10n.string("Edited"))
                        }
                        MessageInfoRow(title: L10n.string("Message ID"), value: message.id)
                    }

                    if !message.trimmedBody.isEmpty {
                        Text(message.body)
                            .font(.body)
                            .foregroundStyle(WNColor.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }

            MessageInfoSheetFooter(onDone: { dismiss() })
        }
        .frame(width: Self.width)
        .presentationSizing(.fitted)
        .onExitCommand { dismiss() }
    }
}

/// The sheet's footer: one Done, the large primary capsule and the default action, 20 pt from the
/// content above and from the sheet's edges. Escape closes the sheet through `.onExitCommand`.
private struct MessageInfoSheetFooter: View {
    let onDone: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(L10n.string("Done"), action: onDone)
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
        }
        .buttonBorderShape(.capsule)
        .wnButtonShape(.capsule)
        .controlSize(.large)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
}

private struct MessageInfoRow: View {
    let title: String
    let value: String

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title)
                .foregroundStyle(WNColor.backgroundContentSecondary)
            Text(value)
                .foregroundStyle(WNColor.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#Preview("Message info") {
    MessageInfoSheet(
        message: MessageItem(
            id: "9f2c4d7e1a0b3c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5",
            senderName: "Theo Alder",
            body: "I’ll bring the small tripod for the overlook photo. It fits in the side pocket.",
            sentAt: Date(),
            isEdited: true,
            isOutgoing: false
        )
    )
}
