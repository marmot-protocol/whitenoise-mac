//
//  OnboardingActionButton.swift
//  whitenoise-mac
//
//  One onboarding push button, tier and all.
//

import SwiftUI

/// Which tier an onboarding action is.
///
/// A named tier rather than a `ButtonStyle` passed in so onboarding panes pick a semantic role
/// (`.primary` vs `.secondary`) and every call site goes through `onboardingActionTier(_:)`.
enum OnboardingActionTier {
    /// Native `.borderedProminent` primary. One per pane.
    case primary
    /// Native `.bordered` secondary.
    case secondary
    /// A borderless text button in primary ink, as wide as its title: an opt-out under the pane's
    /// full-width primary ("Not Now"), so the pair never reads as two equal bars.
    case plain
}

/// A full-width onboarding push button, at the native height of the pane's `.large` control size.
///
/// **One disabled look for both tiers.** A disabled `.borderedProminent` that is the window's
/// default button draws AppKit's light disabled bezel, while one that is not keeps its monochrome
/// tint, dimmed to a dark gray that reads as pressable. So a disabled primary draws as the
/// disabled secondary — the same light bezel whatever its key equivalent.
struct OnboardingActionButton: View {
    /// In the Add Profile sheet the button sits in a footer row at the native large size, so it
    /// hugs its title instead of filling the column (M-31).
    @Environment(\.onboardingPresentation) private var presentation
    @Environment(\.isEnabled) private var isEnabled
    /// Already resolved by the caller, in-flight wording included — `Signing In…` rather than
    /// `Sign In` while the attempt runs.
    let title: String
    var tier: OnboardingActionTier = .primary
    var isLoading = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            OnboardingActionLabel(
                title: title, isLoading: isLoading, fillsWidth: presentation == .window && tier != .plain)
        }
        // A plain button has no bezel to swap; its label dims instead.
        .onboardingActionTier(isEnabled || tier == .plain ? tier : .secondary)
    }
}

extension View {
    /// Draws the button in this subtree as `tier`.
    ///
    /// The tier-to-style mapping, and the only copy of it — `OnboardingActionButton` goes through
    /// here too. It is split out for the one onboarding control the component itself cannot build:
    /// the sign-up hero's photo picker, whose press opens a popover rather than running an action
    /// closure, and which is a control that hugs its two words rather than a full-width action.
    @ViewBuilder
    func onboardingActionTier(_ tier: OnboardingActionTier) -> some View {
        switch tier {
        case .primary: wnPrimaryButtonStyle()
        case .secondary: wnSecondaryButtonStyle()
        case .plain:
            buttonStyle(.borderless)
                .tint(WNColor.textPrimary)
                .foregroundStyle(WNColor.textPrimary)
        }
    }
}
