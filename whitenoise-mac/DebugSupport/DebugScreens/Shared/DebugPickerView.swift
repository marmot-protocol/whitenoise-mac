// coverage:ignore-file
//
//  DebugPickerView.swift
//
//  The list of states beside the app window, and what the chosen one is called.
//

#if DEBUG
    import AppKit
    import SwiftUI

    struct DebugPickerView: View {
        static let id = "debug-screens"
        static let width: CGFloat = 380

        @Bindable var controller: DebugScreensController

        var body: some View {
            VStack(spacing: 0) {
                DebugVersionHeader(
                    versions: controller.versions, state: controller.selection,
                    appearance: controller.appearance, locked: false
                )
                .padding([.horizontal, .top], 12)
                TextField(text: $controller.search, prompt: Text(verbatim: "Find a state")) {
                    Text(verbatim: "Find a state")
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .padding(10)
                DebugStateList(controller: controller)
                Divider()
                DebugPickerDetails(controller: controller)
            }
            .frame(minWidth: 340, idealWidth: Self.width, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
            .task {
                while !Task.isCancelled {
                    await controller.versions.refresh()
                    try? await Task.sleep(for: .seconds(8))
                }
            }
            // Escape would close the list, also while typing in its field.
            .onExitCommand { controller.search = "" }
            .background {
                DebugWindowReader {
                    controller.picker = $0
                    // The state's name is needed while writing about it in another app.
                    $0.hidesOnDeactivate = false
                }
            }
        }
    }

    /// Parts, their sections and their states, each opening and closing.
    private struct DebugStateList: View {
        let controller: DebugScreensController
        /// Parts and sections, by title.
        @State private var open: Set<String> = []

        var body: some View {
            ScrollViewReader { scroll in
                List(selection: Binding(get: { controller.selection }, set: { controller.select($0) })) {
                    ForEach(controller.shownParts, id: \.title) { part in
                        DisclosureGroup(isExpanded: isOpen(part.title)) {
                            ForEach(part.sections, id: \.title) { section in
                                DisclosureGroup(isExpanded: isOpen(section.title)) {
                                    ForEach(section.screens) { screen in
                                        Text(verbatim: screen.title)
                                            .tag(screen.id)
                                    }
                                } label: {
                                    Text(verbatim: section.title)
                                        .badge(section.screens.count)
                                }
                            }
                        } label: {
                            Text(verbatim: part.title)
                                .font(.headline)
                                .badge(part.sections.reduce(0) { $0 + $1.screens.count })
                        }
                    }
                }
                .listStyle(.sidebar)
                .task(id: controller.selection) {
                    guard let selection = controller.selection else { return }
                    for part in DebugParts.all {
                        guard let section = part.sections.first(where: { $0.screens.contains { $0.id == selection } })
                        else { continue }
                        open.formUnion([part.title, section.title])
                    }
                    // A section that just opened has its rows a moment later.
                    try? await Task.sleep(for: .milliseconds(50))
                    if !Task.isCancelled { scroll.scrollTo(selection) }
                }
            }
        }

        private func isOpen(_ title: String) -> Binding<Bool> {
            Binding {
                !controller.search.isEmpty || open.contains(title)
            } set: { isOpen in
                if isOpen {
                    open.insert(title)
                } else {
                    open.remove(title)
                }
            }
        }
    }

    private struct DebugPickerDetails: View {
        @Bindable var controller: DebugScreensController

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                if let screen = controller.selectedScreen {
                    DebugStateDescription(screen: screen)
                    HStack {
                        Button {
                            DebugPasteboard.copy(screen.name)
                        } label: {
                            Text(verbatim: "Copy Name")
                        }
                        Button {
                            controller.startOver()
                        } label: {
                            Text(verbatim: "Start Over")
                        }
                    }
                } else {
                    Text(verbatim: "Choose a state to open the White Noise window again.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Picker(selection: $controller.appearance) {
                        Text(verbatim: "System").tag(AppearancePreference.system)
                        Text(verbatim: "Light").tag(AppearancePreference.light)
                        Text(verbatim: "Dark").tag(AppearancePreference.dark)
                    } label: {
                        Text(verbatim: "Appearance")
                    }
                    .labelsHidden()
                    .fixedSize()
                    if let values = controller.selectedPart?.valuesToPaste, !values.isEmpty {
                        Menu {
                            ForEach(values) { item in
                                Button {
                                    DebugPasteboard.copy(item.value)
                                } label: {
                                    Text(verbatim: item.title)
                                }
                            }
                        } label: {
                            Text(verbatim: "Copy Test Value")
                        }
                        .fixedSize()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }

    private struct DebugStateDescription: View {
        let screen: DebugScreen

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: screen.name)
                    .font(.headline)
                if let councilID = screen.councilID {
                    Text(verbatim: councilID)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: screen.note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
        }
    }

    private enum DebugPasteboard {
        static func copy(_ text: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    #Preview {
        DebugPickerView(controller: DebugScreensController())
            .frame(width: DebugPickerView.width, height: 800)
    }

    #Preview("States") {
        DebugStateList(controller: DebugScreensController())
            .frame(width: DebugPickerView.width, height: 600)
    }

    #Preview("Details, nothing chosen") {
        DebugPickerDetails(controller: DebugScreensController())
            .frame(width: DebugPickerView.width)
    }

    #Preview("Description") {
        DebugStateDescription(screen: DebugParts.all[0].sections[0].screens[0])
            .padding()
            .frame(width: DebugPickerView.width)
    }
#endif
