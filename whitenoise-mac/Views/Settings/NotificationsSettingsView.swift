//
//  NotificationsSettingsView.swift
//  whitenoise-mac
//
//  The Notifications page: whether White Noise may post an alert, how it gets woken up
//  to post one, and how much of the message that alert is allowed to repeat.
//
//  Three decisions, three groups, in the order they depend on each other — permission
//  first, because nothing below it can happen without it. Each control carries its own
//  explanation rather than one paragraph explaining the page, so a reader can stop at the
//  toggle they came for.
//

import AppKit
import SwiftUI

struct NotificationsSettingsView: View {
    @Environment(WorkspaceState.self) private var workspace

    var body: some View {
        // No purpose header: those are for Relays, Profile Keys and Developer Tools only (M-33).
        // While the permission card is up it carries the "allow notifications, then try again"
        // guidance as its own explanation, so the page's bottom error group leaves it out.
        SettingsScaffold(
            title: L10n.string("Notifications"),
            inlineError: workspace.notificationAuthorizationStatus.canPostNotifications
                ? nil : WorkspaceState.notificationPermissionGuidance
        ) {
            // First, and only while there is something to ask for. Every control below it is
            // inert without the permission, so a reader who lands here with notifications off
            // meets the one button that changes that before the switches it would enable.
            NotificationPermissionSection()

            // No footer: the switch names itself, and the background check carries the one
            // explanation the group needs, under its own switch (M-33).
            SettingsSection {
                // Shows the saved preference even while the permission is missing, like the
                // background check below: the banner above says why it cannot deliver, and the disabled
                // switch should not claim the preference itself is off.
                WNToggle(
                    isOn: Binding(
                        get: { workspace.notificationSettings.localNotificationsEnabled },
                        set: { enabled in
                            Task { await workspace.setLocalNotificationsEnabled(enabled) }
                        }
                    )
                ) {
                    SettingsToggleLabel(title: L10n.string("Local notifications"))
                }
                // The permission is the switch's precondition, not a consequence of flipping it:
                // with notifications off at the system level this row can promise nothing, so the
                // group above — the only thing that can change that — is the live control on the
                // page. Only the switches are disabled; see `NotificationsSettingsView` for why the
                // section around it never is.
                .disabled(
                    workspace.activeAccount == nil
                        || workspace.isSavingNotifications
                        || !workspace.notificationAuthorizationStatus.canPostNotifications
                )

                NativePushRow()
            }

            NotificationPreviewSection()
        }
        // Footers and the preview example stay selectable under the app-wide
        // `.textSelection(.enabled)` in `ContentView`, so `.disabled` goes on each control and
        // never on a section. A section's enabled state flips while the page loads and whenever
        // the app reactivates; a click on selectable text inside it at that moment leaves AppKit's
        // text-selection mouse tracking spinning forever on the main thread.
        .task {
            await workspace.refreshNotificationPermissionState()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.didBecomeActiveNotification
            )
        ) { _ in
            // Notification permission can be changed outside White Noise. Treat the system as
            // the source of truth whenever the app returns from System Settings, so the pane
            // stops asking for a permission the user has already granted.
            Task { await workspace.refreshNotificationPermissionState() }
        }
    }
}

/// The one action that can change the notification permission, and nothing when there isn't one.
///
/// Not-determined and denied ask for different things — one asks White Noise for the permission,
/// the other sends the reader to System Settings — and each says why in its own voice, in the
/// row's subtitle beside its button: an invitation in the first case, the current state in the
/// second.
/// Once permission is settled this draws nothing, because a granted permission is not a setting.
struct NotificationPermissionSection: View {
    @Environment(WorkspaceState.self) private var workspace
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?

    /// The "allow notifications, then try again" guidance, once asking has failed or been refused.
    /// It replaces the row's subtitle while it stands, in red, rather than opening a second box at
    /// the bottom of the page (the scaffold skips it there).
    private var guidance: String? {
        let guidance = WorkspaceState.notificationPermissionGuidance
        return settings?.lastError == guidance ? guidance : nil
    }

    var body: some View {
        switch workspace.notificationAuthorizationStatus {
        // One row each: what is true, and the one action that changes it, trailing and text only
        // (M-33).
        case .notDetermined:
            SettingsSection {
                LabeledContent {
                    // The page's primary action while permission is undecided: nothing below
                    // works without it.
                    Button(L10n.string("Allow Notifications")) {
                        Task { await workspace.requestLocalNotificationPermission() }
                    }
                    .wnPrimaryButtonStyle()
                } label: {
                    NotificationPermissionLabel(
                        title: L10n.string("Notifications aren't allowed yet"),
                        subtitle: L10n.string("Allow notifications to use these options."),
                        guidance: guidance
                    )
                }
            }

        case .denied:
            SettingsSection {
                LabeledContent {
                    Button(L10n.string("Open System Settings")) {
                        workspace.openSystemNotificationSettings()
                    }
                    .wnSecondaryButtonStyle()
                } label: {
                    NotificationPermissionLabel(
                        title: L10n.string("Notifications are off"),
                        subtitle: L10n.string("Turn them on in System Settings to use these options."),
                        guidance: guidance
                    )
                }
            }

        case .authorized, .provisional, .ephemeral:
            EmptyView()
        }
    }
}

/// The permission row's words: its state, then either the usual explanation or, once asking has
/// failed, the guidance in the error colour in its place.
struct NotificationPermissionLabel: View {
    let title: String
    let subtitle: String
    let guidance: String?

    var body: some View {
        if let guidance {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .foregroundStyle(WNColor.backgroundContentPrimary)
                Text(guidance)
                    .font(.caption)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            SettingsToggleLabel(title: title, subtitle: subtitle)
        }
    }
}

#Preview("Permission row, with and without guidance") {
    Form {
        NotificationPermissionLabel(
            title: "Notifications are off",
            subtitle: "Turn them on in System Settings to use these options.",
            guidance: nil
        )
        NotificationPermissionLabel(
            title: "Notifications are off",
            subtitle: "Turn them on in System Settings to use these options.",
            guidance: "Open System Settings > Notifications and allow White Noise notifications, then try again."
        )
    }
    .formStyle(.grouped)
    .frame(width: 520)
}

/// The generic wake-up, as the dependent switch under Local notifications (C06, M-33): local
/// notifications decide whether an alert is posted, this decides only whether the Mac is woken to
/// post it. It supplements local notifications rather than replacing them, so while they are off
/// (or notifications are not allowed) it stays visible but disabled, still showing its stored
/// value. A switch aligned with the one above, like every other on/off setting in the window; the
/// shared group and the disabled state say what it depends on.
struct NativePushRow: View {
    @Environment(WorkspaceState.self) private var workspace

    private var isEnabled: Bool {
        workspace.notificationAuthorizationStatus.canPostNotifications
            && workspace.notificationSettings.localNotificationsEnabled
    }

    var body: some View {
        WNToggle(
            isOn: Binding(
                get: { workspace.notificationSettings.nativePushEnabled },
                set: { enabled in
                    Task { await workspace.setNativePushEnabled(enabled) }
                }
            )
        ) {
            SettingsToggleLabel(
                title: L10n.string("Check for messages in the background"),
                subtitle: L10n.string(
                    "Sends a generic wake-up so White Noise can check for new messages. Without it, notifications may wait until White Noise is running. A wake-up contains no message details."
                )
            )
        }
        .disabled(workspace.activeAccount == nil || workspace.isSavingNotifications || !isEnabled)
    }
}

/// How much of a message an alert may repeat, and the alert that choice produces.
///
/// The example is the point of the group: "Sender only" names what is withheld, while
/// `Alice · New message` shows what a person standing behind you would actually read. It is the
/// group's last row, after the choices and divided from them by the form's own separator, as on
/// iOS (`NotificationPreviewRows`); it carries no control, so it cannot be taken for a fourth
/// choice. What the choice means for the message's contents, the privacy statement this page
/// makes, stays under the group as its footer.
struct NotificationPreviewSection: View {
    @Environment(WorkspaceState.self) private var workspace

    var body: some View {
        @Bindable var workspace = workspace

        Section {
            // One labelled row: the grouped form puts "Preview" on the leading side and the radio
            // column, each radio before its text, on the trailing side, like System Settings. The
            // row label names the group, so the section carries no header repeating it.
            NotificationPreviewPicker(selection: $workspace.notificationPreviewMode)
                .disabled(!isEnabled)

            NotificationPreviewExample(text: workspace.notificationPreviewMode.example)
        } footer: {
            NotificationPreviewFooter(mode: workspace.notificationPreviewMode, isEnabled: isEnabled)
        }
    }

    private var isEnabled: Bool {
        workspace.notificationAuthorizationStatus.canPostNotifications
            && workspace.notificationSettings.localNotificationsEnabled
    }
}

/// The three preview modes as one native labelled radio group. The system dims the radios and
/// their labels while the group is disabled, but not the row label, so that label is a
/// `SettingsToggleLabel`, which recedes with the rest of the row.
struct NotificationPreviewPicker: View {
    @Binding var selection: NotificationPreviewMode

    var body: some View {
        Picker(selection: $selection) {
            ForEach(NotificationPreviewMode.allCases) { mode in
                Text(mode.label)
                    .tag(mode)
            }
        } label: {
            SettingsToggleLabel(title: L10n.string("Preview"))
        }
        .pickerStyle(.radioGroup)
        .textSelection(.disabled)
        .tint(WNColor.switchOnTint)
        .accessibilityIdentifier("settings.notifications.preview")
    }
}

/// What the chosen mode means for a message's contents, under the group.
///
/// It recedes while the group is off. It is told so rather than disabled: it is selectable text,
/// and only controls on this page are ever disabled.
struct NotificationPreviewFooter: View {
    let mode: NotificationPreviewMode
    let isEnabled: Bool

    var body: some View {
        Text(mode.detail)
            .font(.caption)
            .foregroundStyle(isEnabled ? WNColor.backgroundContentSecondary : WNColor.backgroundContentTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The notification the chosen mode would post: the group's last row, read-only.
///
/// Always secondary, never dimmed further: it describes the stored choice, which stays worth
/// reading while the permission is missing and the radios above are disabled.
struct NotificationPreviewExample: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "bell.badge")
            .font(.callout)
            .foregroundStyle(WNColor.backgroundContentSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview("Preview group, disabled") {
    Form {
        Section {
            NotificationPreviewPicker(selection: .constant(.senderOnly))
                .disabled(true)
            NotificationPreviewExample(text: NotificationPreviewMode.senderOnly.example)
        } footer: {
            NotificationPreviewFooter(mode: .senderOnly, isEnabled: false)
        }
    }
    .formStyle(.grouped)
    .frame(width: 480)
}

#Preview("Notifications settings") {
    NotificationsSettingsView()
        .environment(WorkspaceState.preview())
        .frame(width: 560, height: 600)
}
