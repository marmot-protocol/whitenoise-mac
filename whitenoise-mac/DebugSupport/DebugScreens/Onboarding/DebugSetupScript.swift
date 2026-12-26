// coverage:ignore-file
//
//  DebugSetupScript.swift
//
//  Account setup for Debug Screens: the snapshots each state starts from, and a stand-in for
//  MarmotKit that answers every setup button, so a screen can be used and not only looked at.
//

#if DEBUG
    import Foundation
    import MarmotKit

    /// Builds setup snapshots: every step before the current one passed, every later one waiting.
    nonisolated enum DebugSetup {
        static let order: [OnboardingStepFfi] = [
            .profile, .follows, .relays, .inboxRelays, .singleDevice, .keyPackage,
        ]

        static func step(
            _ step: OnboardingStepFfi, _ status: OnboardingStatusFfi, issues: [OnboardingIssueFfi] = [],
            endpoint: String? = nil, actions: [OnboardingActionFfi] = []
        ) -> OnboardingStepStateFfi {
            OnboardingStepStateFfi(
                step: step, status: status, findings: issues.map { .preview(issue: $0, endpoint: endpoint) },
                actions: actions, checkedAt: nil)
        }

        static func snapshot(
            at current: OnboardingStepStateFfi, proposal: OnboardingRepairProposalFfi? = nil,
            notice: OnboardingSingleDeviceNoticeFfi? = nil, cancelling: Bool = false
        ) -> OnboardingSnapshotFfi {
            let position = order.firstIndex(of: current.step) ?? 0
            let steps = order.enumerated().map { index, name in
                index == position ? current : step(name, index < position ? .passed : .pending)
            }
            return OnboardingSnapshotFfi(
                accountIdHex: DebugFixtures.accountIdHex, recoveryEpoch: nil, revision: 1,
                ready: false, steps: steps, proposal: proposal, singleDeviceNotice: notice,
                cancellationPending: cancelling)
        }

        /// Nothing checked yet: the walkthrough starts here.
        static let untouched = snapshot(at: step(.profile, .pending))

        static func relayProposal(
            _ step: OnboardingStepFfi, inconclusive: Bool = false,
            reads: [String] = ["wss://relay.example.com", "wss://nos.example.net"],
            writes: [String] = ["wss://relay.example.com"]
        ) -> OnboardingRepairProposalFfi {
            OnboardingRepairProposalFfi(
                step: step, revision: 1, previousEventId: nil, readRelays: reads,
                writeRelays: step == .inboxRelays ? [] : writes, profile: nil, follows: nil, relayRepair: nil,
                inconclusive: inconclusive)
        }

        static func profileProposal(
            _ profile: UserProfileMetadataFfi = UserProfileMetadataFfi(
                name: "Alice", displayName: "Alice", about: "Designer and weekend baker.", picture: nil, nip05: nil,
                lud16: nil)
        ) -> OnboardingRepairProposalFfi {
            OnboardingRepairProposalFfi(
                step: .profile, revision: 1, previousEventId: nil, readRelays: [], writeRelays: [], profile: profile,
                follows: nil, relayRepair: nil, inconclusive: false)
        }

        static let addProfile = step(
            .profile, .needsInput, issues: [.missing], actions: [.editProfile, .continueWithout, .retry])
        static let relayDefaults = step(
            .relays, .needsInput, issues: [.missing],
            actions: [.useRecommendedRelays, .editRelays, .editDiscoveryRelays, .retry])
        static let inboxDefaults = step(
            .inboxRelays, .needsInput, issues: [.missing],
            actions: [.useRecommendedRelays, .editRelays, .editDiscoveryRelays, .retry])
    }

    /// Answers setup commands the way MarmotKit does when all goes well, unless a step is listed.
    nonisolated struct DebugSetupScript: Sendable {
        /// What a step's automatic check finds. Listed once: checking it again passes.
        var firstAnswers: [OnboardingStepFfi: OnboardingStepStateFfi] = [:]
        /// What Try Again and Search find. Passes when not listed.
        var laterAnswers: [OnboardingStepFfi: OnboardingStepStateFfi] = [:]
        /// Thrown by everything the user presses.
        var refusal: MarmotKitError?
        /// Try Again goes on until another state is chosen.
        var retriesForever = false
        /// So does the check setup starts by itself.
        var checksForever = false

        var holdStep = false

        func install(on runtime: FakeMarmotRuntime) {
            if holdStep { runtime.onboardingRunGate.isEnabled = true }
            let script = self
            runtime.onboardingScript = { [weak runtime] command, snapshot in
                if script.holdStep { await runtime?.onboardingRunGate.passIfArmed() }
                if case .approve = command, let profile = snapshot.proposal?.profile, script.refusal == nil {
                    runtime?.keepPublishedProfile(profile, accountIdHex: snapshot.accountIdHex)
                }
                return try await script.answer(command, to: snapshot) {
                    runtime?.onboardingSubscription?.deliver($0)
                }
            }
        }

        private func answer(
            _ command: FakeOnboardingCommand, to snapshot: OnboardingSnapshotFfi,
            report: (OnboardingSnapshotFfi) -> Void
        ) async throws -> OnboardingSnapshotFfi {
            var next = snapshot
            if let refusal {
                if case .run = command {
                } else {
                    try await Task.sleep(for: .milliseconds(800))
                    throw refusal
                }
            }
            switch command {
            case .run:
                guard let current = Self.current(next) else { break }
                Self.set(DebugSetup.step(current, .checking), in: &next)
                next.revision += 1
                report(next)
                try await Task.sleep(for: checksForever ? .seconds(3_600) : .milliseconds(900))
                Self.set(firstAnswers[current] ?? DebugSetup.step(current, .passed), in: &next)
            case .retry(let step):
                try await Task.sleep(for: retriesForever ? .seconds(3_600) : .milliseconds(1_200))
                next.proposal = nil
                Self.set(laterAnswers[step] ?? DebugSetup.step(step, .passed), in: &next)
            case .search:
                try await Task.sleep(for: .milliseconds(1_500))
                guard let current = Self.current(next) else { break }
                Self.set(laterAnswers[current] ?? DebugSetup.step(current, .passed), in: &next)
            case .skip(let step):
                try await Task.sleep(for: .milliseconds(300))
                next.proposal = nil
                Self.set(DebugSetup.step(step, .skipped), in: &next)
            case .approve:
                try await Task.sleep(for: .milliseconds(1_200))
                if let step = next.proposal?.step { Self.set(DebugSetup.step(step, .passed), in: &next) }
                next.proposal = nil
            case .cancelRepair:
                try await Task.sleep(for: .milliseconds(300))
                if let step = next.proposal?.step { Self.set(Self.beforeProposal(step), in: &next) }
                next.proposal = nil
            case .recover:
                try await Task.sleep(for: .milliseconds(800))
            case .acknowledgeSingleDevice:
                Self.set(DebugSetup.step(.singleDevice, .passed), in: &next)
            case .proposeProfile(let profile):
                try await Task.sleep(for: .milliseconds(400))
                Self.propose(DebugSetup.profileProposal(profile), in: &next)
            case .proposeFollows:
                Self.set(DebugSetup.step(.follows, .passed), in: &next)
            case .proposeRelays(let step, let reads, let writes):
                try await Task.sleep(for: .milliseconds(600))
                Self.propose(DebugSetup.relayProposal(step, reads: reads, writes: writes), in: &next)
            case .proposeRecommendedRelays(let step):
                try await Task.sleep(for: .milliseconds(400))
                let relays = step == .inboxRelays ? MarmotClient.seedRelays : MarmotClient.accountRelays
                Self.propose(DebugSetup.relayProposal(step, reads: relays, writes: relays), in: &next)
            }
            next.ready = Self.current(next) == nil
            next.revision += 1
            return next
        }

        private static func current(_ snapshot: OnboardingSnapshotFfi) -> OnboardingStepFfi? {
            snapshot.steps.first { $0.status != .passed && $0.status != .skipped }?.step
        }

        private static func set(_ state: OnboardingStepStateFfi, in snapshot: inout OnboardingSnapshotFfi) {
            guard let index = snapshot.steps.firstIndex(where: { $0.step == state.step }) else { return }
            snapshot.steps[index] = state
        }

        private static func propose(
            _ proposal: OnboardingRepairProposalFfi, in snapshot: inout OnboardingSnapshotFfi
        ) {
            snapshot.proposal = proposal
            set(DebugSetup.step(proposal.step, .needsInput, actions: [.approveRepair, .cancelRepair]), in: &snapshot)
        }

        private static func beforeProposal(_ step: OnboardingStepFfi) -> OnboardingStepStateFfi {
            switch step {
            case .profile: DebugSetup.addProfile
            case .inboxRelays: DebugSetup.inboxDefaults
            default: DebugSetup.relayDefaults
            }
        }
    }
#endif
