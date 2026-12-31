//
//  OnboardingCard.swift
//  whitenoise-mac
//
//  The card every onboarding pane is drawn in, and the two places it stands (M-108).
//

import AppKit
import SwiftUI

/// The onboarding card (M-108), on the window background.
///
/// It stands in one of two places, and looks the same in both:
/// - **as the window**, when no other profile is signed in (a first launch, or after the last
///   profile signed out): the main window takes the card's size, with no title bar or traffic
///   lights and the system's own corners and shadow, and its ✕ closes the window. See
///   `OnboardingCardWindowStyle`.
/// - **as a native sheet** for Add Profile or Reconnect Signer, with the sheet's own backdrop.
struct OnboardingCard<Content: View>: View {
    @Environment(\.isStandaloneOnboarding) private var isStandalone
    @Environment(\.onboardingWindowHeight) private var windowHeight
    @State private var sheetHeight: CGFloat = 0
    @ViewBuilder var content: Content

    var body: some View {
        let card = OnboardingWindowLayout(windowHeight: isStandalone ? windowHeight : nil) { content }
        Group {
            if isStandalone {
                card
            } else {
                // Fit the visible viewport from the top, even when the sheet or overlay has
                // less room than the pane. Observe the full height inside that constraint so
                // an already-presented sheet can grow or shrink with the next step.
                FittedHeightLayout(maximumHeight: OnboardingLayout.cardHeight) {
                    card
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            sheetHeight = $0
                        }
                }
                .frame(width: OnboardingLayout.cardWidth)
                .background(SheetWindowRefitter(contentHeight: sheetHeight, reduceMotion: true))
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// Ask the whole pane, including its header and insets, how tall it wants to be at the card
/// width. An unspecified height measures the scroll view's document even when the current
/// window is shorter. Only placement gives the scroll view its bounded viewport.
private struct OnboardingWindowLayout: Layout {
    let windowHeight: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = OnboardingLayout.cardWidth
        let ideal = ProposedViewSize(width: width, height: nil)
        var height = OnboardingLayout.minimumCardHeight
        // During a crossfade, give any overlapping panes the same top edge and room for both.
        for pane in subviews {
            height = max(height, pane.sizeThatFits(ideal).height)
        }
        return CGSize(width: width, height: min(height.rounded(.up), OnboardingLayout.cardHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // After a drag the window can shrink while the card still gets its ideal proposal.
        // Constrain only the scroll viewport so the same document can grow again.
        let height = min(bounds.height, windowHeight ?? proposal.height ?? bounds.height)
        let viewport = ProposedViewSize(width: bounds.width, height: height)
        for pane in subviews {
            pane.place(at: bounds.origin, proposal: viewport)
        }
    }
}

/// The card's top row: the pane's way out (✕ on Welcome, ‹ on the panes behind it) at the leading
/// edge, where the window's close button would be, and the pane's title centred on the same line.
/// Offline, the notice goes under the row, never above it: the way out keeps its corner.
struct OnboardingCardHeader: View {
    @Environment(\.onboardingStatusBanner) private var statusBanner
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

            if let statusBanner {
                statusBanner
                    .environment(\.wnNoteFill, WNColor.fillSecondary)
                    .frame(width: OnboardingLayout.contentWidth)
            }
            if isOffline { OfflineNoticeBubble(ground: .card) }

            if let chatLink {
                chatLink
                    .padding(.top, isOffline ? 8 : OnboardingLayout.cardEdgeInset)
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
    /// Only the standalone card sizes the window and lays out status messages in its header.
    @Entry var isStandaloneOnboarding = false

    @Entry fileprivate var onboardingWindowHeight: CGFloat?

    /// The standalone window measures its banner below Close or Back so it cannot cover the mark.
    @Entry var onboardingStatusBanner: BackgroundStatusBanner?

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
    @ViewBuilder
    func onboardingCardWindow(isPresented: Bool = true, isStarting: Bool = false, isCovered: Bool = false) -> some View
    {
        if isPresented {
            modifier(OnboardingCardWindowStyle(isStarting: isStarting, isCovered: isCovered))
        } else {
            self
        }
    }
}

private struct OnboardingCardWindowStyle: ViewModifier {
    let isStarting: Bool
    let isCovered: Bool
    @State private var showsSlowLaunch = false
    @State private var cardSize: CGSize = .zero
    @State private var windowHeight: CGFloat?
    @State private var titlebarInset: CGFloat = 0

    func body(content: Content) -> some View {
        // Keep the chooser's size under Add Profile. After App Lock recreates the shell,
        // start compact instead of measuring the sheet's temporary clear backing.
        let initial = CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.minimumCardHeight)
        let heldSize = isCovered ? (cardSize == .zero ? initial : cardSize) : nil
        // Keep a single host (and saved messenger frame) across changes to the detail pane.
        return ZStack(alignment: .top) { content }
            .environment(\.isStandaloneOnboarding, true)
            .environment(\.onboardingWindowHeight, windowHeight)
            .onGeometryChange(for: CGSize.self) {
                heldSize ?? $0.size
            } action: {
                cardSize = $0
            }
            // A messenger already in Full Screen stays there. Centre the original 680 pt
            // area in that space and keep Back at its top as panes change. In a shorter
            // window the same area stops at the bottom of the window.
            .frame(minHeight: .zero, maxHeight: OnboardingLayout.cardHeight, alignment: .top)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                windowHeight = $0
            }
            // Under the hidden title bar: the card starts at the window's top edge, with no strip
            // of title bar above it. Pulled up by the title bar's safe area rather than ignoring
            // it, because SwiftUI sizes the window as the content plus that inset, and the window
            // has to come out the card's size.
            .padding(.top, -titlebarInset)
            // The scene uses contentMinSize. Don't let a taller pane resize the window from
            // SwiftUI before AppKit can keep its top edge in place.
            .frame(minWidth: .zero, maxWidth: .infinity, minHeight: .zero, maxHeight: .infinity)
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
            .background {
                OnboardingCardWindowAccessor(cardSize: cardSize, isStarting: isStarting && !showsSlowLaunch)
            }
            // Quitting at the profile chooser also leaves no saved account ID. Give the
            // roster a chance to restore Chats, but keep a slow launch visible.
            .task(id: isStarting) {
                guard isStarting else { return }
                do {
                    try await Task.sleep(for: .seconds(1))
                    showsSlowLaunch = true
                } catch {}
            }
    }
}

/// Applies and later restores the window's chrome. AppKit, because SwiftUI's plain window style is
/// a whole scene's and this window is the messenger's too once a profile is in.
private struct OnboardingCardWindowAccessor: NSViewRepresentable {
    let cardSize: CGSize
    let isStarting: Bool

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.isLaunching = isStarting
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {
        view.isLaunching = isStarting
        view.cardSize = cardSize
    }

    static func dismantleNSView(_ view: WindowView, coordinator: ()) {
        view.detach()
    }

    final class WindowView: NSView {
        var isLaunching = false {
            didSet { if oldValue && !isLaunching { scheduleFit() } }
        }
        private var launchAlpha: CGFloat?
        var cardSize: CGSize = .zero {
            didSet { if cardSize != oldValue { scheduleFit() } }
        }
        private var fitScheduled = false
        private var saved: Saved?
        /// Keep the original anchor so changing panes after a drag doesn't erase the move.
        private var initialCardFrame: NSRect?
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
                self, selector: #selector(scheduleFit(_:)), name: NSWindow.didResizeNotification, object: window)
            center.addObserver(
                self, selector: #selector(scheduleFit(_:)), name: NSWindow.didMoveNotification, object: window)
            center.addObserver(
                self, selector: #selector(scheduleFit(_:)), name: NSWindow.didChangeScreenNotification, object: window)
            center.addObserver(
                self, selector: #selector(scheduleFit(_:)), name: NSApplication.didChangeScreenParametersNotification,
                object: nil)
            center.addObserver(
                self, selector: #selector(applyWindowStyle(_:)), name: NSWindow.didExitFullScreenNotification,
                object: window)
            // Hide the restored frame until the roster settles or the slow splash is due.
            if isLaunching && !window.styleMask.contains(.fullScreen) {
                launchAlpha = window.alphaValue
                window.alphaValue = 0
            }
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
            scheduleFit()
        }

        /// Refits on the next turn of the run loop, never inside the resize that triggered it. When
        /// the card leaves (Create Profile opening the messenger), SwiftUI grows the window to the
        /// messenger's minimum during its layout pass while this view is still attached; refitting
        /// there shrank it back in the same pass, SwiftUI grew it again, and AppKit ended the loop
        /// by terminating the app. Deferred, a card that has gone by then has detached and does
        /// nothing.
        @objc private func scheduleFit(_ notification: Notification? = nil) {
            guard !fitScheduled, saved != nil else { return }
            fitScheduled = true
            // Let a background drag finish before constraining the card to its new display.
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.fitScheduled = false
                    self.fitWindow()
                }
            }
        }

        /// The card runs under the hidden title bar, so the frame needs no extra height.
        private func fitWindow() {
            guard let saved, let window else { return }
            // AppKit may finish restoring Full Screen between attachment and this deferred fit.
            if window.styleMask.contains(.fullScreen) {
                revealLaunchWindow(window)
                return
            }
            guard !isLaunching, cardSize.width > 0, cardSize.height > 0 else { return }
            // On every fit: SwiftUI makes the window resizable again when its content's size limits
            // change, and a tiling window manager would then fight the card over its size.
            if window.styleMask.contains(.resizable) { window.styleMask.remove(.resizable) }
            let isInitial = initialCardFrame == nil
            let frame = OnboardingLayout.windowFrame(
                for: cardSize, in: window.screen?.visibleFrame, from: isInitial ? saved.frame : window.frame,
                isInitial: isInitial)
            if frame != window.frame {
                window.setFrame(frame, display: true, animate: false)
                window.invalidateShadow()
            }
            if isInitial { initialCardFrame = window.frame }
            revealLaunchWindow(window)
        }

        private func revealLaunchWindow(_ window: NSWindow) {
            guard let launchAlpha else { return }
            window.alphaValue = launchAlpha
            self.launchAlpha = nil
        }

        func detach() {
            if let observedWindow {
                let center = NotificationCenter.default
                center.removeObserver(self, name: nil, object: observedWindow)
                center.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
            }
            observedWindow = nil
            restore()
            initialCardFrame = nil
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
            revealLaunchWindow(window)
            window.invalidateShadow()
        }

        /// The messenger opens at the size and place the window had before the card, or from the card's
        /// top-left corner if the user or a window manager has moved the card and it fits there.
        private func messengerFrame(in window: NSWindow, before old: NSRect) -> NSRect {
            let card = window.frame
            guard let initialCardFrame else { return old }
            if card.minX == initialCardFrame.minX, card.maxY == initialCardFrame.maxY { return old }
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
