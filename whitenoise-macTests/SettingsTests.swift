//
//  SettingsTests.swift
//  whitenoise-macTests
//
//  The Settings pages: profile, keys, relays, notifications, privacy and security,
//  telemetry, launch at login, and the preferences the rest of the app reads.
//
//  Split out of `whitenoise_macTests.swift` verbatim: every test body below is the
//  one that lived in that file, moved rather than rewritten.
//

import AppKit
import Combine
import CryptoKit
import Darwin
import Foundation
import ImageIO
import MarmotKit
import Observation
import SwiftUI
import Testing
import UniformTypeIdentifiers
import UserNotifications
import os

@testable import whitenoise_mac

struct SettingsTests: WorkspaceTestSupport {
    /// Email Support is a `mailto:` link, which the untrusted-Markdown policy drops. The Settings
    /// window's link handler must still hand it, and the website, to the system, while every other
    /// link keeps going through that policy.
    @MainActor
    @Test func settingsWindowOpensItsOwnSupportLinks() {
        let state = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        let discarded = String(describing: OpenURLAction.Result.discarded)
        let systemAction = String(describing: OpenURLAction.Result.systemAction)
        func open(_ url: URL) -> String {
            String(describing: SupportLinks.openInSettingsWindow(url, messageLink: state.handleMessageLinkOpen))
        }

        // The precondition the fix answers: the message policy alone discards Email Support.
        #expect(String(describing: state.handleMessageLinkOpen(SupportLinks.email)) == discarded)

        #expect(open(SupportLinks.email) == systemAction)
        #expect(open(SupportLinks.website) == systemAction)
        // A peer-controlled mailto (or any other scheme) is still dropped.
        #expect(open(URL(string: "mailto:someone@example.com")!) == discarded)
        #expect(open(URL(string: "file:///etc/passwd")!) == discarded)
    }

    /// The active profile's avatar matches the app's other identity rows rather than shrinking
    /// below the chat list's identity size.
    @MainActor
    @Test func settingsProfileAvatarMatchesTheAppsOtherIdentityRows() throws {
        #expect(MessagesLayout.settingsProfileAvatarSize == MessagesLayout.chatRowAvatarSize)
        #expect(MessagesLayout.settingsProfileAvatarSize > 34)
    }

    @MainActor
    @Test func privateKeyExportAsksForADestinationBeforeItRevealsAnything() async throws {
        // The order is the contract. `revealNsec` is an audited call that downgrades the core's
        // audit data mode for the account, so a save panel the reader cancels must not have cost
        // them that. Cancelling is modelled as a nil from the picker; the assertion is that the
        // runtime was never asked for the key.
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let state = WorkspaceState(
            privateKeyExportDestinationPicker: { _, _ in nil },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        let didExport = await state.exportActiveAccountPrivateKey(.raw)

        #expect(!didExport)
        #expect(runtime.revealNsecCallCount == 0)
        #expect(state.lastError == nil)
        #expect(!state.isExportingPrivateKey)
    }

    @MainActor
    @Test func privateKeyExportWritesTheChosenKindToTheChosenFile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-key-export-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        var requestedFilenames: [String] = []
        var requestedTypes: [UTType] = []
        var nextDestination = root.appendingPathComponent("encrypted.txt")
        let state = WorkspaceState(
            privateKeyExportDestinationPicker: { filename, contentType in
                requestedFilenames.append(filename)
                requestedTypes.append(contentType)
                return nextDestination
            },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        #expect(await state.exportActiveAccountPrivateKey(.encrypted, passphrase: "a long passphrase"))
        #expect(runtime.exportEncryptedSecretKeyCallCount == 1)
        #expect(runtime.revealNsecCallCount == 0)
        #expect(try String(contentsOf: nextDestination, encoding: .utf8) == "ncryptsec1fake\n")

        nextDestination = root.appendingPathComponent("raw.txt")
        #expect(await state.exportActiveAccountPrivateKey(.raw))
        #expect(runtime.revealNsecCallCount == 1)
        #expect(try String(contentsOf: nextDestination, encoding: .utf8) == "nsec1fake\n")

        // The panel is offered the localized name for the kind being written, not one name for
        // both — a raw key and an encrypted one landing in the same folder must not collide.
        #expect(
            requestedFilenames == [
                L10n.string("White Noise Encrypted Private Key"), L10n.string("White Noise Private Key"),
            ])
        #expect(requestedTypes == [.plainText, .plainText])
        #expect(!state.isExportingPrivateKey)
    }

    @MainActor
    @Test func privateKeyExportRefusesAnAccountWithNoLocalKey() async throws {
        // A watch-only or external-signer account has nothing here to write, and the Profile Keys
        // page hides the Export group for it. This is the same rule one level down, so a future
        // call site cannot reach the save panel for a key that does not exist.
        let watchOnly = AccountSummaryFfi(
            label: "Watch Only",
            accountIdHex: String(repeating: "c", count: 64),
            localSigning: false,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [watchOnly])
        var didAskForDestination = false
        let state = WorkspaceState(
            privateKeyExportDestinationPicker: { _, _ in
                didAskForDestination = true
                return nil
            },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        #expect(!(await state.exportActiveAccountPrivateKey(.raw)))
        #expect(!didAskForDestination)
        #expect(runtime.revealNsecCallCount == 0)
    }

    @MainActor
    @Test func privateKeyExportRefusesToWriteWhenTheActiveAccountMovedUnderThePanel() async throws {
        // The injected picker stands exactly where `NSSavePanel.runModal()` would, and a modal
        // panel spins a nested run loop that drains the main queue — so main-actor work queued
        // before it opened can resume while it is up and reselect the active identity. Switching
        // the account from inside the picker reproduces that window precisely.
        //
        // What must not happen is the export continuing against whoever is active *now*: the key
        // material is fetched from `activeAccount`, so a moved identity would write the wrong
        // account's private key into a file the reader asked for while looking at another. The
        // guard sits before the fetch, so nothing is revealed and no audited call is made either.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("whitenoise-key-export-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("key.txt")

        let other = AccountSummaryFfi(
            label: "Second Account",
            accountIdHex: String(repeating: "d", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount(), other])
        var state: WorkspaceState!
        var switchedTo: String?
        state = WorkspaceState(
            privateKeyExportDestinationPicker: { _, _ in
                // Answer the panel *and* move the identity, in that order.
                if let next = state.accounts.first(where: { $0.id != state.activeAccountId })?.id {
                    state.activeAccountId = next
                    switchedTo = next
                }
                return destination
            },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        let didExport = await state.exportActiveAccountPrivateKey(.raw)

        #expect(switchedTo != nil, "the picker must actually have moved the active account")
        #expect(!didExport)
        // Nothing fetched: the guard is ahead of both key helpers, so `revealNsec` — the audited
        // call that downgrades the account's audit data mode — never ran.
        #expect(runtime.revealNsecCallCount == 0)
        #expect(runtime.exportEncryptedSecretKeyCallCount == 0)
        // And nothing written, which is the part that would have been a key on disk under the
        // wrong identity.
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(!state.isExportingPrivateKey)
    }

    @Test func settingsPageSidebarLabelsFollowRequestedLocale() {
        // Regression: the settings sidebar rows kept the previous language after a switch on
        // the Appearance page because their labels resolved the preference through a cache
        // SwiftUI cannot observe. The labels are locale-parameterized so the rows re-render
        // from the `\.locale` environment value instead of needing a navigation round trip.
        let spanish = Locale(identifier: AppLanguage.spanish.rawValue)
        let german = Locale(identifier: AppLanguage.german.rawValue)

        #expect(SettingsPage.preferences.title(in: german) == "Voreinstellungen")
        #expect(SettingsPage.appearance.title(in: spanish) == "Apariencia")
        #expect(SettingsPage.overview.title(in: spanish) == "Configuración")
    }

    @Test func settingsDrawerLocalizesThroughEnvironmentLocale() throws {
        // The re-render on a language switch comes from a SwiftUI dependency, which only a
        // source contract can guard: the shipped sidebar rows must read `\.locale` and
        // localize through it. Dropping the read reintroduces the stale-label bug.
        let categoryLabelSource = try SourceContract.declaration("SettingsSidebarCategoryLabel")
        let destructiveSectionSource = try SourceContract.declaration("SettingsSidebarDestructiveSection")

        for viewSource in [categoryLabelSource, destructiveSectionSource] {
            let normalized = viewSource.components(separatedBy: .whitespacesAndNewlines).joined()
            #expect(normalized.contains("@Environment(\\.locale)privatevarlocale"))
        }
        #expect(categoryLabelSource.contains("page.title(in: locale)"))
        #expect(destructiveSectionSource.contains("L10n.string(\"Sign Out…\", locale: locale)"))
    }

    @MainActor
    @Test func webProfileImageSelectionCopiesPreparedImageToPublicBlossom() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let imageSourceLoader = FakeGroupImageSourceLoader(
            response: try Self.testPNGData(width: 64, height: 64)
        )
        let result = GroupImageSearchResult(
            id: "profile-1",
            title: "Portrait",
            imageURL: "https://example.com/portrait.png",
            thumbnailURL: nil,
            creator: nil,
            license: nil,
            attribution: nil,
            sourceURL: nil,
            width: 64,
            height: 64
        )
        let state = WorkspaceState(
            groupImageSearchClient: FakeGroupImageSearchClient(results: [result]),
            groupImageSourceLoader: imageSourceLoader,
            clientFactory: { runtime }
        )

        await state.bootstrap()
        state.showProfileImagePicker()
        let search = WebImageSearchViewModel(client: state.groupImageSearchClient)
        search.query = "portrait"
        await search.search()?.value
        #expect(search.results == [result])

        try await state.setProfileImage(
            croppedImageData: AvatarImageCropSource.data(for: result, using: imageSourceLoader)
        )

        #expect(await imageSourceLoader.requestedURLs == [URL(string: result.imageURL)!])
        #expect(runtime.uploadedProfileImageData?.isEmpty == false)
        #expect(runtime.uploadedProfileImageMediaType == "image/jpeg")
        #expect(runtime.uploadedProfileImageBlossomServer == nil)
        #expect(state.profileDraft.picture == runtime.uploadedProfileImageURL)
        // The avatar draws `sanitizedPictureURL`, not `picture`. Asserting only the raw string
        // leaves the form free to show initials for an image that uploaded perfectly well.
        #expect(state.profileDraft.sanitizedPictureURL?.absoluteString == runtime.uploadedProfileImageURL)
        #expect(!state.isProfileImagePickerPresented)
    }

    @MainActor
    @Test func localProfileImageSelectionCopiesPreparedImageToPublicBlossom() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("profile-image-\(UUID().uuidString)")
            .appendingPathExtension("png")
        try Self.testPNGData(width: 80, height: 60).write(to: imageURL)
        defer { try? FileManager.default.removeItem(at: imageURL) }

        await state.bootstrap()
        state.showProfileImagePicker()
        try await state.setProfileImage(croppedImageData: AvatarImageCropSource.data(fromFileURL: imageURL))

        #expect(runtime.uploadedProfileImageData?.isEmpty == false)
        #expect(runtime.uploadedProfileImageMediaType == "image/jpeg")
        #expect(state.profileDraft.picture == runtime.uploadedProfileImageURL)
        #expect(state.profileDraft.sanitizedPictureURL?.absoluteString == runtime.uploadedProfileImageURL)
        #expect(!state.isProfileImagePickerPresented)
    }

    /// Setting a profile picture hands the uploaded bytes to the image loader under the URL the
    /// upload returned. Without it every own-account avatar — the form's own, the account rail
    /// beside the chat list, the switcher — takes the new URL at once and draws initials until
    /// Blossom serves back the image the app had just finished sending it.
    @MainActor
    @Test func profileImageUploadPrimesTheAvatarLoaderWithTheUploadedBytes() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("profile-image-\(UUID().uuidString)")
            .appendingPathExtension("png")
        try Self.testPNGData(width: 80, height: 60).write(to: imageURL)
        defer { try? FileManager.default.removeItem(at: imageURL) }
        let pictures = ProfileImageLoader(decoder: RemoteImageLoader())

        await state.bootstrap()
        state.showProfileImagePicker()
        try await ProfileImageLoader.$shared.withValue(pictures) {
            try await state.setProfileImage(croppedImageData: AvatarImageCropSource.data(fromFileURL: imageURL))
        }

        let uploaded = try #require(runtime.uploadedProfileImageData)
        let published = try #require(RemoteImageURLPolicy.sanitizedURL(from: state.profileDraft.picture))
        #expect(published.absoluteString == runtime.uploadedProfileImageURL)
        #expect(uploaded.isEmpty == false)
        // The test host installs no runtime, so only the primed bytes can draw this picture.
        #expect(await pictures.image(for: published, maxPixelSize: 32) != nil)
    }

    /// Same for the sign-up path, where the bytes have been drawing the pane's avatar all along:
    /// the rail must not lose the picture at the moment the account appears in it.
    @MainActor
    @Test func signUpProfileImageUploadPrimesTheAvatarLoaderWithTheUploadedBytes() async throws {
        let created = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: false,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [], createdAccount: created)
        let state = WorkspaceState(clientFactory: { runtime })
        let imageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("signup-image-\(UUID().uuidString)")
            .appendingPathExtension("png")
        try Self.testPNGData(width: 80, height: 60).write(to: imageURL)
        defer { try? FileManager.default.removeItem(at: imageURL) }
        let pictures = ProfileImageLoader(decoder: RemoteImageLoader())

        await state.bootstrap()
        state.authenticationMode = .signUp
        state.prepareProfileImageDestination(.signUpDraft)
        try await state.setProfileImage(croppedImageData: AvatarImageCropSource.data(fromFileURL: imageURL))
        let staged = try #require(state.signUpDraft.image)
        state.signUpDraft.displayName = "Pepi"
        state.signUpDraft.about = "Hola"

        await ProfileImageLoader.$shared.withValue(pictures) { await state.completeSignUp() }

        #expect(state.lastError == nil)
        // The photo is the one reason a sign-up publishes after creating the identity: its URL
        // only exists once the account key can sign the upload.
        #expect(runtime.initialProfileArguments.map(\.displayName) == ["Pepi"])
        #expect(runtime.initialProfileArguments.map(\.about) == ["Hola"])
        #expect(runtime.publishUserProfileCallCount == 1)
        #expect(runtime.lastPublishedProfile?.displayName == "Pepi")
        #expect(runtime.lastPublishedProfile?.about == "Hola")
        #expect(runtime.lastPublishedProfile?.picture == runtime.uploadedProfileImageURL)
        let published = try #require(RemoteImageURLPolicy.sanitizedURL(from: runtime.uploadedProfileImageURL))
        #expect(staged.data.isEmpty == false)
        // The test host installs no runtime, so only the primed bytes can draw this picture.
        #expect(await pictures.image(for: published, maxPixelSize: 32) != nil)
    }

    /// A second picture committed while the first is still saving is refused with an error the
    /// crop editor stays open over — not dropped with a return the editor reads as "saved".
    @MainActor
    @Test func aProfileImageCommittedWhileAnotherIsSavingIsRefusedAsBusy() async throws {
        let state = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: []) })
        await state.bootstrap()
        state.authenticationMode = .signUp
        state.prepareProfileImageDestination(.signUpDraft)
        let croppedImageData = try Self.testPNGData(width: 64, height: 64)

        state.isUploadingProfileImage = true
        await #expect(throws: AvatarImageCropper.CommitError.busy) {
            try await state.setProfileImage(croppedImageData: croppedImageData)
        }
        #expect(state.signUpDraft.image == nil)

        state.isUploadingProfileImage = false
        try await state.setProfileImage(croppedImageData: croppedImageData)
        #expect(state.signUpDraft.image != nil)
    }

    @MainActor
    @Test func settingsWindowOpensWithoutChangingConversationOrDraft() throws {
        let state = WorkspaceState.preview()
        let router = SettingsWindowCoordinator(workspace: state)
        let chat = try #require(state.selectedChat)
        state.draftText = "Half-written message"

        router.open()

        #expect(router.page == .profile)
        #expect(router.accountID == state.activeAccountId)
        #expect(state.selection == .chat(chat.id))
        #expect(state.draftText == "Half-written message")
    }

    @MainActor
    @Test func settingsHistoryStepsBackAndForwardThroughVisitedPages() {
        // The coordinator holds its workspace weakly; keep it alive through the last assertion.
        let workspace = WorkspaceState.preview()
        defer { withExtendedLifetime(workspace) {} }
        let router = SettingsWindowCoordinator(workspace: workspace)
        router.open(show: {})
        router.navigate(to: .relays)
        router.navigate(to: .appearance)
        router.navigate(to: .notifications)

        router.goBack()
        #expect(router.page == .appearance)
        router.goBack()
        #expect(router.page == .relays)
        router.goForward()
        #expect(router.page == .appearance)

        // A new page after going back starts a new branch, as in a browser.
        router.navigate(to: .storage)
        #expect(!router.canGoForward)
        router.goBack()
        #expect(router.page == .appearance)

        // Delete Profile stays out of history, and returning to the page before it leaves Back
        // pointing somewhere else rather than at the page already shown.
        router.navigate(to: .deleteProfile)
        router.navigate(to: .appearance)
        #expect(router.backHistory.last?.page != .appearance)
        #expect(!router.backHistory.contains { $0.page == .deleteProfile })
    }

    @MainActor
    @Test func settingsHistoryLeadsToTheRelayListOnceARelayIsGone() {
        // A relay's detail is a step in the window's history. Once the relay is gone (Restore
        // Defaults, or a removal from another device) neither the open step nor Back may land on a
        // detail with nothing to draw under the old relay's title.
        let workspace = WorkspaceState.preview()
        defer { withExtendedLifetime(workspace) {} }
        let router = SettingsWindowCoordinator(workspace: workspace)
        router.open(show: {})
        router.navigate(to: .relays)
        router.relaysDidChange(listing: ["wss://a.example", "wss://b.example"])
        router.show(.relay(id: "wss://a.example", name: "a.example"))
        #expect(router.parentPage == .relays)

        router.relaysDidChange(listing: ["wss://b.example"])
        #expect(router.location == SettingsLocation(page: .relays))

        router.show(.relay(id: "wss://b.example", name: "b.example"))
        router.navigate(to: .appearance)
        router.relaysDidChange(listing: [])
        router.goBack()
        #expect(router.location == SettingsLocation(page: .relays))
        // The list the gone relay fell back to is not offered a second time.
        router.goBack()
        #expect(router.location == SettingsLocation(page: .profile))
    }

    @MainActor
    @Test func settingsReopensAtLastPageWithFreshHistoryButNeverAtDeleteProfile() async throws {
        let runtime = FakeMarmotRuntime(accounts: [desktopAccount()])
        let workspace = WorkspaceState(clientFactory: { runtime })
        // The coordinator references its workspace weakly, including after the last window closes.
        defer { withExtendedLifetime(workspace) {} }
        await workspace.bootstrap()
        let session = SessionState()
        await session.activate(account: workspace.activeAccount, runtime: runtime, connectivityAvailable: true)
        try #require(session.accountScope != nil)
        let router = SettingsWindowCoordinator(workspace: workspace)
        func showSettingsWindow() -> HostedViewWindow {
            HostedViewWindow(
                SettingsWindowView(coordinator: router, workspace: workspace, session: session),
                size: MessagesLayout.settingsWindowSize)
        }

        // AppKit registers the window synchronously. Restore the previous identity before
        // yielding the main actor so another window's queued focus request keeps its own target.
        do {
            let originalWindow = SettingsWindowIdentity.window
            defer { SettingsWindowIdentity.window = originalWindow }

            // A restored window adopts its account without the menu sending an open action.
            let first = showSettingsWindow()
            #expect(router.isPresented)
            router.navigate(to: .relays)
            router.navigate(to: .appearance)
            #expect(router.canGoBack)
            first.close()
            #expect(!router.isPresented)

            let reopened = showSettingsWindow()
            #expect(reopened.window.toolbarStyle == .unified)
            #expect(router.page == .appearance)
            #expect(!router.canGoBack)
            #expect(!router.canGoForward)
            router.navigate(to: .deleteProfile)
            reopened.close()
            #expect(!router.isPresented)

            let restored = showSettingsWindow()
            #expect(router.page == .profile)
            #expect(!router.canGoBack)
            router.navigate(to: .deleteProfile)
            restored.close()

            router.open(show: {})
            #expect(router.page == .profile)
            #expect(!router.canGoBack)
        }
        await session.deactivate()
    }

    @MainActor
    @Test func addProfileLeavesAnExistingMainWindowPromptInFront() {
        let state = WorkspaceState.preview()
        let router = SettingsWindowCoordinator(workspace: state)
        var mainRequests = 0
        router.installPresentationActions(showSettings: {}, showMain: { mainRequests += 1 })
        router.open(at: .relays)
        state.isImprovementsPromptPresented = true

        router.beginAddProfile()

        #expect(mainRequests == 1)
        #expect(router.page == .relays)
        #expect(router.isPresented)
        #expect(state.isImprovementsPromptPresented)
        #expect(state.phase == .ready)
    }

    @MainActor
    @Test(arguments: [false, true])
    func addProfileKeepsTheSheetThroughSetup(returnsToSignedOutProfile: Bool) async throws {
        let state = WorkspaceState.preview()
        let nextAccount: AccountItem
        if returnsToSignedOutProfile {
            nextAccount = try #require(state.activeAccount)
            state.accountRoster.markSignedOut(accountId: nextAccount.id)
        } else {
            nextAccount = try #require(state.signedInAccounts.first { $0.id != state.activeAccountId })
        }
        let sheet = AddProfileSheetModel()
        sheet.begin(in: state)
        #expect(!sheet.showsNewProfileSetup(in: state))

        // Sign-in installs the identity before its account-scoped checkpoint arrives.
        if returnsToSignedOutProfile {
            try await state.accountRoster.reload(from: FakeMarmotRuntime(accounts: []), including: nextAccount)
        }
        state.activeAccountId = nextAccount.id
        sheet.synchronize(with: state)
        #expect(sheet.isPresented(in: state))
        // The same identity change could come from an unlink or a partially completed Sign Up.
        #expect(!sheet.showsNewProfileSetup(in: state))
        let presentationID = try #require(sheet.presentationID)
        sheet.didFinishSignIn(in: state, presentationID: presentationID)
        #expect(sheet.showsNewProfileSetup(in: state))

        state.phase = .ready
        sheet.synchronize(with: state)
        #expect(!sheet.isPresented(in: state))
    }

    @MainActor
    @Test func addProfileRejectsAnOlderSheetAndAProfileSignedOutDuringSetup() throws {
        let state = WorkspaceState.preview()
        let sheet = AddProfileSheetModel()
        sheet.begin(in: state)
        let oldPresentation = try #require(sheet.presentationID)
        state.leaveAccountOnboarding(returningToSettings: false)
        sheet.synchronize(with: state)

        sheet.begin(in: state)
        sheet.didFinishSignIn(in: state, presentationID: oldPresentation)
        #expect(!sheet.showsNewProfileSetup(in: state))
        #expect(sheet.coversOrigin(in: state))

        let other = try #require(state.signedInAccounts.first { $0.id != state.activeAccountId })
        let currentPresentation = try #require(sheet.presentationID)
        state.activeAccountId = other.id
        sheet.didFinishSignIn(in: state, presentationID: currentPresentation)
        #expect(sheet.showsNewProfileSetup(in: state))
        state.accountRoster.markSignedOut(accountId: other.id)
        #expect(sheet.isPresented(in: state))
        #expect(!sheet.showsNewProfileSetup(in: state))
    }

    @MainActor
    @Test func addProfileCancelReturnsToTheOriginatingPageAndKeepsTheDraft() throws {
        let state = WorkspaceState.preview()
        let router = SettingsWindowCoordinator(workspace: state)
        let accountID = try #require(state.activeAccountId)
        let chat = try #require(state.selectedChat)
        var openedPages: [SettingsPage] = []
        var mainWindowRequests = 0
        let addProfile = AddProfileSheetModel()
        router.installAddProfileAction { addProfile.begin(in: state) }
        router.installPresentationActions(
            showSettings: { [weak router] in if let router { openedPages.append(router.page) } },
            showMain: { mainWindowRequests += 1 }
        )
        state.draftText = "Keep this draft"
        router.open(at: .manageStorage)
        router.show(.largestAttachments)
        #expect(router.parentPage == .storage)

        router.beginAddProfile()
        #expect(state.phase == .onboarding)
        // Settings' Add Profile opens the sheet over the main window, not the full-window welcome,
        // even though the window actions were reinstalled after the add-profile action.
        #expect(addProfile.isPresented(in: state))
        #expect(router.accountID == nil)
        #expect(mainWindowRequests == 1)
        router.open(at: .profile)
        #expect(openedPages == [.manageStorage])

        state.leaveAccountOnboarding()
        #expect(openedPages == [.manageStorage, .manageStorage])
        #expect(router.accountID == accountID)
        // The step and the history come back with the page (M-58).
        #expect(router.location == SettingsLocation(page: .manageStorage, step: .largestAttachments))
        router.goBack()
        #expect(router.location == SettingsLocation(page: .manageStorage))
        #expect(state.selection == .chat(chat.id))
        #expect(state.draftText == "Keep this draft")
    }

    @MainActor
    @Test func losingTheOriginatingAccountDropsTheAddProfileReturn() throws {
        let state = WorkspaceState.preview()
        let router = SettingsWindowCoordinator(workspace: state)
        let original = try #require(state.activeAccount)
        let survivor = try #require(state.signedInAccounts.first(where: { $0.id != original.id }))
        var openRequests = 0
        router.installPresentationActions(showSettings: { openRequests += 1 }, showMain: {})
        router.open(at: .relays)
        router.beginAddProfile()

        state.accountRoster.markSignedOut(accountId: original.id)
        state.activeAccountId = nil
        router.synchronize()
        state.leaveAccountOnboarding()
        #expect(router.accountID == nil)
        #expect(router.pendingPage == nil)
        #expect(openRequests == 1)

        state.selectAccountFromSettings(survivor)
        #expect(state.activeAccountId == survivor.id)
        #expect(router.accountID == nil)
        #expect(openRequests == 1)
    }

    /// Profile leads, not the startup toggles: settings used to open on "General", which put a
    /// page nobody comes to settings for in the position that reads as the most important one.
    @MainActor
    @Test func settingsSidebarPagesStartWithProfileAndExcludeOverview() async throws {
        #expect(SettingsPage.sidebarPages.first == .profile)
        #expect(!SettingsPage.sidebarPages.contains(.overview))
        #expect(SettingsPage.sidebarPages.contains(.privacySecurity))
        #expect(SettingsPage.sidebarPages.contains(.storage))
        #expect(SettingsPage.sidebarPages.last == .developerMode)
    }

    @MainActor
    @Test func settingsSidebarHasNoAccountsPage() async throws {
        #expect(
            SettingsPage.sidebarPages == [
                .profile,
                .identityKeys,
                // Listed only when the runtime has device groups (`SettingsListDrawerView`).
                .devices,
                .notifications,
                .appearance,
                .privacySecurity,
                .storage,
                .relays,
                .agents,
                .preferences,
                .support,
                .donate,
                .developerMode,
            ]
        )
    }

    /// Technical subpages are not hub rows: `wn-ios-prototype` reaches them from isolated
    /// navigation row inside Developer Tools rather than as a peer of Profile and Relays, so
    /// the drawer keeps Developer mode lit while its destination is the open page. Every other
    /// page is its own row.
    @MainActor
    @Test func technicalSubpagesStayWithTheirOwningDrawerRows() async throws {
        #expect(!SettingsPage.sidebarPages.contains(.keyPackages))
        #expect(SettingsPage.keyPackages.drawerPage == .developerMode)
        #expect(!SettingsPage.sidebarPages.contains(.quarantinedGroups))
        #expect(SettingsPage.quarantinedGroups.drawerPage == .developerMode)
        #expect(!SettingsPage.sidebarPages.contains(.blockedUsers))
        #expect(SettingsPage.blockedUsers.drawerPage == .privacySecurity)
        #expect(!SettingsPage.sidebarPages.contains(.manageStorage))
        #expect(SettingsPage.manageStorage.drawerPage == .storage)

        for page in SettingsPage.sidebarPages {
            #expect(page.drawerPage == page)
        }
    }

    /// The row that reaches Key Packages disappears with the master toggle — the prototype's
    /// technical sections are hidden, not disabled, while Developer Tools is off. Turning it
    /// off from a second window would otherwise leave a reader on a page nothing routes to.
    @MainActor
    @Test func turningDeveloperModeOffLeavesTheKeyPackagesPage() async throws {

        let state = WorkspaceState.preview()
        let router = SettingsWindowCoordinator(workspace: state)
        state.developerMode = true
        router.open(at: .developerMode)
        router.navigate(to: .keyPackages)
        #expect(router.page == .keyPackages)
        #expect(router.canGoBack)

        state.developerMode = false
        router.synchronize()
        #expect(router.page == .developerMode)
        #expect(!router.canGoBack)

        state.developerMode = true
        router.navigate(to: .quarantinedGroups)
        router.goBack()
        #expect(router.page == .developerMode)
        #expect(router.canGoForward)
        state.developerMode = false
        router.synchronize()
        #expect(router.page == .developerMode)
        #expect(!router.canGoForward)

        router.navigate(to: .relays)
        state.developerMode = true
        state.developerMode = false
        router.synchronize()
        #expect(router.page == .relays)

        // Reopening on a technical page starts a history with no visit to its parent.
        state.developerMode = true
        router.navigate(to: .developerMode)
        router.navigate(to: .keyPackages)
        let window = ShellTestWindow()
        router.register(window)
        router.didClose(Notification(name: NSWindow.willCloseNotification, object: window))
        router.open(show: {})
        #expect(router.page == .keyPackages)
        router.navigate(to: .relays)
        router.navigate(to: .developerMode)
        state.developerMode = false
        router.synchronize()
        router.goBack()
        #expect(router.page == .relays)
        #expect(!router.canGoBack)
        router.goBack()
        #expect(router.page == .relays)
        router.goForward()
        #expect(router.page == .developerMode)
    }

    /// The rail's sign-out lands in Settings on the overview, because the identity that owned the
    /// open chat is gone. Exactly one other profile is still signed in, so the app continues
    /// straight into it on that overview rather than asking the user to pick from a single row.
    @MainActor
    @Test func signingOutTheActiveAccountFromAChatLandsOnTheSettingsOverview() async throws {

        let primary = desktopAccount()
        let secondary = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        runtime.installGroup(messageGroup())
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let chat = try #require(state.activeChats.first { $0.id == "group" })
        state.selectChat(chat)
        let active = try #require(state.accounts.first { $0.id == primary.label })

        let router = SettingsWindowCoordinator(workspace: state)
        await state.signOutAccount(active)

        #expect(state.activeAccountId == secondary.label)
        #expect(state.signedInAccounts.map(\.id) == [secondary.label])
        #expect(router.page == .profile)
        #expect(router.accountID == secondary.label)
    }

    @MainActor
    @Test func launchAtLoginControllerRegistersAndUnregistersTheMainApp() async throws {
        let service = FakeLaunchAtLoginService(status: .notRegistered)
        let controller = LaunchAtLoginController(service: service)

        #expect(!controller.isEnabled)

        controller.setEnabled(true)

        #expect(controller.isEnabled)
        #expect(service.registerCallCount == 1)

        controller.setEnabled(false)

        #expect(!controller.isEnabled)
        #expect(service.unregisterCallCount == 1)
    }

    @MainActor
    @Test func launchAtLoginControllerReflectsExternalServiceStatusChanges() async throws {
        let service = FakeLaunchAtLoginService(status: .enabled)
        let controller = LaunchAtLoginController(service: service)

        #expect(controller.status == .enabled)

        service.status = .requiresApproval
        controller.refresh()

        #expect(controller.status == .requiresApproval)
        #expect(!controller.isEnabled)

        controller.setEnabled(true)
        #expect(service.registerCallCount == 0)
        #expect(service.openSystemSettingsCallCount == 1)
    }

    @MainActor
    @Test func launchAtLoginControllerSurfacesRegistrationFailure() async throws {
        struct RegistrationError: LocalizedError {
            var errorDescription: String? { "Registration denied" }
        }

        let service = FakeLaunchAtLoginService(status: .notRegistered)
        service.registerError = RegistrationError()
        let controller = LaunchAtLoginController(service: service)

        controller.setEnabled(true)

        #expect(controller.status == .notRegistered)
        #expect(controller.errorMessage == "Registration denied")
    }

    @MainActor
    @Test func streamingDebugRequiresDeveloperMode() async throws {

        let state = WorkspaceState.preview()
        state.developerMode = false
        state.streamingDebugMode = true
        #expect(!state.streamingDebugEnabled)

        state.developerMode = true
        #expect(state.streamingDebugEnabled)
    }

    @Test func remoteImagePolicyAllowsOnlyHttpsWithHost() async throws {
        // Allowed: https with a real host.
        #expect(RemoteImageURLPolicy.isAllowed(URL(string: "https://example.com/avatar.png")!))
        #expect(RemoteImageURLPolicy.isAllowed(URL(string: "HTTPS://Example.com/a.jpg")!))

        // Rejected: cleartext http (network observers can see the request).
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "http://example.com/avatar.png")!))
        // Rejected: non-web schemes that could exfiltrate or hit local resources.
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "file:///etc/passwd")!))
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "data:image/png;base64,AAAA")!))
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "ftp://example.com/a.png")!))
        // Rejected: https without a host.
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "https:///nohost")!))
    }

    @Test func remoteImagePolicyRejectsPrivateAndLoopbackHosts() async throws {
        // SSRF guard: once a user opts into remote images, an attacker-controlled `picture`
        // URL must not be able to reach the viewer's internal network. Every URL below is a
        // valid `https://` URL with a non-empty host, so only the address check rejects them.

        // IPv4 loopback / private / link-local / "this host".
        let blockedV4 = [
            "https://127.0.0.1/x.png",
            "https://127.0.0.1./x.png",
            "https://127.1.2.3/x.png",
            "https://10.0.0.5/x.png",
            "https://10.255.255.255/x.png",
            "https://172.16.0.1/x.png",
            "https://172.31.255.255/x.png",
            "https://192.168.1.1/x.png",
            "https://169.254.169.254/x.png",  // cloud metadata endpoint
            "https://0.0.0.0/x.png",
        ]
        for s in blockedV4 {
            #expect(!RemoteImageURLPolicy.isAllowed(URL(string: s)!), "expected SSRF rejection for \(s)")
        }

        // Obfuscated IPv4 forms that still resolve to loopback/private must also be rejected.
        // (Parser-level coverage of every BSD form lives in `ipAddressParserHandlesLiteralForms`;
        // here we assert the end-to-end URL path for the forms `URL(string:)` parses as a host.)
        let blockedV4Obfuscated = [
            "https://2130706433/x.png",  // decimal 127.0.0.1
            "https://127.1/x.png",  // shorthand 127.0.0.1
            "https://10.0.0.16/x.png",  // plain private, sanity
        ]
        for s in blockedV4Obfuscated {
            #expect(!RemoteImageURLPolicy.isAllowed(URL(string: s)!), "expected SSRF rejection for \(s)")
        }

        // whitenoise-mac#243: broadcast / multicast / reserved / CGNAT literals are not routable
        // public destinations and must be rejected too, including an obfuscated (decimal) form so
        // the parser path is exercised, not just the dotted-quad string.
        let blockedV4NonPublic = [
            "https://255.255.255.255/x.png",  // limited broadcast
            "https://224.0.0.1/x.png",  // multicast 224.0.0.0/4 (low edge)
            "https://239.255.255.255/x.png",  // multicast 224.0.0.0/4 (high edge)
            "https://240.0.0.1/x.png",  // reserved 240.0.0.0/4 (low edge)
            "https://100.64.0.1/x.png",  // CGNAT 100.64.0.0/10 (low edge)
            "https://100.127.255.255/x.png",  // CGNAT 100.64.0.0/10 (high edge)
            "https://4294967295/x.png",  // decimal 255.255.255.255 (obfuscated broadcast)
        ]
        for s in blockedV4NonPublic {
            #expect(!RemoteImageURLPolicy.isAllowed(URL(string: s)!), "expected SSRF rejection for \(s)")
        }

        // IPv6 loopback / unspecified / ULA / link-local / IPv4-mapped private.
        let blockedV6 = [
            "https://[::1]/x.png",
            "https://[::]/x.png",
            "https://[fc00::1]/x.png",
            "https://[fd12:3456::1]/x.png",
            "https://[fe80::1]/x.png",
            "https://[::ffff:192.168.0.1]/x.png",
            "https://[::ffff:127.0.0.1]/x.png",
        ]
        for s in blockedV6 {
            #expect(!RemoteImageURLPolicy.isAllowed(URL(string: s)!), "expected SSRF rejection for \(s)")
        }

        // Local hostnames.
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "https://localhost/x.png")!))
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "https://localhost./x.png")!))
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "https://LOCALHOST/x.png")!))
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "https://printer.local/x.png")!))
        #expect(!RemoteImageURLPolicy.isAllowed(URL(string: "https://printer.local./x.png")!))

        // Allowed: genuine public hosts and public IP literals are not affected.
        let allowed = [
            "https://example.com/avatar.png",
            "https://cdn.example.org/p.jpg",
            "https://8.8.8.8/x.png",
            "https://1.1.1.1/x.png",
            "https://172.32.0.1/x.png",  // just outside 172.16/12
            "https://192.169.0.1/x.png",  // just outside 192.168/16
            "https://100.63.255.255/x.png",  // just below CGNAT 100.64.0.0/10
            "https://100.128.0.1/x.png",  // just above CGNAT 100.64.0.0/10
            "https://223.255.255.255/x.png",  // just below multicast 224.0.0.0/4
            "https://[2606:4700:4700::1111]/x.png",  // public IPv6 (Cloudflare)
            "https://[::ffff:8.8.8.8]/x.png",  // IPv4-mapped public address
        ]
        for s in allowed {
            #expect(RemoteImageURLPolicy.isAllowed(URL(string: s)!), "expected allow for \(s)")
        }
    }

    @Test func ipAddressParserHandlesLiteralForms() async throws {
        // IPv4: dotted-quad, decimal, hex, octal, and shorthand all normalize to the same octets.
        #expect(IPAddress.parseIPv4("127.0.0.1").map { [$0.0, $0.1, $0.2, $0.3] } == [127, 0, 0, 1])
        #expect(IPAddress.parseIPv4("8.8.8.8").map { [$0.0, $0.1, $0.2, $0.3] } == [8, 8, 8, 8])
        #expect(IPAddress.parseIPv4("203.0.113.5").map { [$0.0, $0.1, $0.2, $0.3] } == [203, 0, 113, 5])
        #expect(IPAddress.parseIPv4("2130706433").map { [$0.0, $0.1, $0.2, $0.3] } == [127, 0, 0, 1])
        #expect(IPAddress.parseIPv4("0x7f000001").map { [$0.0, $0.1, $0.2, $0.3] } == [127, 0, 0, 1])
        #expect(IPAddress.parseIPv4("0177.0.0.1").map { [$0.0, $0.1, $0.2, $0.3] } == [127, 0, 0, 1])
        #expect(IPAddress.parseIPv4("127.1").map { [$0.0, $0.1, $0.2, $0.3] } == [127, 0, 0, 1])
        #expect(IPAddress.parseIPv4("10.0.0.16").map { [$0.0, $0.1, $0.2, $0.3] } == [10, 0, 0, 16])
        // Not IPv4 literals.
        #expect(IPAddress.parseIPv4("example.com") == nil)
        #expect(IPAddress.parseIPv4("256.0.0.1") == nil)  // octet overflow
        #expect(IPAddress.parseIPv4("1.2.3.4.5") == nil)  // too many parts

        // IPv6: `::` compression, full form, and IPv4-mapped tail.
        #expect(IPAddress.parseIPv6("::1") == [0, 0, 0, 0, 0, 0, 0, 1])
        #expect(IPAddress.parseIPv6("fe80::1")?.first == 0xFE80)
        #expect(IPAddress.parseIPv6("::ffff:192.168.0.1") == [0, 0, 0, 0, 0, 0xFFFF, 0xC0A8, 0x0001])
        #expect(IPAddress.parseIPv6("fe80:::1") == nil)  // malformed: empty group
        #expect(IPAddress.parseIPv6("example.com") == nil)
    }

    @MainActor
    @Test func defaultRelaysUseWhiteNoiseEuAndUsOnly() async throws {
        let defaults = [
            "wss://relay.eu.whitenoise.chat",
            "wss://relay.us.whitenoise.chat",
        ]

        #expect(MarmotClient.seedRelays == defaults)
        // New accounts' NIP-65 list adds general-purpose relays other Nostr clients can use.
        #expect(RelaySettingsSnapshot.defaults.nip65 == MarmotClient.accountRelays)
        #expect(RelaySettingsSnapshot.defaults.inbox == defaults)
        #expect(RelaySettingsSnapshot.defaults.defaultRelays == MarmotClient.accountRelays)
        #expect(RelaySettingsSnapshot.defaults.bootstrapRelays == defaults)
        #expect(RelayRole.allCases == [.profile, .inbox])
    }

    @MainActor
    @Test(arguments: [false, true])
    func settingsAccountSwitchStaysOnTheSettingsPageItWasStartedFrom(opensBeforeSynchronization: Bool) async throws {
        let state = WorkspaceState.preview()
        let router = SettingsWindowCoordinator(workspace: state)
        router.open(at: .profile)
        router.navigate(to: .relays)
        router.show(.relay(id: "wss://a.example", name: "Profile A relay"))
        router.navigate(to: .appearance)
        router.goBack()
        #expect(router.canGoBack && router.canGoForward)
        state.searchText = "relay"
        state.draftText = "half-written"

        state.selectAccount(AccountItem.samples[1])
        // A Settings command can arrive before the scene observes the active profile change.
        if opensBeforeSynchronization { router.open() }
        router.synchronize()
        #expect(router.step == nil)
        #expect(!router.canGoBack)
        #expect(!router.canGoForward)

        #expect(state.activeAccountId == AccountItem.samples[1].id)
        #expect(router.accountID == AccountItem.samples[1].id)
        #expect(router.page == .relays)
        #expect(state.searchText.isEmpty)
        #expect(state.draftText.isEmpty)
    }

    @MainActor
    @Test func appearancePreferenceMapsToPreferredColorScheme() async throws {
        let state = WorkspaceState.preview()

        state.appearancePreference = .dark
        #expect(state.preferredColorScheme == .dark)

        state.appearancePreference = .light
        #expect(state.preferredColorScheme == .light)

        state.appearancePreference = .system
        #expect(state.preferredColorScheme == nil)
    }

    @MainActor
    @Test func settingsLoadUpdatesActiveAccountProfilePicture() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()

        #expect(state.activeAccount?.displayName == "Desktop Account")
        #expect(state.activeAccount?.pictureURL == "https://example.com/avatar.png")
        #expect(state.profileDraft.picture == "https://example.com/avatar.png")
    }

    @MainActor
    @Test func concurrentSettingsLoadsForSameAccountCoalesce() async throws {
        // Issue #4: settings loading is driven from more than one entry point (the settings
        // view's `.task(id: activeAccountId)` and explicit reloads), so two overlapping
        // `loadSettingsData()` calls for the same account must coalesce onto a single in-flight
        // load rather than duplicating the per-account profile / relay fetches.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let baselineProfileCalls = runtime.userProfileCallCount

        // Two concurrent loads for the same active account. The first to run installs the
        // in-flight task before suspending; the second observes it and awaits the same task.
        async let first: Void = state.loadSettingsData()
        async let second: Void = state.loadSettingsData()
        _ = await (first, second)

        // Exactly one additional profile fetch despite two concurrent callers.
        #expect(runtime.userProfileCallCount == baselineProfileCalls + 1)
        #expect(state.isLoadingSettings == false)
    }

    @MainActor
    @Test func sequentialSettingsLoadsForSameAccountStillReload() async throws {
        // Coalescing must not turn a later, intentionally-sequential reload into a no-op: once a
        // load has finished, a fresh `loadSettingsData()` performs a new fetch.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()
        let afterFirst = runtime.userProfileCallCount
        await state.loadSettingsData()

        #expect(runtime.userProfileCallCount == afterFirst + 1)
    }

    @MainActor
    @Test func cancellingInFlightSettingsLoadWithNoActiveAccountClearsSpinner() async throws {
        // Issue #4 (adversarial-review blocking finding): a settings load that is cancelled
        // *without* a replacement load starting must not leave `isLoadingSettings` stuck `true`.
        // Repro: hold a load suspended mid-flight (at `refreshNotificationAuthorizationStatus()`),
        // clear the active account (as account removal of the last account does), then let the
        // stale load resume. The resumed task must NOT own the spinner (a newer generation has
        // superseded it); the no-active-account reset path owns clearing it.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let gate = GatedLocalNotificationCenter()
        let state = WorkspaceState(
            localNotificationCenter: gate,
            clientFactory: { runtime }
        )

        await state.bootstrap()

        // Arm the gate so the next settings load suspends inside refreshNotificationAuthorizationStatus().
        gate.gateEnabled = true
        async let inflight: Void = state.loadSettingsData()

        // Spin the main actor until the suspended load has set the spinner and reached the gate.
        while !(state.isLoadingSettings && gate.didReachGate) {
            await Task.yield()
        }
        #expect(state.isLoadingSettings)

        // Clear the active account with no replacement load — the no-active-account branch of
        // loadSettingsData() runs synchronously, cancels the in-flight task, and resets to defaults.
        state.activeAccountId = nil
        await state.loadSettingsData()

        // The spinner must already be cleared by the reset path, even before the stale load resumes.
        #expect(state.isLoadingSettings == false)

        // Release the gate so the stale load resumes; its defer must see the bumped generation and
        // leave the (already-false) spinner untouched rather than resurrecting it.
        gate.releaseGate()
        _ = await inflight

        #expect(state.isLoadingSettings == false)
    }

    @MainActor
    @Test func settingsLoadShowsNotificationPreference() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        let notificationCenter = FakeLocalNotificationCenter()
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )

        await state.bootstrap()
        await state.loadSettingsData()

        #expect(state.notificationSettings.localNotificationsEnabled)
        #expect(state.notificationAuthorizationStatus == .authorized)
    }

    @MainActor
    @Test func staleNotificationSettingsLoadDoesNotClobberSwitchedAccountSettings() async throws {
        // Issue #228: `loadNotificationSettings()` reads over the non-cancellation-aware FFI
        // boundary. If account A's read completes after switching to account B, its result must not
        // overwrite B's published notification preference.
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: "Desktop Account",
            settings: notificationSettings(for: accountA, localEnabled: true)
        )
        runtime.installNotificationSettings(
            accountRef: "Backup Account",
            settings: notificationSettings(for: accountB, localEnabled: false)
        )
        let state = WorkspaceState(
            localNotificationCenter: FakeLocalNotificationCenter(status: .authorized),
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.notificationSettings.localNotificationsEnabled)

        runtime.notificationSettingsGateEnabled = true
        async let staleLoad: Void = state.loadNotificationSettings()
        while !runtime.didReachNotificationSettingsGate {
            await Task.yield()
        }

        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        state.selectAccountFromSettings(backupAccount)
        #expect(state.activeAccountId == "Backup Account")
        await state.loadNotificationSettings()
        #expect(state.notificationSettings.localNotificationsEnabled == false)

        runtime.releaseNotificationSettingsGate()
        _ = await staleLoad

        #expect(state.notificationSettings.localNotificationsEnabled == false)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func staleNotificationSettingsLoadDoesNotClobberReenteredAccountSettings() async throws {
        // A monotonic notification-settings generation closes the A→B→A hole that an id-only stale
        // guard leaves open: the older A read must not overwrite a newer A snapshot after re-entry.
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: "Desktop Account",
            settings: notificationSettings(for: accountA, localEnabled: true)
        )
        runtime.installNotificationSettings(
            accountRef: "Backup Account",
            settings: notificationSettings(for: accountB, localEnabled: false)
        )
        let state = WorkspaceState(
            localNotificationCenter: FakeLocalNotificationCenter(status: .authorized),
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.notificationSettings.localNotificationsEnabled)

        runtime.notificationSettingsGateEnabled = true
        async let staleLoad: Void = state.loadNotificationSettings()
        while !runtime.didReachNotificationSettingsGate {
            await Task.yield()
        }

        runtime.installNotificationSettings(
            accountRef: "Desktop Account",
            settings: notificationSettings(for: accountA, localEnabled: false)
        )
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        state.selectAccountFromSettings(backupAccount)
        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })
        state.selectAccountFromSettings(desktopAccount)
        await state.loadNotificationSettings()
        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.notificationSettings.localNotificationsEnabled == false)

        runtime.releaseNotificationSettingsGate()
        _ = await staleLoad

        #expect(state.notificationSettings.localNotificationsEnabled == false)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func staleLocalNotificationToggleDoesNotClobberSwitchedAccountSettings() async throws {
        // Issue #228: `setLocalNotificationsEnabled(_:)` also awaits an FFI write before publishing
        // the returned snapshot. A stale account A toggle must not overwrite account B's snapshot.
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: "Desktop Account",
            settings: notificationSettings(for: accountA, localEnabled: false)
        )
        runtime.installNotificationSettings(
            accountRef: "Backup Account",
            settings: notificationSettings(for: accountB, localEnabled: false)
        )
        let state = WorkspaceState(
            localNotificationCenter: FakeLocalNotificationCenter(status: .authorized),
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.notificationSettings.localNotificationsEnabled == false)

        runtime.setLocalNotificationsGateEnabled = true
        async let staleToggle: Void = state.setLocalNotificationsEnabled(true)
        while !runtime.didReachSetLocalNotificationsGate {
            await Task.yield()
        }

        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        state.selectAccountFromSettings(backupAccount)
        #expect(state.activeAccountId == "Backup Account")
        await state.loadNotificationSettings()
        #expect(state.notificationSettings.localNotificationsEnabled == false)

        runtime.releaseSetLocalNotificationsGate()
        _ = await staleToggle

        #expect(runtime.localNotificationsEnabledSet == true)
        #expect(state.notificationSettings.localNotificationsEnabled == false)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func staleLocalNotificationToggleDoesNotClobberReenteredAccountSettings() async throws {
        // The stale toggle returns an older A snapshot after the user has switched A→B→A and loaded
        // a newer A snapshot. The generation guard must keep the newer A value.
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: "Desktop Account",
            settings: notificationSettings(for: accountA, localEnabled: false)
        )
        runtime.installNotificationSettings(
            accountRef: "Backup Account",
            settings: notificationSettings(for: accountB, localEnabled: false)
        )
        let state = WorkspaceState(
            localNotificationCenter: FakeLocalNotificationCenter(status: .authorized),
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.notificationSettings.localNotificationsEnabled == false)

        runtime.setLocalNotificationsGateEnabled = true
        async let staleToggle: Void = state.setLocalNotificationsEnabled(true)
        while !runtime.didReachSetLocalNotificationsGate {
            await Task.yield()
        }

        runtime.installNotificationSettings(
            accountRef: "Desktop Account",
            settings: notificationSettings(for: accountA, localEnabled: false)
        )
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        state.selectAccountFromSettings(backupAccount)
        let desktopAccount = try #require(state.accounts.first { $0.id == "Desktop Account" })
        state.selectAccountFromSettings(desktopAccount)
        await state.loadNotificationSettings()
        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.notificationSettings.localNotificationsEnabled == false)

        runtime.releaseSetLocalNotificationsGate()
        _ = await staleToggle

        #expect(runtime.localNotificationsEnabledSet == true)
        #expect(state.notificationSettings.localNotificationsEnabled == false)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func staleLocalNotificationPermissionRequestDoesNotPublishAuthorizationAfterSwitch() async throws {
        // If account A is waiting on the macOS permission sheet and the user switches accounts, the
        // eventual permission result must not update the now-current account's UI snapshot.
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: "Desktop Account",
            settings: notificationSettings(for: accountA, localEnabled: false)
        )
        runtime.installNotificationSettings(
            accountRef: "Backup Account",
            settings: notificationSettings(for: accountB, localEnabled: false)
        )
        let notificationCenter = FakeLocalNotificationCenter(
            status: .notDetermined,
            requestedStatus: .authorized
        )
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == "Desktop Account")
        #expect(state.notificationAuthorizationStatus == .notDetermined)

        notificationCenter.requestAuthorizationGateEnabled = true
        async let staleToggle: Void = state.setLocalNotificationsEnabled(true)
        while !notificationCenter.didReachRequestAuthorizationGate {
            await Task.yield()
        }

        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        state.selectAccountFromSettings(backupAccount)
        #expect(state.activeAccountId == "Backup Account")

        notificationCenter.releaseRequestAuthorizationGate()
        _ = await staleToggle

        #expect(notificationCenter.didRequestAuthorization)
        #expect(runtime.localNotificationsEnabledSet == nil)
        #expect(state.notificationSettings.localNotificationsEnabled == false)
        #expect(state.notificationAuthorizationStatus == .notDetermined)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func telemetryBuildConfigUsesSeparateMacBuildSettings() async throws {
        let config = TelemetryBuildConfig.current(
            infoDictionary: [
                "WhiteNoiseTelemetryOTLPEndpoint": "https://collector.example/v1/metrics",
                "WhiteNoiseTelemetryBearerToken": "otlp-token",
                "WhiteNoiseAuditLogBearerToken": "audit-token",
                "WhiteNoiseTelemetryEnvironment": "production",
                "WhiteNoiseProductAnalyticsEndpoint": "https://events.example",
                "WhiteNoiseProductAnalyticsAppKey": "product-key",
                "WhiteNoiseProductAnalyticsOperator": "white_noise",
                "WhiteNoiseProductAnalyticsRetention": "180 days",
                "CFBundleShortVersionString": "2026.6",
                "CFBundleVersion": "12",
            ],
            environment: [:],
            osVersion: "Version 26.0",
            deviceModelIdentifier: "Mac15,3"
        )

        #expect(config.otlpEndpoint == "https://collector.example/v1/metrics")
        #expect(config.bearerToken == "otlp-token")
        #expect(config.auditLogBearerToken == "audit-token")
        #expect(config.deploymentEnvironment == "production")
        #expect(config.serviceVersion == "2026.6+12")
        #expect(config.osVersion == "Version 26.0")
        #expect(config.deviceModelIdentifier == "Mac15,3")
        #expect(config.productAnalyticsEndpoint == "https://events.example")
        #expect(config.productAnalyticsAppKey == "product-key")
        #expect(config.productAnalyticsRetentionDisclosure == "180 days")

        let runtimeConfig = config.runtimeConfig()
        #expect(runtimeConfig.authorizationBearerToken == "otlp-token")
        #expect(runtimeConfig.resource?.serviceVersion == "2026.6+12")
        #expect(runtimeConfig.resource?.serviceInstanceId == "")
        #expect(runtimeConfig.resource?.deploymentEnvironment == "production")
        #expect(runtimeConfig.resource?.tenant == "whitenoise-mac")
        #expect(runtimeConfig.resource?.osType == "darwin")
        #expect(runtimeConfig.resource?.osVersion == "Version 26.0")
        #expect(runtimeConfig.resource?.deviceModelIdentifier == nil)

        let auditSource = config.auditLogSource()
        #expect(auditSource.hardwareModel == "Mac15,3")
        #expect(auditSource.platform == "macos")
        #expect(auditSource.appVersion == "2026.6+12.production")

        let auditOtlpConfig = config.auditOtlpConfig()
        #expect(auditOtlpConfig.enabled)
        #expect(auditOtlpConfig.destination == TelemetryBuildConfig.auditOtlpDestination)
        #expect(auditOtlpConfig.endpoint == "https://otlp.whitenoise.chat/v1/logs")
        #expect(auditOtlpConfig.authorizationBearerToken == "audit-token")
        #expect(auditOtlpConfig.allowLoopbackDev == false)

        let productConfig = config.productAnalyticsRuntimeConfig()
        #expect(productConfig.eventsEndpoint == "https://events.example")
        #expect(productConfig.appKey == "product-key")
        #expect(productConfig.operator == "white_noise")
        #expect(productConfig.metadata.appVersion == "2026.6+12")
        #expect(productConfig.metadata.osFamily == "macos")
        #expect(productConfig.metadata.deviceClass == "desktop")
        #expect(productConfig.metadata.hostSurface == "native")
        #expect(productConfig.metadata.environment == "production")
        #expect(productConfig.registry.map(\.name) == ProductAnalyticsTimingStage.allCases.map(\.rawValue))
    }

    @MainActor
    @Test func telemetryBuildConfigDefaultsToMarketingOnlyOSVersion() async throws {
        // The default osVersion must be the marketing "major.minor.patch"
        // string, never the build-bearing operatingSystemVersionString (for
        // example "Version 15.5 (Build 24F74)") which is a higher-entropy
        // fingerprint exported to the remote OTLP endpoint.
        let config = TelemetryBuildConfig.current(
            infoDictionary: [
                "CFBundleShortVersionString": "2026.6",
                "CFBundleVersion": "12",
            ],
            environment: [:]
        )

        let version = ProcessInfo.processInfo.operatingSystemVersion
        let expected = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #expect(config.osVersion == expected)
        #expect(config.osVersion != ProcessInfo.processInfo.operatingSystemVersionString)
        #expect(!config.osVersion.contains("Build"))
        #expect(!config.osVersion.contains("Version"))
        #expect(config.osVersion.allSatisfy { $0.isNumber || $0 == "." })

        let runtimeResource = config.runtimeConfig().resource
        #expect(runtimeResource?.osVersion == expected)
        #expect(runtimeResource?.osVersion != ProcessInfo.processInfo.operatingSystemVersionString)
    }

    @MainActor
    @Test func telemetryBuildConfigFormatsMarketingOSVersionAsMajorMinorPatch() async throws {
        let formatted = TelemetryBuildConfig.marketingOSVersion(
            OperatingSystemVersion(majorVersion: 15, minorVersion: 5, patchVersion: 0)
        )
        #expect(formatted == "15.5.0")
    }

    @MainActor
    @Test func telemetryBuildConfigIgnoresUnresolvedBuildSettingsAndUsesEnvironmentFallbacks() async throws {
        let config = TelemetryBuildConfig.current(
            infoDictionary: [
                "WhiteNoiseTelemetryOTLPEndpoint": "$(WN_OTLP_ENDPOINT)",
                "WhiteNoiseTelemetryBearerToken": "$(WN_OTLP_BEARER_TOKEN)",
                "WhiteNoiseAuditLogBearerToken": "$(WN_AUDIT_LOG_BEARER_TOKEN)",
                "WhiteNoiseTelemetryEnvironment": "$(WN_TELEMETRY_ENVIRONMENT)",
                "WhiteNoiseProductAnalyticsEndpoint": "$(WN_PRODUCT_ANALYTICS_ENDPOINT)",
                "WhiteNoiseProductAnalyticsAppKey": "$(WN_PRODUCT_ANALYTICS_APP_KEY)",
                "CFBundleShortVersionString": "1.2.3",
                "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
            ],
            environment: [
                "WN_OTLP_ENDPOINT": "https://env.example/v1/metrics",
                "OTLP_TOKEN_WN_MAC": "env-otlp-token",
                "AUDIT_LOG_TOKEN_WN_MAC": "env-audit-token",
                "WN_TELEMETRY_ENVIRONMENT": "staging",
                "WN_PRODUCT_ANALYTICS_ENDPOINT": "https://events.example",
                "WN_PRODUCT_ANALYTICS_APP_KEY": "env-product-key",
            ],
            osVersion: "Version 26.0",
            deviceModelIdentifier: nil
        )

        #expect(config.otlpEndpoint == "https://env.example/v1/metrics")
        #expect(config.bearerToken == "env-otlp-token")
        #expect(config.auditLogBearerToken == "env-audit-token")
        #expect(config.deploymentEnvironment == "staging")
        #expect(config.serviceVersion == "1.2.3")
        #expect(config.productAnalyticsEndpoint == "https://events.example")
        #expect(config.productAnalyticsAppKey == "env-product-key")
    }

    @MainActor
    @Test func telemetryBuildConfigDefaultsUnsetDeploymentEnvironmentToDevelopment() async throws {
        let config = TelemetryBuildConfig.current(
            infoDictionary: [
                "CFBundleShortVersionString": "2026.6",
                "CFBundleVersion": "12",
            ],
            environment: [:]
        )

        #expect(config.deploymentEnvironment == "development")

        let runtimeResource = config.runtimeConfig().resource
        #expect(runtimeResource?.deploymentEnvironment == "development")
    }

    @MainActor
    @Test func telemetryBuildConfigMapsUnrecognizedDeploymentEnvironmentToUnknown() async throws {
        let config = TelemetryBuildConfig.current(
            infoDictionary: [
                "WhiteNoiseTelemetryBearerToken": "release-otlp-token",
                "WhiteNoiseTelemetryEnvironment": "prod",
                "CFBundleShortVersionString": "2026.6",
                "CFBundleVersion": "12",
            ],
            environment: [:]
        )

        #expect(config.bearerToken == "release-otlp-token")
        #expect(config.deploymentEnvironment == "unknown")

        let runtimeResource = config.runtimeConfig().resource
        #expect(runtimeResource?.deploymentEnvironment == "unknown")
    }

    @MainActor
    @Test func observabilityRuntimeConfigurationSkipsUnchangedRequests() async throws {

        let primary = AccountSummaryFfi(
            label: "primary-account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "secondary-account",
            accountIdHex: "2222222222222222222222222222222222222222222222222222222222222222",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        runtime.installProfile(
            accountIdHex: primary.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "primary",
                displayName: "Primary Account",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installProfile(
            accountIdHex: secondary.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "secondary",
                displayName: "Secondary Account",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(
            telemetryBuildConfigProvider: {
                telemetryBuildConfig(
                    telemetryToken: "otlp-token",
                    auditToken: "audit-token",
                    environment: "production"
                )
            },
            clientFactory: { runtime }
        )

        await state.bootstrap()

        // MarmotKit fills in its consent-scoped install id itself; the host must not ask for it,
        // because `telemetryInstallId()` throws `ConsentRequired` before diagnostics are granted.
        #expect(runtime.relayTelemetryRuntimeConfig?.resource?.serviceInstanceId == "")
        #expect(state.backgroundStatus == nil)
        #expect(runtime.relayTelemetryRuntimeConfigSetCallCount == 1)
        #expect(runtime.auditLogSourceSetCallCount == 1)
        #expect(runtime.auditOtlpConfigV5SetCallCount == 1)
        #expect(runtime.productAnalyticsRuntimeConfigSetCallCount == 1)

        // Account identity now lives in the core's JSONL source_context (Goggles
        // contract), so the host-supplied audit source is account-
        // independent. Switching accounts therefore produces an unchanged request
        // that is skipped — the set-call count stays at 1.
        let secondaryItem = try #require(state.accounts.first { $0.accountRef == secondary.label })
        state.selectAccount(secondaryItem)
        let didSwitch = await waitFor {
            state.activeAccountId == secondaryItem.id
        }

        #expect(didSwitch)
        #expect(runtime.relayTelemetryRuntimeConfigSetCallCount == 1)
        #expect(runtime.auditLogSourceSetCallCount == 1)
        #expect(runtime.auditOtlpConfigV5SetCallCount == 1)
        #expect(runtime.productAnalyticsRuntimeConfigSetCallCount == 1)
    }

    /// MarmotKit holds the v5 audit destination in memory only, so it has to be applied on every
    /// launch; and a destination the core rejects must not take the rest of startup down with it.
    @MainActor
    @Test func aRejectedAuditDestinationDoesNotBlockObservabilityStartup() async throws {

        let account = AccountSummaryFfi(
            label: "primary-account",
            accountIdHex: String(repeating: "1", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.setAuditOtlpConfigV5Error = FakeMarmotRuntimeError.auditOtlpConfigRejected
        let state = WorkspaceState(
            telemetryBuildConfigProvider: { telemetryBuildConfig(auditToken: "audit-token") },
            clientFactory: { runtime }
        )

        await state.bootstrap()

        #expect(runtime.auditOtlpConfigV5SetCallCount == 1)
        #expect(state.backgroundStatus == nil)
        // Everything after the audit destination is still configured.
        #expect(runtime.productAnalyticsRuntimeConfigSetCallCount == 1)
        #expect(runtime.auditLogSourceSetCallCount == 1)
    }

    @MainActor
    @Test func staleObservabilityConfigurationCannotRelabelSwitchedAccount() async throws {
        let primary = AccountSummaryFfi(
            label: "Primary Account",
            accountIdHex: String(repeating: "1", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let secondary = AccountSummaryFfi(
            label: "Secondary Account",
            accountIdHex: String(repeating: "2", count: 64),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [primary, secondary])
        runtime.installProfile(
            accountIdHex: primary.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "primary",
                displayName: "Primary Display Name",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installProfile(
            accountIdHex: secondary.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "secondary",
                displayName: "Secondary Display Name",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let buildConfig = OSAllocatedUnfairLock(initialState: telemetryBuildConfig(environment: "production"))
        let state = WorkspaceState(
            telemetryBuildConfigProvider: { buildConfig.withLock { $0 } },
            clientFactory: { runtime }
        )
        await state.bootstrap()

        buildConfig.withLock { $0 = telemetryBuildConfig(environment: "staging") }
        runtime.productAnalyticsRuntimeConfigGateEnabled = true
        async let stalePrimaryConfiguration: Void = state.configureObservabilityRuntime()
        while !runtime.didReachProductAnalyticsRuntimeConfigGate {
            await Task.yield()
        }

        let secondaryItem = try #require(state.accounts.first { $0.id == secondary.label })
        state.prepareForActiveAccountSwitch(to: secondaryItem)
        try await state.configureObservabilityRuntime()
        runtime.releaseProductAnalyticsRuntimeConfigGate()
        try await stalePrimaryConfiguration

        #expect(state.activeAccountId == secondary.label)
        #expect(
            await waitFor {
                state.observabilityRuntimeConfiguration?.accountLabel == secondaryItem.displayName
            })
    }

    @MainActor
    @Test func enablingLocalNotificationsRequestsPermissionAndUpdatesRuntime() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: false)
        let notificationCenter = FakeLocalNotificationCenter(
            status: .notDetermined,
            requestedStatus: .authorized
        )
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )

        await state.bootstrap()
        await state.setLocalNotificationsEnabled(true)

        #expect(notificationCenter.didRequestAuthorization)
        #expect(runtime.localNotificationsEnabledSet == true)
        #expect(state.notificationSettings.localNotificationsEnabled)
        #expect(state.notificationAuthorizationStatus == .authorized)
    }

    @MainActor
    @Test func turningLocalNotificationsOffAlsoClearsNativePushInTheCore() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(
            for: account,
            localEnabled: true,
            nativePushEnabled: true
        )
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.notificationSettings.nativePushEnabled)

        await state.setLocalNotificationsEnabled(false)

        #expect(runtime.localNotificationsEnabledSet == false)
        // The wake-up exists to deliver a local alert, so it cannot outlive one.
        #expect(runtime.nativePushEnabledSet == false)
        #expect(!state.notificationSettings.localNotificationsEnabled)
        #expect(!state.notificationSettings.nativePushEnabled)
    }

    @MainActor
    @Test func turningLocalNotificationsOffLeavesNativePushAloneWhenItIsAlreadyOff() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )

        await state.bootstrap()
        await state.setLocalNotificationsEnabled(false)

        #expect(runtime.setNativePushEnabledCallCount == 0)
    }

    @MainActor
    @Test func aFailedNativePushCleanupKeepsTheLocalDisableThatSucceeded() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(
            for: account,
            localEnabled: true,
            nativePushEnabled: true
        )
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )

        await state.bootstrap()
        runtime.setNativePushEnabledError = FakeMarmotRuntimeError.nativePushWriteFailed
        let settings = SettingsWindowCoordinator(workspace: state)

        await state.setLocalNotificationsEnabled(false)

        // The two flags are separate core writes, so they can fail apart. The one that landed
        // has to reach the pane anyway — publishing only on the pair's success left local
        // alerts drawn as on after the core had already turned them off.
        #expect(runtime.localNotificationsEnabledSet == false)
        #expect(!state.notificationSettings.localNotificationsEnabled)
        // …and the flag that did not move still reads as set, because in the core it is.
        #expect(state.notificationSettings.nativePushEnabled)
        #expect(settings.lastError != nil)
    }

    @MainActor
    @Test func enablingLocalNotificationsShowsSettingsGuidanceWhenMacNotificationsAreNotAllowed() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: false)
        let notificationCenter = FakeLocalNotificationCenter(
            status: .notDetermined,
            requestError: NSError(
                domain: UNErrorDomain,
                code: UNError.Code.notificationsNotAllowed.rawValue
            )
        )
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )
        let settings = SettingsWindowCoordinator(workspace: state)

        await state.bootstrap()
        await state.setLocalNotificationsEnabled(true)

        #expect(notificationCenter.didRequestAuthorization)
        #expect(runtime.localNotificationsEnabledSet == nil)
        #expect(!state.notificationSettings.localNotificationsEnabled)
        #expect(state.notificationAuthorizationStatus == .denied)
        #expect(
            settings.lastError
                == "Open System Settings > Notifications and allow White Noise notifications, then try again.")
    }

    @MainActor
    @Test func refreshingNotificationPermissionRetiresGuidanceAfterSystemSettingsGrant() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: false)
        let notificationCenter = FakeLocalNotificationCenter(
            status: .notDetermined,
            requestError: NSError(
                domain: UNErrorDomain,
                code: UNError.Code.notificationsNotAllowed.rawValue
            )
        )
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )
        let settings = SettingsWindowCoordinator(workspace: state)

        await state.bootstrap()
        await state.setLocalNotificationsEnabled(true)
        #expect(settings.lastError == WorkspaceState.notificationPermissionGuidance)

        // The user grants the permission in System Settings and returns to White Noise.
        notificationCenter.simulateSystemAuthorizationChange(.authorized)
        await state.refreshNotificationPermissionState()

        #expect(state.notificationAuthorizationStatus == .authorized)
        #expect(settings.lastError == nil)
    }

    @MainActor
    @Test func refreshingNotificationPermissionKeepsUnrelatedErrorAndStaleGuidance() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: false)
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )
        let settings = SettingsWindowCoordinator(workspace: state)

        await state.bootstrap()
        state.setSettingsError("Could not reach relay.")
        await state.refreshNotificationPermissionState()
        #expect(settings.lastError == "Could not reach relay.")

        // Still denied: the guidance is exactly what the user needs to keep seeing.
        notificationCenter.simulateSystemAuthorizationChange(.denied)
        state.setSettingsError(WorkspaceState.notificationPermissionGuidance)
        await state.refreshNotificationPermissionState()
        #expect(state.notificationAuthorizationStatus == .denied)
        #expect(settings.lastError == WorkspaceState.notificationPermissionGuidance)
    }

    @MainActor
    @Test func openingASettingsPageClearsThePreviousPanesError() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        let router = SettingsWindowCoordinator(workspace: state)
        router.open(at: .notifications)
        state.setSettingsError(WorkspaceState.notificationPermissionGuidance)
        #expect(router.lastError == WorkspaceState.notificationPermissionGuidance)

        router.navigate(to: .storage)

        #expect(router.page == .storage)
        #expect(router.lastError == nil)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func archivedChatSuppressesIncomingNotification() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        var archivedGroup = messageGroup()
        archivedGroup.archived = true
        runtime.installGroups([archivedGroup, directGroup()])
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.archivedChats.map(\.id) == [archivedGroup.groupIdHex])

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "archived-notice",
                groupIdHex: archivedGroup.groupIdHex,
                senderName: "Alice",
                previewText: "Still talking in here."
            ))

        #expect(notificationCenter.postedRequests.isEmpty)

        // The gate is per chat, not per account: an unarchived conversation still rings.
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "active-notice",
                groupIdHex: "direct-group",
                senderName: "Alice",
                previewText: "Over here though."
            ))

        #expect(notificationCenter.postedRequests.map(\.identifier) == ["active-notice"])
    }

    @MainActor
    @Test func archivedChatOnBackgroundAccountSuppressesIncomingNotification() async throws {
        // The notification listener is client-wide, but the chat list — the app's only in-memory
        // record of what is filed away — is maintained for the active account alone. A background
        // account's archive state therefore has to come from the core, or archived chats on every
        // account but the open one keep interrupting.
        let accountA = desktopAccount()
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: accountA.label,
            settings: notificationSettings(for: accountA, localEnabled: true)
        )
        runtime.installNotificationSettings(
            accountRef: accountB.label,
            settings: notificationSettings(for: accountB, localEnabled: true)
        )
        var archivedGroup = messageGroup()
        archivedGroup.archived = true
        runtime.installGroups([archivedGroup, directGroup()])
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == accountA.label)

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: accountB,
                notificationKey: "background-archived-notice",
                groupIdHex: archivedGroup.groupIdHex,
                senderName: "Alice",
                previewText: "Still talking in here."
            ))

        #expect(notificationCenter.postedRequests.isEmpty)

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: accountB,
                notificationKey: "background-active-notice",
                groupIdHex: "direct-group",
                senderName: "Alice",
                previewText: "Over here though."
            ))

        #expect(notificationCenter.postedRequests.map(\.identifier) == ["background-active-notice"])
    }

    @MainActor
    @Test func unacceptedInviteRingsOnlyAsTheInvite() async throws {
        // Before the user accepts, the inviter's messages must not reach the lock screen: the core
        // still raises `.newMessage` for them. A deliberate macOS guard — iOS does not suppress
        // these yet — so only the invite's copy below is shared with iOS.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        var invitedDirect = directGroup()
        invitedDirect.pendingConfirmation = true
        var invitedGroup = messageGroup()
        invitedGroup.pendingConfirmation = true
        runtime.installGroups([invitedDirect, invitedGroup])
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "pending-message",
                groupIdHex: invitedDirect.groupIdHex,
                senderName: "",
                previewText: "Hey, it's me."
            ))
        // Group-state notices for a group the user has not joined are silenced on purpose too.
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "pending-made-admin",
                groupIdHex: invitedGroup.groupIdHex,
                senderName: "Alice",
                isDm: false,
                groupName: invitedGroup.name,
                trigger: .madeAdmin
            ))
        #expect(notificationCenter.postedRequests.isEmpty)

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "direct-invite",
                groupIdHex: invitedDirect.groupIdHex,
                senderName: "",
                isDm: false,
                trigger: .groupInvite
            ))
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "group-invite",
                groupIdHex: invitedGroup.groupIdHex,
                senderName: "Alice",
                isDm: false,
                groupName: invitedGroup.name,
                trigger: .groupInvite
            ))

        // Neither invite names its sender: an unnamed one says an invite arrived instead of
        // printing an npub, and never asks the reader to open an app that is already open.
        #expect(
            notificationCenter.postedRequests.map { [$0.identifier, $0.title, $0.body] } == [
                ["direct-invite", L10n.string("Group invite"), L10n.string("You have been invited to a secure chat")],
                [
                    "group-invite", L10n.string("Group invite"),
                    String(
                        format: L10n.string("Invitation to %@"),
                        PeerDisplayText.templateFragment(invitedGroup.name)
                    ),
                ],
            ])
    }

    @MainActor
    @Test func justAcceptedInviteRingsBeforeTheChatListCatchesUp() async throws {
        // Accept commits in the core before `reloadChats` replaces the row, so for a moment the
        // chat list still says pending. A pending row must be confirmed against the core rather
        // than trusted, or the inviter's first message after Accept is silently dropped.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        var invitedGroup = messageGroup()
        invitedGroup.pendingConfirmation = true
        runtime.installGroups([invitedGroup])
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.chatItem(accountId: account.label, chatId: invitedGroup.groupIdHex)?.pendingConfirmation == true)

        var acceptedGroup = invitedGroup
        acceptedGroup.pendingConfirmation = false
        runtime.installGroupDetailsRecord(GroupDetailsFfi(group: acceptedGroup, members: []))
        #expect(state.chatItem(accountId: account.label, chatId: invitedGroup.groupIdHex)?.pendingConfirmation == true)

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "first-message-after-accept",
                groupIdHex: invitedGroup.groupIdHex,
                senderName: "Alice",
                previewText: "Welcome in!",
                isDm: false,
                groupName: invitedGroup.name
            ))

        #expect(notificationCenter.postedRequests.map(\.identifier) == ["first-message-after-accept"])
    }

    @MainActor
    @Test func unacceptedInviteOnBackgroundAccountSuppressesMessageNotification() async throws {
        // The active account's chat list cannot answer for another account, so the pending state
        // has to come from the core — the same path an invite's first message takes when it lands
        // before the chat list has caught up with the welcome. The two accounts disagree about the
        // same group — accepted on A, pending on B — so answering B from A's row would ring.
        let accountA = desktopAccount()
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: accountA.label,
            settings: notificationSettings(for: accountA, localEnabled: true)
        )
        runtime.installNotificationSettings(
            accountRef: accountB.label,
            settings: notificationSettings(for: accountB, localEnabled: true)
        )
        let sharedGroup = messageGroup()
        runtime.installGroups([sharedGroup, directGroup()])
        var pendingOnB = sharedGroup
        pendingOnB.pendingConfirmation = true
        runtime.groupDetailsByAccountRef[accountB.label] = [
            sharedGroup.groupIdHex: GroupDetailsFfi(group: pendingOnB, members: [])
        ]
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == accountA.label)

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: accountA,
                notificationKey: "active-accepted-message",
                groupIdHex: sharedGroup.groupIdHex,
                senderName: "Alice",
                previewText: "Glad you're here.",
                isDm: false,
                groupName: sharedGroup.name
            ))
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: accountB,
                notificationKey: "background-pending-message",
                groupIdHex: sharedGroup.groupIdHex,
                senderName: "Alice",
                previewText: "Join us!"
            ))
        #expect(notificationCenter.postedRequests.map(\.identifier) == ["active-accepted-message"])

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: accountB,
                notificationKey: "background-invite",
                groupIdHex: sharedGroup.groupIdHex,
                senderName: "Alice",
                isDm: false,
                groupName: sharedGroup.name,
                trigger: .groupInvite
            ))
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: accountB,
                notificationKey: "background-accepted-message",
                groupIdHex: directGroup().groupIdHex,
                senderName: "Alice",
                previewText: "Over here though."
            ))

        #expect(
            notificationCenter.postedRequests.map(\.identifier) == [
                "active-accepted-message", "background-invite", "background-accepted-message",
            ])
    }

    @MainActor
    @Test func unreadableArchiveStateStillPostsNotification() async throws {
        // A chat the app has no row for (nothing loaded yet, or a conversation that arrives with
        // the notification) whose archive state cannot be read must still ring: a notification the
        // user wanted is worth more than one they had filed away. It cannot be told apart from an
        // unaccepted invite either, so it rings without the sender or the text.
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        runtime.groupDetailsFailureGroupIds.insert("unknown-group")
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.chatItem(accountId: account.label, chatId: "unknown-group") == nil)

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "unknown-notice",
                groupIdHex: "unknown-group",
                senderName: "Alice",
                previewText: "Who is this?"
            ))

        #expect(notificationCenter.postedRequests.map(\.identifier) == ["unknown-notice"])
        let request = try #require(notificationCenter.postedRequests.first)
        #expect(request.title == L10n.string("White Noise"))
        #expect(request.body == L10n.string("New message"))
        #expect(!request.title.contains("Alice") && !request.body.contains("Alice"))
        #expect(!request.body.contains("Who is this?"))
    }

    @MainActor
    @Test func reactionViewerSanitizesResolvedPeerNames() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()

        let reactorId = String(repeating: "b", count: 64)
        state.peerProfileFFICache[reactorId] = WorkspaceState.CachedPeerProfile(
            resolved: WorkspaceState.ResolvedPeerFFI(
                profileDisplayName: "Trusted\u{202E} Admin\u{2066}",
                profileName: nil,
                profilePicture: nil,
                directoryDisplayName: nil
            ),
            resolvedAt: Date()
        )

        let reactor = state.reactionReactorDisplay(accountIdHex: reactorId)
        #expect(reactor.name == "Trusted Admin")
        #expect(!reactor.name.unicodeScalars.contains { $0.value == 0x202E || $0.value == 0x2066 })
    }

    @MainActor
    @Test func incomingNotificationReadsSettingsOnceForActiveAccount() async throws {
        // Issue #111: `handleNotificationUpdate(_:)` previously read the account's
        // notification settings twice over the FFI boundary for the active account
        // — once to sync the published snapshot and once to gate delivery. The two
        // responsibilities now share a single `notificationSettings(accountRef:)`
        // read.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        // Ignore any `notificationSettings` reads performed during bootstrap; only
        // the handler's own reads are under test.
        runtime.clearSyncCallThreadRecords()

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "notice-1",
                groupIdHex: "direct-group",
                senderName: "Alice",
                previewText: "See you there."
            ))

        // Exactly one FFI read for the active-account path (was two before the fix),
        // and it still runs off the main thread.
        let reads = runtime.syncCallThreadRecord("notificationSettings")
        #expect(reads.count == 1)
        #expect(reads.allSatisfy { !$0 })
        // The single read still drives both the published snapshot and delivery.
        #expect(state.notificationSettings.localNotificationsEnabled)
        #expect(notificationCenter.postedRequests.count == 1)
    }

    @MainActor
    @Test func staleIncomingNotificationSettingsReadDoesNotClobberCommittedToggle() async throws {
        // Issue #428: a notification update reuses one settings read for both the
        // published snapshot and delivery gate. If that read was already in flight
        // when a same-account toggle committed, its stale snapshot must not
        // overwrite the newer toggle state.
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: false)
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == "Desktop Account")
        #expect(!state.notificationSettings.localNotificationsEnabled)

        runtime.notificationSettingsGateEnabled = true
        async let staleUpdate: Void = state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "notice-1",
                groupIdHex: "direct-group",
                senderName: "Alice",
                previewText: "See you there."
            ))
        while !runtime.didReachNotificationSettingsGate {
            await Task.yield()
        }

        await state.setLocalNotificationsEnabled(true)
        #expect(runtime.localNotificationsEnabledSet == true)
        #expect(state.notificationSettings.localNotificationsEnabled)

        runtime.releaseNotificationSettingsGate()
        _ = await staleUpdate

        #expect(state.notificationSettings.localNotificationsEnabled)
        #expect(notificationCenter.postedRequests.isEmpty)
        #expect(state.lastError == nil)
    }

    @MainActor
    @Test func activeChatNotificationIsSuppressedWhileAppIsActive() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "notice-1",
                groupIdHex: "direct-group",
                senderName: "Alice",
                previewText: "See you there."
            ))

        #expect(state.selection == .chat("direct-group"))
        #expect(notificationCenter.postedRequests.isEmpty)
    }

    @MainActor
    @Test func activeVisibleChatDoesNotSuppressNotificationForOtherLocalAccountInSameGroup() async throws {
        // Issue #591: the client-wide notification listener serves every local account.
        // Suppression must require the update to target the active account; viewing the
        // same MLS group as account A must not drop a notification addressed to account B.
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let sharedGroup = directGroup()
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: accountA.label,
            settings: notificationSettings(for: accountA, localEnabled: true)
        )
        runtime.installNotificationSettings(
            accountRef: accountB.label,
            settings: notificationSettings(for: accountB, localEnabled: true)
        )
        runtime.installDirectGroup(
            sharedGroup,
            selfAccountIdHex: accountA.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: { true },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        #expect(state.activeAccountId == accountA.label)
        #expect(state.selection == .chat(sharedGroup.groupIdHex))

        await state.handleNotificationUpdate(
            notificationUpdate(
                account: accountB,
                notificationKey: "notice-for-b",
                groupIdHex: sharedGroup.groupIdHex,
                senderName: "Alice",
                previewText: "For account B only."
            ))

        #expect(notificationCenter.postedRequests.map(\.identifier) == ["notice-for-b"])
    }

    @MainActor
    @Test func accountSwitchPreservesClientWideNotificationReplayDeduplication() async throws {
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installNotificationSettings(
            accountRef: accountA.label,
            settings: notificationSettings(for: accountA, localEnabled: true)
        )
        runtime.installNotificationSettings(
            accountRef: accountB.label,
            settings: notificationSettings(for: accountB, localEnabled: true)
        )
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )
        let messageIdHex = String(repeating: "f", count: 64)
        let accountAKey = "message:\(accountA.accountIdHex):\(messageIdHex)"
        let accountBKey = "message:\(accountB.accountIdHex):\(messageIdHex)"
        let accountAUpdate = notificationUpdate(
            account: accountA,
            notificationKey: accountAKey,
            senderName: "Alice",
            previewText: "For account A.",
            messageIdHex: messageIdHex
        )

        await state.bootstrap()
        await state.handleNotificationUpdate(accountAUpdate)
        state.prepareForActiveAccountSwitch(to: AccountItem(summary: accountB))
        await state.handleNotificationUpdate(accountAUpdate)
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: accountB,
                notificationKey: accountBKey,
                senderName: "Alice",
                previewText: "For account B.",
                messageIdHex: messageIdHex
            ))

        // The listener is client-wide, so an account-A replay can still arrive after
        // switching to B. The vendored MDK account-namespaces keys, allowing B's
        // distinct update through while the replay remains suppressed. See #646.
        #expect(notificationCenter.postedRequests.map(\.identifier) == [accountAKey, accountBKey])
    }

    @MainActor
    @Test func activeSelectedChatStillPostsLocalAlertWhenSettingsIsKey() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let conversationWindow = ShellTestWindow()
        let settingsWindow = ShellTestWindow()
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { true },
            conversationWindowVisibilityProvider: {
                WorkspaceState.defaultConversationWindowVisibilityProvider(
                    keyWindow: settingsWindow, conversationWindow: conversationWindow)
            },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "notice-1",
                groupIdHex: "direct-group",
                senderName: "Alice",
                previewText: "See you there."
            ))

        #expect(state.selection == .chat("direct-group"))
        #expect(notificationCenter.postedRequests.map(\.identifier) == ["notice-1"])
    }

    @MainActor
    @Test func selfNotificationsAndDuplicatesAreSuppressed() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.notificationSettings = notificationSettings(for: account, localEnabled: true)
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            appActivityProvider: { false },
            clientFactory: { runtime }
        )

        await state.bootstrap()
        await state.handleNotificationUpdate(
            notificationUpdate(
                account: account,
                notificationKey: "self-notice",
                senderName: "Desktop Account",
                previewText: "Sent by me.",
                isFromSelf: true
            ))
        let incoming = notificationUpdate(
            account: account,
            notificationKey: "duplicate-notice",
            senderName: "Alice",
            previewText: "Only once."
        )
        await state.handleNotificationUpdate(incoming)
        await state.handleNotificationUpdate(incoming)

        #expect(notificationCenter.postedRequests.map(\.identifier) == ["duplicate-notice"])
    }

    @MainActor
    @Test func notificationResponseSelectsConversation() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installDirectGroup(
            directGroup(),
            selfAccountIdHex: account.accountIdHex,
            otherAccountIdHex: "alice1234567890alice1234567890alice1234567890alice1234567890",
            otherDisplayName: "Alice",
            otherProfile: UserProfileMetadataFfi(
                name: "alice",
                displayName: "Alice",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let notificationCenter = FakeLocalNotificationCenter(status: .authorized)
        let state = WorkspaceState(
            localNotificationCenter: notificationCenter,
            clientFactory: { runtime }
        )

        await state.bootstrap()
        // Launch already opened the only chat.
        state.selection = nil
        notificationCenter.simulateResponse([
            "accountRef": account.label,
            "accountIdHex": account.accountIdHex,
            "groupIdHex": "direct-group",
        ])

        #expect(state.activeAccountId == account.label)
        #expect(await waitFor { state.selection == .chat("direct-group") })
    }

    @MainActor
    @Test func savingProfileDelegatesRelaySelectionToMDKWithoutCachingRelaysOnWorkspace() async throws {
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installRelayLists(
            defaultRelays: ["wss://initial.example"],
            bootstrapRelays: ["wss://bootstrap.example"],
            nip65: ["wss://initial.example"],
            inbox: ["wss://inbox.example"]
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        let baselineRelayCalls = runtime.accountRelayListsCallCount
        await state.loadSettingsData()
        #expect(runtime.accountRelayListsCallCount == baselineRelayCalls)

        let relays = RelaySettingsViewModel(accountRef: account.label, runtime: runtime)
        await relays.load()
        await relays.addRelay("wss://updated.example", roles: [.profile])
        await relays.removeRelay("wss://initial.example")

        state.profileDraft.displayName = "Desktop Renamed"
        await state.saveProfile()

        #expect(runtime.publishUserProfileCallCount == 1)
        #expect(runtime.lastPublishedProfileAccountRef == account.label)
        #expect(runtime.lastPublishedProfile?.displayName == "Desktop Renamed")
        #expect(state.profileDraft.displayName == "Desktop Renamed")
    }

    // MARK: - Settings → Profile's edit mode

    /// The page opens read-only, and Cancel undoes *everything* Edit was pressed on.
    ///
    /// The picture is the field this exists for. Choosing one uploads immediately and writes
    /// `profileDraft.picture` long before anything is published, so a Cancel that only restored
    /// the text would leave the page showing a new face nobody agreed to publish — and would then
    /// publish it on the next Save.
    ///
    /// It also covers the picture as an *edit*: the actions have to appear for a face somebody
    /// changed without touching a field, which is why `hasUnsavedProfileEdits` compares whole
    /// drafts rather than auditing the text.
    @MainActor
    @Test func discardingProfileEditsRestoresEveryFieldIncludingThePicture() async throws {
        let accountIdHex = String(repeating: "ab", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "marmota",
                displayName: "Marmota",
                about: "A marmot.",
                picture: "https://example.com/before.png",
                nip05: "marmota@example.com",
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()

        // The load is what sets the baseline now — there is no Edit to press.
        #expect(state.publishedProfile != nil)
        #expect(state.hasUnsavedProfileEdits == false)

        state.profileDraft.displayName = "Pebble"
        state.profileDraft.about = "Somebody else."
        state.profileDraft.nip05 = "pebble@example.com"
        state.profileDraft.picture = "https://example.com/after.png"
        #expect(state.hasUnsavedProfileEdits)

        state.discardProfileEdits()

        #expect(state.hasUnsavedProfileEdits == false)
        #expect(state.publishedProfile != nil, "the baseline is the published profile, not a session")
        #expect(state.profileDraft.displayName == "Marmota")
        #expect(state.profileDraft.about == "A marmot.")
        #expect(state.profileDraft.nip05 == "marmota@example.com")
        #expect(state.profileDraft.picture == "https://example.com/before.png")
        // Nothing left the machine.
        #expect(runtime.publishUserProfileCallCount == 0)
    }

    /// A check in flight verifies the **published** address, whatever the field says by the time it
    /// runs.
    ///
    /// `beginProfileNostrAddressCheck()` schedules the work rather than performing it, so every
    /// keystroke between the scheduling and the task's first line lands before the address is read.
    /// Reading `profileDraft` there put a verdict about an unsaved address into
    /// `publishedNostrAddressVerification`, which is a statement about what the profile publishes —
    /// and `discardProfileEdits()` then restores the published address without disturbing it, so the
    /// published address wore a seal earned by an address that was thrown away. Staged in the
    /// dangerous direction: the draft is the one that verifies.
    ///
    /// Deterministic without a gate. The task is main-actor isolated, so its body cannot begin
    /// until this test suspends; the assignment below is synchronous and therefore always wins the
    /// race that used to be one.
    @MainActor
    @Test func theAddressCheckVerifiesThePublishedValueNotAPendingDraft() async throws {
        let accountIdHex = String(repeating: "6f", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "marmota",
                displayName: "Marmota",
                about: nil,
                picture: nil,
                // Published, and unverifiable: the resolver below does not know it.
                nip05: "marmota@offline.example",
                lud16: nil
            )
        )
        // The *draft* address is the one that would earn a seal.
        let resolver = RecordingNIP05Resolver(accountReferences: ["stranger@example.com": accountIdHex])
        let state = WorkspaceState(nip05Resolver: resolver, clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()
        await state.profileNostrAddressCheckTask?.value

        #expect(state.publishedNostrAddressVerification == .unverified)
        #expect(resolver.requestedIdentifiers == ["marmota@offline.example"])

        // A check is in flight, and the field moves under it before it reads anything.
        state.beginProfileNostrAddressCheck()
        state.profileDraft.nip05 = "stranger@example.com"
        await state.profileNostrAddressCheckTask?.value

        #expect(
            resolver.requestedIdentifiers == ["marmota@offline.example", "marmota@offline.example"],
            "the pending check went out for the draft: \(resolver.requestedIdentifiers)")

        state.discardProfileEdits()

        #expect(state.profileDraft.nip05 == "marmota@offline.example")
        #expect(
            state.publishedNostrAddressVerification == .unverified,
            "a discarded draft left its verdict on the published address")
        #expect(
            state.profileNostrAddressSeal == .unverified,
            "the published address wore a seal earned by an address nobody published")
    }

    /// The fields are closed while the settings load is in flight, because there is nowhere for
    /// what is typed into them to go: `performSettingsLoad` *replaces* `profileDraft` with what it
    /// reads, so a name typed before it lands is discarded without a word.
    ///
    /// Unreachable while the page opened read-only behind an Edit button that was itself disabled
    /// on `isLoadingSettings`. With the fields live from the moment the page appears, that window
    /// is exactly when somebody arrives and starts typing.
    @MainActor
    @Test func theProfileFormIsClosedWhileTheSettingsLoadIsInFlight() async throws {
        let accountIdHex = String(repeating: "8d", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "marmota",
                displayName: "Marmota",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()

        // Suspend the load inside the profile read, which is the await the draft is replaced after.
        runtime.userProfileGateEnabled = true
        async let load: Void = state.loadSettingsData()
        while !runtime.didReachUserProfileGate {
            await Task.yield()
        }

        #expect(state.isLoadingSettings)
        #expect(state.isProfileFormEnabled == false)

        runtime.releaseUserProfileGate()
        _ = await load

        #expect(state.isLoadingSettings == false)
        #expect(state.isProfileFormEnabled)
        #expect(state.profileDraft.displayName == "Marmota")
    }

    /// An account with nothing published opens the same way one with a full profile does: no
    /// actions.
    ///
    /// This is the case the gate is easiest to get wrong, because the form and the baseline are
    /// both empty and "empty" is what an unedited draft looks like before a load has happened at
    /// all. If `publishedProfile` were left `nil` here the page would be correct by accident; if
    /// the load skipped setting it, the first keystroke would still be the first *edit*, but a
    /// Cancel pressed afterwards would have nothing to restore.
    @MainActor
    @Test func aProfileWithNothingPublishedOpensWithoutActions() async throws {
        let accountIdHex = String(repeating: "5e", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.accountIdsMissingProfiles.insert(accountIdHex)
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()

        #expect(state.publishedProfile != nil, "the load left no baseline for Cancel to restore")
        #expect(state.hasUnsavedProfileEdits == false, "an untouched empty form asked to be saved")

        state.profileDraft.about = "A marmot."
        #expect(state.hasUnsavedProfileEdits)

        state.discardProfileEdits()
        #expect(state.hasUnsavedProfileEdits == false)
        #expect(state.profileDraft.about.isEmpty)
    }

    /// MarmotKit publishes every field of the form, blank ones included, so a form opened over a
    /// profile that could not be read would clear the published one on Save. An earlier read stays
    /// when a later one fails.
    @MainActor
    @Test func aProfileThatCouldNotBeReadCannotBeSavedOver() async throws {
        let account = desktopAccount()
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: account.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "marmota",
                displayName: "Marmota",
                about: "A marmot.",
                picture: "https://example.com/marmota.png",
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        runtime.userProfileError = FakeMarmotRuntimeError.unused

        await state.loadSettingsData()
        #expect(!state.isProfileFormEnabled)
        state.profileDraft.displayName = "Pebble"
        #expect(!state.hasUnsavedProfileEdits)
        await state.saveProfile()
        #expect(runtime.publishUserProfileCallCount == 0)

        runtime.userProfileError = nil
        await state.loadSettingsData()
        #expect(state.isProfileFormEnabled)
        #expect(state.profileDraft.about == "A marmot.")

        runtime.userProfileError = FakeMarmotRuntimeError.unused
        await state.loadSettingsData()
        #expect(state.isProfileFormEnabled)
        #expect(state.publishedProfile?.about == "A marmot.")
        #expect(state.profileDraft.about == "A marmot.")
    }

    /// Save publishes the canonical spelling of the address and moves the baseline onto it, which
    /// is what puts the actions away. A failed publish does neither — the fields stay as typed and
    /// the row stays up, so the same Save can be pressed again.
    @MainActor
    @Test func savingTheProfileNormalizesTheAddressAndMovesTheBaseline() async throws {
        let accountIdHex = String(repeating: "cd", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()

        state.profileDraft.displayName = "Marmota"
        state.profileDraft.nip05 = "  MARMOTA@Example.COM  "
        #expect(state.hasUnsavedProfileEdits)

        runtime.publishUserProfileError = FakeMarmotRuntimeError.profilePublishFailed
        await state.saveProfile()
        #expect(state.hasUnsavedProfileEdits, "a failed publish put the actions away")

        runtime.publishUserProfileError = nil
        await state.saveProfile()

        #expect(state.hasUnsavedProfileEdits == false)
        #expect(state.profileDraft.nip05 == "marmota@example.com")
        #expect(state.publishedProfile?.nip05 == "marmota@example.com")
    }

    /// Regression: new identities start with the same generated animal name in both `name` and
    /// `display_name`. Editing the single Name field in Settings → Profile must publish the new
    /// name to both fields so the old animal name is never left behind in `name`.
    @MainActor
    @Test func saveProfileUpdatesBothNameAndDisplayNameOverwritingGeneratedAnimalName() async throws {
        let accountIdHex = String(repeating: "de", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "Quiet Marmot",
                displayName: "Quiet Marmot",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()

        state.profileDraft.displayName = "  Jeff  "
        await state.saveProfile()

        let published = try #require(runtime.lastPublishedProfile)
        #expect(published.name == "Jeff")
        #expect(published.displayName == "Jeff")
        #expect(state.profileDraft.name == "Jeff")
        #expect(state.profileDraft.displayName == "Jeff")
        #expect(state.hasUnsavedProfileEdits == false)
    }

    /// The seal is a network answer, not a fixture: it appears only when the address's own domain
    /// names *this* account, and a domain that names somebody else earns nothing.
    @MainActor
    @Test func theSealIsEarnedFromTheAddressOwnDomain() async throws {
        let accountIdHex = String(repeating: "ef", count: 32)
        let strangerIdHex = String(repeating: "12", count: 32)

        for (reference, expected) in [
            (accountIdHex, NostrAddressVerification.verified),
            (strangerIdHex, NostrAddressVerification.unverified),
        ] {
            let account = AccountSummaryFfi(
                label: "Desktop Account",
                accountIdHex: accountIdHex,
                localSigning: true,
                externalSigning: false,
                signedOut: false,
                running: true,
                unlinked: false
            )
            let runtime = FakeMarmotRuntime(accounts: [account])
            runtime.installProfile(
                accountIdHex: accountIdHex,
                profile: UserProfileMetadataFfi(
                    name: "marmota",
                    displayName: "Marmota",
                    about: nil,
                    picture: nil,
                    nip05: "marmota@example.com",
                    lud16: nil
                )
            )
            let state = WorkspaceState(
                nip05Resolver: StubNIP05Resolver(accountReferences: ["marmota@example.com": reference]),
                clientFactory: { runtime }
            )

            await state.bootstrap()
            await state.loadSettingsData()
            // Awaited rather than polled: the check is a stored handle precisely so a test does
            // not have to guess how many yields a resolver takes.
            await state.profileNostrAddressCheckTask?.value

            #expect(state.publishedNostrAddressVerification == expected)
            #expect(state.profileNostrAddressSeal == expected)
        }
    }

    /// A domain that cannot be reached has verified nothing, and says so by drawing no seal rather
    /// than by reporting a network error over a field nobody asked to publish.
    @MainActor
    @Test func anUnreachableDomainLeavesTheAddressUnverifiedAndSilent() async throws {
        let accountIdHex = String(repeating: "9a", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "marmota",
                displayName: "Marmota",
                about: nil,
                picture: nil,
                nip05: "marmota@offline.example",
                lud16: nil
            )
        )
        let state = WorkspaceState(
            nip05Resolver: StubNIP05Resolver(accountReferences: [:]),
            clientFactory: { runtime }
        )

        await state.bootstrap()
        await state.loadSettingsData()
        await state.profileNostrAddressCheckTask?.value

        #expect(state.publishedNostrAddressVerification == .unverified)
        #expect(state.lastError == nil)
    }

    /// `wn-ios-prototype`'s rule, verbatim: editing a verified address makes the draft unverified,
    /// and re-entering the stored value restores the seal before Save is ever pressed. No network
    /// call is made for either — a keystroke must not fire a request at a half-typed domain.
    @MainActor
    @Test func editingTheAddressDropsTheSealAndRetypingItRestoresIt() async throws {
        let accountIdHex = String(repeating: "7b", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "marmota",
                displayName: "Marmota",
                about: nil,
                picture: nil,
                nip05: "marmota@example.com",
                lud16: nil
            )
        )
        let resolver = StubNIP05Resolver(accountReferences: ["marmota@example.com": accountIdHex])
        let state = WorkspaceState(nip05Resolver: resolver, clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()
        await state.profileNostrAddressCheckTask?.value
        #expect(state.profileNostrAddressSeal == .verified)

        state.profileDraft.nip05 = "marmota@elsewhere.example"
        #expect(state.profileNostrAddressSeal == .unverified)
        // The stored verdict is untouched — it is a statement about the published value.
        #expect(state.publishedNostrAddressVerification == .verified)

        state.profileDraft.nip05 = "MARMOTA@example.com"
        #expect(state.profileNostrAddressSeal == .verified, "the stored value retyped lost its seal")

        state.profileDraft.nip05 = ""
        #expect(state.profileNostrAddressSeal == .none)
    }

    @Test func aBareDomainAndItsRootAddressAreOneAddressAndNothingElseIs() {
        #expect(NIP05Identifier.isSameAddress("example.com", "_@example.com"))
        #expect(NIP05Identifier.isSameAddress("  Example.COM. ", "_@example.com"))
        #expect(NIP05Identifier.isSameAddress("Alice@Example.com", "alice@example.com"))
        // Text that does not parse is compared as text, ignoring case.
        #expect(NIP05Identifier.isSameAddress("Not An Address", "not an address"))
        #expect(!NIP05Identifier.isSameAddress("example.co", "_@example.com"))
        #expect(!NIP05Identifier.isSameAddress("alice@example.com", "_@example.com"))
        #expect(!NIP05Identifier.isSameAddress("example.com", "not an address"))
        #expect(!NIP05Identifier.isSameAddress("", "_@example.com"))
        // Two domains can fold to the same text without being the same host: ß is not ss.
        #expect(!NIP05Identifier.isSameAddress("straße.de", "strasse.de"))
        #expect(NIP05Identifier.isSameAddress("Straße.DE", "straße.de"))
    }

    @MainActor
    @Test func aBareDomainKeepsTheSealOfTheRootAddressItSpellsAndNothingElse() async throws {
        let accountIdHex = String(repeating: "7c", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [account])
        runtime.installProfile(
            accountIdHex: accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "root", displayName: "Root", about: nil, picture: nil,
                nip05: "_@example.com", lud16: nil)
        )
        let resolver = StubNIP05Resolver(accountReferences: ["_@example.com": accountIdHex])
        let state = WorkspaceState(nip05Resolver: resolver, clientFactory: { runtime })
        await state.bootstrap()
        await state.loadSettingsData()
        await state.profileNostrAddressCheckTask?.value
        #expect(state.profileNostrAddressSeal == .verified)

        // The bare spelling is the same address, so it keeps the seal.
        state.profileDraft.nip05 = "Example.COM."
        #expect(state.profileNostrAddressSeal == .verified)
        // A half-typed domain, or another name on the same domain, does not.
        state.profileDraft.nip05 = "example.co"
        #expect(state.profileNostrAddressSeal == .unverified)
        state.profileDraft.nip05 = "alice@example.com"
        #expect(state.profileNostrAddressSeal == .unverified)
    }

    /// What Save is allowed to be pressed on: a name, and an address that is either absent or
    /// address-shaped.
    @MainActor
    @Test func saveIsGatedOnANameAndAnAddressThatParses() async throws {
        let accountIdHex = String(repeating: "3c", count: 32)
        let account = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: accountIdHex,
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let state = WorkspaceState(clientFactory: { FakeMarmotRuntime(accounts: [account]) })

        await state.bootstrap()
        await state.loadSettingsData()

        state.profileDraft.displayName = "Marmota"
        state.profileDraft.nip05 = ""
        #expect(state.isProfileNostrAddressDraftValid)
        #expect(state.canSaveProfileEdits)

        state.profileDraft.nip05 = "marmota"
        #expect(state.isProfileNostrAddressDraftValid == false)
        #expect(state.canSaveProfileEdits == false)

        state.profileDraft.nip05 = "marmota@example.com"
        #expect(state.canSaveProfileEdits)

        state.profileDraft.displayName = "   \n\t "
        #expect(state.canSaveProfileEdits == false)
    }

    /// The baseline is account-scoped. Carried across a switch, account A's name, about and
    /// picture would be restorable onto account B by pressing Cancel — and B's untouched form would
    /// come up showing Cancel and Save, because it differs from A's profile in every field.
    @MainActor
    @Test func switchingAccountsDropsTheProfileBaseline() async throws {
        let first = AccountSummaryFfi(
            label: "First",
            accountIdHex: String(repeating: "1a", count: 32),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let second = AccountSummaryFfi(
            label: "Second",
            accountIdHex: String(repeating: "2b", count: 32),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [first, second])
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()
        state.profileDraft.displayName = "Half-typed"
        #expect(state.hasUnsavedProfileEdits)

        let target = try #require(state.accounts.first { $0.accountIdHex == second.accountIdHex })
        state.selectAccount(target)

        #expect(state.publishedProfile == nil)
        #expect(state.hasUnsavedProfileEdits == false, "B's untouched form came up asking to be saved")
        #expect(state.publishedNostrAddressVerification == .none)
    }

    /// Signing in to another profile does not go through `selectAccount`. When the new one's profile
    /// then cannot be read, Save must not publish the first one's under it.
    @MainActor
    @Test func signingInToAnotherProfileDropsTheFirstOnesBaseline() async throws {
        let first = desktopAccount()
        let second = AccountSummaryFfi(
            label: "Second",
            accountIdHex: String(repeating: "2b", count: 32),
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [first], createdAccount: second)
        let state = WorkspaceState(clientFactory: { runtime })
        await state.bootstrap()
        await state.loadSettingsData()
        try #require(state.isProfileFormEnabled)

        runtime.userProfileError = FakeMarmotRuntimeError.unused
        state.loginIdentity = "nsec1second"
        await state.login()
        try #require(state.activeAccount?.accountIdHex == second.accountIdHex)
        await state.loadSettingsData()

        let isFormOpen = state.isProfileFormEnabled
        #expect(!isFormOpen)
        await state.saveProfile()
        #expect(runtime.publishUserProfileCallCount == 0)
    }

    @MainActor
    @Test func staleProfileSaveDoesNotClobberSwitchedAccount() async throws {
        // Issue #287: `saveProfile` captures `accountRef` for the publish but writes `profileDraft` /
        // the `accounts[]` entry via the live active account afterward. On an A→B switch while the
        // publish is in flight, account A's just-published name must not be misattributed to B.
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installRelayLists(
            defaultRelays: ["wss://published.example"],
            bootstrapRelays: ["wss://bootstrap.example"],
            nip65: ["wss://nip65.example"],
            inbox: ["wss://inbox.example"]
        )
        runtime.installProfile(
            accountIdHex: accountB.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "backup",
                displayName: "Backup Original",
                about: nil,
                picture: nil,
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        await state.loadSettingsData()
        #expect(state.activeAccountId == "Desktop Account")

        // Arm the gate so account A's publish suspends in-flight.
        runtime.publishUserProfileGateEnabled = true
        state.profileDraft.displayName = "Desktop Renamed"
        async let staleSave: Void = state.saveProfile()
        while !runtime.didReachPublishUserProfileGate {
            await Task.yield()
        }

        // Switch to account B and load its settings to completion.
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        state.selectAccountFromSettings(backupAccount)
        #expect(state.activeAccountId == "Backup Account")
        await state.loadSettingsData()
        #expect(state.profileDraft.displayName == "Backup Original")

        // Release account A's stale publish; its post-await write must not touch account B's state.
        runtime.releasePublishUserProfileGate()
        _ = await staleSave

        #expect(state.profileDraft.displayName == "Backup Original")
        let backupEntry = try #require(state.accounts.first { $0.id == "Backup Account" })
        #expect(backupEntry.displayName == "Backup Original")
    }

    @MainActor
    @Test func staleSettingsProfileLoadDoesNotClobberSwitchedAccount() async throws {
        // Issue #283: `performSettingsLoad` reads `userProfile` over the non-cancellation-aware FFI
        // boundary, then writes `profileDraft` and — via the live `activeAccountId` —
        // `updateActiveAccountProfile`. On an A→B switch while account A's read is in flight, A's
        // profile must not overwrite B's freshly-loaded `profileDraft` or B's `accounts[]` entry.
        let accountA = AccountSummaryFfi(
            label: "Desktop Account",
            accountIdHex: "abcdef1234567890abcdef1234567890abcdef1234567890abcdef1234567890",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let accountB = AccountSummaryFfi(
            label: "Backup Account",
            accountIdHex: "1111111111111111111111111111111111111111111111111111111111111111",
            localSigning: true,
            externalSigning: false,
            signedOut: false,
            running: true,
            unlinked: false
        )
        let runtime = FakeMarmotRuntime(accounts: [accountA, accountB])
        runtime.installRelayLists(
            defaultRelays: ["wss://published.example"],
            bootstrapRelays: ["wss://bootstrap.example"],
            nip65: ["wss://nip65.example"],
            inbox: ["wss://inbox.example"]
        )
        runtime.installProfile(
            accountIdHex: accountA.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "desktop",
                displayName: "Desktop Original",
                about: nil,
                picture: "https://example.com/desktop.png",
                nip05: nil,
                lud16: nil
            )
        )
        runtime.installProfile(
            accountIdHex: accountB.accountIdHex,
            profile: UserProfileMetadataFfi(
                name: "backup",
                displayName: "Backup Original",
                about: nil,
                picture: "https://example.com/backup.png",
                nip05: nil,
                lud16: nil
            )
        )
        let state = WorkspaceState(clientFactory: { runtime })

        await state.bootstrap()
        #expect(state.activeAccountId == "Desktop Account")

        // Arm the gate so account A's profile read suspends in-flight.
        runtime.userProfileGateEnabled = true
        async let staleLoad: Void = state.loadSettingsData()
        while !runtime.didReachUserProfileGate {
            await Task.yield()
        }

        // Switch to account B and load its settings to completion.
        let backupAccount = try #require(state.accounts.first { $0.id == "Backup Account" })
        state.selectAccountFromSettings(backupAccount)
        #expect(state.activeAccountId == "Backup Account")
        await state.loadSettingsData()
        #expect(state.profileDraft.displayName == "Backup Original")

        // Release account A's stale read; its post-await writes must not touch account B's state.
        runtime.releaseUserProfileGate()
        _ = await staleLoad

        #expect(state.profileDraft.displayName == "Backup Original")
        #expect(state.profileDraft.picture == "https://example.com/backup.png")
        let backupEntry = try #require(state.accounts.first { $0.id == "Backup Account" })
        #expect(backupEntry.displayName == "Backup Original")
        #expect(backupEntry.pictureURL == "https://example.com/backup.png")
    }

    // MARK: - Relay editing (issues #18, #287; prototype Relays flows)

    /// The account + relay lists every relay-editing test below starts from: one relay in each
    /// list, so a role can be turned off without being the last of its kind.
    @MainActor
    private func relayEditingModel() async -> (RelaySettingsViewModel, FakeMarmotRuntime) {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installRelayLists(
            defaultRelays: ["wss://published.example"],
            bootstrapRelays: ["wss://bootstrap.example"],
            nip65: ["wss://profile.example", "wss://both.example"],
            inbox: ["wss://inbox.example", "wss://both.example"]
        )
        let model = RelaySettingsViewModel(accountRef: "Desktop Account", runtime: runtime)
        await model.load()
        return (model, runtime)
    }

    /// Every change publishes a whole list, so one made over lists nobody has read would replace the
    /// account's own relays with the defaults.
    @MainActor
    @Test func nothingIsPublishedOverRelayListsThatWereNotRead() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.installRelayLists(
            defaultRelays: ["wss://published.example"],
            bootstrapRelays: ["wss://bootstrap.example"],
            nip65: ["wss://profile.example"],
            inbox: ["wss://inbox.example"]
        )
        runtime.relayListsError = FakeMarmotRuntimeError.unused
        let model = RelaySettingsViewModel(accountRef: "Desktop Account", runtime: runtime)
        await model.load()

        #expect(model.endpoints.isEmpty)
        let added = await model.addRelay("wss://new.example", roles: [.profile, .inbox])
        await model.setRole(.inbox, isEnabled: false, forRelay: RelayRole.inbox.defaultRelays[0])
        await model.restoreDefaults()
        #expect(!added)
        #expect(runtime.relayLists.nip65.relays == ["wss://profile.example"])
        #expect(runtime.relayLists.inbox.relays == ["wss://inbox.example"])

        runtime.relayListsError = nil
        await model.load()
        #expect(await model.addRelay("wss://new.example", roles: [.profile, .inbox]))
        #expect(runtime.relayLists.nip65.relays == ["wss://profile.example", "wss://new.example"])
        #expect(runtime.relayLists.inbox.relays == ["wss://inbox.example", "wss://new.example"])
    }

    /// A settings page that closes cancels its load, and MarmotKit drops an async read whose task is
    /// cancelled. A page opened meanwhile waits for that read instead of starting its own, so what
    /// the read finds has to arrive all the same.
    @MainActor
    @Test func whatASettingsPageAskedForArrivesAfterItCloses() async {
        let settings = SettingsViewModel(
            account: AccountItem.samples[0], runtime: FakeMarmotRuntime(accounts: []))
        let closedPage = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await settings.relays.load()
            await settings.keyPackageSettings.loadLocalInventory()
            await settings.quarantinedGroups.load()
            await settings.storage.load()
            await settings.diagnostics.load()
        }
        await closedPage.value

        #expect(settings.relays.settings != nil)
        #expect(settings.keyPackageSettings.hasLoadedInventory)
        #expect(settings.keyPackageSettings.securityStatus != nil)
        #expect(settings.quarantinedGroups.hasReadGroups)
        #expect(settings.storage.policy != nil)
        #expect(settings.diagnostics.auditSettings != nil)
        #expect(settings.diagnostics.hasLoadedAuditLogs)
        #expect(settings.diagnostics.retention.retention != nil)
    }

    /// A read that goes on after its page closed can end after something was changed on that page.
    @MainActor
    @Test func aStorageLimitSavedDuringAReadStays() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let model = StorageSettingsViewModel(
            accountRef: "account", runtime: runtime, attachmentPolicyController: nil)
        await model.load()
        let limits = try #require(model.policy)
        // The read sees the limit between two changes, and the second one goes back to the first value.
        runtime.attachmentPolicy.retainedBytes += 1
        let read = await heldSettingsRead(of: runtime) { await model.load() }

        await model.saveLimits(
            retainedBytes: limits.retainedBytes, diskReserve: limits.diskReserve,
            transferLimit: limits.transferLimit)
        runtime.settingsReadGate.release()
        await read.value

        #expect(model.policy == limits)
    }

    @MainActor
    @Test func aGroupRecoveredDuringAReadStaysGone() async {
        let one = AppQuarantinedGroupFfi(groupIdHex: "one", reason: .openMlsGroupMissing)
        let two = AppQuarantinedGroupFfi(groupIdHex: "two", reason: .openMlsGroupMissing)
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.quarantinedGroupRecords = [one]
        let model = QuarantinedGroupsViewModel(accountRef: "account", runtime: runtime)
        await model.load()
        // The page does not show the second one yet.
        runtime.quarantinedGroupRecords = [one, two]
        let read = await heldSettingsRead(of: runtime) { await model.load() }

        await model.retry("one")
        runtime.settingsReadGate.release()
        await read.value

        #expect(model.groups == [two])
    }

    @MainActor
    @Test func aRefreshOfTheKeyPackagesDuringAReadStays() async throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.localKeyPackagesGate.isEnabled = true
        // The gate blocks a thread, so nothing may be left waiting at it when the test gives up.
        defer {
            runtime.localKeyPackagesGate.isEnabled = false
            runtime.localKeyPackagesGate.release()
        }
        let model = KeyPackageSettingsViewModel(accountRef: "account", runtime: runtime)
        let read = Task { await model.loadLocalInventory() }
        let isHeld = await waitFor { runtime.localKeyPackagesGate.didReach }
        try #require(isHeld)

        runtime.keyPackages = [
            AccountKeyPackageFfi(
                accountRef: "account", accountIdHex: "account", keyPackageId: "new", keyPackageRefHex: "new",
                eventIdHex: "new", publishedAt: 1_700_000_000, keyPackageBytes: 1_000, sourceRelays: [],
                local: true, relay: true)
        ]
        await model.refresh()
        runtime.localKeyPackagesGate.release()
        await read.value

        #expect(model.inventory.map(\.record.keyPackageId) == ["new"])
    }

    /// Starts `load` and returns once MarmotKit has its answer, which waits at the gate.
    @MainActor
    private func heldSettingsRead(
        of runtime: FakeMarmotRuntime, _ load: @escaping @MainActor () async -> Void
    ) async -> Task<Void, Never> {
        runtime.settingsReadGate.isEnabled = true
        let read = Task { await load() }
        await runtime.settingsReadGate.waitUntilReached()
        return read
    }

    @MainActor
    @Test func addRelayRejectsCleartextPublicWsRelay() async throws {
        let (model, runtime) = await relayEditingModel()
        let before = model.settings

        await model.addRelay("ws://relay.example.com", roles: [.profile])

        #expect(model.settings == before)
        #expect(runtime.lastSetNip65BootstrapRelays.isEmpty)
        #expect(model.error == .invalidURL)
    }

    @MainActor
    @Test func addRelayAcceptsSecureAndLoopbackRelays() async throws {
        let (model, _) = await relayEditingModel()

        await model.addRelay("wss://relay.example.com", roles: [.profile])
        await model.addRelay("ws://127.0.0.1:7000", roles: [.profile])

        #expect(
            model.settings?.nip65 == [
                "wss://profile.example", "wss://both.example", "wss://relay.example.com", "ws://127.0.0.1:7000",
            ])
        #expect(!RelayURLValidator.isCleartext("wss://relay.example.com"))
        #expect(RelayURLValidator.isCleartext("ws://127.0.0.1:7000"))
    }

    /// A trailing slash is not a different relay, so adding `wss://both.example/` must be seen as
    /// the duplicate it is rather than appended beside the entry it matches.
    @MainActor
    @Test func addRelayTreatsATrailingSlashAsTheSameRelay() async throws {
        let (model, _) = await relayEditingModel()
        let before = model.settings

        await model.addRelay("wss://both.example/", roles: [.profile, .inbox])

        #expect(model.settings == before)
    }

    /// The Add Relay sheet puts a new relay on both lists in one action: two published lists from
    /// one press.
    @MainActor
    @Test func addRelayAssignsEveryRoleInOneAction() async throws {
        let (model, _) = await relayEditingModel()

        #expect(await model.addRelay("wss://new.example", roles: [.profile, .inbox]))

        #expect(model.settings?.nip65.contains("wss://new.example") == true)
        #expect(model.settings?.inbox.contains("wss://new.example") == true)
        let endpoint = try #require(model.endpoints.first { $0.id == "wss://new.example" })
        #expect(endpoint.roles == [.profile, .inbox])
    }

    @MainActor
    @Test func partiallyPublishedRelayRetriesOnlyTheMissingList() async throws {
        let (model, runtime) = await relayEditingModel()
        let relay = "wss://new.example"
        var partial = PartialRelayAdditions()
        #expect(partial.isDuplicate("wss://profile.example", endpoints: model.endpoints))
        let failure = URLError(.cannotConnectToHost)
        runtime.relayPublishErrors = [.inbox: failure]

        var sheetError: RelaySettingsError?
        let completed = await model.addRelay(relay, roles: [.profile, .inbox]) { sheetError = $0 }
        #expect(!completed)
        #expect(model.settings?.nip65.contains(relay) == true)
        #expect(model.settings?.inbox.contains(relay) == false)
        #expect(sheetError == .unavailable(L10n.string("Relay update failed")))
        #expect(model.error == nil)

        partial.recordFailure(for: relay, endpoints: model.endpoints)
        // A different relay can fail before the original partial publication is retried.
        let storageError = MarmotKitError.StorageFull(details: "disk full")
        runtime.relayPublishErrors = [.profile: storageError]
        let otherAdded = await model.addRelay("wss://second.example", roles: [.profile, .inbox]) {
            sheetError = $0
        }
        #expect(!otherAdded)
        #expect(sheetError == .unavailable(UserFacingError.message(for: storageError)))

        partial.recordFailure(for: "wss://second.example", endpoints: model.endpoints)
        #expect(!partial.isDuplicate(relay, endpoints: model.endpoints))

        // Inbox is available again. Profile already succeeded and cannot be reached this time.
        runtime.relayPublishErrors = [.profile: failure]
        #expect(await model.addRelay(relay, roles: [.profile, .inbox]))
        #expect(model.settings?.nip65.contains(relay) == true)
        #expect(model.settings?.inbox.contains(relay) == true)
        #expect(partial.isDuplicate(relay, endpoints: model.endpoints))
        #expect(model.error == nil)
    }

    @MainActor
    @Test func setRelayRoleTurnsOneListOffWithoutTouchingTheOther() async throws {
        let (model, _) = await relayEditingModel()

        await model.setRole(.inbox, isEnabled: false, forRelay: "wss://both.example")

        #expect(model.settings?.inbox == ["wss://inbox.example"])
        #expect(model.settings?.nip65 == ["wss://profile.example", "wss://both.example"])
    }

    /// The core refuses to publish an empty relay list, so the last relay of a role cannot be
    /// unassigned — and the refusal has to happen here, not only in the disabled toggle.
    @MainActor
    @Test func turningOffARolesOnlyRelayIsRefused() async throws {
        let (model, _) = await relayEditingModel()
        await model.setRole(.inbox, isEnabled: false, forRelay: "wss://both.example")
        let before = model.settings

        await model.setRole(.inbox, isEnabled: false, forRelay: "wss://inbox.example")

        #expect(model.settings == before)
        #expect(model.error == .lastRelay(.inbox))
        #expect(model.settings?.isOnlyRelay("wss://inbox.example", for: .inbox) == true)
        #expect(model.settings?.rolesDependingOnly(on: "wss://inbox.example") == [.inbox])
    }

    @MainActor
    @Test func removingARelayARoleDependsOnIsRefused() async throws {
        let (model, _) = await relayEditingModel()
        let before = model.settings

        await model.removeRelay("wss://profile.example")
        #expect(model.settings != before)

        // `wss://both.example` is now the only profile relay, so it cannot go.
        let afterFirstRemoval = model.settings
        await model.removeRelay("wss://both.example")
        #expect(model.settings == afterFirstRemoval)
        #expect(model.error == .lastRelay(.profile))
    }

    @MainActor
    @Test func removeRelayDropsItFromEveryListItIsIn() async throws {
        let (model, _) = await relayEditingModel()

        await model.removeRelay("wss://both.example")

        #expect(model.settings?.nip65 == ["wss://profile.example"])
        #expect(model.settings?.inbox == ["wss://inbox.example"])
        #expect(!model.endpoints.contains { $0.id == "wss://both.example" })
    }

    @MainActor
    @Test func restoreDefaultRelaysRewritesBothLists() async throws {
        let (model, _) = await relayEditingModel()
        #expect(model.settings?.isDefaultRelayConfiguration == false)

        await model.restoreDefaults()

        #expect(model.settings?.nip65 == MarmotClient.accountRelays)
        #expect(model.settings?.inbox == MarmotClient.seedRelays)
        #expect(model.settings?.isDefaultRelayConfiguration == true)
    }

    /// One union list, the prototype's overview: a relay in both lists is one row carrying both
    /// roles, not two rows.
    @MainActor
    @Test func relayEndpointsUnionBothListsWithoutDuplicating() async throws {
        let (model, _) = await relayEditingModel()

        let endpoints = model.endpoints

        #expect(endpoints.map(\.id) == ["wss://profile.example", "wss://both.example", "wss://inbox.example"])
        #expect(endpoints[0].roles == [.profile])
        #expect(endpoints[1].roles == [.profile, .inbox])
        #expect(endpoints[2].roles == [.inbox])
    }

    @MainActor
    @Test func diagnosticLogExportPreservesTheOriginalJSONLBytes() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostic-log-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("audit.jsonl")
        let original = Data("{\"event\":1}\n{\"event\":2}\n".utf8)
        try original.write(to: url)

        let runtime = FakeMarmotRuntime(accounts: [])
        runtime.storedAuditLogFiles = [
            AuditLogFileFfi(
                accountRef: "account",
                path: url.path,
                fileName: url.lastPathComponent,
                sizeBytes: UInt64(original.count),
                modifiedAtMs: 2
            )
        ]
        let model = DiagnosticsSettingsViewModel(runtime: runtime)

        let snapshot = try await model.diagnosticLogExport()

        #expect(snapshot.fileName == "audit.jsonl")
        #expect(snapshot.data == original)
    }

    @Test func diagnosticLogExportRejectsAnIncompleteFinalJSONLRecord() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("diagnostic-log-incomplete-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("audit.jsonl")
        let incomplete = Data("{\"event\":1}".utf8)
        try incomplete.write(to: url)
        let file = AuditLogFileFfi(
            accountRef: "account",
            path: url.path,
            fileName: url.lastPathComponent,
            sizeBytes: UInt64(incomplete.count),
            modifiedAtMs: 1
        )

        #expect(throws: DiagnosticLogExport.ExportError.self) {
            try DiagnosticLogExport.snapshot(file: file)
        }
    }
}
