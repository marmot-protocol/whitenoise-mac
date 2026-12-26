//
//  SettingsProfileTests.swift
//  whitenoise-macTests
//
//  Behavioral tests for Settings navigation, Appearance, Profile, Privacy & Security, and
//  Notifications after the native macOS design refresh (#1036, #1107, #1108).
//

import AppKit
import Foundation
import MarmotKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@Suite(.serialized) @MainActor struct SettingsProfileTests {
    // MARK: - #1036 Settings labels, localization separation, and sidebar

    @Test func dataUsageAndDeveloperToolsUseSeparateCatalogKeysFromStorageAndDeveloperMode() {
        let english = Locale(identifier: "en")
        let german = Locale(identifier: AppLanguage.german.rawValue)
        let spanish = Locale(identifier: AppLanguage.spanish.rawValue)

        #expect(SettingsPage.storage.title(in: english) == "Data Usage")
        #expect(L10n.string("Storage", locale: english) == "Storage")
        #expect(SettingsPage.storage.title(in: german) != L10n.string("Storage", locale: german))
        #expect(SettingsPage.storage.title(in: spanish) != L10n.string("Storage", locale: spanish))

        #expect(SettingsPage.developerMode.title(in: english) == "Developer Tools")
        #expect(L10n.string("Developer mode", locale: english) == "Developer mode")
        #expect(SettingsPage.developerMode.title(in: german) != L10n.string("Developer mode", locale: german))
        #expect(SettingsPage.developerMode.title(in: spanish) != L10n.string("Developer mode", locale: spanish))

        #expect(SettingsBackDestination.developerMode.help == "Back to Developer Tools")
        if case .page(let destination) = SettingsBackDestination.developerMode.route {
            #expect(destination == .developerMode)
        } else {
            Issue.record("Expected SettingsBackDestination.developerMode to route to .developerMode")
        }
    }

    @Test func settingsSidebarOrdersCategoriesFiltersDevicesAndGuardsDeleteDuringMutation() {
        let expectedOrder: [SettingsPage] = [
            .profile, .identityKeys, .devices, .notifications, .appearance, .privacySecurity,
            .storage, .relays, .agents, .preferences, .support, .donate, .developerMode,
        ]
        #expect(SettingsPage.sidebarPages == expectedOrder)

        let withDevices = SettingsPage.sidebarGroups.flatMap {
            SettingsSidebarView.visiblePages(in: $0, devicesAvailable: true)
        }
        let withoutDevices = SettingsPage.sidebarGroups.flatMap {
            SettingsSidebarView.visiblePages(in: $0, devicesAvailable: false)
        }
        #expect(withDevices.contains(.devices))
        #expect(!withoutDevices.contains(.devices))
        #expect(withoutDevices.count == expectedOrder.count - 1)

        let workspace = WorkspaceState.preview()
        let coordinator = SettingsWindowCoordinator(workspace: workspace)
        coordinator.open(at: .profile)

        let mutatingSidebar = SettingsSidebarView(
            coordinator: coordinator,
            account: AccountItem.samples[0],
            devicesAvailable: true,
            isAccountMutationInProgress: true,
            preferredLocale: .current
        )
        mutatingSidebar.select(.deleteProfile)
        #expect(coordinator.page == .profile)

        let idleSidebar = SettingsSidebarView(
            coordinator: coordinator,
            account: AccountItem.samples[0],
            devicesAvailable: true,
            isAccountMutationInProgress: false,
            preferredLocale: .current
        )
        idleSidebar.select(.deleteProfile)
        #expect(coordinator.page == .deleteProfile)
    }

    @Test func clickingSelectedParentRowInSettingsSidebarReturnsFromNestedSubpage() async {
        let workspace = WorkspaceState.preview()
        let coordinator = SettingsWindowCoordinator(workspace: workspace)
        coordinator.open(at: .manageStorage)
        #expect(coordinator.page == .manageStorage)
        #expect(coordinator.parentPage == .storage)

        let sidebar = SettingsSidebarView(
            coordinator: coordinator,
            account: AccountItem.samples[0],
            devicesAvailable: true,
            isAccountMutationInProgress: false,
            preferredLocale: Locale(identifier: "en")
        )
        let host = HostedViewWindow(
            sidebar
                .environment(workspace)
                .environment(\.locale, Locale(identifier: "en")),
            size: CGSize(width: 260, height: 640)
        )
        defer { host.close() }

        var selectedRowTarget: (tableView: NSTableView, row: Int)?
        _ = await host.settle {
            guard let contentView = host.window.contentView,
                let tableView = Self.tableView(in: contentView),
                tableView.selectedRow >= 0
            else { return false }
            selectedRowTarget = (tableView, tableView.selectedRow)
            return true
        }
        guard let selectedRowTarget, let contentView = host.window.contentView else {
            Issue.record("Expected selected parent row in native Settings sidebar list")
            return
        }

        let rowRect = selectedRowTarget.tableView.rect(ofRow: selectedRowTarget.row)
        let windowRect = selectedRowTarget.tableView.convert(rowRect, to: nil)
        let topLeftPoint = CGPoint(x: windowRect.midX, y: contentView.bounds.height - windowRect.midY)
        host.click(at: topLeftPoint)
        let returned = await host.settle { coordinator.page == .storage }
        #expect(returned)
        #expect(coordinator.page == .storage)
    }

    @Test(arguments: [true, false])
    func settingsProfileCardRoutesAChoiceAndRemovesUnavailableProfiles(otherSignsOut: Bool) async throws {
        var first = desktopAccount()
        first.label = "Cedar"
        var second = first
        second.label = "Maple"
        second.accountIdHex = String(repeating: "2", count: 64)
        let runtime = FakeMarmotRuntime(accounts: [first, second])
        for account in [first, second] {
            runtime.installProfile(
                accountIdHex: account.accountIdHex,
                profile: UserProfileMetadataFfi(
                    name: nil, displayName: account.label, about: nil, picture: nil, nip05: nil, lud16: nil))
        }
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let active = try #require(workspace.activeAccount)
        let other = try #require(workspace.signedInAccounts.first { $0.id != active.id })
        let coordinator = SettingsWindowCoordinator(workspace: workspace)
        coordinator.open(at: .appearance)
        let locale = Locale(identifier: "en")
        let host = HostedViewWindow(
            ProfileCardFixture(workspace: workspace, coordinator: coordinator, locale: locale),
            size: CGSize(width: MessagesLayout.settingsSidebarWidth, height: MessagesLayout.settingsWindowSize.height))
        coordinator.register(host.window)
        defer { host.close() }

        let switchTitle = L10n.string("Switch Profile", locale: locale)
        let addTitle = L10n.string("Add Profile…", locale: locale)
        let categoryTitle = SettingsPage.profile.title(in: locale)
        // The first navigation row is covered by the open panel. Establish both states in this
        // window, and keep the card's action position so a panel action can never receive its click.
        let closed = try #require(
            await host.settleDrawing {
                DrawnText.bounds(of: categoryTitle, in: $0) != nil && DrawnText.bounds(of: switchTitle, in: $0) != nil
            })
        let row = try #require(DrawnText.bounds(of: switchTitle, in: closed))
        let size = try #require(host.window.contentView?.bounds.size)
        let cardAction = CGPoint(x: row.midX * size.width, y: (1 - row.midY) * size.height)
        host.click(at: cardAction)
        try #require(
            await host.settleDrawing {
                DrawnText.contains(other.displayName, in: $0) && DrawnText.bounds(of: categoryTitle, in: $0) == nil
            } != nil)
        if otherSignsOut {
            // The account list changes while the panel is open. The card must offer Add Profile
            // again, without delivering a stale choice or starting a switch.
            _ = try await runtime.signOut(accountRef: other.accountRef, deleteKeyPackages: false)
            try await workspace.accountRoster.reload(from: runtime)
            try #require(
                await host.settleDrawing { drawing in
                    guard let add = DrawnText.bounds(of: addTitle, in: drawing) else { return false }
                    return (row.minY...row.maxY).contains(add.midY)
                        && DrawnText.bounds(of: categoryTitle, in: drawing) != nil
                } != nil)
            let addProfile = AddProfileSheetModel()
            coordinator.installAddProfileAction { addProfile.begin(in: workspace) }
            coordinator.installPresentationActions(showSettings: {}, showMain: {})
            host.click(at: cardAction)
            #expect(await host.settle { addProfile.isPresented(in: workspace) })
            #expect(workspace.activeAccountId == active.id)
        } else {
            try #require(await host.clickLabel(other.displayName))
            #expect(await host.settle { workspace.activeAccountId == other.id })
            #expect(workspace.showsMessengerChrome)
            #expect(
                await host.settleDrawing { drawing in
                    DrawnText.bounds(of: categoryTitle, in: drawing) != nil
                        && DrawnText.contains(other.displayName, in: drawing)
                        && DrawnText.contains(switchTitle, in: drawing)
                        && !DrawnText.contains(active.displayName, in: drawing)
                        && !DrawnText.contains(addTitle, in: drawing)
                } != nil)
        }
    }

    @Test func appearanceAndLanguageLabelsFollowRequestedLocale() {
        let german = Locale(identifier: AppLanguage.german.rawValue)
        let spanish = Locale(identifier: AppLanguage.spanish.rawValue)

        #expect(AppearancePreference.system.label(in: german) == "System")
        #expect(AppearancePreference.light.label(in: german) == "Hell")
        #expect(AppearancePreference.dark.label(in: german) == "Dunkel")
        #expect(AppearancePreference.light.label(in: spanish) == "Claro")
        #expect(AppearancePreference.dark.label(in: spanish) == "Oscuro")

        #expect(AppLanguage.system.displayName(in: spanish) == "Sistema")
        #expect(AppLanguage.german.displayName(in: spanish) == "Deutsch")
    }

    // MARK: - #1107 Profile grouped form behavior

    @Test func profileSettingsFormRendersEditableFieldsAndTracksUnsavedChanges() async throws {
        let account = AccountSummaryFfi(
            label: "Alice",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        await workspace.loadSettingsData()

        let host = HostedViewWindow(
            ProfileSettingsView().environment(workspace),
            size: CGSize(width: 560, height: 640)
        )
        defer { host.close() }

        let renderedFields = await host.settle {
            guard let contentView = host.window.contentView else { return false }
            return Self.textFields(in: contentView).filter(\.isEditable).count == 3
        }
        #expect(renderedFields)
        #expect(!workspace.hasUnsavedProfileEdits)

        // The first keystroke reveals Save and Cancel. Reverting it hides them. The next
        // keystroke must still reach Name without clicking the field again.
        let name = workspace.profileDraft.displayName
        let content = try #require(host.window.contentView)
        let field = try #require(Self.textFields(in: content).first { $0.isEditable && $0.stringValue == name })
        try #require(host.window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        // Focusing a native text field can select its contents. Place the insertion point
        // as a user would before typing at the end of the name.
        editor.setSelectedRange(NSRange(location: name.utf16.count, length: 0))
        editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(await host.steadyDrawing() != nil)
        try #require(workspace.profileDraft.displayName == name + "x")
        let editing = try #require(host.window.firstResponder as? NSTextView)
        try #require(field.currentEditor() === editing)
        try #require(editing.selectedRange() == NSRange(location: name.utf16.count + 1, length: 0))
        editing.deleteBackward(nil)
        try #require(await host.steadyDrawing() != nil)
        #expect(workspace.profileDraft.displayName == name)
        #expect(!workspace.hasUnsavedProfileEdits)
        let restored = try #require(host.window.firstResponder as? NSTextView)
        #expect(field.currentEditor() === restored && restored.string == name)
        #expect(restored.selectedRange() == NSRange(location: name.utf16.count, length: 0))

        // Mutating the draft exposes unsaved edits, and invalid NIP-05 disables saving.
        workspace.profileDraft.nip05 = "not-a-valid-address"
        #expect(workspace.hasUnsavedProfileEdits)
        #expect(!workspace.isProfileNostrAddressDraftValid)
        #expect(!workspace.canSaveProfileEdits)

        workspace.profileDraft.nip05 = "alice@whitenoise.chat"
        #expect(workspace.hasUnsavedProfileEdits)
        #expect(workspace.isProfileNostrAddressDraftValid)
        #expect(workspace.canSaveProfileEdits)

        // A bare domain is the root address and is accepted too.
        workspace.profileDraft.nip05 = "whitenoise.chat"
        #expect(workspace.isProfileNostrAddressDraftValid)
        #expect(workspace.canSaveProfileEdits)

        // Discarding restores the published draft and clears unsaved edits.
        workspace.discardProfileEdits()
        #expect(!workspace.hasUnsavedProfileEdits)
        #expect(workspace.profileDraft.nip05.isEmpty)

        // Saving a renamed profile updates `workspace.activeAccount` while staying on the same
        // account ID, so MessengerShellView feeds the fresh display name to SettingsSidebarView.
        let originalAccountID = workspace.activeAccountId
        workspace.profileDraft.displayName = "Alice Updated"
        await workspace.saveProfile()
        #expect(workspace.activeAccountId == originalAccountID)
        #expect(workspace.activeAccount?.displayName == "Alice Updated")
    }

    /// No fields over a profile that could not be read. The page offers to read it again, for as long
    /// as nothing has, and coming back to it does so too.
    @Test(arguments: [false, true])
    func profilePageShowsNoFieldsForAProfileItCouldNotRead(returnsToThePage: Bool) async throws {
        let account = AccountSummaryFfi(
            label: "Alice",
            accountIdHex: String(repeating: "1", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let workspace = WorkspaceState(clientFactory: { runtime })
        await workspace.bootstrap()
        let settings = SettingsWindowCoordinator(workspace: workspace)
        settings.open(at: .profile, show: {})
        runtime.userProfileError = FakeMarmotRuntimeError.unused

        let host = HostedViewWindow(
            CurrentSettingsPage(settings: settings)
                .environment(workspace)
                .environment(SessionState())
                .environment(settings),
            size: CGSize(width: 760, height: 640)
        )
        defer { host.close() }
        func editableFields() -> Int {
            host.window.contentView.map { Self.textFields(in: $0).filter(\.isEditable).count } ?? 0
        }

        #expect(await host.settle { settings.lastError != nil && !workspace.isLoadingSettings })
        _ = await host.steadyDrawing()
        #expect(editableFields() == 0)

        if returnsToThePage {
            settings.navigate(to: .appearance)
            _ = await host.steadyDrawing()
            runtime.userProfileError = nil
            settings.navigate(to: .profile)
        } else {
            // Choosing a search result on this page, or opening Sign Out, clears the window's error.
            settings.navigate(to: .profile)
            _ = await host.steadyDrawing()
            #expect(settings.lastError == nil)
            #expect(editableFields() == 0)
            runtime.userProfileError = nil
            #expect(await host.clickLabel("Try Again"))
        }
        let isOpen = await host.settle { workspace.isProfileFormEnabled && editableFields() == 3 }
        #expect(isOpen)
    }

    // MARK: - #1108 Privacy & Notifications safe rendering

    @Test func privacyAndNotificationsViewsRenderWithoutMutatingPreferencesOrRequestingPermissions() async {
        let suiteName = "settings-profile-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let gifPreference = RemoteGIFLoadingPreference(defaults: defaults)
        let stickerPreference = StickerLoadingPreference(defaults: defaults)
        let linkPreference = LinkPreviewPreference(defaults: defaults)
        #expect(!gifPreference.automaticallyLoads)
        #expect(!stickerPreference.automaticallyLoads)
        #expect(!linkPreference.showsPreviews)

        let account = AccountSummaryFfi(
            label: "Alice",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let notificationCenter = FakeLocalNotificationCenter(status: .notDetermined)
        let workspace = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )
        await workspace.bootstrap()

        let privacyHost = HostedViewWindow(
            PrivacySecuritySettingsView(
                model: .preview(),
                gifPreference: gifPreference,
                stickerPreference: stickerPreference,
                linkPreviewPreference: linkPreference
            )
            .environment(workspace),
            size: CGSize(width: 560, height: 700)
        )
        defer { privacyHost.close() }
        _ = await privacyHost.steadyDrawing()

        let notificationsHost = HostedViewWindow(
            NotificationsSettingsView().environment(workspace),
            size: CGSize(width: 560, height: 560)
        )
        defer { notificationsHost.close() }
        _ = await notificationsHost.steadyDrawing()
        await workspace.refreshNotificationPermissionState()

        #expect(!gifPreference.automaticallyLoads)
        #expect(!stickerPreference.automaticallyLoads)
        #expect(!linkPreference.showsPreviews)
        #expect(!notificationCenter.didRequestAuthorization)
        #expect(workspace.notificationAuthorizationStatus == .notDetermined)
        #expect(!workspace.notificationSettings.localNotificationsEnabled)
        #expect(!workspace.notificationSettings.nativePushEnabled)
    }

    /// Issue #1051: macOS does not register for Apple push notifications, so Settings →
    /// Notifications must not expose a non-functional Native push switch or mention native push.
    @Test func notificationsPageOmitsNonFunctionalNativePushSwitch() async {
        let account = AccountSummaryFfi(
            label: "Alice",
            accountIdHex: "4444444444444444444444444444444444444444444444444444444444444444",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = NotificationSettingsFfi(
            accountRef: account.label,
            accountIdHex: account.accountIdHex,
            localNotificationsEnabled: true,
            nativePushEnabled: false
        )
        let workspace = WorkspaceState(
            localNotificationCenter: FakeLocalNotificationCenter(status: .authorized),
            clientFactory: { runtime }
        )
        await workspace.bootstrap()
        await workspace.loadSettingsData()

        let host = HostedViewWindow(
            NotificationsSettingsView()
                .environment(workspace)
                .environment(\.locale, Locale(identifier: "en")),
            size: CGSize(width: 560, height: 700)
        )
        defer { host.close() }
        _ = await host.steadyDrawing()

        guard let drawing = host.snapshot() else {
            Issue.record("Expected snapshot of NotificationsSettingsView")
            return
        }
        #expect(DrawnText.contains("Local notifications", in: drawing))
        #expect(!DrawnText.contains("Native push", in: drawing))
        #expect(!DrawnText.contains("Without native push", in: drawing))
    }

    /// The Notifications page keeps its footers and preview example selectable, like the rest of
    /// Settings, but never disables a section around them. A section's enabled state flips while the
    /// page loads and whenever the app reactivates, and a click on selectable text inside it at that
    /// moment hung the app: AppKit's selection mouse tracking never returns once its field is
    /// disabled under it. With permission not yet asked every control on the page is disabled, so
    /// any selectable field drawn disabled here sits under a disabled section.
    @Test func notificationsPageNeverDisablesSelectableText() async {
        let account = AccountSummaryFfi(
            label: "Alice",
            accountIdHex: "3333333333333333333333333333333333333333333333333333333333333333",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let workspace = WorkspaceState(
            localNotificationCenter: FakeLocalNotificationCenter(status: .notDetermined),
            clientFactory: { runtime }
        )
        await workspace.bootstrap()

        let host = HostedViewWindow(
            NotificationsSettingsView()
                .environment(workspace)
                .textSelection(.enabled),
            size: CGSize(width: 560, height: 700)
        )
        defer { host.close() }
        _ = await host.steadyDrawing()

        let texts = Self.renderedTexts(in: host.window.contentView!)
        let selectable = texts.filter(\.isSelectable)
        let disabledSelectable = selectable.filter { !$0.isEnabled }.map(\.text)
        #expect(!selectable.isEmpty, "The page's text should stay selectable; texts: \(texts)")
        #expect(disabledSelectable.isEmpty, "Selectable text inside a disabled section: \(disabledSelectable)")
    }

    /// A switch's label is part of the control, never a selectable field beside it, even when an
    /// ancestor turns text selection on for everything below it. The plain `Text` is the positive
    /// control: it proves the probe sees selectable text on this runtime, so an empty result can
    /// never pass for a label that merely went unnoticed.
    @Test func toggleLabelIsNotSelectableUnderTheAppWideSelectionDefault() async {
        let host = HostedViewWindow(
            Form {
                WNToggle("Local notifications", systemImage: "bell.badge", isOn: .constant(true))
                WNToggle("Checkbox option", isOn: .constant(false), presentation: .checkbox)
                Text(verbatim: "Selectable control text")
            }
            .formStyle(.grouped)
            .textSelection(.enabled),
            size: CGSize(width: 420, height: 200)
        )
        defer { host.close() }
        _ = await host.steadyDrawing()

        let texts = Self.renderedTexts(in: host.window.contentView!)
        let selectable = texts.filter(\.isSelectable)
        #expect(
            selectable.count == 1,
            "Only the control text should be selectable, not a toggle label; texts: \(texts)"
        )
    }

    /// The Settings menu is navigation, not text: no I-beam over a row, even under the app-wide
    /// `.textSelection(.enabled)`. The version footer under the list stays copyable, and is the
    /// positive control: the one selectable text on the page.
    @Test func settingsMenuRowsAreNotSelectable() async {
        let workspace = WorkspaceState.preview()
        let coordinator = SettingsWindowCoordinator(workspace: workspace)
        let host = HostedViewWindow(
            SettingsSidebarView(
                coordinator: coordinator,
                account: AccountItem.samples[0],
                devicesAvailable: true,
                isAccountMutationInProgress: false,
                preferredLocale: .current
            )
            .environment(workspace)
            .textSelection(.enabled),
            // Tall enough for the whole list: the version is its last item (M-99), and a row the
            // list has scrolled out of view is never drawn.
            size: CGSize(width: 260, height: 1_000)
        )
        defer { host.close() }
        _ = await host.steadyDrawing()

        let texts = Self.renderedTexts(in: host.window.contentView!)
        let selectable = texts.filter(\.isSelectable)
        #expect(selectable.count == 1, "Only the version footer should be selectable, not a menu row; texts: \(texts)")
    }

    /// Guard the `renderedTexts(in:)` probe itself across AppKit view backings using a hosted
    /// SwiftUI form with both an enabled section and a `.disabled(true)` section:
    /// - On macOS 15–26 (where SwiftUI backs selectable `Text` with `NSTextField` and disabling a
    ///   section triggers the AppKit mouse-tracking hang), the hosted disabled section MUST report
    ///   `isEnabled == false` while the enabled section reports `isEnabled == true`.
    /// - On macOS 27+ (where SwiftUI decoupled selectable `Text` from `NSControl` into
    ///   `AppKitTextInteractionView`), the runtime no longer exposes a disabled control state on
    ///   selectable `Text`: verify no disabled `NSTextField` backs the hosted disabled section,
    ///   verify enabled selectable `Text` reports `isEnabled == true` (not `NSView`'s default
    ///   `isAccessibilityEnabled() == false`), and still verify a disabled selectable `NSTextField`
    ///   reports `isEnabled == false`.
    @Test func renderedTextsProbeDistinguishesEnabledSelectableTextAndDisabledTextField() async {
        let host = HostedViewWindow(
            Form {
                Section {
                    Text(verbatim: "Enabled selectable text")
                }
                Section {
                    Text(verbatim: "Disabled selectable text")
                }
                .disabled(true)
            }
            .formStyle(.grouped)
            .textSelection(.enabled),
            size: CGSize(width: 420, height: 220)
        )
        defer { host.close() }
        _ = await host.steadyDrawing()

        let contentView = host.window.contentView!
        let hosted = Self.renderedTexts(in: contentView)
        let enabledEntry = hosted.first { $0.text.contains("Enabled selectable text") }
        let disabledEntry = hosted.first { $0.text.contains("Disabled selectable text") }
        #expect(
            enabledEntry?.isSelectable == true && enabledEntry?.isEnabled == true,
            "Enabled selectable Text must report isSelectable && isEnabled; texts: \(hosted)"
        )
        #expect(
            disabledEntry?.isSelectable == true,
            "Hosted disabled section text must still be discovered by the probe; texts: \(hosted)"
        )

        let usesTextFieldBacking = Self.textFields(in: contentView).contains {
            $0.stringValue.contains("Disabled selectable text")
        }
        if usesTextFieldBacking {
            #expect(
                disabledEntry?.isEnabled == false,
                "On NSTextField-backed runtimes (macOS 15–26), a disabled section must report isEnabled == false; texts: \(hosted)"
            )
        } else {
            let disabledTextFields = Self.textFields(in: contentView).filter { $0.isSelectable && !$0.isEnabled }
            #expect(
                disabledTextFields.isEmpty,
                "AppKitTextInteractionView-backed runtimes must not leave a disabled selectable NSTextField behind"
            )
            #expect(
                disabledEntry?.isEnabled == true,
                "AppKitTextInteractionView is non-NSControl and stays interactive under .disabled(true); texts: \(hosted)"
            )
        }

        let disabledField = NSTextField(labelWithString: "Disabled selectable field")
        disabledField.isSelectable = true
        disabledField.isEnabled = false
        let probedField = Self.renderedTexts(in: disabledField)
        #expect(probedField.count == 1)
        #expect(probedField.first?.isSelectable == true)
        #expect(probedField.first?.isEnabled == false)

        let textView = NSTextView()
        textView.string = "Selectable text view"
        textView.isSelectable = true
        let probedTextView = Self.renderedTexts(in: textView)
        #expect(probedTextView.count == 1)
        #expect(probedTextView.first?.isSelectable == true)
        #expect(probedTextView.first?.isEnabled == true)
    }

    // MARK: - Helpers

    private struct ProfileCardFixture: View {
        let workspace: WorkspaceState
        let coordinator: SettingsWindowCoordinator
        let locale: Locale

        var body: some View {
            if let account = workspace.activeAccount {
                SettingsSidebarView(
                    coordinator: coordinator, account: account, devicesAvailable: true,
                    isAccountMutationInProgress: workspace.isAccountMutationInProgress,
                    preferredLocale: locale, signedInAccounts: workspace.signedInAccounts,
                    onSelectAccount: workspace.selectAccount
                )
                .environment(workspace)
                .environment(\.locale, locale)
            }
        }
    }

    /// One run of text the hosted view draws, whichever AppKit view backs it.
    private struct RenderedText: CustomStringConvertible {
        let text: String
        let isSelectable: Bool
        let isEnabled: Bool

        var description: String {
            "\"\(text)\"\(isSelectable ? " selectable" : "")\(isEnabled ? "" : " disabled")"
        }
    }

    /// Every rendered text under `view`. SwiftUI draws static `Text` as an `NSTextField` through
    /// macOS 26, but macOS 27 backs selectable `Text` with `AppKitTextInteractionView`, a plain
    /// `NSView` that exists only for selection, so a probe that knows only `NSTextField` finds
    /// nothing there. A recognised text view is one record; its subviews are not walked.
    ///
    /// `NSView`'s default `isAccessibilityEnabled()` returns `false` on non-`NSControl` views that
    /// do not expose `AXEnabled` (including both `NSTextView` and macOS 27's
    /// `AppKitTextInteractionView`), so only `NSControl` backings can report a disabled control
    /// state.
    private static func renderedTexts(in view: NSView) -> [RenderedText] {
        if let field = view as? NSTextField {
            return [RenderedText(text: field.stringValue, isSelectable: field.isSelectable, isEnabled: field.isEnabled)]
        }
        if let textView = view as? NSTextView {
            return [
                RenderedText(
                    text: textView.string,
                    isSelectable: textView.isSelectable,
                    isEnabled: textView.isSelectable || textView.isEditable
                )
            ]
        }
        // macOS 27's interaction view is a plain `NSView`, not a control: it reports
        // `isAccessibilityEnabled() == false` for every text, under `.disabled(true)` or not, so it
        // carries no enabled state to read. It counts as enabled; the disabled check holds where a
        // selectable `NSTextField` backs the text.
        if NSStringFromClass(type(of: view)).contains("TextInteraction") {
            return [
                RenderedText(
                    text: accessibleText(of: view),
                    isSelectable: true,
                    isEnabled: (view as? NSControl)?.isEnabled ?? true
                )
            ]
        }
        return view.subviews.flatMap(renderedTexts(in:))
    }

    private static func accessibleText(of view: NSView) -> String {
        if let value = view.accessibilityValue() as? String, !value.isEmpty { return value }
        if let value = view.accessibilityValue() as? NSAttributedString, value.length > 0 { return value.string }
        if let label = view.accessibilityLabel(), !label.isEmpty { return label }
        return view.accessibilityTitle() ?? ""
    }

    private static func textFields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(textFields(in:))
    }

    private static func tableView(in view: NSView) -> NSTableView? {
        if let tableView = view as? NSTableView { return tableView }
        for subview in view.subviews {
            if let found = tableView(in: subview) { return found }
        }
        return nil
    }
}

/// The Settings window's detail pane, following the window through its pages.
private struct CurrentSettingsPage: View {
    let settings: SettingsWindowCoordinator

    var body: some View {
        SettingsPanelView(model: .preview(), deviceLinking: .preview(), page: settings.page)
    }
}
