//
//  ComposerAttachmentMenu.swift
//  whitenoise-mac
//
//  The composer's `+` button: every way to put something other than text into a message, and the
//  occasional tools for the text itself (Translate).
//

import AppKit
import MarmotKit
import SwiftUI

/// The destinations the composer's `+` button offers.
///
/// This is `whitenoise-ios`'s `ComposerAttachmentOption` minus the entries a Mac has nothing
/// behind yet: there is no camera or camera roll here (the open panel already takes photos and
/// videos), and no location or contact sends. Declaration order is the presented order, and
/// `available(gifsAvailable:stickersAvailable:customEmojiAvailable:pollsAvailable:)` is the whole
/// decision the menu makes, so it stays assertable without a view. Voice Message is a control in
/// the field again (M-180), so it is not here. Translate sits last: it acts on the typed draft
/// rather than adding to it, and is used rarely enough not to earn a control in the field.
nonisolated enum ComposerAttachmentOption: String, CaseIterable, Hashable, Sendable {
    case files
    case gifs
    case stickers
    case customEmoji
    case poll
    case translate

    /// `pollsAvailable` is false only where the menu has no poll composer behind it; MDK 0.13
    /// accepts polls in direct conversations as well as groups. `stickersAvailable` is false where
    /// the conversation cannot send or has no account's sticker library behind it.
    /// `customEmojiAvailable` is false where the composer's emoji picker offers no custom emoji
    /// (an edit, which is saved as plain text). `translateAvailable` is true while the field holds
    /// words and Apple Translation exists on this Mac.
    static func available(
        gifsAvailable: Bool,
        stickersAvailable: Bool = false,
        customEmojiAvailable: Bool = false,
        pollsAvailable: Bool = false,
        translateAvailable: Bool = false
    ) -> [Self] {
        allCases.filter { option in
            switch option {
            case .files: true
            case .gifs: gifsAvailable
            case .stickers: stickersAvailable
            case .customEmoji: customEmojiAvailable
            case .poll: pollsAvailable
            case .translate: translateAvailable
            }
        }
    }

    /// Whether `chat`'s composer offers a new poll: whenever it can send, and not mid-edit — the iOS
    /// rule, `editSession == nil && canCreatePolls`. Direct and group conversations alike; MDK 0.13
    /// accepts polls in both. It takes the whole chat so a test can prove a DM is not excluded.
    static func pollsAvailable(in chat: ChatItem, isPeerBlocked: Bool, isEditing: Bool) -> Bool {
        chat.canUseComposer && !isPeerBlocked && !isEditing
    }

    /// Files and Poll end in an ellipsis because a panel or sheet follows; GIFs, Stickers and
    /// Custom Emoji open a picker, and Translate a card above the field, so they do not.
    var titleKey: String {
        switch self {
        case .files: "Files…"
        case .gifs: "GIFs"
        case .stickers: "Stickers"
        case .customEmoji: "Custom Emoji"
        case .poll: "Poll…"
        case .translate: "Translate"
        }
    }

    /// The iOS menu's symbols.
    var systemImage: String {
        switch self {
        case .files: "folder"
        case .gifs: "rectangle.stack.badge.play"
        case .stickers: "face.dashed"
        case .customEmoji: "face.smiling"
        case .poll: "chart.bar.xaxis"
        case .translate: "translate"
        }
    }
}

/// The composer's `+`: a glass circle of its own beside the field, as on iOS (M-179), and the menu
/// of every way to put something other than text into a message.
///
/// On macOS 26 the menu is the circle's own glass growing upward into a panel, its lower leading
/// corner kept where the circle sits, with the `+` turned into a ✕ in the same place; closing runs
/// it back. The conversation draws it (`menuRequest`), over the transcript and outside the footer,
/// which on macOS 26 is an AppKit accessory that clips what it hosts; it reads the
/// window's clicks and keys the way a menu does: Up and Down move the highlight, Return chooses,
/// Escape or a click outside closes. Earlier systems keep AppKit's own menu, popped up above the
/// circle so it never runs off the window's bottom edge.
///
/// Choosing **GIFs** or **Stickers** closes the menu and opens the picker in a popover above the
/// same control; a fresh picker model per opening means a closed picker keeps no stale query or
/// results. **Custom Emoji** asks the field's emoji picker to open at the custom emoji.
///
/// `giphyAPIKey` is nil when this build carries no GIPHY key, or when the conversation cannot send
/// right now; either way the GIFs entry is left out, the way the iOS menu leaves it out.
/// `onCreatePoll`, `stickers` and `onCustomEmoji` are nil where that cannot be sent, which leaves
/// their entries out the same way; `onTranslate` is nil while there is no draft to translate.
struct ComposerAttachmentMenu: View {
    let giphyAPIKey: String?
    let isDisabled: Bool
    let onAttachFiles: () -> Void
    let sendGIF: GiphySearchViewModel.Send
    var stickers: StickerLibrary? = nil
    var sendSticker: (StickerFfi) async throws -> Void = { _ in }
    var onCustomEmoji: (() -> Void)? = nil
    var onCreatePoll: (() -> Void)? = nil
    var onTranslate: (() -> Void)? = nil

    /// Set while the macOS 26 menu is open: the entries the conversation draws it with
    /// (`ComposerAttachmentPanel`). Nil closes it.
    @Binding var menuRequest: [ComposerAttachmentOption]?
    /// What was chosen in the conversation's menu; the `+` acts on it once the panel has gone,
    /// and clears it.
    @Binding var chosenOption: ComposerAttachmentOption?
    let closeMenu: () -> Void

    @State private var popoverPage: ComposerAttachmentPopoverPage?
    var anchor = ComposerControlAnchor()

    private var availableOptions: [ComposerAttachmentOption] {
        ComposerAttachmentOption.available(
            gifsAvailable: giphyAPIKey != nil,
            stickersAvailable: stickers != nil,
            customEmojiAvailable: onCustomEmoji != nil,
            pollsAvailable: onCreatePoll != nil,
            translateAvailable: onTranslate != nil
        )
    }

    var body: some View {
        ComposerAttachmentCircle(
            anchor: anchor, isDisabled: isDisabled, isMenuOpen: menuRequest != nil, open: toggle
        )
        .popover(
            isPresented: Binding(
                get: { popoverPage != nil },
                set: { if !$0 { popoverPage = nil } }
            ),
            // Above the control, over the transcript: the composer sits at the window's foot.
            arrowEdge: .top
        ) {
            switch popoverPage {
            case .gifs(let searchModel):
                GiphySearchView(model: searchModel) { popoverPage = nil }
                    .pickerContentBackground()
            case .stickers(let library):
                StickerPickerPopover(library: library, send: sendSticker) { popoverPage = nil }
            case nil:
                EmptyView()
            }
        }
        .onChange(of: isDisabled) { _, disabled in
            if disabled { closeMenu() }
        }
        .onChange(of: chosenOption) { _, option in
            guard let option else { return }
            chosenOption = nil
            guard !isDisabled, availableOptions.contains(option) else { return }
            select(option)
        }
    }

    private func toggle() {
        guard menuRequest == nil else {
            closeMenu()
            return
        }
        open()
    }

    private func open() {
        guard !isDisabled, !availableOptions.isEmpty else { return }
        if #available(macOS 26.0, *) {
            withAnimation(.snappy(duration: 0.28)) { menuRequest = availableOptions }
        } else {
            anchor.popUp(options: availableOptions, select: select)
        }
    }

    private func select(_ option: ComposerAttachmentOption) {
        switch option {
        case .files:
            popoverPage = nil
            onAttachFiles()
        case .poll:
            popoverPage = nil
            onCreatePoll?()
        case .customEmoji:
            popoverPage = nil
            onCustomEmoji?()
        case .translate:
            popoverPage = nil
            onTranslate?()
        case .stickers:
            popoverPage = stickers.map(ComposerAttachmentPopoverPage.stickers)
        case .gifs:
            guard let giphyAPIKey else {
                popoverPage = nil
                return
            }
            let client = GiphySearchClient(apiKey: giphyAPIKey)
            let sendGIF = sendGIF
            popoverPage = .gifs(
                GiphySearchViewModel(
                    search: { try await client.search($0) },
                    send: { media in try await sendGIF(media) }
                )
            )
        }
    }
}

/// The `+`'s 36 pt glass circle, the size of the one-line field beside it. While the menu is
/// open the `+` turns into a ✕ in place, which closes it (M-191).
private struct ComposerAttachmentCircle: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let anchor: ComposerControlAnchor
    let isDisabled: Bool
    let isMenuOpen: Bool
    let open: () -> Void

    var body: some View {
        let title = isMenuOpen ? L10n.string("Close") : L10n.string("Add attachment")
        let button = Button(action: open) {
            Label(title, systemImage: "plus")
                .labelStyle(.iconOnly)
                .font(.body.weight(.medium))
                .foregroundStyle(WNColor.textPrimary)
                .rotationEffect(.degrees(isMenuOpen ? 45 : 0))
                .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: isMenuOpen)
                .frame(width: MessagesLayout.composerControlSize, height: MessagesLayout.composerControlSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(ComposerControlAnchorView(anchor: anchor))
        .disabled(isDisabled)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityIdentifier("composer.attachments")

        if #available(macOS 26.0, *) {
            button
                .glassEffect(.regular.interactive(), in: Circle())
        } else {
            button
                .background {
                    Circle()
                        .fill(.regularMaterial)
                        .overlay {
                            Circle().strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.75)
                        }
                }
        }
    }
}

enum ComposerAttachmentPanelMetrics {
    static let rowHeight: CGFloat = 30
    static let width: CGFloat = 200
    /// Inside the glass, around the rows.
    static let inset: CGFloat = 6
    /// Between the `+` circle's top and the panel's bottom: apart enough that the two glass
    /// shapes and their shadows read as two (M-191).
    static let circleGap: CGFloat = 6
}

/// The `+` menu on macOS 26 (M-191): a glass panel of its own standing above the `+` circle, its
/// leading edge on the circle's, while the circle shows the ✕ that closes it. Drawn by the
/// conversation, over the transcript.
struct ComposerAttachmentPanel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let options: [ComposerAttachmentOption]
    @Binding var highlighted: ComposerAttachmentOption?
    let onSelect: (ComposerAttachmentOption) -> Void
    let onClose: () -> Void
    var opener: ComposerControlAnchor? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(options, id: \.self) { option in
                ComposerAttachmentPanelRow(
                    option: option,
                    isHighlighted: highlighted == option,
                    onHover: { hovering in
                        if hovering {
                            highlighted = option
                        } else if highlighted == option {
                            highlighted = nil
                        }
                    },
                    action: { onSelect(option) }
                )
            }
        }
        .padding(ComposerAttachmentPanelMetrics.inset)
        .frame(width: ComposerAttachmentPanelMetrics.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ComposerSurfaceEventMonitor(onOutsideClick: onClose, opener: opener, onKeyDown: handleKey)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Add attachment"))
        .composerGlassPanel()
        // Opens up from the circle below it and folds back toward it.
        .transition(reduceMotion ? .opacity : .scale(scale: 0.85, anchor: .bottomLeading).combined(with: .opacity))
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        switch event.keyCode {
        case ComposerSurfaceKey.escape:
            onClose()
        case ComposerSurfaceKey.upArrow:
            moveHighlight(by: -1)
        case ComposerSurfaceKey.downArrow:
            moveHighlight(by: 1)
        case ComposerSurfaceKey.returnKey, ComposerSurfaceKey.enter:
            if ComposerKeyboardShortcutPolicy.returnKeyAction(for: event.modifierFlags) != .send {
                onClose()
                return false
            }
            guard let highlighted else { return true }
            onSelect(highlighted)
        default:
            // Typing goes on into the field under the menu, as with a closed menu.
            onClose()
            return false
        }
        return true
    }

    private func moveHighlight(by step: Int) {
        guard !options.isEmpty else { return }
        let index: Int
        if let highlighted, let current = options.firstIndex(of: highlighted) {
            index = min(max(current + step, 0), options.count - 1)
        } else {
            index = step > 0 ? 0 : options.count - 1
        }
        let next = options[index]
        guard highlighted != next else { return }
        highlighted = next
        AccessibilityNotification.Announcement(L10n.string(next.titleKey)).post()
    }
}

/// One entry: its monochrome symbol and name, on the profile switcher rows' quiet wash while the
/// pointer or the arrow keys are on it.
private struct ComposerAttachmentPanelRow: View {
    let option: ComposerAttachmentOption
    let isHighlighted: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: option.systemImage)
                    .frame(width: 20)
                    .foregroundStyle(WNColor.textPrimary)
                Text(L10n.string(option.titleKey))
                    .foregroundStyle(WNColor.textPrimary)
                Spacer(minLength: 0)
            }
            .font(.body)
            .padding(.horizontal, 8)
            .frame(height: ComposerAttachmentPanelMetrics.rowHeight)
            .background(
                Color.primary.opacity(isHighlighted ? 0.08 : 0),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
        .accessibilityIdentifier("composer.attachments.\(option.rawValue)")
    }
}

#Preview("Composer + menu rows") {
    @Previewable @State var highlighted: ComposerAttachmentOption? = .stickers
    ComposerAttachmentPanel(
        options: ComposerAttachmentOption.available(
            gifsAvailable: true, stickersAvailable: true, customEmojiAvailable: true, pollsAvailable: true,
            translateAvailable: true),
        highlighted: $highlighted,
        onSelect: { _ in },
        onClose: {}
    )
    .padding()
}

/// Holds the AppKit view the `+` menu is positioned from, and builds and runs the menu.
@MainActor
final class ComposerControlAnchor {
    weak var view: NSView?
    private let primaryClicksOnly: Bool

    init(primaryClicksOnly: Bool = false) {
        self.primaryClicksOnly = primaryClicksOnly
    }

    func handles(_ event: NSEvent) -> Bool {
        // Message buttons have a separate contextual menu. The composer's controls retain
        // their native handling of mouse events over the opener.
        if primaryClicksOnly, event.type != .leftMouseDown || event.modifierFlags.contains(.control) { return false }
        guard let view, let window = view.window, event.window === window else { return false }
        return view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }

    /// Between the control's top edge and the menu's bottom edge.
    private static let gap: CGFloat = 6

    func popUp(
        options: [ComposerAttachmentOption],
        select: @escaping (ComposerAttachmentOption) -> Void
    ) {
        guard let view, !options.isEmpty else { return }
        let target = ComposerAttachmentMenuTarget(options: options, select: select)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, option) in options.enumerated() {
            let item = NSMenuItem(
                title: L10n.string(option.titleKey),
                action: #selector(ComposerAttachmentMenuTarget.choose(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.tag = index
            item.image = NSImage(systemSymbolName: option.systemImage, accessibilityDescription: nil)
            // Only the macOS 27 SDK (Xcode 27, Swift 6.4) declares this, so an older toolchain, such
            // as a CI runner still on Xcode 26, compiles the menu without it.
            #if compiler(>=6.4)
                if #available(macOS 27.0, *) {
                    // macOS 27 hides menu item images unless asked; these symbols tell the kinds apart.
                    item.preferredImageVisibility = .visible
                }
            #endif
            item.isEnabled = true
            item.identifier = NSUserInterfaceItemIdentifier("composer.attachments.\(option.rawValue)")
            menu.addItem(item)
        }
        // `location` is the menu's top-left corner in the anchor's own coordinates. Placing it the
        // menu's height above the control's top edge opens the menu upward, so it stays inside the
        // window over the transcript instead of running off the window's bottom edge.
        let rise = Self.gap + menu.size.height
        let location = NSPoint(
            x: view.bounds.minX,
            y: view.isFlipped ? view.bounds.minY - rise : view.bounds.maxY + rise
        )
        // Tracking is synchronous, so `target` stays alive for the whole menu.
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: location, in: view)
        }
    }
}

/// The menu items' target: runs the chosen option.
@MainActor
private final class ComposerAttachmentMenuTarget: NSObject {
    let options: [ComposerAttachmentOption]
    let select: (ComposerAttachmentOption) -> Void

    init(options: [ComposerAttachmentOption], select: @escaping (ComposerAttachmentOption) -> Void) {
        self.options = options
        self.select = select
    }

    @objc func choose(_ item: NSMenuItem) {
        guard options.indices.contains(item.tag) else { return }
        select(options[item.tag])
    }
}

/// A zero-content view behind the `+` control, so the menu can be positioned from its frame.
struct ComposerControlAnchorView: NSViewRepresentable {
    let anchor: ComposerControlAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }
}

/// Which picker popover the `+` menu opened.
private enum ComposerAttachmentPopoverPage {
    case gifs(GiphySearchViewModel)
    case stickers(StickerLibrary)
}

#Preview("Composer + menu") {
    HStack(spacing: 12) {
        ComposerAttachmentMenu(
            giphyAPIKey: "preview",
            isDisabled: false,
            onAttachFiles: {},
            sendGIF: { _ in },
            stickers: .preview(),
            onCustomEmoji: {},
            onCreatePoll: {},
            onTranslate: {},
            menuRequest: .constant(nil),
            chosenOption: .constant(nil), closeMenu: {}
        )
        ComposerAttachmentMenu(
            giphyAPIKey: nil,
            isDisabled: true,
            onAttachFiles: {},
            sendGIF: { _ in },
            menuRequest: .constant(nil),
            chosenOption: .constant(nil), closeMenu: {}
        )
    }
    .padding()
}
