//
//  AppLockScreenView.swift
//  whitenoise-mac
//
//  Full-bleed monochrome privacy screen shown over every open White Noise window
//  (main messenger window and Settings window) while App Lock is active (#1327).
//  Reveals no account names, avatars, unread counts, chat titles, or pending routes.
//

import SwiftUI

struct AppLockScreenView: View {
    let controller: AppLockController
    var compact = false
    @Environment(\.locale) private var locale

    var body: some View {
        ZStack {
            WNColor.backgroundPrimary
                .ignoresSafeArea()

            VStack(spacing: compact ? 16 : 20) {
                Image(systemName: "lock.fill")
                    .font(.system(size: compact ? 24 : 28, weight: .semibold))
                    .foregroundStyle(WNColor.textPrimary)
                    .frame(width: compact ? 52 : 60, height: compact ? 52 : 60)
                    .background(WNColor.fillSecondary, in: Circle())
                    .accessibilityHidden(true)

                VStack(spacing: 6) {
                    Text(L10n.string("White Noise is locked", locale: locale))
                        .font(compact ? Font.headline : Font.title2.weight(.semibold))
                        .foregroundStyle(WNColor.textPrimary)
                        .multilineTextAlignment(.center)

                    Text(
                        L10n.string(
                            "Authenticate with Touch ID or your Mac password to view your messages and settings.",
                            locale: locale
                        )
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
                }

                Button {
                    Task { await controller.unlock() }
                } label: {
                    HStack(spacing: 8) {
                        if controller.isAuthenticating {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(
                            controller.isAuthenticating
                                ? L10n.string("Unlocking…", locale: locale)
                                : L10n.string("Unlock", locale: locale)
                        )
                    }
                    .frame(minWidth: 112)
                }
                .buttonStyle(.borderedProminent)
                .tint(WNColor.fillPrimary)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(controller.isAuthenticating)
                .accessibilityIdentifier("appLock.unlockButton")

                if let error = controller.unlockError {
                    Text(verbatim: error)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 340)
                        .accessibilityIdentifier("appLock.error")
                }
            }
            .padding(compact ? 24 : 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appLock.screen")
    }
}

#Preview("Main window locked") {
    AppLockScreenView(
        controller: .makeUnlockedPreview(isEnabled: true, isLocked: true)
    )
    .frame(width: 940, height: 620)
}

#Preview("Settings window locked with error") {
    AppLockScreenView(
        controller: .makeUnlockedPreview(
            isEnabled: true,
            isLocked: true,
            unlockError: "Authentication was canceled."
        ),
        compact: true
    )
    .frame(width: 680, height: 520)
}
