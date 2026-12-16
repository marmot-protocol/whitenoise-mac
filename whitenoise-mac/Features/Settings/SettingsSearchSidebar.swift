//
//  SettingsSearchSidebar.swift
//  whitenoise-mac
//
//  The Settings sidebar with its search field (#1326), as System Settings has one: typing replaces
//  the sidebar's categories with the matching pages and controls, and choosing one opens its page
//  and reveals the control there. Clearing the field puts the categories back, with the page that
//  was opened selected; toolbar Back (⌘[) returns to the page before it.
//

import SwiftUI

struct SettingsSearchSidebar<Sidebar: View>: View {
    @Environment(\.locale) private var locale
    let coordinator: SettingsWindowCoordinator
    let context: SettingsSearchContext
    /// Delete Profile is not offered while an account change runs, as in the sidebar.
    let isAccountMutationInProgress: Bool
    @ViewBuilder let sidebar: Sidebar

    @State private var query = ""
    @State private var selection: SettingsSearchResult.ID?

    var body: some View {
        let results = SettingsSearchIndex.results(for: query, context: context, locale: locale)
        Group {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sidebar
            } else {
                SettingsSearchResultsList(
                    results: results,
                    selection: $selection,
                    isAccountMutationInProgress: isAccountMutationInProgress,
                    onOpen: { result, movesFocus in
                        open(result, movingFocus: movesFocus)
                    }
                )
            }
        }
        .searchable(
            text: $query,
            placement: .sidebar,
            prompt: Text(L10n.string("Search", locale: locale))
        )
        // Return in the field opens the best match and moves focus to its control.
        .onSubmit(of: .search) {
            guard let first = results.first(where: { isEnabled($0) }) else { return }
            open(first, movingFocus: true)
        }
        .onChange(of: query) {
            selection = nil
        }
        // Back, Forward or the sidebar can move the window away from the chosen result while the
        // query stays; the highlight then drops, so it never names a result the page no longer
        // shows.
        .onChange(of: coordinator.location) { _, location in
            if let selection, !location.shows(selection) {
                self.selection = nil
            }
        }
    }

    private func isEnabled(_ result: SettingsSearchResult) -> Bool {
        result.entry.page != .deleteProfile || !isAccountMutationInProgress
    }

    private func open(_ result: SettingsSearchResult, movingFocus: Bool) {
        guard isEnabled(result) else { return }
        coordinator.reveal(result.entry, movingFocus: movingFocus)
    }
}

extension SettingsLocation {
    /// Whether the window here still shows what the search result `id` opened: its page, with no
    /// step open over it.
    func shows(_ id: SettingsSearchResult.ID) -> Bool {
        guard let entry = SettingsSearchIndex.entries.first(where: { $0.id == id }) else { return false }
        return entry.page == page && step == nil
    }
}

/// The matches, in a sidebar list so the arrow keys move through them. Selecting a row opens its
/// page and outlines the control while focus stays in the list; Return or VoiceOver's default
/// action also moves focus to the control.
private struct SettingsSearchResultsList: View {
    let results: [SettingsSearchResult]
    @Binding var selection: SettingsSearchResult.ID?
    let isAccountMutationInProgress: Bool
    let onOpen: (SettingsSearchResult, Bool) -> Void
    /// A row VoiceOver activated, whose selection change must not reveal it a second time
    /// without moving focus.
    @State private var openedByAction: SettingsSearchResult.ID?

    var body: some View {
        if results.isEmpty {
            SettingsSearchNoResults()
        } else {
            List(selection: $selection) {
                ForEach(results) { result in
                    let isDisabled = result.entry.page == .deleteProfile && isAccountMutationInProgress
                    SettingsSearchResultsListRow(
                        result: result,
                        isSelected: selection == result.id,
                        onReselect: { onOpen(result, false) }
                    )
                    .tag(result.id)
                    .disabled(isDisabled)
                    .selectionDisabled(isDisabled)
                    .accessibilityAction {
                        if selection != result.id {
                            openedByAction = result.id
                            selection = result.id
                        }
                        onOpen(result, true)
                    }
                }
            }
            .listStyle(.sidebar)
            .textSelection(.disabled)
            .accessibilityIdentifier("settings.search.results")
            .onChange(of: selection) { _, id in
                if let openedByAction, openedByAction == id {
                    self.openedByAction = nil
                    return
                }
                guard let result = results.first(where: { $0.id == id }) else { return }
                onOpen(result, false)
            }
            .onKeyPress(.return) {
                guard let result = results.first(where: { $0.id == selection }) else { return .ignored }
                onOpen(result, true)
                return .handled
            }
        }
    }
}

/// A result row in the list. Clicking the row that is already selected does not change
/// `List(selection:)`, so `onChange(of: selection)` never sees it; the selected row is wrapped in
/// a plain button so a click reveals the control again (as `SettingsSidebarCategoryRow` does for
/// an open parent). Only the selected row is wrapped, so the click that selects a row reveals it
/// once, through the selection change. The row wears the main sidebar's quiet gray selection
/// rather than the list's accent highlight (M-36).
private struct SettingsSearchResultsListRow: View {
    let result: SettingsSearchResult
    let isSelected: Bool
    let onReselect: () -> Void

    var body: some View {
        Group {
            if isSelected {
                Button(action: onReselect) {
                    SettingsSearchResultRow(result: result)
                        .settingsSidebarRowContent(isSelected: true)
                }
                .buttonStyle(.plain)
                // VoiceOver sees the plain row, not a button, so the list's `.accessibilityAction`
                // (which moves focus to the control) stays its only default action. Hiding the
                // button instead would hide the row with it.
                .accessibilityRepresentation {
                    SettingsSearchResultRow(result: result)
                }
            } else {
                SettingsSearchResultRow(result: result)
                    .settingsSidebarRowContent(isSelected: false)
            }
        }
        .listRowInsets(EdgeInsets())
    }
}

/// A match: the control's label over the page it is on, beside that page's sidebar symbol. Read
/// by VoiceOver as one element, label then page.
private struct SettingsSearchResultRow: View {
    let result: SettingsSearchResult

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: result.entry.page.systemImage)
                .font(.title3)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(result.title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(result.pageTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .listItemTint(.monochrome)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.search.result.\(result.id)")
    }
}

private struct SettingsSearchNoResults: View {
    @Environment(\.locale) private var locale

    var body: some View {
        Text(L10n.string("No Results", locale: locale))
            .font(.body)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("settings.search.no-results")
    }
}

#Preview("Settings search results") {
    let context = SettingsSearchContext(
        devicesAvailable: true, developerModeEnabled: false, localSigning: true, dictationSupported: true)
    SettingsSearchResultsList(
        results: SettingsSearchIndex.results(for: "no", context: context, locale: .current),
        selection: .constant(nil),
        isAccountMutationInProgress: false,
        onOpen: { _, _ in }
    )
    .frame(width: 270, height: 420)
}

#Preview("Settings search result row") {
    let context = SettingsSearchContext(
        devicesAvailable: true, developerModeEnabled: false, localSigning: true, dictationSupported: true)
    if let result = SettingsSearchIndex.results(for: "notification sound", context: context, locale: .current).first {
        SettingsSearchResultRow(result: result)
            .padding(12)
            .frame(width: 270)
    }
}

#Preview("Settings search selected result row") {
    let context = SettingsSearchContext(
        devicesAvailable: true, developerModeEnabled: false, localSigning: true, dictationSupported: true)
    if let result = SettingsSearchIndex.results(for: "add relay", context: context, locale: .current).first {
        List {
            SettingsSearchResultsListRow(result: result, isSelected: true, onReselect: {})
        }
        .listStyle(.sidebar)
        .frame(width: 270, height: 80)
    }
}

#Preview("Settings search, no results") {
    SettingsSearchNoResults()
        .frame(width: 270, height: 200)
}

#Preview("Settings search sidebar") {
    let workspace = WorkspaceState.preview()
    SettingsSearchSidebar(
        coordinator: SettingsWindowCoordinator(workspace: workspace),
        context: SettingsSearchContext(
            devicesAvailable: true, developerModeEnabled: true, localSigning: true, dictationSupported: true),
        isAccountMutationInProgress: false
    ) {
        List { Text("Sidebar") }
    }
    .frame(width: 270, height: 420)
}
