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
        disabled.checkForUpdates()
        #expect(checkCount == 0)

        let unsupported = SoftwareUpdateController(
            isSupported: false,
            canCheckForUpdates: true,
            onCheckForUpdates: { checkCount += 1 }
        )
        unsupported.checkForUpdates()
        #expect(checkCount == 0)

        let enabled = SoftwareUpdateController(
            isSupported: true,
            canCheckForUpdates: true,
            onCheckForUpdates: { checkCount += 1 }
        )
        enabled.checkForUpdates()
        #expect(checkCount == 1)
    }

    @Test("Non-Direct bundle has no Sparkle public EdDSA key configured")
    func mainBundleHasNoSparklePublicKeyInTestHost() {
        #expect(SoftwareUpdateController.hasConfiguredPublicKey(in: .main) == false)
    }
}
