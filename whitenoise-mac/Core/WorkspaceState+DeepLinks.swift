//
//  WorkspaceState+DeepLinks.swift
//  whitenoise-mac
//
//  OS-level marmot:// deep-link entry, delivered through SwiftUI `.onOpenURL`
//  (kAEGetURL). Registered via CFBundleURLTypes in Config/Info.plist.
//

import Foundation

/// Keep the reminder quiet while entering Chats. Cancelling Add Profile returns to
/// Chats without opening the queued link, so the reminder still belongs there.
struct PendingProfileLink {
    let reference: String
    var isOpening = false
}

@MainActor
extension WorkspaceState {
    /// The `marmot://` scheme is not exclusive to this app and any process can send an
    /// open-URL event, so inbound URLs are untrusted input: only the strict
    /// `marmot://profile/<npub|nprofile>` form is accepted, everything else is dropped
    /// with a status hint. FFI-side `normalizeMemberRef` remains the authoritative parse.
    func handleDeepLinkURL(_ url: URL, onQueued: () -> Void) {
        guard let reference = MarmotProfileLink.profileReference(from: url) else {
            backgroundStatus = L10n.string("This link type is not supported.")
            return
        }

        guard phase == .ready, client != nil else {
            // Cold start: .onOpenURL fires before bootstrap() finishes, and the link may
            // also arrive while signed out. Queue it for the next activateReadyState().
            pendingDeepLink = PendingProfileLink(reference: reference)
            if phase == .onboarding {
                clearBackgroundStatus()
                onQueued()
            }
            return
        }

        appActivationHandler(false)
        Task { await openProfileReferenceFromDeepLink(reference) }
    }

    func flushPendingDeepLinkIfReady() {
        guard phase == .ready, client != nil,
            let reference = pendingDeepLink?.reference
        else {
            // Add Profile may have reopened while Chats was loading.
            pendingDeepLink?.isOpening = false
            return
        }
        pendingDeepLink = nil
        // Queued links came from an earlier untrusted URL event. Handle them once ready,
        // but do not foreground the app later as a delayed side effect.
        Task { await openProfileReferenceFromDeepLink(reference) }
    }

    /// OS-level links are unsolicited. Do not let them interrupt active work; profile links
    /// explicitly tapped inside the app still use the normal `openProfileReference` behavior.
    private func openProfileReferenceFromDeepLink(_ reference: String) async {
        guard !isRecordingVoiceMessage, !isPreparingVoiceRecording else {
            backgroundStatus = L10n.string("Finish the current voice recording before opening this link.")
            return
        }

        guard !(isNewChatComposerVisible && hasInProgressNewChatComposition) else {
            backgroundStatus = L10n.string(
                "Finish or discard the current New Chat draft before opening this link."
            )
            return
        }

        guard !isExportingGroupTranscript, groupTranscriptExportTask == nil else {
            backgroundStatus = L10n.string(
                "Finish exporting the current transcript before opening this link."
            )
            return
        }

        await openProfileReference(reference)
    }
}
