//
//  AppFlavorTests.swift
//  whitenoise-macTests
//

import AppKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

struct AppFlavorTests {
    @Test func testHostIsTheDevelopmentFlavor() {
        // The test host is the main scheme's Debug app. As production it would share a real
        // install's preferences, Application Support directory and keychain items.
        #expect(AppFlavor.current == .development)
        #expect(Bundle.main.infoDictionary?[AppFlavor.infoPlistKey] as? String == "development")
        #expect(Bundle.main.bundleIdentifier == "dev.ipf.whitenoise.mac.dev")
        // And the host must recognise itself, or it bootstraps the flavor's real Marmot root and
        // connects to relays for the whole run.
        #expect(AppLaunchConfiguration.current.isUnitTestHost)
    }

    @MainActor
    @Test func unitTestHostKeepsWindowsOffTheDesktop() {
        #expect(NSApplication.shared.activationPolicy() == .accessory)
        let screens = NSScreen.screens.map(\.frame)
        let visible = NSApplication.shared.windows.filter { window in
            // Ordered sheets can overlap a display. They must neither draw nor intercept the pointer.
            window.isVisible && (window.alphaValue > 0 || !window.ignoresMouseEvents)
                && screens.contains { $0.intersects(window.frame) }
        }.map { "\(type(of: $0)) at \($0.frame)" }
        #expect(visible.isEmpty)
    }

    @Test func missingOrUnknownFlavorReadsAsProduction() {
        #expect(AppFlavor(info: nil) == .production)
        #expect(AppFlavor(info: [:]) == .production)
        #expect(AppFlavor(info: [AppFlavor.infoPlistKey: ""]) == .production)
        #expect(AppFlavor(info: [AppFlavor.infoPlistKey: "qa"]) == .production)
        #expect(AppFlavor(info: [AppFlavor.infoPlistKey: 1]) == .production)
        #expect(AppFlavor(info: [AppFlavor.infoPlistKey: " Staging\n"]) == .staging)
    }

    @Test func productionKeepsTheNamesExistingInstallsUse() {
        // Renaming any of these strands an existing install's accounts, keys or media cache.
        let flavor = AppFlavor.production
        #expect(flavor.applicationSupportDirectoryName == "White Noise")
        #expect(flavor.marmotKeychainService == "com.marmot.whitenoise")
        #expect(flavor.mediaCacheKeychainService == "dev.ipf.whitenoise.media-cache")
        #expect(flavor.linkPreviewCacheKeychainService == "dev.ipf.whitenoise.link-preview-cache")
        #expect(flavor.urlScheme == MarmotProfileLink.scheme)
        #expect(flavor.marmotDeployment() == marmotDeploymentWhiteNoise())
        #expect(flavor.marmotKeychainService == marmotDeploymentWhiteNoise().keychainService)
    }

    @Test func noTwoFlavorsShareAStorageRootKeychainServiceOrScheme() {
        let flavors = AppFlavor.allCases
        #expect(Set(flavors.map(\.applicationSupportDirectoryName)).count == flavors.count)
        #expect(Set(flavors.map(\.marmotKeychainService)).count == flavors.count)
        #expect(Set(flavors.map(\.mediaCacheKeychainService)).count == flavors.count)
        #expect(Set(flavors.map(\.linkPreviewCacheKeychainService)).count == flavors.count)
        #expect(Set(flavors.map(\.urlScheme)).count == flavors.count)
    }

    @Test(arguments: [AppFlavor.staging, .development])
    func nonProductionDeploymentOnlyMovesTheKeychainService(flavor: AppFlavor) {
        var expected = marmotDeploymentWhiteNoise()
        expected.keychainService = flavor.marmotKeychainService
        #expect(flavor.marmotDeployment() == expected)
    }

    @Test func stagingAcceptsProfileLinksUnderItsOwnScheme() throws {
        let npub = "npub1sg6plzptd64u62a878hep2kev88swjh3tw00gjsfl8f237lmu63q0uf63m"
        let staging = try #require(URL(string: "marmot-staging://profile/\(npub)?from=qr"))
        let production = try #require(URL(string: "marmot://profile/\(npub)"))

        #expect(MarmotProfileLink.profileReference(from: staging, flavor: .staging) == npub)
        #expect(MarmotProfileLink.profileReference(from: production, flavor: .staging) == npub)
        #expect(MarmotProfileLink.profileReference(from: production, flavor: .production) == npub)
        #expect(MarmotProfileLink.profileReference(from: staging, flavor: .production) == nil)
    }
}
