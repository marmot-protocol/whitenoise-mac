// coverage:ignore-file
//
//  DebugLinkingStage.swift
//
//  Shows the real device-linking sheets, Devices settings and sidebar notices for one state, over a
//  runtime that plays the other device.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    /// One device-linking state: what MarmotKit would report, and where it shows.
    struct DebugLinkingScenario {
        enum Surface {
            /// The sheets, drawn in the window or attached to it as real sheets.
            case sheet
            /// Settings → Devices.
            case settings
            /// The notices above the chat list.
            case sidebar
            /// The chat pane of a profile with no chats on this Mac.
            case emptyChats
            /// The line over the composer while a chat's history arrives.
            case chatNotice
        }

        var surface: Surface
        var authentication: DebugOwnerAuthenticator.Answer = .approve
        /// Link requests waiting on another signed-in profile, for the sidebar and Devices.
        var otherProfileRequests: [ProfileLinkRequestsMonitor.Request] = []
        /// Earlier requests nobody answered. Three in an hour reads as someone who keeps asking.
        var unansweredRequests = 0
        /// Fills in what MarmotKit reports.
        var report: @MainActor (FakeDeviceLinkingState) -> Void = { _ in }
        /// Runs once the state is loaded, as the user's presses would.
        var act: @MainActor (DebugLinkingStageModel) async -> Void = { _ in }
        /// Plays the other device until another state is chosen.
        var plays: DebugOtherDevice?
    }

    /// What the other device does in a walkthrough. It only moves after this Mac has.
    enum DebugOtherDevice {
        /// It approves this Mac.
        case approvesThisMac
        /// It asks this Mac to link it.
        case asksThisMac
    }

    final class DebugLinkingStageModel {
        let scenario: DebugLinkingScenario
        let runtime: FakeMarmotRuntime
        let workspace: WorkspaceState
        let linking: DeviceLinkingViewModel
        let chats: ChatListViewModel
        var state: FakeDeviceLinkingState { runtime.deviceLinking }

        init(_ scenario: DebugLinkingScenario) {
            self.scenario = scenario
            let runtime = DebugFixtures.makeRuntime(accounts: [DebugFixtures.account])
            let account = AccountItem(summary: DebugFixtures.account)
            let requests = DeviceLinkRequestLedger(defaults: AppPreferencesStore.makeEphemeral().defaults)
            self.runtime = runtime
            workspace = DebugFixtures.makeWorkspace(runtime: runtime, signedIn: true)
            linking = DeviceLinkingViewModel(
                accountRef: account.accountRef, accountIdHex: account.accountIdHex, runtime: runtime,
                requestLedger: requests, ownerAuthenticator: DebugOwnerAuthenticator(scenario.authentication))
            chats = ChatListViewModel(account: account, runtime: runtime)
            if scenario.surface == .settings {
                runtime.installGroups(
                    DebugLinking.closedChats.map {
                        DebugFixtures.group(id: $0.record.groupIdHex, name: $0.name)
                    })
            }
            for index in 0..<scenario.unansweredRequests {
                requests.record(
                    promptId: "debug-earlier-\(index)", slotIdHex: DebugFixtures.unknownSlot,
                    accountIdHex: DebugFixtures.accountIdHex, occurredAt: .now.addingTimeInterval(-600), now: .now)
            }
            scenario.report(runtime.deviceLinking)
        }

        func run() async {
            if scenario.surface == .emptyChats { chats.start() }
            await linking.refreshAll()
            await scenario.act(self)
            guard let other = scenario.plays else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.2))
                guard !Task.isCancelled else { return }
                if play(other) { await linking.refreshAll() }
            }
        }

        func finish() {
            linking.stop()
            chats.stop()
            state.linkReplyGate.release()
        }

        /// Opens the request and gets past "The new device is with me", to the emoji.
        func openVerifiedRequest() async {
            linking.showPrompt(DebugFixtures.promptId)
            await linking.confirmNewDeviceIsWithMe(promptId: DebugFixtures.promptId)
        }

        /// The other device's next move. False when it is waiting on this Mac.
        private func play(_ other: DebugOtherDevice) -> Bool {
            switch other {
            case .approvesThisMac:
                switch state.snapshot.newDevice {
                case .waitingForAnswer:
                    state.snapshot.newDevice = .comparing(code: DebugFixtures.code)
                case .waitingForOtherDevice:
                    state.snapshot.newDevice = .joining
                case .joining:
                    state.snapshot.newDevice = .linked
                    state.devices = [
                        DebugFixtures.thisMac(label: "", linkedIn: true), DebugFixtures.phone(isFounding: true),
                    ]
                default:
                    return false
                }
            case .asksThisMac:
                guard let prompt = state.snapshot.prompts.first else {
                    guard linking.presentedSheet == .addNewDevice else { return false }
                    state.snapshot.prompts = [DebugFixtures.prompt(.preparing)]
                    return true
                }
                switch prompt.state {
                case .preparing:
                    state.snapshot.prompts = [DebugFixtures.prompt(.comparing(code: DebugFixtures.code))]
                case .linking:
                    state.snapshot.prompts = [DebugFixtures.prompt(.linked)]
                    let name = state.linkCalls.last?.label ?? "Alice’s iPhone"
                    state.devices = [DebugFixtures.thisMac(), DebugFixtures.phone(label: name, linkedDaysAgo: 0)]
                default:
                    return false
                }
            }
            return true
        }
    }

    struct DebugLinkingStage: View {
        let scenario: DebugLinkingScenario

        var body: some View {
            DebugLazyStage {
                DebugLinkingStageModel(scenario)
            } content: {
                DebugLinkingStageContent(model: $0)
            }
        }
    }

    private struct DebugLinkingStageContent: View {
        @Environment(\.locale) private var locale
        @Environment(\.debugUsesRealSheets) private var usesRealSheets
        let model: DebugLinkingStageModel

        var body: some View {
            DebugLinkingSurface(model: model, usesRealSheets: usesRealSheets)
                .deviceLinkSheet(
                    attachesSheets ? model.linking : nil,
                    profileName: DebugFixtures.profileName,
                    locale: locale,
                    suggestionAllowed: false
                )
                .environment(model.workspace)
                .task { await model.run() }
                .onDisappear { model.finish() }
        }

        /// A sheet opened from Settings or the sidebar is always a real one.
        private var attachesSheets: Bool {
            model.scenario.surface != .sheet || usesRealSheets
        }
    }

    private struct DebugLinkingSurface: View {
        let model: DebugLinkingStageModel
        let usesRealSheets: Bool

        var body: some View {
            switch model.scenario.surface {
            case .sheet:
                if usesRealSheets {
                    DebugClosedSheet(linking: model.linking)
                } else {
                    DebugInlineLinkSheet(linking: model.linking)
                }
            case .settings:
                DevicesSettingsView(
                    model: model.linking,
                    profileName: DebugFixtures.profileName,
                    otherProfileRequests: model.scenario.otherProfileRequests
                )
                .frame(width: 720, height: 760)
                .background(.background)
            case .sidebar:
                DebugSidebarNotices(model: model)
            case .emptyChats:
                EmptyDetailView(chatListModel: model.chats, deviceLinking: model.linking)
                    .frame(width: 640, height: 480)
                    .background(.background)
            case .chatNotice:
                ChatHistoryReceivingNotice(model: model.linking, groupIdHex: DebugFixtures.groupIdHex)
                    .padding()
                    .frame(width: 520)
                    .background(.background)
            }
        }
    }

    /// The linking sheets drawn as cards in the window, so they can be looked at and captured
    /// without a dimmed window behind them.
    private struct DebugInlineLinkSheet: View {
        let linking: DeviceLinkingViewModel

        var body: some View {
            switch linking.presentedSheet {
            case .newDevice:
                DebugSheetCard { NewDeviceLinkSheet(model: linking, profileName: DebugFixtures.profileName) }
            case .linkSuggestion:
                DebugSheetCard { DeviceLinkSuggestionSheet(model: linking, profileName: DebugFixtures.profileName) }
            case .addNewDevice:
                DebugSheetCard { AddNewDeviceSheet(model: linking, profileName: DebugFixtures.profileName) }
            case .prompt(let id):
                DebugSheetCard {
                    DeviceLinkPromptSheet(model: linking, promptId: id, profileName: DebugFixtures.profileName)
                }
            case .compromiseWarning:
                DebugSheetCard {
                    DeviceLinkCompromiseWarningSheet(
                        model: linking,
                        profileName: DebugFixtures.profileName,
                        onOpenDevicesSettings: { linking.closeSheet() }
                    )
                }
            case nil:
                DebugClosedSheet(linking: linking)
            }
        }
    }

    private struct DebugSheetCard<Content: View>: View {
        @ViewBuilder let content: Content

        var body: some View {
            content
                .background(.background, in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
                .shadow(color: .black.opacity(0.15), radius: 16, y: 6)
        }
    }

    private struct DebugClosedSheet: View {
        let linking: DeviceLinkingViewModel

        var body: some View {
            if linking.presentedSheet == nil {
                DebugEndCard(title: "The sheet is closed")
            } else {
                Color.clear
            }
        }
    }

    /// The linking notices above the chat list, in the sidebar's order.
    private struct DebugSidebarNotices: View {
        let model: DebugLinkingStageModel

        var body: some View {
            let linking = model.linking
            DebugSidebarColumn {
                AccountDeviceWarningsBanner(model: linking, onOpenDevicesSettings: {})
                DeviceLinkSidebarNoticesView(
                    model: linking,
                    otherProfileRequests: model.scenario.otherProfileRequests
                )
                PostLinkChatsNoticeBanner(model: linking, onOpenDevicesSettings: {})
            }
        }
    }

    #Preview("Code to compare") {
        DebugLinkingStage(
            scenario: DebugLinkingScenario(
                surface: .sheet,
                report: { $0.snapshot.newDevice = .comparing(code: DebugFixtures.code) },
                act: { $0.linking.showNewDeviceLink() }
            )
        )
        .padding(40)
    }
#endif
