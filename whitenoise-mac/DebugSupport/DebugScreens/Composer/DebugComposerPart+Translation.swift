// coverage:ignore-file
//
//  DebugComposerPart+Translation.swift
//
//  Choosing a language and reviewing a translated draft.
//

#if DEBUG
    import Foundation

    extension DebugComposerPart {
        private struct WalkTranslator: MessageTranslating {
            let fails: Bool
            let target: Locale.Language? = .init(identifier: "es")
            func dominantLanguage(of text: String) -> Locale.Language? { .init(identifier: "en") }
            func availability(for text: String, to target: Locale.Language) async throws
                -> MessageTranslationAvailability
            {
                .installed
            }
            func translate(_ text: String) async throws -> MessageTranslatorOutput {
                if fails { throw MessageTranslatorError.other }
                return MessageTranslatorOutput(
                    text: "Nos vemos el domingo por la mañana junto al molino.", sourceLanguage: .init(identifier: "en")
                )
            }
        }

        private static func translation(
            replying: Bool = false,
            _ action: @escaping (DebugApp, ComposerTranslationViewModel, ComposerTranslationDraft) async -> Void
        ) -> DebugScenario {
            walk.then { app in
                guard let model = await app.openConversation(), let key = app.workspace.selectedComposerDraftKey else {
                    return
                }
                if replying {
                    await reply(app)
                    stage([.photo(.forest), .photo(.meadow)], in: app)
                }
                let text = "See you on Sunday morning by the mill."
                app.workspace.draftText = text
                let draft = ComposerTranslationDraft(
                    accountId: key.accountId, chatId: key.chatId,
                    editedMessageID: nil, text: text, mentions: [])
                model.composerTranslation.translate(draft)
                await action(app, model.composerTranslation, draft)
            }
        }

        private static func chooser(
            _ title: String, _ note: String, query: String, showing: String, selected: Bool = false
        ) -> DebugScreen {
            DebugScreen(
                title, note,
                translation { app, model, draft in
                    if selected {
                        model.selectTarget(.init(identifier: "es"), for: draft)
                        await model.run(using: WalkTranslator(fails: false))
                        await app.wait { app.shows("Use Translation") }
                    }
                    await app.press("composer.translation.language")
                    await app.wait { app.shows("composer.translation.languageSearch") }
                    if !query.isEmpty { app.type(query) }
                }.preparing { app in
                    app.translationCatalog = MessageTranslationLanguageCatalog(
                        supportedLanguages: { ["en", "es", "fr", "it"].map(Locale.Language.init(identifier:)) },
                        isInstalled: { language, reference in
                            [language, reference].allSatisfy { ["en", "es"].contains($0.minimalIdentifier) }
                        }, preferredLanguages: { [.init(identifier: "en"), .init(identifier: "es")] })
                }
            ).shows {
                $0.shows("composer.translation.languageSearch") && $0.shows(showing)
                    && (query.isEmpty || $0.shows(query))
            }
        }

        private enum Inventory { case loading, unavailable, unchecked }

        private static func inventory(_ title: String, _ note: String, _ state: Inventory) -> DebugScreen {
            let scenario = translation { app, _, _ in
                await app.press("composer.translation.language")
                await app.wait { app.shows("composer.translation.languageSearch") }
                if state == .unavailable { app.runtime.composerActionGate.release() }
            }.preparing { app in
                let gate = app.runtime.composerActionGate
                gate.isEnabled = true
                var pickerOpen = false
                app.translationCatalog = MessageTranslationLanguageCatalog(
                    supportedLanguages: {
                        defer { pickerOpen = true }
                        if state == .loading { while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) } }
                        if state == .unavailable && pickerOpen {
                            await gate.passIfArmed()
                            return []
                        }
                        return ["en", "es", "fr", "it"].map(Locale.Language.init(identifier:))
                    },
                    isInstalled: { _, _ in
                        if state == .unchecked {
                            while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) }
                        }
                        return true
                    })
            }
            return DebugScreen(title, note, scenario).shows { app in
                guard app.shows("composer.translation.languageSearch"),
                    let model = app.session.accountScope?.selectedConversationModel?.composerTranslation
                else { return false }
                switch state {
                case .loading: return model.languages.isEmpty && model.isAvailable
                case .unavailable: return app.shows("Translation isn't available on this Mac.")
                case .unchecked:
                    return model.languages.contains { $0.isInstalled == nil } && app.shows("Spanish")
                        && !app.shows("On This Mac") && !app.shows("Downloads on first use")
                }
            }
        }

        static let languages = DebugSection(
            "Draft Language",
            [
                DebugScreen(
                    "choose a language", "You’re translating a draft for the first time.", translation { _, _, _ in }
                )
                .shows {
                    $0.shows("composer.translation.language")
                        && $0.session.accountScope?.selectedConversationModel?.composerTranslation.phase
                            == .choosingLanguage
                },
                chooser(
                    "languages on this Mac", "You’ve opened the list of languages.", query: "",
                    showing: "Downloads on first use"),
                chooser(
                    "another language", "The draft is in Spanish. The list marks it.", query: "",
                    showing: "Downloads on first use", selected: true),
                chooser("matching language", "You’ve searched for Spanish.", query: "span", showing: "Spanish"),
                chooser("no matches", "No language matches your search.", query: "zzqx", showing: "No Results"),
                inventory("loading languages", "Your Mac is looking for languages.", .loading),
                inventory("checking downloads", "Your Mac is checking which languages are installed.", .unchecked),
                inventory("unavailable", "Your Mac can’t offer translation.", .unavailable),
            ])

        static let translations = DebugSection(
            "Translated Drafts",
            [
                DebugScreen(
                    "ready to use", "You can review the translation before using it.",
                    translation { _, model, draft in
                        model.selectTarget(.init(identifier: "es"), for: draft)
                        await model.run(using: WalkTranslator(fails: false))
                    }
                ).shows {
                    $0.shows("composer.translation.text")
                        && $0.session.accountScope?.selectedConversationModel?.composerTranslation.reviewedText.isEmpty
                            == false
                },
                DebugScreen(
                    "in a reply with photos", "The translation sits above the reply and its pictures.",
                    translation(replying: true) { _, model, draft in
                        model.selectTarget(.init(identifier: "es"), for: draft)
                        await model.run(using: WalkTranslator(fails: false))
                    }
                ).shows {
                    $0.shows("composer.translation.text") && $0.workspace.replyDraftContext != nil
                        && $0.workspace.pendingMediaAttachments.count == 2
                },
                DebugScreen(
                    "cleared", "You’ve deleted the translated words.",
                    translation { _, model, draft in
                        model.selectTarget(.init(identifier: "es"), for: draft)
                        await model.run(using: WalkTranslator(fails: false))
                        model.reviewedText = ""
                    }
                ).shows {
                    $0.shows("composer.translation.text")
                        && $0.session.accountScope?.selectedConversationModel?.composerTranslation.reviewedText == ""
                },
                DebugScreen(
                    "draft changed", "You’ve edited the original after translating it.",
                    translation { app, model, draft in
                        model.selectTarget(.init(identifier: "es"), for: draft)
                        await model.run(using: WalkTranslator(fails: false))
                        app.workspace.draftText += " Bring a picnic."
                    }
                ).shows { $0.session.accountScope?.selectedConversationModel?.composerTranslation.phase == .stale },
                DebugScreen(
                    "try again", "Translation failed and you can retry.",
                    translation { _, model, draft in
                        model.selectTarget(.init(identifier: "es"), for: draft)
                        await model.run(using: WalkTranslator(fails: true))
                    }
                ).shows { $0.shows("composer.translation") && $0.shows("Try Again") },
                DebugScreen(
                    "already in English", "The draft is already in the language you chose.",
                    translation { _, model, draft in
                        model.selectTarget(.init(identifier: "en"), for: draft)
                    }
                ).shows {
                    $0.session.accountScope?.selectedConversationModel?.composerTranslation.phase
                        == .failed(.alreadyInTarget)
                },
            ])
    }
#endif
