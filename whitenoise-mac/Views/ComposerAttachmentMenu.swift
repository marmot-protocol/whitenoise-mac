//
//  ComposerAttachmentMenu.swift
//  whitenoise-mac
//
//  The composer's `+` button: every way to put something other than text into a message.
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
/// the field again (M-180), so it is not here.
nonisolated enum ComposerAttachmentOption: String, CaseIterable, Hashable, Sendable {
    case files
    case gifs
    case stickers
    case customEmoji
    case poll

    /// `pollsAvailable` is false only where the menu has no poll composer behind it; MDK 0.13
    /// accepts polls in direct conversations as well as groups. `stickersAvailable` is false where
    /// the conversation cannot send or has no account's sticker library behind it.
    /// `customEmojiAvailable` is false where the composer's emoji picker offers no custom emoji
    /// (an edit, which is saved as plain text).
    static func available(
        gifsAvailable: Bool,
        stickersAvailable: Bool = false,
        customEmojiAvailable: Bool = false,
        pollsAvailable: Bool = false
    ) -> [Self] {
        allCases.filter { option in
            switch option {
            case .files: true
            case .gifs: gifsAvailable
            case .stickers: stickersAvailable
            case .customEmoji: customEmojiAvailable
            case .poll: pollsAvailable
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
    /// Custom Emoji open a picker, so they do not.
    var titleKey: String {
        switch self {
        case .files: "Files…"
        case .gifs: "GIFs"
        case .stickers: "Stickers"
        case .customEmoji: "Custom Emoji"
        case .poll: "Poll…"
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
        }
    }
}

/// The composer's `+`: a glass circle of its own beside the field, as on iOS (M-179), and the menu
/// of every way to put something other than text into a message.
///
/// On macOS 26 the menu is the circle's own glass growing upward into a panel, its lower leading
/// corner kept where the circle sits, with the `+` turned into a ✕ in the same place; closing runs
/// it back. It is drawn in the conversation's view tree, over the transcript, and reads the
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
/// their entries out the same way.
struct ComposerAttachmentMenu: View {
    let giphyAPIKey: String?
    let isDisabled: Bool
    let onAttachFiles: () -> Void
    let sendGIF: GiphySearchViewModel.Send
    var stickers: StickerLibrary? = nil
    var sendSticker: (StickerFfi) async throws -> Void = { _ in }
    var onCustomEmoji: (() -> Void)? = nil
    var onCreatePoll: (() -> Void)? = nil

    @State private var popoverPage: ComposerAttachmentPopoverPage?
    @State private var anchor = ComposerAttachmentMenuAnchor()
    @State private var isMenuOpen = false
    @State private var highlighted: ComposerAttachmentOption?
    @Namespace private var glassNamespace

    private var availableOptions: [ComposerAttachmentOption] {
        ComposerAttachmentOption.available(
            gifsAvailable: giphyAPIKey != nil,
            stickersAvailable: stickers != nil,
            customEmojiAvailable: onCustomEmoji != nil,
            pollsAvailable: onCreatePoll != nil
        )
    }

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                GlassEffectContainer {
                    ComposerAttachmentCircle(
                        anchor: anchor, isDisabled: isDisabled, isMenuOpen: isMenuOpen,
                        glassNamespace: glassNamespace, open: open)
                        .overlay(alignment: .bottomLeading) {
                            if isMenuOpen {
                                ComposerAttachmentMorphMenu(
                                    options: availableOptions,
                                    highlighted: $highlighted,
                                    onSelect: { option in close(then: { select(option) }) },
                                    onClose: { close() }
                                )
                                .glassEffect(
                                    .regular,
                                    in: RoundedRectangle(
                                        cornerRadius: ComposerAttachmentMorphMetrics.cornerRadius, style: .continuous)
                                )
                                .glassEffectID("composer.plus", in: glassNamespace)
                            }
                        }
                }
            } else {
                ComposerAttachmentCircle(
                    anchor: anchor, isDisabled: isDisabled, isMenuOpen: false,
                    glassNamespace: glassNamespace, open: open)
            }
        }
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
            if disabled { close() }
        }
    }

    private func open() {
        guard !isDisabled, !availableOptions.isEmpty else { return }
        if #available(macOS 26.0, *) {
            highlighted = nil
            withAnimation(.snappy(duration: 0.28)) { isMenuOpen = true }
        } else {
            anchor.popUp(options: availableOptions, select: select)
        }
    }

    private func close(then action: (() -> Void)? = nil) {
        guard isMenuOpen else {
            action?()
            return
        }
        withAnimation(.snappy(duration: 0.24)) { isMenuOpen = false }
        if let action {
            // Once the glass is back in the circle, so a picker or panel never opens over the
            // menu still shrinking.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: action)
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
/// open the circle hands its glass to the menu (same `glassEffectID`) and steps back.
private struct ComposerAttachmentCircle: View {
    let anchor: ComposerAttachmentMenuAnchor
    let isDisabled: Bool
    let isMenuOpen: Bool
    let glassNamespace: Namespace.ID
    let open: () -> Void

    var body: some View {
        let button = Button(action: open) {
            Label(L10n.string("Add attachment"), systemImage: "plus")
                .labelStyle(.iconOnly)
                .font(.body.weight(.medium))
                .foregroundStyle(WNColor.textPrimary)
                .frame(width: MessagesLayout.composerControlSize, height: MessagesLayout.composerControlSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .background(ComposerAttachmentMenuAnchorView(anchor: anchor))
        .disabled(isDisabled)
        .help(L10n.string("Add attachment"))
        .accessibilityLabel(L10n.string("Add attachment"))
        .accessibilityIdentifier("composer.attachments")

        if #available(macOS 26.0, *) {
            button
                .opacity(isMenuOpen ? 0 : 1)
                .glassEffect(isMenuOpen ? .identity : .regular.interactive(), in: Circle())
                .glassEffectID(isMenuOpen ? "composer.plus.hidden" : "composer.plus", in: glassNamespace)
        } else {
            button
                .background {
                    Circle()
                        .fill(.regularMaterial)
                        .overlay { Circle().strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.75) }
                }
        }
    }
}

private enum ComposerAttachmentMorphMetrics {
    static let cornerRadius: CGFloat = 18
    static let rowHeight: CGFloat = 30
    static let width: CGFloat = 200
    /// Inside the glass, around the rows: the circle's own inset, so the ✕ lands where the + was.
    static let inset: CGFloat = 6
}

/// The menu the `+` circle grows into: the rows, then the ✕ in the circle's place.
private struct ComposerAttachmentMorphMenu: View {
    let options: [ComposerAttachmentOption]
    @Binding var highlighted: ComposerAttachmentOption?
    let onSelect: (ComposerAttachmentOption) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(options, id: \.self) { option in
                ComposerAttachmentMorphRow(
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
            Button(action: onClose) {
                Label(L10n.string("Close"), systemImage: "plus")
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.medium))
                    .foregroundStyle(WNColor.textPrimary)
                    .rotationEffect(.degrees(45))
                    .frame(
                        width: MessagesLayout.composerControlSize - ComposerAttachmentMorphMetrics.inset * 2,
                        height: MessagesLayout.composerControlSize - ComposerAttachmentMorphMetrics.inset * 2
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.string("Close"))
            .padding(.top, 2)
        }
        .padding(ComposerAttachmentMorphMetrics.inset)
        .frame(width: ComposerAttachmentMorphMetrics.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ComposerSurfaceEventMonitor(onOutsideClick: onClose, onKeyDown: handleKey)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Add attachment"))
        .transition(.opacity)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case ComposerSurfaceKey.escape:
            onClose()
        case ComposerSurfaceKey.upArrow:
            moveHighlight(by: -1)
        case ComposerSurfaceKey.downArrow:
            moveHighlight(by: 1)
        case ComposerSurfaceKey.returnKey, ComposerSurfaceKey.enter:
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
        guard let highlighted, let index = options.firstIndex(of: highlighted) else {
            self.highlighted = step > 0 ? options.first : options.last
            return
        }
        self.highlighted = options[min(max(index + step, 0), options.count - 1)]
    }
}

/// One entry: its monochrome symbol and name, on the profile switcher rows' quiet wash while the
/// pointer or the arrow keys are on it.
private struct ComposerAttachmentMorphRow: View {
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
            .frame(height: ComposerAttachmentMorphMetrics.rowHeight)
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
    ComposerAttachmentMorphMenu(
        options: ComposerAttachmentOption.available(
            gifsAvailable: true, stickersAvailable: true, customEmojiAvailable: true, pollsAvailable: true),
        highlighted: $highlighted,
        onSelect: { _ in },
        onClose: {}
    )
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    .padding()
}

/// Holds the AppKit view the `+` menu is positioned from, and builds and runs the menu.
@MainActor
private final class ComposerAttachmentMenuAnchor {
    weak var view: NSView?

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
private struct ComposerAttachmentMenuAnchorView: NSViewRepresentable {
    let anchor: ComposerAttachmentMenuAnchor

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
            onCreatePoll: {}
        )
        ComposerAttachmentMenu(
            giphyAPIKey: nil,
            isDisabled: true,
            onAttachFiles: {},
            sendGIF: { _ in }
        )
    }
    .padding()
}
