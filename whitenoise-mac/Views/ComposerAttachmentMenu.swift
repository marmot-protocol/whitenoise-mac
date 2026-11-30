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
/// behind: there is no camera or camera roll here (the open panel already takes photos and
/// videos), and no location or contact sends. Declaration order is the presented order, and
/// `available(gifsAvailable:pollsAvailable:)` is the whole decision the menu makes, so it stays
/// assertable without a view. **Voice Message** is the Mac's addition: the field keeps its trailing
/// edge for Emoji, Dictate and Send, so recording a voice message starts here instead.
nonisolated enum ComposerAttachmentOption: String, CaseIterable, Hashable, Sendable {
    case files
    case gifs
    case stickers
    case poll
    case voiceMessage

    /// `pollsAvailable` is false only where the menu has no poll composer behind it; MDK 0.13
    /// accepts polls in direct conversations as well as groups. `stickersAvailable` is false where
    /// the conversation cannot send or has no account's sticker library behind it.
    /// `voiceMessageAvailable` is false where the composer has no recorder behind it.
    static func available(
        gifsAvailable: Bool,
        stickersAvailable: Bool = false,
        pollsAvailable: Bool = false,
        voiceMessageAvailable: Bool = false
    ) -> [Self] {
        allCases.filter { option in
            switch option {
            case .files: true
            case .gifs: gifsAvailable
            case .stickers: stickersAvailable
            case .poll: pollsAvailable
            case .voiceMessage: voiceMessageAvailable
            }
        }
    }

    /// Whether `chat`'s composer offers a new poll: whenever it can send, and not mid-edit — the iOS
    /// rule, `editSession == nil && canCreatePolls`. Direct and group conversations alike; MDK 0.13
    /// accepts polls in both. It takes the whole chat so a test can prove a DM is not excluded.
    static func pollsAvailable(in chat: ChatItem, isPeerBlocked: Bool, isEditing: Bool) -> Bool {
        chat.canUseComposer && !isPeerBlocked && !isEditing
    }

    /// Files and Poll end in an ellipsis because a panel or sheet follows; GIFs and Stickers open a
    /// picker popover and Voice Message starts recording, so they do not.
    var titleKey: String {
        switch self {
        case .files: "Files…"
        case .gifs: "GIFs"
        case .stickers: "Stickers"
        case .poll: "Poll…"
        case .voiceMessage: "Voice Message"
        }
    }

    var systemImage: String {
        switch self {
        case .files: "folder"
        case .gifs: "rectangle.stack.badge.play"
        case .stickers: "seal"
        case .poll: "chart.bar.xaxis"
        // The iOS composer's voice symbol; the microphone belongs to Dictate in the field.
        case .voiceMessage: "waveform"
        }
    }
}

/// The composer's `+` menu and the popovers its picker entries open (T08, C03, P02). It sits at
/// the leading edge inside the composer field, as a plain symbol: the field's glass is the only
/// surface, so the controls on it carry none of their own (no glass on glass).
///
/// The menu is AppKit's own, with its keyboard navigation, highlight and VoiceOver menu semantics,
/// popped up from a plain button rather than a SwiftUI `Menu`, for two reasons: a SwiftUI menu
/// button drops its items' symbols, and it always pulls down, which from a composer at the foot of
/// the window runs the menu off the window's bottom edge. This one opens upward, over the
/// transcript, with each item's template symbol. Choosing **GIFs** or **Stickers** dismisses the
/// menu and opens the picker in a popover above the same control; a fresh picker model per opening
/// means a closed picker keeps no stale query or results.
///
/// `giphyAPIKey` is nil when this build carries no GIPHY key, or when the conversation cannot send
/// right now; either way the GIFs entry is left out, the way the iOS menu leaves it out.
/// `onCreatePoll` is nil where a poll cannot be sent, which leaves the Poll entry out the same way.
/// `stickers` is nil where a sticker cannot be sent; choosing **Stickers** opens the sticker
/// picker popover, as GIFs does.
struct ComposerAttachmentMenu: View {
    let giphyAPIKey: String?
    let isDisabled: Bool
    let onAttachFiles: () -> Void
    let sendGIF: GiphySearchViewModel.Send
    var stickers: StickerLibrary? = nil
    var sendSticker: (StickerFfi) async throws -> Void = { _ in }
    var onCreatePoll: (() -> Void)? = nil
    /// Nil where no voice message can be recorded, which leaves the entry out. Present but
    /// `isVoiceMessageEnabled` false while the composer holds text, an attachment or an edit: a
    /// recording is sent on its own, so the entry stays visible and dimmed rather than discarding
    /// the draft.
    var onRecordVoiceMessage: (() -> Void)? = nil
    var isVoiceMessageEnabled = true

    @State private var popoverPage: ComposerAttachmentPopoverPage?
    @State private var anchor = ComposerAttachmentMenuAnchor()

    private var availableOptions: [ComposerAttachmentOption] {
        ComposerAttachmentOption.available(
            gifsAvailable: giphyAPIKey != nil,
            stickersAvailable: stickers != nil,
            pollsAvailable: onCreatePoll != nil,
            voiceMessageAvailable: onRecordVoiceMessage != nil
        )
    }

    var body: some View {
        Button {
            anchor.popUp(
                options: availableOptions,
                isEnabled: { option in option != .voiceMessage || isVoiceMessageEnabled },
                select: select
            )
        } label: {
            Label(L10n.string("Add attachment"), systemImage: "plus")
                .labelStyle(.iconOnly)
                .composerInlineControlLabel()
        }
        .buttonStyle(.plain)
        .background(ComposerAttachmentMenuAnchorView(anchor: anchor))
        .disabled(isDisabled)
        .help(L10n.string("Add attachment"))
        .accessibilityLabel(L10n.string("Add attachment"))
        .accessibilityIdentifier("composer.attachments")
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
    }

    private func select(_ option: ComposerAttachmentOption) {
        switch option {
        case .files:
            popoverPage = nil
            onAttachFiles()
        case .poll:
            popoverPage = nil
            onCreatePoll?()
        case .voiceMessage:
            popoverPage = nil
            onRecordVoiceMessage?()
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

/// Holds the AppKit view the `+` menu is positioned from, and builds and runs the menu.
@MainActor
private final class ComposerAttachmentMenuAnchor {
    weak var view: NSView?

    /// Between the control's top edge and the menu's bottom edge.
    private static let gap: CGFloat = 6

    func popUp(
        options: [ComposerAttachmentOption],
        isEnabled: (ComposerAttachmentOption) -> Bool,
        select: @escaping (ComposerAttachmentOption) -> Void
    ) {
        guard let view, !options.isEmpty else { return }
        let target = ComposerAttachmentMenuTarget(options: options, select: select)
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, option) in options.enumerated() {
            if option == .voiceMessage, index > 0 {
                // Recording is its own kind of send, kept apart from the things that join a message.
                menu.addItem(.separator())
            }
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
            item.isEnabled = isEnabled(option)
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
            onCreatePoll: {},
            onRecordVoiceMessage: {}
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
