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
    @State private var launchAtLogin = LaunchAtLoginController()

    var body: some View {
        SettingsScaffold(title: L10n.string("Preferences")) {
            // Both switches decide what happens when White Noise opens, so they share the Startup
            // group (M-33); each is explained under its own title rather than in a footer, so the
            // explanation stays with the switch it belongs to.
            SettingsSection(title: L10n.string("Startup")) {
                LaunchAtLoginRow(controller: launchAtLogin)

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
            }

            QuickReactionsSettingsSection()

            if #available(macOS 26.0, *) {
                DictationSettingsSection(preference: .shared, installer: .shared)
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

/// The Launch at Login switch with what Login Items has to say back under its title: the error
/// from the last attempt, or one of the two states where macOS has the final word, as the row's
/// status line, with the approval button in the same row. One row, so no divider separates a
/// warning from the switch it is about.
///
/// The switch sits trailing at the title's height and the words stack leading, because a
/// toggle's own label cannot hold a button that stays clickable apart from the switch.
struct LaunchAtLoginRow: View {
    let controller: LaunchAtLoginController

    var body: some View {
        let title = L10n.string("Launch White Noise at Login")

        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleLabel(
                    title: title,
                    subtitle: L10n.string(
                        "Open the White Noise window automatically when you log in to your Mac."
                    )
                )

                LaunchAtLoginStatusLine(controller: controller)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            WNToggle(
                isOn: Binding(
                    get: { controller.isEnabled },
                    set: { controller.setEnabled($0) }
                )
            ) {
                Text(title)
            }
            .labelsHidden()
        }
    }
}

/// The Launch at Login row's status line, empty while Login Items has nothing to report.
struct LaunchAtLoginStatusLine: View {
    let controller: LaunchAtLoginController

    var body: some View {
        if let error = controller.errorMessage {
            SettingsErrorView(error: error)
        }

        switch controller.status {
        case .requiresApproval:
            SettingsStatusNote(
                text: L10n.string("White Noise needs approval in Login Items before it can open at login."),
                intention: .warning
            )

            Button(L10n.string("Open Login Items Settings")) {
                controller.openSystemSettings()
            }
            .wnSecondaryButtonStyle()

        case .notFound:
            SettingsStatusNote(
                text: L10n.string("macOS could not find White Noise's login item."),
                intention: .warning
            )

        case .notRegistered, .enabled:
            EmptyView()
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
                        ChatEmojiPicker(disabledEmoji: unavailableReplacementEmoji(for: index)) { replacement in
                            guard workspace.replaceQuickReaction(at: index, with: replacement) else { return }
                            quickReactionBeingReplaced = nil
                        }
                    }
                }

                Spacer(minLength: 0)
            }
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
        .buttonStyle(QuickReactionSlotButtonStyle())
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

/// A slot drawn as a neutral circular control on the grouped card (C15), like the quick-reaction
/// strip in chat: a hairline so it does not dissolve into the card's own gray, and the fill steps
/// for hover and press that a plain button drops.
private struct QuickReactionSlotButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        QuickReactionSlotChrome(configuration: configuration)
    }
}

private struct QuickReactionSlotChrome: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false

    private var fill: Color {
        if configuration.isPressed { return WNColor.fillSecondaryActive }
        return isHovered ? WNColor.fillSecondaryHover : WNColor.fillSecondary
    }

    var body: some View {
        let shape = Circle()
        configuration.label
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(WNColor.borderTertiary, lineWidth: 1))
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
