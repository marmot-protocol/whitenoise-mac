//
//  AppLockSettingsSection.swift
//  whitenoise-mac
//
//  Settings → Privacy & Security → App Lock section (#1327).
//  Follows G01/S02: dependent relock policy picker stays visible and disabled while off.
//

import SwiftUI

struct AppLockSettingsSection: View {
    let controller: any AppLockPresenting
    @Environment(\.locale) private var locale

    var body: some View {
        SettingsSection(
            title: L10n.string("App Lock", locale: locale),
            description: L10n.string(
                "Lock the White Noise app interface with Touch ID (when available) or your Mac account password. White Noise also locks when your Mac sleeps, locks its screen, or relaunches.",
                locale: locale
            )
        ) {
            WNToggle(
                isOn: Binding(
                    get: { controller.preference.isEnabled },
                    set: { enabled in
                        Task {
                            if enabled {
                                await controller.enableAppLock()
                            } else {
                                await controller.disableAppLock()
                            }
                        }
                    }
                )
            ) {
                SettingsToggleLabel(
                    title: L10n.string("Require authentication to unlock", locale: locale),
                    subtitle: L10n.string(
                        "Uses Touch ID (when available) or your Mac account password to unlock the app interface.",
                        locale: locale
                    )
                )
            }
            .disabled(controller.isTogglingSetting)
            .settingsSearchTarget(.appLock)
            .accessibilityIdentifier("settings.appLock.toggle")

            Picker(
                L10n.string("Lock when switching away", locale: locale),
                selection: Binding(
                    get: { controller.preference.delay },
                    set: { controller.updateDelay($0) }
                )
            ) {
                ForEach(AppLockDelay.allCases) { delay in
                    Text(delay.title(in: locale)).tag(delay)
                }
            }
            .pickerStyle(.menu)
            .disabled(!controller.preference.isEnabled || controller.isTogglingSetting)
            .accessibilityIdentifier("settings.appLock.delay")

            if let error = controller.settingsError {
                SettingsErrorView(error: error)
            }
        } footerActions: {
            Button {
                controller.lockNow()
            } label: {
                Text(L10n.string("Lock Now", locale: locale))
            }
            .disabled(!controller.canLockManually || controller.isTogglingSetting)
            .accessibilityIdentifier("settings.appLock.lockNow")
        }
    }
}

#Preview("App Lock — Off") {
    Form {
        AppLockSettingsSection(controller: AppLockController.makeUnlockedPreview(isEnabled: false))
    }
    .formStyle(.grouped)
    .frame(width: 560, height: 240)
}

#Preview("App Lock — On") {
    Form {
        AppLockSettingsSection(controller: AppLockController.makeUnlockedPreview(isEnabled: true, delay: .fiveMinutes))
    }
    .formStyle(.grouped)
    .frame(width: 560, height: 240)
}

#Preview("App Lock — Error") {
    Form {
        AppLockSettingsSection(
            controller: AppLockController.makeUnlockedPreview(
                isEnabled: false,
                settingsError: "Authentication isn’t available on this Mac."
            )
        )
    }
    .formStyle(.grouped)
    .frame(width: 560, height: 260)
}
