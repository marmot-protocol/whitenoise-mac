import Foundation
import MarmotKit

/// MDK's network-policy calls, run off the main actor: each one reads or
/// writes SQLite and the keychain, and the check dials the network. Tests
/// inject their own.
nonisolated struct NetworkPolicyCalls: Sendable {
    /// The saved policy while no runtime holds the root.
    var savedOnRoot: @Sendable (_ rootPath: String) async throws -> NetworkStatusFfi?
    /// The saved policy through the open runtime.
    var savedOnClient: @Sendable (_ marmot: Marmot) async throws -> NetworkStatusFfi?
    /// Saves while no runtime holds the root; installs it if this process
    /// routes by nothing yet.
    var saveOnRoot: @Sendable (_ policy: NetworkPolicyFfi, _ rootPath: String) async throws -> NetworkPolicySaveFfi
    /// Saves through the open runtime; the route changes on the next launch
    /// unless it equals the live one.
    var saveOnClient: @Sendable (_ policy: NetworkPolicyFfi, _ marmot: Marmot) async throws -> NetworkPolicySaveFfi
    /// The policy this process routes by, or nil before any is installed.
    var live: @Sendable () async throws -> NetworkStatusFfi?
    /// Probes a candidate through that proxy only; installs nothing.
    var check: @Sendable (_ policy: NetworkPolicyFfi) async -> NetworkCheckOutcomeFfi

    /// `live`, except under a test run, where every workspace sits on a fake runtime and must
    /// never touch the flavor's real root or keychain; tests that need answers inject their own.
    static var processDefault: NetworkPolicyCalls {
        AppLaunchConfiguration.isRunningUnderTest ? .unanswered : .live
    }

    /// Saves nothing and reports nothing saved or installed.
    static let unanswered = NetworkPolicyCalls(
        savedOnRoot: { _ in nil },
        savedOnClient: { _ in nil },
        saveOnRoot: { _, _ in .installed },
        saveOnClient: { _, _ in .installed },
        live: { nil },
        check: { _ in .off }
    )

    static let live = NetworkPolicyCalls(
        savedOnRoot: { rootPath in
            try await Task.detached {
                try MarmotStorageRoot.prepare(rootPath)
                return try loadNetworkPolicy(rootPath: rootPath)
            }.value
        },
        savedOnClient: { marmot in
            try await Task.detached { try marmot.loadNetworkPolicy() }.value
        },
        saveOnRoot: { policy, rootPath in
            try await Task.detached {
                try MarmotStorageRoot.prepare(rootPath)
                return try setNetworkPolicy(
                    rootPath: rootPath,
                    keychainService: AppFlavor.current.marmotDeployment().keychainService,
                    policy: policy
                )
            }.value
        },
        saveOnClient: { policy, marmot in
            try await Task.detached { try marmot.setNetworkPolicy(policy: policy) }.value
        },
        live: {
            try await Task.detached { try networkStatus() }.value
        },
        check: { policy in
            await Task.detached { checkNetworkPolicy(policy: policy) }.value
        }
    )
}

/// How a policy save or load failed, for the proxy screen's wording.
nonisolated enum NetworkPolicyFailure: Error, Equatable {
    /// The root is held or closing (the notification extension, or this app's
    /// own runtime starting or stopping); trying again shortly can work.
    case busy
    /// The saved policy or its key can't be read, or storage failed.
    case unavailable
    /// MDK no longer has the key it sealed a login with. A login can't be
    /// saved again until Erase App Data, since resetting the root isn't
    /// exported; Off and proxies without a login still save.
    case loginKeyLost
    /// MDK refused the policy itself.
    case invalid
    /// After Erase App Data the route in use has a login that MDK never
    /// returns, so it can't be saved again until the user enters it.
    case loginNeeded

    /// The failure behind a runtime that couldn't start because of its saved
    /// policy; `nil` for any other startup error, including a held root.
    init?(startupError error: Error) {
        switch error {
        case MarmotKitError.NetworkPolicyUnavailable(let details)
        where !details.contains("a client is open") && !details.contains("holds this root")
            && !Self.needsRestart(details):
            self.init(error)
        case MarmotKitError.InvalidNetworkPolicy:
            self.init(error)
        default:
            return nil
        }
    }

    /// The runtime couldn't open because this process already routes by
    /// another policy; only reopening White Noise helps.
    static func startupNeedsRestart(_ error: Error) -> Bool {
        if case MarmotKitError.NetworkPolicyUnavailable(let details) = error { return needsRestart(details) }
        return false
    }

    private static func needsRestart(_ details: String) -> Bool {
        details.contains("restart to open this root")
    }

    init(_ error: Error) {
        switch error {
        case MarmotKitError.NetworkPolicyUnavailable(let details) where details.contains("a client is open"):
            self = .busy
        case MarmotKitError.NetworkPolicyUnavailable(let details) where details.contains("missing from the keyring"):
            self = .loginKeyLost
        case MarmotKitError.StorageClosed, MarmotKitError.RuntimeStopping:
            self = .busy
        case MarmotKitError.InvalidNetworkPolicy:
            self = .invalid
        default:
            self = .unavailable
        }
    }
}

/// What startup and sign-in say about the proxy setting. In Core because `UserFacingError` and
/// `LaunchRoute` speak it; the proxy screen's own wording stays in `ProxySettingsPresentation`.
nonisolated extension NetworkPolicyFailure {
    /// Why startup stopped at the saved proxy setting.
    func startupMessage(locale: Locale) -> String {
        switch self {
        case .loginKeyLost:
            L10n.string(
                "White Noise can’t open the saved proxy login, because this device no longer has the key that protects it. Change the proxy setting to continue.",
                locale: locale)
        case .invalid:
            L10n.string(
                "White Noise can’t use its saved proxy setting. Change the proxy setting to continue.", locale: locale)
        case .busy, .unavailable, .loginNeeded:
            L10n.string(
                "White Noise couldn’t read its saved proxy setting. Change the proxy setting to continue.",
                locale: locale)
        }
    }

    /// Why Sign In or Sign Up couldn't save the proxy setting.
    func welcomeExitMessage(locale: Locale) -> String {
        self == .loginNeeded
            ? L10n.string(
                "Enter the proxy login again in Proxy, or close and reopen White Noise to start without a proxy.",
                locale: locale)
            : L10n.string("Couldn’t save the proxy setting. Try again in a moment.", locale: locale)
    }

    /// A saved setting applies only after White Noise reopens.
    static func restartMessage(locale: Locale) -> String {
        L10n.string("Close and reopen White Noise to use the new proxy setting.", locale: locale)
    }
}
