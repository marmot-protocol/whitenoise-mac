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
    /// The action column — buttons on the welcome pane, the key field and its CTA on sign-in.
    ///
    /// 360 is the width the sign-in field already used before this pane was rebuilt, and it is
    /// close to a phone's content width, so a button drawn at it has the prototype's proportions
    /// rather than a desktop form's.
    static let contentWidth: CGFloat = 360

    /// The hero, content and actions are separate groups. Keep related fields, notices and
    /// stacked buttons closer together within each group (M-226).
    static let groupSpacing: CGFloat = 24
    static let itemSpacing: CGFloat = 12
    static let contentToActionsSpacing = groupSpacing
    static let actionSpacing = itemSpacing
    static let titledHeroToContentSpacing = groupSpacing

    /// The heading below the compact mark. Welcome and Sign In use a larger title for the app name.
    static let paneHeadingFont: Font = .title2.weight(.semibold)

    /// Between the mark and the title under it, and the title and its secondary line.
    static let heroMarkToTitleSpacing: CGFloat = 16
    static let heroTitleToSubtitleSpacing: CGFloat = 6

    // MARK: - The sign-up pane

    /// The avatar that stands where the mark stands on the other two panes.
    ///
    /// 76: sized when the pane had to fit a 620pt window. The card scrolls now (M-108), so this
    /// is no longer a height budget, only the size the avatar reads well at beside the form.
    static let signUpAvatarSize: CGFloat = 76

    /// Between the avatar controls and the profile form.
    static let signUpHeroToContentSpacing = groupSpacing

    /// Between the avatar and the `Add photo` pill under it. `wn-ios-prototype` uses a bare
    /// `.padding(.top)` — the system's 16 on a phone — and the pill here is the smaller of the
    /// two controls, so it sits a step closer than that.
    static let signUpAvatarToPickerSpacing: CGFloat = 10

    /// The `Add photo` pill's size. `.large`, the CTA's own size, rather than the `.small` it
    /// started at: drawn at 21pt with 12pt type it read as a caption rather than as a control,
    /// where `whitenoise-ios`'s photo button is a full pill.
    static let signUpPhotoPillControlSize: ControlSize = .large

    /// Between one labelled field and the next.
    static let fieldSpacing = itemSpacing

    /// Between the profile fields and their privacy note.
    static let titleToFieldsSpacing = WNInputMetrics.labelSpacing

    /// How many lines the About field shows before it scrolls. Three, the same as the prototype's
    /// `lineLimit(3...6)` floor — a bio is a sentence or two, and every extra line here is a line
    /// the pane has to find inside a 620pt window.
    static let aboutFieldLineLimit = 3

    /// The welcome mark. Sized as a logo above a title, not as the pane's only content: the title
    /// and the line under it now say what the app is, so the mark no longer has to fill the pane.
    /// Also the startup splash's mark, so the splash hands over to Welcome without a size change.
    static let markWidth: CGFloat = 152

    /// The mark above setup and remote signer headings. At 40 pt tall it leaves room for
    /// the signer approval prompt below the checklist.
    static let smallMarkWidth: CGFloat = 52
    static let accountSetupMarkWidth: CGFloat = smallMarkWidth

    /// Between the account-setup hero and the checklist under it.
    static let accountSetupHeroToContentSpacing = groupSpacing

    /// Between the account-setup pane's card and message line.
    static let accountSetupSectionSpacing = itemSpacing

    // MARK: - The onboarding card (M-108)

    /// The window and native onboarding sheets fit each pane within the same bounds (M-230).
    static let cardWidth: CGFloat = 480
    static let minimumCardHeight: CGFloat = 400
    static let cardHeight: CGFloat = 680

    /// Centre the first pane in the saved window, leaving room for the tallest pane below
    /// its header. After a drag, scroll sooner if there's less room below the header.
    static func windowFrame(for size: CGSize, in visible: CGRect?, from old: CGRect, isInitial: Bool) -> CGRect {
        var x = isInitial ? (old.midX - size.width / 2).rounded() : old.minX
        var top = isInitial ? (old.midY + size.height / 2).rounded() : old.maxY
        var limit = cardHeight
        if let visible {
            let room = isInitial ? cardHeight : minimumCardHeight
            // Respect a user dragging the window across the edge between displays.
            if isInitial || old.maxX <= visible.minX || old.minX >= visible.maxX {
                x = max(visible.minX, min(x, visible.maxX - size.width))
            }
            top = min(visible.maxY, max(top, visible.minY + room))
            limit = min(cardHeight, (top - visible.minY).rounded(.down))
        }
        let height = min(size.height, limit)
        return CGRect(x: x, y: top - height, width: size.width, height: height)
    }

    /// The card's corners where it stands over a window rather than being one. As the window or a
    /// sheet, the system draws the corners and the shadow.
    static let cardCornerRadius: CGFloat = 24

    /// From the card's edges to the header row's × or ‹ at the top, and to the content at the
    /// bottom: the inset Xcode's welcome card gives its ✕.
    static let cardEdgeInset: CGFloat = 20

    /// Keep the first item as far from the header as the last action is from the bottom.
    static let cardHeaderToHeroSpacing = cardBottomInset

    /// Under the last action, to the card's bottom edge.
    static let cardBottomInset: CGFloat = 40

    /// The actions' width: the column's, so every field, container and button in onboarding and
    /// Add Profile shares one width (M-108).
    static let actionWidth: CGFloat = contentWidth
}
