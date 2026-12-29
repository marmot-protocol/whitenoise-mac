import AppKit
import Combine
import Foundation
import Observation
import SwiftUI

#if DIRECT_DISTRIBUTION && canImport(Sparkle)
    import Sparkle
#endif

/// Coordinates in-app software updates for Direct DMG builds via Sparkle 2.
///
/// Mac App Store, TestFlight, Staging, and Development builds compiled without
/// `DIRECT_DISTRIBUTION` never import or link `Sparkle.framework`; in those builds
/// `isSupported` is `false` and the "Check for Updates…" app-menu item is omitted.
@MainActor
@Observable
final class SoftwareUpdateController {
    let isSupported: Bool
    private(set) var canCheckForUpdates: Bool
    /// Sparkle stays off for this launch: a proxy is in force, and Sparkle connects to the
    /// update server directly. "Check for Updates…" explains instead of checking.
    private(set) var isOffUnderProxy = false

    private let checkAction: @MainActor () -> Void
    private let explainUpdatesOff: @MainActor (Locale) -> Void
    private var cancellables: Set<AnyCancellable> = []

    #if DIRECT_DISTRIBUTION && canImport(Sparkle)
        private let updaterController: SPUStandardUpdaterController?
    #endif
    /// Whether this launch may run Sparkle at all (not a test host, a fixture or a build
    /// without a signing key).
    private let mayStart: Bool
    private var started = false

    /// Production initializer used by the app shell.
    ///
    /// - Parameter shouldStartUpdater: Set to `false` for unit-test hosts and UI fixtures so
    ///   automated launches never schedule background network checks or pop update dialogs.
    /// - Parameter bundle: Bundle inspected for Sparkle's `SUPublicEDKey`. When the key is
    ///   absent or empty (e.g. an unsigned local Debug run without a Sparkle key), Sparkle is
    ///   left unstarted so launch does not present a configuration alert.
    init(shouldStartUpdater: Bool, bundle: Bundle = .main) {
        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
            self.isSupported = true
            let hasPublicKey = Self.hasConfiguredPublicKey(in: bundle)
            self.mayStart = shouldStartUpdater && hasPublicKey
            // Started later (`startIfAllowed()`): Sparkle connects to the update server, and
            // nothing may connect before the user has chosen a route.
            let controller = SPUStandardUpdaterController(
                startingUpdater: false,
                updaterDelegate: nil,
                userDriverDelegate: nil
            )
            self.updaterController = controller
            self.canCheckForUpdates = false
            self.checkAction = { [weak controller] in
                controller?.checkForUpdates(nil)
            }
            self.explainUpdatesOff = Self.presentUpdatesOffAlert
        #else
            _ = shouldStartUpdater
            _ = bundle
            self.mayStart = false
            self.isSupported = false
            self.canCheckForUpdates = false
            self.checkAction = {}
            self.explainUpdatesOff = { _ in }
        #endif
    }

    /// Dependency-injected initializer for tests and previews.
    init(
        isSupported: Bool,
        canCheckForUpdates: Bool,
        mayStart: Bool = false,
        onCheckForUpdates: @escaping @MainActor () -> Void = {},
        onExplainUpdatesOff: @escaping @MainActor (Locale) -> Void = { _ in }
    ) {
        self.isSupported = isSupported
        self.canCheckForUpdates = canCheckForUpdates
        self.checkAction = onCheckForUpdates
        self.explainUpdatesOff = onExplainUpdatesOff
        self.mayStart = mayStart
        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
            self.updaterController = nil
        #endif
    }

    /// Starts Sparkle once the app may connect: after the Marmot runtime opened, so the route
    /// is chosen, and only when that route is direct. Does nothing on later calls or where
    /// Sparkle never runs. A proxy saved later applies at the next launch, as it does for MDK.
    func startIfAllowed(keepsDirectConnectionsOff: Bool) {
        guard mayStart, !started else { return }
        started = true
        guard !keepsDirectConnectionsOff else {
            isOffUnderProxy = true
            return
        }
        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
            guard let controller = updaterController else { return }
            controller.startUpdater()
            canCheckForUpdates = controller.updater.canCheckForUpdates
            controller.updater.publisher(for: \.canCheckForUpdates)
                .receive(on: RunLoop.main)
                .sink { [weak self] canCheck in
                    self?.canCheckForUpdates = canCheck
                }
                .store(in: &cancellables)
        #endif
    }

    /// Whether the menu item can be chosen: to check, or to hear why there's no check.
    var canChooseCheckForUpdates: Bool {
        isSupported && (canCheckForUpdates || isOffUnderProxy)
    }

    func checkForUpdates(locale: Locale) {
        guard isSupported else { return }
        if isOffUnderProxy {
            explainUpdatesOff(locale)
            return
        }
        guard canCheckForUpdates else { return }
        checkAction()
    }

    private static func presentUpdatesOffAlert(locale: Locale) {
        let alert = NSAlert()
        alert.messageText = L10n.string("Updates Aren’t Checked with a Proxy", locale: locale)
        alert.informativeText = L10n.string(
            "Checking for updates would connect without the proxy. To check here, set Proxy to Off and reopen White Noise.",
            locale: locale
        )
        alert.addButton(withTitle: L10n.string("OK", locale: locale))
        alert.runModal()
    }

    static func hasConfiguredPublicKey(in bundle: Bundle) -> Bool {
        guard let raw = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else {
            return false
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("$(")
    }
}

/// App-menu command placed immediately after "About White Noise" in Direct DMG builds.
struct CheckForUpdatesCommandButton: View {
    let updater: SoftwareUpdateController
    let locale: Locale

    var body: some View {
        Button(L10n.string("Check for Updates…", locale: locale)) {
            updater.checkForUpdates(locale: locale)
        }
        .disabled(!updater.canChooseCheckForUpdates)
    }
}
