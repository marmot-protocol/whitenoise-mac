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

    private let checkAction: @MainActor () -> Void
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
        #else
            _ = shouldStartUpdater
            _ = bundle
            self.mayStart = false
            self.isSupported = false
            self.canCheckForUpdates = false
            self.checkAction = {}
        #endif
    }

    /// Dependency-injected initializer for tests and previews.
    init(
        isSupported: Bool,
        canCheckForUpdates: Bool,
        onCheckForUpdates: @escaping @MainActor () -> Void = {}
    ) {
        self.isSupported = isSupported
        self.canCheckForUpdates = canCheckForUpdates
        self.checkAction = onCheckForUpdates
        self.mayStart = false
        #if DIRECT_DISTRIBUTION && canImport(Sparkle)
            self.updaterController = nil
        #endif
    }

    /// Starts Sparkle once the app may connect: after the Marmot runtime opened, so the route
    /// is chosen. Does nothing on later calls or where Sparkle never runs.
    func startIfAllowed() {
        guard mayStart, !started else { return }
        started = true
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

    func checkForUpdates() {
        guard isSupported, canCheckForUpdates else { return }
        checkAction()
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
            updater.checkForUpdates()
        }
        .disabled(!updater.canCheckForUpdates)
    }
}
