// coverage:ignore-file
//
//  DebugSettingsPart+Preferences.swift
//

#if DEBUG
    import AppKit
    import MarmotKit
    import SwiftUI

    extension DebugSettingsPart {
        final class LoginItem: LaunchAtLoginServicing {
            let status: LaunchAtLoginStatus
            init(_ status: LaunchAtLoginStatus) { self.status = status }
            func register() throws { throw CocoaError(.fileWriteNoPermission) }
            func unregister() throws { throw CocoaError(.fileWriteNoPermission) }
            func openSystemSettings() {}
        }
        static func login(_ title: String, _ note: String, _ status: LaunchAtLoginStatus) -> DebugScreen {
            page(
                .preferences, title, note, place: status == .requiresApproval ? .settings : .settingsSheet,
                prepare: { app in
                    app.settings.loginController = LaunchAtLoginController(service: LoginItem(status))
                },
                act: { app in
                    if status != .requiresApproval { await app.press("Launch White Noise at Login") }
                },
                check: { app in
                    guard let item = app.settings.loginController else { return false }
                    return status == .requiresApproval ? item.status == status : item.errorMessage != nil
                })
        }

        static func hasPopover(_ app: DebugApp) -> Bool {
            app.settingsWindow?.childWindows?.contains {
                !$0.className.contains("GlassEffect") && $0.isVisible && $0.frame.width > 100
            } == true
        }

        static func keepPickerOpen(_ name: String, in app: DebugApp) async {
            try? await Task.sleep(for: .milliseconds(450))
            // Its popover can close again while Settings is still opening.
            for _ in 0..<12 where !Task.isCancelled {
                if !hasPopover(app) { await app.press(name) }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }

        static func reaction(_ app: DebugApp) -> String {
            String(format: L10n.string("Replace quick reaction %d, currently %@"), 1, app.workspace.quickReactions[0])
        }

        nonisolated final class UnwritableLanguage: MessageTranslationSettingsStoring {
            func load(forAccountId accountId: String) throws -> MessageTranslationSettingsRecord? { nil }
            func write(_ settings: MessageTranslationSettingsRecord, forAccountId accountId: String) throws {
                throw CocoaError(.fileWriteNoPermission)
            }
            func remove(forAccountId accountId: String) throws {}
        }
        enum LanguageScene { case installed, available, unsupported, loading, failed }
        static func translationPage(_ title: String, _ note: String, _ scene: LanguageScene) -> DebugScreen {
            page(
                .preferences, title, note,
                prepare: { app in
                    app.translationCatalog = .init(
                        supportedLanguages: {
                            return scene == .unsupported ? [] : [.init(identifier: "en"), .init(identifier: "es")]
                        }, isInstalled: { _, _ in scene == .installed })
                    if scene == .failed { app.translationSettingsStore = UnwritableLanguage() }
                },
                act: { app in
                    app.session.accountScope?.translationSettings.setTargetLanguage(
                        Locale.Language(identifier: scene == .loading ? "it" : "es"))
                    await bottom(app)
                },
                check: { app in
                    guard let language = app.session.accountScope?.translationSettings else { return false }
                    switch scene {
                    case .unsupported: return !language.isAvailable
                    case .loading:
                        return !language.languages.isEmpty && language.selectedOptionID == nil
                            && language.chosenLanguage?.minimalIdentifier == "it"
                    case .failed: return language.saveFailed
                    default:
                        return language.languages.first(where: { $0.id == "es" })?.isInstalled == (scene == .installed)
                            && language.chosenLanguage != nil
                    }
                })
        }
        static func dictation(_ title: String, _ note: String, _ status: DictationModelStatus, enabled: Bool)
            -> DebugScreen
        {
            page(
                .preferences, title, note,
                arrange: { app in
                    app.settings.speechModelStatus = status
                    app.workspace.preferences.dictation.setEnabled(enabled)
                }, act: bottom,
                check: { app in
                    app.workspace.preferences.dictation.isEnabled == enabled && app.settings.speechModelStatus == status
                })
        }
        static let preferences = DebugSection(
            "General Preferences",
            [
                page(.preferences, "startup and reactions", "The usual startup choices and reactions are shown.") {
                    $0.workspace.quickReactions == ChatReactionDefaults.quick
                },
                page(
                    .preferences, "custom reactions", "The first two reactions have been replaced.",
                    arrange: { app in
                        _ = app.workspace.replaceQuickReaction(at: 0, with: "🌊")
                        _ = app.workspace.replaceQuickReaction(at: 1, with: "🌻")
                    }
                ) { $0.workspace.quickReactions.first == "🌊" },
                page(
                    .preferences, "choose a reaction", "Someone chose to replace the first reaction.",
                    act: { app in await keepPickerOpen(reaction(app), in: app) }
                ) { hasPopover($0) },
                page(
                    .preferences, "pointing at a reaction", "The pointer rests over the first reaction.",
                    prepare: { $0.settings.hoveredReactionPosition = 1 }
                ) { $0.settings.hoveredReactionPosition == 1 && $0.shows(reaction($0)) },
                login("login approval", "The login item needs approval in System Settings.", .requiresApproval),
                login("couldn’t switch on", "The login item could not be added.", .notRegistered),
                login("couldn’t switch off", "The login item could not be removed.", .enabled),
            ])

        static let appearance = DebugSection(
            "Appearance Settings",
            [
                page(.appearance, "follow the system", "Appearance follows the Mac.") {
                    $0.shows("Double-Click Reaction")
                },
                page(
                    .appearance, "choose a reaction", "Someone is choosing a double-click reaction.",
                    act: { await keepPickerOpen("settings.appearance.doubleClickReaction", in: $0) }
                ) { hasPopover($0) },
                page(
                    .appearance, "custom reaction", "A wave is used for double-clicks.",
                    prepare: { $0.workspace.preferences.doubleClickReaction.setEmoji("🌊") }
                ) { $0.workspace.preferences.doubleClickReaction.emoji == "🌊" },
            ])

        static let translation = DebugSection(
            "Translation Preferences",
            [
                translationPage("downloaded", "Spanish is already on this Mac.", .installed),
                translationPage("available", "Spanish will download on first use.", .available),
                translationPage("unavailable", "This Mac cannot translate messages.", .unsupported),
                translationPage("unlisted language", "The saved language is missing from the current list.", .loading),
                translationPage("couldn’t save", "The preferred language could not be saved.", .failed),
            ])

        static let speech = DebugSection(
            "Dictation Preferences",
            [
                dictation("off", "Dictation has never been switched on.", .unknown, enabled: false),
                dictation("ready", "The speech model is installed.", .ready, enabled: true),
                dictation(
                    "off after use", "Dictation was switched off after the model was installed.", .ready, enabled: false
                ),
                dictation("not downloaded", "The speech model is available to download.", .notInstalled, enabled: true),
                dictation("checking", "This Mac is checking for a speech model.", .checking, enabled: true),
                dictation("downloading", "The language model is being downloaded.", .downloading, enabled: true),
                dictation(
                    "unsupported language", "No speech model is available for this language.", .unsupportedLanguage,
                    enabled: true),
                dictation("download failed", "The last download failed.", .failed, enabled: true),
            ])
    }
#endif
