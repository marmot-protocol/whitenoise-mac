//
//  AccountSetupSignerApproval.swift
//  whitenoise-mac
//

import SwiftUI

/// Keep the underlying step and its draft alive while the signer owns the visible actions.
struct AccountSetupSignerApproval: View {
    let model: OnboardingCoordinator
    let challenge: RemoteSignerAuthChallenge

    var body: some View {
        AccountSetupStepLayout {
            SignerApprovalPrompt(challenge: challenge, hasAcknowledged: model.hasAcknowledgedSignerAuth)
        } content: {
            EmptyView()
        } actions: {
            AccountSetupSignerActions(model: model, challenge: challenge)
        }
        .environment(\.accountSetupStepProgress, nil)
    }
}

struct AccountSetupSignerActions: View {
    let model: OnboardingCoordinator
    let challenge: RemoteSignerAuthChallenge

    var body: some View {
        if !model.hasAcknowledgedSignerAuth {
            SignerApprovalButtons(
                challenge: challenge,
                onAcknowledge: model.acknowledgeSignerAuthChallenge,
                onCancel: model.cancelSignerAuthChallenge
            )
            .id(challenge.requestId)
        }
    }
}

#Preview("Setup approval") {
    if let challenge = RemoteSignerAuthChallenge(requestId: "preview", rawURL: "https://signer.example.com/approve") {
        AccountSetupSignerApproval(model: .preview(steps: []), challenge: challenge)
            .onboardingPaneControls()
    }
}
