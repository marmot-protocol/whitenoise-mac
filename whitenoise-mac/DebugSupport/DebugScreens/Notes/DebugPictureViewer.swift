// coverage:ignore-file
#if DEBUG
    import SwiftUI

    extension DebugNote {
        var windowTitle: String {
            let name = window.components(separatedBy: "/").first ?? window
            let title = name == "Main" ? "White Noise" : name
            if window.hasSuffix("/Sheet") { return title + " sheet" }
            if window.contains("/Panel") { return title + " panel" }
            return title
        }
    }

    struct DebugPictureViewer: View {
        let note: DebugNote
        let image: NSImage
        let original: Bool
        weak var session: DebugAnnotationSession?
        @State private var zoomed = false

        private static let window: NSWindow = {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
                styleMask: [.titled, .resizable, .closable, .miniaturizable],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 360, height: 280)
            window.isRestorable = false
            window.center()
            return window
        }()

        static func open(_ note: DebugNote, image: NSImage?, original: Bool, session: DebugAnnotationSession? = nil) {
            guard let image, image.size.width > 0, image.size.height > 0 else {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open the saved picture."
                alert.runModal()
                return
            }
            window.title = note.captured
            window.subtitle = original ? note.windowTitle : "Pasted image"
            window.contentView = NSHostingView(
                rootView: Self(note: note, image: image, original: original, session: session))
            window.makeKeyAndOrderFront(nil)
        }

        private var currentNote: DebugNote? {
            guard let session else { return note }
            if let draft = session.draft, draft.id == note.id { return draft.note }
            return session.board.notes.comments.first { $0.id == note.id }
        }

        var body: some View {
            VStack(spacing: 0) {
                GeometryReader { bounds in
                    let scale = min(bounds.size.width / image.size.width, bounds.size.height / image.size.height)
                    let factor = zoomed ? max(1, scale * 2) : scale
                    ScrollView([.horizontal, .vertical]) {
                        Image(nsImage: image).resizable()
                            .frame(width: image.size.width * factor, height: image.size.height * factor)
                            .overlay {
                                if original, let current = currentNote, let mark = current.mark {
                                    DebugPictureMark(
                                        mark: mark, number: current.number, id: current.id, session: session)
                                }
                            }
                            .frame(minWidth: bounds.size.width, minHeight: bounds.size.height)
                    }
                }
                Divider()
                HStack {
                    Image(systemName: note.theme == "dark" ? "moon" : "sun.max")
                    Text(verbatim: DebugBuild.title(note.version.branch)).lineLimit(1).truncationMode(.middle)
                    Text(note.date, format: .dateTime.month().day().hour().minute())
                    Spacer()
                    Button {
                        zoomed.toggle()
                    } label: {
                        Text(verbatim: zoomed ? "Fit to Window" : "Zoom In")
                    }
                }
                .font(.callout).padding(10)
            }
        }
    }

    #Preview {
        DebugPictureViewer(
            note: DebugNote(
                names: ["Sign In"], captured: "Sign In", version: .init(branch: "develop", inputs: [:]),
                window: "Main", theme: "light", mark: nil, text: "", scope: "both"),
            image: NSImage(size: NSSize(width: 320, height: 440)), original: true
        )
        .frame(width: 520, height: 460)
    }
#endif
