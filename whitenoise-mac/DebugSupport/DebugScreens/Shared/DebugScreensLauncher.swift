// coverage:ignore-file
//
//  DebugScreensLauncher.swift
//
//  Where a Debug build starts, and Window → Debug Screens in White Noise Dev. Debug Screens is a second
//  copy of the app in a process of its own, so nothing pressed in it can reach White Noise Dev's
//  windows, files, preferences or keychain.
//

#if DEBUG
    import AppKit
    import SwiftUI

    @main
    enum DebugLaunch {
        #if DEBUG_SCREENS_MIX
            static let isMix = true
        #endif

        static func main() {
            #if DEBUG_SCREENS_MIX
                // A cached build opened from Finder must never bootstrap the development workspace.
                guard AppLaunchConfiguration.isDebugScreens, DebugHandoff.incoming() != nil else { return }
                DebugScreensApp.main()
            #else
                if AppLaunchConfiguration.isDebugScreens {
                    DebugScreensApp.main()
                } else {
                    whitenoise_macApp.main()
                }
            #endif
        }
    }

    struct DebugScreensLauncherCommands: Commands {
        var body: some Commands {
            CommandGroup(after: .singleWindowList) {
                Button {
                    DebugScreensLauncher.open()
                } label: {
                    Text(verbatim: "Debug Screens")
                }
                .disabled(!DebugScreensLauncher.isAvailable)
            }
        }
    }

    enum DebugScreensLauncher {
        /// Starts Debug Screens. White Noise Dev adds `=` and its process id.
        nonisolated static let argument = "--debug-screens"

        private static var debugScreens: NSRunningApplication?
        private static var isOpening = false

        /// macOS drops the arguments a sandboxed app passes on, which would start a second White Noise Dev
        /// on the same data.
        static var isAvailable: Bool {
            ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil
        }

        /// Opens Debug Screens, or brings it forward when it already is.
        static func open() {
            guard isAvailable, !isOpening else { return }
            if let debugScreens = DebugHandoff.runningMix(for: getpid()) ?? debugScreens, !debugScreens.isTerminated {
                NSApp.yieldActivation(to: debugScreens)
                debugScreens.activate(from: .current)
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.addsToRecentItems = false
            configuration.arguments = [
                "-ApplePersistenceIgnoreState", "YES", "\(argument)=\(ProcessInfo.processInfo.processIdentifier)",
            ]
            isOpening = true
            Task {
                defer { isOpening = false }
                debugScreens = try? await NSWorkspace.shared.openApplication(
                    at: Bundle.main.bundleURL, configuration: configuration)
            }
        }

        /// The White Noise Dev that opened this Debug Screens. None when Xcode or a terminal did.
        static var opener: pid_t? {
            ProcessInfo.processInfo.arguments.lazy
                .filter { $0.hasPrefix("\(argument)=") }
                .compactMap { pid_t($0.dropFirst(argument.count + 1)) }
                .first
        }
    }
#endif
