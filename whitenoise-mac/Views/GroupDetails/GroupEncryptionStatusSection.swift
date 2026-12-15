//
//  GroupEncryptionStatusSection.swift
//  whitenoise-mac
//
//  Post-quantum encryption status block shown in both DM Chat Info and Group Info,
//  placed cleanly below the quick-action buttons.
//

import MarmotKit
import SwiftUI

struct GroupEncryptionStatusSection: View {
    let status: PostQuantumPresentation.ChatEncryptionStatus?

    var body: some View {
        if let status {
            Section {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: status.symbolName)
                        .font(.largeTitle)
                        .foregroundStyle(iconColor(for: status))
                        .frame(minWidth: 32, alignment: .center)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(for: status))
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)

                        Text(subtitle(for: status))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("chat-info.encryption-status")
            }
        }
    }

    private func iconColor(for status: PostQuantumPresentation.ChatEncryptionStatus) -> Color {
        switch status {
        case .postQuantum: WNColor.intentionSuccessContent
        case .upgrading: WNColor.intentionInfoContent
        case .standard: .secondary
        }
    }

    private func title(for status: PostQuantumPresentation.ChatEncryptionStatus) -> String {
        switch status {
        case .postQuantum:
            L10n.string("Post-quantum encrypted")
        case .upgrading:
            L10n.string("Upgrading to post-quantum…")
        case .standard:
            L10n.string("Standard encryption")
        }
    }

    private func subtitle(for status: PostQuantumPresentation.ChatEncryptionStatus) -> String {
        switch status {
        case .postQuantum(let upgraded):
            upgraded
                ? L10n.string("Upgraded to post-quantum encryption.")
                : L10n.string("Protected with post-quantum encryption.")
        case .upgrading:
            L10n.string("Waiting for the updated chat to arrive.")
        case .standard:
            L10n.string("Not yet upgraded to post-quantum. Upgrades automatically once everyone updates.")
        }
    }
}

#Preview("Encryption Statuses") {
    Form {
        GroupEncryptionStatusSection(status: .postQuantum(upgraded: false))
        GroupEncryptionStatusSection(status: .postQuantum(upgraded: true))
        GroupEncryptionStatusSection(status: .upgrading)
        GroupEncryptionStatusSection(status: .standard)
    }
    .formStyle(.grouped)
    .frame(width: 340, height: 420)
}
