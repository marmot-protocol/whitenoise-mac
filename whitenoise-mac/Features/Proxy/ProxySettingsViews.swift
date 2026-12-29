//
//  ProxySettingsViews.swift
//  whitenoise-mac
//
//  The proxy setting: Off, Tor, or another SOCKS5 proxy. One setting for the whole Mac, edited
//  in a sheet over Welcome before the first connection and on the Proxy page in Settings. Both
//  draw the same groups from `ProxySettingsModel`.
//

import MarmotKit
import SwiftUI

/// The groups both surfaces draw.
struct ProxySettingsSections: View {
    @Environment(\.locale) private var locale
    let model: ProxySettingsModel

    var body: some View {
        if model.loadState == .loading {
            SettingsSection {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
            }
        } else {
            notices
            connectionSection
            if model.draft.kind != .direct {
                addressSection
                loginSection
                checkSection
                SettingsSection(
                    footer: L10n.string(
                        "Links that open in your browser don’t use this proxy, and neither do Apple services.",
                        locale: locale
                    )
                ) {
                    EmptyView()
                }
            }
        }
    }

    @ViewBuilder
    private var notices: some View {
        if let failure = model.saveFailure {
            SettingsSection {
                SettingsStatusNote(
                    text: ProxySettingsPresentation.saveFailureMessage(failure, locale: locale),
                    intention: .failure
                )
            }
        } else if model.loadState == .savedUnreadable {
            SettingsSection {
                SettingsStatusNote(
                    text: L10n.string("Couldn’t read the saved proxy setting. Saving replaces it.", locale: locale),
                    intention: .warning
                )
            }
        } else if model.loadState == .busy {
            SettingsSection {
                SettingsStatusNote(
                    text: L10n.string(
                        "White Noise is busy, so the saved proxy setting couldn’t be read. Close Proxy and open it again in a moment.",
                        locale: locale
                    ),
                    intention: .warning
                )
            }
        }

        if model.routeInUseDiffers, let live = model.live {
            SettingsSection(
                footer: model.hasChanges
                    ? L10n.string("After you save, close and reopen White Noise to use this setting.", locale: locale)
                    : L10n.string("Close and reopen White Noise to use the saved setting.", locale: locale)
            ) {
                SettingsValueRow(
                    title: L10n.string("In Use Now", locale: locale),
                    value: ProxySettingsPresentation.kindTitle(NetworkChoice(status: live).kind, locale: locale)
                )
            }
        }
    }

    private var connectionSection: some View {
        SettingsSection(
            title: L10n.string("Connection", locale: locale),
            footer: ProxySettingsPresentation.kindFooter(model.draft.kind, locale: locale),
            keepsFooterBelowControls: true
        ) {
            Picker(L10n.string("Connection", locale: locale), selection: binding(\.kind, model.setKind)) {
                ForEach([NetworkChoice.Kind.direct, .tor, .socks5], id: \.self) { kind in
                    Text(verbatim: ProxySettingsPresentation.kindTitle(kind, locale: locale)).tag(kind)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .disabled(model.isSaving)
            .accessibilityIdentifier("proxy.kind")
        }
    }

    private var addressSection: some View {
        SettingsSection(
            title: L10n.string("Address", locale: locale),
            footer: L10n.string("The proxy must accept connections from this device.", locale: locale),
            keepsFooterBelowControls: true
        ) {
            TextField(
                L10n.string("Address", locale: locale),
                text: binding(\.endpoint, model.setEndpoint),
                prompt: Text(verbatim: "192.168.1.20:9050")
            )
            .labelsHidden()
            .wnRoundedField()
            .autocorrectionDisabled()
            .disabled(model.isSaving)
            .accessibilityIdentifier("proxy.address")
            if let message = visibleProblem(in: [.invalidAddress]) {
                SettingsStatusNote(text: message, intention: .failure)
            }
        }
    }

    private var loginSection: some View {
        SettingsSection {
            WNToggle(isOn: binding(\.usesLogin, model.setUsesLogin)) {
                SettingsToggleLabel(
                    title: L10n.string("Login", locale: locale),
                    subtitle: ProxySettingsPresentation.loginExplanation(model.draft.kind, locale: locale)
                )
            }
            .disabled(model.isSaving)
            .accessibilityIdentifier("proxy.login")
            if model.draft.usesLogin {
                LabeledContent(L10n.string("Username", locale: locale)) {
                    TextField(
                        L10n.string("Username", locale: locale),
                        text: binding(\.username, model.setUsername),
                        prompt: Text(loginPrompt)
                    )
                    .labelsHidden()
                    .wnRoundedField()
                    .autocorrectionDisabled()
                    // Not `.username`: macOS would offer to keep the login in Passwords.
                    .textContentType(nil)
                    .accessibilityIdentifier("proxy.username")
                }
                .disabled(model.isSaving)
                LabeledContent(L10n.string("Password", locale: locale)) {
                    SecureField(
                        L10n.string("Password", locale: locale),
                        text: binding(\.password, model.setPassword),
                        prompt: Text(loginPrompt)
                    )
                    .labelsHidden()
                    .wnRoundedField()
                    // MDK seals the only copy; macOS mustn't offer to save another.
                    .textContentType(.oneTimeCode)
                    .accessibilityIdentifier("proxy.password")
                }
                .disabled(model.isSaving)
            }
            if let message = visibleProblem(in: [.incompleteLogin, .loginTooLong, .loginHasInvalidCharacters]) {
                SettingsStatusNote(text: message, intention: .failure)
            } else if model.draft.problem == .savedLoginNeedsReentry {
                SettingsFooterText(
                    L10n.string(
                        "To test or change the proxy, enter the username and password again; White Noise can’t show them. To save without a login, turn off Login.",
                        locale: locale
                    )
                )
            }
        }
    }

    private var checkSection: some View {
        SettingsSection(
            footer: ProxySettingsPresentation.checkFooter(model.draft.kind, locale: locale)
        ) {
            HStack(spacing: 8) {
                Button(L10n.string("Test Connection", locale: locale)) {
                    Task {
                        // Announce only while the draft is still the one tested.
                        guard let outcome = await model.check(), model.currentCheck == outcome else { return }
                        let draft = model.draft
                        let message = [
                            ProxySettingsPresentation.checkMessage(outcome, draft: draft, locale: locale),
                            ProxySettingsPresentation.localNetworkHint(outcome, draft: draft, locale: locale),
                        ].compactMap { $0 }.joined(separator: " ")
                        AccessibilityNotification.Announcement(message).post()
                    }
                }
                .wnSecondaryButtonStyle()
                .disabled(!model.canCheck)
                .accessibilityIdentifier("proxy.test")
                if model.isChecking {
                    ProgressView().controlSize(.small)
                }
            }
            if let outcome = model.currentCheck {
                let draft = model.draft
                SettingsStatusNote(
                    text: [
                        ProxySettingsPresentation.checkMessage(outcome, draft: draft, locale: locale),
                        ProxySettingsPresentation.localNetworkHint(outcome, draft: draft, locale: locale),
                    ].compactMap { $0 }.joined(separator: " "),
                    intention: Self.intention(ProxySettingsPresentation.checkTone(outcome, kind: draft.kind))
                )
                .accessibilityIdentifier("proxy.check-result")
            }
        }
    }

    private static func intention(_ tone: ProxySettingsPresentation.Tone) -> SettingsStatusNote.Intention {
        switch tone {
        case .success: .success
        case .warning: .warning
        case .failure: .failure
        }
    }

    /// A saved login stays hidden; its empty fields say it exists.
    private var loginPrompt: String {
        model.hasStoredLogin && model.draft.savedLoginNeedsReentry
            ? L10n.string("Saved", locale: locale)
            : L10n.string("Required", locale: locale)
    }

    private func visibleProblem(in problems: Set<NetworkChoice.Problem>) -> String? {
        guard let problem = model.draft.problem, problems.contains(problem) else { return nil }
        return ProxySettingsPresentation.problemMessage(problem, draft: model.draft, locale: locale)
    }

    /// Edits go through the model, which drops a typed login once its field is hidden.
    private func binding<Value>(
        _ keyPath: KeyPath<NetworkChoice, Value>,
        _ set: @escaping (Value) -> Void
    ) -> Binding<Value> {
        Binding(get: { model.draft[keyPath: keyPath] }, set: set)
    }
}

/// Saving, shared by both surfaces: asks before Off replaces a setting that couldn't be read,
/// and empties the login fields before the surface goes, so macOS never offers to save them.
@MainActor
struct ProxySettingsSaving {
    let model: ProxySettingsModel
    let confirmsDirect: Binding<Bool>
    let onSaved: (NetworkPolicySaveFfi?) -> Void

    func requestSave() {
        if model.savingConnectsDirectlyUnasked {
            confirmsDirect.wrappedValue = true
        } else {
            save()
        }
    }

    func save() {
        Task {
            guard await model.save() else { return }
            onSaved(model.savedResult)
        }
    }
}

extension View {
    /// The "Connect Directly?" question, anchored where Save is.
    func proxyConnectDirectlyConfirmation(isPresented: Binding<Bool>, locale: Locale, save: @escaping () -> Void)
        -> some View
    {
        confirmationDialog(
            L10n.string("Connect Directly?", locale: locale),
            isPresented: isPresented,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Connect Directly", locale: locale), action: save)
            Button(L10n.string("Cancel", locale: locale), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "The saved proxy setting couldn’t be read, so Off is selected. Relays and media servers will see your IP address.",
                    locale: locale
                )
            )
        }
    }
}

/// The proxy setting as a sheet: over Welcome before any profile exists, and over the startup
/// failure screen. Cancel and Save in the footer, as `AddRelaySheet` does.
struct ProxySettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var model: ProxySettingsModel
    @State private var confirmsDirect = false
    let onSaved: (NetworkPolicySaveFfi?) -> Void

    init(model: ProxySettingsModel, onSaved: @escaping (NetworkPolicySaveFfi?) -> Void = { _ in }) {
        _model = State(initialValue: model)
        self.onSaved = onSaved
    }

    private var saving: ProxySettingsSaving {
        ProxySettingsSaving(model: model, confirmsDirect: $confirmsDirect) { result in
            model.forgetTypedLogin()
            onSaved(result)
            dismiss()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // A `.title3` heading in the content, no hairlines (P01).
            HStack {
                Text(L10n.string("Proxy", locale: locale))
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)

            Form {
                ProxySettingsSections(model: model)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(L10n.string("Cancel", locale: locale)) {
                    model.forgetTypedLogin()
                    dismiss()
                }
                .wnSecondaryButtonStyle()
                .keyboardShortcut(.cancelAction)
                .disabled(model.isSaving)
                Button(L10n.string("Save", locale: locale), action: saving.requestSave)
                    .wnPrimaryButtonStyle()
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
                    .accessibilityIdentifier("proxy.save")
                    .proxyConnectDirectlyConfirmation(isPresented: $confirmsDirect, locale: locale, save: saving.save)
            }
            .wnSheetFooterButtons()
            .padding()
        }
        .frame(minWidth: 440, idealWidth: 470, minHeight: 420, idealHeight: 640)
        .opensWithoutFieldFocus()
        .interactiveDismissDisabled(model.isSaving)
        .task { await model.load() }
    }
}

/// Settings → Proxy. Nothing applies until Save, so a half-typed address never becomes the
/// route; Revert brings back what was saved.
struct ProxySettingsPage: View {
    @Environment(\.locale) private var locale
    @State private var model: ProxySettingsModel
    @State private var confirmsDirect = false

    init(model: ProxySettingsModel) {
        _model = State(initialValue: model)
    }

    private var saving: ProxySettingsSaving {
        // Reread what MDK now holds: a saved login shows as "Saved", never as typed text.
        ProxySettingsSaving(model: model, confirmsDirect: $confirmsDirect) { _ in
            Task { await model.load() }
        }
    }

    var body: some View {
        SettingsScaffold(title: L10n.string("Proxy", locale: locale)) {
            ProxySettingsSections(model: model)
            if model.loadState != .loading {
                SettingsSection {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Button(L10n.string("Revert", locale: locale)) { model.revert() }
                            .wnSecondaryButtonStyle()
                            .disabled(!model.hasChanges || model.isSaving)
                        Button(L10n.string("Save", locale: locale), action: saving.requestSave)
                            .wnPrimaryButtonStyle()
                            .keyboardShortcut(.defaultAction)
                            .disabled(!model.canSave)
                            .accessibilityIdentifier("proxy.save")
                            .proxyConnectDirectlyConfirmation(
                                isPresented: $confirmsDirect, locale: locale, save: saving.save)
                    }
                }
            }
        }
        .task { await model.load() }
        .onDisappear { model.forgetTypedLogin() }
    }
}

#if DEBUG
    extension NetworkPolicyCalls {
        /// Answers without MDK, for previews: `saved` is what the root holds.
        static func preview(saved: NetworkStatusFfi? = nil) -> NetworkPolicyCalls {
            NetworkPolicyCalls(
                savedOnRoot: { _ in saved },
                savedOnClient: { _ in saved },
                saveOnRoot: { _, _ in .installed },
                saveOnClient: { _, _ in .installed },
                live: { nil },
                check: { _ in .tor }
            )
        }
    }

    extension ProxySettingsModel {
        static func preview(saved: NetworkStatusFfi? = nil, onWelcome: Bool = false) -> ProxySettingsModel {
            ProxySettingsModel(
                store: NetworkSettingsStore(calls: .preview(saved: saved)),
                keepsDraftUntilWelcomeExit: onWelcome
            ) { .root(path: "/preview") }
        }
    }

    private let previewLANTor = NetworkStatusFfi(
        mode: .required, proxyEndpoint: "192.168.1.20:9050", authenticated: false, torEgress: true)

    #Preview("Sheet — Welcome") {
        ProxySettingsSheet(model: .preview(onWelcome: true))
    }

    #Preview("Page — LAN Tor") {
        ProxySettingsPage(model: .preview(saved: previewLANTor))
            .frame(width: 620, height: 640)
    }
#endif
