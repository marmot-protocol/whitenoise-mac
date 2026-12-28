import AppKit
import SwiftUI
import Translation

/// The conversation's one `.translationTask`, on a view that lives as long as the conversation
/// view, never on a transcript row: rows are reused table cells, and a session used after its
/// view has gone traps. Draws nothing.
///
/// The session's closure drains the translation model's queue and returns when it is empty; the
/// model restarts it (`configuration.invalidate()`) when the next request arrives, and replaces
/// the configuration when the target language changes, which cancels a drain in flight.
struct MessageTranslationHost: View {
    let translation: MessageTranslationViewModel
    /// Told of the languages a translation has to download first. Nil in previews.
    var downloads: TranslationDownloadsViewModel?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .translationTask(translation.configuration) { [translation, downloads] session in
                let translator = SessionMessageTranslator(session: session)
                if let downloads {
                    await translation.drain(using: downloads.reporting(translator))
                } else {
                    await translation.drain(using: translator)
                }
            }
            // A language may have been downloaded in System Settings meanwhile.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                translation.retryMissingLanguages()
            }
    }
}

#Preview("Translation host (draws nothing)") {
    MessageTranslationHost(
        translation: MessageTranslationViewModel(target: Locale.Language(identifier: "en"), source: { _ in nil })
    )
    .frame(width: 120, height: 40)
}
