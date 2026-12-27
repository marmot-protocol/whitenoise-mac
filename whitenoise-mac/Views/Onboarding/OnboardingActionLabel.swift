//
//  OnboardingActionLabel.swift
//  whitenoise-mac
//
//  The label every onboarding push button wears: full-width, and able to show
//  that it is working without changing height.
//

import SwiftUI

/// A full-width button label that can carry a spinner.
///
/// This is `wn-ios-prototype`'s `OnboardingPrimaryActionLabel` with two deliberate differences,
/// both of which come from the label sitting on a *mac* button:
///
/// 1. **It does not name a content color.** The prototype resolves black or white off
///    `colorScheme` because its label is drawn as an `overlay` over a hidden button, so it is
///    outside the button style and inherits nothing. Here the label is the button's own, and the
///    styles it goes into — `.borderedProminent` for the primary tier, `.bordered` for
///    the raised one — already own their ink and adapt it to the appearance, the accent and the
///    contrast settings. Naming a color here would override all three, so it names one only while
///    working or disabled (see `inkStyle`).
/// 2. **The title stays visible while working**, with the spinner beside it rather than crossed
///    over it. The onboarding actions have in-flight titles (`Creating…`, `Signing In…`), and a
///    button that says what it is doing beats a button that goes blank. It is also the shape the rest of the app's in-flight buttons take — see
///    `PendingInviteActionButtons`.
///
/// The width is `.infinity` so a stack of these fills the action column
/// (`OnboardingLayout.contentWidth`) and every button in it comes out the same width.
struct OnboardingActionLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    /// Already resolved by the caller, in-flight wording included.
    let title: String
    let isLoading: Bool
    /// Off in a footer row, where the button is as wide as its title.
    var fillsWidth = true
    /// A label colour the button's tier names (see `OnboardingActionTier.labelInk(isEnabled:isLoading:)`); nil leaves
    /// the style's own.
    var ink: Color?

    var body: some View {
        HStack(spacing: 8) {
            if isLoading {
                OnboardingActionSpinner(onInk: ink != nil)
                    .transition(.opacity)
            }

            Text(title)
        }
        .foregroundStyle(inkStyle)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
        .animation(reduceMotion ? nil : .smooth(duration: 0.15), value: isLoading)
    }

    /// A working button keeps its tier (see `OnboardingActionButton`): on an ink fill its title is
    /// that ink dimmed, elsewhere the secondary label color. Disabled at rest, the title takes the
    /// app's disabled label color, legible where the system's disabled control text is not: a
    /// disabled primary draws on the secondary bezel (see `OnboardingActionButton`), and a full-ink
    /// title there would make it look like an enabled secondary. Otherwise the style owns the ink,
    /// as above.
    private var inkStyle: AnyShapeStyle {
        if isLoading, let ink {
            AnyShapeStyle(ink.opacity(0.7))
        } else if isLoading {
            AnyShapeStyle(Color(nsColor: .secondaryLabelColor))
        } else if !isEnabled {
            AnyShapeStyle(WNColor.fillContentDisabled)
        } else if let ink {
            AnyShapeStyle(ink)
        } else {
            AnyShapeStyle(.foreground)
        }
    }
}

/// The small spinner in a working label. AppKit draws it for the appearance, dark in Light and
/// light in Dark, which is the fill's own colour on an ink fill (black in Light, white in Dark),
/// so there it is inverted to the fill's content colour.
private struct OnboardingActionSpinner: View {
    let onInk: Bool

    var body: some View {
        if onInk {
            ProgressView().controlSize(.small).colorInvert()
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

#Preview("Enabled, disabled and working") {
    VStack(spacing: OnboardingLayout.actionSpacing) {
        Button {
        } label: {
            OnboardingActionLabel(title: "Sign In", isLoading: false)
        }
        .wnSecondaryButtonStyle()
        Button {
        } label: {
            OnboardingActionLabel(title: "Sign In", isLoading: false)
        }
        .wnSecondaryButtonStyle()
        .disabled(true)
        Button {
        } label: {
            OnboardingActionLabel(title: "Signing In…", isLoading: true)
        }
        .wnSecondaryButtonStyle()
        .disabled(true)
    }
    .controlSize(.large)
    .wnButtonShape(.capsule)
    .frame(width: OnboardingLayout.contentWidth)
    .padding()
}
