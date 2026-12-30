import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing
import os

@testable import whitenoise_mac

@MainActor
struct ChatNotificationModeTests: WorkspaceTestSupport {
    private struct SimulatedError: Error, LocalizedError {
        let errorDescription: String?
    }

    private func makeNotificationUpdate(
        account: AccountSummaryFfi,
        notificationKey: String,
        groupIdHex: String,
        groupName: String = "Engineering",
        senderName: String = "Alice",
        previewText: String = "Hello everyone",
        isMention: Bool = false,
        isDm: Bool = false,
        trigger: NotificationTriggerFfi = .newMessage
    ) -> NotificationUpdateFfi {
        NotificationUpdateFfi(
            notificationKey: notificationKey,
            conversationKey: "\(account.accountIdHex):\(groupIdHex)",
            trigger: trigger,
            trafficClass: .standard,
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            groupIdHex: groupIdHex,
            groupName: groupName,
            isDm: isDm,
            isMention: isMention,
            messageIdHex: "msg-\(notificationKey)",
            sender: NotificationUserFfi(
                accountIdHex: String(repeating: "2", count: 64),
                displayName: senderName,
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
            isFromSelf: false
        )
    }

    @Test func directMentionsOnlySilencesOrdinaryMessagesAndDeliversDirectMentions() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        var busyGroup = messageGroup()
        busyGroup.groupIdHex = "busy-group"
        var otherGroup = messageGroup()
        otherGroup.groupIdHex = "other-group"
        runtime.installGroups([busyGroup, otherGroup])

        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        let saved = await controller.setMode(.directMentionsOnly, for: "busy-group")
        #expect(saved)
        #expect(controller.mode(for: "busy-group") == .directMentionsOnly)
        #expect(runtime.setChatNotificationModeCallCount == 1)
        #expect(runtime.setChatNotificationModeCalls.last?.mode == .directMentionsOnly)

        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        // Ordinary message in busy-group is silent.
        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "busy-ordinary",
                groupIdHex: "busy-group",
                previewText: "Anyone around?",
                isMention: false
            )
        )
        #expect(notificationCenter.postedRequests.isEmpty)

        // Direct mention in busy-group posts the permitted alert.
        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "busy-mention",
                groupIdHex: "busy-group",
                previewText: "@you please review this",
                isMention: true
            )
        )
        #expect(notificationCenter.postedRequests.map(\.identifier) == ["busy-mention"])

        // Independent chat keeps default `.all` behavior for ordinary messages.
        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "other-ordinary",
                groupIdHex: "other-group",
                previewText: "Regular chat update",
                isMention: false
            )
        )
        #expect(notificationCenter.postedRequests.map(\.identifier) == ["busy-mention", "other-ordinary"])
    }

    @Test func timedMuteSilencesMentionsAndRestoresDirectMentionsOnlyAfterExpiry() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let clock = OSAllocatedUnfairLock<Int64>(initialState: 1_700_000_000_000)
        runtime.chatNotificationNowMs = { clock.withLock { $0 } }
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        var group = messageGroup()
        group.groupIdHex = "team-group"
        runtime.installGroups([group])

        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        #expect(await controller.setMode(.directMentionsOnly, for: "team-group"))

        // Mute for 1 hour: preserves `.directMentionsOnly` while silencing direct mentions too.
        let oneHourLaterMs = clock.withLock { $0 + 3_600_000 }
        let muted = try runtime.setChatMuted(
            accountRef: account.label,
            groupIdHex: "team-group",
            mutedUntilMs: oneHourLaterMs
        )
        #expect(muted.muted)
        #expect(muted.mode == .directMentionsOnly)

        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "during-mute-mention",
                groupIdHex: "team-group",
                isMention: true
            )
        )
        #expect(notificationCenter.postedRequests.isEmpty)

        // Advance clock past mute expiry: MDK unmutes and restores `.directMentionsOnly`.
        clock.withLock { $0 = oneHourLaterMs + 1_000 }
        await controller.load(groupIdHex: "team-group", force: true)
        #expect(controller.settings(for: "team-group")?.muted == false)
        #expect(controller.mode(for: "team-group") == .directMentionsOnly)

        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "after-expiry-ordinary",
                groupIdHex: "team-group",
                isMention: false
            )
        )
        #expect(notificationCenter.postedRequests.isEmpty)

        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "after-expiry-mention",
                groupIdHex: "team-group",
                isMention: true
            )
        )
        #expect(notificationCenter.postedRequests.map(\.identifier) == ["after-expiry-mention"])
    }

    @Test func selectingModeWithClearMuteUnmutesAndRetainsModeIfUnmuteFails() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "muted-group",
            muted: true,
            mutedUntilMs: nil,
            mode: .all
        )

        var muteChangedCount = 0
        var backgroundErrors: [String] = []
        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime,
            onMuteChanged: { muteChangedCount += 1 },
            onBackgroundError: { backgroundErrors.append($0) }
        )

        // If unmuting fails after mode succeeds, the persisted mode stays visible and the error surfaces.
        runtime.clearChatMutedError = SimulatedError(errorDescription: "Storage busy")
        let partialResult = await controller.setMode(.directMentionsOnly, for: "muted-group", clearMuteIfNeeded: true)
        #expect(!partialResult)
        #expect(controller.mode(for: "muted-group") == .directMentionsOnly)
        #expect(controller.settings(for: "muted-group")?.muted == true)
        #expect(controller.mutationError(for: "muted-group") == "Storage busy")
        #expect(controller.failedTargetMode(for: "muted-group") == .directMentionsOnly)
        #expect(backgroundErrors == ["Storage busy"])
        #expect(muteChangedCount == 0)

        // Clearing the error and retrying finishes unmuting and clears the error.
        runtime.clearChatMutedError = nil
        let succeeded = await controller.setMode(.directMentionsOnly, for: "muted-group", clearMuteIfNeeded: true)
        #expect(succeeded)
        #expect(controller.settings(for: "muted-group")?.muted == false)
        #expect(controller.mode(for: "muted-group") == .directMentionsOnly)
        #expect(controller.mutationError(for: "muted-group") == nil)
        #expect(muteChangedCount == 1)
    }

    @Test func modePersistsAcrossRestartAndRemainsIsolatedPerAccount() async throws {
        let accountA = desktopAccount()
        let accountB = AccountSummaryFfi(
            label: "Second Account",
            accountIdHex: String(repeating: "b", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.notificationSettings = notificationSettings(for: accountA, localEnabled: true)
        var sharedGroup = messageGroup()
        sharedGroup.groupIdHex = "shared-group"
        runtime.installGroups([sharedGroup])

        // Account A selects Only Direct Mentions; Account B stays on All.
        let controllerA = ChatNotificationSettingsController(
            accountId: accountA.accountIdHex,
            accountRef: accountA.label,
            runtime: runtime
        )
        #expect(await controllerA.setMode(.directMentionsOnly, for: "shared-group"))

        // Simulated restart: a fresh controller reads MDK directly with no Mac-local store.
        let restartedControllerA = ChatNotificationSettingsController(
            accountId: accountA.accountIdHex,
            accountRef: accountA.label,
            runtime: runtime
        )
        await restartedControllerA.load(groupIdHex: "shared-group")
        #expect(restartedControllerA.mode(for: "shared-group") == .directMentionsOnly)

        // Account B has independent MDK preferences for the same group ID.
        let controllerB = ChatNotificationSettingsController(
            accountId: accountB.accountIdHex,
            accountRef: accountB.label,
            runtime: runtime
        )
        await controllerB.load(groupIdHex: "shared-group")
        #expect(controllerB.mode(for: "shared-group") == .all)

        // Switching accounts destroys the previous scope's controller state.
        restartedControllerA.stop()
        #expect(restartedControllerA.settings(for: "shared-group") == nil)

        // Notifications for background Account B still use Account B's `.all` setting while A is active.
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await state.bootstrap()
        #expect(state.activeAccount?.accountRef == accountA.label)

        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: accountA,
                notificationKey: "a-ordinary",
                groupIdHex: "shared-group",
                isMention: false
            )
        )
        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: accountB,
                notificationKey: "b-ordinary",
                groupIdHex: "shared-group",
                isMention: false
            )
        )
        #expect(notificationCenter.postedRequests.map(\.identifier) == ["b-ordinary"])
    }

    @Test func loadFailureAndMutationFailureSupportCleanRetry() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.chatNotificationSettingsError = SimulatedError(errorDescription: "Core unavailable")

        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        await controller.load(groupIdHex: "group-1")
        #expect(controller.loadState(for: "group-1") == .failed("Core unavailable"))

        runtime.chatNotificationSettingsError = nil
        await controller.load(groupIdHex: "group-1", force: true)
        #expect(controller.mode(for: "group-1") == .all)

        runtime.setChatNotificationModeError = SimulatedError(errorDescription: "Write failed")
        let failed = await controller.setMode(.directMentionsOnly, for: "group-1")
        #expect(!failed)
        #expect(controller.mode(for: "group-1") == .all)
        #expect(controller.mutationError(for: "group-1") == "Write failed")
        #expect(controller.failedTargetMode(for: "group-1") == .directMentionsOnly)

        runtime.setChatNotificationModeError = nil
        let retried = await controller.setMode(.directMentionsOnly, for: "group-1")
        #expect(retried)
        #expect(controller.mode(for: "group-1") == .directMentionsOnly)
        #expect(controller.mutationError(for: "group-1") == nil)
        #expect(controller.failedTargetMode(for: "group-1") == nil)
    }

    @Test func directMentionsStillRespectArchivedPreviewAndAccountToggleRules() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        var archivedGroup = messageGroup()
        archivedGroup.groupIdHex = "archived-group"
        archivedGroup.archived = true
        var activeGroup = messageGroup()
        activeGroup.groupIdHex = "active-group"
        runtime.installGroups([archivedGroup, activeGroup])
        runtime.installChatNotificationSettings(
            accountRef: account.label, groupIdHex: "archived-group", mode: .directMentionsOnly)
        runtime.installChatNotificationSettings(
            accountRef: account.label, groupIdHex: "active-group", mode: .directMentionsOnly)

        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await state.bootstrap()
        state.notificationPreviewMode = .hidden

        // Archived chat suppresses even direct mentions.
        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "archived-mention",
                groupIdHex: "archived-group",
                previewText: "Secret @you",
                isMention: true
            )
        )
        #expect(notificationCenter.postedRequests.isEmpty)

        // Hidden preview mode hides sender and text on direct mentions too.
        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "hidden-preview-mention",
                groupIdHex: "active-group",
                previewText: "Top secret @you",
                isMention: true
            )
        )
        #expect(notificationCenter.postedRequests.count == 1)
        #expect(!(notificationCenter.postedRequests.first?.body.contains("Top secret") ?? true))

        // Account-level notifications off suppresses direct mentions.
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: false)
        await state.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "disabled-mention",
                groupIdHex: "active-group",
                isMention: true
            )
        )
        #expect(notificationCenter.postedRequests.count == 1)
    }

    @Test func chatNotificationModeSectionShowsPickerAndMutedNote() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "group-1",
            muted: true,
            mutedUntilMs: nil,
            mode: .directMentionsOnly
        )
        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        await controller.load(groupIdHex: "group-1")

        let view = Form {
            ChatNotificationModeSection(model: controller, groupIdHex: "group-1", isMuted: true)
        }
        .formStyle(.grouped)
        .frame(width: 360, height: 160)

        let host = HostedViewWindow(view, size: CGSize(width: 360, height: 180))
        defer { host.close() }
        let rep = try #require(await host.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Notifications", in: rep))
        #expect(DrawnText.contains("Only Direct Mentions", in: rep))
        #expect(DrawnText.contains("Muted", in: rep))
    }
}
