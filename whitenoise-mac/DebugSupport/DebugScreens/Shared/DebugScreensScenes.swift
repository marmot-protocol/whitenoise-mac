// coverage:ignore-file
//
//  DebugScreensScenes.swift
//
//  Window → Show Debug Screens: a small list of states, and a second White Noise window over made-up
//  data that shows the chosen one. DEBUG builds only.
//

#if DEBUG
    import SwiftUI

    struct DebugScreensScenes: Scene {
        @State private var controller = DebugScreensController()

        var body: some Scene {
            UtilityWindow(Text(verbatim: "Debug Screens"), id: DebugPickerView.id) {
                DebugPickerView(controller: controller)
            }
            .defaultWindowPlacement { _, context in
                let screen = context.defaultDisplay.visibleRect
                let height = min(900, screen.height - 40)
                return WindowPlacement(
                    x: screen.minX + 20, y: screen.midY - height / 2, width: DebugPickerView.width, height: height)
            }
            .windowResizability(.contentMinSize)
            .restorationBehavior(.disabled)
            .defaultLaunchBehavior(.suppressed)
            .handlesExternalEvents(matching: [])
            .commandsRemoved()
            .commands { DebugScreensCommands(controller: controller) }

            // The app's own two windows, as `whitenoise_macApp` sets them up.
            Window(Text(verbatim: "White Noise"), id: DebugAppWindow.id) {
                DebugAppWindow(controller: controller)
            }
            .windowToolbarStyle(.unified)
            .windowResizability(.contentMinSize)
            .defaultWindowPlacement { _, context in
                let screen = context.defaultDisplay.visibleRect
                let x = screen.minX + DebugPickerView.width + 40
                let height = min(780, screen.height - 40)
                return WindowPlacement(
                    x: x, y: screen.midY - height / 2, width: max(940, min(1_180, screen.maxX - x - 20)),
                    height: height)
            }
            .restorationBehavior(.disabled)
            .defaultLaunchBehavior(.suppressed)
            .handlesExternalEvents(matching: [])
            .commandsRemoved()

            Window(Text(verbatim: "Settings"), id: DebugSettingsWindow.id) {
                DebugSettingsWindow(controller: controller)
            }
            .windowResizability(.contentSize)
            .windowToolbarStyle(.unified(showsTitle: true))
            .restorationBehavior(.disabled)
            .defaultLaunchBehavior(.suppressed)
            .handlesExternalEvents(matching: [])
            .commandsRemoved()
        }
    }

    private struct DebugScreensCommands: Commands {
        let controller: DebugScreensController

        var body: some Commands {
            CommandGroup(after: .singleWindowList) {
                WindowVisibilityToggle(windowID: DebugPickerView.id)
                Button {
                    controller.move(-1)
                } label: {
                    Text(verbatim: "Previous Debug State")
                }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(!controller.canChoose)
                Button {
                    controller.move(1)
                } label: {
                    Text(verbatim: "Next Debug State")
                }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(!controller.canChoose)
                Button {
                    controller.startOver()
                } label: {
                    Text(verbatim: "Start Debug State Over")
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(controller.selection == nil)
            }
        }
    }
#endif
