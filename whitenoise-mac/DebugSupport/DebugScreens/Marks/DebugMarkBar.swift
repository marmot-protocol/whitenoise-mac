// coverage:ignore-file
#if DEBUG
    import SwiftUI

    extension DebugMarkTool {
        var title: String {
            switch self {
            case .box: "Draw Box"
            case .vertical: "Vertical Line"
            case .horizontal: "Horizontal Line"
            case .pin: "Place Pin"
            }
        }

        var symbol: String {
            switch self {
            case .box: "rectangle"
            case .vertical: "minus"
            case .horizontal: "minus"
            case .pin: "mappin"
            }
        }

        var shortcut: KeyEquivalent {
            switch self {
            case .box: "1"
            case .vertical: "2"
            case .horizontal: "3"
            case .pin: "4"
            }
        }
    }

    struct DebugMarkBar: View {
        let session: DebugAnnotationSession

        var body: some View {
            HStack(spacing: 5) {
                if let draft = session.draft {
                    Text(verbatim: draft.note.windowTitle).lineLimit(1)
                    Spacer()
                    Button {
                        DebugPictureViewer.open(draft.note, image: NSImage(data: draft.picture), original: true)
                    } label: {
                        Text(verbatim: "View Picture")
                    }
                } else {
                    ForEach(DebugMarkTool.allCases, id: \.self) { tool in
                        let chosen = session.tool == tool
                        Button {
                            session.choose(tool)
                        } label: {
                            Image(systemName: tool.symbol)
                                .rotationEffect(.degrees(tool == .vertical ? 90 : 0))
                                .frame(width: 24, height: 20)
                                .foregroundStyle(chosen ? Color(nsColor: DebugMarkCanvas.ink) : Color.primary)
                                .background(
                                    chosen ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 5)
                                )
                        }
                        .buttonStyle(.borderless)
                        .disabled(!session.canDraw)
                        .help(Text(verbatim: "\(tool.title) (⌃⌥⌘\(tool.shortcut.character))"))
                    }
                    if session.windows.count > 1, !session.busy {
                        Menu {
                            ForEach(session.windows, id: \.self) { name in
                                Button {
                                    session.chooseWindow(name)
                                } label: {
                                    Text(verbatim: name)
                                    if name == session.role { Image(systemName: "checkmark") }
                                }
                            }
                        } label: {
                            Image(systemName: "macwindow.on.rectangle")
                        }
                        .fixedSize()
                        .help(Text(verbatim: "Mark \(session.role)"))
                    }
                    Spacer(minLength: 0)
                    if session.capturing || session.tool != nil {
                        Text(verbatim: session.capturing ? "Capturing…" : session.frozen ? "On picture" : session.role)
                            .foregroundStyle(.secondary).lineLimit(1)
                        Button(action: session.cancelTool) { Text(verbatim: "Cancel") }
                    } else {
                        let count = session.board.browser.selected.count
                        Button {
                            session.choose(nil)
                        } label: {
                            Text(verbatim: count > 1 ? "Comment on \(count)" : "Add Comment")
                        }
                        .help(
                            Text(verbatim: session.canComment ? "Add Comment (⌃⌥⌘N)" : "Preview a selected state first")
                        )
                        .disabled(!session.canComment)
                    }
                }
            }
            .font(.callout)
            .controlSize(.small)
            .padding(.horizontal, 12).frame(height: 36)
        }
    }

    #Preview {
        DebugMarkBar(session: DebugAnnotationSession(board: DebugReviewBoard(root: nil, build: nil)))
            .frame(width: 340)
    }
#endif
