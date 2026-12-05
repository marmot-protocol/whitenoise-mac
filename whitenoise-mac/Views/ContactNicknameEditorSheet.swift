//
//  ContactNicknameEditorSheet.swift
//  whitenoise-mac
//
//  Set / Edit / Remove a contact's private nickname: the iOS client's nickname prompt, drawn as a
//  sheet in the app's own controls instead of a system alert.
//

import SwiftUI

/// The nickname prompt: one titled field, the privacy promise under it in a notice card, and Save.
///
/// The copy is iOS's `ContactNicknameRow` alert word for word. The field sits directly on the
/// sheet's surface with its title above it — no grouped-form box — and the promise is a neutral
/// `WNCallout`; the footer is the `.wnSecondaryButtonStyle()` / `.wnPrimaryButtonStyle()` pair
/// every small sheet here wears.
///
/// It owns its own draft and reports a decision through `onSave`, so it never reads the workspace.
struct ContactNicknameEditorSheet: View {
    /// What the contact calls themselves, kept visible so a private label is never mistaken for it.
    let publishedName: String?
    /// The nickname to store, or nil to remove it.
    let onSave: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    /// The nickname in force when the sheet opened, or nil when there is none. Held as state, not
    /// re-read from the caller: Save writes the store while the sheet is still animating out, and
    /// a live value would flip the closing sheet to Edit, with a Remove button, for a frame.
    @State private var currentNickname: String?
    @State private var draft: String

    init(currentNickname: String?, publishedName: String?, onSave: @escaping (String?) -> Void) {
        self.publishedName = publishedName
        self.onSave = onSave
        _currentNickname = State(initialValue: currentNickname)
        _draft = State(initialValue: currentNickname ?? "")
    }

    private var canSave: Bool {
        Self.canSave(draft: draft, currentNickname: currentNickname)
    }

    /// What Save hands `onSave`: the draft as it would be stored, or nil to remove the nickname.
    /// An emptied field is the remove gesture, the same rule the alert this replaced followed.
    static func nicknameToStore(draft: String) -> String? {
        ContactNicknames.sanitized(draft)
    }

    /// Save is offered only when it would store something different — compared as stored, so
    /// padding a name with spaces is not an edit, and emptying a nickname is.
    static func canSave(draft: String, currentNickname: String?) -> Bool {
        nicknameToStore(draft: draft) != ContactNicknames.sanitized(currentNickname)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.string(currentNickname == nil ? "Set Nickname" : "Edit Nickname"))
                    .font(.headline)

                ContactNicknameEditorField(
                    draft: $draft,
                    prompt: publishedName ?? L10n.string("Nickname"),
                    publishedName: currentNickname == nil ? nil : publishedName,
                    onSubmit: save
                )

                // The privacy promise in the app's neutral notice card, as Settings shows its notes.
                WNCallout(
                    message: L10n.string("Only you see this on this device. Clearing it restores their profile name."),
                    systemImage: "lock.fill"
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 8)

            ContactNicknameEditorFooter(
                canSave: canSave,
                canRemove: currentNickname != nil,
                onRemove: { finish(with: nil) },
                onCancel: { dismiss() },
                onSave: save
            )
        }
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
        // Opening the sheet does not focus the field (M-31): the person clicks into it.
        .opensWithoutFieldFocus()
    }

    private func save() {
        guard canSave else { return }
        finish(with: Self.nicknameToStore(draft: draft))
    }

    private func finish(with nickname: String?) {
        dismiss()
        onSave(nickname)
    }
}

/// The nickname field on the sheet's own surface: its title above it, the app's rounded field
/// (`wnRoundedField`, M-142) with leading text, and the published name under it when a nickname
/// is hiding it. The title repeats `WNInput`'s label (font, colour and spacing), as
/// `ReportMessageSheet`'s Reason does, so every titled field in a sheet reads the same.
private struct ContactNicknameEditorField: View {
    @Binding var draft: String
    let prompt: String
    /// What the contact calls themselves, shown only while a nickname is in force.
    let publishedName: String?
    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
            Text(L10n.string("Nickname"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WNColor.textPrimary)
                .accessibilityHidden(true)

            TextField(L10n.string("Nickname"), text: $draft, prompt: Text(prompt))
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .wnRoundedField()
                .onSubmit(onSubmit)

            if let publishedName {
                Text(
                    String(
                        format: L10n.string("Name from profile: %@"),
                        PeerDisplayText.templateFragment(publishedName)
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ContactNicknameEditorFooter: View {
    let canSave: Bool
    let canRemove: Bool
    let onRemove: () -> Void
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack {
            // Leading and apart from the Cancel / Save pair, so removing the nickname is never
            // confused with the primary completion button.
            if canRemove {
                Button(L10n.string("Remove"), role: .destructive, action: onRemove)
                    .wnSecondaryButtonStyle()
            }

            Spacer()

            // One minimum for both, so the pair reads as matched capsules.
            Button(role: .cancel, action: onCancel) {
                Text(L10n.string("Cancel")).frame(minWidth: 72)
            }
            .wnSecondaryButtonStyle()
            .keyboardShortcut(.cancelAction)

            Button(action: onSave) {
                Text(L10n.string("Save")).frame(minWidth: 72)
            }
            .wnPrimaryButtonStyle()
            .keyboardShortcut(.defaultAction)
            .disabled(!canSave)
        }
        .wnSheetFooterButtons()
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

#Preview("Set") {
    ContactNicknameEditorSheet(currentNickname: nil, publishedName: "Satoshi", onSave: { _ in })
}

#Preview("Edit") {
    ContactNicknameEditorSheet(currentNickname: "Sats", publishedName: "Satoshi Nakamoto", onSave: { _ in })
}
