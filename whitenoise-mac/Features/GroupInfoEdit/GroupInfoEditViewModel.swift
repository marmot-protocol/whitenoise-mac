//
//  GroupInfoEditViewModel.swift
//  whitenoise-mac
//
//  One edit of a group's picture, name and description. Ported from the iOS client's
//  `GroupInfoEditSheet`, which edits the three together.
//

import Foundation
import MarmotKit
import Observation

/// What editing group info needs from the rest of the app. Installed by the inspector, which owns
/// the legacy group-details and chat-list state these touch.
nonisolated struct GroupInfoEditHooks: Sendable {
    /// Another group commit is running. Saving joins the inspector's one-commit-at-a-time rule
    /// rather than racing it.
    var isOtherGroupCommitInFlight: @MainActor () -> Bool = { false }
    /// A save started (`true`) or finished (`false`), so the inspector can hold its other group
    /// changes until it is done.
    var savingDidChange: @MainActor (Bool) -> Void = { _ in }
    /// Something reached the group. Runs once per save, after the last commit and before the save
    /// reports back, failed saves included when an earlier part went through. `imageChanged` says
    /// whether the picture was among the commits, so cached group images can be dropped.
    var groupDidChange: @MainActor (_ imageChanged: Bool) async -> Void = { _ in }
}

/// The drafts behind `GroupInfoEditSheet` and the save that publishes them.
///
/// The picture, and the name with the description, are separate commits in MDK. Save runs each
/// part that changed, picture first, and keeps going after a part fails so one refusal does not
/// throw away an unrelated edit. A part that went through becomes the new starting point: the
/// sheet stays open on the failure, and a second Save sends only what is still unsaved. Choosing
/// Wait on an advisory prompt stops the save there instead, since the user asked to hold the group.
@MainActor
@Observable
final class GroupInfoEditViewModel: Identifiable {
    /// The picture as edited, against what the group has published.
    enum ImageEdit: Equatable {
        case unchanged
        case replaced(GroupDraftImage)
        case removed
    }

    /// What the group carries, as far as this edit knows: what it opened with, moved forward by
    /// each part a save commits.
    struct Published: Equatable {
        /// The group's own name; empty for an unnamed group, never the "Unnamed group" placeholder.
        var name: String
        var description: String
        /// MDK's encrypted group image.
        var hasEncryptedImage: Bool
        /// A legacy public-URL avatar, which a new picture or Remove also clears.
        var hasLegacyURLAvatar: Bool

        var hasImage: Bool { hasEncryptedImage || hasLegacyURLAvatar }
    }

    let id = UUID()
    let groupIdHex: String
    var name: String
    var description: String
    private(set) var imageEdit: ImageEdit = .unchanged
    private(set) var published: Published
    private(set) var isSaving = false
    /// Why the last picture pick failed. Gone once a picture is chosen or removed, or on Save.
    private(set) var pickError: String?
    /// Why the last save stopped. A partial save names what did go through ahead of what did not.
    /// Changing the picture drops the picture's part of it and keeps the rest.
    private(set) var saveError: String?
    /// What the sheet shows: the failed pick, and what the last save left unsaved.
    var error: String? {
        let messages = [pickError, saveError].compactMap(\.self)
        return messages.isEmpty ? nil : messages.joined(separator: "\n")
    }
    /// The sheet is the surface on top while a save runs, so it hosts its own advisory alert.
    let advisory = GroupChangeAdvisoryPrompter()

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: any MarmotRuntime
    @ObservationIgnored private let hooks: GroupInfoEditHooks
    /// The `.replaced` picture is already the group's image, and only the legacy URL clear after it
    /// is left. A retry then sends just that clear instead of uploading the picture again.
    @ObservationIgnored private var isReplacementPublished = false
    /// The part of `saveError` that still holds once the picture is edited again: why the name and
    /// description did not save, or why the save never started. `nil` when only the picture failed.
    @ObservationIgnored private var saveErrorBesidesImage: String?

    init(
        accountRef: String,
        groupIdHex: String,
        published: Published,
        runtime: any MarmotRuntime,
        hooks: GroupInfoEditHooks = GroupInfoEditHooks()
    ) {
        self.accountRef = accountRef
        self.groupIdHex = groupIdHex
        self.published = published
        self.name = published.name
        self.description = published.description
        self.runtime = runtime
        self.hooks = hooks
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedDescription: String { description.trimmingCharacters(in: .whitespacesAndNewlines) }

    var profileChanged: Bool {
        trimmedName != published.name || trimmedDescription != published.description
    }

    var imageChanged: Bool {
        switch imageEdit {
        case .unchanged: false
        case .replaced: true
        case .removed: published.hasImage
        }
    }

    var hasChanges: Bool { profileChanged || imageChanged }

    /// A named group cannot be renamed to nothing. An unnamed one stays unnamed with its name
    /// field empty: `nil` tells MDK to keep the name as it is.
    var isNameMissing: Bool { trimmedName.isEmpty && !published.name.isEmpty }

    /// Shown under the name field while `isNameMissing` holds Save back, so a disabled Save has a
    /// reason beside it. `nil` for an unnamed group whose field is still empty.
    var nameValidationMessage: String? {
        isNameMissing ? L10n.string("Group name cannot be empty.") : nil
    }

    /// Also waits out another group commit. The hook reads observable state, so Save comes back
    /// on its own once that commit ends.
    var canSave: Bool { hasChanges && !isSaving && !isNameMissing && !hooks.isOtherGroupCommitInFlight() }

    /// Whether the sheet draws a picture rather than initials.
    var showsImage: Bool {
        switch imageEdit {
        case .unchanged: published.hasImage
        case .replaced: true
        case .removed: false
        }
    }

    func chooseImage(_ image: GroupDraftImage) {
        guard !isSaving else { return }
        clearImageErrors()
        imageEdit = .replaced(image)
        isReplacementPublished = false
    }

    func removeImage() {
        guard !isSaving else { return }
        clearImageErrors()
        imageEdit = published.hasImage ? .removed : .unchanged
        isReplacementPublished = false
    }

    /// A file pick that failed before the crop editor could open.
    func reportPickError(_ message: String) {
        pickError = message
    }

    /// The picture was edited again, so what was said about the last one no longer applies. What
    /// was said about the name and description stays only while one of them is still unsaved.
    private func clearImageErrors() {
        pickError = nil
        saveError = profileChanged ? saveErrorBesidesImage : nil
    }

    /// `besidesImage` is what stays once the picture is edited again.
    private func setSaveError(_ message: String?, besidesImage: String?) {
        saveError = message
        saveErrorBesidesImage = besidesImage
    }

    /// The sheet went away, possibly under a running save (an account or chat switch). Declines the
    /// waiting advisory prompt and any the save would raise later, since the alert went with the
    /// sheet: the save stops at its next advisory as if the user chose Wait, still reports the
    /// parts that already went through, and clears `isSaving`.
    func cancel() {
        advisory.close()
    }

    /// Publishes every part that changed. Returns whether all of them went through, so the sheet
    /// closes only then; otherwise `error` says what is still unsaved and why.
    func save() async -> Bool {
        guard hasChanges, !isSaving else { return false }
        pickError = nil
        guard !isNameMissing else {
            let message = L10n.string("Group name cannot be empty.")
            setSaveError(message, besidesImage: message)
            return false
        }
        guard !hooks.isOtherGroupCommitInFlight() else {
            // `canSave` already holds Save back; this covers a press that raced the other commit.
            let message = L10n.string("Another change is still saving. Try again in a moment.")
            setSaveError(message, besidesImage: message)
            return false
        }
        setSaving(true)
        defer { setSaving(false) }
        setSaveError(nil, besidesImage: nil)

        // One consent covers the whole save: the user agreed to this edit, not to each commit.
        let consents = GroupChangeAdvisoryConsents()
        // Set by the first commit of a part, so a part that half went through (a new picture
        // published, the legacy URL clear after it refused) still has the result read back.
        var imageCommitted = false
        var profileCommitted = false
        var imageFailure: String?
        var profileFailure: String?
        var stopped = false

        if imageChanged {
            do {
                try await saveImage(consents: consents, committed: &imageCommitted)
            } catch {
                stopped = record(error, into: &imageFailure)
            }
        }
        if profileChanged, !stopped {
            do {
                try await saveProfile(consents: consents)
                profileCommitted = true
            } catch {
                stopped = record(error, into: &profileFailure)
            }
        }

        if imageCommitted || profileCommitted {
            await hooks.groupDidChange(imageCommitted)
        }

        let failures = [imageFailure, profileFailure].compactMap(\.self)
        guard !failures.isEmpty else { return !stopped }
        let reason = failures.joined(separator: "\n")
        // Named by what reached the group, so a picture that published before a later step of its
        // own failed (the legacy URL clear) still reads as saved.
        let message =
            switch (imageCommitted, profileCommitted) {
            case (true, true):
                String(format: L10n.string("Group image, name and description saved. %@"), reason)
            case (true, false):
                String(format: L10n.string("Group image saved. %@"), reason)
            case (false, true):
                String(format: L10n.string("Name and description saved. %@"), reason)
            case (false, false):
                reason
            }
        setSaveError(message, besidesImage: profileFailure)
        return false
    }

    private func setSaving(_ saving: Bool) {
        isSaving = saving
        hooks.savingDidChange(saving)
    }

    /// Notes a part's failure message, and answers whether the save should stop: the user chose Wait,
    /// or the sheet went away.
    private func record(_ error: Error, into failure: inout String?) -> Bool {
        switch error {
        case let declined as GroupChangeAdvisoryDeclined:
            failure = declined.advisory.declinedMessage
            return true
        case is CancellationError:
            return true
        default:
            failure = UserFacingError.message(for: error)
            return false
        }
    }

    private func saveImage(consents: GroupChangeAdvisoryConsents, committed: inout Bool) async throws {
        let accountRef = accountRef
        let groupIdHex = groupIdHex
        let runtime = runtime
        switch imageEdit {
        case .unchanged:
            return
        case .replaced(let draft):
            if !isReplacementPublished {
                let attachment = draft.attachment
                try await perform(consents: consents) {
                    try await runtime.updateGroupImage(
                        accountRef: accountRef, groupIdHex: groupIdHex,
                        plaintext: attachment.data, mediaType: attachment.mediaType)
                }
                committed = true
                published.hasEncryptedImage = true
                isReplacementPublished = true
            }
            if published.hasLegacyURLAvatar {
                try await clearLegacyURLAvatar(consents: consents)
                committed = true
            }
        case .removed:
            if published.hasLegacyURLAvatar {
                try await clearLegacyURLAvatar(consents: consents)
                committed = true
            }
            if published.hasEncryptedImage {
                try await perform(consents: consents) {
                    try await runtime.clearGroupImage(accountRef: accountRef, groupIdHex: groupIdHex)
                }
                committed = true
                published.hasEncryptedImage = false
            }
        }
        imageEdit = .unchanged
        isReplacementPublished = false
    }

    private func clearLegacyURLAvatar(consents: GroupChangeAdvisoryConsents) async throws {
        let accountRef = accountRef
        let groupIdHex = groupIdHex
        let runtime = runtime
        try await perform(consents: consents) {
            try await runtime.updateGroupAvatarUrl(
                accountRef: accountRef, groupIdHex: groupIdHex, url: nil, dim: nil, thumbhash: nil)
        }
        published.hasLegacyURLAvatar = false
    }

    private func saveProfile(consents: GroupChangeAdvisoryConsents) async throws {
        let accountRef = accountRef
        let groupIdHex = groupIdHex
        let runtime = runtime
        let name = trimmedName
        let description = trimmedDescription
        try await perform(consents: consents) {
            try await runtime.updateGroupProfile(
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                // Never the "Unnamed group" placeholder: that would publish it, localized, as the
                // group's real name to everyone.
                name: name.isEmpty ? nil : name,
                description: description
            )
        }
        if !name.isEmpty { published.name = name }
        published.description = description
    }

    private func perform<Result>(
        consents: GroupChangeAdvisoryConsents,
        _ change: () async throws -> Result
    ) async throws {
        _ = try await GroupChangeAdvisoryRetry.perform(
            prompter: advisory,
            consents: consents,
            runtime: runtime,
            accountRef: accountRef,
            groupIdHex: groupIdHex,
            change
        )
    }
}
