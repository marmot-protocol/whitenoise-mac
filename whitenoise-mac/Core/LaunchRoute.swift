//
//  LaunchRoute.swift
//  whitenoise-mac
//
//  Whether this launch has chosen its network route yet, and the proxy setting it saves first.
//

import Foundation
import MarmotKit
import Observation

/// Per-launch network route state, kept out of `WorkspaceState`.
///
/// Opening a Marmot runtime fixes MarmotKit's network policy for the whole process. On an empty
/// root launch shows onboarding without one (`RuntimeLaunchGate`), the proxy choice made there
/// stays a draft, and leaving Welcome for Sign In or Sign Up saves it once before the runtime opens. When the saved setting
/// stops startup, the failure screen replaces it through MDK's calls on the root.
@MainActor
@Observable
final class LaunchRoute {
    /// The device-wide proxy setting as this process knows it.
    let settings: NetworkSettingsStore
    @ObservationIgnored let launchGate: RuntimeLaunchGate
    /// Launch on an empty root, or a completed "Delete All Local Data", shows onboarding without
    /// a runtime. It opens when the user leaves Welcome for Sign In or Sign Up (`WelcomeExit`).
    var deferredUntilSignIn = false
    /// Connectivity monitoring was asked for before a runtime chose the route.
    @ObservationIgnored var monitoringWaitsForRuntime = false
    /// Why startup failed, when the saved proxy setting was the cause; the failure screen then
    /// offers to replace it.
    private(set) var startupFailure: NetworkPolicyFailure?
    /// This process already routes by another proxy setting; only reopening White Noise helps.
    private(set) var startupNeedsRestart = false

    init(settings: NetworkSettingsStore, launchGate: RuntimeLaunchGate) {
        self.settings = settings
        self.launchGate = launchGate
    }

    nonisolated deinit {}

    func recordStartupFailure(_ error: Error) {
        startupFailure = NetworkPolicyFailure(startupError: error)
        startupNeedsRestart = NetworkPolicyFailure.startupNeedsRestart(error)
    }

    func clearStartupFailure() {
        startupFailure = nil
        startupNeedsRestart = false
    }

    /// MDK's free calls while no runtime exists in this process (a deferred first launch, or the
    /// startup failure screen); the open runtime's own calls otherwise.
    func target(client: (any MarmotRuntime)?, phase: WorkspaceState.Phase) -> NetworkPolicyTarget {
        if let client {
            guard let marmot = client as? Marmot else { return .unavailable }
            return .client(marmot)
        }
        guard allowsRootCalls(in: phase), let path = MarmotStorageRoot.existingRootPath() else {
            return .unavailable
        }
        return .root(path: path)
    }

    /// Whether the proxy screen can read and save now.
    func canEdit(client: (any MarmotRuntime)?, phase: WorkspaceState.Phase) -> Bool {
        client != nil || allowsRootCalls(in: phase)
    }

    private func allowsRootCalls(in phase: WorkspaceState.Phase) -> Bool {
        switch phase {
        case .failed: true
        case .onboarding: deferredUntilSignIn
        case .bootstrapping, .ready: false
        }
    }

    /// Saves the proxy choice before the first runtime opens, Off included, so this process and
    /// the next launch follow one stored policy. `nil` when sign-in may go on, else what to show.
    func commitBeforeSignIn(on target: NetworkPolicyTarget, locale: Locale) async -> String? {
        guard !settings.restartPending else { return NetworkPolicyFailure.restartMessage(locale: locale) }
        guard deferredUntilSignIn else { return nil }
        switch await settings.commitForWelcomeExit(on: target) {
        case .success(.installed):
            return nil
        case .success(.savedForRestart):
            return NetworkPolicyFailure.restartMessage(locale: locale)
        case .failure(let failure):
            return failure.welcomeExitMessage(locale: locale)
        }
    }
}
