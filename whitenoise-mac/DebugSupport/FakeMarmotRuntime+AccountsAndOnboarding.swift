// coverage:ignore-file
//
//  FakeMarmotRuntime+AccountsAndOnboarding.swift
//
//  Accounts, profiles, follows, relays, onboarding, user discovery, blocked users and account attention on `FakeMarmotRuntime`.
//

#if DEBUG
    import Foundation
    import MarmotKit

    nonisolated extension FakeMarmotRuntime {
        /// Overrides the account's published NIP-65 write relays, so a test can prove a peer
        /// profile refresh searches them alongside the seed relays.
        func installAccountNip65Relays(_ relays: [String]) {
            relayLists = AccountRelayListsFfi(
                complete: relayLists.complete,
                missing: relayLists.missing,
                defaultRelays: relayLists.defaultRelays,
                bootstrapRelays: relayLists.bootstrapRelays,
                nip65: RelayListFfi(kind: 10002, relays: relays),
                inbox: relayLists.inbox
            )
        }
        nonisolated struct UserSearchCall: Equatable {
            let accountIdHex: String
            let query: String
            let radiusStart: UInt8
            let radiusEnd: UInt8
        }
        func releaseListAccountsGate() { listAccountsGate.release() }
        func listAccounts() throws -> [AccountSummaryFfi] {
            recordSyncCall("listAccounts")
            listAccountsGate.passIfArmed()
            if let listAccountsError { throw listAccountsError }
            return listedAccountsOverride ?? storedAccounts
        }
        func npub(accountIdHex: String) -> String? {
            recordSyncCall("npub")
            return "npub1\(accountIdHex.prefix(12))"
        }
        func displayName(accountIdHex: String) -> String? {
            recordSyncCall("displayName")
            guard !accountIdsMissingProfiles.contains(accountIdHex) else { return nil }
            let resolvedProfile = profilesByAccountId[accountIdHex] ?? profile
            return resolvedProfile.displayName ?? resolvedProfile.name
        }
        func userProfile(accountIdHex: String) throws -> UserProfileMetadataFfi? {
            recordedStateLock.withLock { _userProfileCallCount += 1 }
            recordSyncCall("userProfile")
            // Test-only hook fired inside the off-main profile-resolution batch, used to
            // simulate a slow batch advancing the wall clock so the post-FFI cache stamp can
            // be distinguished from a pre-FFI one (whitenoise-mac#181).
            onUserProfileLookup?(accountIdHex)
            // Snapshot the result *before* the gate so a held older load returns its account's profile
            // and a later switch/reinstall cannot retroactively change them (issue #283).
            let result: UserProfileMetadataFfi? =
                accountIdsMissingProfiles.contains(accountIdHex) ? nil : (profilesByAccountId[accountIdHex] ?? profile)
            userProfileGate.passIfArmed()
            if let userProfileError { throw userProfileError }
            return result
        }
        func releaseUserProfileGate() {
            userProfileGate.release()
        }
        func normalizeMemberRef(memberRef: String) throws -> MemberRefFfi {
            recordSyncCall("normalizeMemberRef")
            if let member = normalizedMembersByRef[memberRef] {
                return member
            }
            return MemberRefFfi(
                memberRef: memberRef,
                accountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
                npub: "npub1alyce"
            )
        }
        func refreshProfile(accountIdHex: String, relays: [String]) async throws {
            recordedStateLock.withLock {
                _refreshedProfileIds.append(accountIdHex)
                _lastProfileRefreshRelays = relays
            }
            if let delay = profileRefreshDelaysByAccountId[accountIdHex] {
                try await Task.sleep(nanoseconds: delay)
            }
            if let onRefreshProfile { await onRefreshProfile(accountIdHex) }
        }
        func clearRefreshedProfileIds() {
            recordedStateLock.withLock { _refreshedProfileIds = [] }
        }
        func installProfile(accountIdHex: String, profile: UserProfileMetadataFfi) {
            profilesByAccountId[accountIdHex] = profile
        }
        func installRelayLists(
            defaultRelays: [String],
            bootstrapRelays: [String],
            nip65: [String],
            inbox: [String],
            complete: Bool = true,
            missing: [MissingRelayListKindFfi] = []
        ) {
            relayLists = AccountRelayListsFfi(
                complete: complete,
                missing: missing,
                defaultRelays: defaultRelays,
                bootstrapRelays: bootstrapRelays,
                nip65: RelayListFfi(kind: 10002, relays: nip65),
                inbox: RelayListFfi(kind: 10050, relays: inbox)
            )
        }
        func installNormalizedMemberRef(query: String, accountIdHex: String, npub: String) {
            normalizedMembersByRef[query] = MemberRefFfi(
                memberRef: query,
                accountIdHex: accountIdHex,
                npub: npub
            )
        }
        /// The relay arguments of every account-creating call, in order: identity creation, legacy
        /// login, and onboarding (whose `discoveryRelays` stand in for bootstrap).
        nonisolated struct AccountRelayArguments: Equatable {
            var defaultRelays: [String]
            var bootstrapRelays: [String]
            var inboxRelays: [String]
        }
        func createIdentityWithProfile(
            defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
        ) async throws -> IdentityCreationResultFfi {
            accountRelayArguments.append(
                .init(defaultRelays: defaultRelays, bootstrapRelays: bootstrapRelays, inboxRelays: inboxRelays))
            guard let createdAccount else { throw FakeMarmotRuntimeError.missingCreatedAccount }
            await createIdentityGate.passIfArmed()
            addOrReplaceAccount(createdAccount)
            return IdentityCreationResultFfi(account: createdAccount, profile: profile, readiness: setupReadiness)
        }
        func createIdentityWithInitialProfile(
            profile initialProfile: UserProfileMetadataFfi, defaultRelays: [String], bootstrapRelays: [String],
            inboxRelays: [String]
        ) async throws -> IdentityCreationResultFfi {
            initialProfileArguments.append(initialProfile)
            accountRelayArguments.append(
                .init(defaultRelays: defaultRelays, bootstrapRelays: bootstrapRelays, inboxRelays: inboxRelays))
            guard let createdAccount else { throw FakeMarmotRuntimeError.missingCreatedAccount }
            await createIdentityGate.passIfArmed()
            addOrReplaceAccount(createdAccount)
            if !ignoresInitialProfile { profile = initialProfile }
            return IdentityCreationResultFfi(account: createdAccount, profile: profile, readiness: setupReadiness)
        }
        func releaseCreateIdentityGate() {
            createIdentityGate.release()
        }
        func login(
            identity: String, defaultRelays: [String], bootstrapRelays: [String], inboxRelays: [String]
        ) async throws -> AccountSummaryFfi {
            accountRelayArguments.append(
                .init(defaultRelays: defaultRelays, bootstrapRelays: bootstrapRelays, inboxRelays: inboxRelays))
            guard let createdAccount else { throw FakeMarmotRuntimeError.missingCreatedAccount }
            await loginGate.passIfArmed()
            addOrReplaceAccount(createdAccount)
            return createdAccount
        }
        func beginOnboarding(nsec: String, options: OnboardingOptionsFfi) async throws -> OnboardingSnapshotFfi {
            if let beginOnboardingError { throw beginOnboardingError }
            accountRelayArguments.append(
                .init(
                    defaultRelays: options.defaultRelays, bootstrapRelays: options.discoveryRelays,
                    inboxRelays: options.inboxRelays))
            guard let createdAccount else { throw FakeMarmotRuntimeError.missingCreatedAccount }
            begunOnboardingIdentities.append(nsec)
            await loginGate.passIfArmed()
            addOrReplaceAccount(createdAccount)
            if let onboardingState { return onboardingState }
            let ready = OnboardingSnapshotFfi(
                accountIdHex: createdAccount.accountIdHex,
                recoveryEpoch: nil,
                revision: 1,
                ready: true,
                steps: [],
                proposal: nil,
                singleDeviceNotice: nil,
                cancellationPending: false
            )
            onboardingState = ready
            return ready
        }
        func beginExternalSignerOnboarding(
            publicKey: String,
            signer: ExternalAccountSignerFfi,
            options: OnboardingOptionsFfi
        ) async throws -> OnboardingSnapshotFfi {
            try await beginOnboarding(nsec: publicKey, options: options)
        }
        func nip46New(configJson: String) throws -> any Nip46SessionHandle {
            nip46NewConfigJSONs.append(configJson)
            if let nip46NewError { throw nip46NewError }
            if let factory = nip46SessionFactory {
                return try factory(configJson)
            }
            if let next = nextNip46Session {
                nextNip46Session = nil
                return next
            }
            return FakeNip46SessionHandle()
        }
        func beginNip46Onboarding(
            session: any Nip46SessionHandle,
            options: OnboardingOptionsFfi
        ) async throws -> OnboardingSnapshotFfi {
            nip46BegunOnboardingCount += 1
            if let beginNip46OnboardingError { throw beginNip46OnboardingError }
            guard session.status().state == .ready else {
                throw MarmotKitError.Nip46(reason: .Unavailable)
            }
            accountRelayArguments.append(
                .init(
                    defaultRelays: options.defaultRelays,
                    bootstrapRelays: options.discoveryRelays,
                    inboxRelays: options.inboxRelays
                ))
            guard let createdAccount else { throw FakeMarmotRuntimeError.missingCreatedAccount }
            let externalSummary = AccountSummaryFfi(
                label: createdAccount.label,
                accountIdHex: createdAccount.accountIdHex,
                localSigning: false,
                externalSigning: true,
                signedOut: false,
                running: createdAccount.running,
                unlinked: createdAccount.unlinked
            )
            await loginGate.passIfArmed()
            addOrReplaceAccount(externalSummary)
            nip46SessionsByAccountRef[externalSummary.label] = session
            if let onboardingState { return onboardingState }
            let ready = OnboardingSnapshotFfi(
                accountIdHex: externalSummary.accountIdHex,
                recoveryEpoch: nil,
                revision: 1,
                ready: true,
                steps: [],
                proposal: nil,
                singleDeviceNotice: nil,
                cancellationPending: false
            )
            onboardingState = ready
            return ready
        }
        func nip46Login(
            session: any Nip46SessionHandle,
            defaultRelays: [String],
            bootstrapRelays: [String],
            inboxRelays: [String]
        ) async throws -> AccountSummaryFfi {
            nip46LoginCallCount += 1
            if let nip46LoginError { throw nip46LoginError }
            guard session.status().state == .ready else {
                throw MarmotKitError.Nip46(reason: .Unavailable)
            }
            accountRelayArguments.append(
                .init(
                    defaultRelays: defaultRelays,
                    bootstrapRelays: bootstrapRelays,
                    inboxRelays: inboxRelays
                ))
            guard let createdAccount else { throw FakeMarmotRuntimeError.missingCreatedAccount }
            let externalSummary = AccountSummaryFfi(
                label: createdAccount.label,
                accountIdHex: createdAccount.accountIdHex,
                localSigning: false,
                externalSigning: true,
                signedOut: false,
                running: true,
                unlinked: createdAccount.unlinked
            )
            await loginGate.passIfArmed()
            addOrReplaceAccount(externalSummary)
            nip46SessionsByAccountRef[externalSummary.label] = session
            return externalSummary
        }
        func nip46Register(accountRef: String, session: any Nip46SessionHandle) async throws {
            if let nip46RegisterError { throw nip46RegisterError }
            guard session.status().state == .ready else {
                throw MarmotKitError.Nip46(reason: .Unavailable)
            }
            if nip46SessionsByAccountRef[accountRef] != nil {
                throw MarmotKitError.Nip46(reason: .AccountBound)
            }
            nip46RegisteredAccountRefs.append(accountRef)
            nip46SessionsByAccountRef[accountRef] = session
        }
        func nip46Replace(current: any Nip46SessionHandle, replacement: any Nip46SessionHandle) async throws {
            if let nip46ReplaceError { throw nip46ReplaceError }
            guard replacement.status().state == .ready else {
                throw MarmotKitError.Nip46(reason: .Unavailable)
            }
            nip46ReplaceCallCount += 1
            guard let matching = nip46SessionsByAccountRef.first(where: { $0.value === current }) else {
                throw MarmotKitError.Nip46(reason: .Unavailable)
            }
            nip46ReplacedAccountRefs.append(matching.key)
            nip46SessionsByAccountRef[matching.key] = replacement
        }
        func nip46Resume(accountRef: String) async throws -> any Nip46SessionHandle {
            if let nip46ResumeError { throw nip46ResumeError }
            guard let session = nip46SessionsByAccountRef[accountRef] else {
                throw MarmotKitError.ExternalSignerUnavailable(account: accountRef)
            }
            return session
        }
        func nip46Remove(accountRef: String) async throws {
            if let nip46RemoveError { throw nip46RemoveError }
            nip46RemovedAccountRefs.append(accountRef)
            nip46SessionsByAccountRef.removeValue(forKey: accountRef)
        }
        func releaseLoginGate() {
            loginGate.release()
        }
        /// Mirrors the real runtime: `login` / `createIdentityWithProfile` add the account to
        /// the known set (replacing any existing entry with the same id) rather
        /// than discarding accounts already brought up this session. The account is
        /// not marked `running` here — only `start()` brings accounts online, which
        /// is the behaviour issues #31 / #74 exercise.
        private func addOrReplaceAccount(_ account: AccountSummaryFfi) {
            if let index = storedAccounts.firstIndex(where: { $0.accountIdHex == account.accountIdHex }) {
                storedAccounts[index] = account
            } else {
                storedAccounts.append(account)
            }
        }
        func publishUserProfileUsingAccountRelays(
            accountRef: String, profile: UserProfileMetadataFfi
        ) async throws -> UserProfileMetadataFfi {
            publishUserProfileCallCount += 1
            lastPublishedProfileAccountRef = accountRef
            if let publishUserProfileError {
                throw publishUserProfileError
            }
            self.profile = profile
            lastPublishedProfile = profile
            await publishUserProfileGate.passIfArmed()
            return profile
        }
        func uploadProfileImage(accountRef: String, data: Data, mediaType: String, blossomServer: String?) async throws
            -> String
        {
            uploadedProfileImageData = data
            uploadedProfileImageMediaType = mediaType
            uploadedProfileImageBlossomServer = blossomServer
            return uploadedProfileImageURL
        }
        func releasePublishUserProfileGate() {
            publishUserProfileGate.release()
        }
        func accountRelayLists(accountRef: String) throws -> AccountRelayListsFfi {
            accountRelayListsCallCount += 1
            recordSyncCall("accountRelayLists")
            relayListsGate.passIfArmed()
            if let relayListsError { throw relayListsError }
            return relayLists
        }
        func accountRelayHealth(accountRef: String) async throws -> AccountRelayHealthFfi {
            // The answer is fixed when the read starts, so a held read answers with what is old by then.
            let (call, answer) = recordedStateLock.withLock {
                _relayHealthCallCount += 1
                return (_relayHealthCallCount, _relayHealthRecord)
            }
            try await relayHealthHandler?(call)
            return answer
        }
        func dismissRelayWarning(
            accountRef: String, kind: RelayWarningKindFfi, affectedRelaysFingerprint: String
        ) async throws -> AccountRelayHealthFfi {
            for index in relayHealthRecord.warnings.indices
            where relayHealthRecord.warnings[index].kind == kind
                && relayHealthRecord.warnings[index].affectedRelaysFingerprint == affectedRelaysFingerprint
            {
                guard relayHealthRecord.warnings[index].severity != .critical else {
                    throw MarmotKitError.RelayWarningNotDismissible
                }
                relayHealthRecord.warnings[index].dismissed = true
            }
            return relayHealthRecord
        }
        func proposeRelayRepair(accountRef: String, scope: RelayRepairScopeFfi) async throws
            -> RelayRepairProposalFfi
        {
            recordedStateLock.withLock { _relayRepairScopes.append(scope) }
            if let relayRepairError { throw relayRepairError }
            return relayRepair
                ?? RelayRepairProposalFfi(
                    scope: scope, mode: .noChanges, proposalId: "none", baseInboxEventId: nil,
                    baseNip65EventId: nil, baseInboxCreatedAt: nil, baseNip65CreatedAt: nil, inboxChanges: [],
                    nip65Changes: [], adding: [], removing: [], retaining: [])
        }
        func applyRelayRepair(accountRef: String, proposal: RelayRepairProposalFfi) async throws
            -> RelayRepairApplyOutcomeFfi
        {
            guard proposal == relayRepair else { throw MarmotKitError.StaleRelayRepairProposal }
            if let relayRepairError { throw relayRepairError }
            relayLists.inbox = RelayListFfi(
                kind: relayLists.inbox.kind, relays: (proposal.retaining + proposal.adding).map(\.url))
            relayHealthRecord.warnings = []
            relayRepair = nil
            return RelayRepairApplyOutcomeFfi(
                inboxPublished: true, nip65Published: false, inboxEventId: nil, nip65EventId: nil, inboxError: nil,
                nip65Error: nil, health: relayHealthRecord)
        }
        func localAccountKeyPackages(accountRef: String) throws -> [AccountKeyPackageInventoryEntryFfi] {
            localAccountKeyPackagesCallCount += 1
            return keyPackages.map {
                AccountKeyPackageInventoryEntryFfi(record: $0, localState: $0.local ? .current : .notLocal)
            }
        }
        func refreshAccountKeyPackages(accountRef: String, bootstrapRelays: [String]) async throws
            -> [AccountKeyPackageInventoryEntryFfi]
        {
            refreshAccountKeyPackagesCallCount += 1
            lastPackageFetchBootstrapRelays = bootstrapRelays
            return try localAccountKeyPackages(accountRef: accountRef)
        }
        func accountKeyPackageRelayEvents(accountRef: String, bootstrapRelays: [String]) async throws
            -> [AccountKeyPackageRelayEventFfi]
        {
            accountKeyPackageRelayEventsCallCount += 1
            lastPackageFetchBootstrapRelays = bootstrapRelays
            return keyPackages.map { record in
                AccountKeyPackageRelayEventFfi(
                    accountIdHex: record.accountIdHex,
                    keyPackageId: record.keyPackageId,
                    keyPackageRefHex: record.keyPackageRefHex,
                    eventIdHex: record.eventIdHex,
                    createdAt: record.publishedAt,
                    keyPackageBytes: record.keyPackageBytes,
                    sourceRelays: record.sourceRelays,
                    isCurrent: record.local
                )
            }
        }
        func deviceSecurityStatus(accountRef: String) async throws -> DeviceSecurityStatusFfi {
            if let configured = deviceSecurityStatusByAccountRef[accountRef] {
                return configured
            }
            return DeviceSecurityStatusFfi(
                deviceGroup: nil,
                accountPqKeyHashHex: nil,
                keyPackageSlots: []
            )
        }
        func accountFollows(accountRef: String) throws -> [String] {
            recordSyncCall("accountFollows")
            let resolved = followsByAccountRef[accountRef]?.sorted() ?? []
            followListReadGate.passIfArmed()
            if let followReadError { throw followReadError }
            return resolved
        }
        func isFollowing(accountRef: String, userRef: String) throws -> Bool {
            recordSyncCall("isFollowing")
            isFollowingCallCount += 1
            // Resolved before the gate on purpose: a gated read models the core answering from its
            // cache and the app receiving that answer later, which is exactly what makes a late
            // read *stale*. Resolving after the gate would let the fake see writes the real read
            // never could, and no test could reproduce a stale answer landing on fresh state.
            let resolved = followsByAccountRef[accountRef]?.contains(userRef.lowercased()) ?? false
            followReadGate.passIfArmed()
            if let followReadError { throw followReadError }
            return resolved
        }
        func releaseFollowReadGate() {
            followReadGate.release()
        }
        func releaseFollowListReadGate() {
            followListReadGate.release()
        }
        func followUser(accountRef: String, userRef: String) async throws -> [String] {
            try await mutateFollow(accountRef: accountRef, userRef: userRef, isFollow: true)
        }
        func unfollowUser(accountRef: String, userRef: String) async throws -> [String] {
            try await mutateFollow(accountRef: accountRef, userRef: userRef, isFollow: false)
        }
        private func mutateFollow(accountRef: String, userRef: String, isFollow: Bool) async throws -> [String] {
            followMutationCalls.append(
                FollowMutationCall(accountRef: accountRef, userRef: userRef, isFollow: isFollow)
            )
            await followMutationGate.passIfArmed()
            if let followMutationError { throw followMutationError }
            var follows = followsByAccountRef[accountRef] ?? []
            if isFollow {
                follows.insert(userRef.lowercased())
            } else {
                follows.remove(userRef.lowercased())
            }
            followsByAccountRef[accountRef] = follows
            // The real core returns the complete list it actually published, which is not
            // necessarily the one the caller asked for.
            return followMutationResultOverride ?? follows.sorted()
        }
        func installFollows(accountRef: String, follows: [String]) {
            followsByAccountRef[accountRef] = Set(follows.map { $0.lowercased() })
        }
        func releaseFollowMutationGate() {
            followMutationGate.release()
        }
        func installRelayLists(_ lists: AccountRelayListsFfi) {
            relayLists = lists
        }
        func accountSetupReadiness(accountRef: String) throws -> AccountSetupReadinessFfi {
            setupReadiness
        }
        func getBlockedUsers(accountRef: String) throws -> [BlockedUserFfi] {
            if let getBlockedUsersError { throw getBlockedUsersError }
            return blockedUsersByAccountRef[accountRef] ?? blockedUsers
        }
        func subscribeBlockedUsers(accountRef: String) throws -> BlockListSubscription {
            let callIndex = recordedStateLock.withLock {
                _subscribeBlockedUsersCallCount += 1
                return _subscribeBlockedUsersCallCount
            }
            if let subscribeBlockedUsersHandler { return try subscribeBlockedUsersHandler(callIndex) }
            let initial = blockedUserSnapshots.first ?? BlockListSnapshotFfi(revision: 0, users: blockedUsers)
            return FakeBlockListSubscription(initial: initial, updates: Array(blockedUserSnapshots.dropFirst()))
        }
        func blockedUsersSnapshot(subscription: BlockListSubscription) -> BlockListSnapshotFfi? {
            subscription.snapshot()
        }
        func nextBlockedUsersSnapshot(subscription: BlockListSubscription) async throws -> BlockListSnapshotFfi? {
            await subscription.next()
        }
        func blockUser(accountRef: String, userAccountIdHex: String) async throws {
            if let blockUserError { throw blockUserError }
            guard
                !blockedUsers.contains(where: { $0.publicKey.caseInsensitiveCompare(userAccountIdHex) == .orderedSame })
            else { return }
            blockedUsers.append(BlockedUserFfi(publicKey: userAccountIdHex, isPrivate: true, createdAtMs: 0))
        }
        func unblockUser(accountRef: String, userAccountIdHex: String) async throws {
            if let unblockUserError { throw unblockUserError }
            blockedUsers.removeAll { $0.publicKey.caseInsensitiveCompare(userAccountIdHex) == .orderedSame }
        }
        func onboardingRecoveryRequired(accountRef: String) throws -> Bool {
            onboardingState?.recoveryEpoch != nil
        }
        func onboardingSnapshot(accountRef: String) throws -> OnboardingSnapshotFfi? {
            onboardingState
        }
        func subscribeOnboarding(accountRef: String) throws -> OnboardingSubscription {
            guard let onboardingState else { throw FakeMarmotRuntimeError.unused }
            let subscription = FakeOnboardingSubscription(initial: onboardingState, updates: onboardingUpdates)
            onboardingSubscription = subscription
            return subscription
        }
        func onboardingSubscriptionSnapshot(subscription: OnboardingSubscription) -> OnboardingSnapshotFfi {
            subscription.snapshot()
        }
        func nextOnboardingSnapshot(subscription: OnboardingSubscription) async throws -> OnboardingSnapshotFfi? {
            await subscription.next()
        }
        func runOnboarding(accountRef: String) async throws -> OnboardingSnapshotFfi {
            runOnboardingCallCount += 1
            await onboardingRunGate.passIfArmed()
            if let runOnboardingError { throw runOnboardingError }
            return try advanceOnboarding()
        }
        func retryOnboardingStep(accountRef: String, step: OnboardingStepFfi) async throws -> OnboardingSnapshotFfi {
            try advanceOnboarding()
        }
        func continueOnboardingWithout(accountRef: String, step: OnboardingStepFfi) async throws
            -> OnboardingSnapshotFfi
        {
            try advanceOnboarding()
        }
        func approveOnboardingRepair(accountRef: String, revision: UInt64) async throws -> OnboardingSnapshotFfi {
            try advanceOnboarding(expectedRevision: revision)
        }
        func acknowledgeOnboardingSingleDevice(accountRef: String, revision: UInt64) async throws
            -> OnboardingSnapshotFfi
        {
            acknowledgeSingleDeviceCallCount += 1
            if let acknowledgeSingleDeviceError { throw acknowledgeSingleDeviceError }
            _ = try advanceOnboarding(expectedRevision: revision)
            // As MDK does: the acknowledgement passes the step.
            if let index = onboardingState?.steps.firstIndex(where: { $0.step == .singleDevice }) {
                onboardingState?.steps[index].status = .passed
            }
            guard let onboardingState else { throw FakeMarmotRuntimeError.unused }
            return onboardingState
        }
        func cancelOnboardingRepair(accountRef: String) async throws -> OnboardingSnapshotFfi {
            try advanceOnboarding()
        }
        func cancelOnboarding(accountRef: String) async throws {
            cancelOnboardingCallCount += 1
            onboardingState = nil
        }
        func recoverOnboarding(accountRef: String, acknowledgeLatestOnlyEvidence: Bool) async throws -> String {
            guard let epoch = onboardingState?.recoveryEpoch else { throw FakeMarmotRuntimeError.unused }
            return epoch
        }
        func proposeOnboardingProfile(accountRef: String, profile: UserProfileMetadataFfi) async throws
            -> OnboardingSnapshotFfi
        {
            proposedOnboardingProfiles.append(profile)
            return try advanceOnboarding()
        }
        func proposeOnboardingFollows(accountRef: String, follows: [String]) async throws -> OnboardingSnapshotFfi {
            try advanceOnboarding()
        }
        func proposeOnboardingRelays(
            accountRef: String,
            step: OnboardingStepFfi,
            readRelays: [String],
            writeRelays: [String]
        ) async throws -> OnboardingSnapshotFfi {
            try advanceOnboarding()
        }
        func proposeOnboardingRecommendedRelays(accountRef: String, step: OnboardingStepFfi) async throws
            -> OnboardingSnapshotFfi
        {
            try advanceOnboarding()
        }
        func setOnboardingDiscoveryRelays(accountRef: String, discoveryRelays: [String]) async throws
            -> OnboardingSnapshotFfi
        {
            onboardingDiscoveryRelayUpdates.append(discoveryRelays)
            return try advanceOnboarding()
        }
        private func advanceOnboarding(expectedRevision: UInt64? = nil) throws -> OnboardingSnapshotFfi {
            guard var snapshot = onboardingState else { throw FakeMarmotRuntimeError.unused }
            if let expectedRevision, snapshot.revision != expectedRevision { throw FakeMarmotRuntimeError.unused }
            snapshot.revision += 1
            onboardingState = snapshot
            return snapshot
        }
        func signOutAndWipe(accountRef: String) async throws -> WipeOutcomeFfi {
            wipedAccountRefs.append(accountRef)
            // MDK refuses an account it no longer holds.
            guard storedAccounts.contains(where: { $0.label == accountRef }) else {
                throw MarmotKitError.UnknownAccount(accountRef: accountRef)
            }
            try await removeAccount(accountRef: accountRef)
            return wipeOutcome
        }
        func removeAccount(accountRef: String) async throws {
            removedAccountRefs.append(accountRef)
            if let onRemoveAccountMidFlight {
                await onRemoveAccountMidFlight(accountRef)
            }
            if let removeAccountError { throw removeAccountError }
            storedAccounts.removeAll { $0.label == accountRef }
        }
        func setAccountInboxRelays(accountRef: String, relays: [String], bootstrapRelays: [String]) async throws
            -> AccountRelayListsFfi
        {
            if let error = relayPublishErrors[.inbox] { throw error }
            lastSetInboxBootstrapRelays = bootstrapRelays
            relayLists.inbox = RelayListFfi(kind: relayLists.inbox.kind, relays: relays)
            // Snapshot before the gate so a held older save returns its account's lists.
            let result = relayLists
            await setAccountRelaysGate.passIfArmed()
            return result
        }
        func setAccountNip65Relays(accountRef: String, relays: [String], bootstrapRelays: [String]) async throws
            -> AccountRelayListsFfi
        {
            if let error = relayPublishErrors[.profile] { throw error }
            lastSetNip65BootstrapRelays = bootstrapRelays
            relayLists.nip65 = RelayListFfi(kind: relayLists.nip65.kind, relays: relays)
            let result = relayLists
            await setAccountRelaysGate.passIfArmed()
            return result
        }
        func releaseSetAccountRelaysGate() {
            setAccountRelaysGate.release()
        }
        func searchUsers(accountIdHex: String, query: String, radiusStart: UInt8, radiusEnd: UInt8) async throws
            -> UserSearchSubscription
        {
            recordedStateLock.withLock {
                _userSearchCalls.append(
                    UserSearchCall(
                        accountIdHex: accountIdHex,
                        query: query,
                        radiusStart: radiusStart,
                        radiusEnd: radiusEnd
                    )
                )
            }
            if let searchUsersError {
                throw searchUsersError
            }
            return FakeUserSearchSubscription(
                updates: userSearchUpdates,
                updateDelayNanoseconds: userSearchUpdateDelayNanoseconds,
                updateGates: userSearchUpdateGates,
                recordNextUpdate: { [weak self] in
                    guard let self else { return }
                    self.recordedStateLock.withLock { self._userSearchNextUpdateCount += 1 }
                },
                onDeinit: onUserSearchSubscriptionDeinit
            )
        }
        func subscribeAccountAttention() async throws -> AccountAttentionSubscription {
            let initial =
                accountAttentionInitialSnapshot
                ?? AccountAttentionSnapshotFfi(
                    subscriptionGeneration: "fake-attention",
                    sequence: 0,
                    accounts: accountAttentionFallbackRows.map { row in
                        AccountAttentionEntryFfi(
                            accountIdHex: row.accountIdHex,
                            state: .ready(
                                total: AccountAttentionTotalFfi(
                                    unreadCount: row.unreadCount,
                                    unreadMentionCount: 0,
                                    unreadConversations: row.unreadConversations,
                                    attentionOnlyConversations: row.attentionOnlyConversations
                                )
                            )
                        )
                    }
                )
            return FakeAccountAttentionSubscription(
                initial: initial,
                updates: accountAttentionUpdates
            )
        }
        func accountAttentionSnapshot(subscription: AccountAttentionSubscription) -> AccountAttentionSnapshotFfi? {
            subscription.snapshot()
        }
        func nextAccountAttentionSnapshot(subscription: AccountAttentionSubscription) async throws
            -> AccountAttentionSnapshotFfi?
        {
            try await subscription.next()
        }
        /// Another device removed this one: MDK signs the account out here, then says so once.
        func unlinkFromAnotherDevice(accountRef: String) {
            guard let index = storedAccounts.firstIndex(where: { $0.label == accountRef }) else { return }
            storedAccounts[index].signedOut = true
            storedAccounts[index].unlinked = true
            storedAccounts[index].running = false
            eventHub.emit(
                .deviceUnlinked(accountIdHex: storedAccounts[index].accountIdHex, accountLabel: accountRef))
        }
        func signOut(accountRef: String, deleteKeyPackages: Bool) async throws -> SignOutOutcomeFfi {
            signOutCallCount += 1
            signedOutAccountRefs.append(accountRef)
            if let signOutError { throw signOutError }
            if let index = storedAccounts.firstIndex(where: { $0.label == accountRef }) {
                storedAccounts[index].signedOut = true
                storedAccounts[index].running = false
            }
            if let onSignOutAccountMidFlight {
                await onSignOutAccountMidFlight(accountRef)
            }
            return SignOutOutcomeFfi(
                keyPackagesDeleted: 0,
                keyPackageFailures: [],
                localCleanup: LocalCleanupReportFfi(completed: true, reason: nil)
            )
        }
        func signInAccount(accountRef: String) async throws -> AccountSummaryFfi {
            signInAccountCallCount += 1
            if let index = storedAccounts.firstIndex(where: { $0.label == accountRef }) {
                storedAccounts[index].signedOut = false
                storedAccounts[index].running = true
            }
            if let onSignInAccountMidFlight {
                await onSignInAccountMidFlight(accountRef)
            }
            let summary = storedAccounts.first(where: { $0.label == accountRef })
            return summary
                ?? AccountSummaryFfi(
                    label: accountRef,
                    accountIdHex: accountRef,
                    localSigning: true,
                    externalSigning: false,
                    signedOut: false,
                    running: true,
                    unlinked: false
                )
        }
        func revealNsec(accountRef: String) throws -> String {
            revealNsecCallCount += 1
            if let revealNsecError { throw revealNsecError }
            return "nsec1fake"
        }
        func exportEncryptedSecretKey(accountRef: String, passphrase: String) throws -> String {
            exportEncryptedSecretKeyCallCount += 1
            return "ncryptsec1fake"
        }
    }

    struct FollowMutationCall: Equatable {
        let accountRef: String
        let userRef: String
        let isFollow: Bool
    }
#endif
