import SwiftUI

/// What the translation part of a bubble shows.
enum MessageTranslationContent: Equatable {
    case translating
    case translated(text: String, sourceName: String?)
    /// The reader went back to the original (Show Original): it shows untouched, with a link back
    /// to the translation already made under it.
    case original
    case failure(message: String, recovery: MessageTranslationRecovery?)
}

/// The one way forward a translation failure offers.
enum MessageTranslationRecovery: Equatable {
    /// Queue it again, which prompts for the language download again.
    case tryAgain
    /// Settings → Preferences, where the target language is chosen.
    case openSettings
}

/// The translation part of a received bubble: progress while it is on its way, the translated
/// text with where it came from, a link back to it after Show Original, or one line saying why it
/// failed with one way forward.
///
/// The translation is plain text: links, mentions, Markdown and custom emoji in it are not drawn
/// or clickable. The original, with all of them, is one click away (Show Original).
struct MessageTranslationView<TextInteraction: ViewModifier>: View {
    typealias Content = MessageTranslationContent
    typealias Recovery = MessageTranslationRecovery

    @Environment(\.locale) private var locale

    let content: Content
    let polarity: MessageBubblePolarity
    /// What the original body text answers to (selection, the reaction hold), for the translated
    /// text to answer to the same.
    let textInteraction: TextInteraction
    var onShowOriginal: () -> Void = {}
    var onShowTranslation: () -> Void = {}
    var onRecovery: (Recovery) -> Void = { _ in }

    var body: some View {
        switch content {
        case .translating:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Translating…", locale: locale))
                    .font(MessageTypography.footer)
                    .foregroundStyle(polarity.secondaryContent)
            }
            .accessibilityElement(children: .combine)
        case .translated(let text, let sourceName):
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: text)
                    .font(MessageTypography.body)
                    .foregroundStyle(polarity.content)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(textInteraction)
                MessageTranslationFootnote(sourceName: sourceName, polarity: polarity, onShowOriginal: onShowOriginal)
            }
        case .original:
            Button(L10n.string("Show Translation", locale: locale), action: onShowTranslation)
                .buttonStyle(.plain)
                .font(MessageTypography.footer.weight(.semibold))
                .foregroundStyle(polarity.secondaryContent)
                .pointerStyle(.link)
        case .failure(let message, let recovery):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: message)
                    .font(MessageTypography.footer)
                    .foregroundStyle(polarity.secondaryContent)
                    .fixedSize(horizontal: false, vertical: true)
                if let recovery {
                    Button(recovery.title(locale: locale)) { onRecovery(recovery) }
                        .buttonStyle(.plain)
                        .font(MessageTypography.footer.weight(.semibold))
                        .foregroundStyle(polarity.content)
                        .pointerStyle(.link)
                }
            }
        }
    }
}

extension MessageTranslationView where TextInteraction == EmptyModifier {
    init(
        content: Content,
        polarity: MessageBubblePolarity,
        onShowOriginal: @escaping () -> Void = {},
        onShowTranslation: @escaping () -> Void = {},
        onRecovery: @escaping (Recovery) -> Void = { _ in }
    ) {
        self.init(
            content: content,
            polarity: polarity,
            textInteraction: EmptyModifier(),
            onShowOriginal: onShowOriginal,
            onShowTranslation: onShowTranslation,
            onRecovery: onRecovery
        )
    }
}

extension MessageTranslationRecovery {
    func title(locale: Locale) -> String {
        switch self {
        case .tryAgain: L10n.string("Try Again", locale: locale)
        case .openSettings: L10n.string("Settings…", locale: locale)
        }
    }
}

/// "Translated from {Language} · Show Original", under the translated text.
private struct MessageTranslationFootnote: View {
    @Environment(\.locale) private var locale
    let sourceName: String?
    let polarity: MessageBubblePolarity
    let onShowOriginal: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let sourceName {
                Text(verbatim: String(format: L10n.string("Translated from %@", locale: locale), sourceName))
                Text(verbatim: "·")
                    .accessibilityHidden(true)
            }
            Button(L10n.string("Show Original", locale: locale), action: onShowOriginal)
                .buttonStyle(.plain)
                .fontWeight(.semibold)
                .pointerStyle(.link)
        }
        .font(MessageTypography.footer)
        .foregroundStyle(polarity.secondaryContent)
    }
}

/// Puts a message's translation in place of its body, or a line under it while it is on its way,
/// after it failed, or after Show Original (the link back to the translation). Reads the translation model itself, so a phase change re-renders this view rather
/// than the whole bubble. Every visible bubble's copy reads the model's `entries`, so each of them
/// re-renders on any message's phase change; that is cheap, and only one of them changes.
struct MessageTranslatedBody<Original: View, TextInteraction: ViewModifier>: View {
    @Environment(SettingsWindowCoordinator.self) private var settings: SettingsWindowCoordinator?
    /// The app language, as a tracked dependency: language names and the status lines follow a
    /// change of it without waiting for something else to re-render the bubble.
    @Environment(\.locale) private var locale
    let translation: MessageTranslationViewModel
    let messageId: String
    let polarity: MessageBubblePolarity
    let textInteraction: TextInteraction
    @ViewBuilder let original: Original

    var body: some View {
        let content = MessageTranslationContent(
            phase: translation.phase(for: messageId), target: translation.target, locale: locale)
        // The original keeps one structural position whether or not a status line follows it, so
        // starting a translation does not rebuild the text (and its link geometry) under it.
        if !content.isTranslation {
            original
        }
        if let content {
            translationView(content)
        }
    }

    private func translationView(_ content: MessageTranslationContent) -> some View {
        MessageTranslationView(
            content: content,
            polarity: polarity,
            textInteraction: textInteraction,
            onShowOriginal: { [translation, messageId] in translation.showOriginal(messageId: messageId) },
            onShowTranslation: { [translation, messageId] in translation.showTranslation(messageId: messageId) },
            onRecovery: { [translation, messageId, settings] recovery in
                switch recovery {
                case .tryAgain:
                    translation.retry(messageId: messageId)
                case .openSettings:
                    translation.dismiss(messageId: messageId)
                    settings?.open(at: .preferences)
                }
            }
        )
    }
}

extension MessageTranslationContent? {
    /// The translated text takes the original's place; every other state sits under it.
    fileprivate var isTranslation: Bool {
        if case .translated = self { true } else { false }
    }
}

extension MessageTranslationContent {
    /// What a phase shows, or nil when the row shows its original alone (no entry). After Show
    /// Original the original shows with a link back to the translation under it.
    init?(phase: MessageTranslationPhase?, target: Locale.Language, locale: Locale = AppLanguage.currentLocale) {
        let targetName = MessageTranslationSettingsViewModel.displayName(for: target, locale: locale)
        switch phase {
        case nil:
            return nil
        case .showingOriginal:
            self = .original
        case .queued, .translating:
            self = .translating
        case .translated(let text, let sourceLanguage):
            self = .translated(
                text: text,
                sourceName: sourceLanguage.map {
                    MessageTranslationSettingsViewModel.displayName(for: $0, locale: locale)
                })
        case .failed(let failure):
            switch failure {
            case .downloadCancelled:
                self = .failure(message: L10n.string("Language not downloaded", locale: locale), recovery: .tryAgain)
            case .unsupportedPair(let source):
                if let source {
                    let sourceName = MessageTranslationSettingsViewModel.displayName(for: source, locale: locale)
                    self = .failure(
                        message: String(
                            format: L10n.string("Can't translate from %1$@ to %2$@", locale: locale), sourceName,
                            targetName),
                        recovery: .openSettings)
                } else {
                    self = .failure(
                        message: String(format: L10n.string("Can't translate to %@", locale: locale), targetName),
                        recovery: .openSettings)
                }
            case .unidentifiedLanguage:
                self = .failure(message: L10n.string("Couldn't detect the language", locale: locale), recovery: nil)
            case .alreadyInTarget:
                self = .failure(
                    message: String(format: L10n.string("Already in %@", locale: locale), targetName), recovery: nil)
            case .failed:
                self = .failure(
                    message: L10n.string("Couldn't translate this message", locale: locale), recovery: .tryAgain)
            }
        }
    }
}

#Preview("Translation states") {
    VStack(alignment: .leading, spacing: 16) {
        MessageTranslationView(content: .translating, polarity: .received)
        MessageTranslationView(
            content: .translated(text: "See you tomorrow at the station.", sourceName: "Spanish"),
            polarity: .received)
        MessageTranslationView(content: .original, polarity: .received)
        MessageTranslationView(
            content: .failure(message: "Language not downloaded", recovery: .tryAgain), polarity: .received)
        MessageTranslationView(
            content: .failure(message: "Can't translate from Klingon to English", recovery: .openSettings),
            polarity: .received)
        MessageTranslationView(
            content: .failure(message: "Couldn't detect the language", recovery: nil), polarity: .received)
    }
    .padding()
    .frame(width: 360)
}

#Preview("Translated body in a received bubble") {
    let translation = MessageTranslationViewModel(
        target: Locale.Language(identifier: "en"),
        source: { _ in MessageTranslationSource(plaintext: "Nos vemos mañana en la estación.", isDeleted: false) }
    )
    let text = "Nos vemos mañana en la estación."
    translation.request(
        MessageTranslationRequest(messageId: "m1", text: text, sourceDigest: MessageTranslationSource.digest(of: text)))
    return VStack(alignment: .leading, spacing: 8) {
        MessageTranslatedBody(
            translation: translation, messageId: "m1", polarity: .received, textInteraction: EmptyModifier()
        ) {
            Text(verbatim: "Nos vemos mañana en la estación.")
        }
    }
    .padding(12)
    .background(MessageBubblePolarity.received.fill, in: .rect(cornerRadius: 16))
    .padding()
    .frame(width: 360)
}
