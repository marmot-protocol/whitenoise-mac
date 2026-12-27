//
//  GroupInfoEditSheet.swift
//  whitenoise-mac
//
//  Editing a group's picture, name and description in one sheet, opened from group info's Edit
//  button, its avatar, or its "Add Description" link. Ported from the iOS client's
//  `GroupInfoEditSheet`.
//

import SwiftUI

/// The group's picture, name and description, and the Save that publishes them to everyone in it.
///
/// Nothing reaches the group until Save: the picture is picked with the New group panel's
/// `GroupImageSourcePicker` (a file, or an image found on the web, through `AvatarCropSheet`) and
/// waits here as a draft. The sheet sits over the inspector and leaves
/// it open whatever the save does, so the group's info reads back where it was edited.
struct GroupInfoEditSheet<CurrentAvatar: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: GroupInfoEditViewModel
    /// Seeds the initials avatar drawn once the picture is removed.
    let avatarSeed: String
    /// What the initials are drawn from while the name field is empty: the chat's title, so an
    /// unnamed group keeps the letters the rest of the app draws for it.
    let initialsFallback: String
    /// Where **Find image on web** searches.
    let searchClient: any GroupImageSearchClient
    /// What downloads the result picked from the web search into the crop editor.
    let imageSourceLoader: any GroupImageSourceLoading
    /// The group's published picture at a given size, drawn while the edit leaves it alone.
    let currentAvatar: (CGFloat) -> CurrentAvatar

    init(
        model: GroupInfoEditViewModel,
        avatarSeed: String,
        initialsFallback: String,
        searchClient: any GroupImageSearchClient,
        imageSourceLoader: any GroupImageSourceLoading,
        @ViewBuilder currentAvatar: @escaping (CGFloat) -> CurrentAvatar
    ) {
        self.model = model
        self.avatarSeed = avatarSeed
        self.initialsFallback = initialsFallback
        self.searchClient = searchClient
        self.imageSourceLoader = imageSourceLoader
        self.currentAvatar = currentAvatar
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.string("Edit Group Info"))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)

            GroupInfoEditAvatarPicker(
                name: model.name,
                avatarSeed: avatarSeed,
                initialsFallback: initialsFallback,
                imageEdit: model.imageEdit,
                showsImage: model.showsImage,
                isEnabled: !model.isSaving,
                searchClient: searchClient,
                imageSourceLoader: imageSourceLoader,
                currentAvatar: currentAvatar,
                onPick: { [model] in model.chooseImage($0) },
                onPickError: { [model] in model.reportPickError($0) },
                onRemove: { model.removeImage() }
            )
            .frame(maxWidth: .infinity)

            // The fields stand on the sheet itself, full width, rather than in a grouped box inside
            // the sheet. Each sits under its own label, its text leading, so the description reads
            // as something to write in rather than a value pinned to the trailing edge.
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Group name"))
                    TextField(L10n.string("Group name"), text: $model.name)
                        .labelsHidden()
                        .wnRoundedField()
                    SettingsErrorView(error: model.nameValidationMessage)
                }
                // The label stays "Description"; the prompt only fills an empty field (M-12). Three
                // lines high whatever it holds, so there is room to write before it scrolls.
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Description"))
                    TextField(
                        L10n.string("Description"), text: $model.description,
                        prompt: Text(L10n.string("Add a description")), axis: .vertical
                    )
                    .labelsHidden()
                    .lineLimit(3, reservesSpace: true)
                    .wnRoundedField()
                }
                SettingsFooterText(
                    L10n.string(
                        "Everyone in the group will see this name and description. Leave the description blank to remove it."
                    )
                )
                SettingsErrorView(error: model.error)
            }
            .disabled(model.isSaving)

            GroupInfoEditFooter(
                isSaving: model.isSaving,
                canSave: model.canSave,
                onCancel: { dismiss() },
                onSave: {
                    Task {
                        if await model.save() { dismiss() }
                    }
                }
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .opensWithoutFieldFocus()
        .frame(width: 440)
        .interactiveDismissDisabled(model.isSaving)
        .groupChangeAdvisoryAlert(model.advisory)
        .onDisappear { model.cancel() }
    }
}

/// Sizes the sheet shares with whoever draws the group's current picture into it.
enum GroupInfoEditLayout {
    /// The New group panel's avatar size, so the two pictures read as one control.
    static let avatarSize: CGFloat = GroupDraftImagePicker.avatarSize
}

/// What the sheet's initials avatar is drawn from.
enum GroupInfoEditInitials {
    /// The name as typed, or `fallback` while the field holds nothing but whitespace.
    static func initials(name: String, fallback: String) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedName.isEmpty ? fallback : trimmedName
    }
}

/// The picture at the top of the sheet, with the New group panel's pills underneath: Add photo
/// when there is none, otherwise Change photo with Remove photo beside it.
private struct GroupInfoEditAvatarPicker<CurrentAvatar: View>: View {
    let name: String
    let avatarSeed: String
    let initialsFallback: String
    let imageEdit: GroupInfoEditViewModel.ImageEdit
    let showsImage: Bool
    let isEnabled: Bool
    let searchClient: any GroupImageSearchClient
    let imageSourceLoader: any GroupImageSourceLoading
    let currentAvatar: (CGFloat) -> CurrentAvatar
    let onPick: @MainActor (GroupDraftImage) -> Void
    let onPickError: (String) -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            GroupInfoEditAvatar(
                name: name, avatarSeed: avatarSeed, initialsFallback: initialsFallback,
                imageEdit: imageEdit, showsImage: showsImage,
                size: GroupInfoEditLayout.avatarSize, currentAvatar: currentAvatar)

            HStack(spacing: 8) {
                GroupImageSourcePicker(
                    hasImage: showsImage,
                    searchClient: searchClient,
                    imageSourceLoader: imageSourceLoader,
                    accessibilityIdentifier: "groupInfoEdit.image.choose",
                    onPick: onPick,
                    onError: onPickError
                ) {
                    GroupInfoEditAvatar(
                        name: name, avatarSeed: avatarSeed, initialsFallback: initialsFallback,
                        imageEdit: imageEdit, showsImage: showsImage,
                        size: GroupImageSourcePickerLayout.searchAvatarSize, currentAvatar: currentAvatar)
                }

                if showsImage {
                    Button(L10n.string("Remove photo"), action: onRemove)
                        .accessibilityIdentifier("groupInfoEdit.image.remove")
                }
            }
            .wnSecondaryButtonStyle()
            .controlSize(.small)
        }
        .disabled(!isEnabled)
        .frame(maxWidth: .infinity)
    }
}

/// The group's picture as the edit stands: the picked draft, the published picture while the edit
/// leaves it alone, else initials.
private struct GroupInfoEditAvatar<CurrentAvatar: View>: View {
    let name: String
    let avatarSeed: String
    let initialsFallback: String
    let imageEdit: GroupInfoEditViewModel.ImageEdit
    let showsImage: Bool
    let size: CGFloat
    let currentAvatar: (CGFloat) -> CurrentAvatar

    private var initials: String { GroupInfoEditInitials.initials(name: name, fallback: initialsFallback) }

    var body: some View {
        Group {
            switch imageEdit {
            case .replaced(let draft):
                ProfileImageAvatarView(
                    seed: avatarSeed,
                    initials: initials,
                    sanitizedPictureURL: nil,
                    localImagePayload: draft.preview,
                    size: size,
                    isSelected: false
                )
            case .unchanged where showsImage:
                currentAvatar(size)
            case .unchanged, .removed:
                AvatarView(seed: avatarSeed, initials: initials, size: size, isSelected: false)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.string("Group image"))
    }
}

private struct GroupInfoEditFooter: View {
    let isSaving: Bool
    let canSave: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Spacer()
            if isSaving {
                ProgressView()
                    .controlSize(.small)
            }
            Button(role: .cancel, action: onCancel) {
                Text(L10n.string("Cancel")).frame(minWidth: 72)
            }
            .wnSecondaryButtonStyle()
            .keyboardShortcut(.cancelAction)
            .disabled(isSaving)
            Button(action: onSave) {
                Text(L10n.string("Save")).frame(minWidth: 72)
            }
            .wnPrimaryButtonStyle()
            .keyboardShortcut(.defaultAction)
            .disabled(!canSave)
        }
    }
}

// The previews run on the fake core, which only DEBUG builds contain.
#if DEBUG
    #Preview("Named, with a picture") {
        GroupInfoEditSheet(
            model: GroupInfoEditViewModel(
                accountRef: "preview",
                groupIdHex: "design-crew",
                published: .init(
                    name: "Design Crew", description: "Where the mockups go to be argued about.",
                    hasEncryptedImage: true, hasLegacyURLAvatar: false),
                runtime: FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
            ),
            avatarSeed: "design-crew",
            initialsFallback: "Design Crew",
            searchClient: OpenverseGroupImageSearchClient(),
            imageSourceLoader: SecureGroupImageSourceLoader()
        ) { size in
            AvatarView(seed: "teal", initials: "DC", size: size, isSelected: false)
        }
    }

    #Preview("Named, name cleared") {
        let model = GroupInfoEditViewModel(
            accountRef: "preview",
            groupIdHex: "design-crew",
            published: .init(
                name: "Design Crew", description: "", hasEncryptedImage: false, hasLegacyURLAvatar: false),
            runtime: FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
        )
        model.name = ""
        return GroupInfoEditSheet(
            model: model,
            avatarSeed: "design-crew",
            initialsFallback: "Design Crew",
            searchClient: OpenverseGroupImageSearchClient(),
            imageSourceLoader: SecureGroupImageSourceLoader()
        ) { _ in
            EmptyView()
        }
    }

    #Preview("Unnamed, no picture") {
        GroupInfoEditSheet(
            model: GroupInfoEditViewModel(
                accountRef: "preview",
                groupIdHex: "unnamed",
                published: .init(name: "", description: "", hasEncryptedImage: false, hasLegacyURLAvatar: false),
                runtime: FakeMarmotRuntime(accounts: [], storageRootPath: NSTemporaryDirectory())
            ),
            avatarSeed: "unnamed",
            initialsFallback: "Unnamed group",
            searchClient: OpenverseGroupImageSearchClient(),
            imageSourceLoader: SecureGroupImageSourceLoader()
        ) { _ in
            EmptyView()
        }
    }
#endif
