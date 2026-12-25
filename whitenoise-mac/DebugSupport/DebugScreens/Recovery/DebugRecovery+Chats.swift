// coverage:ignore-file
//
//  DebugRecovery+Chats.swift
//
//  What an open chat says when it is broken or behind: at its foot, before a group change, and when
//  a change was dropped.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    extension DebugRecovery {
        // MARK: - At the foot of the chat

        static let brokenChat: [DebugScreen] = [
            DebugScreen(
                "message not delivered", "All a failed message says, whatever went wrong. Retry does nothing here."
            ) {
                DebugChatFoot(showsFailedMessage: true)
            },
            failure(
                "needs to be rejoined", .GroupUnrecoverableRepairRequired(groupIdHex: DebugFixtures.groupIdHex),
                note: "After Retry, a reaction or an edit failed. In the app, the message field is right below it."),
            failure(
                "too far behind to send", .GroupSendQueueFull(groupIdHex: DebugFixtures.groupIdHex),
                note: "After Retry, a reaction or an edit failed while the chat is still catching up."),
            DebugScreen("upgraded chat on its way", "The chat moved to a new one, which hasn’t arrived yet.") {
                DebugChatFoot(upgrade: .awaiting)
            },
            DebugScreen("upgraded chat didn’t arrive", "The new chat never came. Dismiss leaves this one read-only.") {
                DebugChatFoot(upgrade: .notReceived)
            },
            DebugScreen("couldn’t dismiss", "Dismiss was pressed and failed.") {
                DebugChatFoot(
                    upgrade: .notReceived,
                    dismissFailure: UserFacingError.message(for: MarmotKitError.TransportClosed))
            },
        ]

        private static func failure(_ title: String, _ error: MarmotKitError, note: String) -> DebugScreen {
            DebugScreen(title, note) {
                DebugChatFoot(showsFailedMessage: true, failure: UserFacingError.message(for: error))
            }
        }

        // MARK: - Changing the group

        static let groupChanges: [DebugScreen] = {
            let refused: [(String, kind: String, reason: String, artifact: OversizedArtifactFfi?)] = [
                ("not delivered", "update_group_data", "not_delivered", nil),
                ("refused by relays", "update_group_data", "refused", nil),
                ("group changed meanwhile", "app_message", "", nil),
                ("no longer an admin", "remove_members", "not_group_admin", nil),
                ("no longer a member", "leave", "not_a_member", nil),
                ("too large", "update_group_data", "event_too_large", .commit),
                ("invitation too large", "invite", "event_too_large", .welcome),
            ]
            let replaced: [(String, kind: String, outcome: String)] = [
                ("change replaced", "update_group_data", "already_satisfied"),
                ("change lost, not a member", "update_group_data", "not_member"),
                ("invitation replaced", "invite", "abandoned"),
                ("removal replaced", "remove_members", "abandoned"),
                ("update replaced", "update_group_data", "abandoned"),
            ]
            let asked: [DebugScreen] = [
                DebugScreen("chat may be out of date", "Asked before a change while the chat is catching up.") {
                    DebugAdvisoryStage(advisory: .catchingUp, isInvite: false)
                },
                DebugScreen("chat may be out of date, inviting", "The same, with a stronger warning.") {
                    DebugAdvisoryStage(advisory: .catchingUp, isInvite: true)
                },
                DebugScreen("last change not delivered", "Asked before the next change.") {
                    DebugAdvisoryStage(advisory: .commitUndelivered, isInvite: false)
                },
            ]
            let droppedChanges = refused.map { title, kind, reason, artifact in
                dropped(
                    "dropped, \(title)", title: RefusedIntentPresentation.title(intentKind: kind),
                    message: RefusedIntentPresentation.message(reason: reason, artifact: artifact))
            }
            let undoneChanges = replaced.map { title, kind, outcome in
                dropped(
                    "undone, \(title)", title: L10n.string("Review group changes"),
                    message: RefusedIntentPresentation.supersededMessage(changeKind: kind, outcome: outcome))
            }
            return asked + droppedChanges + undoneChanges
        }()

        /// The words follow the app's language, so they are read when the state is shown.
        private static func dropped(
            _ name: String, title: @autoclosure @escaping () -> String,
            message: @autoclosure @escaping () -> String
        ) -> DebugScreen {
            DebugScreen(name, "In the window’s corner for six seconds. Start Over shows it again.") {
                DebugDroppedChangeStage(title: title(), message: message())
            }
        }
    }

    // MARK: - Stages

    /// The end of a chat: its last message and what stands over, or in place of, the message field.
    private struct DebugChatFoot: View {
        var showsFailedMessage = false
        var failure: String?
        var upgrade: ReInitSuccessorStatusFfi?
        var dismissFailure: String?
        @State private var isDismissed = false

        init(
            showsFailedMessage: Bool = false, failure: String? = nil, upgrade: ReInitSuccessorStatusFfi? = nil,
            dismissFailure: String? = nil
        ) {
            self.showsFailedMessage = showsFailedMessage
            self.failure = failure
            self.upgrade = upgrade
            self.dismissFailure = dismissFailure
        }

        var body: some View {
            DebugLazyStage {
                DebugFixtures.makeWorkspace(
                    runtime: DebugFixtures.makeRuntime(accounts: [DebugFixtures.account]), signedIn: true)
            } content: { workspace in
                VStack(spacing: 12) {
                    Spacer()
                    if showsFailedMessage {
                        PendingOutgoingTextBubble(
                            message: PendingOutgoingTextMessage(text: "See you at seven?", state: .failed),
                            timestampReferenceDate: .now, timestampLocale: AppLanguage.currentLocale)
                    }
                    if let failure, !isDismissed {
                        ComposerNotice(message: failure, onDismiss: { isDismissed = true })
                    }
                    if let upgrade {
                        GroupLifecycleComposerNotice(
                            lifecycle: .reinitialized,
                            reinitSuccessorStatus: isDismissed ? .dismissed : upgrade,
                            dismissReinitNoticeFailure: dismissFailure,
                            onDismissReinitNotice: { isDismissed = dismissFailure == nil })
                    }
                }
                .padding(16)
                .frame(width: 720, height: 420)
                .background(.background)
                .environment(workspace)
            }
        }
    }

    private struct DebugAdvisoryStage: View {
        let advisory: GroupChangeAdvisory
        let isInvite: Bool
        @State private var prompter = GroupChangeAdvisoryPrompter()

        var body: some View {
            DebugEndCard(title: "The alert is closed")
                .groupChangeAdvisoryAlert(prompter)
                .task { _ = await prompter.requestConsent(for: advisory, isInvite: isInvite) }
        }
    }

    private struct DebugDroppedChangeStage: View {
        let title: String
        let message: String
        @State private var model = RefusedIntentNoticesViewModel(
            accountIdHex: DebugFixtures.accountIdHex, runtime: nil)

        var body: some View {
            RefusedIntentToast(model: model)
                .frame(width: 720, height: 420, alignment: .bottomLeading)
                .background(.background)
                .onAppear { model.announce(intentIdHex: "debug-change", title: title, message: message) }
        }
    }

    #Preview("Needs to be rejoined") {
        DebugChatFoot(
            showsFailedMessage: true,
            failure: UserFacingError.message(
                for: MarmotKitError.GroupUnrecoverableRepairRequired(groupIdHex: DebugFixtures.groupIdHex)))
    }
#endif
