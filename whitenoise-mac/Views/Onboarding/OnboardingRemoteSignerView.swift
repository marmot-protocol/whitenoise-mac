//
//  OnboardingRemoteSignerView.swift
//  whitenoise-mac
//
//  NIP-46 remote-signer sign-in and reconnect flow, inside the shared onboarding card (S08, M-108).
//

import MarmotKit
import SwiftUI

/// Pairs a remote signer using a `bunker://` link, reviews and approves MDK's exact permission
/// snapshot, handles `https://` `auth_url` challenges, and adopts the verified account through
/// `beginNip46Onboarding` (falling back to `nip46Login` when checkpoints are unavailable).
struct OnboardingRemoteSignerView: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SessionState.self) private var session

    var addProfile: AddProfileSheetModel?

    var body: some View {
        RemoteSignerFlowPane(
            model: workspace.remoteSignerSignIn,
            titleKey: "Remote Signer",
            showsWelcomeHero: true,
            isExternalBusy: workspace.isAuthenticating,
            isOffline: workspace.isOffline,
            runtimeProvider: { await workspace.clientForAuthentication() },
            onExitFlow: { workspace.cancelRemoteSigner() },
            onApproveAndConnect: {
                let presentationID = addProfile?.presentationID
                workspace.remoteSignerSignIn.approveAndConnect(
                    adopt: { nip46Session in
                        if let addProfile, let presentationID {
                            return await session.completeNip46SignInForAddProfile(
                                addProfile,
                                session: nip46Session,
                                in: workspace,
                                presentationID: presentationID
                            )
                        }
                        return await session.completeNip46SignInFromWindow(
                            session: nip46Session,
                            in: workspace
                        )
                    },
                    onAccountUnlinked: { account in
                        session.deviceUnlinks.present(account)
                    }
                )
            }
        )
    }
}

/// Re-pairs an account's remote signer during interactive Account Setup when MDK advertises
/// `OnboardingActionFfi.reconnectSigner`.
struct OnboardingRemoteSignerReconnectView: View {
    let coordinator: OnboardingCoordinator
    let step: OnboardingStepFfi
    @State private var model = RemoteSignerSignInModel()

    var body: some View {
        RemoteSignerFlowPane(
            model: model,
            titleKey: "Reconnect Signer",
            showsWelcomeHero: false,
            isExternalBusy: coordinator.isBusy,
            runtimeProvider: { coordinator.runtime },
            onExitFlow: {
                model.reset()
                coordinator.cancelReconnectSigner()
            },
            onApproveAndConnect: {
                guard let runtime = coordinator.runtime else { return }
                model.approveAndReconnect(
                    accountRef: coordinator.accountRef,
                    runtime: runtime,
                    onCompleted: {
                        Task { await coordinator.finishReconnectSigner(for: step) }
                    }
                )
            }
        )
    }
}

/// Shared onboarding-card scaffold for both fresh NIP-46 sign-in and account-setup reconnect.
struct RemoteSignerFlowPane: View {
    @Environment(\.locale) private var locale
    @Bindable var model: RemoteSignerSignInModel
    let titleKey: String
    let showsWelcomeHero: Bool
    let isExternalBusy: Bool
    /// Holds Continue and Approve back, but not Back or the link field.
    var isOffline = false
    let runtimeProvider: @MainActor () async -> (any MarmotRuntime)?
    let onExitFlow: () -> Void
    let onApproveAndConnect: () -> Void

    @State private var isPreparingSession = false

    private var isBusy: Bool {
        isExternalBusy || isPreparingSession || model.isConnectingOrAdopting
    }

    private var canStepBack: Bool {
        switch model.step {
        case .adopting: false
        case .enterLink, .reviewPermissions, .connecting, .failed: !isPreparingSession && !isExternalBusy
        }
    }

    private var linkFieldMessage: String? {
        switch model.draft {
        case .privateKeyInstead:
            L10n.string(
                "That’s a private key, not a bunker link. Go back to Sign In to use a private key.",
                locale: locale
            )
        case .invalid:
            L10n.string("That bunker link isn’t valid. Check it and try again.", locale: locale)
        case .empty, .valid:
            model.entryError
        }
    }

    var body: some View {
        OnboardingScaffold(
            exit: .back { handleBack() },
            isExitEnabled: canStepBack,
            title: L10n.string(paneTitleKey, locale: locale),
            maximumHeroToContentSpacing: OnboardingLayout.titledHeroToContentSpacing
        ) {
            hero
        } content: {
            content
        } actions: {
            actions
        }
        .onExitCommand {
            guard canStepBack else { return }
            handleBack()
        }
    }

    private var paneTitleKey: String {
        switch model.step {
        case .reviewPermissions: "Allow This Signer"
        case .enterLink, .connecting, .adopting, .failed: titleKey
        }
    }

    @ViewBuilder
    private var hero: some View {
        switch model.step {
        case .enterLink:
            if showsWelcomeHero {
                OnboardingMarkHero(
                    title: L10n.string("White Noise", locale: locale),
                    subtitle: L10n.string("Sign in with an NIP-46 bunker link from your signer app.", locale: locale)
                )
            } else {
                OnboardingMarkHero(
                    markWidth: OnboardingLayout.accountSetupMarkWidth,
                    title: L10n.string("Reconnect Remote Signer", locale: locale),
                    titleFont: OnboardingLayout.paneHeadingFont,
                    subtitle: L10n.string("Paste a new bunker link from your signer to continue setup.", locale: locale)
                )
            }
        case .reviewPermissions:
            OnboardingMarkHero(
                markWidth: OnboardingLayout.accountSetupMarkWidth,
                title: L10n.string("Allow This Signer", locale: locale),
                titleFont: OnboardingLayout.paneHeadingFont,
                subtitle: L10n.string(
                    "Nothing connects until you approve the permissions White Noise needs from your signer.",
                    locale: locale
                )
            )
        case .connecting, .adopting:
            OnboardingMarkHero(
                markWidth: OnboardingLayout.accountSetupMarkWidth,
                title: L10n.string(
                    model.step == .adopting ? "Setting Up Profile…" : "Connecting to Signer…",
                    locale: locale
                ),
                titleFont: OnboardingLayout.paneHeadingFont,
                subtitle: L10n.string(
                    model.step == .adopting
                        ? "Signer connected. Finishing sign-in on this Mac."
                        : "Approve the connection request in your signer app.",
                    locale: locale
                )
            )
        case .failed:
            OnboardingMarkHero(
                markWidth: OnboardingLayout.accountSetupMarkWidth,
                title: L10n.string("Couldn’t Connect to Signer", locale: locale),
                titleFont: OnboardingLayout.paneHeadingFont,
                subtitle: nil
            )
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .enterLink:
            VStack(alignment: .leading, spacing: WNInputMetrics.labelSpacing) {
                Text(L10n.string("Bunker Link", locale: locale))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .padding(.leading, OnboardingKeyField.textInset)

                OnboardingKeyField(
                    text: $model.bunkerLink,
                    isEnabled: !isBusy,
                    focusOnAppear: true,
                    placeholderKey: "bunker://…",
                    showLabelKey: "Show bunker link",
                    hideLabelKey: "Hide bunker link",
                    accessibilityID: "onboarding.bunker-field",
                    onPasteOverride: { model.pasteFromClipboard() },
                    onClearOverride: { model.clearLink() },
                    onSubmit: submitLink
                )

                OnboardingMessageLine(
                    message: linkFieldMessage,
                    hint: L10n.string("It starts with bunker://.", locale: locale),
                    minimumHeight: OnboardingMessageLine.singleLineReservedHeight
                )
                .padding(.leading, OnboardingKeyField.textInset)
            }

        case .reviewPermissions(let permissions):
            RemoteSignerPermissionsReviewSection(permissions: permissions)

        case .connecting, .adopting:
            VStack(spacing: 16) {
                if let challenge = model.authChallenge {
                    RemoteSignerAuthChallengeCard(
                        challenge: challenge,
                        hasAcknowledged: model.hasAcknowledgedAuth,
                        onAcknowledge: { model.acknowledgeAuthChallenge() },
                        onCancel: nil
                    )
                } else {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text(
                            L10n.string(
                                model.step == .adopting
                                    ? "Preparing your profile…"
                                    : "Waiting for your signer to respond…",
                                locale: locale
                            )
                        )
                        .font(.subheadline)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(WNColor.fillSecondary, in: .rect(cornerRadius: 10, style: .continuous))
                }
            }

        case .failed(let message):
            AccountSetupCallout(
                titleKey: "Connection Failed",
                symbol: "exclamationmark.circle",
                isError: true
            ) {
                Text(message)
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch model.step {
        case .enterLink:
            OnboardingActionButton(
                title: L10n.string(isPreparingSession ? "Checking Link…" : "Continue", locale: locale),
                tier: .primary,
                isLoading: isPreparingSession,
                action: submitLink
            )
            .keyboardShortcut(.defaultAction)
            .disabled(!isPreparingSession && (!model.draft.isSubmittable || isBusy || isOffline))
            .accessibilityIdentifier("onboarding.bunker-continue")

        case .reviewPermissions:
            OnboardingActionButton(
                title: L10n.string("Approve and Connect", locale: locale),
                tier: .primary,
                action: onApproveAndConnect
            )
            .keyboardShortcut(.defaultAction)
            .disabled(isBusy || isOffline)
            .accessibilityIdentifier("onboarding.bunker-approve")

        case .connecting:
            OnboardingActionButton(
                title: L10n.string("Cancel", locale: locale),
                tier: .secondary
            ) {
                model.cancelInFlightConnection()
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("onboarding.bunker-cancel")

        case .adopting:
            OnboardingActionButton(
                title: L10n.string("Setting Up Profile…", locale: locale),
                tier: .primary,
                isLoading: true
            ) {}
            .disabled(true)

        case .failed:
            OnboardingActionButton(
                title: L10n.string("Try Again", locale: locale),
                tier: .primary
            ) {
                model.startOver()
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("onboarding.bunker-retry")
        }
    }

    private func submitLink() {
        guard model.draft.isSubmittable, !isBusy, !isOffline else { return }
        isPreparingSession = true
        Task {
            await model.preparePermissionReview(runtimeProvider: runtimeProvider)
            isPreparingSession = false
        }
    }

    private func handleBack() {
        if !model.stepBack() {
            onExitFlow()
        }
    }
}

/// Monochrome summary of MDK's requested NIP-46 capabilities with a native `DisclosureGroup` (G04)
/// listing every exact grant identifier and the permission set version.
struct RemoteSignerPermissionsReviewSection: View {
    @Environment(\.locale) private var locale
    @Environment(\.wnNoteFill) private var noteFill
    let permissions: Nip46PermissionsFfi
    @State private var showsDetails = false

    private var groups: [RemoteSignerPermissionGroup] {
        RemoteSignerPermissionGroup.groups(for: permissions)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.string(group.kind.titleKey, locale: locale))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(nsColor: .labelColor))
                        Text(L10n.string(group.kind.detailKey, locale: locale))
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(noteFill, in: .rect(cornerRadius: 10, style: .continuous))

            DisclosureGroup(
                L10n.string("Show all permissions", locale: locale),
                isExpanded: $showsDetails
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        String(
                            format: L10n.string("Permission set %lld", locale: locale),
                            locale: locale,
                            Int64(permissions.version)
                        )
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))

                    ForEach(permissions.grants, id: \.self) { grant in
                        Text(verbatim: grant)
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .textSelection(.enabled)
                    }
                }
                .padding(.top, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.subheadline)
            .foregroundStyle(Color(nsColor: .labelColor))
            .accessibilityIdentifier("onboarding.bunker-permissions-details")
        }
    }
}

/// Interactive `https://` `auth_url` challenge card shared across pairing, Account Setup, and Settings.
struct RemoteSignerAuthChallengeCard: View {
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.wnNoteFill) private var noteFill
    @Environment(\.isAccountSetupApproval) private var isAccountSetup

    let challenge: RemoteSignerAuthChallenge
    let hasAcknowledged: Bool
    let onAcknowledge: () -> Void
    let onCancel: (() -> Void)?

    var body: some View {
        if isAccountSetup {
            setupApproval()
        } else {
            inlineApproval()
        }
    }

    private var instructions: String {
        let key =
            isAccountSetup
            ? "Approve the request on %@, then return here and click “I’ve Finished”."
            : "Your signer asked to open an approval page on %@. Finish approval in your browser, then return here."
        return String(format: L10n.string(key, locale: locale), locale: locale, challenge.displayHost)
    }

    @ViewBuilder
    private func setupApproval() -> some View {
        if hasAcknowledged {
            VStack(spacing: OnboardingLayout.actionSpacing) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("Waiting for your signer to confirm…", locale: locale))
                }
                Text(verbatim: challenge.displayHost)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
        } else {
            VStack(spacing: OnboardingLayout.accountSetupHeroToContentSpacing) {
                VStack(spacing: OnboardingLayout.heroTitleToSubtitleSpacing) {
                    Text(L10n.string("Signer Approval Required", locale: locale))
                        .font(OnboardingLayout.paneHeadingFont)
                    Text(instructions)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: OnboardingLayout.actionSpacing) {
                    OnboardingActionButton(title: L10n.string("Open Approval Page", locale: locale)) {
                        openURL(challenge.url)
                    }
                    .accessibilityIdentifier("remote-signer.open-auth-url")

                    OnboardingActionButton(
                        title: L10n.string("I’ve Finished", locale: locale), tier: .secondary, action: onAcknowledge
                    )
                    .accessibilityIdentifier("remote-signer.complete-auth")

                    if let onCancel {
                        OnboardingActionButton(
                            title: L10n.string("Cancel", locale: locale), tier: .secondary, action: onCancel
                        )
                    }
                }
            }
            .multilineTextAlignment(.center)
        }
    }

    private func inlineApproval() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("Signer Approval Required", locale: locale))
                    .font(.headline)
                    .foregroundStyle(Color(nsColor: .labelColor))
                Text(instructions)
                    .font(.subheadline)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if hasAcknowledged {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("Waiting for your signer to confirm…", locale: locale))
                        .font(.subheadline)
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
            } else {
                HStack(spacing: 8) {
                    Button(L10n.string("Open Approval Page", locale: locale)) {
                        openURL(challenge.url)
                    }
                    .wnPrimaryButtonStyle()
                    .accessibilityIdentifier("remote-signer.open-auth-url")

                    Button(L10n.string("I’ve Finished", locale: locale)) {
                        onAcknowledge()
                    }
                    .wnSecondaryButtonStyle()
                    .accessibilityIdentifier("remote-signer.complete-auth")

                    if let onCancel {
                        Button(L10n.string("Cancel", locale: locale)) {
                            onCancel()
                        }
                        .wnSecondaryButtonStyle()
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(noteFill, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

extension EnvironmentValues {
    /// Only the setup checklist and its steps give approval the full action column.
    @Entry var isAccountSetupApproval = false
}

#Preview("Enter Bunker Link") {
    OnboardingCard {
        OnboardingRemoteSignerView()
    }
    .environment(WorkspaceState.preview())
    .environment(SessionState())
    .padding(40)
}

#Preview("Review Permissions") {
    let permissions = Nip46PermissionsFfi(
        version: 2,
        grants: [
            "sign_event:450",
            "sign_event:490",
            "sign_event:30443",
            "sign_event:13",
            "sign_event:22242",
            "sign_event:10002",
            "sign_event:10050",
            "sign_event:5",
            "sign_event:0",
            "sign_event:3",
            "sign_event:10000",
            "sign_event:24242",
            "sign_event:451",
            "sign_event:30078",
            "nip44_encrypt",
            "nip44_decrypt",
        ]
    )
    RemoteSignerPermissionsReviewSection(permissions: permissions)
        .frame(width: OnboardingLayout.contentWidth)
        .padding(24)
}
