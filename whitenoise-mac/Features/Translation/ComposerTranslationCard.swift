import SwiftUI

/// The translation of the composer's draft, above the field: the language it goes into, then the
/// translation to review and edit, with Keep Original and Use Translation. The draft in the field
/// stays the original until Use Translation puts the reviewed text there; sending is the
/// composer's own Send, with the reply and attachments it already holds.
///
/// Sits where the composer's notices do, on the same quiet material and the field's columns.
struct ComposerTranslationCard: View {
    let model: ComposerTranslationViewModel
    /// The composer's draft as it is now, for a fresh translation and for checking the preview
    /// still belongs to it.
    let currentDraft: ComposerTranslationDraft?
    /// False while dictation is still writing into the draft, which the translation would replace.
    let canUse: Bool
    let onUse: (ComposerTranslationApplication) -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        if let phase = model.phase {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: ComposerFieldLayout.columnSpacing) {
                    Image(systemName: "translate")
                        .foregroundStyle(.secondary)
                        .frame(width: MessagesLayout.composerInlineControlSize)
                        .accessibilityHidden(true)
                    ComposerTranslationLanguagePicker(model: model, currentDraft: currentDraft)
                    Spacer(minLength: 0)
                    Button(action: model.dismiss) {
                        Image(systemName: "xmark")
                            .composerInlineControlLabel()
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("Dismiss", locale: locale))
                    .accessibilityLabel(L10n.string("Dismiss", locale: locale))
                    .accessibilityIdentifier("composer.translation.close")
                }
                ComposerTranslationPhaseContent(
                    phase: phase, model: model, currentDraft: currentDraft, canUse: canUse, onUse: onUse
                )
                .padding(.leading, MessagesLayout.composerInlineControlSize + ComposerFieldLayout.columnSpacing)
            }
            .padding(.horizontal, ComposerFieldLayout.edgeInset)
            .padding(.vertical, 8)
            .background(
                .regularMaterial,
                in: RoundedRectangle(cornerRadius: MessagesLayout.composerFieldCornerRadius, style: .continuous)
            )
            .padding(.vertical, 2)
            // Escape while focus is in the card closes it, as ✕ does. The card sits beside the
            // composer's field, so the field's own Escape (cancel a reply or edit) is untouched.
            .onExitCommand(perform: model.dismiss)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.string("Translation", locale: locale))
            .accessibilityIdentifier("composer.translation")
            .task {
                if model.languages.isEmpty { await model.loadLanguages() }
            }
        }
    }
}

/// The language the draft is translated into. Changing it retires the translation showing or on
/// its way and translates the draft afresh.
private struct ComposerTranslationLanguagePicker: View {
    let model: ComposerTranslationViewModel
    let currentDraft: ComposerTranslationDraft?

    @Environment(\.locale) private var locale

    /// Tag of the "no language yet" row.
    private static let noneTag = ""

    var body: some View {
        let options = Self.options(languages: model.languages, target: model.displayedTarget)
        Picker(
            L10n.string("Translate To", locale: locale),
            selection: Binding(
                get: { Self.selectedTag(in: options, target: model.displayedTarget) },
                set: { tag in
                    guard let option = options.first(where: { $0.id == tag }) else { return }
                    model.selectTarget(option.language, for: currentDraft)
                }
            )
        ) {
            if model.displayedTarget == nil {
                Text(L10n.string("Choose a Language", locale: locale)).tag(Self.noneTag)
            }
            ForEach(options) { option in
                Text(MessageTranslationSettingsViewModel.displayName(for: option.language, locale: locale))
                    .tag(option.id)
            }
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("composer.translation.language")
    }

    /// The languages Apple Translation offers, plus the chosen one while the list is still loading.
    static func options(
        languages: [MessageTranslationLanguageOption], target: Locale.Language?
    ) -> [MessageTranslationLanguageOption] {
        guard let target, !languages.contains(where: { MessageLanguageDetection.isSameLanguage($0.language, target) })
        else { return languages }
        return [MessageTranslationLanguageOption(language: target)] + languages
    }

    static func selectedTag(in options: [MessageTranslationLanguageOption], target: Locale.Language?) -> String {
        guard let target else { return noneTag }
        if let exact = options.first(where: { $0.id == target.minimalIdentifier }) { return exact.id }
        return options.first { MessageLanguageDetection.isSameLanguage($0.language, target) }?.id ?? noneTag
    }
}

/// What the card shows under the language: the editable translation and its two choices, or
/// progress, or why there is none.
private struct ComposerTranslationPhaseContent: View {
    let phase: ComposerTranslationPhase
    let model: ComposerTranslationViewModel
    let currentDraft: ComposerTranslationDraft?
    let canUse: Bool
    let onUse: (ComposerTranslationApplication) -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        switch phase {
        case .choosingLanguage:
            // The picker above already reads "Choose a Language".
            EmptyView()
        case .translating:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.string("Translating…", locale: locale))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        case .preview(let result):
            ComposerTranslationReview(
                model: model, result: result, currentDraft: currentDraft, canUse: canUse, onUse: onUse)
        case .failed(let failure):
            ComposerTranslationMessage(
                message: Self.failureMessage(failure, target: model.displayedTarget, locale: locale),
                actionTitle: Self.offersRetry(failure) ? L10n.string("Try Again", locale: locale) : nil,
                action: { model.retry(currentDraft) }
            )
        case .stale:
            ComposerTranslationMessage(
                message: L10n.string("Your draft changed, so its translation was discarded.", locale: locale),
                actionTitle: L10n.string("Translate", locale: locale),
                action: { model.retry(currentDraft) }
            )
        }
    }

    private static func failureMessage(
        _ failure: MessageTranslationFailure, target: Locale.Language?, locale: Locale
    ) -> String {
        guard let target,
            case .failure(let message, _) = MessageTranslationContent(
                phase: .failed(failure), target: target, locale: locale)
        else { return L10n.string("Couldn't translate this message", locale: locale) }
        return message
    }

    private static func offersRetry(_ failure: MessageTranslationFailure) -> Bool {
        switch failure {
        case .downloadCancelled, .failed: true
        case .unsupportedPair, .unidentifiedLanguage, .alreadyInTarget: false
        }
    }
}

/// The translation, editable, with where it came from and the two choices.
private struct ComposerTranslationReview: View {
    let model: ComposerTranslationViewModel
    let result: ComposerTranslationResult
    let currentDraft: ComposerTranslationDraft?
    let canUse: Bool
    let onUse: (ComposerTranslationApplication) -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        @Bindable var model = model
        let isEmpty = model.reviewedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 8) {
            TextField(L10n.string("Translation", locale: locale), text: $model.reviewedText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...8)
                .accessibilityIdentifier("composer.translation.text")
            HStack(spacing: 8) {
                if let source = result.sourceLanguage {
                    Text(
                        verbatim: String(
                            format: L10n.string("Translated from %@", locale: locale),
                            MessageTranslationSettingsViewModel.displayName(for: source, locale: locale))
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button(L10n.string("Keep Original", locale: locale), action: model.dismiss)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
                    .accessibilityIdentifier("composer.translation.keepOriginal")
                Button(L10n.string("Use Translation", locale: locale)) {
                    if let application = model.useTranslation(for: currentDraft) {
                        onUse(application)
                    }
                }
                .wnPrimaryButtonStyle()
                .controlSize(.small)
                .disabled(isEmpty || !canUse)
                .accessibilityIdentifier("composer.translation.use")
            }
        }
    }
}

/// One line saying why there is no translation, with one way forward.
private struct ComposerTranslationMessage: View {
    let message: String
    let actionTitle: String?
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle {
                Button(actionTitle, action: action)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
                    .fixedSize()
            }
        }
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
}

/// A stand-in for Apple Translation in previews: answers at once with fixed English.
private struct PreviewComposerTranslator: MessageTranslating {
    var target: Locale.Language? { nil }
    func dominantLanguage(of text: String) -> Locale.Language? { nil }
    func availability(for text: String, to target: Locale.Language) async throws -> MessageTranslationAvailability {
        .installed
    }
    func translate(_ text: String) async throws -> MessageTranslatorOutput {
        MessageTranslatorOutput(text: "See you tomorrow", sourceLanguage: Locale.Language(identifier: "es"))
    }
}

#Preview("Composer translation card") {
    let draft = ComposerTranslationDraft(
        accountId: "a", chatId: "c", editedMessageID: nil, text: "Nos vemos mañana", mentions: [])
    let english = Locale.Language(identifier: "en")
    let choosing = ComposerTranslationViewModel(settings: nil)
    choosing.translate(draft)
    let translating = ComposerTranslationViewModel(settings: nil, target: english)
    translating.translate(draft)
    let reviewing = ComposerTranslationViewModel(settings: nil, target: english, detectLanguage: { _ in nil })
    reviewing.translate(draft)
    let linkOnly = ComposerTranslationDraft(
        accountId: "a", chatId: "c", editedMessageID: nil, text: "https://example.com", mentions: [])
    let failed = ComposerTranslationViewModel(settings: nil, target: english)
    failed.translate(linkOnly)
    let stale = ComposerTranslationViewModel(settings: nil, target: english)
    stale.translate(draft)
    stale.draftDidChange(
        ComposerTranslationDraft(
            accountId: "a", chatId: "c", editedMessageID: nil, text: "Nos vemos mañana a las 9", mentions: []))
    return VStack(spacing: 12) {
        ComposerTranslationCard(model: choosing, currentDraft: draft, canUse: true, onUse: { _ in })
        ComposerTranslationCard(model: translating, currentDraft: draft, canUse: true, onUse: { _ in })
        // The editable translation, from a fixed stand-in rather than Apple Translation.
        ComposerTranslationCard(model: reviewing, currentDraft: draft, canUse: true, onUse: { _ in })
            .task { await reviewing.run(using: PreviewComposerTranslator()) }
        ComposerTranslationCard(model: failed, currentDraft: linkOnly, canUse: true, onUse: { _ in })
        ComposerTranslationCard(model: stale, currentDraft: draft, canUse: true, onUse: { _ in })
    }
    .padding()
    .frame(width: 520)
}
