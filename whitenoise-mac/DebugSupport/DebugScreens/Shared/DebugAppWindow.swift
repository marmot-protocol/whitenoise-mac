// coverage:ignore-file
//
//  DebugAppWindow.swift
//
//  The app's own windows over the chosen state's made-up data.
//

#if DEBUG
    import AppKit
    import SwiftUI

    struct DebugAppWindow: View {
        let controller: DebugScreensController
        @Environment(\.openWindow) private var openWindow

        var body: some View {
            Group {
                if let app = controller.app {
                    DebugAppContent(app: app)
                        .onAppear { controller.appDidAppear(app) }
                        .id(ObjectIdentifier(app))
                } else {
                    DebugEmptyWindow()
                }
            }
            .background { DebugWindowReader { controller.window = $0 } }
            .onAppear { controller.windowDidAppear(openWindow: openWindow) }
        }
    }

    struct DebugSettingsWindow: View {
        let controller: DebugScreensController

        var body: some View {
            // Only while it is open. A closed window keeps its content, and Settings takes on whatever
            // window it is put in.
            Group {
                if let app = controller.app, app.settings.isPresented {
                    DebugSettingsContent(app: app)
                        .background { DebugWindowReader { [weak app] in app?.settingsWindow = $0 } }
                        .id(ObjectIdentifier(app))
                } else {
                    Color.clear
                        .frame(
                            width: MessagesLayout.settingsWindowSize.width,
                            height: MessagesLayout.settingsWindowSize.height)
                }
            }
            .background { DebugWindowReader { DebugScreensController.leaveNoPlace(of: $0) } }
        }
    }

    /// Settings, as `whitenoise_macApp` shows it.
    struct DebugSettingsContent: View {
        let app: DebugApp

        var body: some View {
            SettingsWindowView(
                coordinator: app.settings, workspace: app.workspace, session: app.session, appLock: app.appLock
            )
            .environment(\.copyConfirmationDuration, DebugApp.copyConfirmationDuration)
        }
    }

    struct DebugMediaLibraryWindow: View {
        let controller: DebugScreensController

        var body: some View {
            if let app = controller.app, app.mediaLibrary.isPresented {
                AccountMediaLibraryWindowView(
                    workspace: app.workspace, session: app.session, coordinator: app.mediaLibrary, appLock: app.appLock
                )
                .environment(\.locale, app.workspace.preferredLocale)
                .background { DebugWindowReader { [weak app] in app?.mediaLibraryWindow = $0 } }
                .id(ObjectIdentifier(app))
            } else {
                Color.clear
            }
        }
    }

    /// Finds the window it is put in.
    struct DebugWindowReader: NSViewRepresentable {
        let found: (NSWindow) -> Void

        func makeNSView(context: Context) -> ReaderView { ReaderView(found: found) }
        func updateNSView(_ view: ReaderView, context: Context) {}

        final class ReaderView: NSView {
            private let found: (NSWindow) -> Void

            init(found: @escaping (NSWindow) -> Void) {
                self.found = found
                super.init(frame: .zero)
            }

            @available(*, unavailable)
            required init?(coder: NSCoder) { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                if let window { found(window) }
            }
        }
    }

    #Preview("App window") {
        DebugAppWindow(controller: DebugScreensController())
    }

    #Preview("Settings window") {
        DebugSettingsWindow(controller: DebugScreensController())
    }

    #Preview("Settings") {
        DebugSettingsContent(app: DebugApp(DebugScenario()))
    }

    #Preview("Media & Files window") {
        DebugMediaLibraryWindow(controller: DebugScreensController())
    }

    #Preview("Window reader") {
        @Previewable @State var size = NSSize.zero
        Text(verbatim: "\(Int(size.width)) × \(Int(size.height))")
            .padding()
            .background { DebugWindowReader { size = $0.frame.size } }
    }
#endif
