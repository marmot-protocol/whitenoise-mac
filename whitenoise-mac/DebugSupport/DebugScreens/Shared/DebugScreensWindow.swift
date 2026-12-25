// coverage:ignore-file
//
//  DebugScreensWindow.swift
//
//  Window → Debug Screens: every part's states in one list, each shown with the app's real views
//  over made-up data. DEBUG builds only.
//

#if DEBUG
    import AppKit
    import SwiftUI

    struct DebugScreensWindow: View {
        static let id = "debug-screens"

        private let parts = DebugParts.all
        @State private var selection: String?
        @State private var search = ""
        @State private var startCount = 0
        @State private var usesRealSheets = false
        @State private var colorScheme: ColorScheme?

        init() {
            _selection = State(initialValue: DebugParts.all.first?.sections.first?.screens.first?.id)
        }

        /// The parts, narrowed to the states whose name or note has every word searched for.
        private var shownParts: [DebugPart] {
            let words = search.split(separator: " ")
            guard !words.isEmpty else { return parts }
            return parts.compactMap { part -> DebugPart? in
                let sections = part.sections.compactMap { section -> DebugSection? in
                    let screens = section.screens.filter { screen in
                        words.allSatisfy {
                            "\(part.title) \(screen.name) \(screen.councilID ?? "") \(screen.note)"
                                .localizedStandardContains($0)
                        }
                    }
                    return screens.isEmpty ? nil : DebugSection(section.title, screens)
                }
                return sections.isEmpty ? nil : DebugPart(title: part.title, sections: sections)
            }
        }

        private var selectedPart: DebugPart? {
            parts.first { $0.sections.contains { $0.screens.contains { $0.id == selection } } }
        }

        private var screen: DebugScreen? {
            selectedPart?.sections.lazy.flatMap(\.screens).first { $0.id == selection }
        }

        var body: some View {
            NavigationSplitView {
                DebugScreensSidebar(parts: shownParts, isSearching: !search.isEmpty, selection: $selection)
                    .searchable(text: $search, placement: .sidebar, prompt: Text(verbatim: "Find a state"))
                    .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 380)
            } detail: {
                VStack(spacing: 0) {
                    if let screen {
                        DebugScreenHeader(screen: screen)
                        DebugScreenStage(screen: screen)
                            .id("\(screen.id)#\(startCount)#\(usesRealSheets)")
                    } else {
                        ContentUnavailableView {
                            Text(verbatim: "Choose a state")
                        }
                    }
                }
                .frame(minWidth: 800, minHeight: 760)
            }
            .toolbar {
                DebugScreensToolbar(
                    valuesToPaste: selectedPart?.valuesToPaste ?? [],
                    hasSheets: selectedPart?.hasSheets == true,
                    usesRealSheets: $usesRealSheets,
                    colorScheme: $colorScheme,
                    move: move,
                    startOver: { startCount += 1 }
                )
            }
            .navigationTitle(Text(verbatim: "Debug Screens"))
            .preferredColorScheme(colorScheme)
            .environment(\.locale, AppLanguage.currentLocale)
            .environment(\.debugUsesRealSheets, usesRealSheets)
            .task { await keepCapturable() }
        }

        private func move(_ offset: Int) {
            let ids = shownParts.flatMap(\.sections).flatMap(\.screens).map(\.id)
            guard !ids.isEmpty else { return }
            let current = selection.flatMap { ids.firstIndex(of: $0) }
            let next = current.map { ($0 + offset + ids.count) % ids.count } ?? 0
            selection = ids[next]
        }

        /// The app hides the link-request sheet from screenshots. Here the codes are made up, and
        /// screenshots are the point, so this window and its sheets are made visible again.
        private func keepCapturable() async {
            while !Task.isCancelled {
                for window in NSApp.windows where window.sharingType == .none {
                    if Self.isDebugWindow(window) || window.sheetParent.map(Self.isDebugWindow) == true {
                        window.sharingType = .readOnly
                    }
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }

        private static func isDebugWindow(_ window: NSWindow) -> Bool {
            window.identifier?.rawValue.contains(id) == true
        }
    }

    /// Parts as headings, sections that open and close, and their states.
    private struct DebugScreensSidebar: View {
        let parts: [DebugPart]
        let isSearching: Bool
        @Binding var selection: String?
        @State private var openSections: Set<String> = []

        var body: some View {
            ScrollViewReader { scroll in
                List(selection: $selection) {
                    ForEach(parts, id: \.title) { part in
                        Section {
                            ForEach(part.sections, id: \.title) { section in
                                DisclosureGroup(isExpanded: isOpen(section)) {
                                    ForEach(section.screens) { screen in
                                        Text(verbatim: screen.title)
                                            .tag(screen.id)
                                    }
                                } label: {
                                    Text(verbatim: section.title)
                                        .badge(section.screens.count)
                                }
                            }
                        } header: {
                            Text(verbatim: part.title)
                        }
                    }
                }
                .onChange(of: selection, initial: true) {
                    guard let selection else { return }
                    let section = parts.flatMap(\.sections).first { $0.screens.contains { $0.id == selection } }
                    if let section { openSections.insert(section.title) }
                    scroll.scrollTo(selection)
                }
            }
        }

        private func isOpen(_ section: DebugSection) -> Binding<Bool> {
            Binding {
                isSearching || openSections.contains(section.title)
            } set: { isOpen in
                if isOpen {
                    openSections.insert(section.title)
                } else {
                    openSections.remove(section.title)
                }
            }
        }
    }

    private struct DebugScreenHeader: View {
        let screen: DebugScreen

        var body: some View {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: screen.name)
                            .font(.headline)
                        if let councilID = screen.councilID {
                            Text(verbatim: councilID)
                                .font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(verbatim: screen.note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    DebugPasteboard.copy(screen.name)
                } label: {
                    Text(verbatim: "Copy Name")
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private struct DebugScreenStage: View {
        let screen: DebugScreen

        var body: some View {
            screen.stage()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
        }
    }

    private struct DebugScreensToolbar: ToolbarContent {
        let valuesToPaste: [DebugPasteValue]
        let hasSheets: Bool
        @Binding var usesRealSheets: Bool
        @Binding var colorScheme: ColorScheme?
        let move: (Int) -> Void
        let startOver: () -> Void

        var body: some ToolbarContent {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    move(-1)
                } label: {
                    DebugToolbarLabel(title: "Previous State", systemImage: "chevron.up")
                }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button {
                    move(1)
                } label: {
                    DebugToolbarLabel(title: "Next State", systemImage: "chevron.down")
                }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            }
            ToolbarItemGroup {
                Button(action: startOver) {
                    DebugToolbarLabel(title: "Start Over", systemImage: "arrow.counterclockwise")
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                Toggle(isOn: $usesRealSheets) {
                    DebugToolbarLabel(title: "Show as Real Sheets", systemImage: "rectangle.on.rectangle")
                }
                .disabled(!hasSheets)
                Menu {
                    ForEach(valuesToPaste) { item in
                        Button {
                            DebugPasteboard.copy(item.value)
                        } label: {
                            Text(verbatim: "Copy \(item.title)")
                        }
                    }
                } label: {
                    DebugToolbarLabel(title: "Test Values to Paste", systemImage: "key")
                }
                .disabled(valuesToPaste.isEmpty)
                Picker(selection: $colorScheme) {
                    Text(verbatim: "System").tag(ColorScheme?.none)
                    Text(verbatim: "Light").tag(ColorScheme?.some(.light))
                    Text(verbatim: "Dark").tag(ColorScheme?.some(.dark))
                } label: {
                    Text(verbatim: "Appearance")
                }
                .pickerStyle(.menu)
            }
        }
    }

    private struct DebugToolbarLabel: View {
        let title: String
        let systemImage: String

        var body: some View {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: systemImage)
            }
            .help(Text(verbatim: title))
        }
    }

    private enum DebugPasteboard {
        static func copy(_ text: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    #Preview {
        DebugScreensWindow()
    }
#endif
