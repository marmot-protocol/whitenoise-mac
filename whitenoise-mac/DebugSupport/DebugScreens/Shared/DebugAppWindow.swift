// coverage:ignore-file
//
//  DebugAppWindow.swift
//
//  The second White Noise window and its Settings window, both the app's own over the chosen state's
//  made-up data.
//

#if DEBUG
    import AppKit
    import SwiftUI

    struct DebugAppWindow: View {
        static let id = "debug-app"
        let controller: DebugScreensController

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
            .background { DebugWindowRegistration(role: .app) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) {
                controller.windowWillClose($0.object as? NSWindow)
            }
            .task { await controller.keepWindowsReady() }
        }
    }

    struct DebugSettingsWindow: View {
        static let id = "debug-settings"
        let controller: DebugScreensController

        var body: some View {
            Group {
                if let app = controller.settingsApp {
                    SettingsWindowView(coordinator: app.settings, workspace: app.workspace, session: app.session)
                        .id(ObjectIdentifier(app))
                } else {
                    Color.clear
                        .frame(
                            width: MessagesLayout.settingsWindowSize.width,
                            height: MessagesLayout.settingsWindowSize.height)
                }
            }
            .background { DebugWindowRegistration(role: .settings) }
        }
    }

    #Preview("App window") {
        DebugAppWindow(controller: DebugScreensController())
    }

    #Preview("Settings window") {
        DebugSettingsWindow(controller: DebugScreensController())
    }
#endif
