// coverage:ignore-file
//
//  DebugSettingsPart+Profile.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        static func openSwitcher(_ app: DebugApp) async {
            for _ in 0..<5 {
                try? await Task.sleep(for: .milliseconds(400))
                if app.shows("sidebar.profileSwitcher.panel") { return }
                await sidebarAction("settings.sidebar.switch-profile", on: app)
            }
        }
        static func portrait(_ app: DebugApp) {
            var profile = DebugFixtures.profile("Alice")
            profile.picture = DebugPictures.Scene.sea.profilePictureURL
            profile.about = "Walking the coast and collecting postcards."
            app.runtime.installProfile(accountIdHex: app.owner.accountIdHex, profile: profile)
        }

        static func edit(
            _ title: String, _ note: String, _ change: @escaping @MainActor (WorkspaceState) -> Void,
            check: @escaping @MainActor (WorkspaceState) -> Bool
        ) -> DebugScreen {
            page(
                .profile, title, note,
                act: { app in
                    await app.wait { app.workspace.publishedProfile != nil && !app.workspace.isLoadingSettings }
                    change(app.workspace)
                    await bottom(app)
                },
                check: { app in app.workspace.publishedProfile != nil && check(app.workspace) })
        }

        static func notificationsPage(
            _ title: String, _ note: String, _ status: LocalNotificationAuthorizationStatus,
            _ preview: NotificationPreviewMode, enabled: Bool = true, saving: Bool = false, error: String? = nil
        ) -> DebugScreen {
            page(
                .notifications, title, note,
                act: { app in
                    let workspace = app.workspace
                    await app.wait { workspace.publishedProfile != nil && !workspace.isLoadingSettings }
                    workspace.notificationAuthorizationStatus = status
                    workspace.notificationSettings.localNotificationsEnabled = enabled
                    workspace.notificationPreviewMode = preview
                    workspace.isSavingNotifications = saving
                    if let error { workspace.setSettingsError(error) }
                },
                check: { app in
                    let workspace = app.workspace
                    return workspace.publishedProfile != nil && workspace.notificationAuthorizationStatus == status
                        && workspace.notificationPreviewMode == preview
                        && workspace.notificationSettings.localNotificationsEnabled == enabled
                        && workspace.isSavingNotifications == saving
                        && (error == nil || app.settings.lastError == error)
                })
        }
        static let window = DebugSection(
            "Settings Window",
            [
                page(.profile, "one profile", "Only one person uses this Mac.") {
                    $0.workspace.publishedProfile != nil && $0.workspace.signedInAccounts.count == 1
                },
                page(.profile, "two profiles", "Two profiles are signed in.", profiles: Array(profiles.prefix(2))) {
                    $0.workspace.signedInAccounts.count == 2
                },
                page(
                    .profile, "switch profile", "The list opens from the profile card.", profiles: profiles,
                    act: openSwitcher
                ) { $0.shows("sidebar.profileSwitcher.panel") },
                page(
                    .appearance, "back and forward", "Someone went back to Appearance from Data Usage.",
                    act: { app in
                        app.settings.navigate(to: .preferences)
                        app.settings.navigate(to: .appearance)
                        app.settings.navigate(to: .storage)
                        app.settings.goBack()
                    }
                ) { $0.settings.canGoForward && $0.settings.canGoBack },
                page(.profile, "offline", "This Mac has lost its connection.", offline: true) {
                    $0.workspace.isOffline
                },
                page(
                    .privacySecurity, "busy", "A profile is being removed.",
                    act: { app in
                        app.workspace.isRemovingAccount = true
                        await app.wait { model(app)?.diagnostics.showsRetention == true }
                        await bottom(app)
                        if let table = descendants(app.settingsWindow?.contentView).compactMap({ $0 as? NSOutlineView })
                            .first
                        {
                            table.scrollRowToVisible(max(0, table.numberOfRows - 1))
                        }
                    }
                ) { $0.workspace.isAccountMutationInProgress },
                page(
                    .appearance, "in German", "Longer labels share the same space.",
                    language: .german
                ) { $0.workspace.languagePreference == .german },
            ])

        static let profile = DebugSection(
            "Profile Settings",
            [
                page(
                    .profile, "lockdown mode", "Profile pictures wait for a click.",
                    prepare: { app in
                        portrait(app)
                        app.settings.mediaPolicy = MediaAutoDownloadPolicy(isLockdownModeEnabled: true)
                    }
                ) { $0.workspace.publishedProfile != nil && $0.settings.mediaPolicy?.isLockdownModeEnabled == true },
                page(
                    .profile, "with a photo", "The profile has a name, a photo and a short introduction.",
                    prepare: { portrait($0) }
                ) { $0.workspace.publishedProfile?.picture == DebugPictures.Scene.sea.profilePictureURL },
                page(
                    .profile, "long name and introduction", "The introduction spans several lines.",
                    prepare: { app in
                        var profile = DebugFixtures.profile(DebugChats.Person.longName.name)
                        profile.about =
                            "Sketching the coast\nCollecting postcards\nLearning to sail\nMaking prints\nWalking the long way home\nUsually outdoors\nBack on Sunday"
                        app.runtime.installProfile(accountIdHex: app.owner.accountIdHex, profile: profile)
                    }
                ) { $0.workspace.profileDraft.about.contains("postcards") },
                edit(
                    "unsaved edits", "The introduction has changed.",
                    { $0.profileDraft.about = "Out walking until Sunday" }
                ) { $0.profileDraft.about.hasPrefix("Out") },
                edit("name cleared", "The new name is blank.", { $0.profileDraft.displayName = "" }) {
                    $0.profileDraft.displayName.isEmpty
                },
                page(
                    .profile, "privacy explained", "Someone chose Learn more below the form.",
                    act: { app in
                        await app.press("Learn more")
                        await bottom(app)
                    }
                ) { $0.shows("View less") },
                page(
                    .profile, "find a photo", "Someone is about to look for a picture online.", place: .settingsSheet,
                    act: { $0.workspace.isProfileImagePickerPresented = true }
                ) { $0.workspace.isProfileImagePickerPresented },
                page(
                    .profile, "loading", "The saved profile has yet to arrive.",
                    arrange: { app in
                        // Each gate holds one read, and the page can start its own again.
                        let reads = (0..<6).map { _ in app.holdRead() }
                        let owner = app.owner.accountIdHex
                        app.runtime.onUserProfileLookup = { id in
                            if id == owner { reads.first { !$0.didReach }?.passIfArmed() }
                        }
                    }
                ) { $0.workspace.isLoadingSettings && $0.workspace.publishedProfile == nil },
                page(
                    .profile, "refreshing", "The profile is being read again, and the form waits.",
                    act: { app in
                        await app.wait { app.workspace.publishedProfile != nil && !app.workspace.isLoadingSettings }
                        app.workspace.isLoadingSettings = true
                    }
                ) { $0.workspace.isLoadingSettings && $0.workspace.publishedProfile != nil },
                edit(
                    "saving", "The new introduction is being published.",
                    {
                        $0.profileDraft.about = "Back on Sunday"
                        $0.isSavingProfile = true
                    }
                ) { $0.isSavingProfile },
                edit(
                    "uploading a photo", "The chosen picture is still uploading.", { $0.isUploadingProfileImage = true }
                ) { $0.isUploadingProfileImage },
                page(
                    .profile, "couldn’t load", "The saved profile could not be read.",
                    arrange: { $0.runtime.userProfileError = MarmotKitError.TransportClosed }
                ) {
                    if case .failed = $0.workspace.profileReading { return true }
                    return false
                },
                page(
                    .profile, "couldn’t save", "The edits remain after saving failed.",
                    act: { app in
                        let workspace = app.workspace
                        await app.wait { workspace.publishedProfile != nil && !workspace.isLoadingSettings }
                        workspace.profileDraft.about = "Back on Sunday"
                        workspace.setSettingsError(failure)
                        await bottom(app)
                    }
                ) { $0.workspace.profileDraft.about == "Back on Sunday" && $0.showsText(failure) },
            ])

        static let addresses = DebugSection(
            "Profile Addresses",
            [
                edit(
                    "verified", "The address matches this profile.",
                    { workspace in
                        workspace.profileDraft.nip05 = "alice@coast.invalid"
                        workspace.profileReading = .published(workspace.profileDraft)
                        workspace.publishedNostrAddressVerification = .verified
                    }
                ) { $0.profileNostrAddressSeal == .verified },
                edit(
                    "checking", "The address is still being checked.",
                    { workspace in
                        workspace.profileDraft.nip05 = "alice@coast.invalid"
                        workspace.profileReading = .published(workspace.profileDraft)
                        workspace.publishedNostrAddressVerification = .checking
                    }
                ) { $0.profileNostrAddressSeal == .checking },
                edit(
                    "not verified", "The address could not be confirmed.",
                    { workspace in
                        workspace.profileDraft.nip05 = "alice@coast.invalid"
                        workspace.profileReading = .published(workspace.profileDraft)
                        workspace.publishedNostrAddressVerification = .unverified
                    }
                ) { $0.profileNostrAddressSeal == .unverified },
                edit("invalid address", "The new address has no domain.", { $0.profileDraft.nip05 = "alice@" }) {
                    !$0.isProfileNostrAddressDraftValid
                },
            ])

        static let notifications = DebugSection(
            "Notification Settings",
            [
                notificationsPage("message preview", "Banners include the message.", .authorized, .full),
                notificationsPage("sender only", "Banners name only the sender.", .authorized, .senderOnly),
                notificationsPage(
                    "hidden preview", "Banners keep the sender and message private.", .authorized, .hidden),
                notificationsPage(
                    "switched off", "Notifications are switched off in the app.", .authorized, .full, enabled: false),
                notificationsPage(
                    "permission needed", "This Mac has yet to ask for permission.", .notDetermined, .full),
                notificationsPage(
                    "permission refused", "Allow Notifications was pressed, but this Mac said no.", .notDetermined,
                    .full, error: WorkspaceState.notificationPermissionGuidance),
                notificationsPage("permission denied", "Notifications are off in System Settings.", .denied, .full),
                notificationsPage(
                    "still denied", "A switch was turned on while System Settings has notifications off.", .denied,
                    .full, error: WorkspaceState.notificationPermissionGuidance),
                notificationsPage(
                    "saving", "The notification choice is being saved.", .authorized, .full, saving: true),
                notificationsPage(
                    "couldn’t save", "The last change could not be saved.", .authorized, .full,
                    error: failure),
            ])
    }
#endif
