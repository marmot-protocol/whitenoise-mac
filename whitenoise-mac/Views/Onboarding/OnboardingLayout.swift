//
//  OnboardingLayout.swift
//  whitenoise-mac
//
//  The numbers that make the onboarding pane read like the phone design on a
//  window that can be 2560pt wide. Pure values, so they can be asserted at
//  several window widths without standing a view up.
//

import SwiftUI

/// Metrics for the onboarding pane.
///
/// `wn-ios-prototype`'s `WelcomeView` sizes its mark with
/// `containerRelativeFrame(.horizontal, count: 2, span: 1)` — half the container — and lets its
/// buttons run the full width under `.buttonSizing(.flexible)`. Both are right on a phone and
/// both fall apart in a resizable window: half of a 2560pt window is a 1280pt mark, and a
/// full-width button is a 2496pt slab with two words in the middle of it.
///
/// So the mark is a fixed logo size with a title under it, and the actions sit in a fixed column,
/// which is also what makes the welcome screen's buttons and the sign-in screen's key field line
/// up as one column rather than two widths. Button heights are the native `.large` control's own.
///
/// Not `nonisolated`: `ControlSize` and friends inherit the module's MainActor default. Asserting
/// these values still needs nothing but the main actor.
enum OnboardingLayout {
    /// How far left of the content column the header row's exit control hangs.
    ///
    /// The control belongs *to* the column — it is the way back out of the form, not out of the
    /// window — but it does not belong *in* it. Sitting on the column's leading edge it lines up
    /// with the Name label and the notice's box and reads as the first item of the form; pinned to
    /// the pane's own margin instead, it drifts further from the form the wider the window gets.
    /// So it hangs in the gutter immediately outside the column: clear of the form's left edge, and
    /// still travelling with it when the window is resized.
    ///
    /// One control width plus `actionSpacing`, so the whole circle clears the column with the same
    /// air between them that the pane puts between two stacked buttons.
    static let headerControlOverhang: CGFloat = MessagesLayout.circleControlSize + actionSpacing

    /// The action column — buttons on the welcome pane, the key field and its CTA on sign-in.
    ///
    /// 360 is the width the sign-in field already used before this pane was rebuilt, and it is
    /// close to a phone's content width, so a button drawn at it has the prototype's proportions
    /// rather than a desktop form's.
    static let contentWidth: CGFloat = 360

    /// Between the block above the actions — the sign-in pane's key field, the sign-up pane's form
    /// — and the actions themselves. Wider than `actionSpacing` so a field and the button that
    /// submits it do not read as two members of one stack.
    ///
    /// 16 rather than the 24 it started at. On both panes the thing directly above the button is
    /// `OnboardingMessageLine`, whose empty reserved slot is already 32pt of air; 24 on top of that
    /// put the sign-up pane's Create profile 76pt below the last field it submits, which reads as
    /// the button having come loose from the form rather than as breathing room. 16 still clears
    /// `actionSpacing` by the margin this needs to stay a different kind of gap from the one
    /// between two stacked buttons.
    static let contentToActionsSpacing: CGFloat = 16

    /// Between stacked actions. Flutter's `WnAuthButtonsContainer` puts `Gap(12.h)` between its
    /// two auth buttons; this is that gap.
    static let actionSpacing: CGFloat = 12

    /// Between the mark and the actions below it, and from the actions to the bottom edge. The
    /// prototype gets both from `Spacer()` plus `safeAreaPadding`; a window has no safe area to
    /// pad against, so the pane names them.
    static let edgePadding: CGFloat = 40

    /// The sign-up pane's floor for the same three margins, which is lower because that pane is
    /// the one with a form in it.
    ///
    /// The scaffold spends `3 × edgePadding` — 120pt — on air: above the hero, below it, and
    /// under the actions. On the welcome and sign-in panes that is most of what is on the screen
    /// and it should stay generous. The sign-up pane has an avatar, a public-profile callout, two
    /// labelled fields, a reserved error line and a button, and at a 620pt window it does not fit
    /// with 120pt of margin. Something has to give, and a margin is the only thing here that can:
    /// every other candidate is content — a shorter About field, a one-line error slot, a folded
    /// callout — and shrinking content to make room for a window edge is the wrong way round.
    ///
    /// This is a **floor**, not a fixed inset, so it only bites at the smallest window. The
    /// scaffold's `Spacer`s take back every point of spare height the moment the window has any,
    /// which on a default-sized window is well past `edgePadding` again — so the pane a person
    /// normally sees is unchanged, and the pane at the size a person can drag it to keeps its
    /// button on screen.
    ///
    /// 12 rather than the 16 it started at, and the 4pt is not a saving — it went into
    /// `signUpAvatarSize`. Two of the three margins this floors are the pane's top and bottom, so
    /// the trade is 8pt of air that exists only in a 620pt-tall window against a hero that is
    /// bigger in every window.
    static let signUpEdgePadding: CGFloat = 12

    /// The most air there is between the mark and the column of actions under it.
    ///
    /// A ceiling rather than a fixed gap, because the pane still wants to breathe on a short
    /// window and still wants its actions along the bottom edge. What it does not want is the
    /// gap growing without limit: the scaffold puts a `Spacer` above the mark and another below
    /// it, and two bare `Spacer`s split whatever is left over **evenly** — so on an 800pt-tall
    /// window the mark and the buttons end up 260pt apart, with the mark marooned in the middle
    /// of the pane and the actions stranded at the bottom. The prototype has the same even split
    /// and gets away with it on a phone, where there is a third less height to give away.
    ///
    /// Capping the lower `Spacer` sends the slack upward instead, which pulls the mark down
    /// toward the actions rather than pushing the actions up off the edge they belong on. 96 is
    /// four times `actionSpacing`: far enough that the mark is not sitting on the buttons, close
    /// enough that the two read as one group.
    static let markToActionsMaximumSpacing: CGFloat = 96

    /// Between the welcome and sign-in heroes (mark, title, one line) and the column under them.
    /// Fixed rather than breathing up to `markToActionsMaximumSpacing`: with a title under the mark
    /// the hero and the actions are one stack, centred together in the window.
    static let titledHeroToContentSpacing: CGFloat = 28

    /// The heading under a small mark (Sign In, the account-setup checklist). The welcome pane's
    /// app name, under the large mark, keeps the larger title: it is the app's name, not a pane
    /// heading.
    static let paneHeadingFont: Font = .title2.weight(.semibold)

    /// The sign-up pane's heading over the avatar: the setup profile step's heading style, since
    /// the two stand over the same form.
    static let signUpHeadingFont: Font = .title3.weight(.semibold)

    /// Between the mark and the title under it, and the title and its secondary line.
    static let heroMarkToTitleSpacing: CGFloat = 16
    static let heroTitleToSubtitleSpacing: CGFloat = 6

    // MARK: - The sign-up pane

    /// The avatar that stands where the mark stands on the other two panes.
    ///
    /// **This is the number the window's height floor is spent on, so it is smaller than it looks
    /// like it should be.** The hero is not the avatar alone: it is the avatar, a 10pt gap and the
    /// `Add photo` pill, and the pane below it — two labelled fields one of which is three lines,
    /// a public-profile notice, a reserved error line and a 44pt CTA — has to fit inside
    /// `ContentView`'s 620pt minimum. Measured, not budgeted: at 88 with the pill under it the
    /// pane draws 642pt and pushes its own button off a short window's bottom edge, which is what
    /// `OnboardingTests.theSignUpPaneFitsTheSmallestWindow` fails on.
    ///
    /// 76, up from the 64 this shipped at, and every one of those 12pt was bought rather than
    /// found: 4 off the hero-to-form gap and 8 off `signUpEdgePadding`. The bill is
    /// settled by `theSignUpPaneFitsTheSmallestWindowInEveryLanguage`, not by this comment —
    /// Russian draws the privacy card's summary on four lines, which puts the pane at exactly the
    /// 620pt there is (with the larger `Add photo` pill and the card above the form). There is no
    /// cushion left, so anything added here has to come off one of the two numbers above, and
    /// re-measuring is the only way to know how much.
    static let signUpAvatarSize: CGFloat = 76

    /// Between the sign-up hero and the form under it.
    ///
    /// Fixed, where the other two panes let this gap breathe up to `markToActionsMaximumSpacing`.
    /// Their hero is the app's mark, which is a thing in its own right standing above two buttons;
    /// this one is the face the form immediately under it is describing, and the avatar, the
    /// `Add photo` pill and the notice that says where the photo ends up are one paragraph. Left
    /// to the scaffold's default the pane's spare height opens this gap to around 78pt on an
    /// ordinarily-sized window, which reads as the hero having come loose from the form.
    ///
    /// 20, the setup profile step's gap under the same avatar, and the gap the privacy note keeps
    /// to the Name field below it, so the note sits evenly between the photo control and the form.
    /// It is well above the 10pt between the avatar and its own pill, so the pill still reads as
    /// belonging to the avatar rather than to the box under it.
    static let signUpHeroToContentSpacing: CGFloat = 20

    /// Between the sign-up pane's heading and the avatar under it: the setup profile step's gap
    /// between its heading and the same avatar, so the two screens stack alike.
    static let signUpHeadingToAvatarSpacing: CGFloat = 16

    /// Between the avatar and the `Add photo` pill under it. `wn-ios-prototype` uses a bare
    /// `.padding(.top)` — the system's 16 on a phone — and the pill here is the smaller of the
    /// two controls, so it sits a step closer than that.
    static let signUpAvatarToPickerSpacing: CGFloat = 10

    /// The `Add photo` pill's size. `.large`, the CTA's own size, rather than the `.small` it
    /// started at: drawn at 21pt with 12pt type it read as a caption rather than as a control,
    /// where `whitenoise-ios`'s photo button is a full pill.
    static let signUpPhotoPillControlSize: ControlSize = .large

    /// The pill's label type: one rung above the `medium12` it started at.
    static let signUpPhotoPillTextStyle: WNTextStyle = .medium14

    /// Between a field's label and the field itself. `WNInput`'s, restated under the name the
    /// pane's own spacing reads it by — the error slot below the fields sits at this gap too.
    static let fieldLabelSpacing: CGFloat = WNInputMetrics.labelSpacing

    /// Between one labelled field and the next.
    static let fieldSpacing: CGFloat = 16

    /// Between the sign-up pane's title block and the first field.
    static let titleToFieldsSpacing: CGFloat = 20

    // The field metrics below belong to `WNInput`, which is what the pane's fields are, and are
    // forwarded here rather than restated: this pane has to add a field's height to a sum — see
    // `signUpAvatarSize` and the 620pt window it is measured against — and `OnboardingTests`
    // reads them by these names. One source, two vocabularies.

    /// `OnboardingKeyField`'s inset, so a name field and a key field line their text up.
    static let fieldHorizontalPadding: CGFloat = WNInputMetrics.horizontalPadding
    static let fieldVerticalPadding: CGFloat = WNInputMetrics.verticalPadding

    /// A single-line field's height, the key field's included.
    static let singleLineFieldHeight: CGFloat = WNInputMetrics.singleLineHeight

    /// How tall a field with `lineLimit` lines of `medium14` draws, chrome included.
    static func fieldHeight(forLineLimit lineLimit: Int) -> CGFloat {
        WNInputMetrics.height(forLineLimit: lineLimit)
    }

    /// One line of `medium14`, rounded up.
    static let multilineFieldLineHeight: CGFloat = WNInputMetrics.multilineLineHeight

    /// The corner a multi-line field takes: the radius a `singleLineFieldHeight` capsule has, so
    /// the two fields in the sign-up column share a corner without the taller one becoming a
    /// lozenge. See `WNInput`.
    static let multilineFieldCornerRadius: CGFloat = WNInputMetrics.multilineCornerRadius

    /// How many lines the About field shows before it scrolls. Three, the same as the prototype's
    /// `lineLimit(3...6)` floor — a bio is a sentence or two, and every extra line here is a line
    /// the pane has to find inside a 620pt window.
    static let aboutFieldLineLimit = 3

    /// The welcome mark. Sized as a logo above a title, not as the pane's only content: the title
    /// and the line under it now say what the app is, so the mark no longer has to fill the pane.
    /// Also the startup splash's mark, so the splash hands over to Welcome without a size change.
    static let markWidth: CGFloat = 152

    /// The small mark the sign-in and account-setup panes stand under their heading.
    static let smallMarkWidth: CGFloat = 72

    /// The mark on the account-setup pane. Smaller than the welcome and sign-in panes' mark: that
    /// pane carries a header, the step tracker and a card above its buttons, and all of it has to
    /// fit the 620pt window. Still the same mark in the same place, so moving from Sign In to the
    /// setup reads as the same screen moving on rather than a new one opening.
    static let accountSetupMarkWidth: CGFloat = smallMarkWidth

    /// Between the account-setup hero (the mark over its heading) and the checklist under it,
    /// capped for the same reason as the mark's size: the column under it is tall.
    static let accountSetupHeroToContentSpacing: CGFloat = 24

    /// Between the account-setup pane's card and message line.
    static let accountSetupSectionSpacing: CGFloat = 16

    // MARK: - The onboarding card (M-108)

    /// The card's one size, the same on every pane and in the Add Profile sheet (M-108): portrait,
    /// as Xcode's welcome card is. A pane shorter than the card sits in its middle; a taller one
    /// scrolls inside it.
    static let cardWidth: CGFloat = 480
    static let cardHeight: CGFloat = 680

    /// The card's corners where it stands over a window rather than being one. As the window or a
    /// sheet, the system draws the corners and the shadow.
    static let cardCornerRadius: CGFloat = 24

    /// From the card's edges to the header row's × or ‹ at the top, and to the content at the
    /// bottom: the inset Xcode's welcome card gives its ✕.
    static let cardEdgeInset: CGFloat = 20

    /// Between the header row and the hero under it.
    static let cardHeaderToHeroSpacing: CGFloat = 8

    /// Under the last action, to the card's bottom edge.
    static let cardBottomInset: CGFloat = 40

    /// The actions' width: the column's, so every field, container and button in onboarding and
    /// Add Profile shares one width (M-108).
    static let actionWidth: CGFloat = contentWidth
}
