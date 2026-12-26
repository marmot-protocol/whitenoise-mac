//
//  RealCoreStartupTests.swift
//  whitenoise-macTests
//
//  Integration test for the app's startup against the real `MarmotClient` / MDK core (issue #1027).
//  Every other test runs on `FakeMarmotRuntime`; this guards the real constructor options,
//  `listAccounts()`, observability configuration forwarders, and host-performance recording so a
//  core rejection breaks tests instead of every launch.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@Suite(.serialized)
struct RealCoreStartupTests {
    @MainActor
    @Test func freshInstallBootstrapsRealCoreToOnboardingWithoutNetworkOrError() async throws {
        // The test host must be the development flavor so `MarmotClient`'s `AppFlavor.current
        // .marmotDeployment()` stays inside the development keychain service and never touches
        // production or staging data. Abort immediately if a non-development host ever runs this.
        try #require(AppFlavor.current == .development)

        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-real-core-startup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBase) }

        let rootPath = try MarmotStorageRoot.resolve(baseURL: tempBase)
        let currentBuild = TelemetryBuildConfig.current(
            infoDictionary: Bundle.main.infoDictionary,
            environment: [:]
        )
        // Use unresolvable `.invalid` endpoints and nil credentials so even a machine with local
        // `AppSecrets.xcconfig` or shell env tokens cannot contact any real host during bootstrap,
        // while still exercising all four observability config forwarders on the real core.
        let isolatedTelemetryConfig = TelemetryBuildConfig(
            otlpEndpoint: "https://otlp.invalid.test/v1/metrics",
            bearerToken: nil,
            auditLogBearerToken: nil,
            auditOtlpEndpoint: "https://audit.invalid.test/v1/logs",
            deploymentEnvironment: currentBuild.deploymentEnvironment,
            serviceVersion: currentBuild.serviceVersion,
            osVersion: currentBuild.osVersion,
            deviceModelIdentifier: currentBuild.deviceModelIdentifier,
            productAnalyticsEndpoint: nil,
            productAnalyticsAppKey: nil
        )

        var createdClient: MarmotClient?
        let state = WorkspaceState(
            localNotificationCenter: FakeLocalNotificationCenter(),
            telemetryBuildConfigProvider: { isolatedTelemetryConfig },
            mediaDiskCache: MessageMediaDiskCache.makeIsolated(),
            preferences: AppPreferencesStore.makeEphemeral(),
            clientFactory: {
                let client = try MarmotClient(
                    rootPath: rootPath,
                    relayUrls: ["wss://relay.invalid.test"]
                )
                createdClient = client
                return client
            }
        )

        var testError: (any Error)?
        do {
            await state.bootstrap()

            let client = try #require(createdClient)
            #expect(state.client as? MarmotClient === client)
            #expect(state.storageRootPath == rootPath)
            #expect(state.phase == .onboarding)
            #expect(state.authenticationMode == .landing)
            #expect(state.lastError == nil)
            #expect(state.backgroundStatus == nil)
            #expect(state.accounts.isEmpty)
            #expect(state.activeAccount == nil)
            #expect(state.observabilityRuntimeConfiguration != nil)

            // `MarmotClient` answers these two under MarmotKit's own names, so they must ask MarmotKit and
            // not themselves. MarmotKit refuses both before it creates anything.
            let runtime: any MarmotRuntime = client
            await #expect(throws: MarmotKitError.self) {
                try await runtime.login(
                    identity: "not a key", defaultRelays: [], bootstrapRelays: [], inboxRelays: [])
            }
            #expect(throws: MarmotKitError.self) { try runtime.nip46New(configJson: "") }
            #expect(try client.listAccounts().isEmpty)
        } catch {
            testError = error
        }

        if let client = createdClient {
            if testError != nil {
                try? await client.shutdownAndClose()
            } else {
                try await client.shutdownAndClose()
            }
        }
        if let testError {
            throw testError
        }
    }
}
