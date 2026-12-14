//
//  MentionNotificationPolicyTests.swift
//  whitenoise-macTests
//
//  Deterministic tests for #1338: per-chat Only Direct Mentions notifications.
//

import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

struct MentionNotificationPolicyTests: WorkspaceTestSupport {
    private static let aliceAccount = AccountSummaryFfi(
        label: "Alice Account",
        accountIdHex: String(repeating: "a", count: 64),
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )

    private static let bobAccount = AccountSummaryFfi(
        label: "Bob Account",
        accountIdHex: String(repeating: "b", count: 64),
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )

    // MARK: - Pure policy

    @Test func policyAllAllowsEveryTrigger() {
        let triggers: [(NotificationTriggerFfi, Bool)] = [
            (.newMessage, false),
            (.newMessage, true),
            (.groupInvite, false),
            (.removedFromGroup, false),
            (.madeAdmin, false),
            (.removedAsAdmin, false),
        ]
        for (trigger, isMention) in triggers {
            let update = makeUpdate(account: Self.aliceAccount, key: "k", trigger: trigger, isMention: isMention)
            #expect(ChatNotificationPolicy.shouldPost(update: update, mode: .all))
        }
    }

    @Test func policyDirectMentionsOnlyAdmitsDirectMentionsAndSafetyBoundariesOnly() {
        let nonMention = makeUpdate(account: Self.aliceAccount, key: "m1", trigger: .newMessage, isMention: false)
        let mention = makeUpdate(account: Self.aliceAccount, key: "m2", trigger: .newMessage, isMention: true)
        let selfMention = makeUpdate(
            account: Self.aliceAccount, key: "m3", trigger: .newMessage, isMention: true, isFromSelf: true
        )
        let invite = makeUpdate(account: Self.aliceAccount, key: "m4", trigger: .groupInvite, isMention: false)
        let removed = makeUpdate(account: Self.aliceAccount, key: "m5", trigger: .removedFromGroup, isMention: false)
        let madeAdmin = makeUpdate(account: Self.aliceAccount, key: "m6", trigger: .madeAdmin, isMention: false)
        let removedAdmin = makeUpdate(account: Self.aliceAccount, key: "m7", trigger: .removedAsAdmin, isMention: false)

        #expect(!ChatNotificationPolicy.shouldPost(update: nonMention, mode: .directMentionsOnly))
        #expect(ChatNotificationPolicy.shouldPost(update: mention, mode: .directMentionsOnly))
        #expect(!ChatNotificationPolicy.shouldPost(update: selfMention, mode: .directMentionsOnly))
        #expect(ChatNotificationPolicy.shouldPost(update: invite, mode: .directMentionsOnly))
        #expect(ChatNotificationPolicy.shouldPost(update: removed, mode: .directMentionsOnly))
        #expect(!ChatNotificationPolicy.shouldPost(update: madeAdmin, mode: .directMentionsOnly))
        #expect(!ChatNotificationPolicy.shouldPost(update: removedAdmin, mode: .directMentionsOnly))
    }

    // MARK: - Store persistence & isolation

    @MainActor
    @Test func modeStorePersistsAcrossRelaunchesAndIsolatesAccounts() throws {
        let root = TestStorageRoot.isolated.resolvedPath()
        let first = ChatNotificationModeStore(storageRootPath: root)

        #expect(first.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .all)

        first.setMode(
            .directMentionsOnly,
            accountIdHex: Self.aliceAccount.accountIdHex.uppercased(),
            groupIdHex: "CHAT-1"
        )

        #expect(first.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .directMentionsOnly)
        #expect(first.mode(accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-1") == .all)

        let relaunched = ChatNotificationModeStore(storageRootPath: root)
        #expect(
            relaunched.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .directMentionsOnly
        )
        #expect(relaunched.mode(accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-1") == .all)

        relaunched.setMode(.all, accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1")
        let afterReset = ChatNotificationModeStore(storageRootPath: root)
        #expect(afterReset.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .all)
    }

    @MainActor
    @Test func clearAndRemoveAllErasePersistedModes() throws {
        let root = TestStorageRoot.isolated.resolvedPath()
        let store = ChatNotificationModeStore(storageRootPath: root)
        store.setMode(.directMentionsOnly, accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1")
        store.setMode(.directMentionsOnly, accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-1")

        store.clear(accountIdHex: Self.aliceAccount.accountIdHex)
        let afterClearAlice = ChatNotificationModeStore(storageRootPath: root)
        #expect(afterClearAlice.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .all)
        #expect(
            afterClearAlice.mode(accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-1")
                == .directMentionsOnly
        )

        afterClearAlice.removeAll()
        let afterEraseAll = ChatNotificationModeStore(storageRootPath: root)
        #expect(afterEraseAll.mode(accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-1") == .all)
    }

    // MARK: - Delivery gating & existing policies

    @MainActor
    @Test func directMentionsOnlySilencesOrdinaryGroupMessagesWhileAllowingMentionsAndOtherChats() async throws {
        let runtime = FakeMarmotRuntime(accounts: [Self.aliceAccount, Self.bobAccount])
        runtime.notificationSettingsByAccountRef[Self.aliceAccount.label] = NotificationSettingsFfi(
            accountRef: Self.aliceAccount.label,
            accountIdHex: Self.aliceAccount.accountIdHex,
            localNotificationsEnabled: true,
            nativePushEnabled: false
        )
        runtime.notificationSettingsByAccountRef[Self.bobAccount.label] = NotificationSettingsFfi(
            accountRef: Self.bobAccount.label,
            accountIdHex: Self.bobAccount.accountIdHex,
            localNotificationsEnabled: true,
            nativePushEnabled: false
        )
        var group1 = makeGroup(groupIdHex: "group-1")
        group1.name = "Engineering"
        var group2 = makeGroup(groupIdHex: "group-2")
        group2.name = "Design"
        runtime.installGroups([group1, group2])

        let notifications = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notifications,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await state.bootstrap()
        state.notificationPreviewMode = .senderOnly

        let store = ChatNotificationModeStore(storageRootPath: runtime.storageRootPath)
        store.setMode(.directMentionsOnly, accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "group-1")

        // Ordinary group-1 message for Alice is silenced without leaking a roster read.
        await state.handleNotificationUpdate(
            makeUpdate(
                account: Self.aliceAccount,
                key: "alice-g1-ordinary",
                groupIdHex: "group-1",
                isDm: false,
                groupName: "Engineering",
                isMention: false,
                previewText: "General chatter @npub1fake"
            )
        )
        #expect(notifications.postedRequests.isEmpty)

        // Direct mention in group-1 rings with sender-only privacy honored.
        await state.handleNotificationUpdate(
            makeUpdate(
                account: Self.aliceAccount,
                key: "alice-g1-mention",
                groupIdHex: "group-1",
                isDm: false,
                groupName: "Engineering",
                isMention: true,
                previewText: "Please review PR"
            )
        )
        #expect(notifications.postedRequests.count == 1)
        #expect(notifications.postedRequests.first?.identifier == "alice-g1-mention")
        #expect(notifications.postedRequests.first?.body == "Alice")
        #expect(notifications.postedRequests.first?.body.contains("Please review PR") == false)

        // Alice's other chat (group-2) and Bob's own copy of group-1 keep normal delivery.
        await state.handleNotificationUpdate(
            makeUpdate(
                account: Self.aliceAccount,
                key: "alice-g2-ordinary",
                groupIdHex: "group-2",
                isDm: false,
                groupName: "Design",
                isMention: false,
                previewText: "New mockup"
            )
        )
        await state.handleNotificationUpdate(
            makeUpdate(
                account: Self.bobAccount,
                key: "bob-g1-ordinary",
                groupIdHex: "group-1",
                isDm: false,
                groupName: "Engineering",
                isMention: false,
                previewText: "General chatter"
            )
        )
        #expect(
            notifications.postedRequests.map(\.identifier) == [
                "alice-g1-mention", "alice-g2-ordinary", "bob-g1-ordinary",
            ])
    }

    @MainActor
    @Test func directMentionsOnlyStillHonorsAccountSettingsArchiveAndPermissions() async throws {
        let runtime = FakeMarmotRuntime(accounts: [Self.aliceAccount])
        var archivedGroup = makeGroup(groupIdHex: "archived-chat")
        archivedGroup.archived = true
        let activeGroup = makeGroup(groupIdHex: "active-chat")
        runtime.installGroups([archivedGroup, activeGroup])

        let notifications = FakeLocalNotificationCenter(status: .authorized)
        var appActive = false
        let state = WorkspaceState(
            localNotificationCenter: notifications,
            appActivityProvider: { appActive },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        let store = ChatNotificationModeStore(storageRootPath: runtime.storageRootPath)
        store.setMode(.directMentionsOnly, accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "archived-chat")
        store.setMode(.directMentionsOnly, accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "active-chat")

        // 1. Account-level notifications disabled suppresses even direct mentions.
        runtime.notificationSettingsByAccountRef[Self.aliceAccount.label] = NotificationSettingsFfi(
            accountRef: Self.aliceAccount.label,
            accountIdHex: Self.aliceAccount.accountIdHex,
            localNotificationsEnabled: false,
            nativePushEnabled: false
        )
        await state.handleNotificationUpdate(
            makeUpdate(
                account: Self.aliceAccount,
                key: "disabled-mention",
                groupIdHex: "active-chat",
                isDm: false,
                isMention: true
            )
        )
        #expect(notifications.postedRequests.isEmpty)

        // 2. Archived chat suppresses direct mentions.
        runtime.notificationSettingsByAccountRef[Self.aliceAccount.label] = NotificationSettingsFfi(
            accountRef: Self.aliceAccount.label,
            accountIdHex: Self.aliceAccount.accountIdHex,
            localNotificationsEnabled: true,
            nativePushEnabled: false
        )
        await state.handleNotificationUpdate(
            makeUpdate(
                account: Self.aliceAccount,
                key: "archived-mention",
                groupIdHex: "archived-chat",
                isDm: false,
                isMention: true
            )
        )
        #expect(notifications.postedRequests.isEmpty)

        // 3. Visible active conversation suppresses direct mentions.
        appActive = true
        state.selectChat(
            ChatItem(
                id: "active-chat",
                title: "Active",
                subtitle: "",
                preview: "",
                updatedAt: nil,
                avatarSeed: "active-chat",
                pictureURL: nil,
                unreadCount: 0
            )
        )
        await state.handleNotificationUpdate(
            makeUpdate(
                account: Self.aliceAccount,
                key: "visible-mention",
                groupIdHex: "active-chat",
                isDm: false,
                isMention: true
            )
        )
        #expect(notifications.postedRequests.isEmpty)

        // 4. Permission denied suppresses direct mentions.
        let deniedNotifications = FakeLocalNotificationCenter(status: .denied)
        let deniedRuntime = FakeMarmotRuntime(accounts: [Self.aliceAccount])
        deniedRuntime.notificationSettingsByAccountRef[Self.aliceAccount.label] = NotificationSettingsFfi(
            accountRef: Self.aliceAccount.label,
            accountIdHex: Self.aliceAccount.accountIdHex,
            localNotificationsEnabled: true,
            nativePushEnabled: false
        )
        deniedRuntime.installGroups([activeGroup])
        let deniedState = WorkspaceState(
            localNotificationCenter: deniedNotifications,
            appActivityProvider: { false },
            clientFactory: { deniedRuntime }
        )
        await deniedState.bootstrap()
        ChatNotificationModeStore(storageRootPath: deniedRuntime.storageRootPath).setMode(
            .directMentionsOnly,
            accountIdHex: Self.aliceAccount.accountIdHex,
            groupIdHex: "active-chat"
        )
        await deniedState.handleNotificationUpdate(
            makeUpdate(
                account: Self.aliceAccount,
                key: "denied-mention",
                groupIdHex: "active-chat",
                isDm: false,
                isMention: true
            )
        )
        #expect(deniedNotifications.postedRequests.isEmpty)
    }

    // MARK: - Timed mute, unmute, actions & cleanup

    @MainActor
    @Test func mutePreservesMentionsModeAndSelectingMentionsClearsMuteOnSuccess() async throws {
        let runtime = FakeMarmotRuntime(accounts: [Self.aliceAccount])
        let group = makeGroup(groupIdHex: "chat-1")
        runtime.installGroups([group])

        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        await state.reloadChats(forceFreshSnapshot: true)

        let mutedChat = ChatItem(
            id: "chat-1",
            title: "Group",
            subtitle: "",
            preview: "",
            updatedAt: nil,
            avatarSeed: "chat-1",
            pictureURL: nil,
            unreadCount: 0,
            muted: true,
            mutedUntilMs: 1_900_000_000_000
        )
        let unmutedChat = ChatItem(
            id: "chat-1",
            title: "Group",
            subtitle: "",
            preview: "",
            updatedAt: nil,
            avatarSeed: "chat-1",
            pictureURL: nil,
            unreadCount: 0,
            muted: false
        )
        let store = ChatNotificationModeStore(storageRootPath: runtime.storageRootPath)
        let notificationModes = AccountChatNotificationModes(
            accountIdHex: Self.aliceAccount.accountIdHex,
            store: store
        )

        // Failure to clear MDK mute must not claim mentions-only mode was activated.
        runtime.clearChatMutedError = FakeMarmotRuntimeError.unused
        await ChatNotificationActions.selectDirectMentionsOnly(
            chat: mutedChat,
            workspace: state,
            notificationModes: notificationModes
        )
        #expect(runtime.clearChatMutedCallCount == 1)
        #expect(notificationModes.mode(for: "chat-1") == .all)
        #expect(store.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .all)
        #expect(state.backgroundStatus != nil)

        // Successful unmute switches to .directMentionsOnly cleanly.
        runtime.clearChatMutedError = nil
        await ChatNotificationActions.selectDirectMentionsOnly(
            chat: mutedChat,
            workspace: state,
            notificationModes: notificationModes
        )
        #expect(runtime.clearChatMutedCallCount == 2)
        #expect(notificationModes.mode(for: "chat-1") == .directMentionsOnly)
        #expect(store.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .directMentionsOnly)

        // Timed mute preserves .directMentionsOnly underneath; unmute restores it.
        await ChatNotificationActions.mute(chat: unmutedChat, duration: 3_600, workspace: state)
        #expect(runtime.setChatMutedCallCount == 1)
        #expect(notificationModes.mode(for: "chat-1") == .directMentionsOnly)
        #expect(store.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .directMentionsOnly)

        await ChatNotificationActions.unmute(chat: mutedChat, workspace: state)
        #expect(runtime.clearChatMutedCallCount == 3)
        #expect(notificationModes.mode(for: "chat-1") == .directMentionsOnly)
        #expect(store.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .directMentionsOnly)

        // Selecting All clears to .all on an unmuted chat without invoking clearChatMuted.
        await ChatNotificationActions.selectAll(
            chat: unmutedChat,
            workspace: state,
            notificationModes: notificationModes
        )
        #expect(runtime.clearChatMutedCallCount == 3)
        #expect(notificationModes.mode(for: "chat-1") == .all)
        #expect(store.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .all)
    }

    @MainActor
    @Test func accountScopeOwnsAndDisposesPerAccountNotificationModes() async throws {
        let runtime = FakeMarmotRuntime(accounts: [Self.aliceAccount, Self.bobAccount])
        let store = ChatNotificationModeStore(storageRootPath: runtime.storageRootPath)
        store.setMode(.directMentionsOnly, accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-alice")
        store.setMode(.directMentionsOnly, accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-bob")

        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let session = SessionState()

        await session.activate(account: state.activeAccount, runtime: state.client, connectivityAvailable: false)
        weak var weakAliceModes: AccountChatNotificationModes? = session.accountScope?.chatNotificationModes
        #expect(weakAliceModes?.mode(for: "chat-alice") == .directMentionsOnly)
        #expect(weakAliceModes?.mode(for: "chat-bob") == .all)

        let bobItem = try #require(state.accounts.first { $0.accountIdHex == Self.bobAccount.accountIdHex })
        await session.activate(account: bobItem, runtime: state.client, connectivityAvailable: false)
        #expect(weakAliceModes == nil)
        #expect(session.accountScope?.chatNotificationModes.mode(for: "chat-bob") == .directMentionsOnly)
        #expect(session.accountScope?.chatNotificationModes.mode(for: "chat-alice") == .all)
        await session.deactivate()
    }

    @MainActor
    @Test func selectingMentionsAcrossAccountSwitchPersistsAfterUnmuteAndDropsIfAccountRemoved() async throws {
        // Part A: switching accounts while `clearChatMuted` is suspended still persists `.directMentionsOnly`
        // for the originating account once the unmute succeeds.
        let switchRuntime = FakeMarmotRuntime(accounts: [Self.aliceAccount, Self.bobAccount])
        let state = WorkspaceState(clientFactory: { switchRuntime })
        await state.bootstrap()
        let bobItem = try #require(state.accounts.first { $0.accountIdHex == Self.bobAccount.accountIdHex })

        let session = SessionState()
        await session.activate(account: state.activeAccount, runtime: state.client, connectivityAvailable: false)
        let aliceModes = session.accountScope?.chatNotificationModes

        let mutedChat = ChatItem(
            id: "chat-switch",
            title: "Group",
            subtitle: "",
            preview: "",
            updatedAt: nil,
            avatarSeed: "chat-switch",
            pictureURL: nil,
            unreadCount: 0,
            muted: true
        )

        switchRuntime.clearChatMutedGate.isEnabled = true
        defer { switchRuntime.clearChatMutedGate.release() }
        let actionTask = Task {
            await ChatNotificationActions.selectDirectMentionsOnly(
                chat: mutedChat,
                workspace: state,
                notificationModes: aliceModes
            )
        }
        await Self.waitUntil(timeout: .seconds(2)) { switchRuntime.clearChatMutedGate.didReach }
        #expect(switchRuntime.clearChatMutedGate.didReach)

        state.switchActiveAccount(bobItem, finalSelection: nil)
        await session.activate(account: bobItem, runtime: state.client, connectivityAvailable: false)
        #expect(state.activeAccount?.accountIdHex == Self.bobAccount.accountIdHex)

        switchRuntime.clearChatMutedGate.release()
        await actionTask.value

        let switchStore = ChatNotificationModeStore(storageRootPath: switchRuntime.storageRootPath)
        #expect(
            switchStore.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-switch")
                == .directMentionsOnly)
        #expect(switchStore.mode(accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-switch") == .all)

        // Part B: removing the originating account while `clearChatMuted` is suspended must not recreate
        // cleared preferences after the unmute returns.
        let removeRuntime = FakeMarmotRuntime(accounts: [Self.aliceAccount, Self.bobAccount])
        let removeState = WorkspaceState(clientFactory: { removeRuntime })
        await removeState.bootstrap()
        let aliceRemoveItem = try #require(
            removeState.accounts.first { $0.accountIdHex == Self.aliceAccount.accountIdHex }
        )

        removeRuntime.clearChatMutedGate.isEnabled = true
        defer { removeRuntime.clearChatMutedGate.release() }
        let removeActionTask = Task {
            await ChatNotificationActions.selectDirectMentionsOnly(
                chat: mutedChat,
                workspace: removeState,
                notificationModes: AccountChatNotificationModes(
                    accountIdHex: Self.aliceAccount.accountIdHex,
                    storageRootPath: removeRuntime.storageRootPath
                )
            )
        }
        await Self.waitUntil(timeout: .seconds(2)) { removeRuntime.clearChatMutedGate.didReach }
        #expect(removeRuntime.clearChatMutedGate.didReach)

        _ = await removeState.removeAccount(aliceRemoveItem, errorTarget: .none)
        removeRuntime.clearChatMutedGate.release()
        await removeActionTask.value

        let removeStore = ChatNotificationModeStore(storageRootPath: removeRuntime.storageRootPath)
        #expect(removeStore.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-switch") == .all)
    }

    @MainActor
    @Test func accountRemovalEntryPointsAndDeleteAllDataClearNotificationModes() async throws {
        let alice2 = AccountSummaryFfi(
            label: "Alice Two",
            accountIdHex: String(repeating: "c", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: true
        )
        let runtime = FakeMarmotRuntime(accounts: [Self.aliceAccount, Self.bobAccount, alice2])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let root = runtime.storageRootPath

        let store = ChatNotificationModeStore(storageRootPath: root)
        store.setMode(.directMentionsOnly, accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1")
        store.setMode(.directMentionsOnly, accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-1")
        store.setMode(.directMentionsOnly, accountIdHex: alice2.accountIdHex, groupIdHex: "chat-1")

        // 1. Settings -> Delete Profile adapter
        let remover = DeleteProfileRemoval.remover(for: state)
        let bobItem = try #require(state.accounts.first { $0.accountIdHex == Self.bobAccount.accountIdHex })
        let error = await remover(bobItem)
        #expect(error == nil)

        // 2. Unlinked account -> AccountExit.removeUnlinkedAccount (`workspace.removeAccount`)
        let removal = await AccountExit.removeUnlinkedAccount(accountIdHex: alice2.accountIdHex, in: state)
        #expect(removal.leftBehind == nil)

        let afterPartialRemovals = ChatNotificationModeStore(storageRootPath: root)
        #expect(afterPartialRemovals.mode(accountIdHex: Self.bobAccount.accountIdHex, groupIdHex: "chat-1") == .all)
        #expect(afterPartialRemovals.mode(accountIdHex: alice2.accountIdHex, groupIdHex: "chat-1") == .all)
        #expect(
            afterPartialRemovals.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1")
                == .directMentionsOnly
        )

        // 3. Direct Sign Out Wipe (`SignOutSheet` calls `workspace.removeAccount`) / Delete All Data
        await state.deleteAllData()
        let afterEraseAll = ChatNotificationModeStore(storageRootPath: root)
        #expect(afterEraseAll.mode(accountIdHex: Self.aliceAccount.accountIdHex, groupIdHex: "chat-1") == .all)
    }

    @MainActor
    @Test func quickActionsPillReflectsAllMentionsAndMutedStates() async throws {
        let runtime = FakeMarmotRuntime(accounts: [Self.aliceAccount])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let session = SessionState()
        await session.activate(account: state.activeAccount, runtime: state.client, connectivityAvailable: false)
        let unmutedChat = ChatItem(
            id: "chat-ui",
            title: "Design",
            subtitle: "",
            preview: "",
            updatedAt: nil,
            avatarSeed: "chat-ui",
            pictureURL: nil,
            unreadCount: 0,
            muted: false
        )
        let host = HostedViewWindow(
            GroupDetailsQuickActionsRow(
                chat: unmutedChat,
                groupIdHex: unmutedChat.id,
                isArchived: false,
                disappearingMessageSecs: 0,
                timerCapabilities: { nil }
            )
            .environment(state)
            .environment(session)
            .environment(\.locale, Locale(identifier: "en")),
            size: CGSize(width: 420, height: 110)
        )
        defer { host.close() }

        let initialDrawing = try #require(
            await host.settleDrawing { DrawnText.contains(L10n.string("Mute"), in: $0) }
        )
        #expect(!DrawnText.contains(L10n.string("Mentions"), in: initialDrawing))

        session.accountScope?.chatNotificationModes.setMode(.directMentionsOnly, groupIdHex: unmutedChat.id)
        let mentionsDrawing = try #require(
            await host.settleDrawing { DrawnText.contains(L10n.string("Mentions"), in: $0) }
        )
        #expect(DrawnText.contains(L10n.string("Mentions"), in: mentionsDrawing))

        let mutedChat = ChatItem(
            id: "chat-ui",
            title: "Design",
            subtitle: "",
            preview: "",
            updatedAt: nil,
            avatarSeed: "chat-ui",
            pictureURL: nil,
            unreadCount: 0,
            muted: true
        )
        let mutedHost = HostedViewWindow(
            GroupDetailsQuickActionsRow(
                chat: mutedChat,
                groupIdHex: mutedChat.id,
                isArchived: false,
                disappearingMessageSecs: 0,
                timerCapabilities: { nil }
            )
            .environment(state)
            .environment(session)
            .environment(\.locale, Locale(identifier: "en")),
            size: CGSize(width: 420, height: 110)
        )
        defer { mutedHost.close() }

        let mutedDrawing = try #require(
            await mutedHost.settleDrawing { DrawnText.contains(L10n.string("Unmute"), in: $0) }
        )
        #expect(!DrawnText.contains(L10n.string("Mentions"), in: mutedDrawing))
        await session.deactivate()
    }

    // MARK: - Helpers

    private func makeUpdate(
        account: AccountSummaryFfi,
        key: String,
        groupIdHex: String = "group-1",
        isDm: Bool = false,
        groupName: String? = "Book club",
        trigger: NotificationTriggerFfi = .newMessage,
        isMention: Bool,
        isFromSelf: Bool = false,
        previewText: String? = "Hello"
    ) -> NotificationUpdateFfi {
        NotificationUpdateFfi(
            notificationKey: key,
            conversationKey: "\(account.accountIdHex):\(groupIdHex)",
            trigger: trigger,
            trafficClass: .standard,
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: groupIdHex,
            groupName: groupName,
            isDm: isDm,
            isMention: isMention,
            messageIdHex: "msg-\(key)",
            sender: NotificationUserFfi(
                accountIdHex: String(repeating: "f", count: 64),
                displayName: "Alice",
                pictureUrl: nil
            ),
            receiver: NotificationUserFfi(
                accountIdHex: account.accountIdHex,
                displayName: account.label,
                pictureUrl: nil
            ),
            previewText: previewText,
            sticker: nil,
            reactionEmoji: nil,
            reactedToPreview: nil,
            timestampMs: 1_700_000_000_000,
            isFromSelf: isFromSelf
        )
    }

    private func makeGroup(groupIdHex: String) -> AppGroupRecordFfi {
        var group = messageGroup()
        group.groupIdHex = groupIdHex
        group.name = "Group"
        group.admins = [Self.aliceAccount.accountIdHex]
        group.nostrGroupIdHex = "nostr-\(groupIdHex)"
        return group
    }
}
