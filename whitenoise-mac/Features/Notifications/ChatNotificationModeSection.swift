import MarmotKit
import SwiftUI

/// Chat Info → Notifications: selects MDK's per-chat notification mode (`All Messages` or
/// `Only Direct Mentions`), with native loading, retry, and muted-state feedback.
struct ChatNotificationModeSection: View {
    private struct LoadKey: Equatable {
        let accountId: String
        let groupIdHex: String
    }

    @Environment(\.locale) private var locale
    let model: ChatNotificationSettingsController
    let groupIdHex: String
    let isMuted: Bool
    var isMutatingMute = false

    private var isMutating: Bool {
        isMutatingMute || model.isMutating(groupIdHex: groupIdHex)
    }

    var body: some View {
        Section {
            switch model.loadState(for: groupIdHex) {
            case .idle, .loading:
                LabeledContent(L10n.string("Notifications", locale: locale)) {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(L10n.string("Loading…", locale: locale))
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("group.details.notificationMode.loading")

            case .failed(let message):
                LabeledContent(L10n.string("Notifications", locale: locale)) {
                    Button(L10n.string("Retry", locale: locale)) {
                        Task { await model.load(groupIdHex: groupIdHex, force: true) }
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("group.details.notificationMode.retryLoad")
                }
                Text(message.isEmpty ? L10n.string("Couldn't load notification settings.", locale: locale) : message)
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .loaded(let settings):
                Picker(
                    L10n.string("Notifications", locale: locale),
                    selection: Binding(
                        get: { settings.mode },
                        set: { newMode in
                            guard newMode != settings.mode else { return }
                            Task { await model.setMode(newMode, for: groupIdHex) }
                        }
                    )
                ) {
                    ForEach(ChatNotificationMode.allCases) { mode in
                        Text(L10n.string(mode.titleKey, locale: locale))
                            .tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .disabled(isMutating)
                .accessibilityIdentifier("group.details.notificationMode")

                if isMuted || settings.muted {
                    Text(L10n.string("Muted. This preference applies when notifications resume.", locale: locale))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("group.details.notificationMode.mutedNote")
                }

                if let error = model.mutationError(for: groupIdHex) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button(L10n.string("Retry", locale: locale)) {
                            Task {
                                if let targetMode = model.failedTargetMode(for: groupIdHex) {
                                    await model.setMode(targetMode, for: groupIdHex)
                                } else {
                                    await model.load(groupIdHex: groupIdHex, force: true)
                                }
                            }
                        }
                        .controlSize(.small)
                    }
                    .accessibilityIdentifier("group.details.notificationMode.error")
                }
            }
        }
        .task(id: LoadKey(accountId: model.accountId, groupIdHex: groupIdHex)) {
            await model.load(groupIdHex: groupIdHex)
        }
        .onChange(of: isMuted) { _, _ in
            Task { await model.load(groupIdHex: groupIdHex, force: true) }
        }
    }
}

#Preview("Chat notifications in Chat Info") {
    let controller = ChatNotificationSettingsController(
        accountId: "preview",
        accountRef: "preview",
        runtime: nil
    )
    let _ = controller.record(
        ChatNotificationSettings(groupIdHex: "group", muted: false, mutedUntilMs: nil, mode: .directMentionsOnly)
    )
    Form {
        ChatNotificationModeSection(model: controller, groupIdHex: "group", isMuted: false)
    }
    .formStyle(.grouped)
    .frame(width: 380, height: 160)
}
