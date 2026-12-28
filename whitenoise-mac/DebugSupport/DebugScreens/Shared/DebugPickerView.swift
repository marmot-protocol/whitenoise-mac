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
                    appearance: controller.appearance, locked: controller.locked, board: controller.board,
                    language: controller.sessionLanguage
                )
                .padding([.horizontal, .top], 12)
                if let issue = controller.board.issue {
                    HStack {
                        Text(verbatim: issue).font(.callout).textSelection(.enabled)
                        Spacer()
                        Button {
                            controller.board.issue = nil
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.plain).help("Dismiss")
                    }.padding(.horizontal, 12)
                }
                VSplitView {
                    DebugBrowserView(browser: controller.browser, appearance: $controller.appearance)
                        .disabled(controller.locked)
                        .frame(minHeight: 235, idealHeight: 520, maxHeight: .infinity)
                    VStack(spacing: 0) {
                        DebugMarkBar(session: controller.annotations)
                            .disabled(controller.changingVersion)
                        Divider()
                        ScrollView {
                            if let draft = controller.annotations.draft {
                                VStack(alignment: .leading, spacing: 6) {
                                    if let error = controller.annotations.draftError {
                                        Text(verbatim: error).font(.callout).textSelection(.enabled)
                                    }
                                    DebugCommentEditor(
                                        draft: draft, update: controller.annotations.update,
                                        publish: controller.annotations.publish, discard: controller.annotations.discard
                                    )
                                }
                                .padding(12)
                                .id(draft.id)
                            } else {
                                DebugPickerDetails(controller: controller)
                                    .id(controller.selection)
                            }
                        }
                        .id(controller.annotations.draft?.id)
                    }
                    .frame(
                        minHeight: controller.annotations.draft == nil ? 175 : 248, idealHeight: 290,
                        maxHeight: .infinity)
                }
            }
            .frame(minWidth: 340, idealWidth: Self.width, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
            .task {
                while controller.choosingInitialState && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                while !Task.isCancelled {
                    await controller.versions.refresh(fixes: controller.board.notes.fixCommits)
                    if controller.annotations.draft == nil {
                        controller.board.refresh(included: controller.versions.list?.included)
                    }
                    try? await Task.sleep(for: .seconds(8))
                }
            }
            .task {
                var last: (String, String)?
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled else { return }
                    guard controller.annotations.draft == nil else { continue }
                    controller.board.refresh()
                    controller.annotations.retryDraftIfNeeded()
                    guard let name = controller.visibleForReview, NSApp.isActive
                    else {
                        last = nil
                        continue
                    }
                    let theme = controller.theme
                    if last?.0 == name, last?.1 == theme { controller.board.seen(name, theme: theme) }
                    last = (name, theme)
                }
            }
            .task {
                while !Task.isCancelled {
                    controller.annotations.sync { [weak controller] in
                        guard let controller, let app = controller.app, let name = controller.visibleState,
                            controller.selection == name, controller.picker?.isVisible == true,
                            !controller.changingVersion
                        else { return nil }
                        return (app, name, controller.theme)
                    }
                    try? await Task.sleep(for: .milliseconds(180))
                }
            }
            .onDisappear { controller.annotations.detach() }
            .onExitCommand {
                if controller.annotations.tool != nil || controller.annotations.capturing {
                    controller.annotations.cancelTool()
                } else if controller.annotations.draft == nil {
                    controller.browser.search = ""
                }
            }
            .background {
                DebugWindowReader {
                    controller.picker = $0
                    controller.board.picker = $0
                    controller.annotations.monitorInput()
                    $0.hidesOnDeactivate = false
                }
            }
        }
    }

    private struct DebugPickerDetails: View {
        @Bindable var controller: DebugScreensController
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(controller.board.detachedReplies, id: \.self) { id in
                    if let draft = controller.board.replyDrafts[id] {
                        DebugDetachedReply(text: draft.text) {
                            controller.board.replyDrafts[id] = nil
                        }
                        .disabled(controller.locked)
                    }
                }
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
                        .disabled(controller.locked)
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
                        }
                    }
                    .controlSize(.small)
                } else if let missing = controller.selection {
                    Text(verbatim: missing).font(.headline).textSelection(.enabled)
                    Text(verbatim: "Not in this version").foregroundStyle(.secondary)
                } else {
                    Text(verbatim: "Choose a state to open the White Noise window again.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let name = controller.selection {
                    Divider()
                    DebugCommentHistory(
                        board: controller.board, name: name, theme: scheme == .dark ? "dark" : "light",
                        session: controller.annotations
                    )
                    .disabled(controller.locked)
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

    private struct DebugDetachedReply: View {
        let text: String
        let discard: () -> Void
        @State private var copied = CopyConfirmation()
        @State private var failed = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "Unsent reply to a deleted comment").font(.headline)
                    Text(verbatim: text).textSelection(.enabled)
                    HStack {
                        Button {
                            failed = !DebugPasteboard.copy(text)
                            if failed {
                                copied.reset()
                            } else {
                                copied.confirm(reduceMotion: reduceMotion)
                            }
                        } label: {
                            ZStack {
                                Text(verbatim: "Copy Reply").hidden()
                                Text(verbatim: copied.isConfirming ? "Copied" : "Copy Reply")
                            }
                        }
                        Button(role: .destructive, action: discard) {
                            Text(verbatim: "Discard Reply")
                        }
                    }
                    .controlSize(.small)
                    if failed {
                        Text(verbatim: "Couldn’t copy the reply. Select the text and copy it again.").font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onDisappear { copied.reset() }
        }
    }

    private enum DebugPasteboard {
        @discardableResult
        static func copy(_ text: String) -> Bool {
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        }
    }

    #Preview("Deleted comment") {
        DebugDetachedReply(text: "Keep the previous spacing.") {}
            .padding()
            .frame(width: DebugPickerView.width)
    }

    #Preview {
        DebugPickerView(controller: DebugScreensController())
            .frame(width: DebugPickerView.width, height: 800)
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
