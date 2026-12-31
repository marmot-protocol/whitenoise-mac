//
//  OnboardingCard.swift
//  whitenoise-mac
//
//  The card every onboarding pane is drawn in, and the two places it stands (M-108).
//

import AppKit
import SwiftUI

/// The onboarding card (M-108): one fixed portrait size on the window background, as Xcode's
/// welcome card is.
///
/// It stands in one of two places, and looks the same in both:
/// - **as the window**, when no other profile is signed in (a first launch, or after the last
///   profile signed out): the main window takes the card's size, with no title bar or traffic
///   lights and the system's own corners and shadow, and its ✕ closes the window. See
///   `OnboardingCardWindowStyle`.
/// - **as the Add Profile sheet** over a signed-in window, with the sheet's own backdrop.
struct OnboardingCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// The card's top row: the pane's way out (✕ on Welcome, ‹ on the panes behind it) at the leading
/// edge, where the window's close button would be, and the pane's title centred on the same line.
/// Offline, the notice goes under the row, never above it: the way out keeps its corner.
struct OnboardingCardHeader: View {
    @Environment(\.onboardingCardIsOffline) private var isOffline
    @Environment(\.onboardingHeaderChatLink) private var chatLink
    let exit: OnboardingExitControl?
    var isExitEnabled = true
    var title: String?
    var topInset: CGFloat = 0
    @Environment(\.onboardingReservesExit) private var reservesExit

    var body: some View {
        // Status-only panes such as Cancelling have no navigation row to centre under.
        // Keep the offline notice below the usual row even when there is no way out.
        let showsRow = exit != nil || title != nil || isOffline || reservesExit
        VStack(spacing: 0) {
            HStack {
                if let exit {
                    OnboardingCardHeaderButton(exit: exit)
                        .keyboardShortcut(Self.shortcut(for: exit))
                        .accessibilityIdentifier(exit.accessibilityIdentifier)
                        .disabled(!isExitEnabled)
                }
                Spacer(minLength: 0)
            }
            .frame(height: showsRow ? MessagesLayout.circleControlSize : 0)
            .overlay {
                if let title {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(WNColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .padding(.top, showsRow ? topInset : 0)

            if isOffline { OfflineNoticeBubble(ground: .card) }

            if let chatLink {
                chatLink
                    .padding(.top, isOffline ? 8 : OnboardingLayout.cardEdgeInset)
                    .padding(.bottom, max(0, 24 - OnboardingLayout.cardHeaderToHeroSpacing))
            }
        }
    }

    /// ⌘[ goes back; Escape cancels Add Profile from wherever focus is in the card. Closing the
    /// window takes a click: Escape on a first launch's Welcome does nothing.
    private static func shortcut(for exit: OnboardingExitControl) -> KeyboardShortcut? {
        switch exit {
        case .back(let allowsShortcut, _): allowsShortcut ? KeyboardShortcut("[", modifiers: .command) : nil
        case .backToSetup: KeyboardShortcut("[", modifiers: .command)
        case .cancel: .cancelAction
        case .cancelSignIn, .closeWindow: nil
        }
    }
}

extension EnvironmentValues {
    /// Whether the card's header says the network is down. Set only by a card that covers whatever
    /// else would say so; see `OnboardingNoticeCard`.
    @Entry var onboardingCardIsOffline = false

    /// Welcome keeps its notice with the mark. Later panes reserve space under the header row.
    @Entry var onboardingHeaderChatLink: OnboardingChatLinkNotice?
}

struct OnboardingChatLinkNotice: View {
    var title: String?
    let message: String
    let dismiss: WNCalloutAction

    var body: some View {
        WNInlineCallout(
            title: title, message: message, intent: .primary, systemImage: "link",
            dismiss: dismiss, alignment: title == nil ? .center : .top
        )
        .controlSize(.regular)
        .padding(OnboardingLayout.actionSpacing)
        .frame(width: OnboardingLayout.contentWidth)
        .background(
            WNColor.fillSecondary,
            in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous)
        )
    }
}

/// The header's ✕ or ‹: a clear glass circle, the secondary control Xcode's welcome card closes
/// with, rather than an ink disc. Bordered before macOS 26.
private struct OnboardingCardHeaderButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let exit: OnboardingExitControl

    var body: some View {
        let button = Button(action: exit.action) {
            Image(systemName: exit.symbol)
                .font(.title3)
                .foregroundStyle(isEnabled ? WNColor.textPrimary : WNColor.fillContentDisabled)
                .frame(width: 22, height: 22)
        }
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .help(L10n.string(exit.helpKey))
        .accessibilityLabel(L10n.string(exit.helpKey))

        if #available(macOS 26.0, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

/// The card in a window it does not fill: a signed-out profile's onboarding while another profile
/// is still signed in. Centred on the window's under-page background, with corners and a shadow of its own.
struct OnboardingCardOverlay<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            OnboardingCard { content }
                .clipShape(RoundedRectangle(cornerRadius: OnboardingLayout.cardCornerRadius, style: .continuous))
                .shadow(color: Color(nsColor: .shadowColor).opacity(0.25), radius: 24, y: 8)
                .padding(OnboardingLayout.cardEdgeInset)
        }
    }
}

extension View {
    /// Makes the window this view is in the onboarding card while the view is on screen: no title
    /// bar, toolbar or traffic lights, the system's corners and shadow, movable by its background,
    /// sized to the card and not resizable. The window gets its usual chrome, size and position
    /// back when the view goes away.
    func onboardingCardWindow() -> some View {
        modifier(OnboardingCardWindowStyle())
    }
}

private struct OnboardingCardWindowStyle: ViewModifier {
    @State private var cardSize: CGSize = .zero
    @State private var titlebarInset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                cardSize = $0
            }
            // Under the hidden title bar: the card starts at the window's top edge, with no strip
            // of title bar above it. Pulled up by the title bar's safe area rather than ignoring
            // it, because SwiftUI sizes the window as the content plus that inset, and the window
            // has to come out the card's size.
            .padding(.top, -titlebarInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGFloat.self) {
                $0.safeAreaInsets.top
            } action: {
                titlebarInset = $0
            }
            .toolbar(removing: .title)
            .toolbarVisibility(.hidden, for: .windowToolbar)
            // Hiding the toolbar's items still left its background and hairline drawn over the
            // card's top edge: a white strip across the ✕.
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .background { OnboardingCardWindowAccessor(cardSize: cardSize) }
    }
}

/// Applies and later restores the window's chrome. AppKit, because SwiftUI's plain window style is
/// a whole scene's and this window is the messenger's too once a profile is in.
private struct OnboardingCardWindowAccessor: NSViewRepresentable {
    let cardSize: CGSize

    func makeNSView(context: Context) -> WindowView { WindowView() }

    func updateNSView(_ view: WindowView, context: Context) {
        view.cardSize = cardSize
    }

    static func dismantleNSView(_ view: WindowView, coordinator: ()) {
        view.detach()
    }

    final class WindowView: NSView {
        var cardSize: CGSize = .zero {
            didSet { if cardSize != oldValue { fitWindow() } }
        }
        private var saved: Saved?
        /// The window's frame as the card last set it.
        private var cardFrame = NSRect.zero
        private weak var observedWindow: NSWindow?

        private struct Saved {
            weak var window: NSWindow?
            let frame: NSRect
            let frameAutosaveName: NSWindow.FrameAutosaveName
            let fullScreenBehavior: NSWindow.CollectionBehavior
            let styleMask: NSWindow.StyleMask
            let titlebarAppearsTransparent: Bool
            let titleVisibility: NSWindow.TitleVisibility
            let titlebarSeparatorStyle: NSTitlebarSeparatorStyle
            let isMovableByWindowBackground: Bool
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard observedWindow !== window else { return }
            detach()
            guard let window else { return }
            observedWindow = window
            let center = NotificationCenter.default
            center.addObserver(
                self, selector: #selector(refitIfResized(_:)), name: NSWindow.didResizeNotification, object: window)
            center.addObserver(
                self, selector: #selector(applyWindowStyle(_:)), name: NSWindow.didExitFullScreenNotification,
                object: window)
            applyWindowStyle()
        }

        @objc private func applyWindowStyle(_ notification: Notification? = nil) {
            guard let window, saved == nil, !window.styleMask.contains(.fullScreen) else { return }
            saved = Saved(
                window: window,
                frame: window.frame,
                frameAutosaveName: window.frameAutosaveName,
                fullScreenBehavior: window.collectionBehavior.intersection(Self.fullScreenBehaviors),
                styleMask: window.styleMask,
                titlebarAppearsTransparent: window.titlebarAppearsTransparent,
                titleVisibility: window.titleVisibility,
                titlebarSeparatorStyle: window.titlebarSeparatorStyle,
                isMovableByWindowBackground: window.isMovableByWindowBackground
            )
            // The next launch centres the card in the saved frame, so saving the card's own frame
            // would move it further right every time.
            window.setFrameAutosaveName("")
            window.collectionBehavior = window.collectionBehavior.subtracting(Self.fullScreenBehaviors).union(
                .fullScreenNone)
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.isMovableByWindowBackground = true
            setTrafficLightsHidden(true, in: window)
            fitWindow()
        }

        /// Refits on the next turn of the run loop, never inside the resize that triggered it. When
        /// the card leaves (Create Profile opening the messenger), SwiftUI grows the window to the
        /// messenger's minimum during its layout pass while this view is still attached; refitting
        /// there shrank it back in the same pass, SwiftUI grew it again, and AppKit ended the loop
        /// by terminating the app. Deferred, a card that has gone by then has detached and does
        /// nothing.
        @objc private func refitIfResized(_ notification: Notification? = nil) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.saved != nil, let window = self.window, self.cardSize.width > 0,
                    window.frame.size != self.cardSize
                else { return }
                self.fitWindow()
            }
        }

        /// The window takes the card's size, keeping its centre where it was. The frame is the
        /// card's own size: with a full-size content view the card runs under the hidden title bar,
        /// so no title bar height is added.
        private func fitWindow() {
            guard saved != nil, let window, !window.styleMask.contains(.fullScreen),
                cardSize.width > 0, cardSize.height > 0
            else { return }
            // On every fit: SwiftUI makes the window resizable again when its content's size limits
            // change, and a tiling window manager would then fight the card over its size.
            window.styleMask.remove(.resizable)
            let old = window.frame
            let origin = NSPoint(x: old.midX - cardSize.width / 2, y: old.midY - cardSize.height / 2)
            window.setFrame(NSRect(origin: origin, size: cardSize), display: true, animate: false)
            cardFrame = window.frame
            window.invalidateShadow()
        }

        func detach() {
            if let observedWindow {
                NotificationCenter.default.removeObserver(self, name: nil, object: observedWindow)
            }
            observedWindow = nil
            restore()
        }

        // Only windowed cards opt out of Full Screen. A messenger already in Full Screen stays there.
        private static let fullScreenBehaviors: NSWindow.CollectionBehavior = [
            .fullScreenPrimary, .fullScreenAuxiliary, .fullScreenNone,
        ]

        private func restore() {
            guard let saved, let window = saved.window else { return }
            self.saved = nil
            let frame = messengerFrame(in: window, before: saved.frame)
            // Restore only the two flags the card owns. AppKit owns Full Screen and its transitions.
            let ownedStyle: NSWindow.StyleMask = [.fullSizeContentView, .resizable]
            window.styleMask = window.styleMask.subtracting(ownedStyle).union(saved.styleMask.intersection(ownedStyle))
            window.collectionBehavior = window.collectionBehavior.subtracting(Self.fullScreenBehaviors).union(
                saved.fullScreenBehavior)
            window.titlebarAppearsTransparent = saved.titlebarAppearsTransparent
            window.titleVisibility = saved.titleVisibility
            window.titlebarSeparatorStyle = saved.titlebarSeparatorStyle
            window.isMovableByWindowBackground = saved.isMovableByWindowBackground
            setTrafficLightsHidden(false, in: window)
            window.setFrameAutosaveName(saved.frameAutosaveName)
            if !window.styleMask.contains(.fullScreen) {
                window.setFrame(frame, display: true, animate: false)
            }
            window.invalidateShadow()
        }

        /// The messenger opens at the size and place the window had before the card, or from the card's
        /// top-left corner if the user or a window manager has moved the card and it fits there.
        private func messengerFrame(in window: NSWindow, before old: NSRect) -> NSRect {
            let card = window.frame
            if card.minX == cardFrame.minX, card.maxY == cardFrame.maxY { return old }
            let moved = NSRect(x: card.minX, y: card.maxY - old.height, width: old.width, height: old.height)
            return window.screen?.visibleFrame.contains(moved) == true ? moved : old
        }

        private func setTrafficLightsHidden(_ hidden: Bool, in window: NSWindow) {
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = hidden
            }
        }
    }
}

#Preview("Card") {
    OnboardingCard {
        VStack(spacing: 16) {
            OnboardingCardHeader(exit: .cancel {}, title: "Sign In")
            Text(verbatim: "Pane content")
        }
        .padding(OnboardingLayout.cardEdgeInset)
    }
    .padding(40)
}

#Preview("Card, offline") {
    OnboardingCard {
        VStack(spacing: 16) {
            OnboardingCardHeader(exit: .back {}, title: "Sign In")
            Text(verbatim: "Pane content")
        }
        .padding(OnboardingLayout.cardEdgeInset)
    }
    .environment(\.onboardingCardIsOffline, true)
    .padding(40)
}

#Preview("Over the app") {
    OnboardingCardOverlay {
        VStack(spacing: 16) {
            OnboardingCardHeader(exit: .back {})
            Text(verbatim: "Pane content")
        }
        .padding(OnboardingLayout.cardEdgeInset)
    }
    .frame(width: 940, height: 620)
}
