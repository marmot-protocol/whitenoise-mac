// coverage:ignore-file
//
//  DebugStageViews.swift
//
//  Pieces every part's stages are built from.
//

#if DEBUG
    import SwiftUI

    /// Makes a state's model once, when it first shows, and keeps it until another is chosen.
    struct DebugLazyStage<Model, Content: View>: View {
        let make: @MainActor () -> Model
        @ViewBuilder let content: (Model) -> Content
        @State private var model: Model?

        init(make: @escaping @MainActor () -> Model, @ViewBuilder content: @escaping (Model) -> Content) {
            self.make = make
            self.content = content
        }

        var body: some View {
            ZStack {
                if let model {
                    content(model)
                } else {
                    Color.clear
                }
            }
            .onAppear {
                if model == nil { model = make() }
            }
        }
    }

    /// Where a flow leaves the screens this window shows.
    struct DebugEndCard: View {
        let title: String

        var body: some View {
            ContentUnavailableView {
                Text(verbatim: title)
            } description: {
                Text(verbatim: "Start Over in the toolbar shows this state again.")
            }
        }
    }

    /// The column above the chat list, at the sidebar's width.
    struct DebugSidebarColumn<Content: View>: View {
        @ViewBuilder let content: Content

        var body: some View {
            VStack(spacing: 0) { content }
                .environment(\.wnCalloutPlacement, .sidebarRow)
                .padding(.vertical, 12)
                .padding(.horizontal, 10)
                .frame(width: 300)
                .background(.background, in: .rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
        }
    }

    #Preview("Flow ended") {
        DebugEndCard(title: "Chats open here")
            .frame(width: 480, height: 320)
    }

    #Preview("Sidebar column") {
        DebugSidebarColumn {
            Text(verbatim: "Notice")
        }
        .padding()
    }
#endif
