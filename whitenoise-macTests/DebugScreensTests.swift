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
    /// Where a state shows.
    private enum Place {
        /// The window is the onboarding card.
        case card
        /// The card, with an alert on it.
        case cardWithAlert
        /// The app's main window, with nothing over it.
        case window
        /// A sheet or an alert over the main window.
        case sheet
        /// The Settings window.
        case settings
    }

    private static func place(of screen: DebugScreen, in section: String) -> Place {
        switch screen.name {
        case "Welcome: adding another profile", "Setup: loading", "Setup: couldn’t be read",
            "Group Changes: chat may be out of date",
            "Group Changes: chat may be out of date, inviting", "Group Changes: last change not delivered":
            .sheet
        case "Sign In: this Mac was removed", "Remote Signer: this Mac was removed":
            .cardWithAlert
        case "Welcome: choose a profile":
            .window
        case "Unlink and Sign Out: deleting a profile with other devices":
            .settings
        default:
            switch section {
            case "Unlink and Sign Out": .cardWithAlert
            case "Devices Settings", "Quarantined Groups": .settings
            case "Onboarding Flow", "Welcome", "Sign In", "Remote Signer", "Create Profile", "Setup",
                "Setup Profile", "Setup Relays", "Setup Message Inbox", "Setup Secure Messaging", "Setup Devices",
                "Setup Follows", "Setup Recovery":
                .card
            case "Linking Flow", "Link This Mac", "Approve a Device", "Link Warnings": .sheet
            default: .window
            }
        }
    }

    /// Screenshots and issues call a state by its name.
    @Test func everyStateHasItsOwnName() {
        let names = DebugParts.all.flatMap(\.sections).flatMap(\.screens).map(\.name)
        #expect(Set(names).count == names.count)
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
        await openEveryState(of: ["Chat Recovery", "Group Changes", "Quarantined Groups"])
    }

    @Test func linkingThisMacOpensOverTheChats() async {
        await openEveryState(of: ["Linking Flow", "Link This Mac"])
    }

    @Test func approvingADeviceOpensOverTheChats() async {
        await openEveryState(of: ["Approve a Device", "Link Warnings"])
    }

    @Test func linkedDevicesShowInSettings() async {
        await openEveryState(of: ["Devices Settings"])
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

    /// The relay editor is shown by itself, so the app has to take over once its sign-in is cancelled. It
    /// goes back to Welcome, with the profile signed out as MarmotKit leaves it.
    @Test func cancellingSetupFromARelayStepGoesBackToTheApp() async throws {
        let app = DebugApp(try screen(named: "Setup Relays: editing the list").scenario)
        await app.open()
        let window = HostedDebugApp(app)
        defer { window.close() }
        #expect(await window.settle { window.hasSettled })
        #expect(app.content == .standIn)

        await app.onboarding?.cancel()

        #expect(await window.settle { app.content == .app })
        #expect(app.runtime.storedAccounts.map(\.signedOut) == [true])
        #expect(!OnboardingView.showsAccountSetup(app.onboarding))
        #expect(app.workspace.authenticationMode == .landing)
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

    /// Several at a time: most of each is waiting for the app to settle.
    private func openEveryState(of sections: [String]) async {
        let found = DebugParts.all.flatMap(\.sections).filter { sections.contains($0.title) }
        #expect(found.map(\.title) == sections)
        var waiting = found.flatMap { section in section.screens.map { ($0, section.title) } }[...]
        await withTaskGroup(of: Void.self) { group in
            func openNext() {
                guard let (screen, section) = waiting.popFirst() else { return }
                group.addTask { @MainActor in await open(screen, in: section) }
            }
            for _ in 0..<6 { openNext() }
            while await group.next() != nil { openNext() }
        }
    }

    private func open(_ screen: DebugScreen, in section: String) async {
        let place = Self.place(of: screen, in: section)
        let app = DebugApp(screen.scenario)
        await app.open()
        let window = HostedDebugApp(app)
        defer { window.close() }
        guard await window.settle(until: { window.hasSettled }) else {
            Issue.record("\(screen.name) never appeared")
            return
        }
        if let page = screen.scenario.settingsPage { window.openSettings(at: page) }
        app.begin()
        var isInPlace = false
        var isReached = false
        // Both at once, and for a while: a state the app only passes through isn't one to look at.
        var steadyLooks = 0
        let stays = await window.settle {
            let isCard = window.main.frame.size == HostedDebugApp.cardSize
            let showsSheet = window.main.attachedSheet != nil
            isInPlace =
                switch place {
                case .card: isCard && !showsSheet
                case .cardWithAlert: isCard && showsSheet
                case .window: !isCard && !showsSheet
                case .sheet: !isCard && showsSheet
                case .settings: !isCard && !showsSheet && app.settings.isPresented && window.settingsHasAppeared
                }
            isReached = Self.isReached(screen, in: section, by: app)
            steadyLooks = isInPlace && isReached ? steadyLooks + 1 : 0
            return steadyLooks >= 10
        }
        #expect(stays, "\(screen.name): shown as \(place): \(isInPlace), app in that state: \(isReached)")
    }

    /// Whether the app itself is in the state, which the right window alone doesn't tell.
    private static func isReached(_ screen: DebugScreen, in section: String, by app: DebugApp) -> Bool {
        switch section {
        case "Onboarding Flow", "Launch", "Welcome", "Sign In", "Remote Signer", "Create Profile":
            hasReachedSignIn(screen.title, in: section, app)
        case "Setup", "Setup Profile", "Setup Relays", "Setup Message Inbox", "Setup Secure Messaging",
            "Setup Devices", "Setup Follows", "Setup Recovery":
            hasReachedSetup(screen.title, in: section, app)
        case "Missing History", "Catching Up", "Broken Chat", "Chat Recovery", "Group Changes", "Quarantined Groups":
            hasReachedRecovery(screen.title, in: section, app)
        case "Linking Flow", "Link This Mac", "Approve a Device", "Link Warnings", "Devices Settings",
            "Sidebar Notices", "Chats After Linking", "Linked Devices in Chat Info", "Unlink and Sign Out":
            hasReachedLinking(screen.title, in: section, app)
        // A new section needs a check here.
        default: false
        }
    }

    private static func hasReachedSignIn(_ title: String, in section: String, _ app: DebugApp) -> Bool {
        let workspace = app.workspace
        let signer = workspace.remoteSignerSignIn
        guard workspace.isOffline == (title == "offline") else { return false }
        switch (section, title) {
        case ("Launch", "starting"):
            return workspace.phase == .bootstrapping
        case ("Launch", _):
            if case .failed = workspace.phase { return true }
            return false
        case ("Welcome", "adding another profile"):
            return app.addProfile.isPresented(in: workspace)
        case (_, "this Mac was removed"):
            return app.session.deviceUnlinks.notice != nil
        case ("Welcome", "choose a profile"):
            return workspace.phase == .ready && workspace.activeAccount == nil && workspace.signedInAccounts.count == 2
        case ("Welcome", "with an error"):
            return workspace.authenticationMode == .landing && workspace.lastError != nil
        case ("Onboarding Flow", _), ("Welcome", _):
            return workspace.authenticationMode == .landing
        case (_, "signing in"), (_, "creating"):
            return workspace.isAuthenticating
        case ("Sign In", "couldn’t sign in"), ("Create Profile", "couldn’t create"):
            return !workspace.isAuthenticating && workspace.lastError != nil
        case ("Create Profile", "created, but not finished"):
            return workspace.authenticationMode == .signUp && workspace.lastError != nil
                && workspace.signUpCreatedAccountRef != nil
                && workspace.signUpCreatedAccountRef == workspace.activeAccount?.accountRef
        case ("Sign In", _):
            let typed = workspace.loginIdentity
            let key = LoginIdentityDraft(typed)
            let isLink = BunkerLinkDraft.looksLikeBunkerLink(typed)
            guard workspace.authenticationMode == .login else { return false }
            return switch title {
            case "empty": key == .empty
            case "wrong key": key == .invalid && !isLink
            case "signer link pasted": isLink && BunkerLinkDraft(typed).isSubmittable
            case "wrong signer link": isLink && BunkerLinkDraft(typed) == .invalid
            default: key == .valid
            }
        case ("Create Profile", _):
            return workspace.authenticationMode == .signUp
                && workspace.signUpDraft.isSubmittable == (title != "empty")
                && (workspace.signUpDraft.image != nil) == (title == "with a photo")
                && workspace.isUploadingProfileImage == (title == "preparing the photo")
        case (_, "link refused"):
            return signer.entryError != nil
        case (_, "permissions"):
            if case .reviewPermissions = signer.step { return true }
            return false
        case (_, "connecting"):
            return signer.step == .connecting
        case (_, "approve in the browser"):
            return signer.authChallenge != nil && !signer.hasAcknowledgedAuth
        case (_, "approved, waiting"):
            return signer.step == .connecting && signer.hasAcknowledgedAuth
        case (_, "finishing sign-in"):
            return signer.step == .adopting
        case (_, let title) where title.hasPrefix("failed, "):
            if case .failed = signer.step { return true }
            return false
        default:
            guard workspace.authenticationMode == .remoteSigner, signer.step == .enterLink else { return false }
            return switch title {
            case "empty": signer.draft == .empty
            case "wrong link": signer.draft == .invalid
            case "private key, not a link": signer.draft == .privateKeyInstead
            default: signer.draft.isSubmittable
            }
        }
    }

    private static let setupSteps: [String: OnboardingStepFfi] = [
        "Setup Profile": .profile, "Setup Relays": .relays, "Setup Message Inbox": .inboxRelays,
        "Setup Secure Messaging": .keyPackage, "Setup Devices": .singleDevice, "Setup Follows": .follows,
    ]

    private static func hasReachedSetup(_ title: String, in section: String, _ app: DebugApp) -> Bool {
        guard let setup = app.onboarding else { return false }
        if (section, title) == ("Setup", "loading") {
            // The other profile's setup is still there while the new one's is being read.
            return app.addProfile.showsNewProfileSetup(in: app.workspace)
                && app.session.accountScope?.account.id != app.workspace.activeAccountId
        }
        if (section, title) == ("Setup", "couldn’t be read") {
            return app.addProfile.showsNewProfileSetup(in: app.workspace) && setup.error != nil
                && !setup.hasReadCheckpoint
        }
        let isChecking = title.hasPrefix("checking ") || title == "step skipped"
        let isBusy = isChecking || title == "preparing" || title == "approve in the browser"
        // Pressed on that step's own screen.
        let openStep = title == "reconnecting the signer" ? .keyPackage : setupSteps[section]
        guard let snapshot = setup.snapshot, setup.isBusy == isBusy,
            isChecking
                ? snapshot.steps.contains(where: { $0.status == .checking }) : snapshot == app.runtime.onboardingState,
            setup.recoveryRequired == (section == "Setup Recovery"),
            snapshot.cancellationPending == (title == "closing sign-in"),
            (setup.error != nil) == (title == "check failed"), setup.reviewingStep == openStep
        else { return false }
        return switch title {
        case "reconnecting the signer": setup.reconnectingStep != nil
        case "approve in the browser": setup.signerAuthChallenge != nil
        case "ready to chat": setup.isDurablyReady
        default: !setup.isDurablyReady
        }
    }

    private static func hasReachedRecovery(_ title: String, in section: String, _ app: DebugApp) -> Bool {
        guard let scope = app.session.accountScope else { return false }
        let runtime = app.runtime
        let groupIdHex = DebugFixtures.groupIdHex
        switch section {
        case "Missing History":
            let notices = scope.historyNotices
            return !notices.notices.isEmpty && notices.notices.count == runtime.historyNoticeRecords.count
                && (title != "couldn’t dismiss" || notices.error != nil)
        case "Catching Up":
            return title.contains("header")
                ? scope.recoveryStatus.isCatchingUp(groupIdHex: groupIdHex) : scope.recoveryStatus.isCatchingUp
        case "Broken Chat":
            let messages = app.workspace.pendingOutgoingTextMessagesByConversation.values.joined()
            let chat = scope.selectedConversationModel
            return switch title {
            case "message not delivered": messages.contains { $0.state == .failed }
            case "needs to be rejoined", "too far behind to send": !messages.isEmpty && chat?.actionFailure != nil
            case "couldn’t dismiss":
                chat?.reinitSuccessorStatus == .notReceived && chat?.dismissReinitNoticeFailure != nil
            default: chat?.reinitSuccessorStatus != nil
            }
        case "Chat Recovery":
            let safety = scope.safetyModel(groupIdHex: groupIdHex)
            return app.workspace.wantsChatInfoPane
                && (title == "couldn’t load"
                    ? safety.error != nil : safety.recovery == runtime.groupRecoveryStatuses[groupIdHex])
        case "Group Changes":
            return title.hasPrefix("dropped, ") || title.hasPrefix("undone, ")
                ? scope.refusedIntents.notice != nil : scope.groupChangeAdvisory.prompt != nil
        default:
            let quarantined = scope.settingsModel.quarantinedGroups
            guard app.settings.page == .quarantinedGroups else { return false }
            return switch title {
            case "couldn’t load": quarantined.error != nil
            case "retry failed": quarantined.recoveryError != nil
            default: quarantined.hasReadGroups && quarantined.groups == runtime.quarantinedGroupRecords
            }
        }
    }

    private static func hasReachedLinking(_ title: String, in section: String, _ app: DebugApp) -> Bool {
        if section == "Unlink and Sign Out", title != "deleting a profile with other devices" {
            return app.session.wipeReportToShow != nil || app.session.deviceUnlinks.notice != nil
        }
        guard let scope = app.session.accountScope else { return false }
        let linking = scope.deviceLinking
        if section == "Unlink and Sign Out" {
            return app.settings.page == .deleteProfile && !linking.otherDevices.isEmpty
        }
        let reported = app.runtime.deviceLinking
        let isUpToDate = linking.snapshot == reported.snapshot && linking.devices == reported.devices
        switch (section, title) {
        case ("Linking Flow", "link this Mac"), ("Link This Mac", "offer"),
            ("Link This Mac", "offer with a security note"):
            return linking.presentedSheet == .linkSuggestion
        case ("Linking Flow", _):
            // The other device asks by itself, a moment later.
            return linking.presentedSheet == .addNewDevice
                || linking.presentedSheet == .prompt(id: DebugFixtures.promptId)
        case ("Approve a Device", "how to start"):
            return linking.presentedSheet == .addNewDevice
        case ("Link This Mac", "couldn’t start"), ("Link This Mac", "couldn’t confirm match"):
            return linking.actionError != nil
        case ("Devices Settings", "button failed"):
            return app.settings.page == .devices && linking.actionError != nil && isUpToDate
        case ("Devices Settings", "chats that can’t sync yet"):
            return app.settings.page == .devices && linking.closedChats.hasClosedChats && isUpToDate
        case ("Devices Settings", "sign-in kept out of alerts"):
            return app.settings.page == .devices && linking.isSignInIgnored(DebugFixtures.unknownSlot) && isUpToDate
        case ("Devices Settings", "started fresh"):
            return app.settings.page == .devices && linking.startedFresh && isUpToDate
        case ("Devices Settings", "approved device still joining"):
            return app.settings.page == .devices && linking.approvedLinkStillJoining
        case ("Devices Settings", "reset done"):
            return linking.resetOutcome == .succeeded
        case ("Devices Settings", "reset has to wait"):
            return linking.resetOutcome == .busy
        case ("Devices Settings", "reset half done"), ("Devices Settings", "reset failed"):
            guard case .unclear = linking.resetOutcome else { return false }
            return (linking.actionError != nil) == (title == "reset failed")
        case ("Link This Mac", _):
            return linking.presentedSheet == .newDevice && isUpToDate
        case ("Approve a Device", _):
            let isVerified =
                title.hasPrefix("compare emoji") || title == "getting the code" || title == "couldn’t link"
            let stage = linking.approvalStage(for: DebugFixtures.promptId)
            return linking.presentedSheet == .prompt(id: DebugFixtures.promptId) && isUpToDate
                && stage
                    == (isVerified
                        ? .verified : title == "waiting for Touch ID" ? .authenticating : .confirmInitiator)
                && (linking.actionError != nil) == (title == "Touch ID failed")
                && (reported.nextActionError != nil) == (title == "couldn’t link")
        case ("Link Warnings", _):
            guard linking.presentedSheet == .compromiseWarning, let outcome = linking.compromiseSheetState else {
                return false
            }
            return outcome.didConfirmDecline == (title == "request reported")
                && !linking.compromiseItems.isEmpty == (title == "request reported")
                && outcome.canRetry == (title == "couldn’t report")
                && (linking.actionError != nil) == (title == "couldn’t report")
        case (_, "request for another profile"), (_, "repeated requests for another profile"):
            return !app.session.linkRequests.pending.isEmpty
        case ("Devices Settings", "couldn’t load"):
            return app.settings.page == .devices && linking.devicesReadError != nil
        case ("Devices Settings", _):
            return app.settings.page == .devices && isUpToDate
        case ("Sidebar Notices", "repeated requests"):
            return linking.hasRepeatedLinkRequestsWithinHour
        case ("Chats After Linking", "earlier messages arriving"), ("Chats After Linking", "still trying"):
            return linking.historyImportState(groupIdHex: DebugFixtures.groupIdHex) != nil
        case ("Chats After Linking", "end of synced history"):
            let messages = scope.selectedConversationModel?.snapshot?.messages.map(\.timeline) ?? []
            return messages.contains { $0.importedFrom != nil }
                && messages.contains {
                    if case .backup = $0.historyImportProvenance { return true }
                    return false
                }
        case ("Chats After Linking", _):
            return linking.linkedEmptyState != nil && isUpToDate
        case ("Linked Devices in Chat Info", _):
            let readiness = scope.accountDevicesModel(groupIdHex: DebugFixtures.groupIdHex).readiness
            return app.workspace.wantsChatInfoPane && app.showsEndOfChatInfo
                && readiness == app.runtime.accountDevicesReadiness[DebugFixtures.groupIdHex]
        default:
            return isUpToDate
        }
    }
}

/// A debug app's two windows, offscreen.
@MainActor
private final class HostedDebugApp {
    static let cardSize = NSSize(width: OnboardingLayout.cardWidth, height: OnboardingLayout.cardHeight)

    let app: DebugApp
    let main: NSWindow
    private(set) var settings: NSWindow?
    private(set) var settingsHasAppeared = false
    private var hasAppeared = false
    private var lastFrame = NSRect.null
    private var steadyLooks = 0

    init(_ app: DebugApp) {
        self.app = app
        main = Self.makeWindow(size: NSSize(width: 1_180, height: 780))
        app.window = main
        show(DebugAppContent(app: app), in: main) { [weak self] in self?.hasAppeared = true }
    }

    /// The app is on screen and its window has stopped changing. It takes the card's size, or gets the
    /// chats' back, over a few layout passes. For `settle(until:)`, which looks again and again.
    var hasSettled: Bool {
        steadyLooks = hasAppeared && main.frame == lastFrame ? steadyLooks + 1 : 0
        lastFrame = main.frame
        return steadyLooks >= 6
    }

    func openSettings(at page: SettingsPage) {
        // Instead of the test host's own Settings window.
        app.settings.installPresentationActions(showSettings: { [weak self] in self?.showSettings() }, showMain: {})
        app.settings.open(at: page)
    }

    private func showSettings() {
        guard settings == nil else { return }
        let window = Self.makeWindow(size: MessagesLayout.settingsWindowSize)
        settings = window
        show(
            SettingsWindowView(coordinator: app.settings, workspace: app.workspace, session: app.session), in: window
        ) { [weak self] in self?.settingsHasAppeared = true }
    }

    func close() {
        app.finish()
        for window in [settings, main].compactMap(\.self) {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.close()
        }
    }

    /// Looks for at least fifteen seconds, and longer while the other suites keep the main actor busy: what
    /// is waited for needs its turns there as well.
    func settle(until predicate: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            main.contentView?.layoutSubtreeIfNeeded()
            settings?.contentView?.layoutSubtreeIfNeeded()
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return predicate()
    }

    private static func makeWindow(size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // See `HostedViewWindow`: an animated offscreen window never finishes.
        window.animationBehavior = .none
        return window
    }

    private func show(_ view: some View, in window: NSWindow, onAppear: @escaping () -> Void) {
        // The app names its main and Settings windows as they are put on screen, which happens before this
        // returns. Other tests rely on theirs.
        let identities = (ConversationWindowIdentity.window, SettingsWindowIdentity.window)
        defer { (ConversationWindowIdentity.window, SettingsWindowIdentity.window) = identities }
        let host = NSHostingView(
            rootView: view.onAppear(perform: onAppear).transaction { $0.disablesAnimations = true })
        host.sizingOptions = []
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
    }
}
