import SwiftUI

/// The language the draft is translated into. Changing it retires the translation showing or on
/// its way and translates the draft afresh.
///
/// A button with a popover rather than a pop-up menu, which cannot hold a search field.
struct ComposerTranslationLanguagePicker: View {
    let model: ComposerTranslationViewModel
    let currentDraft: ComposerTranslationDraft?

    @Environment(\.locale) private var locale
    @State private var isPresented = false

    var body: some View {
        let title = Self.title(languages: model.languages, target: model.displayedTarget, locale: locale)
        HStack(spacing: 8) {
            Text(L10n.string("Translate To", locale: locale))
                .accessibilityHidden(true)
            Button {
                isPresented.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text(verbatim: title)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                }
            }
            .wnSecondaryButtonStyle()
            .controlSize(.small)
            .accessibilityLabel(L10n.string("Translate To", locale: locale))
            .accessibilityValue(title)
            .accessibilityIdentifier("composer.translation.language")
            // Above the control, over the transcript: the composer sits at the window's foot.
            .popover(isPresented: $isPresented, arrowEdge: .top) {
                ComposerTranslationLanguageChooser(
                    languages: model.languages,
                    isChecked: model.hasCheckedInstalls,
                    isAvailable: model.isAvailable,
                    selectedID: Self.selectedOption(in: model.languages, target: model.displayedTarget)?.id,
                    onSelect: { option in
                        isPresented = false
                        model.selectTarget(option.language, for: currentDraft)
                    },
                    onClose: { isPresented = false }
                )
                // A popover does not inherit the app's chosen language.
                .environment(\.locale, locale)
                // Read again on every opening: a language downloaded since moves to its group.
                .task { await model.loadLanguages() }
            }
        }
    }

    /// The offered language `target` stands for: the exact one, else the first with the same
    /// language and script (`es` is `es-ES`).
    static func selectedOption(
        in languages: [MessageTranslationLanguageOption], target: Locale.Language?
    ) -> MessageTranslationLanguageOption? {
        guard let target else { return nil }
        return languages.first { $0.id == target.minimalIdentifier }
            ?? languages.first { MessageLanguageDetection.isSameLanguage($0.language, target) }
    }

    /// The chosen language's name, which shows even while the list is still loading.
    static func title(
        languages: [MessageTranslationLanguageOption], target: Locale.Language?, locale: Locale
    ) -> String {
        guard let shown = selectedOption(in: languages, target: target)?.language ?? target else {
            return L10n.string("Choose a Language", locale: locale)
        }
        return MessageTranslationSettingsViewModel.displayName(for: shown, locale: locale)
    }
}

/// The popover's content: a search field over the languages on this Mac and, under their own
/// heading, the ones that need a download. The search takes focus, ↑ and ↓ move through the rows,
/// Return chooses, and Escape clears the search before it closes the popover.
private struct ComposerTranslationLanguageChooser: View {
    let languages: [MessageTranslationLanguageOption]
    let isChecked: Bool
    let isAvailable: Bool
    let selectedID: String?
    let onSelect: (MessageTranslationLanguageOption) -> Void
    let onClose: () -> Void

    @Environment(\.locale) private var locale
    @State private var query = ""
    @State private var highlightedID: String?

    var body: some View {
        let list = ComposerTranslationLanguageList(
            languages: languages, isChecked: isChecked, query: query, locale: locale)
        VStack(spacing: 8) {
            PickerSearchField(
                prompt: L10n.string("Search languages", locale: locale),
                text: $query,
                focusOnAppear: true,
                accessibilityIdentifier: "composer.translation.languageSearch"
            )
            .composeKeyboardKeys { key in
                ComposeKeyboardNavigation.handle(
                    key,
                    entries: list.options.map { option in
                        ComposeKeyboardEntry(id: option.id) { onSelect(option) }
                    },
                    highlighted: &highlightedID
                )
            }
            ComposerTranslationLanguageResults(
                list: list,
                isLoading: languages.isEmpty && isAvailable,
                isAvailable: isAvailable,
                selectedID: selectedID,
                highlightedID: highlightedID,
                onSelect: onSelect
            )
        }
        .padding(12)
        // One size whatever the search finds, so the popover does not jump as someone types.
        .frame(width: 280, height: 340)
        .pickerContentBackground()
        .pickerEscapeHandler {
            if query.isEmpty { onClose() } else { query = "" }
        }
        // Return takes the best match without reaching for the arrows.
        .onChange(of: query) { highlightBestMatch() }
        // Someone can type before the languages load.
        .onChange(of: languages.map(\.id)) {
            if highlightedID == nil { highlightBestMatch() }
        }
    }

    private func highlightBestMatch() {
        highlightedID =
            ComposerTranslationLanguageList(
                languages: languages, isChecked: isChecked, query: query, locale: locale
            ).bestMatchID
    }
}

/// The rows, or why there are none.
private struct ComposerTranslationLanguageResults: View {
    let list: ComposerTranslationLanguageList
    let isLoading: Bool
    let isAvailable: Bool
    let selectedID: String?
    let highlightedID: String?
    let onSelect: (MessageTranslationLanguageOption) -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if list.sections.isEmpty {
            Text(
                isAvailable
                    ? L10n.string("No Results", locale: locale)
                    : L10n.string("Translation isn't available on this Mac.", locale: locale)
            )
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(list.sections) { section in
                            ComposerTranslationLanguageSectionHeader(group: section.group)
                            ForEach(section.options) { option in
                                ComposerTranslationLanguageRow(
                                    name: MessageTranslationSettingsViewModel.displayName(
                                        for: option.language, locale: locale),
                                    needsDownload: section.group == .needsDownload,
                                    isSelected: option.id == selectedID,
                                    isHighlighted: option.id == highlightedID,
                                    action: { onSelect(option) }
                                )
                                .id(option.id)
                            }
                        }
                    }
                }
                .pickerScrollEdgeFade()
                .onAppear { scrollToCurrent(proxy) }
                // Grouping the rows once the languages are checked moves the current one.
                .onChange(of: list.isGrouped) { scrollToCurrent(proxy) }
                .onChange(of: highlightedID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }

    /// Shows the row the keyboard is on, else the chosen language, which may be far down the list.
    private func scrollToCurrent(_ proxy: ScrollViewProxy) {
        if let id = highlightedID ?? selectedID { proxy.scrollTo(id, anchor: .center) }
    }
}

private struct ComposerTranslationLanguageSectionHeader: View {
    let group: ComposerTranslationLanguageList.Group

    @Environment(\.locale) private var locale

    var body: some View {
        if let title {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, group == .needsDownload ? 12 : 0)
                .padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var title: String? {
        switch group {
        case .unknown: nil
        case .installed: L10n.string("On This Mac", locale: locale)
        case .needsDownload: L10n.string("Downloads on first use", locale: locale)
        }
    }
}

private struct ComposerTranslationLanguageRow: View {
    let name: String
    let needsDownload: Bool
    let isSelected: Bool
    let isHighlighted: Bool
    let action: () -> Void

    @Environment(\.locale) private var locale
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: MessagesLayout.chatRowSelectionCornerRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                Text(verbatim: name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .accessibilityHidden(true)
                }
                if needsDownload {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                if isHighlighted {
                    shape.fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                } else if isHovered {
                    shape.fill(WNColor.fillTertiaryHover)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityValue(needsDownload ? L10n.string("Downloads on first use", locale: locale) : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview("Composer translation languages") {
    let checked = ["en", "es", "de", "ja", "fr"].map {
        MessageTranslationLanguageOption(
            language: Locale.Language(identifier: $0), isInstalled: ["en", "es"].contains($0))
    }
    let onlyEnglish = ["en", "es", "de"].map {
        MessageTranslationLanguageOption(
            language: Locale.Language(identifier: $0), isInstalled: $0 == "en" ? nil : false)
    }
    HStack {
        ComposerTranslationLanguageChooser(
            languages: onlyEnglish, isChecked: true, isAvailable: true, selectedID: "en", onSelect: { _ in },
            onClose: {})
        ComposerTranslationLanguageChooser(
            languages: checked, isChecked: true, isAvailable: true, selectedID: "es", onSelect: { _ in }, onClose: {})
        ComposerTranslationLanguageChooser(
            languages: [], isChecked: false, isAvailable: true, selectedID: nil, onSelect: { _ in }, onClose: {})
    }
    .padding()
}

#Preview("Composer translation language picker") {
    ComposerTranslationLanguagePicker(
        model: ComposerTranslationViewModel(settings: nil, target: Locale.Language(identifier: "en")),
        currentDraft: nil
    )
    .padding()
}
