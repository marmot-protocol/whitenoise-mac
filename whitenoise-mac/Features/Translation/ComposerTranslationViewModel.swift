import Foundation
import Observation
import Translation

/// Where the composer's translation card is.
enum ComposerTranslationPhase: Equatable {
    /// No language chosen yet: the card asks for one before translating.
    case choosingLanguage
    case translating
    /// The translation is ready to review and edit; the draft in the field is still the original.
    case preview(ComposerTranslationResult)
    case failed(MessageTranslationFailure)
    /// The draft changed while it was being translated or previewed, so that translation was
    /// retired. A new one must be asked for.
    case stale
}

/// One request to translate a draft into a language. A result is applied only while this is
/// still the request, and it stays the request only while the draft and the language do not
/// change.
struct ComposerTranslationRequest: Equatable {
    let id = UUID()
    let draft: ComposerTranslationDraft
    let plan: ComposerTranslationPlan
    let target: Locale.Language
    let sourceLanguage: Locale.Language?
}

/// Translate for the composer of one open conversation: the person asks for a translation of
/// what they wrote or dictated, reviews and edits it, and either puts it in the field or keeps
/// the original. Only Apple Translation's on-device models are used.
///
/// Owned by `ConversationViewModel`, so leaving the chat or switching accounts destroys it with
/// any request still running. The draft a translation was made from is checked on every change
/// (`draftDidChange`) and again when it is used; any difference retires it.
@MainActor
@Observable
final class ComposerTranslationViewModel {
    private(set) var phase: ComposerTranslationPhase?
    private(set) var request: ComposerTranslationRequest?
    /// The translation as the person is editing it in the card.
    var reviewedText = ""
    /// What the host view's `.translationTask` watches. Nil until the first request, so a chat
    /// nobody translates a draft in never starts a session.
    private(set) var configuration: TranslationSession.Configuration?
    /// The target while no account scope keeps it (previews, tests without settings).
    private var localTarget: Locale.Language?
    /// The draft a `.stale` notice is about, kept until it is dismissed or retried: the notice
    /// stays through edits to that draft and goes once the composer holds another destination's.
    @ObservationIgnored private var staleDraft: ComposerTranslationDraft?

    @ObservationIgnored private weak var settings: MessageTranslationSettingsViewModel?
    @ObservationIgnored private let detectLanguage: (String) -> Locale.Language?

    init(
        settings: MessageTranslationSettingsViewModel?,
        target: Locale.Language? = nil,
        detectLanguage: @escaping (String) -> Locale.Language? = MessageLanguageDetection.dominantLanguage(of:)
    ) {
        self.settings = settings
        self.localTarget = target
        self.detectLanguage = detectLanguage
    }

    /// Whether Translate is offered at all: Apple Translation exists in this region.
    var isAvailable: Bool { settings?.isAvailable ?? true }

    /// The language drafts are translated into: the last one chosen in any chat of this account.
    var target: Locale.Language? { settings?.composerTargetLanguage ?? localTarget }

    /// The language this card shows and compares a choice against: the one its request was made
    /// for, or the account's while there is none. Another chat choosing a language moves the
    /// account's default, not a translation already running or showing here.
    var displayedTarget: Locale.Language? { request?.target ?? target }

    /// The languages the picker offers. Empty until loaded.
    var languages: [MessageTranslationLanguageOption] { settings?.languages ?? [] }

    /// Whether every one of `languages` has been asked about.
    var hasCheckedInstalls: Bool { settings?.hasCheckedInstalls ?? false }

    func loadLanguages() async {
        await settings?.loadLanguages()
    }

    // MARK: Requests

    /// Translates `draft` into the current target, or asks for a language first. Replaces any
    /// translation already showing.
    func translate(_ draft: ComposerTranslationDraft?) {
        guard isAvailable, let draft else { return }
        request = nil
        staleDraft = nil
        reviewedText = ""
        guard let target else {
            phase = .choosingLanguage
            return
        }
        start(draft, into: target)
    }

    /// Chooses the language. A translation running or showing for another language is retired and
    /// the draft as it is now is translated afresh.
    func selectTarget(_ language: Locale.Language, for draft: ComposerTranslationDraft?) {
        let changed = displayedTarget?.minimalIdentifier != language.minimalIdentifier
        if let settings {
            settings.rememberComposerTarget(language)
        } else {
            localTarget = language
        }
        guard phase != nil, changed || phase == .choosingLanguage else { return }
        translate(draft)
    }

    /// Asks again after a failure or a retired translation, for the draft as it is now, into the
    /// language the card shows: a failed request's own, even if another chat has since moved the
    /// account's default. With no request, the account's default.
    func retry(_ draft: ComposerTranslationDraft?) {
        guard let shown = request?.target else {
            translate(draft)
            return
        }
        guard isAvailable, let draft else { return }
        request = nil
        staleDraft = nil
        reviewedText = ""
        start(draft, into: shown)
    }

    /// The composer's draft changed (its text, its mentions, the chat or the message it edits).
    /// A translation made from another draft is retired: one in flight is never applied, and a
    /// preview no longer offered. The draft itself is never touched.
    func draftDidChange(_ draft: ComposerTranslationDraft?) {
        guard let request else {
            // A stale notice says nothing about another destination's draft.
            if phase == .stale, let staleDraft, draft?.hasSameDestination(as: staleDraft) != true {
                self.staleDraft = nil
                phase = nil
            }
            return
        }
        guard draft != request.draft else { return }
        let sameDestination = draft.map { $0.hasSameDestination(as: request.draft) } ?? false
        self.request = nil
        reviewedText = ""
        switch phase {
        case .translating, .preview:
            // Another chat is another draft: nothing to say there about this one.
            phase = sameDestination ? .stale : nil
            staleDraft = sameDestination ? request.draft : nil
        default:
            // A failure was about the old text.
            phase = nil
        }
    }

    /// The reviewed translation, to put in the field in place of `draft`, or nil when the preview
    /// no longer belongs to it (then it is retired). Ends the preview.
    func useTranslation(for draft: ComposerTranslationDraft?) -> ComposerTranslationApplication? {
        guard let request, case .preview(let result) = phase else { return nil }
        guard draft == request.draft else {
            draftDidChange(draft)
            return nil
        }
        let text = reviewedText
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let mentions = ComposerTranslationPlan.relocate(result.mentions, in: text)
        dismiss()
        return ComposerTranslationApplication(draft: request.draft, text: text, mentions: mentions)
    }

    /// Keep Original, or closing the card: the draft stays as it is.
    func dismiss() {
        request = nil
        staleDraft = nil
        phase = nil
        reviewedText = ""
    }

    /// The conversation is going away: nothing in flight is applied afterwards.
    func stop() {
        dismiss()
        configuration = nil
    }

    private func start(_ draft: ComposerTranslationDraft, into target: Locale.Language) {
        let plan = ComposerTranslationPlan(text: draft.text, mentions: draft.mentions)
        guard plan.hasTranslatableText else {
            // Still a request, so the failure is retired like any other once the draft changes.
            request = ComposerTranslationRequest(draft: draft, plan: plan, target: target, sourceLanguage: nil)
            phase = .failed(.unidentifiedLanguage)
            return
        }
        let source = detectLanguage(plan.detectionText)
        let request = ComposerTranslationRequest(draft: draft, plan: plan, target: target, sourceLanguage: source)
        self.request = request
        if let source, MessageLanguageDetection.isSameLanguage(source, target) {
            phase = .failed(.alreadyInTarget)
            return
        }
        phase = .translating
        // The source is pinned on purpose, unlike reading messages (target only): the piece-by-piece
        // fallback sends fragments around links and mentions that are too short for the framework
        // to identify alone, and a draft is the person's own words, so detection (≥0.6 confidence)
        // rarely misses. A mixed-language draft can still pin the less fitting language; detection
        // answers nil when unsure, and then the framework decides. A differently detected source
        // starts a fresh session.
        if let configuration, configuration.source == source,
            configuration.target?.minimalIdentifier == target.minimalIdentifier
        {
            self.configuration?.invalidate()
        } else {
            configuration = TranslationSession.Configuration(source: source, target: target)
        }
    }

    // MARK: Running

    /// Translates the current request with `translator`. Called from inside the host's
    /// `.translationTask` closure. Returns without a result when the request changed meanwhile
    /// (it was retired, or replaced for another language) or the task was cancelled; a cancelled
    /// request stays `.translating` for the session that replaces it.
    func run(using translator: some MessageTranslating) async {
        guard let request, phase == .translating else { return }
        if let sessionTarget = translator.target,
            sessionTarget.minimalIdentifier != request.target.minimalIdentifier
        {
            return
        }
        let outcome = await ComposerDraftTranslator.translate(
            request.plan, into: request.target, sourceLanguage: request.sourceLanguage, using: translator)
        guard let outcome, !Task.isCancelled, self.request?.id == request.id, phase == .translating else { return }
        switch outcome {
        case .translated(let result):
            reviewedText = result.text
            phase = .preview(result)
        case .failed(let failure):
            phase = .failed(failure)
        }
    }
}
