//
//  OnboardingScaffold.swift
//  whitenoise-mac
//
//  The shape every onboarding pane takes inside the card, so the mark cannot move between them.
//

import SwiftUI

/// An onboarding pane in the card (M-108): the header row (the way out and the pane's title), the
/// hero, the pane's content and its actions, one column down the middle of a card whose height is
/// the pane's.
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
            OnboardingCardHeader(exit: exit, isExitEnabled: isExitEnabled, title: title)
                .padding(.horizontal, OnboardingLayout.cardEdgeInset)

            // Scrolls only once the card is taller than the window can hold (the sign-up pane with
            // its privacy note open, over a short window); the header stays put.
            OnboardingCardScroll {
                VStack(spacing: 0) {
                    hero
                        .padding(.top, OnboardingLayout.cardHeaderToHeroSpacing)

                    VStack(spacing: OnboardingLayout.contentToActionsSpacing) {
                        content
                            .frame(width: OnboardingLayout.contentWidth)

                        VStack(spacing: OnboardingLayout.actionSpacing) {
                            actions
                        }
                        .frame(width: OnboardingLayout.actionWidth)
                    }
                    .padding(.top, maximumHeroToContentSpacing)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, OnboardingLayout.cardBottomInset)
            }
            .onboardingPaneControls()
        }
        .padding(.top, OnboardingLayout.cardEdgeInset)
    }
}

extension View {
    /// The size and shape every onboarding pane's controls take: the biggest capsules (M-108). Set
    /// once on the pane rather than per button, because the tiers and the fields all read them from
    /// the environment, so a button pair or a field over its button cannot disagree. Not around the
    /// header row: its ✕ or ‹ keeps its own size. AppKit draws extra large from macOS 26 and the
    /// large size before it.
    func onboardingPaneControls() -> some View {
        controlSize(.extraLarge)
            .wnButtonShape(.capsule)
    }
}

/// The account-setup step screen's top row: its way back to the setup checklist and the step's
/// position.
///
/// Reserving the height unconditionally is what keeps the hero from jumping when the pane swaps:
/// the scaffold's two `Spacer`s centre the hero in whatever is left below this row, so a row that
/// appeared only on sign-in would shift the hero down by its height on the way in and back up on
/// the way out.
///
/// **The control travels with the column, in the gutter beside it.** Everything else on an
/// onboarding pane — the hero, the fields, the buttons — lives in one `contentWidth` column down
/// the middle, and the way back out belongs to that column too. Pinned to the pane's own margin
/// instead, it drifts further from the thing it belongs to the wider the window gets: on a
/// maximised display it is a lone circle in the top-left corner of an otherwise empty half of the
/// screen, half a metre from the form it goes back from.
///
/// It hangs `OnboardingLayout.headerControlOverhang` outside the column rather than sitting on its
/// leading edge, because flush with the edge it lines up with the Name label under it and joins the
/// form instead of standing beside it. The pane's margin stays on as a floor, for the case where
/// the column and its gutter are wider than the pane has room for.
///
/// An account-setup step screen also centres an `accessory` in the row — where it stands in the
/// setup — so the row carries both the way back and what it goes back to without adding height.
struct OnboardingHeaderRow<Accessory: View>: View {
    let exit: OnboardingExitControl?
    var isExitEnabled = true
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack {
            if let exit {
                Button(action: exit.action) {
                    Image(systemName: exit.symbol)
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 14, height: 14)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.regular)
                .help(L10n.string(exit.helpKey))
                .accessibilityLabel(L10n.string(exit.helpKey))
                .accessibilityIdentifier(exit.accessibilityIdentifier)
                .disabled(!isExitEnabled)
            }

            Spacer(minLength: 0)
        }
        .frame(height: MessagesLayout.circleControlSize)
        .overlay { accessory }
        // The column plus a gutter at each end, then the centring, then the floor — in that order,
        // so a pane too narrow for all three loses width from the gutters rather than from the
        // margin. Centred, a box this much wider than the column puts its leading edge exactly one
        // overhang left of the column's, which is where the control goes.
        .frame(maxWidth: OnboardingLayout.contentWidth + 2 * OnboardingLayout.headerControlOverhang)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, OnboardingLayout.edgePadding)
        // The pane starts at the window's top edge in a `.hiddenTitleBar` window, so this control
        // would otherwise land under the traffic lights — or under the offline band, when one is
        // up. See `WindowTitlebarClearance`.
        .sidebarTitlebarClearance()
    }
}

extension OnboardingHeaderRow where Accessory == EmptyView {
    init(exit: OnboardingExitControl?) {
        self.init(exit: exit) { EmptyView() }
    }
}

/// Where the onboarding card stands (M-108): in the main window's content (`window`: the card is
/// the window, or stands over it for a new profile's setup), or over the signed-in app for Add
/// Profile (`sheet`, the name it kept from the sheet it replaces). The panes are the same in both.
enum OnboardingPresentation {
    case window
    case sheet
}

extension EnvironmentValues {
    @Entry var onboardingPresentation = OnboardingPresentation.window
}

/// A scroll view as tall as its content, and no taller than the card can be: the card gets its
/// content's height, and a card constrained by a short window scrolls instead of clipping.
private struct OnboardingCardScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        OnboardingCardScrollLayout {
            ScrollView {
                content()
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Sizes its one subview to the subview's ideal height, capped at the height offered. A
/// `ScrollView`'s ideal height is its content's.
private struct OnboardingCardScrollLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(
            width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? ideal.width,
            height: proposal.height.map { min($0, ideal.height) } ?? ideal.height
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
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
