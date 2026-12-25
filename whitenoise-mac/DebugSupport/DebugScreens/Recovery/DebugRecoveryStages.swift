// coverage:ignore-file
//
//  DebugRecoveryStages.swift
//
//  Shows the app's real recovery views over a made-up profile and a runtime whose recovery works,
//  or doesn't.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    // MARK: - Setup

    private final class DebugSetupRecoveryModel {
        let runtime = DebugFixtures.makeRuntime()
        let workspace: WorkspaceState
        let session = SessionState()
        let coordinator: OnboardingCoordinator

        init(isExternalSigner: Bool, refusal: MarmotKitError?) {
            let steps: [OnboardingStepFfi] = [.profile, .follows, .relays, .inboxRelays, .singleDevice, .keyPackage]
            runtime.onboardingState = OnboardingSnapshotFfi(
                accountIdHex: DebugFixtures.accountIdHex, recoveryEpoch: "debug-epoch", revision: 1, ready: false,
                steps: steps.map {
                    OnboardingStepStateFfi(step: $0, status: .pending, findings: [], actions: [], checkedAt: nil)
                },
                proposal: nil, singleDeviceNotice: nil, cancellationPending: false)
            runtime.onboardingScript = { _, snapshot in
                try await Task.sleep(for: .milliseconds(800))
                if let refusal { throw refusal }
                return snapshot
            }
            workspace = DebugFixtures.makeWorkspace(runtime: runtime)
            workspace.phase = .onboarding
            coordinator = OnboardingCoordinator(
                accountRef: DebugFixtures.account.label, runtime: runtime, isExternalSigner: isExternalSigner)
        }
    }

    struct DebugSetupRecoveryStage: View {
        var isExternalSigner = false
        var refusal: MarmotKitError?

        var body: some View {
            DebugLazyStage {
                DebugSetupRecoveryModel(isExternalSigner: isExternalSigner, refusal: refusal)
            } content: { model in
                OnboardingView(model: model.coordinator)
                    .environment(\.onboardingPresentation, .sheet)
                    .environment(model.workspace)
                    .environment(model.session)
                    .onAppear { model.coordinator.start() }
                    .onDisappear { model.coordinator.stop() }
            }
        }
    }

    // MARK: - History

    struct DebugMissingHistoryStage: View {
        let causes: [HistoryNoticeCauseFfi]
        var dismissFails = false

        var body: some View {
            DebugLazyStage {
                makeModel()
            } content: { model in
                DebugSidebarColumn { AccountHistoryNoticesView(model: model) }
                    .task {
                        await model.refresh()
                        if dismissFails { await model.dismiss(["debug-0"]) }
                    }
            }
        }

        private func makeModel() -> HistoryNoticesViewModel {
            let account = DebugFixtures.account
            let runtime = DebugFixtures.makeRuntime(accounts: [account])
            runtime.recoveryActionError = dismissFails ? .TransportClosed : nil
            runtime.historyNoticeRecords = causes.enumerated().map { index, cause in
                HistoryNoticeFfi(noticeId: "debug-\(index)", cause: cause, groupIdHex: nil, parkedAtMs: nil)
            }
            return HistoryNoticesViewModel(
                accountRef: account.label, accountIdHex: account.accountIdHex, runtime: runtime)
        }
    }

    // MARK: - Chat Info

    struct DebugChatRecoveryStage: View {
        let status: GroupRecoveryStatusFfi
        var actionsFail = false
        var readFails = false

        var body: some View {
            DebugLazyStage {
                makeModel()
            } content: { model in
                Form {
                    GroupRecoverySection(model: model)
                }
                .formStyle(.grouped)
                .frame(width: 440, height: 480)
                .task {
                    await model.historyNotices?.refresh()
                    await model.load(canModerate: false)
                }
            }
        }

        private func makeModel() -> GroupSafetyViewModel {
            let account = DebugFixtures.account
            let runtime = DebugFixtures.makeRuntime(accounts: [account])
            runtime.groupRecoveryStatuses[status.groupIdHex] = status
            runtime.recoveryReadError = readFails ? .TransportClosed : nil
            runtime.recoveryActionError = actionsFail ? .TransportClosed : nil
            runtime.historyNoticeRecords = status.historyNoticeIds.map {
                HistoryNoticeFfi(noticeId: $0, cause: .epochGap, groupIdHex: status.groupIdHex, parkedAtMs: nil)
            }
            return GroupSafetyViewModel(
                accountRef: account.label, groupIdHex: status.groupIdHex, runtime: runtime,
                historyNotices: HistoryNoticesViewModel(
                    accountRef: account.label, accountIdHex: account.accountIdHex, runtime: runtime))
        }
    }

    // MARK: - Quarantined groups

    struct DebugQuarantineStage: View {
        let reasons: [AppGroupHydrationQuarantineReasonFfi]
        var readFails = false
        var retryFails = false

        var body: some View {
            DebugLazyStage {
                makeModel()
            } content: { model in
                QuarantinedGroupsSettingsView(model: model)
                    .frame(width: 720, height: 700)
                    .background(.background)
                    .task {
                        guard retryFails else { return }
                        await model.load()
                        if let group = model.groups.first { await model.retry(group.groupIdHex) }
                    }
            }
        }

        private func makeModel() -> QuarantinedGroupsViewModel {
            let account = DebugFixtures.account
            let runtime = DebugFixtures.makeRuntime(accounts: [account])
            runtime.recoveryReadError = readFails ? .TransportClosed : nil
            runtime.recoveryActionError = retryFails ? .TransportClosed : nil
            runtime.quarantinedGroupRecords = reasons.enumerated().map { index, reason in
                AppQuarantinedGroupFfi(groupIdHex: String(repeating: "\(index)c", count: 32), reason: reason)
            }
            return QuarantinedGroupsViewModel(accountRef: account.label, runtime: runtime)
        }
    }

    #Preview("Setup needs recovery") {
        DebugSetupRecoveryStage()
            .padding(40)
    }

    #Preview("Missing history") {
        DebugMissingHistoryStage(causes: [.deliveryLoss])
            .padding(40)
    }
#endif
