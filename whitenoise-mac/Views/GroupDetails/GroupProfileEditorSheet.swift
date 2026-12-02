//
//  GroupProfileEditorSheet.swift
//  whitenoise-mac
//
//  Editing a group's name and description, opened from group info's Edit quick action. Ported from the iOS client's "Edit Group Info" sheet.
//

import SwiftUI

/// The group's name and description, and the Save that publishes them to everyone in it.
///
/// Group info used to carry these as two always-live text fields in the middle of the page, so
/// the first thing a member saw of a group was a form. The iOS client keeps them behind Edit, and
/// so does this: the page reads as the group, and the edit is one click away for whoever may.
struct GroupProfileEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Binding var name: String
    @Binding var description: String
    let isSaving: Bool
    let canSave: Bool
    let error: String?
    /// Publishes the drafts; answers whether they were saved, so the sheet only closes on success
    /// and a failure stays on screen beside the text that caused it.
    let onSave: () async -> Bool

    var body: some View {
        VStack(spacing: 0) {
            Text(L10n.string("Edit Group Info"))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 16)

            Form {
                SettingsSection(
                    footer: L10n.string(
                        "Everyone in the group will see this name and description. Leave the description blank to remove it."
                    )
                ) {
                    // Each field under its own label, its text leading, so the description reads as
                    // something to write in rather than a value pinned to the trailing edge.
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("Group name"))
                        TextField(L10n.string("Group name"), text: $name)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    // The label stays "Description"; the prompt only fills an empty field (M-12).
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("Description"))
                        TextField(
                            L10n.string("Description"), text: $description,
                            prompt: Text(L10n.string("Add a description")), axis: .vertical
                        )
                        .labelsHidden()
                        .lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)
                    }
                    SettingsErrorView(error: error)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .disabled(isSaving)

            HStack(spacing: 10) {
                Spacer()
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                }
                // One minimum for both, so the pair reads as matched capsules.
                Button(role: .cancel) {
                    dismiss()
                } label: {
                    Text(L10n.string("Cancel")).frame(minWidth: 72)
                }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                // The save is already on its way; closing now would hide its outcome.
                .disabled(isSaving)
                Button {
                    Task {
                        if await onSave() { dismiss() }
                    }
                } label: {
                    Text(L10n.string("Save")).frame(minWidth: 72)
                }
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave || isSaving)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 440)
        // Nothing is focused or selected on open (M-31): the first keystroke never replaces the
        // name. Tab still reaches Group name first.
        .opensWithoutFieldFocus()
        .interactiveDismissDisabled(isSaving)
    }
}

#Preview {
    @Previewable @State var name = "Design Crew"
    @Previewable @State var description = ""

    GroupProfileEditorSheet(
        name: $name,
        description: $description,
        isSaving: false,
        canSave: true,
        error: nil,
        onSave: { true }
    )
}
