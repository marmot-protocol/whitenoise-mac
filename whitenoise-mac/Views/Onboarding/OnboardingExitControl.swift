//
//  OnboardingExitControl.swift
//  whitenoise-mac
//
//  The two different ways off an onboarding pane, and what each one looks like.
//

import Foundation

/// An onboarding pane's way out: what it does, and therefore how it draws.
///
/// The two are not the same gesture, and `wn-ios-prototype` draws them differently for that
/// reason. `AddProfileFlow` pushes `LoginView` and `SignUpView` onto a `NavigationStack`, so those
/// get the nav bar's **back** chevron — the pane behind them is still there. Its root
/// `WelcomeView` gets a **`Cancel`** toolbar item instead, because there is no pane behind it: the
/// gesture leaves the flow altogether and returns to the app the flow was opened from.
///
/// One value rather than a `backAction` plus a style flag, so the symbol and the action cannot
/// disagree about which of the two a pane is offering — the same reason the panes set
/// `controlSize` and `wnButtonShape` once on the pane instead of per button.
enum OnboardingExitControl {
    /// Return to the pane behind this one, within the flow. The prototype's nav-bar back.
    case back(() -> Void)
    /// Leave the flow for the app it was opened from. The prototype's `Cancel` toolbar item.
    case cancel(() -> Void)
    /// Return from an account-setup step's screen to the setup checklist it was opened from. A
    /// back like `.back`, named for where it goes, because the step screen has a checklist behind
    /// it the user may not remember is there.
    case backToSetup(() -> Void)
    /// Leave an account setup that has not finished, signing the profile out: a cancel, named for
    /// what it cancels, since the pane it leaves is not the one the flow started on.
    case cancelSignIn(() -> Void)
    /// Close the window the onboarding card is (M-108): on a first launch there is no app behind
    /// Welcome to cancel back to, so its ✕ closes the window, as Xcode's welcome card does. The app
    /// keeps running; its Dock icon opens the window again.
    case closeWindow(() -> Void)

    var symbol: String {
        switch self {
        case .back, .backToSetup: "chevron.backward"
        case .cancel, .cancelSignIn, .closeWindow: "xmark"
        }
    }

    /// A catalog key, not display text: `GlassCircleCloseButton` localizes `help` itself.
    var helpKey: String {
        switch self {
        case .back: "Back"
        case .cancel: "Cancel"
        case .backToSetup: "Back to Setup"
        case .cancelSignIn: "Cancel Sign-In"
        case .closeWindow: "Close"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .back: "onboarding.back"
        case .cancel: "onboarding.cancel"
        case .backToSetup: "onboarding.account-setup.back"
        case .cancelSignIn: "onboarding.account-setup.cancel"
        case .closeWindow: "onboarding.close"
        }
    }

    /// Whether this leaves the flow altogether, which a sheet's Escape does too.
    var isCancel: Bool {
        switch self {
        case .cancel, .cancelSignIn, .closeWindow: true
        case .back, .backToSetup: false
        }
    }

    var action: () -> Void {
        switch self {
        case .back(let action), .cancel(let action), .backToSetup(let action), .cancelSignIn(let action),
            .closeWindow(let action):
            action
        }
    }
}
