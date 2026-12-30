// coverage:ignore-file
//
//  DebugRecovery.swift
//
//  The account recovery part of Debug Screens: a sign-in that can't be read, history that didn't
//  arrive, chats that need repairing, and chats the app has set aside.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    enum DebugRecovery {
        static let part = DebugPart(
            title: "Recovery",
            sections: [
                DebugSection("Setup Recovery", setup),
                DebugSection("Missing History", missingHistory),
                DebugSection("Catching Up", catchingUp),
                DebugSection("Broken Chat", brokenChat),
                DebugSection("Chat Recovery", chatRecovery),
                DebugSection("Group Changes", groupChanges),
                DebugSection("Quarantined Groups", quarantined),
            ]
        )

        // MARK: - Setup

        private static let recoveryFailed = DebugScreen(
            "recovery failed", "Recovery stopped when the connection failed.",
            unreadableSetup(refusal: .TransportClosed).then { app in
                await requestRecovery(in: app, confirm: true)
            }
        ).shows(in: .card) { app in
            guard let error = app.onboarding?.error else { return false }
            return app.showsText(error)
        }

        private static let needsRecovery = DebugScreen(
            "needs recovery", "The saved setup can’t be read. Recovering signs out and goes back to Welcome.",
            unreadableSetup())

        private static let setup: [DebugScreen] = [
            needsRecovery,
            DebugScreen(
                "needs recovery, remote signer", "The same, for a profile that uses a remote signer.",
                unreadableSetup(isExternalSigner: true)),
            recoveryAction(recovering: false),
            recoveryAction(recovering: true),
            recoveryFailed,
            recoveryFailed.askingAgain(
                "recovering again", "Recovery was started again after a failure.",
                retainedFailure: { $0.onboarding?.error != nil },
                asking: { app in
                    DebugSetupScript(holdStep: true).install(on: app.runtime)
                    await requestRecovery(in: app, confirm: true)
                }, isAsking: { $0.onboarding?.isBusy == true && $0.runtime.onboardingRunGate.didReach }),
            DebugOnboarding.cancelling(
                "cancelling sign-in", "Cancelling was confirmed without choosing to recover.", on: needsRecovery),
            DebugOnboarding.couldntCancel(
                "Cancelling failed and recovery hasn’t been acknowledged.", on: needsRecovery),
        ]

        // Older apps confirm with a checkbox, which stays checked after an error.
        private static func requestRecovery(in app: DebugApp, confirm: Bool) async {
            await app.wait { app.canPress("Recover Sign-In Setup…") || app.shows("Recover Sign-In Setup?") }
            if app.canPress("Recover Sign-In Setup…") {
                await app.press("Recover Sign-In Setup…")
                if confirm { await app.press("Recover and Sign Out") }
            } else {
                if !app.canPress("Recover Sign-In Setup") { await app.press("Recover Sign-In Setup?") }
                if confirm {
                    await app.wait { app.canPress("Recover Sign-In Setup") }
                    await app.press("Recover Sign-In Setup")
                }
            }
        }

        private static func recoveryAction(recovering: Bool) -> DebugScreen {
            var scene = unreadableSetup()
            scene.act = { app in
                if recovering { DebugSetupScript(holdStep: true).install(on: app.runtime) }
                await requestRecovery(in: app, confirm: recovering)
            }
            return DebugScreen(
                recovering ? "recovering" : "ready to recover",
                recovering
                    ? "Recovery has started and the profile is signing out."
                    : "Recovery is waiting for confirmation.", scene
            )
            .shows(in: recovering ? .card : .cardWithConfirmation) { app in
                guard app.onboarding?.recoveryRequired == true else { return false }
                if recovering { return app.runtime.onboardingRunGate.didReach && app.onboarding?.isBusy == true }
                guard app.onboarding?.isBusy == false else { return false }
                if app.window?.attachedSheet != nil { return app.canPress("Recover and Sign Out") }
                // The revised heading has the same text as the old confirmation button.
                return app.shows("Recover Sign-In Setup?") && app.canPress("Recover Sign-In Setup")
            }
        }

        private static func unreadableSetup(
            isExternalSigner: Bool = false, refusal: MarmotKitError? = nil
        ) -> DebugScenario {
            DebugScenario(
                start: .setup,
                profiles: [DebugFixtures.makeAccount(external: isExternalSigner)],
                prepare: { app in
                    DebugSetupScript(refusal: refusal).install(on: app.runtime)
                    app.runtime.onboardingStateOnBegin = DebugSetup.untouched
                    app.runtime.onboardingState = OnboardingSnapshotFfi(
                        accountIdHex: DebugFixtures.accountIdHex, recoveryEpoch: "debug-epoch", revision: 1,
                        ready: false, steps: [], proposal: nil, singleDeviceNotice: nil, cancellationPending: false)
                }
            )
        }

        // MARK: - History

        private static let missingHistory: [DebugScreen] = {
            let causes: [(String, HistoryNoticeCauseFfi)] = [
                ("messages not delivered", .deliveryLoss),
                ("missed while away", .notificationLoss),
                ("gap in a chat", .epochGap),
                ("only part was fetched", .incrementalHistory),
                ("repair couldn’t confirm", .explicitRepair),
                ("one message not found", .knownEvent),
                ("from around joining", .maintenanceBoundary),
                ("can’t be sure", .unprovenHistory),
                ("before rejoining", .beforeRejoin),
            ]
            return causes.map { title, cause in
                DebugScreen(title, "Above the chat list, until dismissed.", history(missing: [cause]))
                    .council("notice-history")
            } + [
                DebugScreen(
                    "two at once", "Each is dismissed on its own.",
                    history(missing: [.deliveryLoss, .incrementalHistory])),
                couldntDismiss,
                couldntDismiss.askingAgain(
                    "dismissing again", "Dismiss was pressed again and the earlier error is still there.",
                    failed: { $0.session.accountScope?.historyNotices.error != nil },
                    asking: { app in
                        app.hold(app.runtime.dismissHistoryGate)
                        await app.session.accountScope?.historyNotices.dismiss(["debug-0"])
                    }, isAsking: { $0.runtime.dismissHistoryGate.didReach }),
            ]
        }()

        private static var couldntDismiss: DebugScreen {
            DebugScreen(
                "couldn’t dismiss", "Dismiss was pressed and failed.",
                history(missing: [.deliveryLoss], dismissFails: true))
        }

        private static func history(
            missing causes: [HistoryNoticeCauseFfi], dismissFails: Bool = false
        ) -> DebugScenario {
            DebugScenario(
                prepare: { app in
                    app.runtime.recoveryActionError = dismissFails ? .TransportClosed : nil
                    app.runtime.historyNoticeRecords = causes.enumerated().map { index, cause in
                        HistoryNoticeFfi(noticeId: "debug-\(index)", cause: cause, groupIdHex: nil, parkedAtMs: nil)
                    }
                },
                act: { app in
                    guard dismissFails, let notices = app.session.accountScope?.historyNotices else { return }
                    await app.wait { !notices.notices.isEmpty }
                    await notices.dismiss(["debug-0"])
                }
            )
        }

        private static let catchingUp: [DebugScreen] = [
            DebugScreen(
                "above the chat list", "Fetching what arrived while this Mac was offline. Shows after two seconds.",
                DebugScenario(prepare: { $0.runtime.inboxCatchingUp = true })
            )
            .council("notice-catching-up"),
            DebugScreen(
                "in a chat’s header", "The same, under the name of a chat that’s open. Shows after two seconds.",
                DebugScenario(prepare: { $0.runtime.catchingUpGroupIds = [DebugFixtures.groupIdHex] })),
        ]

        // MARK: - Chat Info

        private static let chatRecovery: [DebugScreen] = [
            chat("repair failed", "The chat couldn’t repair itself.") { $0.automaticRecoveryFailed = true },
            chat("waiting to be let back in", "A new invitation was asked for.") { $0.pendingReinvites = 1 },
            chat("couldn’t be let back in", "Asking for a new invitation failed.") { $0.failedReinvites = 1 },
            chat("invitation to rejoin", "A new invitation is waiting in Chat Info.") {
                $0.rejoinInvitations = [invitation]
            },
            rejoin("review invitation", "The invitation shows who sent it and which group epoch it belongs to."),
            rejoin(
                "rejoining, chat still settling", "The chat isn’t ready to accept the invitation yet.",
                error: .GroupRecoveryUnsettled(groupIdHex: DebugFixtures.groupIdHex)),
            rejoin(
                "rejoining, invitation out of date", "A newer invitation replaced this one.",
                error: .GroupRecoverySourceMismatch(groupIdHex: DebugFixtures.groupIdHex)),
            rejoin(
                "rejoining, no connection", "The connection failed while accepting the invitation.",
                error: .TransportClosed),
            rejoin(
                "rejoining, no connection", "The connection failed while accepting the invitation.",
                error: .TransportClosed
            ).askingAgain(
                "rejoining again", "Accept was pressed again after the connection failed.",
                asking: { app in
                    app.hold(app.runtime.chatInfoActionGate)
                    await app.press("Accept")
                }, isAsking: { $0.runtime.chatInfoActionGate.didReach }),
            chat("everything at once", "Every line the section can show.") {
                $0.automaticRecoveryFailed = true
                $0.pendingReinvites = 1
                $0.failedReinvites = 1
                $0.rejoinInvitations = [invitation]
                $0.historyMayBeIncomplete = true
                $0.historyNoticeIds = ["debug-chat"]
            },
            chat("missing history", "For this chat only, until dismissed.") {
                $0.historyMayBeIncomplete = true
                $0.historyNoticeIds = ["debug-chat"]
            },
            chat("couldn’t load", "The chat’s status couldn’t be read. Retry fails too.", readFails: true) { _ in },
        ]

        private static let invitation = GroupRejoinInvitationFfi(
            welcomeIdHex: String(repeating: "7a", count: 32), welcomerAccountIdHex: DebugChats.Person.carol.id,
            epoch: 12, localStateToken: "debug")

        private static func rejoin(_ title: String, _ note: String, error: MarmotKitError? = nil) -> DebugScreen {
            let scene = chat(title, note) { $0.rejoinInvitations = [invitation] }.scenario.then { app in
                app.runtime.recoveryActionError = error
                await app.openChatInfo()
                await app.pressOption(containing: "Invitation")
                if error != nil { await app.press("Accept") }
            }
            return DebugScreen(title, note, scene).shows(in: .sheet) { app in
                guard app.shows("Decline") && app.shows("Accept") else { return false }
                guard let error else { return app.shows("Epoch") }
                return app.showsText(UserFacingError.message(for: error))
            }
        }

        private static func chat(
            _ title: String, _ note: String, readFails: Bool = false,
            change: (inout GroupRecoveryStatusFfi) -> Void
        ) -> DebugScreen {
            var status = GroupRecoveryStatusFfi(
                groupIdHex: DebugFixtures.groupIdHex, automaticRecoveryFailed: false, pendingReinvites: 0,
                failedReinvites: 0, rejoinInvitations: [])
            change(&status)
            let shown = status
            return DebugScreen(
                title, note,
                DebugScenario(
                    prepare: { app in
                        app.runtime.groupRecoveryStatuses[shown.groupIdHex] = shown
                        app.runtime.recoveryReadError = readFails ? .TransportClosed : nil
                        app.runtime.historyNoticeRecords = shown.historyNoticeIds.map {
                            HistoryNoticeFfi(
                                noticeId: $0, cause: .epochGap, groupIdHex: shown.groupIdHex, parkedAtMs: nil)
                        }
                    },
                    act: { await $0.openChatInfo() }
                ))
        }

        // MARK: - Quarantined groups

        private static let quarantined: [DebugScreen] = [
            DebugScreen(
                "every reason", "Settings → Developer Tools. Retry Recovery brings a group back.",
                quarantine(quarantineReasons)
            )
            .council("set-quarantined"),
            DebugScreen("none", "The usual, empty state.", quarantine([])),
            DebugScreen(
                "couldn’t load", "The list couldn’t be read. Retry Loading fails too.", quarantine([], readFails: true)),
            DebugScreen(
                "retry failed", "Retry Recovery was pressed and failed.",
                quarantine(quarantineReasons, retryFails: true)),
        ]

        private static func quarantine(
            _ reasons: [AppGroupHydrationQuarantineReasonFfi], readFails: Bool = false, retryFails: Bool = false
        ) -> DebugScenario {
            DebugScenario(
                settingsPage: .quarantinedGroups,
                prepare: { app in
                    app.workspace.developerMode = true
                    app.runtime.recoveryReadError = readFails ? .TransportClosed : nil
                    app.runtime.recoveryActionError = retryFails ? .TransportClosed : nil
                    app.runtime.quarantinedGroupRecords = reasons.enumerated().map { index, reason in
                        AppQuarantinedGroupFfi(groupIdHex: String(repeating: "\(index)c", count: 32), reason: reason)
                    }
                },
                act: { app in
                    guard retryFails, let model = app.session.accountScope?.settingsModel.quarantinedGroups else {
                        return
                    }
                    await app.wait { !model.groups.isEmpty }
                    if let group = model.groups.first { await model.retry(group.groupIdHex) }
                }
            )
        }

        private static let quarantineReasons: [AppGroupHydrationQuarantineReasonFfi] = [
            .openMlsLoadFailed, .openMlsGroupMissing, .memberValidationFailed, .groupRecordLoadFailed,
            .pendingCommitRecoveryFailed, .rewindRestoreFailed, .unsupportedCiphersuite,
        ]
    }
#endif
