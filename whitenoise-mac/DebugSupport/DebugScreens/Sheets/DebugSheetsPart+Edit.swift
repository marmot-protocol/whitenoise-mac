// coverage:ignore-file
//
//  DebugSheetsPart+Edit.swift
//

#if DEBUG
    import SwiftUI
    import MarmotKit

    extension DebugSheetsPart {

        private enum Edit {
            case original, unnamed, changed, replace, remove, blank, busy, saving, pick, failed, imageOnly,
                textOnly, both
        }
        private static func edit(_ title: String, _ note: String, _ state: Edit) -> DebugScreen {
            let name = state == .unnamed ? "" : "Book Club"
            var scenario = DebugScenario.chat(name, DebugChats.all[0].messages) { chat in
                chat.about = name.isEmpty ? "" : "We meet every other Thursday."
                chat.changeGroup = { group in
                    if !name.isEmpty { group.imageHashHex = String(repeating: "ab", count: 32) }
                    if state == .both { group.avatarUrl = "https://pictures.invalid/debug-screens/dawn.jpg" }
                }
            }.then { app in
                await app.openChatInfo()
                await app.press("details.topbar.edit")
                await app.wait { app.groupDraft != nil }
                guard let model = app.groupDraft else { return }
                let runtime = app.runtime
                if state == .busy { app.workspace.isSavingGroupImage = true }
                if [.changed, .busy, .saving, .failed, .imageOnly, .textOnly, .both].contains(state) {
                    model.name = "Thursday Book Club"
                }
                if [.replace, .imageOnly, .textOnly, .both].contains(state),
                    let picture = try? await GroupDraftImage.prepared(
                        fromCroppedImageData: DebugPictures.jpeg(.sea, width: 600, height: 600))
                {
                    model.chooseImage(picture)
                }
                switch state {
                case .remove: model.removeImage()
                case .blank: model.name = ""
                case .pick: model.reportPickError("The image couldn’t be read.")
                case .saving: runtime.groupMutationGateEnabled = true
                case .failed, .imageOnly: runtime.updateGroupProfileError = MarmotKitError.TransportClosed
                case .textOnly: runtime.groupImageChangeError = MarmotKitError.TransportClosed
                case .both: runtime.updateGroupAvatarUrlError = MarmotKitError.TransportClosed
                default: break
                }
                if [.failed, .imageOnly, .textOnly, .both, .saving].contains(state) { _ = await model.save() }
            }
            scenario.surround = { app, content in
                @Bindable var app = app
                return AnyView(content.environment(\.groupEditDraft, $app.groupDraft))
            }
            return DebugScreen(title, note, scenario).shows(in: .sheet) { app in
                guard let model = app.groupDraft else { return false }
                let runtime = app.runtime
                switch state {
                case .original: return !model.hasChanges && model.showsImage
                case .unnamed: return !model.showsImage && model.name.isEmpty
                case .blank: return model.isNameMissing
                case .busy: return model.hasChanges && !model.canSave
                case .saving: return model.isSaving && runtime.didReachGroupMutationGate
                case .pick: return model.pickError != nil
                case .failed: return model.saveError != nil
                case .imageOnly, .textOnly, .both:
                    // A failed legacy URL cleanup leaves an image edit pending even
                    // though the encrypted replacement reached the group.
                    guard model.saveError != nil, !model.isSaving else { return false }
                    let sentImage = runtime.updatedEncryptedGroupImage != nil
                    return sentImage == (state != .textOnly) && model.profileChanged == (state == .imageOnly)
                        && (state != .both || runtime.updateGroupAvatarUrlCallCount > 0)
                case .remove: return model.canSave && !model.showsImage
                case .replace: return model.imageChanged && model.showsImage
                default: return model.canSave
                }
            }
        }

        static let editGroup = DebugSection(
            "Edit Group",
            [
                edit("current details", "The group has a name, a picture and a description.", .original),
                edit("new name", "The new name is ready to save.", .changed),
                edit("new picture", "A new picture is ready to save.", .replace),
                edit("picture removed", "Initials replace the current picture.", .remove),
                edit("unnamed group", "The group has no name or picture yet.", .unnamed),
                edit("saving changes", "The new name is being saved.", .saving),
                edit("another change", "Another change is still saving.", .busy),
                edit("name cleared", "An existing name can’t be left blank.", .blank),
                edit("unreadable picture", "The file couldn’t be opened.", .pick),
                edit("couldn’t save", "The new name is still available to try again.", .failed),
                edit("picture saved", "The picture changed but the name couldn’t be saved.", .imageOnly),
                edit("name saved", "The name changed but the picture couldn’t be saved.", .textOnly),
                edit(
                    "old picture remains", "Both changes went through but the old picture link couldn’t be cleared.",
                    .both),
            ])

    }
#endif
