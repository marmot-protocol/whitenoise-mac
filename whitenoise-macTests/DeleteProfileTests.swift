//
//  DeleteProfileTests.swift
//  whitenoise-macTests
//
//  Settings → Delete Profile: the typed gate, the page's model, and where the page sits in
//  the settings navigation.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@Suite
struct ProfileDeletionConfirmationTests {
    @Test func onlyTheExactPhraseClearsTheGate() {
        #expect(ProfileDeletionConfirmation.canDelete(input: "Jeff", challenge: "Jeff", busy: false))
        // Stricter than the sign-out sheet's wipe gate, as on iOS: case and spacing count.
        #expect(!ProfileDeletionConfirmation.canDelete(input: "jeff", challenge: "Jeff", busy: false))
        #expect(!ProfileDeletionConfirmation.canDelete(input: " Jeff ", challenge: "Jeff", busy: false))
        #expect(!ProfileDeletionConfirmation.canDelete(input: "", challenge: "Jeff", busy: false))
    }

    @Test func nothingClearsAnEmptyChallengeOrABusyGate() {
        #expect(!ProfileDeletionConfirmation.canDelete(input: "", challenge: "", busy: false))
        #expect(!ProfileDeletionConfirmation.canDelete(input: "Jeff", challenge: "Jeff", busy: true))
    }

    @Test func surroundingWhitespaceGetsAHintInsteadOfSilence() {
        #expect(ProfileDeletionConfirmation.hasExtraSurroundingWhitespace(" Jeff", challenge: "Jeff"))
        #expect(ProfileDeletionConfirmation.hasExtraSurroundingWhitespace("Jeff\n", challenge: "Jeff"))
        #expect(!ProfileDeletionConfirmation.hasExtraSurroundingWhitespace("Jeff", challenge: "Jeff"))
        #expect(!ProfileDeletionConfirmation.hasExtraSurroundingWhitespace(" Jef", challenge: "Jeff"))
        #expect(!ProfileDeletionConfirmation.hasExtraSurroundingWhitespace(" ", challenge: ""))
    }
}

@Suite
@MainActor
struct DeleteProfileViewModelTests {
    private let account = AccountItem.samples[0]

    @Test func theButtonWaitsForTheTypedName() {
        let model = DeleteProfileViewModel(removeAccount: { _ in nil })
        #expect(!model.canDelete(challenge: "Jeff", isAccountMutationInProgress: false))

        model.confirmation = "Jeff"
        #expect(model.canDelete(challenge: "Jeff", isAccountMutationInProgress: false))
        // A sign-out or switch already running elsewhere holds the button too.
        #expect(!model.canDelete(challenge: "Jeff", isAccountMutationInProgress: true))
    }

    @Test func withoutARemoverTheButtonNeverArms() {
        let model = DeleteProfileViewModel(removeAccount: nil)
        model.confirmation = "Jeff"
        #expect(!model.canDelete(challenge: "Jeff", isAccountMutationInProgress: false))
    }

    @Test func aSuccessfulDeletionRemovesThatAccountOnce() async {
        var removed: [String] = []
        let model = DeleteProfileViewModel(removeAccount: { account in
            removed.append(account.id)
            return nil
        })
        model.confirmation = "Jeff"

        let didDelete = await model.delete(account: account, challenge: "Jeff", isAccountMutationInProgress: false)

        #expect(didDelete)
        #expect(removed == [account.id])
        #expect(!model.isDeleting)
        #expect(model.error == nil)
        #expect(model.confirmation.isEmpty)
    }

    @Test func anUnconfirmedDeletionNeverReachesTheRemover() async {
        var calls = 0
        let model = DeleteProfileViewModel(removeAccount: { _ in
            calls += 1
            return nil
        })
        model.confirmation = "jeff"

        let didDelete = await model.delete(account: account, challenge: "Jeff", isAccountMutationInProgress: false)

        #expect(!didDelete)
        #expect(calls == 0)
    }

    @Test func aFailureStaysOnThePageAndClearsOnTheNextEdit() async {
        let model = DeleteProfileViewModel(removeAccount: { _ in "The relay refused." })
        model.confirmation = "Jeff"

        let didDelete = await model.delete(account: account, challenge: "Jeff", isAccountMutationInProgress: false)

        #expect(!didDelete)
        #expect(model.error == "The relay refused.")
        #expect(!model.isDeleting)
        // The typed name survives a failure, so a retry is one click.
        #expect(model.confirmation == "Jeff")

        model.confirmation = "Jef"
        #expect(model.error == nil)
    }

    /// Each visit starts empty, as iOS's pushed page does: the model outlives the page, and a name
    /// left from an earlier visit would greet the reader with the button already armed.
    @Test func aNewVisitStartsFromAnEmptyField() async {
        let model = DeleteProfileViewModel(removeAccount: { _ in "The relay refused." })
        model.confirmation = "Jeff"
        await model.delete(account: account, challenge: "Jeff", isAccountMutationInProgress: false)
        #expect(model.error != nil)

        model.beginVisit()

        #expect(model.confirmation.isEmpty)
        #expect(model.error == nil)
        #expect(!model.canDelete(challenge: "Jeff", isAccountMutationInProgress: false))
    }

    /// A deletion still running is what the page is reporting on; returning to it leaves that alone.
    @Test func aVisitDuringADeletionKeepsItsState() async {
        let gate = HeldRemoval()
        let model = DeleteProfileViewModel(removeAccount: { _ in
            await withCheckedContinuation { gate.release = $0 }
            return nil
        })
        model.confirmation = "Jeff"
        let deletion = Task {
            await model.delete(account: account, challenge: "Jeff", isAccountMutationInProgress: false)
        }
        while gate.release == nil { await Task.yield() }

        model.beginVisit()
        #expect(model.isDeleting)
        #expect(model.confirmation == "Jeff")

        gate.release?.resume()
        #expect(await deletion.value)
    }

    @MainActor
    private final class HeldRemoval {
        var release: CheckedContinuation<Void, Never>?
    }

    @Test func aSilentFailureStillSaysSomething() async {
        let model = DeleteProfileViewModel(removeAccount: { _ in "" })
        model.confirmation = "Jeff"

        await model.delete(account: account, challenge: "Jeff", isAccountMutationInProgress: false)

        #expect(model.error == L10n.string("Couldn't wipe profile"))
    }

    @Test func theWhitespaceHintFollowsTheTypedText() {
        let model = DeleteProfileViewModel(removeAccount: { _ in nil })
        model.confirmation = "Jeff "
        #expect(model.showsExtraWhitespaceHint(challenge: "Jeff"))
        #expect(!model.canDelete(challenge: "Jeff", isAccountMutationInProgress: false))
    }
}

@Suite
struct DeleteProfileSettingsPageTests {
    /// Reached from the drawer's destructive card, beside Sign Out — not from either page group.
    @Test func deleteProfileIsADestinationOutsideThePageGroups() {
        #expect(!SettingsPage.sidebarPages.contains(.deleteProfile))
        #expect(SettingsPage.deleteProfile.drawerPage == .deleteProfile)
    }

    /// The page is about one profile, so a change of identity must never land on it.
    @Test func onlyDeleteProfileIsLeftWhenTheActiveAccountChanges() {
        #expect(SettingsPage.deleteProfile.pageAfterActiveAccountChange == .overview)
        for page in SettingsPage.sidebarPages + [.overview, .keyPackages, .manageStorage] {
            #expect(page.pageAfterActiveAccountChange == page)
        }
    }

    @Test func theSixConsequencesAreDistinct() {
        #expect(DeleteProfileConsequence.all.count == 6)
        #expect(Set(DeleteProfileConsequence.all.map(\.id)).count == 6)
    }

    /// With linked devices the groups aren't left: the other devices keep the chats, as Sign Out says.
    @Test func withLinkedDevicesTheGroupsStayWithTheOtherDevices() {
        let linked = DeleteProfileConsequence.list(handsOffToLinkedDevices: true)
        #expect(linked.map(\.id) == DeleteProfileConsequence.all.map(\.id))
        #expect(!linked.contains { $0.detail.contains("invitations") })
        #expect(DeleteProfileConsequence.list(handsOffToLinkedDevices: false) == DeleteProfileConsequence.all)
    }
}

/// The remover the shell hands the page's model: what it reports once the workspace's removal has
/// run, read off the account list and `lastError` the removal leaves behind.
@Suite
@MainActor
struct DeleteProfileRemovalTests: WorkspaceTestSupport {
    private struct SettingsReadFailed: LocalizedError {
        var errorDescription: String? { "Notification settings could not be read." }
    }

    private struct RemovalRefused: LocalizedError {
        var errorDescription: String? { "The account could not be removed." }
    }

    private static let backup = AccountSummaryFfi(
        label: "Backup Account",
        accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
        localSigning: true,
        externalSigning: false,
        signedOut: false,
        running: true,
        unlinked: false
    )

    /// A workspace signed in to the desktop account and a backup, with the desktop one active.
    private func signedInWorkspace(_ runtime: FakeMarmotRuntime) async throws -> (WorkspaceState, AccountItem) {
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let active = try #require(state.activeAccount)
        try #require(active.id == "Desktop Account")
        return (state, active)
    }

    /// A signed-in account is removed through MDK's sign-out-and-wipe, so linked devices take it out
    /// of their chats, and what that left undone reaches the shell's report.
    @Test func aSignedInAccountIsWipedAndItsReportShown() async throws {

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backup])
        runtime.wipeOutcome.siblingsNotReached = true
        let (state, active) = try await signedInWorkspace(runtime)
        let session = SessionState()

        let failure = await DeleteProfileRemoval.remover(for: state, session: session)(active)

        #expect(failure == nil)
        #expect(runtime.wipedAccountRefs == ["Desktop Account"])
        #expect(session.wipeReport?.lines.count == 1)
    }

    /// What the app itself noted about the profile goes too: devices it was told about, requests to
    /// link one, and which default stickers it had. The other profile keeps its own.
    @Test func anErasedProfileLeavesNoNotesOfItsDevicesOrStickers() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backup])
        let (state, active) = try await signedInWorkspace(runtime)
        let backup = try #require(state.accounts.first { $0.id == "Backup Account" })
        let session = SessionState()
        let devices = session.linkedDevicesNoticeStore(for: runtime)
        let requests = DeviceLinkRequestLedger(defaults: state.preferences.defaults)
        let stickers = StickerDefaultPackLedger(defaults: state.preferences.defaults)
        for account in [active, backup] {
            devices.setSignInIgnored(true, accountIdHex: account.accountIdHex, slotIdHex: "slot")
            requests.record(promptId: "prompt", accountIdHex: account.accountIdHex, occurredAt: Date(), now: Date())
            stickers.record(["pack"], accountRef: account.accountRef)
        }

        await session.erase(active, in: state)

        #expect(runtime.wipedAccountRefs == ["Desktop Account"])
        #expect(!devices.isSignInIgnored(accountIdHex: active.accountIdHex, slotIdHex: "slot"))
        #expect(requests.recentPromptIds(accountIdHex: active.accountIdHex, now: Date()).isEmpty)
        #expect(stickers.offered(accountRef: active.accountRef).isEmpty)
        #expect(devices.isSignInIgnored(accountIdHex: backup.accountIdHex, slotIdHex: "slot"))
        #expect(requests.recentPromptIds(accountIdHex: backup.accountIdHex, now: Date()) == ["prompt"])
        #expect(stickers.offered(accountRef: backup.accountRef) == ["pack"])
    }

    /// An erase MarmotKit refuses leaves the profile, and so what was noted about it.
    @Test func aRefusedEraseKeepsWhatWasNoted() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backup])
        runtime.removeAccountError = SettingsReadFailed()
        let (state, active) = try await signedInWorkspace(runtime)
        let session = SessionState()
        let devices = session.linkedDevicesNoticeStore(for: runtime)
        let stickers = StickerDefaultPackLedger(defaults: state.preferences.defaults)
        devices.setSignInIgnored(true, accountIdHex: active.accountIdHex, slotIdHex: "slot")
        stickers.record(["pack"], accountRef: active.accountRef)

        await session.erase(active, in: state)

        #expect(state.accounts.contains { $0.id == active.id })
        #expect(devices.isSignInIgnored(accountIdHex: active.accountIdHex, slotIdHex: "slot"))
        #expect(stickers.offered(accountRef: active.accountRef) == ["pack"])
    }

    /// An account the user signed out has nothing to tell the network: it is removed locally, and
    /// there is no report. (One another device unlinked goes through MDK's wipe instead.)
    @Test func aSignedOutAccountIsRemovedLocally() async throws {

        var signedOut = Self.backup
        signedOut.signedOut = true
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), signedOut])
        let (state, _) = try await signedInWorkspace(runtime)
        let backup = try #require(state.accounts.first { $0.id == "Backup Account" })

        let outcome = await state.removeAccount(backup)

        #expect(outcome == nil)
        #expect(runtime.wipedAccountRefs.isEmpty)
        #expect(runtime.removedAccountRefs == ["Backup Account"])
    }

    @Test func aCleanWipeHasNothingToReportButUnreachableDevicesAlwaysDo() throws {
        let clean = WipeOutcomeFfi(
            groupsLeft: 3, groupLeaveFailures: [], keyPackagesDeleted: 1, keyPackageFailures: [],
            localCleanup: LocalCleanupReportFfi(completed: true, reason: nil), groupsLeftToSiblings: 0,
            siblingsNotReached: false)
        #expect(AccountWipeReport(outcome: clean) == nil)

        var unreachable = clean
        unreachable.siblingsNotReached = true
        #expect(AccountWipeReport(outcome: unreachable)?.lines.count == 1)

        var handedOff = clean
        handedOff.groupsLeftToSiblings = 4
        handedOff.localCleanup = LocalCleanupReportFfi(completed: false, reason: "io")
        let report = try #require(AccountWipeReport(outcome: handedOff))
        #expect(report.lines.count == 2)
        #expect(report.lines.first?.contains("4") == true)

        // Offline, with everything else clean: the relays still list the profile's key packages.
        var keyPackagesLeft = clean
        keyPackagesLeft.keyPackageFailures = [RelayFailureFfi(eventIdHex: "ab", reason: "offline")]
        #expect(
            AccountWipeReport(outcome: keyPackagesLeft)?.lines
                == [L10n.string("Some key packages couldn’t be removed from relays.")])
    }

    /// The deletion went through, the app continued into the backup identity (the only one left),
    /// and its settings then failed to load. That failure is the backup's, not the deletion's: the page
    /// reported success, and the error stays where the backup's settings page will show it.
    @Test func aFailedLoadForTheNextAccountIsNotAFailedDeletion() async throws {

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backup])
        runtime.notificationSettingsErrorByAccountRef = ["Backup Account": SettingsReadFailed()]
        let (state, active) = try await signedInWorkspace(runtime)
        let settings = SettingsWindowCoordinator(workspace: state)

        let failure = await DeleteProfileRemoval.remover(for: state)(active)

        #expect(failure == nil)
        #expect(runtime.removedAccountRefs == ["Desktop Account"])
        #expect(!state.accounts.contains(where: { $0.id == "Desktop Account" }))
        #expect(state.activeAccountId == "Backup Account")
        #expect(settings.lastError == SettingsReadFailed().errorDescription)
    }

    /// The core refused and the account is still here: the page is told why, and the message moves
    /// off Settings' error channel so the page's scaffold does not draw it a second time.
    @Test func aRefusedRemovalIsReportedToThePageOnly() async throws {

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backup])
        runtime.removeAccountError = RemovalRefused()
        let (state, active) = try await signedInWorkspace(runtime)
        let settings = SettingsWindowCoordinator(workspace: state)

        let failure = await DeleteProfileRemoval.remover(for: state)(active)

        #expect(failure == RemovalRefused().errorDescription)
        #expect(state.accounts.contains(where: { $0.id == "Desktop Account" }))
        #expect(settings.lastError == nil)
    }

    /// Another account change holds the gate, so nothing ran and nothing said why. The page still
    /// hears that the deletion did not happen, rather than that it did.
    @Test func aHeldGateIsASilentFailureNotASuccess() async throws {

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), Self.backup])
        let (state, active) = try await signedInWorkspace(runtime)
        state.isSigningOutAccount = true

        let failure = await DeleteProfileRemoval.remover(for: state)(active)

        #expect(failure == "")
        #expect(runtime.removedAccountRefs.isEmpty)
        #expect(state.accounts.contains(where: { $0.id == "Desktop Account" }))
    }
}
