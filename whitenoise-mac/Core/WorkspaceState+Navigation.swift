//
//  WorkspaceState+Navigation.swift
//  whitenoise-mac
//
//  Navigation behavior extracted from WorkspaceState.swift (no behavior change).
//

import AVFoundation
import AppKit
import Combine
import Foundation
import MarmotKit
import Observation
import SwiftUI
import UserNotifications

@MainActor
extension WorkspaceState {
    /// Releases live, conversation-scoped resources whose only stop/cancel UI lives in the
    /// conversation composer or the group-details sheet. Any navigation path that removes
    /// those from the hierarchy (selecting another chat, opening Settings/new-chat, switching
    /// accounts, wiping data) must run this so the microphone can never stay hot with no
    /// visible way to stop it (#311) and a transcript export cannot keep paginating FFI
    /// calls for a conversation the user has left (#316).
    /// Centralizing the teardown keeps the cancellation from being silently omitted on new paths.
    /// It also ends a message multi-selection, which covers an account switch that lands on the
    /// same group id (one group, two of the user's accounts) where `selection` does not change.
    /// Re-selecting the open chat (its sidebar row, or a notification for it) also ends it: like
    /// the closed profile and details panes, that lands the user back on a plain transcript.
    func leaveActiveConversation() {
        if let draftKey = selectedComposerDraftKey {
            retireAdmittedPendingOutgoingMediaMessages(for: draftKey)
            retireAdmittedPendingOutgoingTextMessages(for: draftKey)
        }
        cancelMessageSelection()
        cancelVoiceRecording()
        cancelGroupTranscriptExport()
        pendingMessageNavigation = nil
    }

    func selectChat(_ chat: ChatItem) {
        leaveActiveConversation()
        clearEnteredLoginIdentity()
        // Selecting a chat lands on its transcript. The shell only drops the profile and
        // chat-info panes when `chat.id` changes, so re-selecting the open chat from the sidebar
        // would otherwise leave a sender's profile covering the conversation the user asked for.
        if isGroupDetailsPresented {
            closeGroupDetails()
        } else {
            closeContactDetails()
        }
        selection = .chat(chat.id)
        closeNewChatComposer()
        pruneMessageCache(keeping: chat.id)
        beginTimelineInitialLoadIfNeeded(groupIdHex: chat.id)
    }

    func showNewChat() {
        leaveActiveConversation()
        isNewChatComposerVisible = true
        lastError = nil
        resetNewChatComposer()
    }

    func closeNewChatComposer() {
        isNewChatComposerVisible = false
        resetNewChatComposer()
    }

    func composeShowChooseMembers() {
        composePane = .chooseMembers
        lastError = nil
        clearComposeSearch()
    }

    func composeShowNameGroup() {
        guard !newChatRecipients.isEmpty else { return }
        composePane = .nameGroup
        lastError = nil
        clearComposeSearch()
    }

    /// One step back through the compose flow; leaving the first panel closes the composer.
    /// The group draft (members, name, timer) survives chooseMembers ↔ nameGroup hops and is
    /// discarded only when the composer closes.
    func composeGoBack() {
        guard !isCreatingChat else { return }
        lastError = nil
        switch composePane {
        case .newChat:
            closeNewChatComposer()
        case .chooseMembers:
            composePane = .newChat
            clearComposeSearch()
        case .nameGroup:
            composePane = .chooseMembers
        }
    }

    /// The single funnel for "the compose query went away" (pane hops, staging a member, going
    /// back). Releasing the people search here rather than waiting for the view's `.task(id:)` to
    /// notice keeps a relay traversal from outliving the panel that asked for it.
    /// `closeNewChatComposer()` is covered too, via `resetNewChatComposer()`.
    func clearComposeSearch() {
        invalidateNewChatLookup()
        invalidateUserDiscovery()
        newChatQuery = ""
        newChatRecipient = nil
        // Scoped to the row that failed, so it goes with the results. The group draft's
        // unreachable marks are *not* cleared here — they survive chooseMembers ↔ nameGroup
        // hops exactly like the rest of the draft.
        startChatInvitePrompt = nil
    }

    func showSettings(_ page: SettingsPage = .profile) {
        leaveActiveConversation()
        clearEnteredLoginIdentity()
        // Settings errors live on `SettingsWindowCoordinator`, not global `lastError`, so clearing
        // here keeps a failure from one Settings pane from following the user into another without
        // disturbing main-window errors.
        setSettingsError(nil)
        selection = .settings(page)
        closeNewChatComposer()
        pruneMessageCache(keeping: nil)
    }

    func showSettingsPage(_ page: SettingsPage) {
        showSettings(page)
    }
}
