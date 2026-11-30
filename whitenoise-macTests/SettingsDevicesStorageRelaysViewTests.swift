//
//  SettingsDevicesStorageRelaysViewTests.swift
//  whitenoise-macTests
//
//  Behavioral render and interaction tests for Wave 2C-2 (#1109, #1110, #1111):
//  Linked Devices & linking sheets, Data Usage / Manage Storage native tables,
//  and Relays, Developer Tools, Key Packages, Quarantined Groups, and AI Agents.
//

import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor
struct SettingsDevicesStorageRelaysViewTests {
    // MARK: - #1109 Linked Devices & linking sheets

    @Test func devicesSettingsViewLoadsActiveAccountDevicesAndShowsProfileName() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: String(repeating: "a", count: 64), isThisDevice: true, label: "Studio Mac",
                client: "whitenoise", platform: "macOS", linkedAt: 1_760_000_000, linkedBySlotIdHex: nil,
                status: .active, addToAllChats: true, bringHistory: true, keepWhileInactive: false,
                lastActiveAt: nil, inactive: false, removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: String(repeating: "b", count: 64), isThisDevice: false, label: "iPhone",
                client: "whitenoise", platform: "iOS", linkedAt: 1_760_100_000,
                linkedBySlotIdHex: String(repeating: "a", count: 64), status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
        ]
        let model = DeviceLinkingViewModel(
            accountRef: "account-1", accountIdHex: String(repeating: "1", count: 64), runtime: runtime)
        let workspace = WorkspaceState.preview()
        let activeName = workspace.activeAccount?.displayName ?? "Alice"

        let host = HostedViewWindow(
            DevicesSettingsView(model: model, profileName: activeName)
                .frame(width: 760, height: 720),
            size: CGSize(width: 760, height: 720)
        )
        defer { host.close() }

        #expect(await host.settle { model.devices.count == 2 })
        guard let drawing = host.snapshot() else {
            Issue.record("Expected snapshot of DevicesSettingsView")
            return
        }
        #expect(DrawnText.contains("Studio Mac", in: drawing))
        #expect(DrawnText.contains("iPhone", in: drawing))
    }

    @Test func deviceLinkPromptSheetUsesCheckboxTogglesAndRendersEmojiCode() {
        let code = [
            ("🐶", "dog"), ("🔑", "key"), ("🌵", "cactus"), ("🚲", "bicycle"),
            ("🎸", "guitar"), ("🍋", "lemon"), ("⚓️", "anchor"),
        ].map { DeviceLinkEmojiFfi(emoji: $0.0, description: $0.1) }

        let model = DeviceLinkingViewModel.preview(
            snapshot: DeviceLinkSnapshotFfi(
                newDevice: nil,
                prompts: [
                    DeviceLinkPromptFfi(
                        promptId: "p1", slotIdHex: nil, requestedAt: 1_700_000_000,
                        state: .comparing(code: code))
                ],
                moves: [],
                deviceGroupStalled: false
            )
        )

        let host = NSHostingView(
            rootView: DeviceLinkPromptSheet(model: model, promptId: "p1", profileName: "Alice")
        )
        host.frame = CGRect(x: 0, y: 0, width: 460, height: 600)
        host.layoutSubtreeIfNeeded()

        #expect(host.fittingSize.height > 200)
        #expect(
            Self.descendants(of: host, as: NSSwitch.self).isEmpty,
            "Device link prompt options should use checkbox toggles rather than NSSwitch")
    }

    @Test func linkedDeviceSheetRendersDetailsAndMissingDeviceFallback() {
        let slotA = String(repeating: "a", count: 64)
        let device = LinkedDeviceFfi(
            slotIdHex: slotA, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
            linkedAt: 1_760_100_000, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
            bringHistory: false, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
            removalPending: false)
        let model = DeviceLinkingViewModel.preview(devices: [device])

        let populated = Self.hostedSize(LinkedDeviceSheet(model: model, slotIdHex: slotA, profileName: "Alice"))
        #expect(populated.height > 300)

        let missing = Self.hostedSize(
            LinkedDeviceSheet(model: model, slotIdHex: "nonexistent", profileName: "Alice"))
        #expect(missing.height > 40)
    }

    @Test func groupLinkedDevicesReadyBannerAndInspectorSectionsRenderExpectedStates() async {
        let eligibleModel = GroupAccountDevicesViewModel.preview(.eligible)
        let bannerHost = HostedViewWindow(
            GroupLinkedDevicesReadyBanner(model: eligibleModel)
                .frame(width: 560),
            size: CGSize(width: 560, height: 120)
        )
        defer { bannerHost.close() }
        #expect(await bannerHost.settle { eligibleModel.showsReadyBanner })
        if let drawing = bannerHost.snapshot() {
            #expect(DrawnText.contains("Linked devices are ready for this chat", in: drawing))
            #expect(DrawnText.contains("Turn On", in: drawing))
        } else {
            Issue.record("Expected snapshot of GroupLinkedDevicesReadyBanner")
        }

        // Dismissing hides the conversation banner cleanly.
        eligibleModel.dismissBanner()
        #expect(!eligibleModel.showsReadyBanner)
        let dismissedSize = Self.hostedSize(GroupLinkedDevicesReadyBanner(model: eligibleModel))
        #expect(dismissedSize.height == 0)

        // Group Info actionable section + informational status section for non-eligible states.
        let inspectorHost = HostedViewWindow(
            Form {
                GroupLinkedDevicesSection(model: .preview(.eligible))
                GroupLinkedDevicesStatusSection(model: .preview(.alreadyEnabled))
                GroupLinkedDevicesStatusSection(model: .preview(.membersNeedUpdate))
                GroupLinkedDevicesStatusSection(model: .preview(.devicesNeedReplacement))
                GroupLinkedDevicesStatusSection(model: .preview(.deviceLimitExceeded))
                GroupLinkedDevicesStatusSection(model: .preview(.notAdmin))
                GroupLinkedDevicesStatusSection(model: .preview(.legacyGroup))
            }
            .formStyle(.grouped)
            .frame(width: 480, height: 640),
            size: CGSize(width: 480, height: 640)
        )
        defer { inspectorHost.close() }
        if let drawing = await inspectorHost.settleDrawing(until: {
            DrawnText.contains("Turn On Linked Devices", in: $0)
        }) {
            #expect(DrawnText.contains("Waiting for updates", in: drawing))
            #expect(DrawnText.contains("Admin required", in: drawing))
        } else {
            Issue.record("Expected snapshot of GroupLinkedDevicesSection")
        }
    }

    @Test func postLinkChatsNoticeBannerDrawsAndHidesOnDismiss() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let slotA = String(repeating: "a", count: 64)
        let slotB = String(repeating: "b", count: 64)
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: slotA, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 100, linkedBySlotIdHex: slotB, status: .active, addToAllChats: true, bringHistory: true,
                keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: slotB, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 50, linkedBySlotIdHex: nil, status: .active, addToAllChats: true, bringHistory: true,
                keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
        ]
        let model = DeviceLinkingViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime)
        await model.refreshAll()

        let host = HostedViewWindow(
            PostLinkChatsNoticeBanner(model: model, onOpenDevicesSettings: {})
                .frame(width: 320),
            size: CGSize(width: 320, height: 180)
        )
        defer { host.close() }
        #expect(await host.settle { model.showsPostLinkChatsNotice })
        if let drawing = host.snapshot() {
            #expect(DrawnText.contains("Missing older chats?", in: drawing))
            #expect(DrawnText.contains("Got It", in: drawing))
        } else {
            Issue.record("Expected snapshot of PostLinkChatsNoticeBanner")
        }

        model.dismissPostLinkChatsNotice()
        #expect(!model.showsPostLinkChatsNotice)
        #expect(Self.hostedSize(PostLinkChatsNoticeBanner(model: model, onOpenDevicesSettings: {})).height == 0)
    }

    @Test func sidebarCalloutsAndReadyBannerStayWithinNavigationSplitViewHeight() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        let slotA = String(repeating: "a", count: 64)
        let slotB = String(repeating: "b", count: 64)
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: slotA, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 100, linkedBySlotIdHex: slotB, status: .active, addToAllChats: true, bringHistory: true,
                keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: slotB, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 50, linkedBySlotIdHex: nil, status: .active, addToAllChats: true, bringHistory: true,
                keepWhileInactive: false, lastActiveAt: nil, inactive: false, removalPending: false),
        ]
        let group = directGroup()
        let chatId = group.groupIdHex
        runtime.installGroups([group])
        runtime.accountDevicesActivations[chatId] = .eligible

        let workspace = WorkspaceState(
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )
        await workspace.bootstrap()
        let activeAccount = try #require(workspace.activeAccount)
        workspace.selection = .chat(chatId)

        let session = SessionState()
        await session.activate(account: activeAccount, runtime: workspace.client, connectivityAvailable: true)

        let scope = try #require(session.accountScope)
        await scope.deviceLinking.refreshAll()
        _ = scope.selectConversation(groupIdHex: chatId)
        let accountDevices = scope.accountDevicesModel(groupIdHex: chatId)
        await accountDevices.load()

        let windowHeight: CGFloat = 640
        let host = HostedViewWindow(
            MessengerShellView(settings: SettingsWindowCoordinator(workspace: workspace))
                .environment(workspace)
                .environment(session)
                .frame(width: 1040, height: windowHeight),
            size: CGSize(width: 1040, height: windowHeight)
        )
        defer { host.close() }

        #expect(
            await host.settle {
                scope.deviceLinking.showsPostLinkChatsNotice && accountDevices.showsReadyBanner
            })
        if let contentView = host.window.contentView {
            let splitViews = Self.descendants(of: contentView, as: NSSplitView.self)
            #expect(!splitViews.isEmpty)
            for splitView in splitViews {
                #expect(
                    splitView.frame.height <= windowHeight + 1,
                    "NavigationSplitView expanded to \(Int(splitView.frame.height))pt inside a \(Int(windowHeight))pt window"
                )
            }
        }
        if let drawing = await host.settleDrawing(until: {
            DrawnText.contains("Linked devices are ready for this chat", in: $0)
        }) {
            #expect(DrawnText.contains("can join", in: drawing))
            #expect(DrawnText.contains("Turn On", in: drawing))
        } else {
            let text = host.snapshot().map { DrawnText.recognized(in: $0) } ?? "<no snapshot>"
            Issue.record("Expected GroupLinkedDevicesReadyBanner inside MessengerShellView; saw: \(text)")
        }

        // Verify the sidebar column itself renders the full post-link notice above the chat list
        // without truncating its body text when competing with `List` for vertical space.
        let sidebarHost = HostedViewWindow(
            ChatListDrawerView(
                model: scope.chatListModel,
                historyNotices: scope.historyNotices,
                recoveryStatus: scope.recoveryStatus,
                selection: scope.chatListSelection,
                search: scope.chatListSearch,
                globalSearch: scope.globalMessageSearch,
                attentionModel: scope.attentionModel,
                deviceLinking: scope.deviceLinking
            )
            .environment(workspace)
            .frame(width: 300, height: 520),
            size: CGSize(width: 300, height: 520)
        )
        defer { sidebarHost.close() }

        if let sidebarDrawing = await sidebarHost.settleDrawing(until: {
            DrawnText.contains("Missing older chats?", in: $0)
        }) {
            #expect(DrawnText.contains("turns it on", in: sidebarDrawing))
            #expect(DrawnText.contains("Got It", in: sidebarDrawing))
            #expect(DrawnText.contains("Devices", in: sidebarDrawing))
        } else {
            let text = sidebarHost.snapshot().map { DrawnText.recognized(in: $0) } ?? "<no snapshot>"
            Issue.record("Expected untruncated PostLinkChatsNoticeBanner in ChatListDrawerView; saw: \(text)")
        }
        await session.deactivate()
    }

    @Test func devicesSettingsViewShowsClosedChatsBreakdownAndActionableTurnOnRow() async {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.chatsClosedToLinkedDevices = 4
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: String(repeating: "a", count: 64), isThisDevice: true, label: "Studio Mac",
                client: "whitenoise", platform: "macOS", linkedAt: 1_760_000_000, linkedBySlotIdHex: nil,
                status: .active, addToAllChats: true, bringHistory: true, keepWhileInactive: false,
                lastActiveAt: nil, inactive: false, removalPending: false)
        ]

        func row(_ id: String, title: String) -> ChatListRowFfi {
            ChatListRowFfi(
                groupIdHex: id, pinned: false, pinnedPosition: nil, archived: false, pendingConfirmation: false,
                lifecycleState: .stable, disbanding: false, disbandRequest: nil, title: title, groupName: title,
                avatarUrl: nil, avatar: nil, lastMessage: nil, unreadCount: 0, hasUnread: false,
                manuallyMarkedUnread: false, unreadMentionCount: 0, unreadMention: false,
                firstUnreadMessageIdHex: nil, lastReadMessageIdHex: nil, lastReadTimelineAt: nil,
                conversationCreatedAt: 100, activitySortAt: 100, updatedAt: 100, selfMembership: .member,
                conversationKind: .group, muted: false, mutedUntilMs: nil, leaveRequestPending: false,
                leaveRequestedAtMs: nil, leaveBlocked: false)
        }

        runtime.chatListRowsByAccountRef[account.accountIdHex] = [
            row("g-ready", title: "Design"),
            row("g-updates", title: "Core"),
            row("g-admin", title: "Friends"),
            row("g-legacy", title: "Archive Legacy"),
        ]
        runtime.accountDevicesActivations = [
            "g-ready": .eligible,
            "g-updates": .membersNeedUpdate,
            "g-admin": .notAdmin,
            "g-legacy": .legacyGroup,
        ]

        let model = DeviceLinkingViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime)
        let host = HostedViewWindow(
            DevicesSettingsView(model: model, profileName: "Alice")
                .frame(width: 760, height: 760),
            size: CGSize(width: 760, height: 760)
        )
        defer { host.close() }

        #expect(await host.settle { model.closedChats.entries.count == 4 })
        if let drawing = host.snapshot() {
            #expect(DrawnText.contains("Chats Not Ready for Linked Devices", in: drawing))
            #expect(DrawnText.contains("Design", in: drawing))
            #expect(DrawnText.contains("Turn On", in: drawing))
            #expect(DrawnText.contains("Waiting on members to update", in: drawing))
        } else {
            Issue.record("Expected snapshot of DevicesSettingsView closed-chats section")
        }
    }

    // MARK: - #1110 Storage & Manage Storage

    @Test func storageSettingsViewShowsPolicyLoadErrorAndRecoversOnRetry() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.attachmentDownloadPolicyError = NSError(
            domain: "StorageSettingsTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "disk busy"]
        )
        let model = StorageSettingsViewModel(
            accountRef: "account-1", runtime: runtime, attachmentPolicyController: nil)
        let workspace = WorkspaceState.preview()

        let host = HostedViewWindow(
            StorageSettingsView(model: model)
                .environment(workspace)
                .frame(width: 760, height: 720),
            size: CGSize(width: 760, height: 720)
        )
        defer { host.close() }

        #expect(await host.settle { model.error != nil && !model.isLoading })
        #expect(model.policy == nil)
        guard let errorDrawing = host.snapshot() else {
            Issue.record("Expected snapshot of StorageSettingsView load error")
            return
        }
        #expect(DrawnText.contains("Try Again", in: errorDrawing))

        // Clear the fault and retry on the same model to verify recovery.
        runtime.attachmentDownloadPolicyError = nil
        await model.load()
        #expect(await host.settle { model.policy != nil && model.error == nil && !model.isLoading })
    }

    @Test func manageStorageTableLoadsOnlyFirstPageUntilLoadMore() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let mebibyte: UInt64 = 1_048_576
        runtime.attachmentStorageUsageResult = AttachmentStorageUsageFfi(
            mediaBytes: 75 * mebibyte, legacyBytes: 0, attachmentCount: 75,
            databaseBytes: 4 * mebibyte, databaseFreeBytes: 0,
            migration: .notNeeded, migrationBytes: 0, cacheBytes: 1 * mebibyte)
        runtime.chatStorageUsage = [
            ChatAttachmentUsageFfi(groupIdHex: "a1", bytes: 75 * mebibyte, attachmentCount: 75)
        ]
        runtime.retainedAttachmentSummaries = (0..<75).map { index in
            RetainedAttachmentSummaryFfi(
                groupIdHex: "a1",
                target: AttachmentLocalTargetFfi(
                    messageIdHex: "m\(index)", sourceMessageIdHex: "m\(index)", attachmentIndex: 0),
                byteCount: UInt64(100 - index) * mebibyte, mediaType: "application/pdf",
                fileName: "Doc-\(index).pdf",
                receivedAt: UInt64(1_760_000_000 + index))
        }

        let model = ManageStorageViewModel(
            accountRef: "account-1",
            activeAccountIdHex: String(repeating: "f", count: 64),
            runtime: runtime
        )
        await model.load()

        let host = HostedViewWindow(
            ManageStorageLargestAttachmentsView(model: model, nicknames: .none) {}
                .environment(WorkspaceState.preview())
                .frame(width: 760, height: 520),
            size: CGSize(width: 760, height: 520)
        )
        defer { host.close() }

        #expect(await host.settle { model.attachmentPages(.account).items.count == 50 })
        // Give any accidental eager-loop task time to fire, then confirm page 2 remained unread.
        try? await Task.sleep(for: .milliseconds(150))
        #expect(runtime.largestRetainedAttachmentReads.count == 1)
        #expect(model.attachmentPages(.account).items.count == 50)
        #expect(model.attachmentPages(.account).hasMore)
        if let contentView = host.window.contentView {
            #expect(
                !Self.descendants(of: contentView, as: NSTableView.self).isEmpty,
                "Largest attachments view should render a native SwiftUI Table backed by NSTableView")
        }

        // Loading the next page on demand brings in the remaining 25 rows.
        await model.loadMoreAttachments(.account)
        #expect(runtime.largestRetainedAttachmentReads.count == 2)
        #expect(model.attachmentPages(.account).items.count == 75)
        #expect(!model.attachmentPages(.account).hasMore)
    }

    // MARK: - #1111 Relays, Developer Tools, Key Packages, Quarantined Groups, AI Agents

    @Test func relayViewsAndAddRelaySheetRenderAndLoad() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = RelaySettingsViewModel(accountRef: "account-1", runtime: runtime)

        let host = HostedViewWindow(
            RelaySettingsView(model: model)
                .environment(WorkspaceState.preview())
                .frame(width: 760, height: 640),
            size: CGSize(width: 760, height: 640)
        )
        defer { host.close() }

        #expect(await host.settle { !model.isLoading && !model.endpoints.isEmpty })

        if let first = model.endpoints.first {
            let detailSize = Self.hostedSize(
                RelayDetailSettingsView(model: model, relay: first) {}
                    .environment(WorkspaceState.preview())
                    .frame(width: 760, height: 640)
            )
            #expect(detailSize.height > 200)
        }

        let sheetSize = Self.hostedSize(AddRelaySheet(model: model))
        #expect(sheetSize.width >= 440)
        #expect(sheetSize.height >= 360)
    }

    @Test func developerModeKeyPackagesQuarantinedGroupsAndAIAgentsRenderCleanly() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.quarantinedGroupRecords = [
            AppQuarantinedGroupFfi(groupIdHex: String(repeating: "a", count: 64), reason: .openMlsLoadFailed),
            AppQuarantinedGroupFfi(groupIdHex: String(repeating: "b", count: 64), reason: .rewindRestoreFailed),
        ]

        let workspace = WorkspaceState.preview()
        let devSize = Self.hostedSize(
            DeveloperModeSettingsView(model: .preview())
                .environment(workspace)
                .frame(width: 760, height: 640)
        )
        #expect(devSize.height > 200)

        let kpModel = KeyPackageSettingsViewModel(accountRef: "account-1", runtime: runtime)
        let kpHost = HostedViewWindow(
            KeyPackageSettingsView(model: kpModel)
                .environment(workspace)
                .frame(width: 760, height: 640),
            size: CGSize(width: 760, height: 640)
        )
        defer { kpHost.close() }
        #expect(await kpHost.settle { !kpModel.isLoading })

        let quarantinedModel = QuarantinedGroupsViewModel(accountRef: "account-1", runtime: runtime)
        let quarantinedHost = HostedViewWindow(
            QuarantinedGroupsSettingsView(model: quarantinedModel)
                .environment(workspace)
                .frame(width: 760, height: 640),
            size: CGSize(width: 760, height: 640)
        )
        defer { quarantinedHost.close() }
        #expect(await quarantinedHost.settle { quarantinedModel.groups.count == 2 })
        #expect(QuarantinedGroupReason.canRetry(.openMlsLoadFailed))
        #expect(!QuarantinedGroupReason.canRetry(.rewindRestoreFailed))

        let agentsWithAccount = Self.hostedSize(
            AIAgentsSettingsView(model: .preview())
                .environment(workspace)
                .frame(width: 760, height: 640)
        )
        #expect(agentsWithAccount.height > 200)

        let agentsWithoutAccount = Self.hostedSize(
            AIAgentsSettingsView(model: .preview(publicNpub: nil))
                .environment(workspace)
                .frame(width: 760, height: 640)
        )
        #expect(agentsWithoutAccount.height > 200)
    }

    // MARK: - Helpers

    private static func hostedSize(_ view: some View) -> CGSize {
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    private static func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        var found: [T] = []
        if let match = view as? T { found.append(match) }
        for subview in view.subviews {
            found.append(contentsOf: descendants(of: subview, as: type))
        }
        return found
    }
}
