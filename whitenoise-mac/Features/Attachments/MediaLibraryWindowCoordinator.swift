//
//  MediaLibraryWindowCoordinator.swift
//  whitenoise-mac
//
//  Coordinates the secondary account-wide Media & Files window and routes
//  Show-in-Chat jumps via existing `WorkspaceState` navigation primitives.
//

import AppKit
import Combine
import Foundation
import Observation

@MainActor
@Observable
final class MediaLibraryWindowCoordinator {
    private(set) var accountID: String?
    var isPresented: Bool { accountID != nil }

    @ObservationIgnored private weak var workspace: WorkspaceState?
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var showWindow: (() -> Void)?
    @ObservationIgnored private var showMainWindow: (() -> Void)?
    @ObservationIgnored private var dismissMainMediaViewer: (() -> Void)?
    @ObservationIgnored private var cancelActiveDictation: (() -> Void)?
    @ObservationIgnored private var isAppLocked: (() -> Bool)?
    @ObservationIgnored private var windowCloseObserver: AnyCancellable?

    init(workspace: WorkspaceState, notificationCenter: NotificationCenter = .default) {
        self.workspace = workspace
        self.windowCloseObserver = notificationCenter.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] notification in
                self?.didClose(notification)
            }
    }

    func installPresentationActions(showLibrary: @escaping () -> Void, showMain: @escaping () -> Void) {
        showWindow = showLibrary
        showMainWindow = showMain
    }

    func installDictationCanceller(_ cancel: @escaping () -> Void) {
        cancelActiveDictation = cancel
    }

    func installMainViewerDismisser(_ dismiss: @escaping () -> Void) {
        dismissMainMediaViewer = dismiss
    }

    func installAppLockGuard(_ isLocked: @escaping () -> Bool) {
        isAppLocked = isLocked
    }

    /// Cancels active chat dictation when Media & Files (or a sheet attached to it) becomes key,
    /// mirroring `SettingsWindowCoordinator.cancelChatDictation`.
    func cancelChatDictation(_ dictation: ComposerDictationController?, whenFocused keyWindow: NSWindow?) {
        guard let window, let keyWindow,
            sequence(first: keyWindow, next: \.sheetParent).contains(where: { $0 === window })
        else { return }
        dictation?.cancel(restoringDraft: true)
    }

    func isFocusedWindow(_ candidate: NSWindow?) -> Bool {
        guard let window, let candidate else { return false }
        return sequence(first: candidate, next: \.sheetParent).contains(where: { $0 === window })
    }

    func register(_ window: NSWindow) {
        self.window = window
        synchronize()
    }

    func didClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === window else { return }
        window = nil
        accountID = nil
    }

    func open(show: (() -> Void)? = nil) {
        guard isAppLocked?() != true,
            let workspace, workspace.showsMessengerChrome, let account = workspace.activeAccount
        else {
            return
        }
        cancelActiveDictation?()
        accountID = account.id
        (show ?? showWindow)?()
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        accountID = nil
        window?.close()
    }

    /// Keeps the Media & Files window aligned with messenger chrome availability and account switches.
    func synchronize() {
        guard let workspace else { return }
        if case .bootstrapping = workspace.phase {
            return
        }
        guard workspace.showsMessengerChrome, let activeID = workspace.activeAccount?.id else {
            if accountID != nil || window != nil {
                close()
            }
            return
        }
        if accountID != nil || window != nil {
            accountID = activeID
        }
    }

    /// Selects the owning active or archived conversation and schedules a transcript reveal without
    /// expanding frozen `WorkspaceState`.
    @discardableResult
    func openAttachmentSource(groupIdHex: String, messageIdHex: String) -> GlobalMessageNavigationTarget? {
        guard isAppLocked?() != true else { return nil }
        guard let workspace,
            let account = workspace.activeAccount,
            let chat = workspace.activeChats.first(where: { $0.id == groupIdHex })
                ?? workspace.archivedChats.first(where: { $0.id == groupIdHex })
        else {
            // This window has no place for it, so the main one says so.
            workspace?.setBackgroundStatus(L10n.string("The selected message is no longer available."))
            showMainWindow?()
            ConversationWindowIdentity.window?.makeKeyAndOrderFront(nil)
            return nil
        }

        if workspace.selectedChat?.id != chat.id || workspace.isNewChatComposerVisible {
            workspace.selectChat(chat)
        }

        guard workspace.activeAccountId == account.id, workspace.selectedChat?.id == chat.id else {
            return nil
        }
        let target = GlobalMessageNavigationTarget(
            requestId: UUID(),
            groupId: chat.id,
            messageId: messageIdHex,
            searchQuery: nil
        )
        // Dismiss any viewer covering the main window's transcript (including when jumping within
        // the already-selected conversation) before revealing the source message.
        dismissMainMediaViewer?()
        workspace.pendingMessageNavigation = target
        showMainWindow?()
        ConversationWindowIdentity.window?.makeKeyAndOrderFront(nil)
        return target
    }
}
