//
//  OnboardingScaffold.swift
//  whitenoise-mac
//
//  The shape both onboarding panes take, so the mark cannot move between them.
//

import SwiftUI

/// The onboarding pane: mark in the middle, a column of actions along the bottom.
///
/// This is `wn-ios-prototype`'s `WelcomeView` skeleton — `Spacer()`, mark, `Spacer()`, actions —
/// generalised so the sign-in pane can reuse it, with two changes that only a resizable window
/// needs. The `Spacer` under the mark is **capped**, so a tall pane cannot maroon the mark half a
/// screen above the buttons; and the pane's bottom inset is a **flexible** `Spacer` rather than the
/// prototype's `safeAreaPadding(.bottom)`, so the mark-and-actions group stays centred instead of
/// riding the bottom edge. On the phone those are two screens and sign-in is pushed onto a
/// `NavigationStack`, which is why the prototype's sign-in screen has no mark: a push replaces the
/// view, and the nav bar carries the way back.
///
/// A window is not a stack. Swapping one pane for another inside the same window and dropping the
/// mark on the way would read as the window having navigated somewhere else, and it would leave
/// the top two-thirds of a 620pt-tall pane empty. So the mark is part of the scaffold, both panes
/// keep it, and what changes between them is the column underneath — which is also what makes the
/// transition between them a small local one rather than a whole-pane replacement.
///
/// **The hero is the one part of the scaffold a pane may replace.** Welcome and Sign In stand the
/// mark over their title (`OnboardingMarkHero`); the sign-up pane puts the avatar being created in
/// its place, as the prototype's sign-up screen and Flutter's `SignupScreen` do — the subject of
/// that screen is the identity, not the app. Same two `Spacer`s, same action column; only the
/// thing they are arranged around changes.
///
/// **The way out is a window toolbar item**, at the leading navigation placement where a Mac
/// window's Back sits, rather than a control floating over the pane. The Add Profile sheet keeps
/// it as a footer button instead (`OnboardingSheetColumn`).
struct OnboardingScaffold<Hero: View, Content: View, Actions: View>: View {
    /// Supplied only by a pane that has somewhere to go. The inner panes pass `.back`; the welcome
    /// pane passes `.cancel` when the flow was opened from a running app and `nil` when it was
    /// not, which removes the control. See `OnboardingExitControl`.
    var exit: OnboardingExitControl?
    /// Off while the pane's own work is running (a sign-in attempt), so the way out cannot pull
    /// the pane away from under it. The control stays visible, dimmed.
    var isExitEnabled = true
    /// The floor under each of the pane's three margins — above the hero, below it, and under the
    /// actions. Defaults to `OnboardingLayout.edgePadding`; the sign-up pane passes its own, which
    /// is what lets the tallest pane keep its button on screen in the shortest window. See
    /// `OnboardingLayout.signUpEdgePadding`.
    var minimumEdgeSpacing: CGFloat = OnboardingLayout.edgePadding
    /// The most air there may be between the hero and the column under it.
    ///
    /// Defaults to `OnboardingLayout.markToActionsMaximumSpacing`, which is the gap the mark wants
    /// on a pane whose whole content is that mark and two buttons. The sign-up pane passes a much
    /// tighter one, because its hero is not a mark standing on its own: it is the face the form
    /// below it describes, and the two read as one thing only while they are close enough to be
    /// one thing. See `OnboardingLayout.signUpHeroToContentSpacing`.
    var maximumHeroToContentSpacing: CGFloat = OnboardingLayout.markToActionsMaximumSpacing
    /// Whether the pane scrolls once it outgrows the window. Off by default; the sign-up pane turns
    /// it on because its privacy card opens in place, and opened it is taller than the shortest
    /// window. See `OnboardingShortWindowScroll`.
    var scrollsWhenShort = false
    /// What the pane is arranged around. Defaults to the mark.
    @ViewBuilder var hero: Hero
    /// Whatever sits between the hero and the actions — the sign-in pane's key field, the sign-up
    /// pane's form. Empty on the welcome pane, which contributes no subview and therefore no
    /// spacing.
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    @Environment(\.onboardingPresentation) private var presentation

    var body: some View {
        if presentation == .sheet {
            OnboardingSheetColumn(
                exit: exit,
                isExitEnabled: isExitEnabled,
                // The mark is the window's centrepiece, not part of the form; a sheet drops it. A
                // pane's own hero (the sign-up avatar) is content and stays.
                showsHero: Hero.self != OnboardingMarkHero.self,
                hero: hero,
                content: content,
                actions: actions
            )
            .onboardingPaneControls()
        } else {
            OnboardingShortWindowScroll(isEnabled: scrollsWhenShort) {
                VStack(spacing: 0) {
                    Spacer(minLength: minimumEdgeSpacing)

                    hero

                    // Capped, unlike the `Spacer` above the hero, so the pane's spare height collects at
                    // the top instead of being split evenly across the hero. See
                    // `maximumHeroToContentSpacing`.
                    //
                    // The floor yields to the ceiling rather than fighting it: a pane that wants this gap
                    // held tighter than its own margins — the sign-up pane does — would otherwise clamp a
                    // `minLength` above `maxHeight`, and the two would disagree about a gap neither is
                    // wrong about.
                    Spacer(minLength: min(minimumEdgeSpacing, maximumHeroToContentSpacing))
                        .frame(maxHeight: maximumHeroToContentSpacing)

                    VStack(spacing: OnboardingLayout.contentToActionsSpacing) {
                        content

                        VStack(spacing: OnboardingLayout.actionSpacing) {
                            actions
                        }
                    }
                    .frame(width: OnboardingLayout.contentWidth)

                    // Flexible, and the twin of the `Spacer` above the hero rather than a fixed inset.
                    // A fixed one made every point of spare height land *above* the hero, so a tall
                    // window pushed the whole group onto the bottom edge; two flexible ends split it and
                    // the group sits centred with real air under the buttons. `minimumEdgeSpacing`
                    // is the floor, for the short window where there is nothing to split.
                    Spacer(minLength: minimumEdgeSpacing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                // Native window reading surface (F02): adapts automatically in Light and Dark mode.
                Color(nsColor: .windowBackgroundColor)
                    .ignoresSafeArea()
            }
            // Inside the toolbar, not around it: the window's toolbar item inherits whatever wraps
            // `.toolbar`, and a large size there draws its Back as a tall lozenge instead of the
            // native round toolbar button.
            .onboardingPaneControls()
            .toolbar {
                if let exit {
                    ToolbarItem(placement: .navigation) {
                        // Identified by its enabled state: the window's toolbar does not always
                        // redraw an item whose `disabled` alone changed, so Back stayed drawn
                        // disabled after a failed sign-in while ⌘[ already worked again.
                        OnboardingToolbarExitButton(exit: exit, isEnabled: isExitEnabled)
                            .id(isExitEnabled)
                    }
                }
            }
        }
    }
}

/// The full-window pane's way out, as the window's leading navigation toolbar item: a Back chevron
/// (⌘[ as well as the pane's Escape) or, on Welcome opened from a running app, Cancel.
struct OnboardingToolbarExitButton: View {
    let exit: OnboardingExitControl
    var isEnabled = true

    var body: some View {
        Button(action: exit.action) {
            Label(L10n.string(exit.helpKey), systemImage: exit.symbol)
        }
        .help(L10n.string(exit.helpKey))
        .keyboardShortcut(exit.isCancel ? nil : KeyboardShortcut("[", modifiers: .command))
        .accessibilityIdentifier(exit.accessibilityIdentifier)
        .disabled(!isEnabled)
    }
}

extension View {
    /// The size and shape every onboarding pane's controls take: large capsules. Set once on the
    /// pane rather than per button, because the tiers and the fields all read them from the
    /// environment, so a button pair or a field over its button cannot disagree.
    ///
    /// Applied to the pane's content, beneath any `.toolbar` the pane declares, never around it:
    /// a toolbar item inherits the environment of the view its `.toolbar` is attached to, so a pane
    /// that set these outside would hand them to the window's navigation item too.
    func onboardingPaneControls() -> some View {
        controlSize(.large)
            .wnButtonShape(.capsule)
    }
}

#Preview("Toolbar exit") {
    Color.clear
        .frame(width: 400, height: 200)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                OnboardingToolbarExitButton(exit: .back {})
            }
        }
}

/// The account-setup step screen's top row: its way back to the setup checklist and the step's
/// position. The full-window onboarding panes put their way out in the window toolbar instead (see
/// `OnboardingToolbarExitButton`).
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

/// Where the onboarding panes are drawn: filling the window, for a first profile, or as the Add
/// Profile sheet over a signed-in workspace (M-13, M-14).
enum OnboardingPresentation {
    case window
    case sheet
}

extension EnvironmentValues {
    @Entry var onboardingPresentation = OnboardingPresentation.window
}

/// An onboarding pane as the Add Profile sheet (M-31): one content-sized column under a title, and
/// the pane's way out followed by its actions in a trailing footer of large capsules. The pane's
/// controls, their order, enabled states and actions are the same as in the window.
struct OnboardingSheetColumn<Hero: View, Content: View, Actions: View>: View {
    let exit: OnboardingExitControl?
    var isExitEnabled = true
    let showsHero: Bool
    let hero: Hero
    let content: Content
    let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.string("Add Profile"))
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding([.horizontal, .top], 20)

            // The form scrolls once the sheet is shorter than it (the sign-up pane with its privacy
            // note open, on a short screen), as `OnboardingShortWindowScroll` does in the window;
            // the title and the footer stay put.
            OnboardingSheetScroll {
                VStack(alignment: .leading, spacing: 16) {
                    if showsHero {
                        hero
                            .frame(maxWidth: .infinity)
                    }

                    content
                }
                .frame(width: OnboardingLayout.contentWidth, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 16)
                // Room inside the scroll view for the focus halo of the last field (About on the
                // sign-up pane), which the scroll view would otherwise cut flat. The footer gives
                // the same points back, so the sheet keeps its height and spacing.
                .padding(.bottom, Self.bottomFocusInset)
            }

            HStack {
                Spacer(minLength: 0)

                if let exit {
                    OnboardingSheetExitButton(exit: exit)
                        .disabled(!isExitEnabled)
                }

                actions
            }
            .controlSize(.large)
            .wnButtonShape(.capsule)
            .padding(.horizontal, 20)
            .padding(.top, 12 - Self.bottomFocusInset)
            .padding(.bottom, 12)
        }
    }

    /// Wider than the focus halo drawn outside a field's edge. Computed: a generic type cannot
    /// hold a static stored property.
    private static var bottomFocusInset: CGFloat { 6 }
}

/// A scroll view as tall as its content, and no taller than the sheet can be: a fitted sheet gets
/// the content's height, and a constrained one scrolls the content instead of clipping the footer.
private struct OnboardingSheetScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        OnboardingSheetScrollLayout {
            ScrollView {
                content()
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Sizes its one subview to the subview's ideal height, capped at the height offered. A
/// `ScrollView`'s ideal height is its content's.
private struct OnboardingSheetScrollLayout: Layout {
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

/// The pane's way out as a footer button: `Cancel` on the welcome pane, which is also the sheet's
/// Escape, and `Back` on the panes behind it, whose Escape stays with the pane's own exit command.
private struct OnboardingSheetExitButton: View {
    let exit: OnboardingExitControl

    var body: some View {
        Button(L10n.string(exit.helpKey), action: exit.action)
            .wnSecondaryButtonStyle()
            .keyboardShortcut(exit.isCancel ? .cancelAction : nil)
            .accessibilityIdentifier(exit.accessibilityIdentifier)
    }
}

/// The part of an onboarding pane under its header row, scrolling once it is taller than the
/// window when `isEnabled`.
///
/// The column inside is laid out against the visible height — `minHeight` is the viewport — so
/// while it fits, its `Spacer`s split the spare height exactly as an unscrolled pane does and
/// nothing about the pane changes. Past that it scrolls, from the top, and the scroll position is
/// left where it is when the column grows: the sign-up privacy card sits at the top of the form,
/// so opening it keeps it in view and pushes `Create profile` down to where a scroll reaches it.
///
/// A `GeometryReader` rather than a measured `@State` height: it hands the viewport to the column
/// on the first layout pass, where a height captured by `onGeometryChange` would be 0 for one
/// frame and lay the column out top-aligned before snapping it into place. Nothing newer offers a
/// *minimum* height relative to the container — `containerRelativeFrame` fixes the height, which
/// would compress a column that needs to scroll.
struct OnboardingShortWindowScroll<Content: View>: View {
    let isEnabled: Bool
    let content: Content

    init(isEnabled: Bool, @ViewBuilder content: () -> Content) {
        self.isEnabled = isEnabled
        self.content = content()
    }

    var body: some View {
        if isEnabled {
            GeometryReader { viewport in
                ScrollView {
                    content
                        .frame(maxWidth: .infinity, minHeight: viewport.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        } else {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

#Preview("Short window") {
    OnboardingShortWindowScroll(isEnabled: true) {
        VStack {
            Spacer(minLength: 12)
            ProfilePrivacyNote(isExpanded: true)
                .frame(width: OnboardingLayout.contentWidth)
            Spacer(minLength: 12)
        }
    }
    .frame(width: 400, height: 160)
}

#Preview("Sheet") {
    OnboardingSheetColumn(
        exit: .cancel {},
        showsHero: false,
        hero: EmptyView(),
        content: OnboardingMessageLine(message: nil),
        actions: Group {
            OnboardingActionButton(title: "Sign In", tier: .secondary) {}
            OnboardingActionButton(title: "Sign Up", tier: .primary) {}
        }
    )
    .environment(\.onboardingPresentation, .sheet)
}

#Preview("Sheet exit button") {
    HStack {
        OnboardingSheetExitButton(exit: .cancel {})
        OnboardingSheetExitButton(exit: .back {})
    }
    .controlSize(.large)
    .wnButtonShape(.capsule)
    .padding()
}
