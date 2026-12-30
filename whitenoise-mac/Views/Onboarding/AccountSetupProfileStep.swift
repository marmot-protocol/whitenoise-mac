import MarmotKit
import SwiftUI
import UniformTypeIdentifiers

/// The profile step's screen: `whitenoise-ios`'s `IdentityProfileSetupView` in its account-setup
/// mode, laid out as the Sign Up pane is. While MarmotKit lets the profile be edited it *is* that
/// pane — the photo over its pill where the mark would be, the privacy card, Name and
/// About, and the button that publishes them — under the step's progress and heading, with Not
/// Now above Save when the step is optional. Otherwise it explains why the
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
    @State private var noticeHeight: CGFloat = 0
    @State private var hasPrefilled = false
    /// The form as it opened, so leaving asks first only when something was changed since.
    @State private var initialDisplayName = ""
    @State private var initialAbout = ""
    /// The confirmation on screen, if any: leaving, or skipping, with edits that would be lost.
    @State private var pendingConfirmation: PendingConfirmation?
    /// About is multi-line, so Return is held back from Save while it has focus.
    @State private var isAboutFocused = false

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

    private func profileLayout(_ model: ProfilePresentation) -> some View {
        let plan = model.plan
        let hasEdits = hasUnsavedEdits
        // Discard and Skip on a new draft adds a warning above the form. Let it use the
        // space freed by the old error. A proposal already has an introduction there.
        let holdFormHeight =
            active == Self.savingKey || active == Self.discardingKey
            || (active == Self.skippingKey && (!hasEdits || plan.profile != nil))
        return AccountSetupStepLayout {
            if plan.canEdit {
                VStack(spacing: AccountSetupProfileAvatar.headingSpacing) {
                    AccountSetupStepTitle(step: .profile, headingKey: plan.headingKey)
                    AccountSetupProfileAvatar(
                        avatar: avatar,
                        displayName: displayName,
                        isEnabled: isEnabled,
                        photoError: photoError,
                        choosePhoto: {
                            guard isEnabled else { return }
                            photoError = nil
                            isFileImporterPresented = true
                        },
                        removePhoto: {
                            guard isEnabled else { return }
                            avatar = nil
                            photoError = nil
                        }
                    )
                    .modifier(ProfileActionHeight(holding: holdFormHeight))
                }
            } else {
                AccountSetupStepTitle(step: .profile)
            }
        } content: {
            let introKeys = model.introKeys(hasEdits: hasEdits, locale: locale)
            let intro = AccountSetupProfileIntro(messageKeys: introKeys, isLoading: model.showsProgress)
            if plan.canEdit {
                editableProfile(model, intro: intro, holding: holdFormHeight)
            } else if !introKeys.isEmpty {
                // While skipping, keep the lookup result in the space its notice occupied.
                intro.frame(minHeight: active == Self.skippingKey ? noticeHeight : nil)
            } else if model.isRetrying {
                // A checkpoint can clear the error mid-retry. Reserve the old notice's
                // height so the pressed button stays in place as its spinner runs.
                Color.clear.frame(height: noticeHeight)
            } else if !plan.offersNoAction && !model.isWorking {
                AccountSetupCallout(
                    titleKey: model.noticeTitleKey,
                    symbol: "person.crop.circle", isError: true
                ) {
                    if let error = model.actionError { Text(error) }
                    ForEach(model.noticeKeys(locale: locale), id: \.self) { key in
                        Text(L10n.string(key, locale: locale))
                    }
                }
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    noticeHeight = $0
                }
            }

            AccountSetupNoActionLines(step: .profile, snapshot: model.settledSnapshot)
            AccountSetupErrorLine(message: model.error)
        } actions: {
            if model.showsActions { profileActions(plan) }
        }
    }

    private func editableProfile(
        _ model: ProfilePresentation, intro: AccountSetupProfileIntro, holding: Bool
    ) -> some View {
        let profile = model.plan.profile
        return VStack(alignment: .leading, spacing: OnboardingLayout.accountSetupHeroToContentSpacing) {
            if !intro.messageKeys.isEmpty {
                intro.modifier(ProfileActionHeight(holding: holding))
            }
            VStack(alignment: .leading, spacing: AccountSetupStepLayoutMetrics.sectionSpacing) {
                AccountSetupProfileForm(
                    displayName: $displayName, about: $about, isEnabled: isEnabled,
                    hasPrefilledName: !(profile?.displayName ?? profile?.name ?? "").isEmpty,
                    isAboutFocused: $isAboutFocused
                )
                AccountSetupErrorLine(message: model.formError)
            }
            .modifier(ProfileActionHeight(holding: holding))
        }
    }

    /// Keep the fields and pressed button in place when instructions shorten or a failure
    /// clears. Measure the idle layout only, so a new result can grow or shrink naturally.
    private struct ProfileActionHeight: ViewModifier {
        let holding: Bool
        @State private var idleHeight: CGFloat?

        func body(content: Content) -> some View {
            content
                .onGeometryChange(for: CGFloat?.self) { [holding] proxy in
                    holding ? nil : proxy.size.height
                } action: { height in
                    if let height { idleHeight = height }
                }
                .frame(minHeight: holding ? idleHeight : nil, alignment: .top)
        }
    }

    @ViewBuilder
    private func profileActions(_ plan: AccountSetupProfilePlan) -> some View {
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
        if plan.canSkip {
            // Asking to discard edits is not yet a skip. Keep the form still until consent.
            let isSkipping = active == Self.skippingKey
            OnboardingActionButton(
                title: L10n.string(isSkipping ? Self.skippingKey : "Not Now", locale: locale),
                tier: .secondary, isLoading: isSkipping
            ) {
                guard isEnabled else { return }
                if hasUnsavedEdits {
                    pendingConfirmation = .skip
                } else {
                    skipProfile()
                }
            }
            .disabled(!isEnabled)
        }
        if plan.canCancelRepair {
            profileButton("Discard Changes", working: Self.discardingKey, tier: .secondary) {
                photoError = nil
                await model.cancelRepair()
            }
        }
        switch plan.primaryAction {
        case .save:
            profileButton(
                "Save", working: Self.savingKey,
                isEnabled: hasSomethingToSave,
                isDefault: !isAboutFocused
            ) {
                // A failed save leaves the draft and its separate photo issue in place.
                if await model.saveProfile(displayName: displayName, about: about, avatar: avatar) {
                    photoError = nil
                }
            }
            .accessibilityIdentifier("onboarding.account-setup.save-profile")
        case .retry:
            profileButton("Try Again", working: plan.retryProgressKey, isDefault: true) {
                photoError = nil
                await model.retry(.profile)
            }
            .accessibilityIdentifier("onboarding.account-setup.retry-profile")
        case .reconnectSigner:
            AccountSetupStepButton(titleKey: "Reconnect Signer", model: model, active: $active, isDefault: true) {
                model.beginReconnectSigner(for: .profile)
            }
        case nil:
            EmptyView()
        }
    }

    var body: some View {
        // The draft and the running action belong to this step, so approval can take the
        // entire column without losing either or leaving a second default button behind.
        Group {
            if let challenge = model.signerAuthChallenge {
                OnboardingCardScroll {
                    RemoteSignerAuthChallengeCard(
                        challenge: challenge,
                        hasAcknowledged: model.hasAcknowledgedSignerAuth,
                        onAcknowledge: { model.acknowledgeSignerAuthChallenge() },
                        onCancel: { model.cancelSignerAuthChallenge() }
                    )
                    .frame(width: OnboardingLayout.contentWidth)
                    .padding(.top, OnboardingLayout.cardHeaderToHeroSpacing)
                    .padding(.bottom, OnboardingLayout.cardBottomInset)
                }
            } else {
                profileLayout(ProfilePresentation(coordinator: model, active: active))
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
        .accountSetupStepBack(.backToSetup(back), isEnabled: isEnabled)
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

    /// The shared step button uses its displayed key to identify the running action.
    /// Store the progress key from the moment it starts so label and spinner change together.
    private func profileButton(
        _ title: String, working: String, tier: OnboardingActionTier = .primary,
        isEnabled: Bool = true, isDefault: Bool = false, action: @escaping () async -> Void
    ) -> some View {
        AccountSetupStepButton(
            titleKey: active == working ? working : title,
            tier: tier,
            model: model,
            active: Binding(get: { active }, set: { active = $0 == nil ? nil : working }),
            isEnabled: isEnabled,
            isDefault: isDefault,
            action: action
        )
    }

    /// The coordinator keeps the previous failure until a replacement snapshot arrives.
    /// The last command may have been a skip or even a cancellation on the checklist.
    /// Keep the settled result separate from the command error in that case.
    struct ProfilePresentation {
        let settledSnapshot: OnboardingSnapshotFfi?
        let plan: AccountSetupProfilePlan
        let active: String?
        let isWorking: Bool
        let actionError: String?
        private let isRetryFailure: Bool

        init(coordinator: OnboardingCoordinator, active: String?) {
            settledSnapshot = coordinator.settledSnapshot
            plan = AccountSetupProfilePlan(snapshot: settledSnapshot)
            self.active = active
            isWorking = coordinator.isBusy || active != nil
            let retryError = coordinator.retryError(for: .profile)
            isRetryFailure = retryError != nil
            actionError = retryError ?? coordinator.error
        }

        // Only the editable form keeps its failure's space during submission. An unavailable
        // step still presents the error below its recovery instructions.
        var formError: String? { !isWorking && plan.canEdit ? actionError : nil }
        var error: String? { !isWorking && plan.offersNoAction ? actionError : nil }
        var isRetrying: Bool { active == plan.retryProgressKey }
        var showsProgress: Bool { isWorking && active == nil }

        // A check started after reconnection has no pressed button. The old signer
        // choices have expired, but a retry started here keeps its button and spinner.
        var showsActions: Bool { !showsProgress || !plan.canReconnectSigner || plan.canEdit }

        var noticeTitleKey: String {
            actionError == nil || plan.isInterrupted ? plan.titleKey : "Unable to Continue Profile Setup"
        }

        // Only a failed profile retry supersedes the checkpoint's diagnosis.
        private func contextKey(locale: Locale) -> String? {
            guard let actionError else { return plan.resultKey }
            let context = isRetryFailure ? plan.actionErrorContextKey : plan.resultKey
            guard let context, actionError != L10n.string(plan.profileResultKey, locale: locale),
                actionError != L10n.string(context, locale: locale)
            else { return nil }
            return context
        }

        func noticeKeys(locale: Locale) -> [String] {
            guard let actionError else { return plan.messageKeys }
            var keys: [String] = []
            if let key = contextKey(locale: locale), key != noticeTitleKey { keys.append(key) }
            if let key = plan.reconnectKey {
                keys.append(key)
            } else if plan.primaryAction == .retry,
                actionError == L10n.string("Your signer declined the request.", locale: locale)
                    || actionError == L10n.string("Your signer is unavailable.", locale: locale)
            {
                keys.append("Try again to continue.")
            }
            return keys
        }

        func introKeys(hasEdits: Bool, locale: Locale) -> [String] {
            if showsProgress { return [plan.retryProgressKey] }
            if plan.offersNoAction { return [contextKey(locale: locale)].compactMap { $0 } }
            let isSkipping = active == AccountSetupProfileStep.skippingKey
            if !plan.canEdit && isSkipping { return [plan.resultKey] }
            if isSkipping && hasEdits {
                return ["Your name, photo, and About won’t be saved."]
            }
            guard plan.profile != nil, plan.canEdit else { return [] }
            return isWorking ? ["These changes haven’t been shared yet."] : plan.messageKeys
        }
    }

    private enum PendingConfirmation: Equatable { case discard, skip }

    private static let skippingKey = "Skipping…"
    private static let savingKey = "Saving…"
    private static let discardingKey = "Discarding Changes…"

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
                title: L10n.string("Discard and Skip", locale: locale), action: skipProfile)
        }
    }

    /// Skip directly on an untouched form, or after the user agrees to discard edits.
    private func skipProfile() {
        guard isEnabled, plan.canSkip else { return }
        photoError = nil
        active = Self.skippingKey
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
    var photoError: String?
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
            .onboardingPhotoControl(error: photoError)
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
    var hasPrefilledName = false
    @State private var openedWithName: Bool?
    /// Mirrors whether About has keyboard focus, for the screen's Return default.
    var isAboutFocused: Binding<Bool> = .constant(false)
    /// Whether the privacy card starts open. Always closed on screen; previews and the layout
    /// tests open it to check the screen still scrolls to Save.
    var isPrivacyNoteInitiallyExpanded = false
    @FocusState private var aboutHasFocus: Bool

    var body: some View {
        // A draft restored after signer approval can have a name even without a proposal.
        // Decide once per appearance, before typing can affect the focus policy.
        let startsWithName = openedWithName ?? (hasPrefilledName || !displayName.isEmpty)
        VStack(alignment: .leading, spacing: OnboardingLayout.titleToFieldsSpacing) {
            VStack(alignment: .leading, spacing: OnboardingLayout.fieldSpacing) {
                WNInput(
                    label: L10n.string("Name", locale: locale),
                    prompt: isEnabled ? L10n.string("Enter your name", locale: locale) : "",
                    text: $displayName,
                    isEnabled: isEnabled,
                    focusOnAppear: !startsWithName
                )
                .background {
                    // AppKit can select the first field automatically, even without a focus request.
                    if startsWithName { Color.clear.opensWithoutFieldFocus() }
                }
                .accessibilityIdentifier("onboarding.account-setup.name")

                WNInput(
                    label: L10n.string("About", locale: locale),
                    prompt: isEnabled ? L10n.string("Introduce yourself", locale: locale) : "",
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
        .onAppear { openedWithName = startsWithName }
        .onChange(of: aboutHasFocus) { _, focused in isAboutFocused.wrappedValue = focused }
        .onDisappear { isAboutFocused.wrappedValue = false }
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
