// coverage:ignore-file
//
//  DebugScreensApp.swift
//
//  The app Debug Screens runs instead of `whitenoise_macApp`: the same windows and menus over the chosen
//  state's made-up data, and the small list beside them. When the windows or menus change there, they
//  change here too.
//

#if DEBUG
    import AppKit
    import SwiftUI

    struct DebugScreensApp: App {
        @NSApplicationDelegateAdaptor private var appDelegate: DebugScreensDelegate
        @State private var controller = DebugScreensController()

        init() {
            NSWindow.allowsAutomaticWindowTabbing = false
            ThinOverlayScroller.installAppWide()
        }

        var body: some Scene {
            Window(Text(verbatim: "White Noise"), id: whitenoise_macApp.mainWindowID) {
                DebugAppWindow(controller: controller)
                    .onAppear { appDelegate.controller = controller }
            }
            .windowToolbarStyle(.unified)
            .windowResizability(.contentMinSize)
            .defaultWindowPlacement { _, context in
                let screen = context.defaultDisplay.visibleRect
                let besideList = screen.minX + DebugPickerView.width + 40
                let width = max(940, min(1_180, screen.maxX - besideList - 20))
                let height = min(780, screen.height - 40)
                return WindowPlacement(
                    // Over the list where there is no room beside it.
                    x: max(screen.minX, min(besideList, screen.maxX - width)), y: screen.midY - height / 2,
                    width: width, height: height)
            }
            .restorationBehavior(.disabled)
            .onChange(of: controller.app?.workspace.activeAccount?.accountRef, initial: true) { _, accountRef in
                ProfileImageLoader.shared.install(runtime: controller.app?.workspace.client, accountRef: accountRef)
            }
            .commands { DebugScreensCommands(controller: controller) }

            Settings {
                DebugSettingsWindow(controller: controller)
            }
            .windowResizability(.contentSize)
            .windowToolbarStyle(.unified(showsTitle: true))

            Window(Text(verbatim: "Media & Files"), id: whitenoise_macApp.mediaLibraryWindowID) {
                DebugMediaLibraryWindow(controller: controller)
            }
            .defaultSize(width: 720, height: 560)
            .windowResizability(.contentMinSize)
            .restorationBehavior(.disabled)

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
            // Beside the app window, and not over other apps.
            .windowLevel(.normal)
            .restorationBehavior(.disabled)
            .commandsRemoved()
        }
    }

    final class DebugScreensDelegate: NSObject, NSApplicationDelegate {
        weak var controller: DebugScreensController?

        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            guard let controller else { return .terminateNow }
            // The designer already answered before the switch. Wait for the new picker to
            // acknowledge it or let the old picker keep the drafts if the handoff fails.
            if controller.versions.switching, controller.board.hasUnsentReplies { return .terminateCancel }
            return controller.annotations.mayQuit() ? .terminateNow : .terminateCancel
        }

        private var openerExit: (any DispatchSourceProcess)?

        func applicationDidFinishLaunching(_ notification: Notification) {
            // The Dock shows two White Noise Dev icons now.
            NSApp.dockTile.badgeLabel = "Debug"
            guard let opener = DebugScreensLauncher.opener else { return }
            // Left open by itself, it would come forward when White Noise Dev is opened from the Dock.
            let exit = DispatchSource.makeProcessSource(identifier: opener, eventMask: .exit, queue: .main)
            exit.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            exit.resume()
            openerExit = exit
            if NSRunningApplication(processIdentifier: opener)?.isTerminated != false { NSApp.terminate(nil) }
        }

        /// `DebugScreensController` quits once the list is closed too.
        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    }

    /// The app's own menu commands, for the app on screen, and the ones that go through the states.
    private struct DebugScreensCommands: Commands {
        let controller: DebugScreensController

        private var workspace: WorkspaceState? { controller.app?.workspace }
        private var locale: Locale { workspace?.preferredLocale ?? .current }

        var body: some Commands {
            CommandGroup(replacing: .appSettings) {
                if let app = controller.app {
                    SettingsCommandButton(
                        isEnabled: app.workspace.showsMessengerChrome && !app.appLock.isLocked, locale: locale,
                        coordinator: app.settings)
                }
            }
            CommandGroup(after: .appSettings) {
                Button(L10n.string("Lock White Noise", locale: locale)) { controller.app?.appLock.lockNow() }
                    .keyboardShortcut("l", modifiers: [.command, .control])
                    .disabled(controller.app?.appLock.canLockManually != true)
            }
            CommandGroup(after: .sidebar) {
                if let app = controller.app {
                    MediaLibraryCommandButton(
                        isEnabled: app.workspace.showsMessengerChrome && !app.appLock.isLocked, locale: locale,
                        coordinator: app.mediaLibrary)
                }
            }
            MessengerCommands(
                locale: locale, endingGroupIDs: controller.app?.session.accountScope?.endingGroupIds ?? [],
                isLocked: controller.app?.appLock.isLocked == true,
                readAloud: controller.app?.session.accountScope?.readAloud)
            CommandGroup(after: .singleWindowList) {
                WindowVisibilityToggle(windowID: DebugPickerView.id)
                Button {
                    controller.toggleAppearance()
                } label: {
                    Text(verbatim: "Switch Light and Dark")
                }
                .keyboardShortcut("t", modifiers: [.control, .option, .command])
                .disabled(controller.locked)
                ForEach(DebugMarkTool.allCases, id: \.self) { tool in
                    Button {
                        controller.annotations.choose(tool)
                    } label: {
                        Text(verbatim: tool.title)
                    }
                    .disabled(!controller.annotations.canDraw || controller.changingVersion)
                }
                Button {
                    controller.annotations.choose(nil, fromShortcut: true)
                } label: {
                    Text(verbatim: "Add Comment")
                }
                .disabled(!controller.annotations.canComment || controller.changingVersion)
                Button {
                    controller.move(-1)
                } label: {
                    Text(verbatim: "Previous Debug State")
                }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(controller.locked)
                Button {
                    controller.move(1)
                } label: {
                    Text(verbatim: "Next Debug State")
                }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(controller.locked)
                Button {
                    controller.startOver()
                } label: {
                    Text(verbatim: "Start Debug State Over")
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(controller.selection == nil || controller.locked)
            }
        }
    }
#endif
