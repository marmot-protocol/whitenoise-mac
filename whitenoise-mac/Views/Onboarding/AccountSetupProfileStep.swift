import MarmotKit
import SwiftUI
import UniformTypeIdentifiers

/// The profile step's screen: `whitenoise-ios`'s `IdentityProfileSetupView` in its account-setup
/// mode, laid out as the Sign Up pane is. While MarmotKit lets the profile be edited it *is* that
/// pane — the photo over its pill where the mark would be, the privacy card, Name and
/// About, and the button that publishes them — under the step's progress and heading, with Not
/// Now under Save when the step is optional. Otherwise it explains why the
/// profile could not be loaded and offers a retry.
///
/// The photo is picked from a file and cropped in the same editor Settings → Profile uses, then
/// held here as the cropped JPEG until Save uploads it. Nothing is uploaded or published before
/// Save is pressed.
struct AccountSetupProfileStep: View {
    @Environment(\.locale) private var locale
    let model: OnboardingCoordinator
    @State private var displayName = ""
    @State private var about = ""
    @State private var avatar: SignUpProfileImage?
    @State private var isFileImporterPresented = false
    @State private var cropModel: AvatarCropViewModel?
    @State private var photoError: String?
    @State private var active: String?
    @State private var hasPrefilled = false
    /// The form as it opened, so leaving asks first only when something was changed since.
    @State private var initialDisplayName = ""
    @State private var initialAbout = ""
    /// The confirmation on screen, if any: leaving, or skipping, with edits that would be lost.
    @State private var pendingConfirmation: PendingConfirmation?
    /// About is multi-line, so Return is held back from Save while it has focus.
    @State private var isAboutFocused = false

    init(model: OnboardingCoordinator, avatar: SignUpProfileImage? = nil, photoError: String? = nil) {
        self.model = model
        _avatar = State(initialValue: avatar)
        _photoError = State(initialValue: photoError)
    }

    private var plan: AccountSetupProfilePlan {
        AccountSetupProfilePlan(snapshot: model.settledSnapshot)
    }

    private var isEnabled: Bool { !model.isBusy && active == nil }

    private var hasSomethingToSave: Bool {
        AccountSetupProfilePlan.metadata(
            displayName: displayName,
            about: about,
            pictureURL: avatar.map { _ in "staged" },
            existing: plan.profile
        ) != nil
    }

    /// Whether leaving would drop something typed or picked here. Nothing leaves this screen
    /// unpublished but the form, so a screen without one has nothing to lose.
    private var hasUnsavedEdits: Bool {
        plan.canEdit && (displayName != initialDisplayName || about != initialAbout || avatar != nil)
    }

    var body: some View {
        let plan = plan

        AccountSetupStepLayout {
            if plan.canEdit {
                VStack(spacing: AccountSetupProfileAvatar.headingSpacing) {
                    AccountSetupStepTitle(step: .profile, headingKey: plan.headingKey)
                    AccountSetupProfileAvatar(
                        avatar: avatar,
                        displayName: displayName,
                        isEnabled: isEnabled,
                        choosePhoto: {
                            photoError = nil
                            isFileImporterPresented = true
                        },
                        removePhoto: { avatar = nil }
                    )
                }
            } else {
                AccountSetupStepTitle(step: .profile)
            }
        } content: {
            if plan.canEdit {
                // Only a proposal under review says anything above the form: that its details are
                // not shared yet. A fresh profile is Sign Up's pane, which needs no introduction.
                if plan.profile != nil || (model.isBusy && active == nil) {
                    AccountSetupProfileIntro(messageKeys: plan.messageKeys, isLoading: model.isBusy && active == nil)
                }
                AccountSetupProfileForm(
                    displayName: $displayName, about: $about, isEnabled: isEnabled, isAboutFocused: $isAboutFocused
                )
            } else {
                AccountSetupCallout(
                    titleKey: plan.titleKey,
                    symbol: "person.crop.circle",
                    isError: plan.isInterrupted || !model.isBusy,
                    isLoading: model.isBusy && active == nil
                ) {
                    ForEach(plan.messageKeys, id: \.self) { Text(L10n.string($0, locale: locale)) }
                }
            }

            if let challenge = model.signerAuthChallenge {
                RemoteSignerAuthChallengeCard(
                    challenge: challenge,
                    hasAcknowledged: model.hasAcknowledgedSignerAuth,
                    onAcknowledge: { model.acknowledgeSignerAuthChallenge() },
                    onCancel: { model.cancelSignerAuthChallenge() }
                )
            }

            AccountSetupNoActionLines(step: .profile, snapshot: model.settledSnapshot)
            AccountSetupErrorLine(message: photoError ?? model.error)
        } actions: {
            if plan.canReconnectSigner, plan.primaryAction != .reconnectSigner {
                AccountSetupStepButton(
                    titleKey: "Reconnect Signer",
                    tier: .secondary,
                    model: model,
                    active: $active
                ) {
                    model.beginReconnectSigner(for: .profile)
                }
            }
            switch plan.primaryAction {
            case .save:
                AccountSetupStepButton(
                    titleKey: "Save",
                    model: model,
                    active: $active,
                    isEnabled: hasSomethingToSave,
                    isDefault: !isAboutFocused
                ) {
                    await model.saveProfile(displayName: displayName, about: about, avatar: avatar)
                }
                .accessibilityIdentifier("onboarding.account-setup.save-profile")
            case .retry:
                AccountSetupStepButton(titleKey: "Try Again", model: model, active: $active, isDefault: true) {
                    await model.retry(.profile)
                }
            case .reconnectSigner:
                AccountSetupStepButton(titleKey: "Reconnect Signer", model: model, active: $active, isDefault: true) {
                    model.beginReconnectSigner(for: .profile)
                }
            case nil:
                EmptyView()
            }
            if plan.canSkip {
                // A quiet text button under the full-width Save: on an untouched form Save is
                // disabled, and two bars there read as two inert controls.
                AccountSetupStepButton(titleKey: Self.notNowKey, tier: .plain, model: model, active: $active) {
                    if hasUnsavedEdits {
                        pendingConfirmation = .skip
                    } else {
                        await model.skip(.profile)
                    }
                }
            }
            if plan.canCancelRepair {
                AccountSetupStepButton(
                    titleKey: "Discard Changes",
                    tier: .secondary,
                    model: model,
                    active: $active
                ) { await model.cancelRepair() }
            }
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                cropModel = AvatarCropViewModel(
                    loadData: { try await AvatarImageCropSource.data(fromFileURL: url) },
                    commit: { data in
                        avatar = SignUpProfileImage(
                            attachment: try await AvatarImageCropper.attachment(fromCroppedImageData: data)
                        )
                    }
                )
            case .failure(let error):
                photoError = UserFacingError.message(for: error)
            }
        }
        .avatarCropSheet($cropModel)
        .onAppear(perform: prefill)
        .accountSetupStepBack(.backToSetup(back), isEnabled: !model.isBusy)
        // Toolbar Back, ⌘[ and Escape all ask through `.discard`; Not Now on an edited form skips
        // the step and drops the edits, so it asks through `.skip`. Neither button answers Return,
        // which must not discard; a SwiftUI alert would make one of them the default.
        .noDefaultConfirmation(item: $pendingConfirmation) { pending in
            NoDefaultConfirmationContent(
                title: L10n.string("Discard Changes?", locale: locale),
                message: L10n.string("Your name, photo, and About won’t be saved.", locale: locale),
                choices: [confirmationChoice(for: pending)],
                cancelTitle: L10n.string(pending == .skip ? "Keep Editing" : "Cancel", locale: locale)
            )
        }
        // A question whose answer can no longer be carried out, or that has nothing left to
        // discard, goes away: MarmotKit started work (Back and Not Now are off meanwhile), or the
        // step stopped being skippable.
        .onChange(of: canKeepConfirmation) { _, canKeep in
            if !canKeep { pendingConfirmation = nil }
        }
    }

    private enum PendingConfirmation: Equatable { case discard, skip }

    private static let notNowKey = "Not Now"

    /// Whether the confirmation on screen still asks something that can be answered.
    private var canKeepConfirmation: Bool {
        guard let pendingConfirmation else { return true }
        guard hasUnsavedEdits, !model.isBusy else { return false }
        return pendingConfirmation == .discard || plan.canSkip
    }

    /// The destructive answer to `pending`: discard and go back to the checklist, or discard and
    /// skip the step.
    private func confirmationChoice(for pending: PendingConfirmation) -> NoDefaultConfirmationChoice {
        switch pending {
        case .discard:
            NoDefaultConfirmationChoice(title: L10n.string("Discard", locale: locale)) {
                guard !model.isBusy else { return }
                model.endReview()
            }
        case .skip:
            NoDefaultConfirmationChoice(
                title: L10n.string("Discard and Skip", locale: locale), action: skipDiscardingEdits)
        }
    }

    /// Skips the step after the user agreed to drop the form, spinning Not Now as a direct skip does.
    private func skipDiscardingEdits() {
        guard isEnabled, plan.canSkip else { return }
        active = Self.notNowKey
        Task {
            await model.skip(.profile)
            active = nil
        }
    }

    /// Back to the checklist: straight away from an untouched form, after asking otherwise.
    private func back() {
        if hasUnsavedEdits {
            pendingConfirmation = .discard
        } else {
            model.endReview()
        }
    }

    /// Fills the form from the proposal under review, once, so reopening the screen does not
    /// overwrite what the user has typed since.
    private func prefill() {
        guard !hasPrefilled else { return }
        hasPrefilled = true
        guard let profile = plan.profile else { return }
        displayName = profile.displayName ?? profile.name ?? ""
        about = profile.about ?? ""
        initialDisplayName = displayName
        initialAbout = about
    }
}

/// The profile screen's hero under its heading, where Sign Up has its own: the draft avatar over
/// the pill that changes it, with Remove beside it once there is a photo. See
/// `OnboardingSignUpAvatar`.
struct AccountSetupProfileAvatar: View {
    /// Between the screen's heading and this avatar.
    static let headingSpacing: CGFloat = 16

    @Environment(\.locale) private var locale
    let avatar: SignUpProfileImage?
    let displayName: String
    var isEnabled = true
    let choosePhoto: () -> Void
    let removePhoto: () -> Void

    var body: some View {
        VStack(spacing: OnboardingLayout.signUpAvatarToPickerSpacing) {
            ProfileDraftAvatarView(image: avatar, displayName: displayName, size: OnboardingLayout.signUpAvatarSize)
                .accessibilityHidden(true)

            // Straight to the file panel rather than Sign Up's source menu: this step holds the
            // cropped photo itself until Save, and the web picker can only hand its pick to the
            // sign-up draft or to the signed-in account. The ellipsis says a panel opens first.
            HStack(spacing: 8) {
                Button(action: choosePhoto) {
                    OnboardingActionLabel(
                        title: L10n.string(avatar == nil ? "Add Photo…" : "Change Photo…", locale: locale),
                        isLoading: false, fillsWidth: false)
                }
                .accessibilityIdentifier("onboarding.account-setup.photo")
                if avatar != nil {
                    Button(action: removePhoto) {
                        OnboardingActionLabel(
                            title: L10n.string("Remove Photo", locale: locale), isLoading: false, fillsWidth: false)
                    }
                }
            }
            .onboardingActionTier(.secondary)
            .controlSize(OnboardingLayout.signUpPhotoPillControlSize)
            .disabled(!isEnabled)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A line under the avatar: that the details below are a proposal not yet shared, or — with a
/// spinner — that the step is being checked again.
struct AccountSetupProfileIntro: View {
    @Environment(\.locale) private var locale
    let messageKeys: [String]
    var isLoading = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if isLoading {
                ProgressView().controlSize(.small)
            }
            VStack(spacing: 4) {
                ForEach(messageKeys, id: \.self) { Text(L10n.string($0, locale: locale)) }
            }
        }
        .font(.subheadline)
        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The form itself: Name and About with the privacy card under them, as on the sign-up pane (M-108).
struct AccountSetupProfileForm: View {
    @Environment(\.locale) private var locale
    @Binding var displayName: String
    @Binding var about: String
    var isEnabled = true
    /// Mirrors whether About has keyboard focus, for the screen's Return default.
    var isAboutFocused: Binding<Bool> = .constant(false)
    /// Whether the privacy card starts open. Always closed on screen; previews and the layout
    /// tests open it to check the screen still scrolls to Save.
    var isPrivacyNoteInitiallyExpanded = false
    @FocusState private var aboutHasFocus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: OnboardingLayout.titleToFieldsSpacing) {
            VStack(alignment: .leading, spacing: OnboardingLayout.fieldSpacing) {
                WNInput(
                    label: L10n.string("Name", locale: locale),
                    prompt: L10n.string("Enter your name", locale: locale),
                    text: $displayName,
                    isEnabled: isEnabled,
                    // The step is opened to fill the form, as Sign Up is, so typing starts without
                    // a click.
                    focusOnAppear: true
                )
                .accessibilityIdentifier("onboarding.account-setup.name")

                WNInput(
                    label: L10n.string("About", locale: locale),
                    prompt: L10n.string("Introduce yourself", locale: locale),
                    text: $about,
                    lineLimit: OnboardingLayout.aboutFieldLineLimit,
                    isEnabled: isEnabled
                )
                .focused($aboutHasFocus)
                .accessibilityIdentifier("onboarding.account-setup.about")
            }
            .tint(WNColor.textPrimary)

            ProfilePrivacyNote(isExpanded: isPrivacyNoteInitiallyExpanded)
        }
        .onChange(of: aboutHasFocus) { _, focused in isAboutFocused.wrappedValue = focused }
    }
}

#Preview("Add your profile") {
    let model = OnboardingCoordinator.preview(
        steps: [
            OnboardingStepStateFfi(
                step: .profile, status: .needsInput, findings: [], actions: [.editProfile, .continueWithout],
                checkedAt: nil
            ),
            OnboardingStepStateFfi(step: .follows, status: .pending, findings: [], actions: [], checkedAt: nil),
            OnboardingStepStateFfi(step: .relays, status: .pending, findings: [], actions: [], checkedAt: nil),
        ]
    )
    AccountSetupStepScreen(model: model, step: .profile)
        .frame(width: AccountSetupStepLayoutMetrics.previewSize.width, height: 680)
}

#Preview("Couldn't load profile") {
    let model = OnboardingCoordinator.preview(steps: [
        OnboardingStepStateFfi(
            step: .profile, status: .retryableFailure,
            findings: [.preview(issue: .timedOut, endpoint: "wss://relay.example.com")],
            actions: [.retry, .continueWithout], checkedAt: nil
        )
    ])
    AccountSetupStepScreen(model: model, step: .profile)
        .frame(
            width: AccountSetupStepLayoutMetrics.previewSize.width,
            height: AccountSetupStepLayoutMetrics.previewSize.height
        )
}
