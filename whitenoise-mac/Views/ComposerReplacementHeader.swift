//
//  ComposerReplacementHeader.swift
//  whitenoise-mac
//
//  The head of a footer that replaces the composer — a pending invitation, a chat you left, an
//  ended or blocked chat — set at the empty states' sizes (M-186): a large symbol over a title over
//  one line of consequence, centred. Shared byte-identical by `mac-composer` (the ended footers)
//  and `mac-invitations` (the invitation).
//

import SwiftUI

struct ComposerReplacementHeader<Title: View>: View {
    let systemImage: String?
    @ViewBuilder let title: Title
    var detail: String? = nil

    var body: some View {
        VStack(spacing: 6) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: ComposerReplacementHeaderMetrics.symbolSize, weight: .regular))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
            }
            title
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)
            if let detail {
                Text(detail)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: ComposerReplacementHeaderMetrics.maxWidth)
        // No combined element: the invitation's title is a button (the inviter's name opens their
        // profile), and a combined element would swallow it.
    }
}

enum ComposerReplacementHeaderMetrics {
    /// The empty states' symbol size.
    static let symbolSize: CGFloat = 36
    /// A comfortable measure for the one line of consequence.
    static let maxWidth: CGFloat = 420
}

#Preview("Composer replacement header") {
    ComposerReplacementHeader(
        systemImage: "rectangle.portrait.and.arrow.right",
        title: { Text(verbatim: "You left this group") },
        detail: "You can keep reading the history, but new messages can't be sent."
    )
    .padding()
    .frame(width: 520)
}
