import SwiftUI
import Translation

/// The composer's own `.translationTask`, apart from the transcript's (`MessageTranslationHost`):
/// a draft goes into the language chosen for it, not the one messages are read in. Lives as long
/// as the conversation view, and draws nothing.
///
/// The model replaces the configuration when a request needs another language pair, which
/// cancels a translation in flight, and invalidates it to run the next request on the same pair.
struct ComposerTranslationHost: View {
    let translation: ComposerTranslationViewModel
    /// Told of the languages a translation has to download first. Nil in previews.
    var downloads: TranslationDownloadsViewModel?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .translationTask(translation.configuration) { [translation, downloads] session in
                let translator = SessionMessageTranslator(session: session)
                if let downloads {
                    await translation.run(using: downloads.reporting(translator))
                } else {
                    await translation.run(using: translator)
                }
            }
    }
}

#Preview("Composer translation host (draws nothing)") {
    ComposerTranslationHost(translation: ComposerTranslationViewModel(settings: nil))
        .frame(width: 120, height: 40)
}
