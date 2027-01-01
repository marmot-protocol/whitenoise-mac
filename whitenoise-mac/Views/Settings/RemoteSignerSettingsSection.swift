//
//  RemoteSignerSettingsSection.swift
//  whitenoise-mac
//
//  Remote-signer status, permission re-approval, auth challenge, reconnect, and deliberate
//  disconnect inside Settings → Profile Keys (S02, S04, G01).
//

import MarmotKit
import SwiftUI

struct RemoteSignerSettingsSection: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    @Environment(\.locale) private var locale
    @Bindable var model: RemoteSignerSettingsViewModel
    @State private var confirmsDisconnect = false

    var body: some View {
        SettingsSection(
            title: L10n.string("Remote Signer", locale: locale),
            footer: L10n.string(
                "Your signing key stays in your remote signer. Disconnecting removes the remote-signer session from this Mac without erasing your local chats.",
                locale: locale
            )
        ) {
            SettingsValueRow(
                title: L10n.string("Status", locale: locale),
                value: L10n.string(model.status.labelKey, locale: locale)
            )

            if let permissions = model.pendingPermissions {
                VStack(alignment: .leading, spacing: 12) {
                    Text(
                        L10n.string(
                            "White Noise needs updated permissions from your remote signer before signing can continue.",
                            locale: locale
                        )
                    )
                    .font(.subheadline)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .fixedSize(horizontal: false, vertical: true)

                    RemoteSignerPermissionsReviewSection(
                        permissions: permissions, showsDetails: settings?.expandsSignerPermissions == true)

                    Button(L10n.string("Approve Permissions", locale: locale)) {
                        Task { await model.approvePendingPermissions() }
                    }
                    .wnPrimaryButtonStyle()
                    .disabled(model.isBusy)
                }
                .padding(.vertical, 4)
            }

            if let challenge = model.authChallenge {
                RemoteSignerAuthChallengeCard(
                    challenge: challenge,
                    hasAcknowledged: model.hasAcknowledgedAuth,
                    onAcknowledge: { model.acknowledgeAuthChallenge() },
                    onCancel: { model.cancelAuthChallenge() }
                )
                .padding(.vertical, 4)
            }

            HStack(spacing: 8) {
                Button(
                    L10n.string(model.isCheckingConnection ? "Checking…" : "Check Connection", locale: locale)
                ) {
                    Task { await model.checkConnection() }
                }
                .wnSecondaryButtonStyle()
                .disabled(model.isBusy || model.status == .disconnected || model.status == .loggedOut)
                .accessibilityIdentifier("settings.remote-signer.check")

                Button(L10n.string("Reconnect Signer…", locale: locale)) {
                    model.presentReconnectSheet()
                }
                .wnSecondaryButtonStyle()
                .disabled(model.isBusy)
                .accessibilityIdentifier("settings.remote-signer.reconnect")

                Spacer(minLength: 0)

                if model.canDisconnect {
                    Button(
                        L10n.string(model.isDisconnecting ? "Disconnecting…" : "Disconnect…", locale: locale),
                        role: .destructive
                    ) {
                        confirmsDisconnect = true
                    }
                    .wnSecondaryButtonStyle()
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("settings.remote-signer.disconnect")
                }
            }

            if let error = model.error {
                SettingsStatusNote(
                    text: error,
                    intention: .failure,
                    systemImage: "exclamationmark.triangle.fill"
                )
            } else if let statusMessage = model.statusMessage {
                SettingsStatusNote(
                    text: statusMessage,
                    intention: .success,
                    systemImage: "checkmark.circle"
                )
            }
        }
        .task(id: ObjectIdentifier(model)) {
            model.setVisible(true)
            await model.load()
            await model.observeStatus()
        }
        .onDisappear {
            model.setVisible(false)
        }
        .alert(
            L10n.string("Disconnect Remote Signer?", locale: locale),
            isPresented: $confirmsDisconnect
        ) {
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
            Button(L10n.string("Disconnect", locale: locale), role: .destructive) {
                Task { await model.disconnectRemoteSigner() }
            }
        } message: {
            Text(
                L10n.string(
                    "This removes the remote-signer session from this Mac. You won’t be able to send messages or publish updates until you reconnect a signer, and your local chats will stay on this Mac.",
                    locale: locale
                )
            )
        }
        .sheet(isPresented: $model.isReconnectSheetPresented) {
            OnboardingCard {
                RemoteSignerFlowPane(
                    model: model.reconnectModel,
                    titleKey: "Reconnect Signer",
                    showsWelcomeHero: false,
                    isSettingsSheet: true,
                    isExternalBusy: model.isBusy,
                    runtimeProvider: { model.runtime },
                    onExitFlow: { model.dismissReconnectSheet() },
                    onApproveAndConnect: {
                        guard let runtime = model.runtime else { return }
                        model.reconnectModel.approveAndReconnect(
                            accountRef: model.accountRef,
                            runtime: runtime,
                            onCompleted: {
                                Task { await model.handleReconnectCompleted() }
                            }
                        )
                    }
                )
            }
            .presentationSizing(.fitted)
            .interactiveDismissDisabled(model.reconnectModel.isConnectingOrAdopting)
            .environment(\.locale, locale)
        }
    }
}

#Preview("Connected") {
    Form {
        RemoteSignerSettingsSection(model: .preview(status: .connected))
    }
    .formStyle(.grouped)
    .frame(width: 520, height: 320)
}
