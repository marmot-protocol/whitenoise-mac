//
//  WorkspaceState+NetworkPolicy.swift
//  whitenoise-mac
//
//  Where proxy-setting calls go, and the one save before the first runtime opens.
//

import Foundation
import MarmotKit

@MainActor
extension WorkspaceState {
    /// MDK's free calls while no runtime exists in this process (a deferred first launch, or the
    /// startup failure screen); the open runtime's own calls otherwise.
    var networkPolicyTarget: NetworkPolicyTarget {
        if let client {
            guard let marmot = client as? Marmot else { return .unavailable }
            return .client(marmot)
        }
        let noRuntimeYet: Bool =
            switch phase {
            case .failed: true
            case .onboarding: runtimeDeferredUntilSignIn
            case .bootstrapping, .ready: false
            }
        guard noRuntimeYet, let path = MarmotStorageRoot.existingRootPath() else { return .unavailable }
        return .root(path: path)
    }

    /// Whether the proxy screen can read and save now.
    var canEditNetworkPolicy: Bool {
        if client != nil { return true }
        return switch phase {
        case .failed: true
        case .onboarding: runtimeDeferredUntilSignIn
        case .bootstrapping, .ready: false
        }
    }

    /// The model for one presentation of the proxy screen. Before the first runtime opens the
    /// choice stays in memory until sign-in saves it, so changing it there needs no restart.
    func makeProxySettingsModel() -> ProxySettingsModel {
        ProxySettingsModel(
            store: networkSettings,
            keepsDraftUntilWelcomeExit: runtimeDeferredUntilSignIn
        ) { [weak self] in
            self?.networkPolicyTarget ?? .unavailable
        }
    }

    /// Saves the proxy choice before the first runtime opens, Off included, so this process and
    /// the next launch follow one stored policy. `nil` when sign-in may go on.
    func commitNetworkPolicyBeforeSignIn() async -> String? {
        guard !networkSettings.restartPending else {
            return L10n.string("Close and reopen White Noise to use the new proxy setting.", locale: preferredLocale)
        }
        guard runtimeDeferredUntilSignIn else { return nil }
        switch await networkSettings.commitForWelcomeExit(on: networkPolicyTarget) {
        case .success(.installed):
            return nil
        case .success(.savedForRestart):
            return L10n.string("Close and reopen White Noise to use the new proxy setting.", locale: preferredLocale)
        case .failure(let failure):
            return ProxySettingsPresentation.welcomeExitMessage(failure, locale: preferredLocale)
        }
    }
}
