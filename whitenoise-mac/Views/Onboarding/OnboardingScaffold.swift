//
//  OnboardingScaffold.swift
//  whitenoise-mac
//
//  The shape every onboarding pane takes inside the card, so the mark cannot move between them.
//

import SwiftUI

/// An onboarding pane in the card (M-108): the header row (the way out and the pane's title), then
/// the hero, the pane's content and its actions, one column centred in the rest of the fixed-size
/// card.
///
/// **The hero is the one part a pane may replace.** Welcome and Sign In stand the mark over "White
/// Noise" (`OnboardingMarkHero`); the sign-up pane puts the avatar being created in its place — the
/// subject of that screen is the identity, not the app.
///
/// **The way out is the card's**: ✕ on Welcome, ‹ on the panes behind it, in the header row where
/// the window's close button would be (`OnboardingCardHeader`). The same card is the window on a
/// first launch and stands over the app for Add Profile (`OnboardingCard`).
struct OnboardingScaffold<Hero: View, Content: View, Actions: View>: View {
    /// Supplied only by a pane that has somewhere to go. The inner panes pass `.back`; the welcome
    /// pane passes `.cancel` from a running app, or a close of the window when the card is the
    /// window. See `OnboardingExitControl`.
    var exit: OnboardingExitControl?
    /// Off while the pane's own work is running (a sign-in attempt), so the way out cannot pull
    /// the pane away from under it. The control stays visible, dimmed.
    var isExitEnabled = true
    /// The pane's title, centred in the header row beside the way out ("Sign In"). Welcome has
    /// none: its hero is its title.
    var title: String?
    /// Between the hero and the column under it.
    var maximumHeroToContentSpacing: CGFloat = OnboardingLayout.titledHeroToContentSpacing
    /// What the pane is arranged around. Defaults to the mark.
    @ViewBuilder var hero: Hero
    /// Whatever sits between the hero and the actions — the sign-in pane's key field, the sign-up
    /// pane's form. Empty on the welcome pane, which contributes no subview and therefore no
    /// spacing.
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            OnboardingCardHeader(
                exit: exit, isExitEnabled: isExitEnabled, title: title, topInset: OnboardingLayout.cardEdgeInset
            )
            .padding(.horizontal, OnboardingLayout.cardEdgeInset)

            // The header stays put when a tall form or notice needs to scroll.
            OnboardingCardScroll {
                Group {
                    hero
                        .frame(width: OnboardingLayout.contentWidth)
                    content
                        .frame(width: OnboardingLayout.contentWidth)
                }
                .onboardingActions(spacing: maximumHeroToContentSpacing) { actions }
            }
            .onboardingPaneControls()
        }
    }
}

extension View {
    /// Keep the body and actions in one scroll document when a pane is taller than the window.
    func onboardingActions<Actions: View>(
        spacing: CGFloat = OnboardingLayout.groupSpacing,
        @ViewBuilder _ actions: () -> Actions
    ) -> some View {
        OnboardingActionsColumn(spacing: spacing, content: self, actions: actions())
    }

    /// The size and shape every onboarding pane's controls take: the biggest capsules (M-108). Set
    /// once on the pane rather than per button, because the tiers and the fields all read them from
    /// the environment, so a button pair or a field over its button cannot disagree. Not around the
    /// header row: its ✕ or ‹ keeps its own size. Field labels start over the typed text, and note boxes take the
    /// fields' fill: a lighter gray than the card in Dark, a light gray in Light. AppKit draws extra large from macOS 26 and the
    /// large size before it.
    func onboardingPaneControls() -> some View {
        controlSize(.extraLarge)
            .wnButtonShape(.capsule)
            .environment(\.wnInputLabelsAlignToText, true)
            .environment(\.wnNoteFill, WNColor.fillSecondary)
    }
}

private struct OnboardingActionsColumn<Content: View, Actions: View>: View {
    @Environment(\.onboardingViewportHeight) private var viewportHeight
    let spacing: CGFloat
    let content: Content
    let actions: Actions

    var body: some View {
        OnboardingColumnLayout(spacing: spacing, viewportHeight: viewportHeight) {
            content
            AccountSetupActionColumn { actions }
        }
    }
}

/// Only the spare height is flexible. On a full pane the heading, fields and buttons keep
/// their natural heights and the last button scrolls into view with its bottom inset.
private struct OnboardingColumnLayout: Layout {
    let spacing: CGFloat
    /// Only placement reads the viewport. Its last height must never affect the ideal size
    /// the window asks for when a pane shrinks.
    let viewportHeight: CGFloat?
    private var column: ProposedViewSize { ProposedViewSize(width: OnboardingLayout.contentWidth, height: nil) }
    private let inset = OnboardingLayout.cardHeaderToHeroSpacing

    /// The action stack comes after the body. A checklist or message stack can
    /// remain in the hierarchy with no visible rows, so space only groups with height.
    private func layoutBody(_ subviews: Subviews, at origin: CGPoint? = nil) -> CGFloat {
        var height: CGFloat = 0
        for group in subviews.dropLast() {
            let groupHeight = group.sizeThatFits(column).height
            if height > 0 && groupHeight > 0 { height += spacing }
            if let origin {
                group.place(at: CGPoint(x: origin.x, y: origin.y + height), anchor: .top, proposal: column)
            }
            height += groupHeight
        }
        return height
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let footer = subviews.last else { return .zero }
        let body = layoutBody(subviews)
        let actions = footer.sizeThatFits(column).height
        let gap = body > 0 && actions > 0 ? OnboardingLayout.contentToActionsSpacing : 0
        return CGSize(width: OnboardingLayout.contentWidth, height: 2 * inset + body + gap + actions)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let footer = subviews.last else { return }
        // OnboardingCardScroll centres a short document. Its spare space is split evenly
        // above and below the column. A long document already has its full height.
        let spare = max(0, (viewportHeight ?? 0) - bounds.height)
        let bounds = bounds.insetBy(dx: 0, dy: -spare / 2)
        let body = layoutBody(subviews)
        let actions = footer.sizeThatFits(column).height
        let bottom = bounds.maxY - (actions > 0 ? inset : 0)
        // A short message uses the whole viewport when there are no actions. On a tight
        // fit, preserve the same inset below the header as below the last action.
        let offset = max(inset, (bottom - bounds.minY - actions - body) / 2)
        _ = layoutBody(subviews, at: CGPoint(x: bounds.midX, y: bounds.minY + offset))
        footer.place(at: CGPoint(x: bounds.midX, y: bottom), anchor: .bottom, proposal: column)
    }
}

/// Where the onboarding card stands (M-108): in the main window's content (`window`: the card is
/// the window, or stands in it for a new profile's setup), or in the Add Profile sheet over the
/// signed-in app (`sheet`). The panes are the same in both.
enum OnboardingPresentation {
    case window
    case sheet
}

extension EnvironmentValues {
    @Entry var onboardingPresentation = OnboardingPresentation.window
    @Entry var onboardingHeaderIsScrolled = false
    /// How tall `OnboardingCardScroll` is. Nil until it is measured, and outside one.
    @Entry fileprivate var onboardingViewportHeight: CGFloat?
    @Entry var onboardingReservesExit = false
}

/// The card below its header: a pane shorter than that space sits in its middle, and a taller one
/// scrolls instead of clipping. The card's size is fixed (M-108), so the panes do not resize it as
/// they swap. Shared with the setup step screens.
struct OnboardingCardScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var hasScrolled = false
    @State private var viewportHeight: CGFloat?
    private let fadeHeight: CGFloat = 8

    var body: some View {
        ScrollView {
            content()
                .environment(\.onboardingHeaderIsScrolled, hasScrolled)
                .environment(\.onboardingViewportHeight, viewportHeight)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        // Measured here, not with `containerRelativeFrame` in the document: on macOS 26 that leaves
        // out the space the centring adds, so a short pane's buttons stood too high.
        .onGeometryChange(for: CGFloat.self) {
            $0.size.height
        } action: {
            viewportHeight = $0
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            // Keep the title in the document until the heading reaches the fade.
            geometry.contentOffset.y + geometry.contentInsets.top >= OnboardingLayout.cardHeaderToHeroSpacing
                - fadeHeight
        } action: { _, scrolled in
            hasScrolled = scrolled
        }
        .overlay(alignment: .top) {
            if hasScrolled {
                // Keep the fade clear of the Back circle's shadow and the scroll indicator.
                let background = Color(nsColor: .windowBackgroundColor)
                LinearGradient(colors: [background, background.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(width: OnboardingLayout.contentWidth, height: fadeHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

#Preview("Pane") {
    OnboardingCard {
        OnboardingScaffold(exit: .back {}, title: "Sign In") {
            OnboardingMarkHero(title: "White Noise", subtitle: "End-to-end encrypted group messaging.")
        } content: {
            OnboardingMessageLine(message: nil)
        } actions: {
            OnboardingActionButton(title: "Sign In", tier: .primary) {}
        }
    }
    .padding(40)
}
