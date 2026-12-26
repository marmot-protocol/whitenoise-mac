//
//  PreferencesSettingsView.swift
//  whitenoise-mac
//
//  The Preferences page: how White Noise starts up, how it behaves in chats, and which
//  six reactions the message actions offer.
//

import AppKit
import SwiftUI

/// The small day-to-day choices that are not about how the app looks: startup, and which
/// six emoji the message actions offer. Quick reactions used to sit under Appearance, next
/// to theme and language, where a choice about interaction was hard to find.
struct PreferencesSettingsView: View {
    @Environment(WorkspaceState.self) private var workspace
    @State var launchAtLogin = LaunchAtLoginController()
    /// The signed-in account's translation settings; nil leaves the section out.
    var translationSettings: MessageTranslationSettingsViewModel?

    var body: some View {
        SettingsScaffold(title: L10n.string("Preferences")) {
            // Both switches decide what happens when White Noise opens, so they share the Startup
            // group (M-33); each is explained under its own title rather than in a footer, so the
            // explanation stays with the switch it belongs to.
            SettingsSection(title: L10n.string("Startup")) {
                LaunchAtLoginRow(controller: launchAtLogin)
                    .settingsSearchTarget(.launchAtLogin)

                WNToggle(
                    isOn: Binding(
                        get: { workspace.restoreLastSelectedChat },
                        set: { workspace.setRestoreLastSelectedChat($0) }
                    )
                ) {
                    SettingsToggleLabel(
                        title: L10n.string("Restore last selected chat"),
                        subtitle: L10n.string(
                            "Return to the last conversation selected for this account, both on launch and when you switch accounts."
                        )
                    )
                }
                .settingsSearchTarget(.restoreLastSelectedChat)
            }

            QuickReactionsSettingsSection()

            if let translationSettings {
                MessageTranslationSettingsSection(model: translationSettings)
                    .settingsSearchTarget(.messageTranslation)
            }

            if #available(macOS 26.0, *) {
                DictationSettingsSection(preference: workspace.preferences.dictation, installer: .shared)
            }
        }
        .onAppear {
            launchAtLogin.refresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification
            )
        ) { _ in
            // Login Items can be changed outside White Noise. Treat ServiceManagement as
            // the source of truth whenever the app returns from System Settings.
            launchAtLogin.refresh()
        }
    }
}

/// The Launch at Login switch, with the one state where macOS has the final word — approval in
/// Login Items — as the row's status line and its button in the same row.
///
/// A change Login Items refuses is not a standing condition of the page, so it is reported once,
/// in an alert, when the switch is turned and fails; the switch then shows what Login Items
/// actually reports, which leaves it off after a failed attempt to turn it on.
///
/// The switch sits trailing at the title's height and the words stack leading, because a
/// toggle's own label cannot hold a button that stays clickable apart from the switch.
struct LaunchAtLoginRow: View {
    let controller: LaunchAtLoginController
    @State private var failure: LaunchAtLoginFailure?

    var body: some View {
        let title = L10n.string("Launch White Noise at Login")
        let subtitle = L10n.string("Open the White Noise window automatically when you log in to your Mac.")

        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    setEnabled(!controller.isEnabled)
                } label: {
                    SettingsToggleLabel(title: title, subtitle: subtitle)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .textSelection(.disabled)
                .focusable(false)
                .accessibilityHidden(true)

                LaunchAtLoginStatusLine(controller: controller)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            WNToggle(
                isOn: Binding(
                    get: { controller.isEnabled },
                    set: { setEnabled($0) }
                )
            ) {
                Text(title)
            }
            .labelsHidden()
            .accessibilityHint(Text(subtitle))
        }
        .alert(
            failure?.title ?? "",
            isPresented: Binding(
                get: { failure != nil },
                set: { if !$0 { failure = nil } }
            ),
            presenting: failure
        ) { _ in
            Button(L10n.string("OK")) {}
        } message: { failure in
            Text(failure.message)
        }
    }

    private func setEnabled(_ enabled: Bool) {
        controller.setEnabled(enabled)
        failure = LaunchAtLoginFailure(
            turningOn: enabled,
            errorMessage: controller.errorMessage,
            status: controller.status
        )
    }
}

/// Why the last turn of the Launch at Login switch did not take, or `nil` from `init` when it did.
struct LaunchAtLoginFailure: Equatable {
    let title: String
    let message: String

    /// - Parameters:
    ///   - turningOn: The value the switch was turned to.
    ///   - errorMessage: What ServiceManagement threw, if it threw.
    ///   - status: Login Items' status after the attempt.
    init?(turningOn: Bool, errorMessage: String?, status: LaunchAtLoginStatus) {
        if turningOn {
            title = L10n.string("Couldn’t Turn On Launch at Login")
            if let errorMessage {
                message = errorMessage
            } else if status == .notFound {
                // Registration went through but macOS still has no login item for this copy.
                message = L10n.string("macOS could not find White Noise's login item.")
            } else {
                // Enabled, or waiting for approval in Login Items, which the row itself explains.
                return nil
            }
        } else {
            guard let errorMessage else { return nil }
            title = L10n.string("Couldn’t Turn Off Launch at Login")
            message = errorMessage
        }
    }
}

/// The Launch at Login row's status line, empty unless Login Items is waiting for approval.
struct LaunchAtLoginStatusLine: View {
    let controller: LaunchAtLoginController

    var body: some View {
        if controller.status == .requiresApproval {
            SettingsStatusNote(
                text: L10n.string("White Noise needs approval in Login Items before it can open at login."),
                intention: .warning
            )

            Button(L10n.string("Open Login Items Settings")) {
                controller.openSystemSettings()
            }
            .wnSecondaryButtonStyle()
        }
    }
}

/// Lives in `PreferencesSettingsView`, as its own view so that page stays readable.
///
/// The six reactions as they appear in message actions: one row of six slots, in order. Clicking
/// a slot opens the emoji picker to replace it; its context menu moves it one place left or right.
/// The order is the content, so it is shown as an order rather than as six numbered rows.
struct QuickReactionsSettingsSection: View {
    @Environment(WorkspaceState.self) private var workspace
    @State private var quickReactionBeingReplaced: Int?

    var body: some View {
        SettingsSection(
            title: L10n.string("Quick Reactions"),
            footer: L10n.string(
                "Shown in message actions. Click a reaction to replace it, or Control-click it to move it."
            )
        ) {
            HStack(spacing: 8) {
                ForEach(Array(workspace.quickReactions.enumerated()), id: \.offset) { index, emoji in
                    QuickReactionSlot(
                        emoji: emoji,
                        position: index + 1,
                        canMoveLeft: index > workspace.quickReactions.startIndex,
                        canMoveRight: index < workspace.quickReactions.index(before: workspace.quickReactions.endIndex),
                        onReplace: { quickReactionBeingReplaced = index },
                        onMove: { offset in workspace.moveQuickReaction(at: index, by: offset) }
                    )
                    .popover(isPresented: replacementPopoverBinding(for: index), arrowEdge: .bottom) {
                        ChatEmojiPicker(
                            disabledEmoji: unavailableReplacementEmoji(for: index),
                            defaults: workspace.preferences.defaults
                        ) { replacement in
                            guard workspace.replaceQuickReaction(at: index, with: replacement) else { return }
                            quickReactionBeingReplaced = nil
                        }
                    }
                }

                Spacer(minLength: 0)
            }
            .settingsSearchTarget(.quickReactions)
        } footerActions: {
            // A list action, so it trails in the footer (M-33). It restores at once — no
            // confirmation follows — so no ellipsis; it stays visible and dims at the defaults.
            Button(L10n.string("Restore Defaults")) {
                workspace.restoreDefaultQuickReactions()
            }
            .disabled(workspace.quickReactions == ChatReactionDefaults.quick)
        }
    }

    private func replacementPopoverBinding(for index: Int) -> Binding<Bool> {
        Binding(
            get: { quickReactionBeingReplaced == index },
            set: { isPresented in
                if !isPresented, quickReactionBeingReplaced == index {
                    quickReactionBeingReplaced = nil
                }
            }
        )
    }

    private func unavailableReplacementEmoji(for index: Int) -> Set<String> {
        Set(
            workspace.quickReactions.enumerated().compactMap { offset, emoji in
                offset == index ? nil : emoji
            }
        )
    }
}

/// One quick-reaction slot: the emoji as a button that opens the replacement picker, with moving
/// it one place in its context menu (and as VoiceOver actions).
struct QuickReactionSlot: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    let emoji: String
    /// One-based, as spoken.
    let position: Int
    let canMoveLeft: Bool
    let canMoveRight: Bool
    let onReplace: () -> Void
    /// Called with -1 to move the reaction one place left, 1 to move it one place right.
    let onMove: (Int) -> Void

    var body: some View {
        Button(action: onReplace) {
            Text(emoji)
                .font(.title2)
                // Square, so the slot is a true circle (C15).
                .frame(width: 32, height: 32)
        }
        .buttonStyle(QuickReactionSlotButtonStyle(initialHover: settings?.hoveredReactionPosition == position))
        .contextMenu {
            Button(L10n.string("Move Left")) { onMove(-1) }
                .disabled(!canMoveLeft)
            Button(L10n.string("Move Right")) { onMove(1) }
                .disabled(!canMoveRight)
        }
        .accessibilityLabel(
            String(format: L10n.string("Replace quick reaction %d, currently %@"), position, emoji)
        )
        .accessibilityAction(named: Text(L10n.string("Move earlier"))) {
            if canMoveLeft { onMove(-1) }
        }
        .accessibilityAction(named: Text(L10n.string("Move later"))) {
            if canMoveRight { onMove(1) }
        }
    }
}

/// A slot drawn as a bare emoji at rest (C15), with the circular fill steps for hover and press
/// that a plain button drops. No outline: the emoji is the control, and the circle appears only
/// while the pointer or a press is on it. The circle stays the hit target.
private struct QuickReactionSlotButtonStyle: ButtonStyle {
    let initialHover: Bool
    func makeBody(configuration: Configuration) -> some View {
        QuickReactionSlotChrome(configuration: configuration, isHovered: initialHover)
    }
}

private struct QuickReactionSlotChrome: View {
    let configuration: ButtonStyleConfiguration
    @State var isHovered = false

    private var fill: Color {
        if configuration.isPressed { return WNColor.fillSecondaryActive }
        return isHovered ? WNColor.fillSecondaryHover : .clear
    }

    var body: some View {
        let shape = Circle()
        configuration.label
            .background(fill, in: shape)
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }
}

#Preview("Quick reaction slot") {
    QuickReactionSlot(
        emoji: "👍",
        position: 1,
        canMoveLeft: false,
        canMoveRight: true,
        onReplace: {},
        onMove: { _ in }
    )
    .padding()
}

#Preview("Launch at Login, needs approval") {
    Form {
        Section {
            LaunchAtLoginRow(controller: LaunchAtLoginController(service: PreviewLoginItemService()))
        }
    }
    .formStyle(.grouped)
    .frame(width: 560)
}

/// A login item waiting for approval, for the preview above.
@MainActor
private final class PreviewLoginItemService: LaunchAtLoginServicing {
    var status: LaunchAtLoginStatus { .requiresApproval }
    func register() throws {}
    func unregister() throws {}
    func openSystemSettings() {}
}

#Preview("Preferences settings") {
    PreferencesSettingsView()
        .environment(WorkspaceState.preview())
        .frame(width: 560, height: 640)
}
