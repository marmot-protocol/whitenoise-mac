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
        #expect(model.reinitSuccessorStatus == .notReceived)

        await model.dismissReinitSuccessorNotice()
        #expect(runtime.dismissedReinitSuccessorGroupIds == [groupId])
        #expect(model.reinitSuccessorStatus == .dismissed)
        #expect(model.dismissReinitNoticeFailure == nil)
    }

    enum OldChat: CaseIterable { case open, listed, replacedBeforeLaunch }

    /// MDK replaces a chat to upgrade its encryption, and the new one has the old messages in it.
    /// Those deleted from this Mac have to stay deleted there, however little of the old chat this
    /// launch has seen.
    @Test(arguments: OldChat.allCases)
    func messagesDeletedFromThisMacStayDeletedInTheNewChat(oldChat: OldChat) async throws {
        let records = HiddenMessageRecords(["old": ["deleted"]])
        let runtime = Self.runtimeWithTwoChats()
        if oldChat == .replacedBeforeLaunch { Self.replaceOldChat(in: runtime) }
        let state = try await Self.launch(
            runtime, showing: oldChat == .listed ? "other" : oldChat == .open ? "old" : "new", records: records)

        if oldChat != .replacedBeforeLaunch {
            Self.replaceOldChat(in: runtime)
            await state.reloadChats(forceFreshSnapshot: true)
        }

        #expect(records.byChat == ["new": ["deleted"]])
        let messages = ["deleted", "kept"].map {
            MessageItem(id: $0, senderName: "Bob", body: $0, sentAt: .now, isOutgoing: false)
        }
        let shown = state.filterHiddenMessages(messages, groupIdHex: "new").map(\.id)
        #expect(shown == ["kept"])
    }

    /// A chat also leaves the list while MDK sets it aside for repair, and comes back from there.
    @Test func aChatThatLeavesTheListForAWhileKeepsItsDeletedMessages() async throws {
        let records = HiddenMessageRecords(["old": ["deleted"]])
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "old", records: records)

        runtime.groups.removeAll { $0.groupIdHex == "old" }
        await state.reloadChats(forceFreshSnapshot: true)

        #expect(records.byChat == ["old": ["deleted"]])
        // MDK may also fail to say where a chat went, so it is asked again with every list.
        Self.replaceOldChat(in: runtime)
        await state.reloadChats(forceFreshSnapshot: true)
        #expect(records.byChat == ["new": ["deleted"]])
    }

    /// The record of an old chat goes only once the one of the new chat is on disk.
    @Test func aRecordThatCannotBeWrittenIsMovedAtTheNextLaunch() async throws {
        let records = HiddenMessageRecords(["old": ["deleted"]])
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "old", records: records)

        records.refusesWrites = true
        Self.replaceOldChat(in: runtime)
        await state.reloadChats(forceFreshSnapshot: true)

        #expect(records.byChat == ["old": ["deleted"]])
        let hidden = state.hiddenMessageIds(accountId: Self.alice.label, groupIdHex: "new")
        #expect(hidden == ["deleted"])
        records.refusesWrites = false
        _ = try await Self.launch(runtime, showing: "new", records: records)
        #expect(records.byChat == ["new": ["deleted"]])
    }

    @Test func deletingAChatForgetsWhatWasDeletedInIt() async throws {
        let records = HiddenMessageRecords(["old": ["deleted"]])
        let state = try await Self.launch(Self.runtimeWithTwoChats(), showing: "old", records: records)

        await state.deleteGroupLocally(groupIdHex: "old")

        #expect(records.byChat.isEmpty)
        let hidden = state.hiddenMessageIds(accountId: Self.alice.label, groupIdHex: "old")
        #expect(hidden.isEmpty)
    }

    @Test func aChatThatIsOpenStaysOpenWhenItIsReplaced() async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "old")

        Self.replaceOldChat(in: runtime)
        await state.reloadChats(forceFreshSnapshot: true)

        let openChat = state.selection
        #expect(openChat == .chat("new"))
    }

    /// A read that fails says nothing about the chat, so it stays open until MDK can say where it went.
    /// The list itself is MDK's all along.
    @Test func anOpenChatStaysOpenUntilItsSuccessorIsKnown() async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "old")
        Self.replaceOldChat(in: runtime)

        await Self.reloadWithoutFindingOldChat(state, runtime)
        var openChat = state.selection
        #expect(openChat == .chat("old"))
        let listed = Set(state.activeChats.map(\.id))
        #expect(listed == ["other", "new"])

        await state.reloadChats(forceFreshSnapshot: true)
        openChat = state.selection
        #expect(openChat == .chat("new"))
    }

    /// The chat that could not be found at first may turn out to be gone. If it is open, another one is
    /// shown then; if it is not, what was waiting in it goes.
    @Test(arguments: [true, false])
    func aChatThatTurnsOutToBeGoneIsCleanedUp(isOpen: Bool) async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: isOpen ? "old" : "other")
        if !isOpen {
            await Self.failToSend("Not sent", in: "old", state, runtime)
        }
        runtime.groups.removeAll { $0.groupIdHex == "old" }

        await Self.reloadWithoutFindingOldChat(state, runtime)
        await state.reloadChats(forceFreshSnapshot: true)

        let openChat = state.selection
        #expect(openChat == .chat("other"))
        let waiting = state.outgoingMessages.byChat
        #expect(waiting.isEmpty)
    }

    /// A chat can be open before the list has it, from a notification for instance. A list read
    /// before the chat was there does not close it.
    @Test func aNewChatStaysOpenWhenAnOlderListArrives() async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "other")
        let olderList = try await runtime.presentedChatList(accountRef: Self.alice.label, includeArchived: true)
        runtime.groups.append(Self.makeGroup(groupIdHex: "late", name: "late", adminId: Self.alice.accountIdHex))
        state.selection = .chat("late")

        await state.applyPresentedChatListSnapshot(olderList, account: AccountItem(summary: Self.alice))

        let openChat = state.selection
        #expect(openChat == .chat("late"))
    }

    /// Without its row an open chat has no composer, and so nothing to stop a recording with.
    @Test func aRecordingEndsWhenTheOpenChatLosesItsRow() async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "old")
        state.isRecordingVoiceMessage = true
        Self.replaceOldChat(in: runtime)

        await Self.reloadWithoutFindingOldChat(state, runtime)

        let isRecording = state.isRecordingVoiceMessage
        #expect(!isRecording)
    }

    /// A notification can be older than the replacement.
    @Test func aNotificationForAReplacedChatOpensTheNewOne() async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "other")
        Self.replaceOldChat(in: runtime)
        await state.reloadChats(forceFreshSnapshot: true)
        let openChat = state.selection
        #expect(openChat == .chat("other"))

        state.handleNotificationResponse([
            "groupIdHex": "old", "accountIdHex": Self.alice.accountIdHex, "accountRef": Self.alice.label,
        ])

        #expect(await waitFor { state.selection == .chat("new") })
    }

    /// Reopen Last Chat finds a chat that was replaced after this account last showed it.
    @Test func theChatToReopenIsFoundUnderItsNewId() async throws {
        let runtime = Self.runtimeWithTwoChats()
        Self.replaceOldChat(in: runtime)
        let lastChats = InMemoryChatRestorationStore(
            isEnabled: true, targetsByAccount: [Self.alice.accountIdHex: "old"])
        let state = WorkspaceState(chatRestorationStore: lastChats, clientFactory: { runtime })

        await state.bootstrap()

        let openChat = state.selection
        #expect(openChat == .chat("new"))
    }

    /// What was not sent goes with its chat although another one is open, and so does what was typed
    /// in it a moment before, too late to be in the draft MDK moves. A read that fails says nothing
    /// about the chat, so both wait until MDK can say where it went.
    @Test(arguments: [false, true])
    func whatWasNotSentInAChatInTheBackgroundIsKeptInTheNewOne(firstReadFails: Bool) async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "other")
        let oldKey = Self.draftKey("old")
        await Self.failToSend("Not sent", in: "old", state, runtime)
        state.draftTextByConversation[oldKey] = "Typed just now"
        state.composerDraftDidChange(for: oldKey)

        Self.replaceOldChat(in: runtime)
        if firstReadFails { await Self.reloadWithoutFindingOldChat(state, runtime) }
        await state.reloadChats(forceFreshSnapshot: true)
        await state.flushComposerDraftPersistence()

        let waiting = state.outgoingMessages.byChat[Self.draftKey("new")]?.map(\.text)
        #expect(waiting == ["Not sent"])
        #expect(
            runtime.storedMessageDraft(accountRef: Self.alice.label, groupIdHex: "new")?.content == "Typed just now")
        let openChat = state.selection
        #expect(openChat == .chat("other"))
    }

    /// To MDK both ids name one draft. A save that is still on its way when the chat is replaced must
    /// not bring back what has been sent from the new chat since.
    @Test func aMessageSentFromTheNewChatDoesNotComeBackAsADraft() async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "old")
        runtime.messageDraftReadGateEnabled = true
        state.draftText = "Hello"
        #expect(await waitFor { runtime.didReachMessageDraftReadGate })
        let earlierSave = state.composerDraftPersistenceTasks[Self.draftKey("old")]
        Self.replaceOldChat(in: runtime)
        await state.reloadChats(forceFreshSnapshot: true)

        let sending = Task { @MainActor in await state.sendDraft() }
        // Sending clears the draft. That has to wait for the earlier save, so this runs out.
        _ = await waitFor(attempts: 20) { !runtime.syncCallThreadRecord("clearMessageDraftIfRevision").isEmpty }
        runtime.releaseMessageDraftReadGate()
        await earlierSave?.value
        await sending.value

        #expect(runtime.publishedTexts.map(\.text) == ["Hello"])
        #expect(runtime.storedMessageDraft(accountRef: Self.alice.label, groupIdHex: "new") == nil)
    }

    /// The new chat is in the list, and can be used, while MDK cannot say yet that it took the place of
    /// the old one. The draft it was opened with, and that was sent from it, does not come back then.
    @Test func aDraftSentFromTheNewChatDoesNotComeBackOnceTheOldOneIsFound() async throws {
        let runtime = Self.runtimeWithTwoChats()
        let state = try await Self.launch(runtime, showing: "old")
        state.draftText = "Hello"
        Self.replaceOldChat(in: runtime)
        await Self.reloadWithoutFindingOldChat(state, runtime)
        await state.flushComposerDraftPersistence()

        let newChat = state.activeChats.first { $0.id == "new" }
        state.selectChat(try #require(newChat))
        await state.restoreComposerDraftIfNeeded(accountId: Self.alice.label, groupIdHex: "new")
        await state.sendDraft()
        await state.reloadChats(forceFreshSnapshot: true)
        await state.flushComposerDraftPersistence()

        #expect(runtime.publishedTexts.map(\.text) == ["Hello"])
        let composer = state.draftText
        #expect(composer.isEmpty)
        #expect(runtime.storedMessageDraft(accountRef: Self.alice.label, groupIdHex: "new") == nil)
    }

    /// Only the translation settings still name the old chat, so nothing in memory moves with it. MDK can say
    /// late where it went, when a sent message is already being edited in the new chat and the draft of that
    /// one is still being read.
    @Test func anEditInTheNewChatOutlivesALateMoveOfTheTranslationChoice() async throws {
        let runtime = Self.runtimeWithTwoChats()
        Self.replaceOldChat(in: runtime)
        let settings = MessageTranslationSettingsFileStore(storageRootPath: runtime.storageRootPath)
        try settings.write(
            MessageTranslationSettingsRecord(automaticByChat: ["old": false]), forAccountId: Self.alice.label)
        runtime.presentedChatListRowError = FakeMarmotRuntimeError.unused
        let state = try await Self.launch(runtime, showing: "new")
        #expect(try settings.load(forAccountId: Self.alice.label)?.automaticByChat == ["old": false])

        runtime.messageDraftReadGateEnabled = true
        defer { runtime.releaseMessageDraftReadGate() }
        let restore = Task { @MainActor in
            await state.restoreComposerDraftIfNeeded(accountId: Self.alice.label, groupIdHex: "new")
        }
        try #require(await waitFor { runtime.didReachMessageDraftReadGate })
        state.startEditingMessage(
            MessageItem(id: "sent", senderName: "Alice", body: "Sent text", sentAt: .now, isOutgoing: true))
        try #require(state.editingMessageContext?.targetMessageId == "sent")

        runtime.presentedChatListRowError = nil
        await state.reloadChats(forceFreshSnapshot: true)

        #expect(try settings.load(forAccountId: Self.alice.label)?.automaticByChat == ["new": false])
        let restoreAfterMove = state.composerDraftRestores[Self.draftKey("new")]
        #expect(restoreAfterMove != nil && restoreAfterMove != .settled)
        #expect(state.editingMessageContext?.targetMessageId == "sent")
        #expect(state.draftText == "Sent text")

        runtime.releaseMessageDraftReadGate()
        await restore.value
        #expect(state.editingMessageContext?.targetMessageId == "sent")
        #expect(state.draftText == "Sent text")
    }

    /// A chat that is replaced takes the messages still going out of it along. They have to finish
    /// in the new chat: each text shows there how it ended, and the ones waiting their turn still go
    /// out, in the order they were sent.
    @Test(arguments: [true, false])
    func textsGoingOutOfAReplacedChatFinishInTheNewOne(areRefused: Bool) async throws {
        let (state, account, runtime) = try await Self.openChatAboutToBeReplaced(refusingSends: areRefused)

        for text in ["First", "Second"] {
            state.outgoingMessages.send(
                PendingOutgoingMessage(text: text), to: "old", from: account, client: runtime)
        }
        await runtime.messageActionGate.waitUntilReached()
        await state.reloadChats(forceFreshSnapshot: true)
        let sending = state.outgoingMessages.send(
            PendingOutgoingMessage(text: "Third"), to: "new", from: account, client: runtime)
        runtime.releaseMessageActionGate()
        await sending.value

        #expect(runtime.publishedTexts.map(\.text) == ["First", "Second", "Third"])
        #expect(runtime.publishedTexts.map(\.groupIdHex) == ["old", "new", "new"])
        let waiting = state.outgoingMessages.byChat[Self.draftKey("new")] ?? []
        #expect(waiting.map(\.text) == ["First", "Second", "Third"])
        #expect(waiting.allSatisfy { areRefused ? $0.isFailed : $0.state == .admitted })
    }

    /// The same for an attachment whose upload outlasts the chat it was sent from.
    @Test(arguments: [true, false])
    func aPhotoGoingOutOfAReplacedChatFinishesInTheNewOne(isRefused: Bool) async throws {
        let (state, account, runtime) = try await Self.openChatAboutToBeReplaced(refusingSends: isRefused)
        let photo = PendingOutgoingMessage(
            text: "",
            attachments: [PendingMediaAttachment(fileName: "a.png", mediaType: "image/png", data: Data([1]), dim: nil)])

        let sending = state.outgoingMessages.send(photo, to: "old", from: account, client: runtime)
        await runtime.messageActionGate.waitUntilReached()
        await state.reloadChats(forceFreshSnapshot: true)
        runtime.releaseMessageActionGate()
        await sending.value

        let waiting = state.outgoingMessages.byChat[Self.draftKey("new")] ?? []
        #expect(waiting.map(\.id) == [photo.id])
        #expect(waiting.allSatisfy { isRefused ? $0.isFailed : $0.state == .admitted })
    }

    /// Leaves a text in a chat that could not be sent.
    private static func failToSend(
        _ text: String, in chatId: String, _ state: WorkspaceState, _ runtime: FakeMarmotRuntime
    ) async {
        runtime.sendTextError = MarmotKitError.NoUsableRelay
        await state.outgoingMessages.send(
            PendingOutgoingMessage(text: text), to: chatId, from: AccountItem(summary: alice), client: runtime
        ).value
        runtime.sendTextError = nil
    }

    /// An open chat that MDK has replaced, which the next chat list says. The first message sent out
    /// of it is held in the core until the test lets it go.
    private static func openChatAboutToBeReplaced(
        refusingSends: Bool
    ) async throws -> (state: WorkspaceState, account: AccountItem, runtime: FakeMarmotRuntime) {
        let runtime = runtimeWithTwoChats()
        let state = try await launch(runtime, showing: "old")
        replaceOldChat(in: runtime)
        if refusingSends {
            runtime.sendTextError = MarmotKitError.NoUsableRelay
            runtime.sendMediaAttachmentsError = MarmotKitError.NoUsableRelay
        }
        runtime.messageActionGateEnabled = true
        return (state, AccountItem(summary: alice), runtime)
    }

    private static let alice = makeAccountSummary(label: "Alice", accountIdHex: String(repeating: "a", count: 64))

    private static func draftKey(_ chatId: String) -> WorkspaceState.ComposerDraftKey {
        WorkspaceState.ComposerDraftKey(accountId: alice.label, chatId: chatId)
    }

    private static func runtimeWithTwoChats() -> FakeMarmotRuntime {
        let runtime = FakeMarmotRuntime(accounts: [alice])
        runtime.groups = ["other", "old"].map { makeGroup(groupIdHex: $0, name: $0, adminId: alice.accountIdHex) }
        // The more recent chat, which the app falls back to when the one to show is gone.
        runtime.installMessages(
            [
                appMessage(
                    id: "latest", groupIdHex: "other", sender: alice.accountIdHex, plaintext: "Hi", kind: 9,
                    recordedAt: 1_700_000_000)
            ],
            groupIdHex: "other"
        )
        return runtime
    }

    /// From here on MDK lists "new" in place of "old", and answers for the old id with the new chat.
    private static func replaceOldChat(in runtime: FakeMarmotRuntime) {
        runtime.groups = ["other", "new"].map { makeGroup(groupIdHex: $0, name: $0, adminId: alice.accountIdHex) }
        runtime.reinitSuccessorIds = ["old": "new"]
    }

    /// A list that arrives while MDK cannot say where the old chat went.
    private static func reloadWithoutFindingOldChat(_ state: WorkspaceState, _ runtime: FakeMarmotRuntime) async {
        runtime.presentedChatListRowError = FakeMarmotRuntimeError.unused
        await state.reloadChats(forceFreshSnapshot: true)
        runtime.presentedChatListRowError = nil
    }

    private static func launch(
        _ runtime: FakeMarmotRuntime, showing chatId: String, records: HiddenMessageRecords = .init([:])
    ) async throws -> WorkspaceState {
        let state = WorkspaceState(hiddenMessageStore: records, clientFactory: { runtime })
        await state.bootstrap()
        let chat = state.activeChats.first { $0.id == chatId }
        state.selectChat(try #require(chat))
        return state
    }

    /// Alice's records of the messages deleted from this Mac, on a disk that can refuse a write.
    private final class HiddenMessageRecords: HiddenMessageStoring {
        private(set) var byChat: [String: Set<String>]
        var refusesWrites = false

        init(_ byChat: [String: Set<String>]) {
            self.byChat = byChat
        }

        func loadAll() -> [HiddenMessageScope: Set<String>] {
            Dictionary(
                uniqueKeysWithValues: byChat.map { (HiddenMessageScope(accountId: "Alice", groupIdHex: $0), $1) })
        }

        func write(_ messageIds: Set<String>, for scope: HiddenMessageScope) throws {
            if refusesWrites { throw CocoaError(.fileWriteOutOfSpace) }
            byChat[scope.groupIdHex] = messageIds
        }

        func remove(for scope: HiddenMessageScope) { byChat[scope.groupIdHex] = nil }
        func removeAll() { byChat = [:] }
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
        runtime.deviceLinking.nextActionError = MarmotKitError.Refused(code: "device_group_busy")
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
}
