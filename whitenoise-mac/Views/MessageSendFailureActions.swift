//
//  MessageSendFailureActions.swift
//  whitenoise-mac
//
//  The recovery control under a send that did not make it out: run it again.
//

import SwiftUI

/// Retry for an outgoing message that failed, on the footer's line under the bubble, after the red
/// "Not delivered" (M-196): a plain word in ink, not a blue link, so the failure reads as one quiet
/// line with its remedy.
struct MessageSendFailureActions: View {
    let onRetry: () -> Void

    var body: some View {
        Button(L10n.string("Retry"), systemImage: "arrow.clockwise", action: onRetry)
            .buttonStyle(.plain)
            .labelStyle(.titleOnly)
            .font(MessageTypography.footer.weight(.semibold))
            .foregroundStyle(WNColor.textPrimary)
            .pointerStyle(.link)
    }
}

#Preview("Send failure action") {
    MessageSendFailureActions(onRetry: {})
        .padding()
}
