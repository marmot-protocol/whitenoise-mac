// coverage:ignore-file
//
//  DebugLockPart.swift
//
//  App Lock: the screen that covers each window, and its settings.
//

#if DEBUG
    import MarmotKit
    import SwiftUI

    enum DebugLockPart {
        static let part = DebugPart(title: "App Lock", sections: [locked, settings])

        /// Which windows are open when White Noise locks.
        enum Windows { case chats, setup, settings, mediaLibrary }
        enum Unlock { case notYet, asking, cancelled, failed }

        static func locked(
            _ title: String, _ note: String, over windows: Windows = .chats, _ unlock: Unlock = .notYet
        ) -> DebugScreen {
            let answer: DebugOwnerAuthenticator.Answer =
                switch unlock {
                case .notYet: .approve
                case .asking: .wait
                case .cancelled: .cancel
                case .failed: .fail
                }
            var scenario = DebugScenario(
                start: windows == .setup ? .setup : .chats, settingsPage: windows == .settings ? .profile : nil,
                prepare: { app in
                    if windows == .setup { app.runtime.onboardingState = DebugSetup.untouched }
                })
            scenario.ownerAuthenticator = DebugOwnerAuthenticator(answer)
            scenario = scenario.then { app in
                switch windows {
                case .chats: break
                case .setup:
                    // The window has to be the card first, or it may keep the card's size.
                    await app.wait {
                        app.onboarding?.snapshot != nil && app.window?.frame.width == OnboardingLayout.cardWidth
                    }
                    try? await Task.sleep(for: .milliseconds(500))
                case .settings:
                    await app.wait { app.settingsWindow != nil && app.settings.isPresented }
                    try? await Task.sleep(for: .milliseconds(300))
                case .mediaLibrary:
                    app.mediaLibrary.open()
                    await app.wait { app.mediaLibraryWindow != nil && app.shows("Files") }
                }
                app.workspace.preferences.appLock.setEnabled(true)
                app.appLock.lockNow()
                await app.wait { app.shows("appLock.unlockButton") }
                switch unlock {
                case .notYet: break
                case .asking, .cancelled, .failed: await app.press("appLock.unlockButton")
                }
            }
            let place: DebugPlace =
                switch windows {
                // The setup card's window goes to the chats' size when it locks.
                case .chats, .setup, .mediaLibrary: .window
                case .settings: .settings
                }
            return DebugScreen(title, note, scenario).shows(in: place) { app in
                guard app.appLock.isLocked, app.shows("appLock.screen"),
                    windows != .setup || app.workspace.phase == .onboarding,
                    windows != .mediaLibrary || app.mediaLibraryWindow != nil
                else { return false }
                return switch unlock {
                case .notYet: app.canPress("appLock.unlockButton") && app.appLock.unlockError == nil
                case .asking: app.appLock.isAuthenticating && app.showsText("Unlocking…")
                case .cancelled: app.shows("appLock.error") && app.showsText("Authentication was canceled.")
                case .failed: app.shows("appLock.error") && app.canPress("appLock.unlockButton")
                }
            }
        }

        private static let locked = DebugSection(
            "White Noise Locked",
            [
                locked("locked", "Lock White Noise was chosen, the Mac slept, or White Noise was just opened."),
                locked("unlocking", "The Mac is asking for Touch ID or the password.", .asking),
                locked("canceled", "Cancel was pressed when the Mac asked.", .cancelled),
                locked("couldn’t unlock", "The Mac couldn’t check who is there.", .failed),
                locked(
                    "during setup", "The Mac slept while a profile was being set up. The small window grew.",
                    over: .setup),
                locked("Settings", "White Noise locked while Settings was open.", over: .settings),
                locked(
                    "Settings, couldn’t unlock", "Unlock was pressed in Settings and Cancel when the Mac asked.",
                    over: .settings, .cancelled),
                locked("Media & Files", "White Noise locked while Media & Files was open.", over: .mediaLibrary),
            ])

        enum Setting {
            case off
            case on(AppLockDelay)
            case turningOn, turningOff, unavailable, couldntTurnOff
        }

        private static func setting(_ title: String, _ note: String, _ setting: Setting) -> DebugScreen {
            let startsOn: AppLockDelay? =
                switch setting {
                case .off, .turningOn, .unavailable: nil
                case .on(let delay): delay
                case .turningOff, .couldntTurnOff: .fiveMinutes
                }
            var scenario = DebugScenario(
                settingsPage: .privacySecurity,
                prepare: { app in
                    let preference = app.workspace.preferences.appLock
                    if let startsOn {
                        preference.setEnabled(true)
                        preference.setDelay(startsOn)
                    }
                },
                act: { app in
                    switch setting {
                    case .off, .on: break
                    case .turningOn, .turningOff, .unavailable, .couldntTurnOff:
                        await app.press("settings.appLock.toggle")
                    }
                })
            switch setting {
            case .off, .on: break
            case .turningOn, .turningOff: scenario.ownerAuthenticator = DebugOwnerAuthenticator(.wait)
            case .unavailable: scenario.ownerAuthenticator = DebugOwnerAuthenticator(.unavailable)
            case .couldntTurnOff: scenario.ownerAuthenticator = DebugOwnerAuthenticator(.fail)
            }
            return DebugScreen(title, note, scenario).shows(in: .settings) { app in
                let lock = app.appLock
                guard app.settings.page == .privacySecurity, app.shows("settings.appLock.toggle"), !lock.isLocked,
                    lock.preference.isEnabled == (startsOn != nil)
                else { return false }
                return switch setting {
                case .off: !app.canPress("settings.appLock.lockNow")
                case .on(let delay): lock.preference.delay == delay && app.canPress("settings.appLock.lockNow")
                case .turningOn, .turningOff: lock.isTogglingSetting
                case .unavailable, .couldntTurnOff:
                    lock.settingsError.map { app.showsText($0) } == true
                }
            }
        }

        private static let settings = DebugSection(
            "App Lock Settings",
            [
                setting("off", "App Lock hasn’t been turned on.", .off),
                setting("on", "White Noise locks five minutes after switching away.", .on(.fiveMinutes)),
                setting(
                    "locks immediately", "White Noise locks as soon as another app is in front.", .on(.immediately)),
                setting("only by hand", "White Noise never locks by itself after switching away.", .on(.manualOnly)),
                setting("turning on", "The Mac is asking for Touch ID or the password.", .turningOn),
                setting("turning off", "The Mac is asking for Touch ID or the password.", .turningOff),
                setting("couldn’t turn on", "This Mac has no way to check who is there.", .unavailable),
                setting("couldn’t turn off", "The Mac couldn’t check who is there.", .couldntTurnOff),
            ])
    }
#endif
