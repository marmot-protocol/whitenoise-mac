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

        private static let setup: [DebugScreen] = [
            DebugScreen(
                "needs recovery", "The saved setup can’t be read. Recovering signs out and goes back to Welcome.",
                unreadableSetup()),
            DebugScreen(
                "needs recovery, remote signer", "The same, for a profile that uses a remote signer.",
                unreadableSetup(isExternalSigner: true)),
            DebugScreen(
                "recovery failed", "Tick the box and press the button: it fails with an error.",
                unreadableSetup(refusal: .TransportClosed)),
        ]

        private static func unreadableSetup(
            isExternalSigner: Bool = false, refusal: MarmotKitError? = nil
        ) -> DebugScenario {
            DebugScenario(
                start: .setup,
                profiles: [DebugFixtures.makeAccount(external: isExternalSigner)],
                prepare: { app in
                    let steps: [OnboardingStepFfi] = [
                        .profile, .follows, .relays, .inboxRelays, .singleDevice, .keyPackage,
                    ]
                    app.runtime.onboardingState = OnboardingSnapshotFfi(
                        accountIdHex: DebugFixtures.accountIdHex, recoveryEpoch: "debug-epoch", revision: 1,
                        ready: false,
                        steps: steps.map {
                            OnboardingStepStateFfi(
                                step: $0, status: .pending, findings: [], actions: [], checkedAt: nil)
                        },
                        proposal: nil, singleDeviceNotice: nil, cancellationPending: false)
                    app.runtime.onboardingScript = { _, snapshot in
                        try await Task.sleep(for: .milliseconds(800))
                        if let refusal { throw refusal }
                        return snapshot
                    }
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
                DebugScreen(
                    "couldn’t dismiss", "Dismiss was pressed and failed.",
                    history(missing: [.deliveryLoss], dismissFails: true)),
            ]
        }()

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
            chat("invitation to rejoin", "Click it to accept or decline.") { $0.rejoinInvitations = [invitation] },
            chat(
                "rejoining, chat still settling", "Click the invitation, then Accept: it isn’t ready yet.",
                actionError: .GroupRecoveryUnsettled(groupIdHex: DebugFixtures.groupIdHex)
            ) { $0.rejoinInvitations = [invitation] },
            chat(
                "rejoining, invitation out of date", "Click the invitation, then Accept: a newer one replaced it.",
                actionError: .GroupRecoverySourceMismatch(groupIdHex: DebugFixtures.groupIdHex)
            ) { $0.rejoinInvitations = [invitation] },
            chat(
                "rejoining, no connection", "Click the invitation, then Accept or Decline: both fail.",
                actionError: .TransportClosed
            ) { $0.rejoinInvitations = [invitation] },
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

        private static func chat(
            _ title: String, _ note: String, actionError: MarmotKitError? = nil, readFails: Bool = false,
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
                        app.runtime.recoveryActionError = actionError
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
