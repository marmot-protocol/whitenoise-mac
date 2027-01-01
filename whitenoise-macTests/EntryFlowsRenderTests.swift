//
//  EntryFlowsRenderTests.swift
//  whitenoise-macTests
//
//  Behavioral render and interaction tests for the native Mac entry flows refresh (#1106 & #1105):
//  account-setup checkboxes, sign-up Escape guard, compose flow panes, and direct-chat chooser sheet.
//

import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct EntryFlowsRenderTests {
    private typealias F = OnboardingFixtures

    // MARK: - #1106 Account setup & sign-up

    /// Recovery risk acknowledgment is a subordinate consent choice (C06) and must use checkbox
    /// presentation rather than `NSSwitch`, even inside a grouped `Form` where macOS defaults
    /// toggles to switches.
    @Test func accountSetupRecoveryUsesCheckboxPresentationNotSwitch() {
        let defaultFormHost = NSHostingView(
            rootView: Form {
                Toggle("Default", isOn: .constant(true))
            }
            .formStyle(.grouped)
            .frame(width: 360, height: 80)
        )
        defaultFormHost.frame = CGRect(x: 0, y: 0, width: 360, height: 80)
        defaultFormHost.layoutSubtreeIfNeeded()
        #expect(!Self.descendants(of: defaultFormHost, as: NSSwitch.self).isEmpty)

        let card = AccountSetupRecoveryCard(acknowledgesRisk: .constant(false), isEnabled: true)
            .frame(width: 360)
        let cardSize = F.hostedSize(card)
        #expect(cardSize.height > 80, "recovery card did not render its content")

        let host = NSHostingView(
            rootView: Form {
                AccountSetupRecoveryCard(acknowledgesRisk: .constant(false), isEnabled: true)
            }
            .formStyle(.grouped)
            .frame(width: 400, height: 260)
        )
        host.frame = CGRect(x: 0, y: 0, width: 400, height: 260)
        host.layoutSubtreeIfNeeded()

        #expect(
            Self.descendants(of: host, as: NSSwitch.self).isEmpty,
            "recovery acknowledgment should be a checkbox, not an NSSwitch")
    }

    /// Escape on the sign-up pane is allowed only when the draft is untouched and no identity has
    /// been minted yet; typing into any field or having a pending publish retry leaves cancellation
    /// to the explicit Back button.
    @Test func signUpEscapeGuardRequiresUntouchedDraftAndNoCreatedIdentity() {
        let workspace = WorkspaceState.preview()
        workspace.showSignUp()
        #expect(OnboardingSignUpView.canDismissWithEscape(workspace))

        workspace.signUpDraft.displayName = "Alice"
        #expect(!OnboardingSignUpView.canDismissWithEscape(workspace))
        workspace.signUpDraft.displayName = ""
        #expect(OnboardingSignUpView.canDismissWithEscape(workspace))

        workspace.signUpDraft.about = "Writer"
        #expect(!OnboardingSignUpView.canDismissWithEscape(workspace))
        workspace.signUpDraft.about = ""
        #expect(OnboardingSignUpView.canDismissWithEscape(workspace))

        workspace.signUpCreatedAccountRef = "account-1"
        #expect(!OnboardingSignUpView.canDismissWithEscape(workspace))
        workspace.signUpCreatedAccountRef = nil
        #expect(OnboardingSignUpView.canDismissWithEscape(workspace))

        workspace.authenticationActivity = .signUp
        #expect(!OnboardingSignUpView.canDismissWithEscape(workspace))
        workspace.authenticationActivity = nil
        #expect(OnboardingSignUpView.canDismissWithEscape(workspace))
    }

    // MARK: - #1105 New chat, group creation, and direct-chat chooser

    /// Escape clears an active search query first through `clearComposeSearch()`, then navigates
    /// back once empty — and ignores Escape entirely while chat creation is in flight so a pending
    /// creation error is never erased by an empty-query lookup.
    @Test func newChatEscapePreservesQueryAndErrorWhileCreatingAndClearsWhenIdle() {
        let workspace = WorkspaceState.preview()
        workspace.showNewChat()
        workspace.newChatQuery = "alice"
        workspace.isCreatingChat = true
        workspace.lastError = "Couldn't reach recipient"

        NewChatPanelView.handleEscape(in: workspace)
        #expect(workspace.newChatQuery == "alice")
        #expect(workspace.lastError == "Couldn't reach recipient")
        #expect(workspace.isNewChatComposerVisible)

        workspace.isCreatingChat = false
        NewChatPanelView.handleEscape(in: workspace)
        #expect(workspace.newChatQuery.isEmpty)
        #expect(workspace.isNewChatComposerVisible)

        NewChatPanelView.handleEscape(in: workspace)
        #expect(!workspace.isNewChatComposerVisible)
    }

    /// `NameGroupPanelView` registers no window-wide Escape or Return shortcut (so an adjacent
    /// conversation search field is never hijacked), header Back preserves the staged draft, and
    /// explicit Cancel discards it.
    @Test func nameGroupPanelDoesNotHijackAdjacentEscapeAndPreservesDraftOnBack() async throws {
        let workspace = WorkspaceState.preview()
        let member = NewChatRecipient(
            sourceQuery: "alice",
            memberRef: String(repeating: "a", count: 64),
            accountIdHex: String(repeating: "a", count: 64),
            npub: "npub1alice",
            displayName: "Alice",
            pictureURL: nil
        )
        workspace.showNewChat()
        workspace.composeShowChooseMembers()
        workspace.toggleComposeMember(member)
        workspace.composeShowNameGroup()
        workspace.newChatName = "Field Notes"

        let size = CGSize(width: 340, height: 520)
        let host = HostedViewWindow(
            NameGroupPanelView(draftPicture: .constant(GroupDraftPicture()))
                .environment(workspace)
                .frame(width: size.width, height: size.height),
            size: size
        )
        defer { host.close() }

        let escapeEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: host.window.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: 53
            )
        )
        let returnEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: host.window.windowNumber,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: 36
            )
        )

        // With no competing sibling, neither Escape nor Return is claimed as a window-wide
        // `.cancelAction` / `.defaultAction` shortcut, so the staged draft stays intact.
        #expect(!host.window.performKeyEquivalent(with: escapeEvent))
        #expect(!host.window.performKeyEquivalent(with: returnEvent))
        #expect(workspace.isNewChatComposerVisible)
        #expect(workspace.composePane == .nameGroup)
        #expect(workspace.newChatName == "Field Notes")
        #expect(workspace.newChatRecipients == [member])

        // Click the round Back control in the pane header and keep the staged group draft.
        let backRadius = WNPillFieldMetrics.height(for: .large) / 2
        host.click(at: CGPoint(x: MessagesLayout.sidebarListRowInset + backRadius, y: 8 + backRadius))
        #expect(await host.settle { workspace.composePane == .chooseMembers })
        #expect(workspace.isNewChatComposerVisible)
        #expect(workspace.newChatName == "Field Notes")
        #expect(workspace.newChatRecipients == [member])

        // Re-entering Set Up Group and clicking Cancel (trailing footer at the sidebar row inset:
        // Cancel sits just before the ~60pt Create button and its 8pt gap) closes the composer and
        // discards the draft.
        workspace.composeShowNameGroup()
        _ = await host.steadyDrawing()
        host.click(at: CGPoint(x: size.width - MessagesLayout.sidebarListRowInset - 60 - 8 - 32, y: size.height - 24))
        #expect(await host.settle { !workspace.isNewChatComposerVisible })
        #expect(workspace.newChatName.isEmpty)
        #expect(workspace.newChatRecipients.isEmpty)
    }

    /// Create reads the draft when it is pressed, so the name and the timer cannot be edited while
    /// the group is being created, and can be again if creating it fails.
    @Test func nameGroupPanelDisablesItsInputsWhileCreating() async throws {
        let workspace = WorkspaceState.preview()
        workspace.showNewChat()
        workspace.newChatName = "Field Notes"

        let size = CGSize(width: 340, height: 520)
        var timerEnabled: Bool?
        let host = HostedViewWindow(
            NameGroupPanelView(draftPicture: .constant(GroupDraftPicture()))
                .environment(workspace)
                .labeledContentStyle(TimerRowProbe { timerEnabled = $0 })
                .frame(width: size.width, height: size.height),
            size: size
        )
        defer { host.close() }
        let content = try #require(host.window.contentView)
        func inputsAreEnabled(_ enabled: Bool) -> Bool {
            let name = Self.descendants(of: content, as: NSTextField.self).first { $0.stringValue == "Field Notes" }
            let popup = Self.descendants(of: content, as: NSPopUpButton.self).first
            return name?.isEnabled == enabled && (popup?.isEnabled ?? timerEnabled) == enabled
        }

        #expect(await host.settle { inputsAreEnabled(true) })

        workspace.isCreatingChat = true
        #expect(await host.settle { inputsAreEnabled(false) })

        workspace.isCreatingChat = false
        #expect(await host.settle { inputsAreEnabled(true) })
        #expect(workspace.newChatName == "Field Notes")
    }

    /// On macOS 27 SwiftUI draws the timer without an NSPopUpButton. The picker is the form's
    /// only labeled row, so read its enabled state from the environment when there is no button.
    private struct TimerRowProbe: LabeledContentStyle {
        @Environment(\.isEnabled) var isEnabled
        let report: (Bool) -> Void

        func makeBody(configuration: Configuration) -> some View {
            LabeledContent(configuration)
                .onChange(of: isEnabled, initial: true) { report(isEnabled) }
        }
    }

    /// Pressing Escape inside `DirectChatChooserSheet` invokes `onCancel` without triggering
    /// `onOpen` or `onStartNew`.
    @Test func directChatChooserSheetEscapeInvokesOnlyCancel() async throws {
        let peer = String(repeating: "b", count: 64)
        let presentation = DirectChatChooserPresentation(
            recipient: NewChatRecipient(
                sourceQuery: "",
                memberRef: peer,
                accountIdHex: peer,
                npub: "npub1preview",
                displayName: "Bob",
                pictureURL: nil
            ),
            choices: [
                DirectChatChoice(
                    chat: ChatItem(
                        id: "recent",
                        title: "Bob",
                        subtitle: "",
                        preview: "See you tomorrow",
                        updatedAt: .now,
                        avatarSeed: peer,
                        pictureURL: nil,
                        unreadCount: 0,
                        isDirect: true
                    ),
                    isArchived: false
                )
            ]
        )

        var didOpen = false
        var didStartNew = false
        var didCancel = false
        let host = HostedViewWindow(
            DirectChatChooserSheet(
                presentation: presentation,
                onOpen: { _ in didOpen = true },
                onStartNew: { didStartNew = true },
                onCancel: { didCancel = true }
            ),
            size: CGSize(width: 420, height: 280)
        )
        defer { host.close() }

        let escapeEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: host.window.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: 53
            )
        )

        #expect(host.window.performKeyEquivalent(with: escapeEvent))
        #expect(await host.settle { didCancel })
        #expect(!didOpen)
        #expect(!didStartNew)
    }

    // MARK: - Helpers

    private static func descendants<T: NSView>(of root: NSView, as type: T.Type) -> [T] {
        var result: [T] = []
        if let match = root as? T {
            result.append(match)
        }
        for subview in root.subviews {
            result.append(contentsOf: descendants(of: subview, as: type))
        }
        return result
    }
}
