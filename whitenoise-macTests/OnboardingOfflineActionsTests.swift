import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Offline, no onboarding pane starts a sign-in or a sign-up, by click or by Return. Each case ends
/// by going back online and repeating the same press, so a press that never reached the button
/// cannot pass for a disabled one.
@Suite(.serialized) @MainActor struct OnboardingOfflineActionsTests {
    private static let account = AccountSummaryFfi(
        label: "Cedar", accountIdHex: String(repeating: "c", count: 64),
        localSigning: true, externalSigning: false, signedOut: false, running: true, unlinked: false)
    private static let bunkerLink =
        "bunker://\(String(repeating: "a", count: 64))?relay=wss%3A%2F%2Frelay.example.com&secret=token"

    private let runtime = FakeMarmotRuntime(accounts: [], createdAccount: account)
    private let workspace: WorkspaceState

    init() async {
        let runtime = runtime
        workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        workspace.isOffline = true
    }

    @Test func welcomeSignInWaitsForTheConnection() async {
        await expectOfflineHold(pressing: .firstEnabledAction) { workspace.authenticationMode == .login }
    }

    @Test func welcomeSignUpWaitsForTheConnection() async {
        await expectOfflineHold(pressing: .returnKey) { workspace.authenticationMode == .signUp }
    }

    @Test func submittingAKeyWaitsForTheConnection() async {
        workspace.showLogin()
        workspace.loginIdentity = "nsec1cedar"
        await expectOfflineHold(pressing: .returnKey) { !runtime.begunOnboardingIdentities.isEmpty }
    }

    @Test func openingTheRemoteSignerWaitsForTheConnection() async {
        workspace.showLogin()
        await expectOfflineHold(pressing: .firstEnabledAction) {
            workspace.authenticationMode == .remoteSigner
        }
    }

    @Test func continuingWithABunkerLinkWaitsForTheConnection() async {
        workspace.showRemoteSigner()
        workspace.remoteSignerSignIn.bunkerLink = Self.bunkerLink
        await expectOfflineHold(pressing: .returnKey) { workspace.remoteSignerSignIn.step != .enterLink }
    }

    @Test func creatingAProfileWaitsForTheConnection() async {
        workspace.showSignUp()
        workspace.signUpDraft.displayName = "Cedar"
        await expectOfflineHold(pressing: .returnKey) { workspace.activeAccount != nil }
    }

    private enum Press {
        /// Clicks down the middle of the card's lower half until one starts something. A snapshot
        /// leaves Liquid Glass out, labels included, so the buttons cannot be found by their text.
        /// Welcome's Sign In is above Sign Up; on the sign-in pane an empty key leaves only the
        /// remote signer to press.
        case firstEnabledAction
        case returnKey
    }

    private func expectOfflineHold(pressing press: Press, starts hasStarted: () -> Bool) async {
        let hosted = HostedViewWindow(
            OnboardingView(model: nil, chatLinkNotice: ChatLinkNoticeViewModel())
                .environment(\.onboardingPresentation, .sheet)
                .environment(\.locale, Locale(identifier: "en"))
                .environment(workspace)
                .environment(SessionState()),
            size: CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)
        )
        defer { hosted.close() }

        #expect(await hosted.steadyDrawing() != nil)
        #expect(await perform(press, in: hosted, until: hasStarted))
        let startedOffline = await hosted.settle(timeout: .milliseconds(500), until: hasStarted)
        #expect(!startedOffline, "the action ran offline")

        workspace.isOffline = false
        #expect(await hosted.steadyDrawing() != nil)
        #expect(await perform(press, in: hosted, until: hasStarted))
        let startedOnline = await hosted.settle(until: hasStarted)
        #expect(startedOnline, "the action did not run once online")
    }

    private func perform(_ press: Press, in hosted: HostedViewWindow, until hasStarted: () -> Bool) async -> Bool {
        switch press {
        case .firstEnabledAction:
            let size = CGSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)
            for y in stride(from: size.height / 2, to: size.height, by: 12) {
                hosted.click(at: CGPoint(x: size.width / 2, y: y))
                if await hosted.settle(timeout: .milliseconds(50), until: hasStarted) { break }
            }
            return true
        case .returnKey:
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: hosted.window.windowNumber,
                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
            else { return false }
            _ = hosted.window.performKeyEquivalent(with: event)
            return true
        }
    }
}
