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

    /// A list nobody could read is not an empty one: no "not linked", and no all clear on sign-ins.
    @Test func devicesPageDoesNotCallAListItCouldNotReadEmpty() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.error = FakeMarmotRuntimeError.unused
        let model = DeviceLinkingViewModel(
            accountRef: "account-1", accountIdHex: String(repeating: "1", count: 64), runtime: runtime)
        let host = HostedViewWindow(
            DevicesSettingsView(model: model, profileName: "Alice").frame(width: 760, height: 720),
            size: CGSize(width: 760, height: 720)
        )
        defer { host.close() }

        #expect(await host.settle { runtime.deviceLinking.deviceReadCount > 0 })
        let failed = try #require(await host.steadyDrawing())
        #expect(!DrawnText.contains("Not linked to other devices yet", in: failed))
        #expect(!DrawnText.contains("No unrecognized sign-ins", in: failed))

        runtime.deviceLinking.error = nil
        #expect(await host.clickLabel("Try Again"))
        #expect(
            await host.settleDrawing {
                DrawnText.contains("Not linked to other devices yet", in: $0)
                    && DrawnText.contains("No unrecognized sign-ins", in: $0)
            } != nil)

        // A check that fails says so beside a list with something in it, too.
        runtime.deviceLinking.signIns = [
            UnrecognizedSignInFfi(
                slotIdHex: String(repeating: "c", count: 64), client: "whitenoise", appearedAt: 1_760_000_000,
                lastSeenAt: 1_760_000_000, beforeThisDevice: false, signedIn: true, state: .prompt,
                linkedBySlotIdHex: nil, previouslyLinkedHere: false)
        ]
        await model.checkSignIns()
        runtime.deviceLinking.error = FakeMarmotRuntimeError.unused
        #expect(await host.clickLabel("Check Now"))
        let reason = DeviceLinkPresentation.errorMessage(for: FakeMarmotRuntimeError.unused)
        #expect(await host.settleDrawing { DrawnText.contains(reason, in: $0) } != nil)
    }

    @Test func deviceLinkPromptSheetProtectsScreenSharingHidesEmojiUntilVerifiedAndUsesCheckboxes() async {
        final class RecordingSharingTypeWindow: NSWindow {
            var assignedSharingTypes: [NSWindow.SharingType] = []

            override var sharingType: NSWindow.SharingType {
                get { super.sharingType }
                set {
                    assignedSharingTypes.append(newValue)
                    super.sharingType = newValue
                }
            }
        }

        let code = [
            ("🐶", "dog"), ("🔑", "key"), ("🌵", "cactus"), ("🚲", "bicycle"),
            ("🎸", "guitar"), ("🍋", "lemon"), ("⚓️", "anchor"),
        ].map { DeviceLinkEmojiFfi(emoji: $0.0, description: $0.1) }

        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_120))
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.snapshot = DeviceLinkSnapshotFfi(
            newDevice: nil,
            prompts: [
                DeviceLinkPromptFfi(
                    promptId: "p1", slotIdHex: nil, requestedAt: 1_760_000_000,
                    state: .comparing(code: code))
            ],
            moves: [],
            deviceGroupStalled: false
        )
        let model = DeviceLinkingViewModel(
            accountRef: "account-1",
            accountIdHex: String(repeating: "1", count: 64),
            runtime: runtime,
            requestLedger: DeviceLinkRequestLedger(defaults: EphemeralUserDefaults()),
            ownerAuthenticator: FakeDeviceOwnerAuthenticator(result: .authenticated),
            now: { clock.now },
            linkApprovalDelay: {}
        )
        await model.refreshAll()
        model.showPrompt("p1")

        let host = HostedViewWindow(Color.clear, size: CGSize(width: 480, height: 760))
        defer { host.close() }
        #expect(host.window.sharingType == .readOnly)

        host.window.contentView = NSHostingView(
            rootView: DeviceLinkPromptSheet(model: model, promptId: "p1", profileName: "Alice")
                .background(WNColor.backgroundPrimary)
                .environment(\.colorScheme, .light)
        )
        host.window.contentView?.layoutSubtreeIfNeeded()
        #expect(await host.settle { host.window.sharingType == .none })

        // Pre-emoji stage: shows profile name, request time, anti-scam copy, and 3 choices; hides emoji.
        if let preDrawing = await host.settleDrawing(until: {
            DrawnText.contains("The new device is with me", in: $0)
        }) {
            #expect(DrawnText.contains("Alice", in: preDrawing))
            #expect(DrawnText.contains("Requested", in: preDrawing))
            #expect(DrawnText.contains("White Noise never contacts you", in: preDrawing))
            #expect(DrawnText.contains("I didn't start this", in: preDrawing))
            #expect(DrawnText.contains("Someone asked me to do this", in: preDrawing))
            #expect(!DrawnText.contains("cactus", in: preDrawing))

            func buttonBezelWidth(forPhrase phrase: String) -> CGFloat? {
                guard let center = DrawnText.center(of: phrase, in: preDrawing),
                    let data = preDrawing.bitmapData, preDrawing.samplesPerPixel == 4, !preDrawing.isPlanar
                else { return nil }
                let row = max(0, min(preDrawing.pixelsHigh - 1, Int(center.y * HostedViewWindow.scale)))
                // Sample inside the sheet's 20 pt horizontal padding (460 pt sheet centered in 480 pt window).
                let marginCol = Int(15 * HostedViewWindow.scale)
                let endCol = min(preDrawing.pixelsWide - 1, Int(465 * HostedViewWindow.scale))
                let groundOffset = row * preDrawing.bytesPerRow + marginCol * 4
                let groundR = Int(data[groundOffset])
                let groundG = Int(data[groundOffset + 1])
                let groundB = Int(data[groundOffset + 2])
                var first: Int?
                var last: Int?
                for col in marginCol...endCol {
                    let offset = row * preDrawing.bytesPerRow + col * 4
                    let diff =
                        max(
                            abs(Int(data[offset]) - groundR),
                            abs(Int(data[offset + 1]) - groundG),
                            abs(Int(data[offset + 2]) - groundB)
                        )
                    if diff > 10 {
                        if first == nil { first = col }
                        last = col
                    }
                }
                guard let first, let last else { return nil }
                return CGFloat(last - first) / HostedViewWindow.scale
            }
            let choiceWidths = [
                buttonBezelWidth(forPhrase: "The new device is with me"),
                buttonBezelWidth(forPhrase: "I didn't start this"),
                buttonBezelWidth(forPhrase: "Someone asked me to do this"),
            ].compactMap(\.self)
            #expect(choiceWidths.count == 3)
            if let minWidth = choiceWidths.min(), let maxWidth = choiceWidths.max() {
                #expect(minWidth > 300)
                #expect(maxWidth <= 428)
                #expect(maxWidth - minWidth <= 4)
            }
        } else {
            Issue.record("Expected pre-emoji confirmation step on DeviceLinkPromptSheet")
        }

        // After confirming "The new device is with me" + LocalAuthentication: emoji and checkbox options appear.
        #expect(await model.confirmNewDeviceIsWithMe(promptId: "p1"))
        if let verifiedDrawing = await host.settleDrawing(until: {
            DrawnText.contains("cactus", in: $0)
        }) {
            #expect(DrawnText.contains("Alice", in: verifiedDrawing))
            #expect(DrawnText.contains("Requested", in: verifiedDrawing))
            #expect(DrawnText.contains("Add to all my chats", in: verifiedDrawing))
            #expect(
                Self.descendants(of: host.window.contentView!, as: NSSwitch.self).isEmpty,
                "Device link prompt options should use checkbox toggles rather than NSSwitch")
        } else {
            Issue.record("Expected verified emoji view on DeviceLinkPromptSheet")
        }

        // Verify the screen-capture modifier acquires `.none` on attach and writes back the saved
        // prior `sharingType` on detach (even on macOS releases where WindowServer latches `.none`
        // once applied to a realized window).
        let recordingWindow = RecordingSharingTypeWindow(
            contentRect: CGRect(x: -10_000, y: -10_000, width: 320, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        recordingWindow.isReleasedWhenClosed = false
        recordingWindow.animationBehavior = .none
        defer { recordingWindow.close() }
        let originalSharingType = recordingWindow.sharingType
        recordingWindow.contentView = NSHostingView(
            rootView: DeviceLinkPromptSheet(model: model, promptId: "p1", profileName: "Alice")
        )
        recordingWindow.contentView?.layoutSubtreeIfNeeded()
        #expect(recordingWindow.assignedSharingTypes == [.none])
        recordingWindow.contentView = NSHostingView(rootView: Color.clear)
        recordingWindow.contentView?.layoutSubtreeIfNeeded()
        #expect(recordingWindow.assignedSharingTypes == [.none, originalSharingType])
    }

    @Test func deviceLinkSidebarNoticesRenderIncomingRepeatedOtherProfileAndRecentlyLinkedStates() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_760_000_000))
        let founderSlot = String(repeating: "a", count: 64)
        let newSlot = String(repeating: "b", count: 64)
        let ledger = DeviceLinkRequestLedger(defaults: EphemeralUserDefaults())
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        runtime.deviceLinking.snapshot = DeviceLinkSnapshotFfi(
            newDevice: nil,
            prompts: [
                DeviceLinkPromptFfi(promptId: "p1", slotIdHex: nil, requestedAt: 1_760_000_000, state: .preparing)
            ],
            moves: [],
            deviceGroupStalled: false
        )
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: founderSlot, isThisDevice: true, label: "Mac", client: "whitenoise", platform: "macOS",
                linkedAt: 1_759_000_000, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: newSlot, isThisDevice: false, label: "iPhone", client: "whitenoise", platform: "iOS",
                linkedAt: 1_760_000_000, linkedBySlotIdHex: founderSlot, status: .active, addToAllChats: true,
                bringHistory: true, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false),
        ]
        let model = DeviceLinkingViewModel(
            accountRef: "account-1",
            accountIdHex: String(repeating: "1", count: 64),
            runtime: runtime,
            requestLedger: ledger,
            ownerAuthenticator: FakeDeviceOwnerAuthenticator(result: .authenticated),
            now: { clock.now },
            linkApprovalDelay: {}
        )
        await model.refreshAll()

        let host = HostedViewWindow(
            DeviceLinkSidebarNoticesView(
                model: model,
                otherProfileRequests: [
                    ProfileLinkRequestsMonitor.Request(accountIdHex: "other", profileName: "Work")
                ]
            )
            .frame(width: 300, height: 520, alignment: .top),
            size: CGSize(width: 300, height: 520)
        )
        defer { host.close() }

        if let drawing = await host.settleDrawing(until: {
            DrawnText.contains("New device linked: iPhone", in: $0)
        }) {
            #expect(DrawnText.contains("Link a New Device?", in: drawing))
            #expect(DrawnText.contains("A device wants to link Work.", in: drawing))
        } else {
            Issue.record("Expected incoming, other-profile, and newly linked notices in sidebar")
        }

        // Two declined/unanswered requests within 1 hour replace the incoming notice with the consolidated warning.
        runtime.deviceLinking.snapshot.prompts = [
            DeviceLinkPromptFfi(
                promptId: "p1", slotIdHex: nil, requestedAt: 1_760_000_000, state: .ended(reason: .timedOut)),
            DeviceLinkPromptFfi(
                promptId: "p2", slotIdHex: nil, requestedAt: 1_760_000_060, state: .ended(reason: .timedOut)),
        ]
        await model.refreshAll()

        if let repeatedDrawing = await host.settleDrawing(until: {
            DrawnText.contains("Repeated link requests", in: $0)
                && DrawnText.contains("start this", in: $0)
        }) {
            #expect(DrawnText.contains("someone may have your key", in: repeatedDrawing))
            #expect(DrawnText.contains("Decline any requests", in: repeatedDrawing))
            #expect(DrawnText.contains("start this", in: repeatedDrawing))
        } else {
            let text = host.snapshot().map { DrawnText.recognized(in: $0) } ?? "<no snapshot>"
            Issue.record("Expected consolidated repeated link requests notice in sidebar; saw: \(text)")
        }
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

    @Test func aRefusedRenameKeepsTheEditedDeviceNameForRetry() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let slot = String(repeating: "b", count: 64)
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: slot, isThisDevice: false, label: "Phone", client: "whitenoise", platform: "iOS",
                linkedAt: 1_760_100_000, linkedBySlotIdHex: nil, status: .active, addToAllChats: true,
                bringHistory: false, keepWhileInactive: false, lastActiveAt: nil, inactive: false,
                removalPending: false)
        ]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        await model.refreshAll()
        let host = HostedViewWindow(
            LinkedDeviceSheet(model: model, slotIdHex: slot, profileName: "Alice"),
            size: CGSize(width: 460, height: 550))
        defer { host.close() }
        let content = try #require(host.window.contentView)
        func nameField() -> NSTextField? {
            Self.descendants(of: content, as: NSTextField.self).first { $0.isEditable }
        }
        try #require(await host.settle { nameField()?.stringValue == "Phone" })
        let field = try #require(nameField())
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Travel phone", replacementRange: editor.selectedRange())

        runtime.deviceLinking.renameError = MarmotKitError.Runtime(details: "rename refused")
        try #require(await host.clickLabel("Done"))
        try #require(await host.settle { model.actionError != nil && nameField()?.isEnabled == true })
        _ = await host.steadyDrawing()
        #expect(model.device(slotIdHex: slot)?.label == "Phone")
        #expect(nameField()?.stringValue == "Travel phone")
        runtime.deviceLinking.renameError = nil
        let refresh = runtime.deviceLinking.devicesReadGate
        refresh.isEnabled = true
        defer { refresh.release() }
        try #require(await host.clickLabel("Done"))
        try #require(await host.settle { refresh.didReach && !runtime.deviceLinking.renames.isEmpty })
        // The rename succeeded, but Done still awaits the roster before closing the sheet.
        _ = await host.steadyDrawing()
        #expect(nameField()?.isEnabled != true)
        refresh.release()
        try #require(await host.settle { model.device(slotIdHex: slot)?.label == "Travel phone" })
        #expect(runtime.deviceLinking.renames.map(\.slotIdHex) == [slot])
    }

    @Test func deferringASignInKeepsTheSeparateDeviceWarning() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.deviceGroupsEnabled = true
        let slot = String(repeating: "e", count: 64)
        runtime.deviceLinking.signIns = [
            UnrecognizedSignInFfi(
                slotIdHex: slot, client: "whitenoise", appearedAt: 1_760_000_000, lastSeenAt: 1_760_000_000,
                beforeThisDevice: false, signedIn: true, state: .prompt, linkedBySlotIdHex: nil,
                previouslyLinkedHere: true)
        ]
        runtime.deviceLinking.compromiseItems = [
            CompromiseWarningItemFfi(
                reason: .rejectedSignIn, slotIdHex: String(repeating: "c", count: 64), keyPackageRefHex: nil,
                occurredAt: 1_760_000_000)
        ]
        let model = DeviceLinkingViewModel(accountRef: "a", accountIdHex: "a", runtime: runtime)
        let host = HostedViewWindow(
            DevicesSettingsView(model: model, profileName: "Alice").frame(width: 760, height: 980),
            size: CGSize(width: 760, height: 980))
        defer { host.close() }

        try #require(await host.clickLabel("Not Now"))
        try #require(await host.settle { model.signIns.first?.state == .notNow })
        #expect(runtime.deviceLinking.answers.map(\.slotIdHex) == [slot])
        #expect(runtime.deviceLinking.answers.first?.response == .notNow)
        #expect(runtime.deviceLinking.compromiseDismissCount == 0)
        #expect(
            await host.settleDrawing { DrawnText.contains("Someone Else May Have Your Private Key", in: $0) } != nil)
    }

    @Test func groupLinkedDevicesStatusSectionRendersAutomaticActivationShortcutAndBlockers() async {
        // Group Info unified status section:
        // - `.eligible`: "Turning on automatically" + optional "Turn On Now…" admin shortcut
        // - `.membersNeedUpdate`: own-account notice + admin-only blocking accounts list
        // - `.notAdmin`: "Turning on automatically" with no Turn On Now button
        // - `.alreadyEnabled`: "On"
        let sampleMembers = [
            GroupMemberItem(
                id: "self-id", displayName: "Alice", publishedDisplayName: nil, profileName: "Alice",
                npub: "npub1alice", accountLabel: nil, isLocal: true, isAdmin: true, isSelf: true,
                canRemove: false, canPromote: false, canDemote: false),
            GroupMemberItem(
                id: "bob-id", displayName: "Bob", publishedDisplayName: nil, profileName: "Bob",
                npub: "npub1bob", accountLabel: nil, isLocal: false, isAdmin: false, isSelf: false,
                canRemove: true, canPromote: true, canDemote: false),
        ]
        let inspectorHost = HostedViewWindow(
            Form {
                GroupLinkedDevicesStatusSection(model: .preview(.eligible))
                GroupLinkedDevicesStatusSection(
                    model: .preview(
                        .membersNeedUpdate,
                        ownAccount: .needsUpdate,
                        blockingAccounts: [
                            AccountDevicesBlockerFfi(accountIdHex: "self-id", block: .needsUpdate),
                            AccountDevicesBlockerFfi(accountIdHex: "bob-id", block: .needsReplacement),
                        ]
                    ),
                    members: sampleMembers
                )
                GroupLinkedDevicesStatusSection(model: .preview(.alreadyEnabled))
            }
            .formStyle(.grouped)
            .frame(width: 480, height: 680),
            size: CGSize(width: 480, height: 680)
        )
        defer { inspectorHost.close() }
        if let drawing = await inspectorHost.settleDrawing(until: {
            DrawnText.contains("Turn On Now", in: $0)
        }) {
            #expect(DrawnText.contains("Turning on automatically", in: drawing))
            #expect(DrawnText.contains("Waiting for updates", in: drawing))
            #expect(DrawnText.contains("One of your own devices", in: drawing))
            #expect(DrawnText.contains("Bob", in: drawing))
            #expect(DrawnText.contains("Needs to rejoin", in: drawing))
        } else {
            Issue.record("Expected snapshot of GroupLinkedDevicesStatusSection")
        }

        // Non-admin ready state also reads "Turning on automatically" and offers no Turn On Now button.
        let nonAdminHost = HostedViewWindow(
            Form {
                GroupLinkedDevicesStatusSection(model: .preview(.notAdmin))
            }
            .formStyle(.grouped)
            .frame(width: 480, height: 180),
            size: CGSize(width: 480, height: 180)
        )
        defer { nonAdminHost.close() }
        if let drawing = await nonAdminHost.settleDrawing(until: {
            DrawnText.contains("Turning on automatically", in: $0)
        }) {
            #expect(!DrawnText.contains("Turn On Now", in: drawing))
        } else {
            Issue.record("Expected non-admin Turning on automatically status")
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

        var openedDevices = false
        let banner = PostLinkChatsNoticeBanner(model: model, onOpenDevicesSettings: { openedDevices = true })
            .frame(width: 320)
        let bannerSize = Self.hostedSize(banner)
        let host = HostedViewWindow(banner, size: bannerSize)
        defer { host.close() }
        #expect(await host.settle { model.showsPostLinkChatsNotice })
        if let drawing = host.snapshot() {
            #expect(DrawnText.contains("Missing older chats?", in: drawing))
        } else {
            Issue.record("Expected snapshot of PostLinkChatsNoticeBanner")
        }

        // Open Devices is the last line of the card, below the wrapping explanation.
        host.click(at: CGPoint(x: 65, y: bannerSize.height - 23))
        #expect(await host.settle { openedDevices })
        #expect(model.showsPostLinkChatsNotice)

        // The 18 pt dismiss control is inside the callout’s top trailing padding.
        host.click(at: CGPoint(x: 303, y: 25))
        #expect(await host.settle { !model.showsPostLinkChatsNotice })
        #expect(Self.hostedSize(PostLinkChatsNoticeBanner(model: model, onOpenDevicesSettings: {})).height == 0)

        // When MDK reports live chat progress with closed chats, the banner shows the exact counts.
        let progressHost = HostedViewWindow(
            PostLinkChatsNoticeBannerContent(
                progress: LinkChatProgressFfi(
                    slotIdHex: slotA, onNewDevice: true, total: 2, remaining: 0, closed: 14),
                onDismiss: {},
                onOpenDevicesSettings: {}
            )
            .frame(width: 320),
            size: CGSize(width: 320, height: 180)
        )
        defer { progressHost.close() }
        if let drawing = await progressHost.settleDrawing(until: {
            DrawnText.contains("2 chats synced", in: $0)
        }) {
            #expect(DrawnText.contains("14 not ready yet", in: drawing))
        } else {
            Issue.record("Expected live chat progress counts in PostLinkChatsNoticeBannerContent")
        }
    }

    @Test func sidebarCalloutsStayWithinNavigationSplitViewHeightAndEpochChangeRefreshesAccountDevices() async throws {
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
        let details = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        let chatId = details.group.groupIdHex
        runtime.installGroupDetails(details)
        func windowSnapshot(sequence: UInt64, epoch: UInt64) -> ConversationWindowSnapshotFfi {
            let presentation = ConversationPresentationFfi(
                title: .literal(text: "Direct Chat"),
                avatar: .placeholder(stableSeed: chatId, source: .groupFallback),
                titleSource: .group,
                avatarSource: .groupFallback,
                peerId: nil,
                resolution: .cached
            )
            return ConversationWindowSnapshotFfi(
                revision: ConversationWindowRevisionFfi(generation: "g1", sequence: sequence),
                header: ConversationHeaderFfi(
                    selected: presentation,
                    memberCount: 2,
                    archived: false,
                    epoch: epoch,
                    lifecycle: .stable,
                    disbanding: false,
                    unrecoverable: false,
                    capabilities: ConversationCapabilitiesFfi(
                        participation: .active,
                        isSelfAdmin: true,
                        isLastAdmin: false,
                        canSend: true,
                        canInvite: true,
                        canEditGroup: true,
                        canLeave: true,
                        requiresSelfDemoteBeforeLeave: false,
                        canCancelLeave: false,
                        canEnableDisbanding: false,
                        canDisband: false
                    ),
                    avatarAsset: nil
                ),
                messages: [],
                identities: [],
                readState: ConversationOpenReadStateFfi(
                    initialized: true,
                    lastReadMessageIdHex: nil,
                    lastReadTimelineAt: nil,
                    manuallyMarkedUnread: false,
                    unreadCount: 0,
                    unreadMentionCount: 0,
                    firstUnreadMessageIdHex: nil
                ),
                draft: SelectedMessageDraftFfi(
                    revision: MessageDraftRevisionFfi(noPointer: .init()),
                    draft: nil
                ),
                pendingConfirmation: false,
                anchor: ConversationAnchorOutcomeFfi(kind: .latest, index: nil),
                hasMoreBefore: false,
                hasMoreAfter: false
            )
        }
        runtime.conversationWindowInitialSnapshots[chatId] = windowSnapshot(sequence: 1, epoch: 3)
        runtime.accountDevicesReadiness[chatId] = AccountDevicesReadinessFfi(
            activation: .eligible, ownAccount: nil, blockingAccounts: [])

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
        let conversation = scope.selectConversation(groupIdHex: chatId)
        let accountDevices = scope.accountDevicesModel(groupIdHex: chatId)

        let windowHeight: CGFloat = 640
        let host = HostedViewWindow(
            MessengerShellView(
                settings: SettingsWindowCoordinator(workspace: workspace), addProfile: AddProfileSheetModel()
            )
            .environment(workspace)
            .environment(session)
            .frame(width: 1040, height: windowHeight),
            size: CGSize(width: 1040, height: windowHeight)
        )
        defer { host.close() }

        #expect(
            await host.settle {
                scope.deviceLinking.showsPostLinkChatsNotice
                    && conversation.snapshot?.header.epoch == 3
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

        // Automatic activation arrives as an ordinary group commit that advances the epoch:
        // verify Group Info's `GroupVersion` hook loads `.eligible` and refreshes to
        // `.alreadyEnabled` when the conversation epoch advances.
        let chat = try #require(workspace.activeChats.first(where: { $0.id == chatId }))
        await workspace.loadGroupDetails(groupIdHex: chatId)
        let detailsHost = HostedViewWindow(
            GroupDetailsSheet(
                chat: chat,
                conversationModel: conversation,
                attachmentModel: scope.attachmentModel(groupIdHex: chatId),
                safetyModel: scope.safetyModel(groupIdHex: chatId),
                disbandModel: scope.disbandModel(groupIdHex: chatId),
                accountDevicesModel: accountDevices,
                blockedUsersModel: scope.blockedUsers,
                isSharedMediaLibraryPresented: false,
                onOpenSharedMediaLibrary: {},
                onOpenSharedMediaViewer: { _ in }
            )
            .environment(workspace)
            .environment(session)
            .frame(width: 420, height: 640),
            size: CGSize(width: 420, height: 640)
        )
        defer { detailsHost.close() }
        #expect(await detailsHost.settle { accountDevices.activation == .eligible })

        let openedWindow = try #require(runtime.openedConversationWindows[chatId])
        runtime.accountDevicesReadiness[chatId] = AccountDevicesReadinessFfi(
            activation: .alreadyEnabled, ownAccount: nil, blockingAccounts: [])
        openedWindow.latestSnapshot = windowSnapshot(sequence: 2, epoch: 4)
        await conversation.returnToLatest()
        #expect(await detailsHost.settle { accountDevices.activation == .alreadyEnabled })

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
            #expect(DrawnText.contains("updates White Noise", in: sidebarDrawing))
            // Dismissal is the × in the notice's corner, which draws no text.
            #expect(DrawnText.contains("Open Devices", in: sidebarDrawing))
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
        let slotA = String(repeating: "a", count: 64)
        let slotB = String(repeating: "b", count: 64)
        runtime.deviceLinking.devices = [
            LinkedDeviceFfi(
                slotIdHex: slotA, isThisDevice: true, label: "Studio Mac",
                client: "whitenoise", platform: "macOS", linkedAt: 1_760_000_000, linkedBySlotIdHex: nil,
                status: .active, addToAllChats: true, bringHistory: true, keepWhileInactive: false,
                lastActiveAt: nil, inactive: false, removalPending: false),
            LinkedDeviceFfi(
                slotIdHex: slotB, isThisDevice: false, label: "iPhone",
                client: "whitenoise", platform: "iOS", linkedAt: 1_760_100_000, linkedBySlotIdHex: slotA,
                status: .active, addToAllChats: true, bringHistory: true, keepWhileInactive: false,
                lastActiveAt: nil, inactive: false, removalPending: false),
        ]
        runtime.deviceLinking.snapshot = DeviceLinkSnapshotFfi(
            newDevice: nil, prompts: [], moves: [], deviceGroupStalled: false,
            chatProgress: [
                LinkChatProgressFfi(slotIdHex: slotB, onNewDevice: false, total: 6, remaining: 2, closed: 6)
            ]
        )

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
            row("g-relays", title: "Offline Relays"),
            row("g-limit", title: "Twenty Devices"),
        ]
        runtime.deviceLinking.chatsClosedToLinkedDevices = [
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-ready", reason: .accountDevicesOff, activation: .eligible),
            ChatClosedToLinkedDevicesFfi(
                groupIdHex: "g-updates", reason: .accountDevicesOff, activation: .membersNeedUpdate),
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-admin", reason: .accountDevicesOff, activation: .notAdmin),
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-legacy", reason: .accountDevicesOff, activation: .legacyGroup),
            ChatClosedToLinkedDevicesFfi(groupIdHex: "g-relays", reason: .chatRelays, activation: .alreadyEnabled),
            ChatClosedToLinkedDevicesFfi(
                groupIdHex: "g-limit", reason: .deviceLimitReached, activation: .alreadyEnabled),
        ]

        let model = DeviceLinkingViewModel(
            accountRef: account.accountIdHex, accountIdHex: account.accountIdHex, runtime: runtime)
        let host = HostedViewWindow(
            DevicesSettingsView(model: model, profileName: "Alice")
                .frame(width: 760, height: 820),
            size: CGSize(width: 760, height: 820)
        )
        defer { host.close() }

        #expect(await host.settle { model.closedChats.entries.count == 6 })
        if let drawing = host.snapshot() {
            #expect(DrawnText.contains("Adding to chats: 4 of 6", in: drawing))
            #expect(DrawnText.contains("Chats Not Ready for Linked Devices", in: drawing))
            #expect(DrawnText.contains("Turning on automatically", in: drawing))
            #expect(DrawnText.contains("Waiting on members to update", in: drawing))
            #expect(DrawnText.contains("20-device limit reached", in: drawing))
            #expect(DrawnText.contains("Missing chat relays", in: drawing))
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
            ManageStorageLargestAttachmentsView(model: model, nicknames: .none)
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
        // Title, the URL field with its helper, and the footer: no longer the Use For group.
        #expect(sheetSize.height >= 140)
    }

    /// Lists that could not be read are not the defaults: the page names no relay and offers to read
    /// them again.
    @Test func relaysPageDoesNotShowDefaultsForListsItCouldNotRead() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.relayListsError = FakeMarmotRuntimeError.unused
        let model = RelaySettingsViewModel(accountRef: "account-1", runtime: runtime)
        let host = HostedViewWindow(
            RelaySettingsView(model: model)
                .environment(WorkspaceState.preview())
                .frame(width: 760, height: 640),
            size: CGSize(width: 760, height: 640)
        )
        defer { host.close() }

        #expect(await host.settle { model.error != nil })
        let failed = try #require(await host.steadyDrawing())
        for relay in Set(RelayRole.allCases.flatMap(\.defaultRelays)) {
            #expect(!DrawnText.contains(relay, in: failed))
        }

        runtime.relayListsError = nil
        #expect(await host.clickLabel("Try Again"))
        #expect(await host.settle { model.error == nil && !model.endpoints.isEmpty })
    }

    @Test func developerModeKeyPackagesQuarantinedGroupsAndAIAgentsRenderCleanly() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.quarantinedGroupRecords = [
            AppQuarantinedGroupFfi(groupIdHex: String(repeating: "a", count: 64), reason: .openMlsLoadFailed),
            AppQuarantinedGroupFfi(groupIdHex: String(repeating: "b", count: 64), reason: .rewindRestoreFailed),
            AppQuarantinedGroupFfi(groupIdHex: String(repeating: "c", count: 64), reason: .unsupportedCiphersuite),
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
        #expect(await quarantinedHost.settle { quarantinedModel.groups.count == 3 })
        #expect(QuarantinedGroupReason.canRetry(.openMlsLoadFailed))
        #expect(!QuarantinedGroupReason.canRetry(.rewindRestoreFailed))
        #expect(!QuarantinedGroupReason.canRetry(.unsupportedCiphersuite))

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
