//
//  GroupInfoEditTests.swift
//  whitenoise-macTests
//
//  Edit Group Info saves the picture, and the name with the description, as separate commits.
//  These drive `GroupInfoEditViewModel` against the fake core: what each part sends, what a save
//  that half went through leaves behind, and how one advisory consent covers the whole save.
//

import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct GroupInfoEditTests {
    private struct RelayRefused: LocalizedError {
        var errorDescription: String? { "Relay refused the change." }
    }

    /// Records what the inspector's hooks would have been asked to do.
    private final class HookLog {
        var savingChanges: [Bool] = []
        var groupChanges = 0
        var otherCommitInFlight = false
    }

    private static func fixture(
        published: GroupInfoEditViewModel.Published? = nil
    ) -> (FakeMarmotRuntime, GroupInfoEditViewModel, HookLog, String) {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let details = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        runtime.installGroupDetails(details)
        let groupIdHex = details.group.groupIdHex
        let log = HookLog()
        let model = GroupInfoEditViewModel(
            accountRef: account.accountIdHex,
            groupIdHex: groupIdHex,
            published: published
                ?? .init(
                    name: "Design Crew", description: "Original room", hasEncryptedImage: false,
                    hasLegacyURLAvatar: false),
            runtime: runtime,
            hooks: GroupInfoEditHooks(
                isOtherGroupCommitInFlight: { log.otherCommitInFlight },
                savingDidChange: { log.savingChanges.append($0) },
                groupDidChange: { log.groupChanges += 1 }
            )
        )
        return (runtime, model, log, groupIdHex)
    }

    private static func draftImage(byte: UInt8 = 0x01) -> GroupDraftImage {
        GroupDraftImage(
            attachment: PendingMediaAttachment(
                fileName: "avatar.jpg", mediaType: "image/jpeg", data: Data([0xFF, 0xD8, byte]), dim: "1x1"))
    }

    // MARK: - Partial saves

    @Test func imageSavesWhenTheNameFailsAndTheRetrySendsOnlyTheName() async throws {
        let (runtime, model, log, groupIdHex) = Self.fixture()
        let image = Self.draftImage()
        model.chooseImage(image)
        model.name = "Design Guild"
        runtime.updateGroupProfileError = RelayRefused()

        #expect(!(await model.save()))

        // The picture went through and is now what the group carries.
        #expect(runtime.updateGroupImageCallCount == 1)
        #expect(runtime.updatedEncryptedGroupImage == image.attachment.data)
        #expect(model.imageEdit == .unchanged)
        #expect(model.published.hasEncryptedImage)
        #expect(!model.imageChanged)
        // The name did not, and the sheet says which part saved and why the other did not.
        #expect(runtime.updateGroupProfileCallCount == 1)
        #expect(runtime.updatedGroupProfile == nil)
        #expect(model.profileChanged)
        #expect(model.name == "Design Guild")
        #expect(
            model.error == String(format: L10n.string("Group image saved. %@"), "Relay refused the change."))
        // The group is read back even though the save failed as a whole.
        #expect(log.groupChanges == 1)
        #expect(log.savingChanges == [true, false])
        #expect(!model.isSaving)

        runtime.updateGroupProfileError = nil
        #expect(await model.save())

        #expect(runtime.updateGroupImageCallCount == 1)
        #expect(runtime.updateGroupProfileCallCount == 2)
        #expect(
            runtime.updatedGroupProfile
                == UpdatedGroupProfile(
                    groupIdHex: groupIdHex, name: "Design Guild", description: "Original room"))
        #expect(model.error == nil)
        #expect(!model.hasChanges)
        #expect(log.groupChanges == 2)
    }

    @Test func nameSavesWhenTheImageFailsAndTheRetrySendsOnlyTheImage() async throws {
        let (runtime, model, log, _) = Self.fixture()
        let image = Self.draftImage()
        model.chooseImage(image)
        model.description = "  New topic  "
        runtime.groupImageChangeError = RelayRefused()

        #expect(!(await model.save()))

        #expect(runtime.updateGroupImageCallCount == 1)
        #expect(model.imageEdit == .replaced(image))
        #expect(runtime.updatedGroupProfile?.description == "New topic")
        #expect(!model.profileChanged)
        #expect(
            model.error
                == String(format: L10n.string("Name and description saved. %@"), "Relay refused the change."))
        #expect(log.groupChanges == 1)

        runtime.groupImageChangeError = nil
        #expect(await model.save())

        #expect(runtime.updateGroupImageCallCount == 2)
        #expect(runtime.updateGroupProfileCallCount == 1)
        #expect(!model.hasChanges)
    }

    @Test func bothPartsFailingNamesNothingAsSaved() async throws {
        let (runtime, model, log, _) = Self.fixture()
        model.chooseImage(Self.draftImage())
        model.name = "Design Guild"
        runtime.groupImageChangeError = RelayRefused()
        runtime.updateGroupProfileError = RelayRefused()

        #expect(!(await model.save()))

        #expect(model.error == "Relay refused the change.\nRelay refused the change.")
        #expect(model.imageChanged)
        #expect(model.profileChanged)
        #expect(log.groupChanges == 0)
    }

    // MARK: - Advisories

    @Test func oneConsentCoversThePictureAndTheName() async throws {
        let (runtime, model, _, groupIdHex) = Self.fixture()
        runtime.groupChangeAdvisoryRefusals[groupIdHex] = .GroupCatchingUp(groupIdHex: groupIdHex)
        model.chooseImage(Self.draftImage())
        model.name = "Design Guild"
        let answerer = AdvisoryAnswerer(model.advisory, approve: true)

        let saved = await model.save()
        answerer.stop()

        #expect(saved)
        #expect(answerer.answered.map(\.advisory) == [.catchingUp])
        // Asked once, but each commit is acknowledged on its own.
        #expect(
            runtime.groupChangeAdvisoryAcknowledgements == ["catchingUp:\(groupIdHex)", "catchingUp:\(groupIdHex)"])
        #expect(runtime.updatedEncryptedGroupImage != nil)
        #expect(runtime.updatedGroupProfile?.name == "Design Guild")
    }

    @Test func choosingWaitStopsTheSaveBeforeTheName() async throws {
        let (runtime, model, log, groupIdHex) = Self.fixture()
        runtime.groupChangeAdvisoryRefusals[groupIdHex] = .GroupCommitUndelivered(groupIdHex: groupIdHex)
        model.chooseImage(Self.draftImage())
        model.name = "Design Guild"
        let answerer = AdvisoryAnswerer(model.advisory, approve: false)

        let saved = await model.save()
        answerer.stop()

        #expect(!saved)
        #expect(answerer.answered.count == 1)
        #expect(runtime.groupChangeAdvisoryAcknowledgements.isEmpty)
        // The user asked to hold the group, so the name is not tried behind the prompt.
        #expect(runtime.updateGroupProfileCallCount == 0)
        #expect(model.error == GroupChangeAdvisory.commitUndelivered.declinedMessage)
        #expect(model.imageChanged)
        #expect(model.profileChanged)
        #expect(log.groupChanges == 0)
    }

    /// An account or chat switch dismisses the sheet under a running save. An advisory the save
    /// raises after that has no alert to show in, so it is declined instead of waiting forever with
    /// the group's profile marked as saving.
    @Test(.timeLimit(.minutes(1)))
    func anAdvisoryAfterTheSheetClosedIsDeclinedInsteadOfWaiting() async throws {
        let (runtime, model, log, groupIdHex) = Self.fixture()
        runtime.groupChangeAdvisoryRefusals[groupIdHex] = .GroupCatchingUp(groupIdHex: groupIdHex)
        model.chooseImage(Self.draftImage())
        model.name = "Design Guild"

        model.cancel()
        let saved = await model.save()

        #expect(!saved)
        #expect(model.advisory.prompt == nil)
        #expect(!model.isSaving)
        #expect(log.savingChanges == [true, false])
        #expect(runtime.groupChangeAdvisoryAcknowledgements.isEmpty)
        // Stopped as if the user chose Wait: the name is not tried behind the missing prompt.
        #expect(runtime.updateGroupProfileCallCount == 0)
        #expect(log.groupChanges == 0)
    }

    /// MDK raises an advisory before it tries the relay, so a refused commit behind a catching-up
    /// group is asked about first, and the consent is spent on the attempt that then fails.
    @Test func anAdvisoryIsAskedBeforeARefusedCommitFails() async throws {
        let (runtime, model, _, groupIdHex) = Self.fixture()
        runtime.groupChangeAdvisoryRefusals[groupIdHex] = .GroupCatchingUp(groupIdHex: groupIdHex)
        runtime.updateGroupProfileError = RelayRefused()
        model.name = "Design Guild"
        let answerer = AdvisoryAnswerer(model.advisory, approve: true)

        let saved = await model.save()
        answerer.stop()

        #expect(!saved)
        #expect(answerer.answered.map(\.advisory) == [.catchingUp])
        #expect(runtime.groupChangeAdvisoryAcknowledgements == ["catchingUp:\(groupIdHex)"])
        #expect(model.error == "Relay refused the change.")
    }

    // MARK: - The picture

    @Test func removingClearsTheEncryptedImageAndTheLegacyURL() async throws {
        let (runtime, model, log, groupIdHex) = Self.fixture(
            published: .init(name: "Design Crew", description: "", hasEncryptedImage: true, hasLegacyURLAvatar: true))
        model.removeImage()
        #expect(!model.showsImage)

        #expect(await model.save())

        #expect(runtime.clearGroupImageCallCount == 1)
        #expect(
            runtime.updatedGroupAvatar
                == UpdatedGroupAvatar(groupIdHex: groupIdHex, url: nil, dim: nil, thumbhash: nil))
        #expect(runtime.updateGroupProfileCallCount == 0)
        #expect(!model.published.hasImage)
        #expect(log.groupChanges == 1)
    }

    @Test func aNewPictureAlsoClearsALegacyURL() async throws {
        let (runtime, model, _, _) = Self.fixture(
            published: .init(name: "Design Crew", description: "", hasEncryptedImage: false, hasLegacyURLAvatar: true))
        model.chooseImage(Self.draftImage())

        #expect(await model.save())

        #expect(runtime.updateGroupImageCallCount == 1)
        #expect(runtime.updateGroupAvatarUrlCallCount == 1)
        #expect(model.published.hasEncryptedImage)
        #expect(!model.published.hasLegacyURLAvatar)
    }

    /// The new picture went through but clearing the legacy URL after it did not: the retry sends
    /// only the clear, never the same picture a second time.
    @Test func aRetryAfterTheLegacyURLClearFailedDoesNotUploadThePictureAgain() async throws {
        let (runtime, model, log, _) = Self.fixture(
            published: .init(name: "Design Crew", description: "", hasEncryptedImage: false, hasLegacyURLAvatar: true))
        let image = Self.draftImage()
        model.chooseImage(image)
        runtime.updateGroupAvatarUrlError = RelayRefused()

        #expect(!(await model.save()))

        #expect(runtime.updateGroupImageCallCount == 1)
        #expect(runtime.updateGroupAvatarUrlCallCount == 1)
        #expect(model.published.hasEncryptedImage)
        #expect(model.published.hasLegacyURLAvatar)
        // Still unsaved, and still showing the picked picture.
        #expect(model.imageEdit == .replaced(image))
        #expect(model.imageChanged)
        #expect(model.canSave)
        #expect(log.groupChanges == 1)

        runtime.updateGroupAvatarUrlError = nil
        #expect(await model.save())

        #expect(runtime.updateGroupImageCallCount == 1)
        #expect(runtime.updateGroupAvatarUrlCallCount == 2)
        #expect(!model.published.hasLegacyURLAvatar)
        #expect(!model.hasChanges)
        #expect(log.groupChanges == 2)
    }

    @Test func aPicturePublishedBeforeItsLegacyClearFailedReadsAsSaved() async throws {
        let (runtime, model, _, _) = Self.fixture(
            published: .init(name: "Design Crew", description: "", hasEncryptedImage: false, hasLegacyURLAvatar: true))
        model.chooseImage(Self.draftImage())
        runtime.updateGroupAvatarUrlError = RelayRefused()

        #expect(!(await model.save()))

        #expect(
            model.error == String(format: L10n.string("Group image saved. %@"), "Relay refused the change."))
    }

    @Test func aHalfSavedPictureAndASavedNameAreBothNamed() async throws {
        let (runtime, model, log, _) = Self.fixture(
            published: .init(
                name: "Design Crew", description: "Original room", hasEncryptedImage: false, hasLegacyURLAvatar: true))
        model.chooseImage(Self.draftImage())
        model.name = "Design Guild"
        runtime.updateGroupAvatarUrlError = RelayRefused()

        #expect(!(await model.save()))

        #expect(runtime.updatedGroupProfile?.name == "Design Guild")
        #expect(!model.profileChanged)
        #expect(model.imageChanged)
        #expect(
            model.error
                == String(
                    format: L10n.string("Group image, name and description saved. %@"), "Relay refused the change."))
        #expect(log.groupChanges == 1)
    }

    @Test func choosingAnotherPictureAfterAHalfSaveUploadsTheNewOne() async throws {
        let (runtime, model, _, _) = Self.fixture(
            published: .init(name: "Design Crew", description: "", hasEncryptedImage: false, hasLegacyURLAvatar: true))
        model.chooseImage(Self.draftImage(byte: 0x01))
        runtime.updateGroupAvatarUrlError = RelayRefused()
        #expect(!(await model.save()))

        let second = Self.draftImage(byte: 0x02)
        model.chooseImage(second)
        runtime.updateGroupAvatarUrlError = nil
        #expect(await model.save())

        #expect(runtime.updateGroupImageCallCount == 2)
        #expect(runtime.updatedEncryptedGroupImage == second.attachment.data)
        #expect(!model.published.hasLegacyURLAvatar)
    }

    @Test func removingAPictureTheGroupNeverHadIsNoChange() {
        let (_, model, _, _) = Self.fixture()
        model.chooseImage(Self.draftImage())
        #expect(model.hasChanges)

        model.removeImage()

        #expect(model.imageEdit == .unchanged)
        #expect(!model.hasChanges)
        #expect(!model.canSave)
    }

    @Test func choosingAPictureClearsAnEarlierPickError() {
        let (_, model, _, _) = Self.fixture()
        let image = Self.draftImage()
        model.reportPickError("x")
        #expect(model.error == "x")

        model.chooseImage(image)

        #expect(model.imageEdit == .replaced(image))
        #expect(model.error == nil)
    }

    @Test func removingThePictureClearsAnEarlierPickError() {
        let (_, model, _, _) = Self.fixture(
            published: .init(
                name: "Design Crew", description: "", hasEncryptedImage: true, hasLegacyURLAvatar: false))
        model.reportPickError("x")
        #expect(model.error == "x")

        model.removeImage()

        #expect(model.imageEdit == .removed)
        #expect(model.error == nil)
    }

    @Test func choosingAnotherPictureClearsAFailedPictureSave() async {
        let (runtime, model, _, _) = Self.fixture()
        model.chooseImage(Self.draftImage(byte: 0x01))
        runtime.groupImageChangeError = RelayRefused()
        #expect(!(await model.save()))
        #expect(model.error != nil)

        model.chooseImage(Self.draftImage(byte: 0x02))

        #expect(model.error == nil)
        #expect(model.canSave)
    }

    /// The name is still unsaved, so its reason outlives a picture edit. "Group image saved." does
    /// not: beside a new picture it would read as being about that one.
    @Test(arguments: [true, false])
    func editingThePictureKeepsWhyTheNameDidNotSave(removing: Bool) async {
        let (runtime, model, _, _) = Self.fixture()
        model.chooseImage(Self.draftImage(byte: 0x01))
        model.name = "Design Guild"
        runtime.updateGroupProfileError = RelayRefused()
        #expect(!(await model.save()))
        model.reportPickError("x")
        #expect(
            model.error
                == "x\n" + String(format: L10n.string("Group image saved. %@"), "Relay refused the change."))

        if removing {
            model.removeImage()
        } else {
            model.chooseImage(Self.draftImage(byte: 0x02))
        }

        #expect(model.pickError == nil)
        #expect(model.error == "Relay refused the change.")
        #expect(model.canSave)

        runtime.updateGroupProfileError = nil
        #expect(await model.save())
        #expect(model.error == nil)
    }

    @Test func editingThePictureKeepsOnlyTheNamesReasonWhenBothFailed() async {
        let (runtime, model, _, groupIdHex) = Self.fixture()
        model.chooseImage(Self.draftImage(byte: 0x01))
        model.name = "Design Guild"
        runtime.groupImageChangeError = RelayRefused()
        runtime.updateGroupProfileError = MarmotKitError.UnknownGroup(groupIdHex: groupIdHex)
        #expect(!(await model.save()))
        let nameReason = UserFacingError.message(for: MarmotKitError.UnknownGroup(groupIdHex: groupIdHex))
        #expect(model.error == "Relay refused the change.\n" + nameReason)

        model.chooseImage(Self.draftImage(byte: 0x02))

        #expect(model.error == nameReason)

        // With the typed name put back, nothing the reason was about is left unsaved.
        model.name = "Design Crew"
        model.chooseImage(Self.draftImage(byte: 0x03))
        #expect(model.error == nil)
    }

    // MARK: - The name

    @Test func aNamedGroupCannotBeRenamedToNothing() async {
        let (runtime, model, _, _) = Self.fixture()
        model.name = "   "

        #expect(!model.canSave)
        #expect(!(await model.save()))
        #expect(model.error == L10n.string("Group name cannot be empty."))
        #expect(runtime.updateGroupProfileCallCount == 0)
    }

    @Test func clearingANamedGroupsNameExplainsWhySaveIsDisabled() {
        let (_, model, _, _) = Self.fixture()
        #expect(model.nameValidationMessage == nil)

        model.name = "  "

        #expect(!model.canSave)
        #expect(model.nameValidationMessage == L10n.string("Group name cannot be empty."))
    }

    @Test func anUnnamedGroupWithAnEmptyNameShowsNoValidationMessage() {
        let (_, model, _, _) = Self.fixture(
            published: .init(name: "", description: "", hasEncryptedImage: false, hasLegacyURLAvatar: false))
        model.name = ""

        #expect(model.nameValidationMessage == nil)
    }

    @Test func anUnnamedGroupKeepsItsNameWhenOnlyTheDescriptionChanges() async throws {
        let (runtime, model, _, groupIdHex) = Self.fixture(
            published: .init(name: "", description: "", hasEncryptedImage: false, hasLegacyURLAvatar: false))
        model.description = "Weekend plans"

        #expect(await model.save())

        // `nil` keeps the group unnamed; the "Unnamed group" placeholder is never published.
        #expect(
            runtime.updatedGroupProfile
                == UpdatedGroupProfile(groupIdHex: groupIdHex, name: nil, description: "Weekend plans"))
    }

    // MARK: - Group info stays open

    /// Pepi's report: changing the picture dropped her back in the chat, because the toolbar's
    /// image picker closes group info to open and closes itself once the crop commits. Edit Group
    /// Info saves over the inspector and reads the result back into it instead.
    @Test func savingThroughTheInspectorHooksKeepsGroupInfoOpenAndReadsItBack() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let details = groupDetailsFixture(selfAccountIdHex: account.accountIdHex)
        runtime.installGroupDetails(details)
        let groupIdHex = details.group.groupIdHex
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let chat = try #require(state.activeChats.first)
        await state.showGroupDetails(for: chat)
        #expect(state.selectedChat?.id == groupIdHex)
        let snapshot = try #require(state.groupDetailsSnapshot)
        var savingFlags: [Bool] = []
        let inspectorHooks = GroupInfoEditHooks.inspector(
            workspace: state, accountId: try #require(state.activeAccountId), groupIdHex: groupIdHex,
            commitEnvironment: GroupCommitEnvironment())
        let model = GroupInfoEditViewModel(
            accountRef: account.accountIdHex,
            groupIdHex: groupIdHex,
            published: .init(
                name: snapshot.customName ?? "", description: snapshot.description,
                hasEncryptedImage: chat.groupImageHashHex != nil, hasLegacyURLAvatar: chat.pictureURL != nil),
            runtime: runtime,
            hooks: GroupInfoEditHooks(
                isOtherGroupCommitInFlight: inspectorHooks.isOtherGroupCommitInFlight,
                savingDidChange: { saving in
                    inspectorHooks.savingDidChange(saving)
                    savingFlags.append(state.hasInFlightGroupCommit)
                },
                groupDidChange: inspectorHooks.groupDidChange
            )
        )
        model.chooseImage(Self.draftImage())
        model.name = "Design Guild"

        #expect(await model.save())

        #expect(state.isGroupDetailsPresented)
        #expect(state.groupDetailsSnapshot?.customName == "Design Guild")
        #expect(state.activeChats.first?.groupImageHashHex != nil)
        // The save holds the inspector's other group changes while it runs, and only then.
        #expect(savingFlags == [true, false])
        #expect(!state.hasInFlightGroupCommit)
    }

    // MARK: - One commit at a time

    @Test func aSecondSaveWhileTheFirstRunsSendsNothing() async throws {
        let (runtime, model, _, _) = Self.fixture()
        model.name = "Design Guild"
        runtime.groupMutationGateEnabled = true
        defer { runtime.releaseGroupMutationGate() }
        let first = Task { await model.save() }
        try #require(await waitFor { runtime.didReachGroupMutationGate })

        #expect(!model.canSave)
        #expect(!(await model.save()))

        runtime.releaseGroupMutationGate()
        #expect(await first.value)
        #expect(runtime.updateGroupProfileCallCount == 1)
    }

    @Test func anotherGroupCommitInFlightHoldsTheSave() async {
        let (runtime, model, log, _) = Self.fixture()
        model.name = "Design Guild"
        model.chooseImage(Self.draftImage())
        log.otherCommitInFlight = true

        #expect(!(await model.save()))

        #expect(runtime.updateGroupImageCallCount == 0)
        #expect(runtime.updateGroupProfileCallCount == 0)
        #expect(log.savingChanges.isEmpty)
        #expect(model.hasChanges)
        // The sheet stays open and says why, rather than doing nothing.
        #expect(model.error == L10n.string("Another change is still saving. Try again in a moment."))
    }

    /// The inspector's hooks read End Group and bulk leave as they are now, not as they were when
    /// the sheet opened.
    @Test func inspectorHooksFollowEndGroupAndBulkLeaveWhileTheSheetIsOpen() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        let environment = GroupCommitEnvironment()
        environment.endingGroupIds = ["other-group"]
        let hooks = GroupInfoEditHooks.inspector(
            workspace: state, accountId: account.accountIdHex, groupIdHex: "group",
            commitEnvironment: environment)
        #expect(hooks.isOtherGroupCommitInFlight())

        environment.endingGroupIds = []
        #expect(!hooks.isOtherGroupCommitInFlight())

        environment.isBulkLeavingChats = true
        #expect(hooks.isOtherGroupCommitInFlight())
    }

    @Test func anotherGroupCommitInFlightDisablesSaveUntilItEnds() {
        let (_, model, log, _) = Self.fixture()
        model.name = "Design Guild"
        #expect(model.canSave)

        log.otherCommitInFlight = true
        #expect(!model.canSave)

        log.otherCommitInFlight = false
        #expect(model.canSave)
    }

    // MARK: - Initials

    @Test func initialsComeFromTheTypedNameWithoutItsSurroundingWhitespace() {
        #expect(GroupInfoEditInitials.initials(name: "  Design Crew\n", fallback: "Old Title") == "Design Crew")
    }

    @Test(arguments: ["", "  \n"])
    func initialsFallBackToTheChatTitleWhileTheNameIsBlank(name: String) {
        #expect(GroupInfoEditInitials.initials(name: name, fallback: "Alice, Bob") == "Alice, Bob")
    }
}

/// Answers every advisory prompt the model raises, the way the sheet's alert would.
@MainActor
private final class AdvisoryAnswerer {
    private(set) var answered: [GroupChangeAdvisoryPrompter.Prompt] = []
    private var task: Task<Void, Never>?

    init(_ prompter: GroupChangeAdvisoryPrompter, approve: Bool) {
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let prompt = prompter.prompt {
                    self?.answered.append(prompt)
                    prompter.resolve(id: prompt.id, approved: approve)
                }
                await Task.yield()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
