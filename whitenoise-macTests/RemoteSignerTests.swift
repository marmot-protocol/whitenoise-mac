import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@Suite @MainActor struct RemoteSignerTests {
    private static let validSignerPubkey = String(repeating: "a", count: 64)
    private static let validBunkerURI =
        "bunker://\(validSignerPubkey)?relay=wss%3A%2F%2Frelay.example.com&secret=one-time-token"

    // MARK: - BunkerLinkDraft & Config

    @Test func bunkerLinkDraftAcceptsValidBunkerURIAndJoinsLines() throws {
        #expect(BunkerLinkDraft("") == .empty)
        #expect(BunkerLinkDraft("   \n ") == .empty)
        #expect(BunkerLinkDraft(Self.validBunkerURI) == .valid(Self.validBunkerURI))

        let wrapped = "BUNKER://\(Self.validSignerPubkey)\n  ?relay=wss://relay.example.com&secret=abc"
        let draft = BunkerLinkDraft(wrapped)
        #expect(draft.isSubmittable)
        #expect(BunkerLinkDraft.looksLikeBunkerLink(wrapped))

        let json = try Nip46SessionConfig(bunkerURI: Self.validBunkerURI).encodedJSON()
        let decoded = try #require(
            try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        )
        #expect(Set(decoded.keys) == ["uri", "name"])
        #expect(decoded["uri"] as? String == Self.validBunkerURI)
        #expect(decoded["name"] as? String == "White Noise")
    }

    @Test func bunkerLinkDraftRejectsNsecNpubAndMalformedURIs() {
        #expect(BunkerLinkDraft("nsec1" + String(repeating: "q", count: 58)) == .privateKeyInstead)
        #expect(BunkerLinkDraft("npub1" + String(repeating: "q", count: 58)) == .invalid)
        #expect(BunkerLinkDraft("not-a-link") == .invalid)
        // Missing relay
        #expect(BunkerLinkDraft("bunker://\(Self.validSignerPubkey)") == .invalid)
        // Short pubkey
        #expect(BunkerLinkDraft("bunker://abcd?relay=wss://relay.example.com") == .invalid)
        // Public cleartext ws:// relay is rejected by RelayURLValidator
        #expect(BunkerLinkDraft("bunker://\(Self.validSignerPubkey)?relay=ws://relay.example.com") == .invalid)
        // Malformed percent encoding
        #expect(
            BunkerLinkDraft("bunker://\(Self.validSignerPubkey)?relay=wss://relay.example.com&secret=%ZZ") == .invalid)
        // Unknown query parameter
        #expect(BunkerLinkDraft("bunker://\(Self.validSignerPubkey)?relay=wss://relay.example.com&foo=bar") == .invalid)
        // Duplicate secret parameter
        #expect(
            BunkerLinkDraft("bunker://\(Self.validSignerPubkey)?relay=wss://relay.example.com&secret=1&secret=2")
                == .invalid
        )
    }

    @Test func editingARefusedBunkerLinkClearsThePreviousError() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nip46SessionFactory = { _ in throw Nip46ErrorFfi.Invalid }
        let scrubber = RemoteSignerClipboardScrubber(pasteboard: FakePasteboard(string: nil))
        let model = RemoteSignerSignInModel(clipboardScrubber: scrubber)
        model.bunkerLink = Self.validBunkerURI
        await model.preparePermissionReview { runtime }
        try #require(model.entryError != nil)

        model.bunkerLink = Self.validBunkerURI + "-replacement"
        #expect(model.entryError == nil)
        #expect(model.draft.isSubmittable)
    }

    @Test func lateLinkRejectionDoesNotMarkAReplacementAsRefused() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nip46SessionFactory = { _ in throw Nip46ErrorFfi.Invalid }
        let scrubber = RemoteSignerClipboardScrubber(pasteboard: FakePasteboard(string: nil))
        let model = RemoteSignerSignInModel(clipboardScrubber: scrubber)
        let replacement = Self.validBunkerURI + "-replacement"

        await model.beginFromPastedLink(Self.validBunkerURI) {
            model.bunkerLink = replacement
            return runtime
        }
        #expect(model.bunkerLink == replacement)
        #expect(model.entryError == nil)

        // Sign In waits for an error or permission review when the submitted link is unchanged.
        await model.beginFromPastedLink(replacement) { runtime }
        #expect(model.entryError != nil)
    }

    @Test func permissionReviewShowsOnlyTheSubmittedSignerPublicKey() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.nextNip46Session = FakeNip46SessionHandle()
        let scrubber = RemoteSignerClipboardScrubber(pasteboard: FakePasteboard(string: nil))
        let model = RemoteSignerSignInModel(clipboardScrubber: scrubber)
        model.bunkerLink = Self.validBunkerURI
        await model.preparePermissionReview {
            // Editing during preparation must never attribute this session's grants to a different signer.
            model.bunkerLink = Self.validBunkerURI.replacingOccurrences(
                of: Self.validSignerPubkey, with: String(repeating: "b", count: 64)
            )
            return runtime
        }
        #expect(model.reviewedSignerPublicKey == Self.validSignerPubkey)
        #expect(model.stepBack())
        #expect(model.reviewedSignerPublicKey == nil)
    }

    // MARK: - Permission grouping

    @Test func permissionGroupsClassifyAllMdkV2GrantsAndUnknownGrants() {
        let groups = RemoteSignerPermissionGroup.groups(for: FakeNip46SessionHandle.defaultPermissions)
        #expect(
            groups.map(\.kind) == [
                .messagesAndGroups,
                .profileAndLists,
                .relaysUploadsNotifications,
                .backupAndDeletion,
            ])
        let flattened = groups.flatMap(\.grants)
        #expect(Set(flattened) == Set(FakeNip46SessionHandle.defaultPermissions.grants))

        let extended = Nip46PermissionsFfi(version: 3, grants: ["sign_event:450", "sign_event:99999"])
        let extendedGroups = RemoteSignerPermissionGroup.groups(for: extended)
        #expect(extendedGroups.map(\.kind) == [.messagesAndGroups, .other])
        #expect(extendedGroups.last?.grants == ["sign_event:99999"])
    }

    // MARK: - Auth URL validation & secret scrubbing

    @Test func authChallengeAcceptsOnlyHttpsWithoutCredentials() {
        let valid = RemoteSignerAuthChallenge(
            status: Nip46StatusFfi(
                state: .approval,
                lastError: nil,
                authUrl: "https://signer.example.com/approve?id=1",
                requestId: "req-1",
                generation: 2
            )
        )
        #expect(valid?.displayHost == "signer.example.com")
        #expect(valid?.requestId == "req-1")

        #expect(RemoteSignerAuthChallenge(requestId: "req-1", rawURL: "http://signer.example.com/approve") == nil)
        #expect(RemoteSignerAuthChallenge(requestId: "req-1", rawURL: "javascript:alert(1)") == nil)
        #expect(RemoteSignerAuthChallenge(requestId: "req-1", rawURL: "https://user:pass@signer.example.com/") == nil)
        #expect(
            RemoteSignerAuthChallenge(
                status: Nip46StatusFfi(
                    state: .connecting,
                    lastError: nil,
                    authUrl: "https://signer.example.com/approve",
                    requestId: "req-1",
                    generation: 2
                )
            ) == nil
        )
    }

    @Test func userFacingErrorRedactsBunkerAndNostrConnectSecrets() {
        nonisolated struct EchoError: LocalizedError, Sendable {
            var errorDescription: String? {
                "Failed for bunker://\(String(repeating: "a", count: 64))?relay=wss://r.example&secret=topsecret"
            }
        }
        let message = UserFacingError.message(for: EchoError())
        #expect(!message.contains("topsecret"))
        #expect(message.contains("bunker://…"))
    }

    @Test func clipboardScrubberClearsOnlyUnchangedSpentBunkerLink() {
        let pasteboard = FakePasteboard(string: Self.validBunkerURI, changeCount: 10)
        let scrubber = RemoteSignerClipboardScrubber(pasteboard: pasteboard)
        let pasted = scrubber.pasteBunkerLink()
        #expect(pasted == Self.validBunkerURI)

        // Unchanged clipboard gets cleared when spent.
        scrubber.scrubIfUnchanged()
        #expect(pasteboard.clearCallCount == 1)
        #expect(pasteboard.currentString == nil)

        // A newer unrelated item copied after paste survives cleanup.
        pasteboard.setString(Self.validBunkerURI)
        _ = scrubber.pasteBunkerLink()
        pasteboard.setString("unrelated clip")
        scrubber.scrubIfUnchanged()
        #expect(pasteboard.clearCallCount == 1)
        #expect(pasteboard.currentString == "unrelated clip")
    }

    // MARK: - Pairing, approval, auth challenge, cancellation & adoption

    @Test func pairingReviewsPermissionsBeforeConnectingAndAdoptsViaBeginNip46Onboarding() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let externalAccount = AccountSummaryFfi(
            label: "Remote Alice",
            accountIdHex: Self.validSignerPubkey,
            localSigning: false,
            externalSigning: true,
            signedOut: false,
            running: true,
            unlinked: false
        )
        runtime.createdAccount = externalAccount
        runtime.onboardingState = OnboardingSnapshotFfi(
            accountIdHex: externalAccount.accountIdHex,
            recoveryEpoch: nil,
            revision: 1,
            ready: false,
            steps: [
                OnboardingStepStateFfi(
                    step: .relays,
                    status: .pending,
                    findings: [],
                    actions: [.retry],
                    checkedAt: nil
                )
            ],
            proposal: nil,
            singleDeviceNotice: nil,
            cancellationPending: false
        )
        let fakeSession = FakeNip46SessionHandle(connectedPublicKeyHex: externalAccount.accountIdHex)
        runtime.nextNip46Session = fakeSession

        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        let pasteboard = FakePasteboard(string: Self.validBunkerURI, changeCount: 1)
        let model = RemoteSignerSignInModel(
            clipboardScrubber: RemoteSignerClipboardScrubber(pasteboard: pasteboard),
            statusPollIntervalNanoseconds: 5_000_000
        )
        model.pasteFromClipboard()
        await model.preparePermissionReview { runtime }

        // Nothing connects before user approves permissions.
        #expect(fakeSession.connectCallCount == 0)
        #expect(fakeSession.approvedPermissions == nil)
        guard case .reviewPermissions(let reviewed) = model.step else {
            Issue.record("Expected reviewPermissions step, got \(model.step)")
            return
        }
        #expect(reviewed == FakeNip46SessionHandle.defaultPermissions)

        // Backing out before approval keeps the unspent link in the field.
        #expect(model.stepBack())
        #expect(model.step == .enterLink)
        #expect(model.bunkerLink == Self.validBunkerURI)

        // Prepare again, then approve and connect.
        let secondSession = FakeNip46SessionHandle(connectedPublicKeyHex: externalAccount.accountIdHex)
        runtime.nextNip46Session = secondSession
        await model.preparePermissionReview { runtime }

        var startedSetupAccountHex: String?
        var didComplete = false
        model.approveAndConnect(
            adopt: { session in
                await workspace.completeNip46SignIn(session: session) { accountIdHex in
                    startedSetupAccountHex = accountIdHex
                }
            },
            onCompleted: { didComplete = true }
        )

        // Spent link is scrubbed immediately.
        #expect(model.bunkerLink.isEmpty)
        #expect(model.linkSpent)

        for _ in 0..<100 where !didComplete {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(didComplete)
        #expect(secondSession.approvedPermissions == FakeNip46SessionHandle.defaultPermissions)
        #expect(secondSession.connectCallCount == 1)
        #expect(runtime.nip46BegunOnboardingCount == 1)
        #expect(runtime.nip46LoginCallCount == 0)
        #expect(startedSetupAccountHex == externalAccount.accountIdHex)
        #expect(workspace.phase == .onboarding)
        #expect(workspace.activeAccount?.accountIdHex == externalAccount.accountIdHex)
        #expect(workspace.activeAccount?.externalSigning == true)
        #expect(workspace.activeAccount?.localSigning == false)
        // Spent link was cleared from the unchanged clipboard.
        #expect(pasteboard.clearCallCount == 1)
    }

    @Test func completeNip46SignInFallsBackToNip46LoginWhenOnboardingUnavailable() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let externalAccount = AccountSummaryFfi(
            label: "Fallback Alice",
            accountIdHex: Self.validSignerPubkey,
            localSigning: false,
            externalSigning: true,
            signedOut: false,
            running: true,
            unlinked: false
        )
        runtime.createdAccount = externalAccount
        runtime.beginNip46OnboardingError = MarmotKitError.OnboardingActionUnavailable
        let fakeSession = FakeNip46SessionHandle(connectedPublicKeyHex: externalAccount.accountIdHex)
        runtime.nextNip46Session = fakeSession

        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        let model = RemoteSignerSignInModel(statusPollIntervalNanoseconds: 5_000_000)
        model.bunkerLink = Self.validBunkerURI
        await model.preparePermissionReview { runtime }

        var didComplete = false
        model.approveAndConnect(
            adopt: { session in
                await workspace.completeNip46SignIn(session: session)
            },
            onCompleted: { didComplete = true }
        )

        for _ in 0..<100 where !didComplete {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(didComplete)
        #expect(runtime.nip46BegunOnboardingCount == 1)
        #expect(runtime.nip46LoginCallCount == 1)
        #expect(workspace.phase == .ready)
        #expect(workspace.activeAccount?.externalSigning == true)
    }

    @Test func cancellingDuringConnectCancelsSessionAndBlocksLateReplies() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let fakeSession = FakeNip46SessionHandle()
        fakeSession.connectGate.isEnabled = true
        runtime.nextNip46Session = fakeSession

        let model = RemoteSignerSignInModel(statusPollIntervalNanoseconds: 5_000_000)
        model.bunkerLink = Self.validBunkerURI
        await model.preparePermissionReview { runtime }

        var adoptCalled = false
        model.approveAndConnect(adopt: { _ in
            adoptCalled = true
            return .completed
        })

        await fakeSession.connectGate.waitUntilReached()
        #expect(model.step == .connecting)

        model.cancelInFlightConnection()
        #expect(model.step == .enterLink)
        #expect(model.bunkerLink.isEmpty)
        #expect(fakeSession.cancelCallCount == 1)

        // Allow any cancelled task to settle; late reply must never adopt an account.
        try? await Task.sleep(nanoseconds: 25_000_000)
        #expect(!adoptCalled)
        #expect(model.step == .enterLink)
    }

    @Test func authUrlChallengeDuringConnectAcknowledgesMatchingRequestId() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let fakeSession = FakeNip46SessionHandle()
        fakeSession.connectGate.isEnabled = true
        runtime.nextNip46Session = fakeSession

        let model = RemoteSignerSignInModel(statusPollIntervalNanoseconds: 5_000_000)
        model.bunkerLink = Self.validBunkerURI
        await model.preparePermissionReview { runtime }

        var didComplete = false
        model.approveAndConnect(
            adopt: { _ in .completed },
            onCompleted: { didComplete = true }
        )

        await fakeSession.connectGate.waitUntilReached()

        // Simulate signer issuing an https:// auth_url challenge.
        fakeSession.currentStatus = Nip46StatusFfi(
            state: .approval,
            lastError: nil,
            authUrl: "https://signer.example.com/auth/123",
            requestId: "req-42",
            generation: 5
        )

        for _ in 0..<50 where model.authChallenge == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(model.authChallenge?.displayHost == "signer.example.com")
        #expect(model.authChallenge?.requestId == "req-42")

        model.acknowledgeAuthChallenge()
        #expect(model.hasAcknowledgedAuth)
        #expect(fakeSession.completedAuthRequestIds == ["req-42"])

        fakeSession.connectGate.release()
        for _ in 0..<50 where !didComplete {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(didComplete)
    }

    @Test func declinedAndUnlinkedAttemptsReportActionableErrorsAndPreserveExistingProfiles() async {
        let existingLocal = AccountSummaryFfi(
            label: "Local Bob",
            accountIdHex: String(repeating: "b", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let unlinkedRemote = AccountSummaryFfi(
            label: "Unlinked Carol",
            accountIdHex: Self.validSignerPubkey,
            localSigning: false,
            externalSigning: true,
            signedOut: true,
            running: false,
            unlinked: true
        )
        let runtime = FakeMarmotRuntime(accounts: [existingLocal, unlinkedRemote])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()

        // 1. Declined by signer.
        let rejectedSession = FakeNip46SessionHandle()
        rejectedSession.connectError = Nip46ErrorFfi.Rejected
        runtime.nextNip46Session = rejectedSession

        let model = RemoteSignerSignInModel(statusPollIntervalNanoseconds: 5_000_000)
        model.bunkerLink = Self.validBunkerURI
        await model.preparePermissionReview { runtime }
        model.approveAndConnect(adopt: { _ in .completed })

        for _ in 0..<50 {
            if case .failed = model.step { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(model.step == .failed(RemoteSignerErrorCopy.message(for: Nip46ErrorFfi.Rejected, context: .signIn)))
        #expect(workspace.activeAccount?.accountIdHex == existingLocal.accountIdHex)

        // 2. AccountUnlinked during adoption.
        model.startOver()
        #expect(model.step == .enterLink)
        #expect(model.bunkerLink.isEmpty)

        let readySession = FakeNip46SessionHandle(connectedPublicKeyHex: unlinkedRemote.accountIdHex)
        runtime.nextNip46Session = readySession
        runtime.beginNip46OnboardingError = MarmotKitError.AccountUnlinked(accountRef: unlinkedRemote.label)

        model.bunkerLink = Self.validBunkerURI
        await model.preparePermissionReview { runtime }

        var unlinkedPresented: AccountItem?
        model.approveAndConnect(
            adopt: { session in
                await workspace.completeNip46SignIn(session: session)
            },
            onAccountUnlinked: { unlinkedPresented = $0 }
        )

        for _ in 0..<50 where unlinkedPresented == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(unlinkedPresented?.accountRef == unlinkedRemote.label)
        #expect(workspace.activeAccount?.accountIdHex == existingLocal.accountIdHex)
    }

    // MARK: - Interactive Account Setup reconnect & auth challenge

    @Test func accountSetupRecognizesReconnectSignerActionOnWaitingSteps() {
        let snapshot = OnboardingSnapshotFfi(
            accountIdHex: Self.validSignerPubkey,
            recoveryEpoch: nil,
            revision: 2,
            ready: false,
            steps: [
                OnboardingStepStateFfi(
                    step: .profile,
                    status: .waitingForSigner,
                    findings: [.preview(issue: .signerUnavailable, endpoint: nil)],
                    actions: [.reconnectSigner, .retry],
                    checkedAt: nil
                ),
                OnboardingStepStateFfi(
                    step: .relays,
                    status: .waitingForSigner,
                    findings: [.preview(issue: .signerRejected, endpoint: nil)],
                    actions: [.reconnectSigner],
                    checkedAt: nil
                ),
                OnboardingStepStateFfi(
                    step: .keyPackage,
                    status: .waitingForSigner,
                    findings: [.preview(issue: .signerUnavailable, endpoint: nil)],
                    actions: [.reconnectSigner, .retry],
                    checkedAt: nil
                ),
            ],
            proposal: nil,
            singleDeviceNotice: nil,
            cancellationPending: false
        )

        #expect(!AccountSetupNoActionLines.offersNoAction(.profile, in: snapshot))
        #expect(!AccountSetupNoActionLines.offersNoAction(.relays, in: snapshot))
        #expect(!AccountSetupNoActionLines.offersNoAction(.keyPackage, in: snapshot))
        #expect(AccountSetupProfilePlan(snapshot: snapshot).canReconnectSigner)
        #expect(AccountSetupRelayPlan(snapshot: snapshot, step: .relays).primaryAction == .reconnectSigner)
    }

    @Test func onboardingCoordinatorResumesSignerAndSurfacesAuthChallengeDuringBusyStep() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let session = FakeNip46SessionHandle(
            status: Nip46StatusFfi(
                state: .approval,
                lastError: nil,
                authUrl: "https://signer.example.com/setup-auth",
                requestId: "setup-req-1",
                generation: 1
            )
        )
        runtime.nip46SessionsByAccountRef["remote-acc"] = session
        runtime.onboardingRunGate.isEnabled = true
        runtime.onboardingState = OnboardingSnapshotFfi(
            accountIdHex: Self.validSignerPubkey,
            recoveryEpoch: nil,
            revision: 2,
            ready: true,
            steps: [],
            proposal: nil,
            singleDeviceNotice: nil,
            cancellationPending: false
        )

        let coordinator = OnboardingCoordinator(
            accountRef: "remote-acc",
            runtime: runtime,
            isExternalSigner: true,
            signerPollIntervalNanoseconds: 5_000_000
        )

        let runTask = Task { await coordinator.run() }
        for _ in 0..<50 where coordinator.signerAuthChallenge == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(coordinator.signerAuthChallenge?.displayHost == "signer.example.com")
        coordinator.acknowledgeSignerAuthChallenge()
        #expect(coordinator.hasAcknowledgedSignerAuth)
        #expect(session.completedAuthRequestIds == ["setup-req-1"])

        runtime.onboardingRunGate.release()
        await runTask.value
        #expect(coordinator.signerAuthChallenge == nil)
    }

    // MARK: - Settings remote signer status & deliberate disconnect

    @Test func settingsModelLoadsStatusPingsApprovesPermissionsAndDisconnects() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let session = FakeNip46SessionHandle(
            status: Nip46StatusFfi(
                state: .permissionApproval,
                lastError: .PermissionApprovalRequired,
                authUrl: nil,
                requestId: nil,
                generation: 1
            )
        )
        runtime.nip46SessionsByAccountRef["remote-acc"] = session

        let settings = RemoteSignerSettingsViewModel(
            accountRef: "remote-acc",
            isExternalSigner: true,
            runtime: runtime
        )

        await settings.load()
        #expect(settings.status == .permissionApprovalRequired)
        #expect(settings.pendingPermissions == FakeNip46SessionHandle.defaultPermissions)

        await settings.approvePendingPermissions()
        #expect(session.approvedPermissions == FakeNip46SessionHandle.defaultPermissions)
        #expect(settings.pendingPermissions == nil)

        // Simulate signer connected & check connection via ping.
        session.currentStatus = Nip46StatusFfi(
            state: .ready,
            lastError: nil,
            authUrl: nil,
            requestId: nil,
            generation: 2
        )
        await settings.checkConnection()
        #expect(session.pingCallCount == 1)
        #expect(settings.status == .connected)

        // Deliberate disconnect logs out and removes credentials.
        await settings.disconnectRemoteSigner()
        #expect(session.logoutCallCount == 1)
        #expect(runtime.nip46RemovedAccountRefs == ["remote-acc"])
        #expect(settings.status == .disconnected)
        #expect(!settings.canDisconnect)
    }

    @Test func settingsDisconnectRemainsRetryableWhenCredentialRemovalFails() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let session = FakeNip46SessionHandle(
            status: Nip46StatusFfi(
                state: .ready,
                lastError: nil,
                authUrl: nil,
                requestId: nil,
                generation: 1
            )
        )
        runtime.nip46SessionsByAccountRef["remote-acc"] = session
        runtime.nip46RemoveError = MarmotKitError.Nip46(reason: .Storage)

        let settings = RemoteSignerSettingsViewModel(
            accountRef: "remote-acc",
            isExternalSigner: true,
            runtime: runtime
        )
        await settings.load()
        await settings.disconnectRemoteSigner()

        #expect(settings.error != nil)
        #expect(runtime.nip46RemovedAccountRefs.isEmpty)

        // Retry after storage recovers.
        runtime.nip46RemoveError = nil
        await settings.disconnectRemoteSigner()
        #expect(runtime.nip46RemovedAccountRefs == ["remote-acc"])
        #expect(settings.status == .disconnected)
        #expect(!settings.canDisconnect)
    }

    @Test func settingsDisconnectRetainsRetryActionAndShowsRemovalErrorWhenLogoutAlsoFails() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let session = FakeNip46SessionHandle(
            status: Nip46StatusFfi(
                state: .ready,
                lastError: nil,
                authUrl: nil,
                requestId: nil,
                generation: 1
            )
        )
        session.logoutError = Nip46ErrorFfi.Timeout
        runtime.nip46SessionsByAccountRef["remote-acc"] = session
        runtime.nip46RemoveError = MarmotKitError.Nip46(reason: .Storage)

        let settings = RemoteSignerSettingsViewModel(
            accountRef: "remote-acc",
            isExternalSigner: true,
            runtime: runtime
        )
        await settings.load()
        await settings.disconnectRemoteSigner()

        // Vault deletion error must win over courtesy logout timeout, and Disconnect stays retryable.
        #expect(settings.error == RemoteSignerErrorCopy.message(for: MarmotKitError.Nip46(reason: .Storage)))
        #expect(settings.canDisconnect)

        // Even when logout succeeds (moving transport status to `.loggedOut`) and removal fails,
        // Disconnect must stay available until `nip46Remove` succeeds.
        session.logoutError = nil
        await settings.disconnectRemoteSigner()
        #expect(settings.status == .loggedOut)
        #expect(settings.canDisconnect)

        runtime.nip46RemoveError = nil
        await settings.disconnectRemoteSigner()
        #expect(runtime.nip46RemovedAccountRefs == ["remote-acc"])
        #expect(!settings.canDisconnect)
    }

    @Test func settingsCheckConnectionSurfacesMidFlightAuthChallengeAndPreservesApprovalStatus() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let pingGate = AsyncFfiGate()
        pingGate.isEnabled = true
        defer { pingGate.release() }
        let session = FakeNip46SessionHandle(
            status: Nip46StatusFfi(
                state: .ready,
                lastError: nil,
                authUrl: nil,
                requestId: nil,
                generation: 1
            )
        )
        session.onPing = { handle in
            handle.currentStatus = Nip46StatusFfi(
                state: .approval,
                lastError: nil,
                authUrl: "https://signer.example.com/approve?req=ping-1",
                requestId: "ping-req-1",
                generation: 2
            )
            await pingGate.passIfArmed()
            handle.currentStatus = Nip46StatusFfi(
                state: .permissionApproval,
                lastError: .PermissionApprovalRequired,
                authUrl: nil,
                requestId: nil,
                generation: 3
            )
        }
        runtime.nip46SessionsByAccountRef["remote-acc"] = session

        let settings = RemoteSignerSettingsViewModel(
            accountRef: "remote-acc",
            isExternalSigner: true,
            runtime: runtime,
            statusPollIntervalNanoseconds: 5_000_000
        )
        await settings.load()

        let checkTask = Task { await settings.checkConnection() }
        for _ in 0..<60 where settings.authChallenge == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(settings.authChallenge?.requestId == "ping-req-1")
        #expect(settings.authChallenge?.displayHost == "signer.example.com")
        #expect(settings.status == .approvalRequired)

        pingGate.release()
        await checkTask.value
        // After ping resolves with pending permission approval, status must not be overwritten with `.connected`.
        #expect(settings.status == .permissionApprovalRequired)
        #expect(settings.pendingPermissions != nil)
    }

    @Test func spentBunkerLinkIsScrubbedFromClipboardOnFailureAndCancelAndSessionIsCancelled() async {
        // Failure path: clipboard scrubbed as soon as pairing begins, and session is cancelled.
        let failPasteboard = FakePasteboard(string: Self.validBunkerURI, changeCount: 10)
        let failScrubber = RemoteSignerClipboardScrubber(pasteboard: failPasteboard)
        let failModel = RemoteSignerSignInModel(clipboardScrubber: failScrubber)
        let failRuntime = FakeMarmotRuntime(accounts: [])
        let failSession = FakeNip46SessionHandle()
        failSession.connectError = Nip46ErrorFfi.Rejected
        failRuntime.nextNip46Session = failSession

        failModel.pasteFromClipboard()
        await failModel.preparePermissionReview { failRuntime }
        failModel.approveAndConnect(adopt: { _ in .completed })
        for _ in 0..<50 {
            if case .failed = failModel.step { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        if case .failed = failModel.step {} else { Issue.record("Expected failed step") }
        #expect(failPasteboard.clearCallCount == 1)
        #expect(failPasteboard.currentString == nil)
        #expect(failSession.cancelCallCount == 1)

        // Cancel path: clipboard scrubbed as soon as pairing begins, stays scrubbed after cancel.
        let cancelPasteboard = FakePasteboard(string: Self.validBunkerURI, changeCount: 20)
        let cancelScrubber = RemoteSignerClipboardScrubber(pasteboard: cancelPasteboard)
        let cancelModel = RemoteSignerSignInModel(clipboardScrubber: cancelScrubber)
        let cancelRuntime = FakeMarmotRuntime(accounts: [])
        let cancelSession = FakeNip46SessionHandle()
        cancelSession.connectGate.isEnabled = true
        defer { cancelSession.connectGate.release() }
        cancelRuntime.nextNip46Session = cancelSession

        cancelModel.pasteFromClipboard()
        await cancelModel.preparePermissionReview { cancelRuntime }
        cancelModel.approveAndConnect(adopt: { _ in .completed })
        await cancelSession.connectGate.waitUntilReached()
        cancelModel.cancelInFlightConnection()

        #expect(cancelModel.step == .enterLink)
        #expect(cancelPasteboard.clearCallCount == 1)
        #expect(cancelPasteboard.currentString == nil)
        #expect(cancelSession.cancelCallCount == 1)
    }

    @Test func supersededPermissionPreparationCancelsStaleSessionAndDoesNotOverwriteResetState() async {
        let model = RemoteSignerSignInModel()
        let runtime = FakeMarmotRuntime(accounts: [])
        let staleSession = FakeNip46SessionHandle()
        runtime.nextNip46Session = staleSession
        let providerGate = AsyncFfiGate()
        providerGate.isEnabled = true
        defer { providerGate.release() }

        model.bunkerLink = Self.validBunkerURI
        let prepareTask = Task {
            await model.preparePermissionReview {
                await providerGate.passIfArmed()
                return runtime
            }
        }
        await providerGate.waitUntilReached()

        // User backs out / resets while preparation is suspended.
        model.reset()
        providerGate.release()
        await prepareTask.value

        #expect(model.step == .enterLink)
        #expect(model.bunkerLink.isEmpty)
        #expect(runtime.nip46NewConfigJSONs.isEmpty)
        #expect(staleSession.cancelCallCount == 0)

        // Also exercise discarding an already-created session when reset occurs during `nip46New`.
        let enteredNew = DispatchSemaphore(value: 0)
        let releaseNew = DispatchSemaphore(value: 0)
        let lateSession = FakeNip46SessionHandle()
        runtime.nip46SessionFactory = { _ in
            enteredNew.signal()
            releaseNew.wait()
            return lateSession
        }
        model.bunkerLink = Self.validBunkerURI
        let latePrepare = Task {
            await model.preparePermissionReview { runtime }
        }
        await Task.detached { enteredNew.wait() }.value
        model.reset()
        releaseNew.signal()
        await latePrepare.value

        #expect(model.step == .enterLink)
        #expect(lateSession.cancelCallCount == 1)
    }

    @Test func reconnectUsesNip46ReplaceForBoundAccountsAndNip46RegisterWhenUnbound() async {
        let runtime = FakeMarmotRuntime(accounts: [])
        let initialSession = FakeNip46SessionHandle(
            status: Nip46StatusFfi(
                state: .ready,
                lastError: nil,
                authUrl: nil,
                requestId: nil,
                generation: 1
            )
        )
        runtime.nip46SessionsByAccountRef["remote-acc"] = initialSession

        let settings = RemoteSignerSettingsViewModel(
            accountRef: "remote-acc",
            isExternalSigner: true,
            runtime: runtime
        )
        await settings.load()

        // 1. Reconnecting an already-bound account hits `.AccountBound` on register, resumes, and
        //    replaces via `nip46Replace`.
        let replacementSession = FakeNip46SessionHandle(connectedPublicKeyHex: Self.validSignerPubkey)
        runtime.nextNip46Session = replacementSession
        settings.reconnectModel.bunkerLink = Self.validBunkerURI
        await settings.reconnectModel.preparePermissionReview { runtime }

        var replacedCompleted = false
        settings.reconnectModel.approveAndReconnect(
            accountRef: settings.accountRef,
            runtime: runtime,
            onCompleted: { replacedCompleted = true }
        )
        for _ in 0..<50 where !replacedCompleted {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(replacedCompleted)
        #expect(runtime.nip46ReplacedAccountRefs == ["remote-acc"])
        #expect(runtime.nip46RegisteredAccountRefs.isEmpty)
        #expect(runtime.nip46SessionsByAccountRef["remote-acc"] === replacementSession)

        // 2. After disconnecting (`nip46Remove`), reconnecting registers directly via `nip46Register`.
        await settings.disconnectRemoteSigner()
        #expect(runtime.nip46SessionsByAccountRef["remote-acc"] == nil)

        let freshSession = FakeNip46SessionHandle(connectedPublicKeyHex: Self.validSignerPubkey)
        runtime.nextNip46Session = freshSession
        settings.reconnectModel.bunkerLink = Self.validBunkerURI
        await settings.reconnectModel.preparePermissionReview { runtime }

        var registeredCompleted = false
        settings.reconnectModel.approveAndReconnect(
            accountRef: settings.accountRef,
            runtime: runtime,
            onCompleted: { registeredCompleted = true }
        )
        for _ in 0..<50 where !registeredCompleted {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(registeredCompleted)
        #expect(runtime.nip46RegisteredAccountRefs == ["remote-acc"])
        #expect(runtime.nip46SessionsByAccountRef["remote-acc"] === freshSession)
    }

    @Test func genericFailureAsksForLinkReentryOnlyAfterPairingStarts() {
        let error = MarmotKitError.Runtime(details: "Internal diagnostic")
        let fallback = L10n.string("White Noise couldn’t finish connecting. Enter a bunker link to try again.")
        for context in [RemoteSignerErrorCopy.Context.signIn, .reconnect] {
            #expect(RemoteSignerErrorCopy.message(for: error, context: context) == fallback)
            #expect(RemoteSignerErrorCopy.message(for: Nip46ErrorFfi.Unsupported, context: context) == fallback)
        }
        #expect(RemoteSignerErrorCopy.message(for: error, context: .linkEntry) == UserFacingError.message(for: error))
    }

    @Test func remoteSignerErrorCopyDistinguishesAccountBoundAndClientKeyInUseFromBusy() {
        let busy = RemoteSignerErrorCopy.message(for: Nip46ErrorFfi.Busy)
        let accountBound = RemoteSignerErrorCopy.message(for: Nip46ErrorFfi.AccountBound)
        let clientKeyInUse = RemoteSignerErrorCopy.message(for: Nip46ErrorFfi.ClientKeyInUse)
        #expect(accountBound != busy)
        #expect(clientKeyInUse != busy)
        #expect(accountBound != clientKeyInUse)
        #expect(accountBound == RemoteSignerErrorCopy.message(for: MarmotKitError.Nip46(reason: .AccountBound)))
        #expect(clientKeyInUse == RemoteSignerErrorCopy.message(for: MarmotKitError.Nip46(reason: .ClientKeyInUse)))
    }
}

@MainActor
private final class FakePasteboard: RemoteSignerPasteboard {
    private(set) var changeCount: Int
    private(set) var currentString: String?
    private(set) var clearCallCount = 0

    init(string: String?, changeCount: Int = 0) {
        self.currentString = string
        self.changeCount = changeCount
    }

    func setString(_ value: String?) {
        currentString = value
        changeCount += 1
    }

    func readString() -> String? {
        currentString
    }

    func clearContents() {
        clearCallCount += 1
        currentString = nil
        changeCount += 1
    }
}
