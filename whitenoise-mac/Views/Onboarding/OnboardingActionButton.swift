//
//  OnboardingActionButton.swift
//  whitenoise-mac
//
//  One onboarding push button, tier and all.
//

import AppKit
import SwiftUI

/// Which tier an onboarding action is.
///
/// A named tier rather than a `ButtonStyle` passed in so onboarding panes pick a semantic role
/// (`.primary` vs `.secondary`) and every call site goes through `onboardingActionTier(_:)`.
enum OnboardingActionTier {
    /// Native prominent glass (macOS 26; `.borderedProminent` before it), in ink. One per pane.
    case primary
    /// Native glass (macOS 26; `.bordered` before it).
    case secondary
    /// A borderless text button in primary ink, as wide as its title: an opt-out under the pane's
    /// full-width primary, so the pair never reads as two equal bars.
    case plain
}

/// An onboarding push button as wide as the action column, at the native height of the pane's control size.
///
/// **One disabled look for both tiers.** A disabled `.borderedProminent` that is the window's
/// default button draws AppKit's light disabled bezel, while one that is not keeps its monochrome
/// tint, dimmed to a dark gray that reads as pressable. So a disabled primary draws as the
/// disabled secondary — the same light bezel whatever its key equivalent.
///
/// **Working is not disabled.** While its action runs, a button keeps its tier, as Apple's filled
/// buttons stay filled while in progress, with the spinner and a dimmed in-flight title on it. It
/// takes no clicks and its action does nothing, so it cannot be pressed twice. That holds even when
/// the caller disables it for that time, as the setup steps disable all their buttons: a disabled
/// prominent bezel fades to light grey in Light, and the ink fill's white title vanished on it.
///
/// **Not key, a primary draws as the secondary**, as `WNPushButtonBody` does: prominent glass
/// fades to a light grey capsule in a window that is not key, and its forced fill-content label
/// (white in Light) vanished on it. It turns ink again as soon as the window is key.
struct OnboardingActionButton: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var appearsActive
    /// Already resolved by the caller, in-flight wording included — `Signing In…` rather than
    /// `Sign In` while the attempt runs.
    let title: String
    var tier: OnboardingActionTier = .primary
    var isLoading = false
    let action: () -> Void

    private var isRepeatedInput: Bool {
        guard let event = NSApp.currentEvent else { return false }
        switch event.type {
        case .keyDown: return event.isARepeat
        case .leftMouseDown, .leftMouseUp: return event.clickCount > 1
        default: return false
        }
    }

    var body: some View {
        let shownTier: OnboardingActionTier = tier == .primary && !appearsActive ? .secondary : tier
        Button {
            // A second click or held key can otherwise trigger the next step under the same button.
            guard !isLoading, !isRepeatedInput else { return }
            action()
        } label: {
            OnboardingActionLabel(
                title: title, isLoading: isLoading, fillsWidth: tier != .plain,
                ink: shownTier.labelInk(isEnabled: isEnabled, isLoading: isLoading))
        }
        // A plain button has no bezel to swap; its label dims instead.
        .onboardingActionTier(isEnabled || isLoading || tier == .plain ? shownTier : .secondary)
        // An assistive press has no mouse or key event. AppKit may still report the last click.
        .accessibilityAction(.default) {
            guard isEnabled, !isLoading else { return }
            action()
        }
        .allowsHitTesting(!isLoading)
        .environment(\.isEnabled, isEnabled || isLoading)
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
        // The biggest glass buttons Apple draws, as on Xcode's welcome card (M-108).
        if #available(macOS 26.0, *), tier != .plain {
            switch tier {
            case .primary: buttonStyle(.glassProminent).tint(WNColor.fillPrimary)
            default: buttonStyle(.glass)
            }
        } else {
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
}

extension OnboardingActionTier {
    /// The label colour a tier names itself, or nil where the style's own is right. Prominent glass
    /// draws a white label whatever its tint, which vanishes on Dark's white ink fill, so the
    /// primary tier names the fill's content colour (black on white, white on black).
    func labelInk(isEnabled: Bool, isLoading: Bool) -> Color? {
        guard self == .primary else { return nil }
        if isLoading { return WNColor.fillContentPrimary }
        if #available(macOS 26.0, *), isEnabled { return WNColor.fillContentPrimary }
        return nil
    }
}
