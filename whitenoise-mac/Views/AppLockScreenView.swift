//
//  AppLockScreenView.swift
//  whitenoise-mac
//
//  Full-bleed monochrome privacy screen shown over every open White Noise window
//  (main messenger window and Settings window) while App Lock is active (#1327).
//  Reveals no account names, avatars, unread counts, chat titles, or pending routes.
//

import AppKit
import SwiftUI

struct AppLockScreenView: View {
    let controller: any AppLockPresenting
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

                VStack(spacing: 8) {
                    Text(L10n.string("White Noise is locked", locale: locale))
                        .font(compact ? Font.headline : Font.title2.weight(.semibold))
                        .foregroundStyle(WNColor.textPrimary)
                        .multilineTextAlignment(.center)

                    Text(
                        L10n.string(
                            "Authenticate with Touch ID (when available) or your Mac account password to unlock White Noise.",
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
                .wnPrimaryButtonStyle()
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
            .padding(24)
        }
        .background { AppLockWindowConcealer(lockedTitle: L10n.string("Locked", locale: locale)) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appLock.screen")
    }
}

/// Registers the hosting window as covered while `AppLockScreenView` is mounted (matching
/// `SharedMediaViewerHost`'s `ConversationWindowIdentity.coveredByViewer` contract so incoming
/// messages are never marked read while locked), resigns any lingering native `NSTextView` first
/// responder, and ends attached sheets on that window.
private struct AppLockWindowConcealer: NSViewRepresentable {
    let lockedTitle: String

    func makeNSView(context: Context) -> ConcealerView {
        ConcealerView(lockedTitle: lockedTitle)
    }

    func updateNSView(_ nsView: ConcealerView, context: Context) {
        nsView.lockedTitle = lockedTitle
        nsView.concealIfAttached()
    }

    static func dismantleNSView(_ nsView: ConcealerView, coordinator: ()) {
        nsView.restore()
    }

    final class ConcealerView: NSView {
        var lockedTitle: String
        private weak var concealedWindow: NSWindow?
        private var previousTitle: String?
        private var reassertTask: Task<Void, Never>?

        init(lockedTitle: String) {
            self.lockedTitle = lockedTitle
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow !== concealedWindow {
                restore()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            concealIfAttached()
        }

        func concealIfAttached() {
            if window !== concealedWindow {
                restore()
            }
            guard let window else { return }
            if concealedWindow == nil {
                previousTitle = window.title
            }
            concealedWindow = window
            window.title = lockedTitle
            window.makeFirstResponder(nil)
            for sheet in window.sheets {
                window.endSheet(sheet)
            }
            if ConversationWindowIdentity.matches(window) {
                ConversationWindowIdentity.coveredByViewer.add(window)
                // Re-assert on the next main turn so a sibling viewer dismantling during the same
                // SwiftUI transaction cannot uncover the locked conversation window.
                reassertTask?.cancel()
                reassertTask = Task { @MainActor [weak self, weak window] in
                    guard !Task.isCancelled, let self, let window, self.concealedWindow === window else { return }
                    window.title = self.lockedTitle
                    if ConversationWindowIdentity.matches(window) {
                        ConversationWindowIdentity.coveredByViewer.add(window)
                    }
                }
            }
        }

        func restore() {
            reassertTask?.cancel()
            reassertTask = nil
            if let window = concealedWindow {
                if let previousTitle, window.title == lockedTitle {
                    window.title = previousTitle
                }
                if ConversationWindowIdentity.matches(window) {
                    ConversationWindowIdentity.coveredByViewer.remove(window)
                }
            }
            previousTitle = nil
            concealedWindow = nil
        }
    }
}

#Preview("Main window locked") {
    AppLockScreenView(
        controller: AppLockController.makeUnlockedPreview(isEnabled: true, isLocked: true)
    )
    .frame(width: 940, height: 620)
}

#Preview("Settings window locked with error") {
    AppLockScreenView(
        controller: AppLockController.makeUnlockedPreview(
            isEnabled: true,
            isLocked: true,
            unlockError: "Authentication was canceled."
        ),
        compact: true
    )
    .frame(width: 680, height: 520)
}
