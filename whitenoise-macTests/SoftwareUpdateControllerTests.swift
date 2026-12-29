import Foundation
import Testing

@testable import whitenoise_mac

@Suite("SoftwareUpdateController")
@MainActor
struct SoftwareUpdateControllerTests {
    @Test("Non-Direct app target omits Sparkle and disables updates")
    func nonDirectTargetDisablesUpdates() {
        let controller = SoftwareUpdateController(shouldStartUpdater: false)
        #expect(controller.isSupported == false)
        #expect(controller.canCheckForUpdates == false)
    }

    @Test("Check for updates invokes action only when supported and enabled")
    func checkForUpdatesGatesAction() {
        var checkCount = 0
        let disabled = SoftwareUpdateController(
            isSupported: true,
            canCheckForUpdates: false,
            onCheckForUpdates: { checkCount += 1 }
        )
        disabled.checkForUpdates(locale: .current)
        #expect(checkCount == 0)

        let unsupported = SoftwareUpdateController(
            isSupported: false,
            canCheckForUpdates: true,
            onCheckForUpdates: { checkCount += 1 }
        )
        unsupported.checkForUpdates(locale: .current)
        #expect(checkCount == 0)

        let enabled = SoftwareUpdateController(
            isSupported: true,
            canCheckForUpdates: true,
            onCheckForUpdates: { checkCount += 1 }
        )
        enabled.checkForUpdates(locale: .current)
        #expect(checkCount == 1)
    }

    @Test("Under a proxy Sparkle stays off and Check for Updates explains why")
    func proxyKeepsSparkleOffAndExplains() {
        var checks = 0
        var explanations: [Locale] = []
        let controller = SoftwareUpdateController(
            isSupported: true,
            canCheckForUpdates: false,
            mayStart: true,
            onCheckForUpdates: { checks += 1 },
            onExplainUpdatesOff: { explanations.append($0) }
        )

        controller.startIfAllowed(keepsDirectConnectionsOff: true)
        // A later call, as after an account switch reopens the runtime, changes nothing.
        controller.startIfAllowed(keepsDirectConnectionsOff: false)

        #expect(controller.isOffUnderProxy)
        #expect(controller.canChooseCheckForUpdates)
        controller.checkForUpdates(locale: Locale(identifier: "de"))
        #expect(checks == 0)
        #expect(explanations == [Locale(identifier: "de")])
    }

    @Test("A direct route starts Sparkle as before")
    func directRouteStartsSparkle() {
        var explanations = 0
        let controller = SoftwareUpdateController(
            isSupported: true,
            canCheckForUpdates: false,
            mayStart: true,
            onExplainUpdatesOff: { _ in explanations += 1 }
        )

        controller.startIfAllowed(keepsDirectConnectionsOff: false)

        #expect(!controller.isOffUnderProxy)
        #expect(!controller.canChooseCheckForUpdates)
        controller.checkForUpdates(locale: .current)
        #expect(explanations == 0)
    }

    @Test("Non-Direct bundle has no Sparkle public EdDSA key configured")
    func mainBundleHasNoSparklePublicKeyInTestHost() {
        #expect(SoftwareUpdateController.hasConfiguredPublicKey(in: .main) == false)
    }
}
