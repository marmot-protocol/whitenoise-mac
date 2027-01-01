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
        #expect(
            controller.failedMutation(for: "muted-group")
                == ChatNotificationSettingsController.FailedModeMutation(
                    mode: .directMentionsOnly, clearMuteIfNeeded: true))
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
        #expect(
            controller.failedMutation(for: "group-1")
                == ChatNotificationSettingsController.FailedModeMutation(
                    mode: .directMentionsOnly, clearMuteIfNeeded: false))

        runtime.setChatNotificationModeError = nil
        let retried = await controller.retryFailedMutation(for: "group-1")
        #expect(retried)
        #expect(controller.mode(for: "group-1") == .directMentionsOnly)
        #expect(controller.mutationError(for: "group-1") == nil)
        #expect(controller.failedMutation(for: "group-1") == nil)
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

    @Test func retryAfterPartialUnmuteFailureReplaysClearMuteIfNeeded() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "muted-group",
            muted: true,
            mutedUntilMs: nil,
            mode: .all
        )
        var muteChangedCalls = 0
        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime,
            onMuteChanged: { muteChangedCalls += 1 }
        )
        await controller.load(groupIdHex: "muted-group")

        // Mode write succeeds, then clearChatMuted throws: Retry must replay clearMuteIfNeeded = true.
        runtime.clearChatMutedError = SimulatedError(errorDescription: "Unmute failed")
        let firstAttempt = await controller.setMode(
            .directMentionsOnly,
            for: "muted-group",
            clearMuteIfNeeded: true
        )
        #expect(!firstAttempt)
        #expect(controller.settings(for: "muted-group")?.mode == .directMentionsOnly)
        #expect(controller.settings(for: "muted-group")?.muted == true)
        #expect(controller.mutationError(for: "muted-group") == "Unmute failed")
        #expect(
            controller.failedMutation(for: "muted-group")
                == ChatNotificationSettingsController.FailedModeMutation(
                    mode: .directMentionsOnly, clearMuteIfNeeded: true))
        #expect(muteChangedCalls == 0)

        runtime.clearChatMutedError = nil
        let retried = await controller.retryFailedMutation(for: "muted-group")
        #expect(retried)
        #expect(controller.settings(for: "muted-group")?.mode == .directMentionsOnly)
        #expect(controller.settings(for: "muted-group")?.muted == false)
        #expect(controller.mutationError(for: "muted-group") == nil)
        #expect(controller.failedMutation(for: "muted-group") == nil)
        #expect(muteChangedCalls == 1)
    }

    @Test func failedModeMutationDuringInitialLoadTransitionsToRecoverableFailedState() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "group-1",
            muted: false,
            mutedUntilMs: nil,
            mode: .all
        )
        let release = DispatchSemaphore(value: 0)
        let entered = OSAllocatedUnfairLock(initialState: false)
        runtime.onChatNotificationSettingsRead = { _, _ in
            let shouldBlock = entered.withLock { already -> Bool in
                if already { return false }
                already = true
                return true
            }
            guard shouldBlock else { return }
            _ = release.wait(timeout: .now() + .seconds(5))
        }
        defer { release.signal() }

        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        let initialLoad = Task { await controller.load(groupIdHex: "group-1") }
        let loadStarted = await waitFor {
            entered.withLock { $0 } && controller.loadState(for: "group-1") == .loading
        }
        #expect(loadStarted)

        // A failing mode mutation cancels the pending initial load; loadState must transition to
        // `.failed` (never strand `.loading`) so Chat Info exposes Retry and a non-forced load recovers.
        runtime.setChatNotificationModeError = SimulatedError(errorDescription: "Storage busy")
        let mutated = await controller.setMode(.directMentionsOnly, for: "group-1")
        release.signal()
        await initialLoad.value

        #expect(!mutated)
        #expect(controller.loadState(for: "group-1") == .failed("Storage busy"))

        // Non-forced load (e.g. reopening Chat Info or clicking Retry) recovers cleanly.
        runtime.setChatNotificationModeError = nil
        await controller.load(groupIdHex: "group-1")
        #expect(controller.mode(for: "group-1") == .all)
        #expect(controller.mutationError(for: "group-1") == nil)
        #expect(controller.failedMutation(for: "group-1") == nil)
    }

    @Test func muteAndBulkMuteSyncControllerWithoutExtraReadAndColdStartLoadsPersistedMode() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var group = messageGroup()
        group.groupIdHex = "group-sync"
        runtime.installGroups([group])
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "group-sync",
            muted: false,
            mutedUntilMs: nil,
            mode: .directMentionsOnly
        )

        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == "group-sync" })

        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )

        // Cold launch: loading persisted settings surfaces `.directMentionsOnly` before any mutation.
        await controller.load(groupIdHex: "group-sync")
        #expect(controller.mode(for: "group-sync") == .directMentionsOnly)
        let readsAfterInitialLoad = runtime.chatNotificationSettingsCallCount

        // Single-chat mute/unmute returns updated settings directly so controller records them with no extra read.
        let muted = try #require(await state.setChatMuted(chat, duration: 3_600))
        controller.record(muted)
        #expect(controller.settings(for: "group-sync")?.muted == true)
        #expect(controller.mode(for: "group-sync") == .directMentionsOnly)

        let unmuted = try #require(await state.clearChatMuted(chat))
        controller.record(unmuted)
        #expect(controller.settings(for: "group-sync")?.muted == false)
        #expect(controller.mode(for: "group-sync") == .directMentionsOnly)
        #expect(runtime.chatNotificationSettingsCallCount == readsAfterInitialLoad)

        // Bulk mute via ChatListSelectionViewModel also syncs `chatNotifications` via `record(_:)`.
        let selection = ChatListSelectionViewModel(accountRef: account.label, runtime: runtime)
        selection.updateVisibleChats(["group-sync"])
        selection.begin(with: "group-sync")
        selection.chatNotificationsMutationVersion = { groupIdHex in
            controller.currentMutationVersion(for: groupIdHex)
        }
        selection.chatNotificationsDidUpdate = { settings, expectedVersion in
            controller.record(settings, expectedVersion: expectedVersion)
        }
        await selection.setMuted(.indefinitely, groupIds: ["group-sync"])?.value
        #expect(controller.settings(for: "group-sync")?.muted == true)
        #expect(controller.mode(for: "group-sync") == .directMentionsOnly)
    }

    @Test func chatInfoReconcilesExpiredTimedMuteOnInitialAppearWithoutExtraReadsWhenMatching() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let nowMs = OSAllocatedUnfairLock<Int64>(initialState: 1_000_000)
        runtime.chatNotificationNowMs = { nowMs.withLock { $0 } }
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "timed-group",
            muted: true,
            mutedUntilMs: 2_000_000,
            mode: .directMentionsOnly
        )

        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        // Sidebar preload caches `muted == true` before the timed mute expires.
        await controller.loadIfNeeded(groupIdHex: "timed-group", expectedMuted: true)
        #expect(controller.settings(for: "timed-group")?.muted == true)
        let readsAfterPreload = runtime.chatNotificationSettingsCallCount

        // Matching expected mute state performs zero additional FFI reads.
        await controller.loadIfNeeded(groupIdHex: "timed-group", expectedMuted: true)
        #expect(runtime.chatNotificationSettingsCallCount == readsAfterPreload)

        // Timed mute expires before Chat Info opens; the live chat snapshot now has `isMuted == false`.
        nowMs.withLock { $0 = 3_000_000 }
        let view = Form {
            ChatNotificationModeSection(model: controller, groupIdHex: "timed-group", isMuted: false)
        }
        .formStyle(.grouped)
        .frame(width: 360, height: 160)

        let host = HostedViewWindow(view, size: CGSize(width: 360, height: 180))
        defer { host.close() }
        let reconciled = await host.settle(timeout: .seconds(5)) {
            controller.settings(for: "timed-group")?.muted == false
        }
        #expect(reconciled)
        #expect(controller.mode(for: "timed-group") == .directMentionsOnly)

        let rep = try #require(await host.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Only Direct Mentions", in: rep))
        #expect(!DrawnText.contains("when notifications resume", in: rep))
    }

    @Test func explicitMuteOrUnmuteSupersedesObsoleteUnmuteIntentOnRetry() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "group-a",
            muted: true,
            mutedUntilMs: nil,
            mode: .all
        )
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "group-b",
            muted: true,
            mutedUntilMs: nil,
            mode: .all
        )
        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        await controller.load(groupIdHex: "group-a")
        await controller.load(groupIdHex: "group-b")

        // Case A: mode write succeeded, unmute failed. Explicit unmute then remute must clear the
        // stale failure so Retry can never undo the user's later mute.
        runtime.clearChatMutedError = SimulatedError(errorDescription: "Unmute failed")
        let partialFail = await controller.setMode(.directMentionsOnly, for: "group-a", clearMuteIfNeeded: true)
        #expect(!partialFail)
        #expect(controller.mutationError(for: "group-a") == "Unmute failed")
        #expect(controller.failedMutation(for: "group-a")?.clearMuteIfNeeded == true)

        runtime.clearChatMutedError = nil
        let unmutedFfi = try runtime.clearChatMuted(accountRef: account.label, groupIdHex: "group-a")
        controller.record(ChatNotificationSettings(ffi: unmutedFfi))
        #expect(controller.mutationError(for: "group-a") == nil)
        #expect(controller.failedMutation(for: "group-a") == nil)

        let remutedFfi = try runtime.setChatMuted(
            accountRef: account.label, groupIdHex: "group-a", mutedUntilMs: nil)
        controller.record(ChatNotificationSettings(ffi: remutedFfi))
        #expect(controller.settings(for: "group-a")?.muted == true)
        let clearCountBeforeRetry = runtime.clearChatMutedCallCount
        _ = await controller.retryFailedMutation(for: "group-a")
        #expect(runtime.clearChatMutedCallCount == clearCountBeforeRetry)
        #expect(controller.settings(for: "group-a")?.muted == true)

        // Case B: mode write itself failed when `clearMuteIfNeeded: true`. A newer mute update
        // keeps the mode retry available but strips `clearMuteIfNeeded` so Retry preserves the mute.
        runtime.setChatNotificationModeError = SimulatedError(errorDescription: "Mode write failed")
        let modeFail = await controller.setMode(.directMentionsOnly, for: "group-b", clearMuteIfNeeded: true)
        #expect(!modeFail)
        #expect(
            controller.failedMutation(for: "group-b")
                == ChatNotificationSettingsController.FailedModeMutation(
                    mode: .directMentionsOnly, clearMuteIfNeeded: true))

        let newerMuteFfi = try runtime.setChatMuted(
            accountRef: account.label, groupIdHex: "group-b", mutedUntilMs: nil)
        controller.record(ChatNotificationSettings(ffi: newerMuteFfi))
        #expect(
            controller.failedMutation(for: "group-b")
                == ChatNotificationSettingsController.FailedModeMutation(
                    mode: .directMentionsOnly, clearMuteIfNeeded: false))

        runtime.setChatNotificationModeError = nil
        let clearCountBeforeCaseBRetry = runtime.clearChatMutedCallCount
        let retried = await controller.retryFailedMutation(for: "group-b")
        #expect(retried)
        #expect(controller.mode(for: "group-b") == .directMentionsOnly)
        #expect(controller.settings(for: "group-b")?.muted == true)
        #expect(runtime.clearChatMutedCallCount == clearCountBeforeCaseBRetry)
    }

    @Test func delayedMuteSnapshotCannotOverwriteNewerModeAndRetryIsDisabledWhileMuting() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "race-group",
            muted: false,
            mutedUntilMs: nil,
            mode: .all
        )
        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        await controller.load(groupIdHex: "race-group")

        // Mute captures pre-mutation version and an `.all` snapshot before awaiting chat reload.
        let versionBeforeMute = controller.currentMutationVersion(for: "race-group")
        let staleAllMuted = ChatNotificationSettings(
            ffi: try runtime.setChatMuted(accountRef: account.label, groupIdHex: "race-group", mutedUntilMs: nil)
        )
        #expect(staleAllMuted.mode == .all)
        #expect(staleAllMuted.muted == true)

        // Meanwhile a newer mode change saves `.directMentionsOnly` into MDK and the controller.
        let saved = await controller.setMode(.directMentionsOnly, for: "race-group")
        #expect(saved)
        #expect(controller.mode(for: "race-group") == .directMentionsOnly)

        // Delivering the earlier mute snapshot with its pre-mutation version must never overwrite
        // `.directMentionsOnly` with stale `.all`.
        controller.record(staleAllMuted, expectedVersion: versionBeforeMute)
        #expect(controller.mode(for: "race-group") == .directMentionsOnly)
        let reconciled = await waitFor {
            controller.settings(for: "race-group")?.mode == .directMentionsOnly
                && controller.settings(for: "race-group")?.muted == true
        }
        #expect(reconciled)

        // Retry button in ChatNotificationModeSection stays disabled while a mute preference write runs.
        runtime.setChatNotificationModeError = SimulatedError(errorDescription: "Write failed")
        let failed = await controller.setMode(.all, for: "race-group")
        #expect(!failed)
        let writesBeforeDisabledClick = runtime.setChatNotificationModeCallCount

        let view = Form {
            ChatNotificationModeSection(
                model: controller,
                groupIdHex: "race-group",
                isMuted: true,
                isMutatingMute: true
            )
        }
        .formStyle(.grouped)
        .frame(width: 360, height: 180)

        let host = HostedViewWindow(view, size: CGSize(width: 360, height: 200))
        defer { host.close() }
        let rep = try #require(await host.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Retry", in: rep))
        #expect(await host.clickLabel("Retry"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(runtime.setChatNotificationModeCallCount == writesBeforeDisabledClick)
    }

    @Test func concurrentBulkUnmuteDuringInFlightModeWriteReconcilesAfterCompletion() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        var group = messageGroup()
        group.groupIdHex = "concurrent-group"
        runtime.installGroups([group])
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "concurrent-group",
            muted: true,
            mutedUntilMs: nil,
            mode: .all
        )
        let enteredSetMode = DispatchSemaphore(value: 0)
        let releaseSetMode = DispatchSemaphore(value: 0)
        defer { releaseSetMode.signal() }
        runtime.onSetChatNotificationMode = { _, groupIdHex, _ in
            guard groupIdHex == "concurrent-group" else { return }
            enteredSetMode.signal()
            _ = releaseSetMode.wait(timeout: .now() + 5)
        }

        let controller = ChatNotificationSettingsController(
            accountId: account.accountIdHex,
            accountRef: account.label,
            runtime: runtime
        )
        await controller.load(groupIdHex: "concurrent-group")
        #expect(controller.settings(for: "concurrent-group")?.muted == true)
        #expect(controller.mode(for: "concurrent-group") == .all)

        let versionBefore = controller.currentMutationVersion(for: "concurrent-group")
        let setModeTask = Task {
            await controller.setMode(.directMentionsOnly, for: "concurrent-group")
        }

        let reachedSetMode = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: enteredSetMode.wait(timeout: .now() + 5) == .success)
            }
        }
        #expect(reachedSetMode)
        #expect(controller.isMutating(groupIdHex: "concurrent-group"))

        // While `setMode` is holding its pre-unmute (`muted == true`) snapshot, a concurrent bulk
        // unmute commits in MDK and reports its result via `record(_:expectedVersion:)`, and Chat
        // Info may also request a forced reload on `isMuted` changing. Neither may apply a stale
        // mode directly, and both must schedule a post-mutation reconciliation read.
        let selection = ChatListSelectionViewModel(accountRef: account.label, runtime: runtime)
        selection.updateVisibleChats(["concurrent-group"])
        selection.begin(with: "concurrent-group")
        selection.chatNotificationsMutationVersion = { groupIdHex in
            controller.currentMutationVersion(for: groupIdHex)
        }
        selection.chatNotificationsDidUpdate = { settings, expectedVersion in
            controller.record(settings, expectedVersion: expectedVersion)
        }
        let bulkTask = try #require(selection.setMuted(nil, groupIds: ["concurrent-group"]))
        await bulkTask.value
        #expect(runtime.clearChatMutedCallCount == 1)

        // Also deliver an out-of-order stale `.all` snapshot and a forced refresh while mutating.
        controller.record(
            ChatNotificationSettings(
                groupIdHex: "concurrent-group",
                muted: false,
                mutedUntilMs: nil,
                mode: .all
            ),
            expectedVersion: versionBefore
        )
        await controller.load(groupIdHex: "concurrent-group", force: true)
        #expect(controller.mode(for: "concurrent-group") == .all)

        let readsBeforeRelease = runtime.chatNotificationSettingsCallCount
        releaseSetMode.signal()
        let saved = await setModeTask.value
        #expect(saved)
        #expect(!controller.isMutating(groupIdHex: "concurrent-group"))
        #expect(runtime.chatNotificationSettingsCallCount > readsBeforeRelease)
        #expect(controller.mode(for: "concurrent-group") == .directMentionsOnly)
        #expect(controller.settings(for: "concurrent-group")?.muted == false)
    }

    @Test func onlyDirectMentionsIsExposedForGroupsAndHiddenForDirectChats() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)

        let selfMember = GroupMemberDetailsFfi(
            memberIdHex: account.accountIdHex,
            account: account.label,
            local: true,
            isAdmin: true,
            isSelf: true,
            npub: "npub1self",
            displayName: account.label
        )
        let aliceIdHex = String(repeating: "a", count: 64)
        let aliceMember = GroupMemberDetailsFfi(
            memberIdHex: aliceIdHex,
            account: nil,
            local: false,
            isAdmin: false,
            isSelf: false,
            npub: "npub1alice",
            displayName: "Alice"
        )
        let bobIdHex = String(repeating: "b", count: 64)
        let bobMember = GroupMemberDetailsFfi(
            memberIdHex: bobIdHex,
            account: nil,
            local: false,
            isAdmin: false,
            isSelf: false,
            npub: "npub1bob",
            displayName: "Bob"
        )

        var groupRecord = messageGroup()
        groupRecord.groupIdHex = "group-chat"
        groupRecord.name = "Design Team"
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(group: groupRecord, members: [selfMember, aliceMember, bobMember])
        )

        var dmRecord = messageGroup()
        dmRecord.groupIdHex = "dm-chat"
        dmRecord.name = ""
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(group: dmRecord, members: [selfMember, aliceMember])
        )

        var mutedDmRecord = messageGroup()
        mutedDmRecord.groupIdHex = "dm-muted"
        mutedDmRecord.name = ""
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(group: mutedDmRecord, members: [selfMember, bobMember])
        )

        var ordinaryDmRecord = messageGroup()
        ordinaryDmRecord.groupIdHex = "dm-ordinary"
        ordinaryDmRecord.name = ""
        runtime.installGroupDetailsRecord(
            GroupDetailsFfi(group: ordinaryDmRecord, members: [selfMember, aliceMember])
        )

        // Pre-seed `.directMentionsOnly` on both the group and `dm-chat`/`dm-muted` to verify the
        // DM UI neither exposes the option nor silently overwrites an existing persisted MDK value.
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "group-chat",
            muted: false,
            mutedUntilMs: nil,
            mode: .directMentionsOnly
        )
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "dm-chat",
            muted: false,
            mutedUntilMs: nil,
            mode: .directMentionsOnly
        )
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "dm-muted",
            muted: true,
            mutedUntilMs: nil,
            mode: .directMentionsOnly
        )
        runtime.installChatNotificationSettings(
            accountRef: account.label,
            groupIdHex: "dm-ordinary",
            muted: false,
            mutedUntilMs: nil,
            mode: .all
        )

        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let workspace = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        await workspace.bootstrap()
        let activeAccount = try #require(workspace.activeAccount)
        let session = SessionState()
        await session.activate(account: activeAccount, runtime: runtime, connectivityAvailable: true)
        let scope = try #require(session.accountScope)

        let groupChat = try #require(workspace.activeChats.first { $0.id == "group-chat" })
        let dmChat = try #require(workspace.activeChats.first { $0.id == "dm-chat" })
        let mutedDmChat = ChatItem(
            id: "dm-muted",
            title: "Bob",
            subtitle: "",
            preview: "",
            updatedAt: nil,
            avatarSeed: bobIdHex,
            directPeerAccountIdHex: bobIdHex,
            pictureURL: nil,
            unreadCount: 0,
            isDirect: true,
            muted: true
        )

        #expect(!groupChat.isDirect)
        #expect(dmChat.isDirect)
        #expect(ChatNotificationMode.isSupported(for: groupChat))
        #expect(!ChatNotificationMode.isSupported(for: dmChat))
        #expect(!ChatNotificationMode.isSupported(for: mutedDmChat))

        // 1. Sidebar context menu & Conversation menu (`ChatMuteMenu`): groups show `Notifications`,
        //    whereas unmuted/muted DMs keep ordinary `Mute` / `Unmute` controls only.
        let groupMenuHost = HostedViewWindow(
            ChatMuteMenu(
                actions: ChatMenuActions(workspace: workspace, chat: groupChat),
                locale: Locale(identifier: "en"),
                notifications: scope.chatNotifications,
                isCurrent: { true }
            )
            .padding(),
            size: CGSize(width: 240, height: 80)
        )
        defer { groupMenuHost.close() }
        let groupMenuRep = try #require(await groupMenuHost.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Notifications", in: groupMenuRep))

        let dmMenuHost = HostedViewWindow(
            ChatMuteMenu(
                actions: ChatMenuActions(workspace: workspace, chat: dmChat),
                locale: Locale(identifier: "en"),
                notifications: scope.chatNotifications,
                isCurrent: { true }
            )
            .padding(),
            size: CGSize(width: 240, height: 80)
        )
        defer { dmMenuHost.close() }
        let dmMenuRep = try #require(await dmMenuHost.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Mute", in: dmMenuRep))
        #expect(!DrawnText.contains("Notifications", in: dmMenuRep))

        let mutedDmMenuHost = HostedViewWindow(
            ChatMuteMenu(
                actions: ChatMenuActions(workspace: workspace, chat: mutedDmChat),
                locale: Locale(identifier: "en"),
                notifications: scope.chatNotifications,
                isCurrent: { true }
            )
            .padding(),
            size: CGSize(width: 240, height: 80)
        )
        defer { mutedDmMenuHost.close() }
        let mutedDmMenuRep = try #require(await mutedDmMenuHost.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Unmute", in: mutedDmMenuRep))
        #expect(!DrawnText.contains("Notifications", in: mutedDmMenuRep))
        #expect(await mutedDmMenuHost.clickLabel("Unmute"))
        let unmutedViaMenu = await waitFor { runtime.clearChatMutedCallCount == 1 }
        #expect(unmutedViaMenu)
        #expect(runtime.setChatNotificationModeCallCount == 0)

        // 2. Quick Actions (`GroupDetailsQuickActionsRow`): groups preload & reflect
        //    `Notifications: Only Direct Mentions`; DMs skip mode preloading and stay `Mute`.
        let english = Locale(identifier: "en")
        #expect(
            GroupDetailsQuickActionsRow.muteHelp(
                for: groupChat, notificationMode: .directMentionsOnly, locale: english
            ) == "Notifications: Only Direct Mentions"
        )
        #expect(
            GroupDetailsQuickActionsRow.muteHelp(
                for: dmChat, notificationMode: .directMentionsOnly, locale: english
            ) == "Mute"
        )
        #expect(
            GroupDetailsQuickActionsRow.muteHelp(
                for: mutedDmChat, notificationMode: .directMentionsOnly, locale: english
            ) == "Unmute"
        )

        let groupActionsHost = HostedViewWindow(
            GroupDetailsQuickActionsRow(
                chat: groupChat,
                groupIdHex: groupChat.id,
                isArchived: false,
                disappearingMessageSecs: 0,
                timerCapabilities: { nil }
            )
            .environment(workspace)
            .environment(session)
            .padding(),
            size: CGSize(width: 360, height: 110)
        )
        defer { groupActionsHost.close() }
        let groupLoaded = await groupActionsHost.settle {
            scope.chatNotifications.mode(for: groupChat.id) == .directMentionsOnly
        }
        #expect(groupLoaded)
        let groupActionsRep = try #require(await groupActionsHost.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Mute", in: groupActionsRep))

        let readsBeforeDmQuickActions = runtime.chatNotificationSettingsCallCount
        let dmActionsHost = HostedViewWindow(
            GroupDetailsQuickActionsRow(
                chat: dmChat,
                groupIdHex: dmChat.id,
                isArchived: false,
                disappearingMessageSecs: 0,
                timerCapabilities: { nil }
            )
            .environment(workspace)
            .environment(session)
            .padding(),
            size: CGSize(width: 360, height: 110)
        )
        defer { dmActionsHost.close() }
        let dmActionsRep = try #require(await dmActionsHost.steadyDrawing(timeout: .seconds(5)))
        #expect(DrawnText.contains("Mute", in: dmActionsRep))
        #expect(runtime.chatNotificationSettingsCallCount == readsBeforeDmQuickActions)

        // 3. Chat Info (`GroupDetailsSheet`): groups render `ChatNotificationModeSection`, while
        //    DMs omit it completely.
        workspace.selectChat(groupChat)
        await workspace.loadGroupDetails(groupIdHex: groupChat.id)
        #expect(workspace.groupDetailsSnapshot?.groupIdHex == groupChat.id)
        let groupDetailsHost = HostedViewWindow(
            GroupDetailsSheet(
                chat: groupChat,
                conversationModel: scope.conversationModel(groupIdHex: groupChat.id),
                attachmentModel: scope.attachmentModel(groupIdHex: groupChat.id),
                safetyModel: scope.safetyModel(groupIdHex: groupChat.id),
                disbandModel: scope.disbandModel(groupIdHex: groupChat.id),
                accountDevicesModel: scope.accountDevicesModel(groupIdHex: groupChat.id),
                blockedUsersModel: scope.blockedUsers,
                isSharedMediaLibraryPresented: false,
                onOpenSharedMediaLibrary: {},
                onOpenSharedMediaViewer: { _ in }
            )
            .environment(workspace)
            .environment(session)
            .frame(width: 420, height: 920),
            size: CGSize(width: 420, height: 920)
        )
        defer { groupDetailsHost.close() }
        let groupDetailsDrawn = await groupDetailsHost.settleDrawing(timeout: .seconds(5)) {
            DrawnText.contains("Only Direct Mentions", in: $0)
        }
        #expect(groupDetailsDrawn != nil)

        workspace.selectChat(dmChat)
        await workspace.loadGroupDetails(groupIdHex: dmChat.id)
        #expect(workspace.groupDetailsSnapshot?.groupIdHex == dmChat.id)
        let dmDetailsHost = HostedViewWindow(
            GroupDetailsSheet(
                chat: dmChat,
                conversationModel: scope.conversationModel(groupIdHex: dmChat.id),
                attachmentModel: scope.attachmentModel(groupIdHex: dmChat.id),
                safetyModel: scope.safetyModel(groupIdHex: dmChat.id),
                disbandModel: scope.disbandModel(groupIdHex: dmChat.id),
                accountDevicesModel: scope.accountDevicesModel(groupIdHex: dmChat.id),
                blockedUsersModel: scope.blockedUsers,
                isSharedMediaLibraryPresented: false,
                onOpenSharedMediaLibrary: {},
                onOpenSharedMediaViewer: { _ in }
            )
            .environment(workspace)
            .environment(session)
            .frame(width: 420, height: 920),
            size: CGSize(width: 420, height: 920)
        )
        defer { dmDetailsHost.close() }
        let dmDetailsRep = try #require(await dmDetailsHost.steadyDrawing(timeout: .seconds(5)))
        #expect(!DrawnText.contains("Only Direct Mentions", in: dmDetailsRep))
        #expect(!DrawnText.contains("All Messages", in: dmDetailsRep))

        // 4. Ordinary DM notifications and mute/unmute stay intact without overwriting persisted
        //    MDK mode values.
        await workspace.handleNotificationUpdate(
            makeNotificationUpdate(
                account: account,
                notificationKey: "dm-ordinary-msg",
                groupIdHex: "dm-ordinary",
                groupName: "Alice",
                previewText: "Ping",
                isMention: false,
                isDm: true
            )
        )
        #expect(notificationCenter.postedRequests.map(\.identifier) == ["dm-ordinary-msg"])

        let mutedSnapshot = await workspace.setChatMuted(dmChat, duration: nil)
        #expect(mutedSnapshot?.muted == true)
        #expect(mutedSnapshot?.mode == .directMentionsOnly)
        let unmutedSnapshot = await workspace.clearChatMuted(dmChat)
        #expect(unmutedSnapshot?.muted == false)
        #expect(unmutedSnapshot?.mode == .directMentionsOnly)
        #expect(runtime.setChatNotificationModeCallCount == 0)
        let persistedDm = try runtime.chatNotificationSettings(accountRef: account.label, groupIdHex: dmChat.id)
        #expect(persistedDm.mode == .directMentionsOnly)

        await session.deactivate()
    }
}
