import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@Suite("Post-Quantum & Multi-Device Adoption")
@MainActor
struct PostQuantumAndMultiDeviceAdoptionTests {
    private static func makeGroup(
        groupIdHex: String,
        name: String,
        adminId: String,
        reinitialized: Bool = false,
        successorGroupIdHex: String? = nil,
        successorStatus: ReInitSuccessorStatusFfi? = nil
    ) -> AppGroupRecordFfi {
        var group = AppGroupRecordFfi(
            groupIdHex: groupIdHex,
            endpoint: "wss://relay.example",
            name: name,
            description: "",
            admins: [adminId],
            relays: ["wss://relay.example"],
            nostrGroupIdHex: groupIdHex,
            avatarUrl: nil,
            avatarDim: nil,
            avatarThumbhash: nil,
            imageHashHex: nil,
            encryptedMedia: AppGroupEncryptedMediaComponentFfi(
                componentId: 0x8004,
                component: "encrypted_media",
                required: false,
                mediaFormat: "mip04",
                allowedLocatorKinds: [],
                defaultBlobEndpoints: []
            ),
            disappearingMessageSecs: 0,
            archived: false,
            pendingConfirmation: false,
            selfMembership: .member,
            welcomerAccountIdHex: nil,
            viaWelcomeMessageIdHex: nil
        )
        group.reinitialized = reinitialized
        group.successorGroupIdHex = successorGroupIdHex
        group.successorStatus = successorStatus
        return group
    }

    private static func makeAccountSummary(label: String, accountIdHex: String) -> AccountSummaryFfi {
        AccountSummaryFfi(
            label: label,
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
    }

    // MARK: - 1. ReInit & PQ chat upgrades

    @Test func reinitializedLifecycleDisablesMessagingAndAllowsLocalDelete() {
        let lifecycle = GroupLifecycle(lifecycleState: .reinitialized, disbanding: false)
        #expect(lifecycle == .reinitialized)
        #expect(!lifecycle.allowsMessaging)
        #expect(lifecycle.sidebarBadgeLabel == L10n.string("Upgraded"))
        #expect(lifecycle.symbolName == "lock.shield")
        #expect(
            GroupLifecycle.reinitializedSystemText()
                == L10n.string("This chat was upgraded to quantum-safe encryption")
        )
        #expect(
            ChatDestructiveActions.action(
                membership: .member,
                leaveRequestPending: false,
                lifecycle: .reinitialized
            ) == .deleteLocally
        )
    }

    @Test func conversationViewModelReadsAndDismissesReinitSuccessorNotReceived() async throws {
        let accountId = String(repeating: "a", count: 64)
        let account = AccountItem(
            id: "acc",
            accountRef: "acc-ref",
            displayName: "Alice",
            accountIdHex: accountId
        )
        let groupId = String(repeating: "1", count: 64)
        let successorId = String(repeating: "2", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [])
        let group = Self.makeGroup(
            groupIdHex: groupId,
            name: "PQ Chat",
            adminId: accountId,
            reinitialized: true,
            successorGroupIdHex: successorId,
            successorStatus: .notReceived
        )
        runtime.groups = [group]
        runtime.groupDetailsById[groupId] = GroupDetailsFfi(group: group, members: [])

        let model = ConversationViewModel(account: account, groupIdHex: groupId, runtime: runtime)
        await model.refreshReinitSuccessorStatus()
        #expect(model.reinitSuccessorGroupIdHex == successorId)
        #expect(model.reinitSuccessorStatus == .notReceived)

        await model.dismissReinitSuccessorNotice()
        #expect(runtime.dismissedReinitSuccessorGroupIds == [groupId])
        #expect(model.reinitSuccessorStatus == .dismissed)
        #expect(model.dismissReinitNoticeFailure == nil)
    }

    @Test func workspaceFollowsStitchedReinitSuccessorAndRespectsUserNavigation() async throws {
        let accountId = String(repeating: "a", count: 64)
        let oldGroupId = String(repeating: "1", count: 64)
        let successorId = String(repeating: "2", count: 64)
        let otherGroupId = String(repeating: "3", count: 64)
        let account = Self.makeAccountSummary(label: "Alice", accountIdHex: accountId)
        let successorGroup = Self.makeGroup(
            groupIdHex: successorId,
            name: "Upgraded Chat",
            adminId: accountId
        )
        let otherGroup = Self.makeGroup(
            groupIdHex: otherGroupId,
            name: "Other Chat",
            adminId: accountId
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.groups = [successorGroup, otherGroup]
        // Per MDK's ReInit contract, looking up the predecessor id after stitch returns the
        // successor's record whose `groupIdHex` differs from the requested id.
        runtime.groupDetailsById[oldGroupId] = GroupDetailsFfi(group: successorGroup, members: [])
        runtime.groupDetailsById[successorId] = GroupDetailsFfi(group: successorGroup, members: [])

        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        guard let activeAccount = workspace.activeAccount else {
            Issue.record("expected active account")
            return
        }

        // Migrate in-memory draft before predecessor teardown
        let oldKey = WorkspaceState.ComposerDraftKey(accountId: activeAccount.id, chatId: oldGroupId)
        let newKey = WorkspaceState.ComposerDraftKey(accountId: activeAccount.id, chatId: successorId)
        workspace.draftTextByConversation[oldKey] = "unsent draft"
        workspace.migrateHostLocalStateForReinitSuccessor(
            from: oldGroupId,
            to: successorId,
            accountId: activeAccount.id
        )
        #expect(workspace.draftTextByConversation[newKey] == "unsent draft")
        #expect(workspace.draftTextByConversation[oldKey] == nil)

        // Follows when selection still matches the fallback chosen at removal time
        workspace.selection = .chat(otherGroupId)
        await workspace.resolveAndFollowReinitSuccessorIfMoved(
            from: oldGroupId,
            expectedSelection: .chat(otherGroupId),
            account: activeAccount,
            client: runtime
        )
        #expect(workspace.selection == .chat(successorId))

        // Does NOT yank the user if they already navigated elsewhere while groupDetails awaited
        workspace.selection = .chat(otherGroupId)
        await workspace.resolveAndFollowReinitSuccessorIfMoved(
            from: oldGroupId,
            expectedSelection: nil,
            account: activeAccount,
            client: runtime
        )
        #expect(workspace.selection == .chat(otherGroupId))
    }

    /// A chat that is replaced takes the messages still going out of it along. They have to finish
    /// in the new chat: each text shows there how it ended, and the one waiting its turn still goes
    /// out.
    @Test(arguments: [true, false])
    func textsGoingOutOfAReplacedChatFinishInTheNewOne(areRefused: Bool) async throws {
        let (state, account, runtime) = try await Self.openChatAboutToBeReplaced(refusingSends: areRefused)
        let oldKey = WorkspaceState.ComposerDraftKey(accountId: account.id, chatId: "old")
        let newKey = WorkspaceState.ComposerDraftKey(accountId: account.id, chatId: "new")

        for text in ["First", "Second"] {
            state.beginPendingOutgoingTextSend(
                PendingOutgoingTextMessage(text: text), for: oldKey, account: account, client: runtime)
        }
        let sending = state.outgoingTextSendTasks[oldKey]
        await runtime.messageActionGate.waitUntilReached()
        await state.applyChatRows([Self.chatRow("new")], account: account)
        runtime.releaseMessageActionGate()
        await sending?.value

        #expect(runtime.publishedTexts.map(\.text) == ["First", "Second"])
        #expect(runtime.publishedTexts.map(\.groupIdHex) == ["old", "new"])
        let waiting = state.pendingOutgoingTextMessagesByConversation[newKey]?.map(\.state)
        #expect(waiting == (areRefused ? [.failed, .failed] : [.admitted, .admitted]))
    }

    /// The same for an attachment whose upload outlasts the chat it was sent from.
    @Test(arguments: [true, false])
    func aPhotoGoingOutOfAReplacedChatFinishesInTheNewOne(isRefused: Bool) async throws {
        let (state, account, runtime) = try await Self.openChatAboutToBeReplaced(refusingSends: isRefused)
        let oldKey = WorkspaceState.ComposerDraftKey(accountId: account.id, chatId: "old")
        let newKey = WorkspaceState.ComposerDraftKey(accountId: account.id, chatId: "new")
        let photo = PendingOutgoingMediaMessage(
            attachments: [PendingMediaAttachment(fileName: "a.png", mediaType: "image/png", data: Data([1]), dim: nil)],
            caption: "")

        state.beginPendingOutgoingMediaSend(photo, for: oldKey, account: account, client: runtime)
        let sending = state.pendingOutgoingMediaSendTasks[photo.id]
        await runtime.messageActionGate.waitUntilReached()
        await state.applyChatRows([Self.chatRow("new")], account: account)
        runtime.releaseMessageActionGate()
        await sending?.value

        let waiting = state.pendingOutgoingMediaMessagesByConversation[newKey]?.map(\.state)
        #expect(waiting == (isRefused ? [.failed] : [.publishing]))
    }

    /// An open chat "old" that MDK has replaced with "new", which the next chat list says. The first
    /// message sent out of it is held in the core until the test lets it go.
    private static func openChatAboutToBeReplaced(
        refusingSends: Bool
    ) async throws -> (state: WorkspaceState, account: AccountItem, runtime: FakeMarmotRuntime) {
        let account = AccountItem.samples[0]
        let runtime = FakeMarmotRuntime(accounts: [])
        let state = WorkspaceState(accounts: [account], chatsByAccount: [:], clientFactory: { runtime })
        state.client = runtime
        state.activeAccountId = account.id
        await state.applyChatRows([chatRow("old")], account: account)
        state.selectChat(try #require(state.chatsByAccount[account.id]?.first))
        state.conversationMetadataByChat["old"] = ConversationMetadata(
            memberCount: 2, disappearingMessageSecs: 0, isSelfAdmin: false, reinitSuccessorGroupIdHex: "new")
        if refusingSends {
            runtime.sendTextError = MarmotKitError.NoUsableRelay
            runtime.sendMediaAttachmentsError = MarmotKitError.NoUsableRelay
        }
        runtime.messageActionGateEnabled = true
        return (state, account, runtime)
    }

    private static func chatRow(_ groupIdHex: String) -> ChatListRowFfi {
        chatListRow(groupIdHex: groupIdHex, title: "Team", preview: "hi", sender: "alice", timelineAt: 1)
    }

    @Test func groupDisbandingAndExternalSignerUnansweredErrorsAreRetryable() {
        let disbandingMsg = UserFacingError.message(for: MarmotKitError.GroupDisbanding(groupIdHex: "g1"))
        #expect(disbandingMsg == L10n.string("This chat is updating or ending. Try again in a moment."))

        let signerMsg = UserFacingError.message(for: MarmotKitError.ExternalSignerUnanswered(account: "acc"))
        #expect(signerMsg == L10n.string("Your signer didn’t answer in time. Check it and try again."))

        let pqKeyMsg = UserFacingError.message(for: MarmotKitError.PeerPqKeyUnconfirmed)
        #expect(
            pqKeyMsg
                == L10n.string("Confirm this contact’s changed security key before accepting this invitation.")
        )
    }

    // MARK: - 2. Contact key-change alerts

    @Test func peerPqKeyAlertsViewModelFiltersConfirmsAndDismisses() async throws {
        let alice = String(repeating: "a", count: 64)
        let bob = String(repeating: "b", count: 64)
        let groupId = String(repeating: "c", count: 64)
        let newKeyHash = String(repeating: "f", count: 64)
        let welcomeAlert = PeerPqKeyAlertFfi(
            accountIdHex: alice,
            observedPqKeyHashHex: newKeyHash,
            pinnedPqKeyHashHex: String(repeating: "0", count: 64),
            groupIdHex: groupId,
            leafIndex: 1,
            source: .welcome,
            firstSeenAt: 1_760_000_000
        )
        let kpAlert = PeerPqKeyAlertFfi(
            accountIdHex: bob,
            observedPqKeyHashHex: nil,
            pinnedPqKeyHashHex: String(repeating: "9", count: 64),
            groupIdHex: nil,
            leafIndex: nil,
            source: .keyPackage,
            firstSeenAt: 1_760_000_001
        )
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.peerPqKeyAlertsList = [welcomeAlert, kpAlert]

        let model = PeerPqKeyAlertsViewModel(
            accountRef: "acc-ref",
            accountIdHex: String(repeating: "e", count: 64),
            runtime: runtime
        )
        await model.refreshNow()

        #expect(model.alerts.count == 2)
        #expect(model.welcomeAlerts(forGroupIdHex: groupId) == [welcomeAlert])
        #expect(model.alerts(forAccountIdHex: bob) == [kpAlert])
        #expect(model.alerts(forGroupIdHex: groupId, memberAccountIds: [bob]).count == 2)

        await model.confirm(welcomeAlert)
        #expect(runtime.confirmedPeerPqKeys.count == 1)
        #expect(runtime.confirmedPeerPqKeys.first?.peerAccountIdHex == alice)
        #expect(runtime.confirmedPeerPqKeys.first?.observedPqKeyHashHex == newKeyHash)
        #expect(model.welcomeAlerts(forGroupIdHex: groupId).isEmpty)

        await model.dismiss(kpAlert)
        #expect(runtime.dismissedPeerPqKeyAlerts.count == 1)
        #expect(runtime.dismissedPeerPqKeyAlerts.first?.peerAccountIdHex == bob)
        #expect(runtime.dismissedPeerPqKeyAlerts.first?.observedPqKeyHashHex == nil)
        #expect(model.alerts.isEmpty)
    }

    // MARK: - 3 & 4. Device linking end reasons and reset repair outcomes

    @Test func deviceLinkEndReasonsAndPromptStatesMapToActionableCopy() {
        #expect(
            DeviceLinkPresentation.message(for: .cannotLink)
                == L10n.string("This account’s device group needs a reset before new devices can join.")
        )
        #expect(
            DeviceLinkPresentation.message(for: .updateOtherDevice)
                == L10n.string("Update White Noise on your other device first, then try again.")
        )
        #expect(
            DeviceLinkPresentation.message(for: .answeredElsewhere)
                == L10n.string(
                    "Another of your devices is handling this link request. Approve it on the device you intended."
                )
        )
        #expect(
            DeviceLinkPresentation.title(for: DeviceLinkPromptStateFfi.ended(reason: .answeredElsewhere))
                == L10n.string("Answered on Another Device")
        )
        #expect(
            DeviceLinkPresentation.message(for: .updateNewDevice)
                == L10n.string("Update White Noise on the new device first, then try linking again.")
        )
        #expect(
            DeviceLinkPresentation.message(for: .updateThisDevice)
                == L10n.string("Update White Noise on this Mac first, then try linking again.")
        )
        #expect(
            DeviceLinkPresentation.message(for: .cannotLink(missing: ["device_group:0x8011"]))
                == L10n.string(
                    "This account’s device group needs a reset before new devices can join. Reset it in Settings → Devices, then link again."
                )
        )
    }

    @Test func resetForRepairReportsSucceededBusyAndUnclearOutcomes() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = DeviceLinkingViewModel(
            accountRef: "acc-ref",
            accountIdHex: String(repeating: "a", count: 64),
            runtime: runtime
        )

        // Succeeded
        await model.resetForRepair()
        #expect(model.resetOutcome == .succeeded)

        // Busy
        runtime.deviceLinking.nextActionError = MarmotKitError.Runtime(
            details: "device group refused: device_group_busy"
        )
        await model.resetForRepair()
        #expect(model.resetOutcome == .busy)

        // Unclear (reset succeeded, key package rotation failed)
        runtime.deviceLinking.nextActionError = nil
        runtime.deviceLinking.keyPackageRotationError = MarmotKitError.Publish(details: "offline")
        await model.resetForRepair()
        if case .unclear = model.resetOutcome {
            // expected
        } else {
            Issue.record("expected .unclear outcome when key package rotation fails after reset")
        }
    }

    // MARK: - 5. Smaller additions (link verdicts, verified attachment kind, next retention sweep)

    @Test func markdownLinkVerdictConfirmsFlaggedEnforcesPolicyAndAllowsCleanMailto() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let workspace = WorkspaceState(clientFactory: { runtime })
        let controller = ExternalLinkConfirmationController()

        // Flagged external web link triggers confirmation with unicode + ascii host
        let suspiciousURL = "https://xn--pypal-4ve.example/login"
        let displayHost = MarkdownLinkDisplayHostFfi(ascii: "xn--pypal-4ve.example", unicode: "pаypal.example")
        let attributed = MarkdownDisplayInlineBuilder.attributedString(
            from: [
                .link(
                    dest: suspiciousURL,
                    title: nil,
                    children: [.text(content: "paypal.com")],
                    classification: .web,
                    verdict: .external(
                        url: suspiciousURL,
                        displayHost: displayHost,
                        confirmationReasons: [.labelNotUrl, .internationalizedHost]
                    )
                )
            ],
            remainingDepth: 32
        )
        let linkURL = attributed.runs.compactMap(\.link).first
        #expect(linkURL?.absoluteString == suspiciousURL)

        if let linkURL {
            _ = workspace.handleMessageLinkOpen(linkURL, confirmationController: controller)
            #expect(controller.pending?.url == linkURL)
            #expect(controller.pending?.formattedHost == "pаypal.example (xn--pypal-4ve.example)")
            #expect(controller.pending?.confirmationReasons == [.labelNotUrl, .internationalizedHost])
        }

        // Userinfo URLs remain blocked by MarkdownLinkPolicy even if MDK returned an external verdict
        let userinfoAttributed = MarkdownDisplayInlineBuilder.attributedString(
            from: [
                .link(
                    dest: "https://relay.damus.io@evil.example/phish",
                    title: nil,
                    children: [.text(content: "spoof")],
                    classification: .web,
                    verdict: .external(
                        url: "https://relay.damus.io@evil.example/phish",
                        displayHost: MarkdownLinkDisplayHostFfi(ascii: "evil.example", unicode: "evil.example"),
                        confirmationReasons: [.userinfo]
                    )
                )
            ],
            remainingDepth: 32
        )
        #expect(userinfoAttributed.runs.compactMap(\.link).isEmpty)

        // Clean MDK-verified mailto opens; unverified mailto stays discarded
        let cleanMailto = "mailto:verified-pq@example.com"
        let mailtoAttributed = MarkdownDisplayInlineBuilder.attributedString(
            from: [
                .autolink(
                    url: cleanMailto,
                    kind: .email,
                    classification: .contact,
                    verdict: .external(
                        url: cleanMailto,
                        displayHost: MarkdownLinkDisplayHostFfi(ascii: "example.com", unicode: "example.com"),
                        confirmationReasons: []
                    )
                )
            ],
            remainingDepth: 32
        )
        let mailtoURL = mailtoAttributed.runs.compactMap(\.link).first
        #expect(mailtoURL?.absoluteString == cleanMailto)
        if let mailtoURL {
            let result = workspace.handleMessageLinkOpen(mailtoURL, confirmationController: controller)
            #expect(String(describing: result).contains("systemAction"))
        }
    }

    @Test func attachmentVerificationMapsVerifiedKindToCanonicalMimeType() {
        #expect(AttachmentVerificationMediaType.mimeType(for: .png) == "image/png")
        #expect(AttachmentVerificationMediaType.mimeType(for: .pdf) == "application/pdf")
        #expect(AttachmentVerificationMediaType.mimeType(for: .executable) == "application/octet-stream")
        #expect(AttachmentVerificationMediaType.mimeType(for: .unknown) == "application/octet-stream")
    }

    @Test func retentionSweepSchedulerQueriesMdkDueTimeAndArmsWakeOnlyWhenDue() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(dueAtMs: nil)
        let scheduler = RetentionSweepScheduler(
            accountRef: "acc-ref",
            accountIdHex: String(repeating: "a", count: 64),
            runtime: runtime,
            onSweep: { false }
        )

        await scheduler.scheduleNext()
        #expect(runtime.nextRetentionSweepDueCallCount == 1)
        #expect(!scheduler.hasScheduledWake)

        let futureMs = UInt64(Date().timeIntervalSince1970 * 1_000) + 120_000
        runtime.nextRetentionSweepDueResult = RetentionSweepDueFfi(dueAtMs: futureMs)
        await scheduler.scheduleNext()
        #expect(runtime.nextRetentionSweepDueCallCount == 2)
        #expect(scheduler.hasScheduledWake)
        scheduler.stop()
        #expect(!scheduler.hasScheduledWake)
    }
}
