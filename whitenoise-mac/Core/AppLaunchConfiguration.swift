import Foundation

struct AppLaunchConfiguration {
    let uiFixtureName: String?
    /// XCTest launched this process to host the unit tests. The tests build their own workspaces on
    /// fake runtimes, so the host's own must never start: it would open the flavor's real Marmot
    /// root and keychain items and connect to relays for the whole run.
    let isUnitTestHost: Bool

    /// Keep the development unit-test host in the background. Interactive fixtures need their windows.
    var isBackgroundTestHost: Bool {
        isUnitTestHost && !isUIFixture && AppFlavor.current == .development
    }

    /// A DEBUG launch on an in-memory fixture runtime (`-uiFixture`), which the shell keeps off
    /// the network and away from system prompts.
    var isUIFixture: Bool {
        #if DEBUG
            uiFixtureName != nil
        #else
            false
        #endif
    }

    #if DEBUG
        /// This process is Debug Screens: a second copy of the app that White Noise Dev opens, with
        /// made-up data only (`DebugSupport/DebugScreens`).
        nonisolated static let isDebugScreens = ProcessInfo.processInfo.arguments.contains {
            $0.hasPrefix(DebugScreensLauncher.argument)
        }

        /// XCTest is only linked into the host process when the host is running tests, and
        /// Swift Testing runs inside that same host here. Debug Screens counts too: like the tests, it
        /// must keep out of the app's own files, preferences and keychain.
        nonisolated static var isRunningUnderTest: Bool {
            isDebugScreens || NSClassFromString("XCTestCase") != nil
                || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        }
    #else
        nonisolated static let isRunningUnderTest = false
    #endif

    static var current: AppLaunchConfiguration {
        AppLaunchConfiguration(
            uiFixtureName: fixtureName(
                arguments: ProcessInfo.processInfo.arguments,
                environment: ProcessInfo.processInfo.environment
            ),
            isUnitTestHost: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        )
    }

    func makeWorkspace() -> WorkspaceState {
        #if DEBUG
            if let uiFixtureName {
                let workspace = WorkspaceState.uiFixture(named: uiFixtureName)
                AppLanguage.setDefaults(workspace.preferences.defaults)
                return workspace
            }
        #endif

        let workspace = WorkspaceState()
        AppLanguage.setDefaults(workspace.preferences.defaults)
        return workspace
    }

    private static func fixtureName(arguments: [String], environment: [String: String]) -> String? {
        if let explicit = environment["WHITE_NOISE_UI_FIXTURE"]?.nilIfBlank {
            return explicit
        }

        if let index = arguments.firstIndex(of: "-uiFixture") {
            let valueIndex = arguments.index(after: index)
            if valueIndex < arguments.endIndex {
                return arguments[valueIndex].nilIfBlank
            }
        }

        let prefix = "--ui-fixture="
        return
            arguments
            .first { $0.hasPrefix(prefix) }
            .flatMap { String($0.dropFirst(prefix.count)).nilIfBlank }
    }
}
