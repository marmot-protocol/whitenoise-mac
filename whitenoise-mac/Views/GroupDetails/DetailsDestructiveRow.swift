//
//  DetailsDestructiveRow.swift
//  whitenoise-mac
//
//  A full-width red row at the foot of group info: Leave, Remove From This Device.
//

import SwiftUI

/// A terminal destructive action drawn as a native grouped-form row with `.destructive` role
/// semantics (C04, S07, #1042).
struct DetailsDestructiveRow: View {
    let title: String
    let systemImage: String
    var isInProgress = false
    /// What this one row does or why it is unavailable, drawn under its title. Several red rows
    /// share the terminal section, so a combined footer could not say which row it explains.
    var caption: String? = nil
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .foregroundStyle(WNColor.backgroundContentDestructive)
                        if let caption {
                            Text(caption)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } icon: {
                    Image(systemName: systemImage)
                        .foregroundStyle(WNColor.backgroundContentDestructive)
                }
                Spacer(minLength: 0)
                if isInProgress {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    Form {
        Section {
            DetailsDestructiveRow(title: "Leave Group", systemImage: "rectangle.portrait.and.arrow.right") {}
            DetailsDestructiveRow(
                title: "Leaving…", systemImage: "rectangle.portrait.and.arrow.right", isInProgress: true
            ) {}
            DetailsDestructiveRow(
                title: "Delete Local Group", systemImage: "trash",
                caption: "Removes this group from this device only. Other members aren’t affected."
            ) {}
        }
    }
    .formStyle(.grouped)
    .frame(width: 420, height: 200)
}
