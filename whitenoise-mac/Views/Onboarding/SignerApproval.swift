//
//  SignerApproval.swift
//  whitenoise-mac
//

import AppKit
import SwiftUI

/// The host owns navigation and the running command. Approval gets the whole body and footer.
struct SignerApprovalPrompt: View {
    @Environment(\.locale) private var locale
    let challenge: RemoteSignerAuthChallenge
    var hasAcknowledged = false
    private static let instructionKey =
        "Approve the request on %@, then return here and click “I’ve Finished”."

    var body: some View {
        VStack(spacing: OnboardingLayout.heroTitleToSubtitleSpacing) {
            if hasAcknowledged {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("Waiting for your signer to confirm…", locale: locale))
                }
                .font(OnboardingLayout.paneHeadingFont)
                Text(verbatim: challenge.displayHost)
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.string("Signer Approval Required", locale: locale))
                    .font(OnboardingLayout.paneHeadingFont)
                    .accessibilityAddTraits(.isHeader)
                Text(
                    String(
                        format: L10n.string(Self.instructionKey, locale: locale), locale: locale, challenge.displayHost)
                )
                .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: OnboardingLayout.contentWidth)
    }
}

/// Browser approval and acknowledgement each require a deliberate click.
struct SignerApprovalButtons: View {
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    let challenge: RemoteSignerAuthChallenge
    let onAcknowledge: () -> Void
    var onCancel: (() -> Void)?

    private var isRepeatedClick: Bool {
        guard let event = NSApp.currentEvent,
            event.type == .leftMouseDown || event.type == .leftMouseUp
        else { return false }
        return event.clickCount > 1
    }

    var body: some View {
        OnboardingActionButton(title: L10n.string("I’ve Finished", locale: locale), tier: .secondary) {
            guard !isRepeatedClick else { return }
            onAcknowledge()
        }
        .accessibilityIdentifier("remote-signer.complete-auth")

        OnboardingActionButton(title: L10n.string("Open Approval Page", locale: locale)) {
            guard !isRepeatedClick else { return }
            openURL(challenge.url)
        }
        .accessibilityIdentifier("remote-signer.open-auth-url")

        if let onCancel {
            OnboardingActionButton(title: L10n.string("Cancel", locale: locale), tier: .secondary) {
                guard !isRepeatedClick else { return }
                onCancel()
            }
        }
    }
}

#Preview("Signer approval") {
    if let challenge = RemoteSignerAuthChallenge(requestId: "preview", rawURL: "https://signer.example.com/approve") {
        OnboardingScaffold(exit: .back {}, title: "Remote Signer") {
            SignerApprovalPrompt(challenge: challenge)
        } content: {
            EmptyView()
        } actions: {
            SignerApprovalButtons(challenge: challenge, onAcknowledge: {}, onCancel: {})
        }
    }
}
