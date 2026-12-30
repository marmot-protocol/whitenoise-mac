//
//  OnboardingRemoteSignerView.swift
//  whitenoise-mac
//
//  NIP-46 remote-signer sign-in and reconnect flow, inside the shared onboarding card (S08, M-108).
//

import AppKit
import MarmotKit
import SwiftUI

@MainActor
private var isRepeatedSignerClick: Bool {
    guard let event = NSApp.currentEvent,
        event.type == .leftMouseDown || event.type == .leftMouseUp
    else { return false }
    return event.clickCount > 1
}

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
            titleKey: AccountSetupGuide.headingKey(step),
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
    var isSettingsSheet = false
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
                showsWelcomeHero
                    ? "That’s a private key, not a bunker link. Go back to Sign In to use a private key."
                    : "That’s a private key. Paste a bunker link from your signer app.",
                locale: locale
            )
        case .invalid:
            L10n.string("That bunker link isn’t valid. Check it and try again.", locale: locale)
        case .empty, .valid:
            isPreparingSession ? nil : model.entryError
        }
    }

    private var hasIntroduction: Bool {
        switch model.step {
        case .enterLink, .reviewPermissions: true
        case .connecting, .adopting, .failed: false
        }
    }

    var body: some View {
        OnboardingScaffold(
            exit: isSettingsSheet && model.step == .enterLink ? .closeWindow(handleBack) : .back(handleBack),
            isExitEnabled: canStepBack,
            title: L10n.string(titleKey, locale: locale),
            maximumHeroToContentSpacing: hasIntroduction ? OnboardingLayout.accountSetupHeroToContentSpacing : 0
        ) {
            if hasIntroduction {
                introduction()
                    .frame(width: OnboardingLayout.contentWidth)
            }
        } content: {
            content
        } actions: {
            actions
        }
        .background {
            // The Settings sheet's Close circle replaces Back. Keep its existing ⌘[ shortcut.
            if isSettingsSheet && model.step == .enterLink {
                Button(L10n.string("Close", locale: locale), action: handleBack)
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!canStepBack)
                    .focusable(false)
                    .allowsHitTesting(false)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        .onExitCommand {
            guard canStepBack else { return }
            handleBack()
        }
    }

    private var pendingApproval: RemoteSignerAuthChallenge? {
        model.hasAcknowledgedAuth ? nil : model.authChallenge
    }

    @ViewBuilder
    private func introduction() -> some View {
        if case .reviewPermissions = model.step {
            VStack(spacing: 12) {
                VStack(spacing: OnboardingLayout.heroTitleToSubtitleSpacing) {
                    Text(L10n.string("Allow This Signer", locale: locale))
                        .font(OnboardingLayout.paneHeadingFont)
                        .accessibilityAddTraits(.isHeader)
                    Text(
                        L10n.string(
                            "Before granting White Noise access, check that this public key matches the one in your signer app.",
                            locale: locale
                        )
                    )
                    .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)

                if let key = model.reviewedSignerPublicKey {
                    // Allow half an em for the wrap between digits. Copying retains the uninterrupted key.
                    let font = NSFont.preferredFont(forTextStyle: .subheadline)
                    let keyWidth = (key as NSString).size(withAttributes: [.font: font]).width
                    Text(verbatim: key)
                        // Mark the key as nonlinguistic so line wrapping doesn’t add hyphens.
                        .typesettingLanguage(Locale.Language(identifier: "zxx"))
                        .font(.subheadline)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: (keyWidth + font.pointSize) / 2)
                        .textSelection(.enabled)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if showsWelcomeHero {
            OnboardingMarkHero(
                title: L10n.string("White Noise", locale: locale),
                subtitle: L10n.string("Sign in with an NIP-46 bunker link from your signer app.", locale: locale)
            )
        } else {
            VStack(spacing: OnboardingLayout.heroTitleToSubtitleSpacing) {
                if !isSettingsSheet {
                    Text(L10n.string("Reconnect Signer", locale: locale))
                        .font(OnboardingLayout.paneHeadingFont)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(L10n.string("Paste a new bunker link from your signer app.", locale: locale))
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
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
            RemoteSignerPermissionsReviewSection(isPairing: true, permissions: permissions)

        case .connecting:
            if let challenge = pendingApproval {
                SignerApprovalPrompt(challenge: challenge)
            } else {
                VStack(spacing: OnboardingLayout.heroTitleToSubtitleSpacing) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(
                            L10n.string(
                                model.hasAcknowledgedAuth
                                    ? "Waiting for your signer to confirm…" : "Connecting to Signer…",
                                locale: locale
                            )
                        )
                        .font(OnboardingLayout.paneHeadingFont)
                        .accessibilityAddTraits(.isHeader)
                    }
                    if let challenge = model.authChallenge {
                        Text(verbatim: challenge.displayHost)
                            .foregroundStyle(.secondary)
                    } else if !model.hasAcknowledgedAuth {
                        Text(L10n.string("Approve the connection request in your signer app.", locale: locale))
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }

        case .adopting:
            Text(L10n.string("Signer Connected", locale: locale))
                .font(OnboardingLayout.paneHeadingFont)
                .accessibilityAddTraits(.isHeader)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "exclamationmark.circle")
                    .font(.title3)
                    .foregroundStyle(WNCalloutIntent.error.accent)
                    .accessibilityHidden(true)
                Text(message)
                    .foregroundStyle(WNColor.textPrimary.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                WNCalloutIntent.error.background,
                in: .rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous)
            )
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch model.step {
        case .enterLink:
            OnboardingActionButton(
                title: L10n.string(
                    isPreparingSession ? "Checking Link…" : (model.entryError == nil ? "Continue" : "Try Again"),
                    locale: locale
                ),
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
                action: approveReviewedPermissions
            )
            .keyboardShortcut(.defaultAction)
            .disabled(isBusy || isOffline)
            .accessibilityIdentifier("onboarding.bunker-approve")

        case .connecting:
            SignerCancelLayout(reservesApprovalSpace: pendingApproval == nil, spacing: OnboardingLayout.actionSpacing) {
                OnboardingActionButton(title: L10n.string("Cancel", locale: locale), tier: .secondary) {
                    // A second click on the previous action must not cancel the connection.
                    guard !isRepeatedSignerClick else { return }
                    model.cancelInFlightConnection()
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("onboarding.bunker-cancel")
            }

            if let challenge = pendingApproval {
                SignerApprovalButtons(challenge: challenge, onAcknowledge: model.acknowledgeAuthChallenge)
            }

        case .adopting:
            OnboardingActionButton(
                title: L10n.string(showsWelcomeHero ? "Setting Up Profile…" : "Finishing…", locale: locale),
                tier: .primary,
                isLoading: true
            ) {}
            .disabled(true)

        case .failed:
            OnboardingActionButton(
                title: L10n.string("Enter Bunker Link", locale: locale),
                tier: .primary
            ) {
                model.startOver()
            }
            .keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("onboarding.bunker-retry")
        }
    }

    private func approveReviewedPermissions() {
        // Continue and Approve can occupy the same spot. Approval needs a fresh click or key press.
        guard !isRepeatedSignerClick else { return }
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        onApproveAndConnect()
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
    var isPairing = false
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
                        Text(detail(for: group))
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if isPairing { disclosure() }
            }
            .padding(.horizontal, isPairing ? 16 : 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                noteFill,
                in: .rect(cornerRadius: isPairing ? WNInputMetrics.multilineCornerRadius : 10, style: .continuous)
            )

            if !isPairing { disclosure() }
        }
    }

    private func detail(for group: RemoteSignerPermissionGroup) -> String {
        let summary = L10n.string(group.kind.detailKey, locale: locale)
        guard isPairing, group.kind == .messagesAndGroups else { return summary }
        let operations: String
        switch (group.grants.contains("nip44_encrypt"), group.grants.contains("nip44_decrypt")) {
        case (true, true):
            operations = L10n.string("Encrypt and decrypt data at White Noise’s request.", locale: locale)
        case (true, false): operations = L10n.string("Encrypt data at White Noise’s request.", locale: locale)
        case (false, true): operations = L10n.string("Decrypt data at White Noise’s request.", locale: locale)
        case (false, false): return summary
        }
        return group.grants.contains { $0.hasPrefix("sign_event:") } ? summary + "\n" + operations : operations
    }

    private func disclosure() -> some View {
        DisclosureGroup(
            L10n.string(isPairing ? "All permissions" : "Show all permissions", locale: locale),
            isExpanded: $showsDetails
        ) {
            VStack(alignment: .leading, spacing: isPairing ? 4 : 6) {
                Text(
                    String(
                        format: L10n.string("Permission set %lld", locale: locale),
                        locale: locale,
                        Int64(permissions.version)
                    )
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))

                if isPairing {
                    ForEach(permissions.grants.indices, id: \.self) { index in
                        Text(verbatim: permissions.grants[index])
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                } else {
                    ForEach(permissions.grants, id: \.self) { grant in
                        Text(verbatim: grant)
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.top, isPairing ? 8 : 6)
            .padding(.leading, isPairing ? 12 : 0)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .foregroundStyle(Color(nsColor: .labelColor))
        .accessibilityIdentifier("onboarding.bunker-permissions-details")
    }
}

private struct SignerApprovalPrompt: View {
    @Environment(\.locale) private var locale
    let challenge: RemoteSignerAuthChallenge
    var isCompact = false

    var body: some View {
        VStack(spacing: isCompact ? 4 : OnboardingLayout.heroTitleToSubtitleSpacing) {
            Text(L10n.string("Signer Approval Required", locale: locale))
                .font(isCompact ? .headline : OnboardingLayout.paneHeadingFont)
                .accessibilityAddTraits(.isHeader)
            Text(
                String(
                    format: L10n.string(
                        "Approve the request on %@, then return here and click “I’ve Finished”.",
                        locale: locale
                    ),
                    locale: locale,
                    challenge.displayHost
                )
            )
            .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Keep the two incoming actions below the pointer if a challenge arrives mid-click.
/// Measure the one live button at its native size. The empty rows have no controls.
private struct SignerCancelLayout: Layout {
    let reservesApprovalSpace: Bool
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let cancel = subviews.first else { return .zero }
        let size = cancel.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let reserved = reservesApprovalSpace ? 2 * (size.height + spacing) : 0
        return CGSize(width: size.width, height: size.height + reserved)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

/// Each host supplies its own Cancel action above these two browser actions.
private struct SignerApprovalButtons: View {
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    let challenge: RemoteSignerAuthChallenge
    let onAcknowledge: () -> Void
    var spacing = OnboardingLayout.actionSpacing

    var body: some View {
        VStack(spacing: spacing) {
            OnboardingActionButton(title: L10n.string("I’ve Finished", locale: locale), tier: .secondary) {
                guard !isRepeatedSignerClick else { return }
                onAcknowledge()
            }
            .accessibilityIdentifier("remote-signer.complete-auth")

            OnboardingActionButton(title: L10n.string("Open Approval Page", locale: locale)) {
                guard !isRepeatedSignerClick else { return }
                openURL(challenge.url)
            }
            .accessibilityIdentifier("remote-signer.open-auth-url")
        }
    }
}

/// Interactive `https://` `auth_url` challenge card shared by Account Setup and Settings.
struct RemoteSignerAuthChallengeCard: View {
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.wnNoteFill) private var noteFill

    let challenge: RemoteSignerAuthChallenge
    let hasAcknowledged: Bool
    let onAcknowledge: () -> Void
    let onCancel: (() -> Void)?
    var isInlineInSettings = false

    var body: some View {
        if isInlineInSettings {
            inlineApproval()
        } else if hasAcknowledged {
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
            // The compact prompt shares the column with the checklist or an unfinished form.
            let buttonSpacing: CGFloat = 4
            VStack(spacing: 8) {
                SignerApprovalPrompt(challenge: challenge, isCompact: true)
                    .font(.subheadline)
                VStack(spacing: buttonSpacing) {
                    if let onCancel {
                        OnboardingActionButton(title: L10n.string("Cancel", locale: locale), tier: .secondary) {
                            guard !isRepeatedSignerClick else { return }
                            onCancel()
                        }
                    }
                    SignerApprovalButtons(challenge: challenge, onAcknowledge: onAcknowledge, spacing: buttonSpacing)
                }
            }
            .controlSize(.regular)
            .buttonBorderShape(.capsule)
        }
    }

    private func inlineApproval() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("Signer Approval Required", locale: locale))
                    .font(.headline)
                    .foregroundStyle(Color(nsColor: .labelColor))
                Text(
                    String(
                        format: L10n.string(
                            "Your signer asked to open an approval page on %@. Finish approval in your browser, then return here.",
                            locale: locale
                        ),
                        locale: locale,
                        challenge.displayHost
                    )
                )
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

#Preview("Browser Approval") {
    if let challenge = RemoteSignerAuthChallenge(requestId: "preview", rawURL: "https://signer.example.com/approve") {
        OnboardingScaffold(exit: .back {}, title: "Remote Signer", maximumHeroToContentSpacing: 0) {
        } content: {
            SignerApprovalPrompt(challenge: challenge)
        } actions: {
            OnboardingActionButton(title: "Cancel", tier: .secondary) {}
            SignerApprovalButtons(challenge: challenge, onAcknowledge: {})
        }
    }
}

#Preview("Inline Signer Approval") {
    if let challenge = RemoteSignerAuthChallenge(requestId: "preview", rawURL: "https://signer.example.com/approve") {
        RemoteSignerAuthChallengeCard(challenge: challenge, hasAcknowledged: false, onAcknowledge: {}, onCancel: {})
            .frame(width: OnboardingLayout.contentWidth)
            .onboardingPaneControls()
            .padding(24)
    }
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
    RemoteSignerPermissionsReviewSection(isPairing: true, permissions: permissions)
        .frame(width: OnboardingLayout.contentWidth)
        .padding(24)
}
