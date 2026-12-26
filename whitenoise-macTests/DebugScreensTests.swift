import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Opens every state of Debug Screens in the app's own main window, and checks that the app got there
/// and shows it where people see it: the onboarding card as the window, a sheet over the chats, a page
/// in Settings. A change to the app's launch or window wiring that Debug Screens hasn't followed shows
/// up here.
@Suite(.serialized) @MainActor struct DebugScreensTests {
    /// Screenshots and issues call a state by its name.
    @Test func everyStateHasItsOwnName() {
        let names = DebugParts.all.flatMap(\.sections).flatMap(\.screens).map(\.name)
        #expect(Set(names).count == names.count)
    }

    /// The tests name the sections they open, a few at a time to stay within their time. A new section that
    /// none of them names would never be opened.
    @Test func everySectionIsOpenedByATest() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let tests = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("DebugScreens") && $0.lastPathComponent.hasSuffix("Tests.swift") }
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        let forgotten = DebugParts.all.flatMap(\.sections).map(\.title).filter { !tests.contains("\"\($0)\"") }
        #expect(forgotten.isEmpty)
    }

    /// Leaving a state lets go of its made-up runtime, with the pictures and films in it.
    @Test func aStateThatWasLeftIsLetGo() async {
        weak var runtime: FakeMarmotRuntime?
        do {
            let app = DebugApp(DebugScenario())
            runtime = app.runtime
            await app.open()
            app.finish()
        }
        #expect(await waitFor { runtime == nil })
    }

    @Test func remoteSignerWaitsForTheLocalizedCheckingLabel() async throws {
        let screen = DebugOnboarding.checkingLink
        let check = try #require(screen.check)
        let app = DebugApp(screen.scenario, language: .spanish)
        await app.open()
        let host = HostedDebugApp(app)
        defer { host.close() }
        try #require(await host.settle { host.hasSettled })
        host.begin()
        let ready = await host.settle { host.shows(in: check.place) && check.isReached(app) }
        #expect(ready)
        #expect(app.showsText(L10n.string("Checking Link…", locale: app.workspace.preferredLocale)))
    }

    @Test func signingInOpensOnTheCard() async {
        await openEveryState(of: ["Onboarding Flow", "Launch", "Welcome", "Sign In", "Remote Signer"])
    }

    @Test func creatingAProfileAndSetupOpenOnTheCard() async {
        await openEveryState(of: ["Create Profile", "Setup", "Setup Profile", "Setup Relays"])
    }

    @Test func laterSetupStepsOpenOnTheCard() async {
        await openEveryState(of: [
            "Setup Message Inbox", "Setup Secure Messaging", "Setup Devices", "Setup Follows", "Setup Recovery",
        ])
    }

    @Test func missingHistoryAndBrokenChatsShowInTheApp() async {
        await openEveryState(of: ["Missing History", "Catching Up", "Broken Chat"])
    }

    @Test func repairsShowInChatInfoAlertsAndSettings() async {
        await openEveryState(of: ["Chat Recovery", "Quarantined Groups"])
    }

    @Test func groupChangeWarnings() async {
        await openEveryState(of: ["Group Changes"])
    }

    @Test func linkingThisMacOpensOverTheChats() async {
        await openEveryState(of: ["Linking Flow", "Link This Mac"])
    }

    @Test func linkRequestsInProgress() async {
        await HostedDebugApp.openEveryState(of: DebugLinking.part, in: ["Device Requests"])
    }

    @Test func linkingResponses() async {
        await HostedDebugApp.openEveryState(of: DebugLinking.part, in: ["Linking This Mac"])
    }

    @Test func approvingADeviceOpensOverTheChats() async {
        await openEveryState(of: ["Approve a Device", "Link Warnings"])
    }

    @Test func linkedDevicesShowInSettings() async {
        await openEveryState(of: ["Devices Settings"])
    }

    @Test func editingDevices() async {
        await HostedDebugApp.openEveryState(of: DebugLinking.part, in: ["Device Details", "Device Repair"])
    }

    @Test func checkingDevices() async {
        await HostedDebugApp.openEveryState(of: DebugLinking.part, in: ["Device Sign-Ins", "Chats on Linked Devices"])
    }

    @Test func linkingNoticesShowInTheApp() async {
        await openEveryState(of: [
            "Sidebar Notices", "Chats After Linking", "Linked Devices in Chat Info", "Unlink and Sign Out",
        ])
    }

    /// Choosing another state lets go of a sign-in that was held. It goes on by itself from there, and
    /// must not leave a listener running behind the next state.
    @Test func leavingAHeldSignInLeavesNothingRunning() async throws {
        let app = DebugApp(try screen(named: "Sign In: signing in").scenario)
        await app.open()
        app.begin()
        await app.runtime.loginGate.waitUntilReached()

        app.finish()

        #expect(await waitFor { !app.workspace.isAuthenticating })
        #expect(app.workspace.notificationTask == nil)
        #expect(app.session.accountScope == nil)
    }

    /// Cancelling sign-in from the relay editor goes back to Welcome, with the profile signed out as
    /// MarmotKit leaves it.
    @Test func cancellingSetupFromARelayStepGoesBackToTheApp() async throws {
        let app = DebugApp(try screen(named: "Setup Relays: editing the list").scenario)
        await app.open()
        let window = HostedDebugApp(app)
        defer { window.close() }
        #expect(await window.settle { window.hasSettled })

        await app.onboarding?.cancel()

        #expect(await window.settle { app.workspace.authenticationMode == .landing })
        #expect(app.runtime.storedAccounts.map(\.signedOut) == [true])
        // Setup reads what is left of it once more before it goes.
        #expect(await window.settle { !OnboardingView.showsAccountSetup(app.onboarding) })
    }

    @Test func recoveringSetupSignsOut() async throws {
        let app = DebugApp(try screen(named: "Setup Recovery: needs recovery").scenario)
        defer { app.finish() }
        await app.open()
        #expect(await waitFor { app.onboarding?.recoveryRequired == true })

        await app.onboarding?.recover(acknowledgeLatestOnlyEvidence: true)

        #expect(await waitFor { app.onboarding?.recoveryRequired == false && app.onboarding?.snapshot == nil })
        #expect(app.runtime.storedAccounts.map(\.signedOut) == [true])
    }

    /// Only the profile being added has a setup to finish, not the one whose chats are open.
    @Test func addingAProfileLeavesTheOpenOnesSetupAlone() async throws {
        let app = DebugApp(try screen(named: "Welcome: adding another profile").scenario)
        defer { app.finish() }
        await app.open()
        app.begin()
        #expect(await waitFor { app.onboarding?.hasReadCheckpoint == true })
        #expect(app.onboarding?.snapshot == nil)
        let presentationID = try #require(app.addProfile.presentationID)

        app.workspace.loginIdentity = DebugFixtures.privateKey
        await app.session.signInForAddProfile(app.addProfile, in: app.workspace, presentationID: presentationID)

        #expect(app.runtime.onboardingState?.accountIdHex == app.workspace.activeAccount?.accountIdHex)
        #expect(app.addProfile.showsNewProfileSetup(in: app.workspace))
        // Nor does it get the open one's chats.
        let added = DebugFixtures.account.label
        let open = DebugFixtures.otherAccount.label
        #expect(try await app.runtime.presentedChatList(accountRef: added, includeArchived: true).rows.isEmpty)
        #expect(try await !app.runtime.presentedChatList(accountRef: open, includeArchived: true).rows.isEmpty)
    }

    @Test func aNameSavedInSetupIsKept() async throws {
        let app = DebugApp(try screen(named: "Setup Profile: no profile found").scenario)
        defer { app.finish() }
        await app.open()
        var profile = DebugFixtures.profile("Maya")
        profile.about = "Sails on weekends."
        let account = DebugFixtures.account
        _ = try await app.runtime.proposeOnboardingProfile(accountRef: account.label, profile: profile)
        let proposal = try #require(app.runtime.onboardingState)

        _ = try await app.runtime.approveOnboardingRepair(accountRef: account.label, revision: proposal.revision)

        #expect(try app.runtime.userProfile(accountIdHex: account.accountIdHex) == profile)
    }

    /// The other profile's requests are its own: answering them there has to end them.
    @Test func decliningAnotherProfilesRequestsEndsThem() async throws {
        let app = DebugApp(try screen(named: "Sidebar Notices: repeated requests for another profile").scenario)
        defer { app.finish() }
        await app.open()
        let requests = app.session.linkRequests
        let watching = Task { await requests.observe(app.runtime, accounts: { app.workspace.signedInAccounts }) }
        defer { watching.cancel() }
        #expect(await waitFor { !requests.pending.isEmpty })

        _ = try await app.runtime.declineDeviceLink(
            accountRef: DebugFixtures.otherAccount.label, promptId: DebugFixtures.promptId)

        // The sidebar reads this, and only looks again when the runtime says something changed.
        #expect(await waitFor { requests.pending.isEmpty })
    }

    @Test func eachProfileHasItsOwnDevices() async throws {
        let app = DebugApp(try screen(named: "Sidebar Notices: repeated requests for another profile").scenario)
        defer { app.finish() }
        await app.open()
        let open = DebugFixtures.account.label
        let before = try await app.runtime.linkedDevices(accountRef: open)

        try await app.runtime.renameLinkedDevice(
            accountRef: DebugFixtures.otherAccount.label, slotIdHex: DebugFixtures.thisSlot, label: "Bob’s Mac")

        #expect(try await app.runtime.linkedDevices(accountRef: open) == before)
        #expect(
            try await app.runtime.linkedDevices(accountRef: DebugFixtures.otherAccount.label).map(\.label)
                == ["Bob’s Mac"])
    }

    @Test func aChatsMissingHistoryCanBeDismissed() async throws {
        let app = DebugApp(try screen(named: "Chat Recovery: missing history").scenario)
        defer { app.finish() }
        await app.open()
        let scope = try #require(app.session.accountScope)
        let safety = scope.safetyModel(groupIdHex: DebugFixtures.groupIdHex)
        await safety.load(canModerate: false)
        #expect(!safety.historyNoticeIds.isEmpty)

        await safety.dismissHistoryNotice()

        #expect(safety.historyNoticeIds.isEmpty)
    }

    @Test func aProfileThatWasntFinishedCanBe() async throws {
        let app = DebugApp(try screen(named: "Create Profile: created, but not finished").scenario)
        defer { app.finish() }
        await app.open()
        app.begin()
        #expect(await waitFor { app.runtime.publishUserProfileError == nil && app.workspace.lastError != nil })

        await app.workspace.completeSignUp()

        #expect(app.workspace.phase == .ready)
        #expect(app.workspace.lastError == nil)
    }

    private func screen(named name: String) throws -> DebugScreen {
        try #require(DebugParts.all.flatMap(\.sections).flatMap(\.screens).first { $0.name == name })
    }

    private func openEveryState(of sections: [String]) async {
        let found = DebugParts.all.flatMap(\.sections).filter { sections.contains($0.title) }
        #expect(found.map(\.title) == sections)
        await HostedDebugApp.openEvery(
            found.flatMap { section in
                section.screens.map { screen in
                    (screen, DebugReadiness.check(for: screen, in: section.title))
                }
            })
    }

}
