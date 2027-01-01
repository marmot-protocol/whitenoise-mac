// coverage:ignore-file
#if DEBUG
    import AppKit
    import MarmotKit

    /// The same fixture predicates drive the state tests and the moment a version can take over.
    enum DebugReadiness {
        private static func place(of screen: DebugScreen, in section: String) -> DebugPlace {
            switch screen.name {
            case "Welcome: adding another profile", "Setup: loading", "Setup: couldn’t be read":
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

        /// The state's own check, or the one these tests have for the older sections.
        static func check(for screen: DebugScreen, in section: String) -> DebugCheck {
            screen.check
                ?? DebugCheck(place: place(of: screen, in: section)) { isReached(screen, in: section, by: $0) }
        }

        /// Whether the app itself is in the state, which the right window alone doesn't tell.
        private static func isReached(_ screen: DebugScreen, in section: String, by app: DebugApp) -> Bool {
            switch section {
            case "Onboarding Flow", "Launch", "Welcome", "Sign In", "Remote Signer", "Create Profile":
                hasReachedSignIn(screen.title, in: section, app)
            case "Setup", "Setup Profile", "Setup Relays", "Setup Message Inbox", "Setup Secure Messaging",
                "Setup Devices", "Setup Follows", "Setup Recovery":
                hasReachedSetup(screen.title, in: section, app)
            case "Missing History", "Catching Up", "Broken Chat", "Chat Recovery", "Group Changes",
                "Quarantined Groups":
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
                return workspace.phase == .ready && workspace.activeAccount == nil
                    && workspace.signedInAccounts.count == 2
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
            case ("Create Profile", "finishing setup"):
                return workspace.isAuthenticating && workspace.signUpCreatedAccountRef != nil
                    && app.runtime.publishUserProfileGate.didReach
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
                    ? snapshot.steps.contains(where: { $0.status == .checking })
                    : snapshot == app.runtime.onboardingState,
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
                let messages = app.workspace.outgoingMessages.byChat.values.joined()
                let chat = scope.selectedConversationModel
                return switch title {
                case "message not delivered": messages.contains(where: \.isFailed)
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
                return (reported.keyPackageRotationError != nil) == (title == "reset half done")
            case ("Link This Mac", _):
                return linking.presentedSheet == .newDevice && isUpToDate
            case ("Approve a Device", _):
                let isVerified =
                    title.hasPrefix("compare emoji") || title == "getting the code"
                if title == "compare emoji, first link" || title == "compare emoji, some chats stay behind" {
                    guard app.shows("deviceLinkPrompt.linkDevice") else { return false }
                }
                let stage = linking.approvalStage(for: DebugFixtures.promptId)
                return linking.presentedSheet == .prompt(id: DebugFixtures.promptId) && isUpToDate
                    && stage
                        == (isVerified
                            ? .verified : title == "waiting for Touch ID" ? .authenticating : .confirmInitiator)
                    && (linking.actionError != nil) == (title == "Touch ID failed")
                    && reported.nextActionError == nil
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
#endif
