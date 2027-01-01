//
//  EntryFlowsRenderTests.swift
//  whitenoise-macTests
//
//  Behavioral render and interaction tests for the native Mac entry flows refresh (#1106 & #1105):
//  account-setup consent, sign-up Escape guard, compose flow panes, and direct-chat chooser sheet.
//

import AppKit
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct EntryFlowsRenderTests {
    private typealias F = OnboardingFixtures

    // MARK: - #1106 Account setup & sign-up

    private static func pressReturn(in window: NSWindow) throws {
        let enter = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
        )
        if !window.performKeyEquivalent(with: enter) { window.sendEvent(enter) }
    }

    /// The same recovery question opens in standalone sign-in and over the Add Profile sheet.
    @Test(arguments: [false, true])
    func recoveryRequiresConfirmation(inSheet: Bool) async throws {
        let account = AccountItem.samples[inSheet ? 1 : 0]
        let workspace = WorkspaceState(accounts: inSheet ? AccountItem.samples : [account])
        let addProfile = inSheet ? AddProfileSheetModel() : nil
        workspace.activeAccountId = AccountItem.samples[0].id
        if let addProfile {
            addProfile.begin(in: workspace)
            workspace.activeAccountId = account.id
            let id = try #require(addProfile.presentationID)
            try #require(addProfile.didFinishSignIn(in: workspace, presentationID: id))
            try #require(addProfile.showsNewProfileSetup(in: workspace))
        }
        let runtime = FakeMarmotRuntime(accounts: [])
        var snapshot = F.snapshot(steps: [])
        snapshot.recoveryEpoch = "first"
        runtime.onboardingState = snapshot
        let model = OnboardingCoordinator(accountRef: account.accountRef, runtime: runtime)
        model.start()
        defer { model.stop() }
        try #require(await waitFor { model.isObserving })
        let subscription = try #require(runtime.onboardingSubscription)
        let window = OffscreenTestWindow(size: CGSize(width: 480, height: 680), styleMask: [.titled])
        let parent = inSheet ? OffscreenTestWindow(size: CGSize(width: 940, height: 760)) : nil
        defer {
            if let alert = window.attachedSheet { window.endSheet(alert, returnCode: .cancel) }
            parent?.endSheet(window)
            window.close()
            parent?.close()
        }

        let pane = OnboardingView(model: model, chatLinkNotice: ChatLinkNoticeViewModel(), addProfile: addProfile)
            .environment(\.onboardingPresentation, inSheet ? .sheet : .window)
            .environment(workspace)
            .environment(SessionState())
            .environment(\.locale, Locale(identifier: "en"))
        // The background test host cannot take focus from the user. Drive SwiftUI's key-window
        // appearance explicitly so the primary button changes style when the alert takes focus.
        let content = NSHostingView(rootView: pane.environment(\.appearsActive, true))
        window.contentView = content
        if let parent {
            parent.orderFrontRegardless()
            parent.beginSheet(window, completionHandler: nil)
        } else {
            window.orderFrontRegardless()
        }

        func settle(_ predicate: @MainActor () -> Bool) async -> Bool {
            await waitFor(attempts: 500) {
                content.layoutSubtreeIfNeeded()
                window.attachedSheet?.contentView?.layoutSubtreeIfNeeded()
                return predicate()
            }
        }

        func openQuestion() async throws -> (sheet: NSWindow, cancel: NSButton, recover: NSButton) {
            content.rootView = pane.environment(\.appearsActive, true)
            content.layoutSubtreeIfNeeded()
            try Self.pressReturn(in: window)
            try #require(await settle { window.attachedSheet != nil })
            let sheet = try #require(window.attachedSheet)
            let controls = Self.descendants(of: try #require(sheet.contentView), as: NSButton.self)
            let cancel = try #require(controls.first { $0.keyEquivalent == "\u{1b}" })
            let recover = try #require(controls.first { $0.hasDestructiveAction })
            content.rootView = pane.environment(\.appearsActive, false)
            // Let the queued focus change run before checking the newly inactive window.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            try #require(await settle { sheet.firstResponder === cancel && window.attachedSheet === sheet })
            #expect(recover.keyEquivalent.isEmpty)
            return (sheet, cancel, recover)
        }

        let first = try await openQuestion()
        try Self.pressReturn(in: first.sheet)
        try #require(window.attachedSheet === first.sheet)
        #expect(runtime.recoveryCalls.isEmpty)
        first.cancel.performClick(nil)
        try #require(await settle { window.attachedSheet == nil })
        #expect(runtime.recoveryCalls.isEmpty)

        _ = try await openQuestion()
        snapshot.recoveryEpoch = "second"
        runtime.onboardingState = snapshot
        subscription.deliver(snapshot)
        try #require(await settle { model.snapshot?.recoveryEpoch == "second" && window.attachedSheet == nil })
        #expect(runtime.recoveryCalls.isEmpty)

        let current = try await openQuestion()
        current.recover.performClick(nil)
        // Wait through the coordinator's restart before checking the final call count.
        try #require(await settle { model.isObserving && runtime.onboardingSubscription !== subscription })
        let calls = runtime.recoveryCalls
        try #require(calls.count == 1)
        #expect(calls[0].accountRef == account.accountRef)
        #expect(calls[0].acknowledged)
    }

    @Test func blockedRelayDetailsReturnToSetup() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let address = "wss://busy.example.com"
        let first = OnboardingFindingFfi.preview(issue: .rateLimited, endpoint: address)
        let second = OnboardingFindingFfi.preview(issue: .recordChanged, endpoint: address)
        runtime.onboardingState = F.snapshot(steps: [F.step(.relays, .retryableFailure, findings: [first])])
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        model.start()
        defer { model.stop() }
        try #require(await waitFor { model.isObserving })
        let subscription = try #require(runtime.onboardingSubscription)
        model.review(.relays)
        let host = HostedViewWindow(
            AccountSetupView(model: model).environment(\.locale, Locale(identifier: "en")),
            size: CGSize(width: 480, height: 680))
        defer {
            if let sheet = host.window.attachedSheet { host.window.endSheet(sheet, returnCode: .cancel) }
            host.close()
        }
        let inline = try #require(await host.settleDrawing { DrawnText.contains("limiting requests", in: $0) })
        #expect(DrawnText.contains("busy.example.com", in: inline))
        #expect(!DrawnText.contains("Details", in: inline))

        subscription.deliver(
            F.snapshot(steps: [F.step(.relays, .retryableFailure, findings: [first, second])], revision: 2))
        try #require(await host.clickLabel("Details…"))
        try #require(await host.settle { host.window.attachedSheet != nil })
        let details = try #require(host.window.attachedSheet)
        // Layer snapshots omit the translucent sheet backdrop. Keep the text readable for Vision.
        details.appearance = NSAppearance(named: .aqua)
        details.contentView?.layer?.backgroundColor = NSColor.white.cgColor
        let matches = await host.settle {
            guard let drawing = host.snapshot(of: details) else { return false }
            return DrawnText.contains("busy.example.com", in: drawing)
                && DrawnText.contains("limiting requests", in: drawing)
                && DrawnText.contains("published settings changed", in: drawing)
        }
        if !matches {
            let drawing = try #require(host.snapshot(of: details))
            Issue.record("Details drew \(DrawnText.recognized(in: drawing))")
        }
        let feedback = AccountSetupStepFeedback(model: model, step: .relays)
        let groups = try #require(feedback.blockedRelays?.issueLists.details.groups)
        try #require(groups.count == 1)
        #expect(groups[0].endpoint == address)
        #expect(groups[0].reasons.count == 2)
        // Done and Back to Setup are the default actions of their respective windows.
        try Self.pressReturn(in: details)
        try #require(await host.settle { host.window.attachedSheet == nil })
        #expect(model.reviewingStep == .relays)
        try Self.pressReturn(in: host.window)
        try #require(await host.settle { model.reviewingStep == nil })
        let close = OnboardingLayout.cardEdgeInset + MessagesLayout.circleControlSize / 2
        host.click(at: CGPoint(x: close, y: close))
        try #require(await host.settle { host.window.attachedSheet != nil })
        let question = try #require(host.window.attachedSheet?.contentView)
        let buttons = Self.descendants(of: question, as: NSButton.self)
        #expect(buttons.contains { $0.hasDestructiveAction && $0.title == "Cancel Sign-In" })
        #expect(runtime.cancelOnboardingCallCount == 0)
    }

    @Test func backProtectsTheProfileDraftUntilPublicationStarts() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let editable = F.step(.profile, .needsInput, actions: [.editProfile])
        runtime.onboardingState = F.snapshot(steps: [editable])
        let model = OnboardingCoordinator(accountRef: "account", runtime: runtime)
        model.start()
        defer { model.stop() }
        try #require(await waitFor { model.isObserving })
        let subscription = try #require(runtime.onboardingSubscription)
        model.review(.profile)
        let host = HostedViewWindow(
            AccountSetupStepScreen(model: model, step: .profile),
            size: CGSize(width: 480, height: 620))
        defer {
            if let sheet = host.window.attachedSheet {
                host.window.endSheet(sheet, returnCode: .cancel)
            }
            host.close()
        }

        let content = try #require(host.window.contentView)
        func field() -> NSTextField? {
            Self.descendants(of: content, as: NSTextField.self).first { $0.isEditable }
        }
        try #require(await host.settle { field() != nil })
        let name = try #require(field())
        try #require(host.window.makeFirstResponder(name))
        let editor = try #require(name.currentEditor() as? NSTextView)
        editor.insertText("Ada", replacementRange: editor.selectedRange())
        try #require(host.window.makeFirstResponder(nil))
        try #require(await host.settle { name.stringValue == "Ada" })

        subscription.deliver(F.snapshot(steps: [F.step(.profile, .waitingForSigner)], revision: 2))
        try #require(await host.settle { model.snapshot?.revision == 2 && field() == nil })
        let back = OnboardingLayout.cardEdgeInset + MessagesLayout.circleControlSize / 2
        host.click(at: CGPoint(x: back, y: back))
        try #require(await host.settle { host.window.attachedSheet != nil })
        #expect(model.reviewingStep == .profile)
        host.window.endSheet(try #require(host.window.attachedSheet), returnCode: .cancel)

        subscription.deliver(F.snapshot(steps: [editable], revision: 3))
        try #require(await host.settle { host.window.attachedSheet == nil && field()?.stringValue == "Ada" })

        // After submission the checkpoint owns the unfinished publication. Back cannot undo it.
        var interrupted = F.snapshot(steps: [F.step(.profile, .retryableFailure, actions: [.retry])], revision: 4)
        interrupted.proposal = F.proposal(.profile, revision: 4, profile: F.profile(name: "Ada"))
        subscription.deliver(interrupted)
        try #require(await host.settle { model.snapshot?.revision == 4 && field() == nil })
        host.click(at: CGPoint(x: back, y: back))
        try #require(await host.settle { model.reviewingStep == nil || host.window.attachedSheet != nil })
        #expect(host.window.attachedSheet == nil)
        #expect(model.reviewingStep == nil)
        #expect(model.snapshot?.proposal == interrupted.proposal)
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
