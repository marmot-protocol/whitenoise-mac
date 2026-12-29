import Foundation

/// Decides whether launch may open the Marmot runtime before the user signs in.
///
/// Opening a runtime fixes MarmotKit's network policy for the rest of the process: the saved
/// one, else the `WN_SOCKS5_*` environment, else direct. A root that holds nothing but MDK's
/// lock file has no accounts and no saved network choice, so launch shows onboarding without a
/// runtime and opens one only when the user signs in or signs up. Until then the app makes no
/// network request at all.
nonisolated struct RuntimeLaunchGate: Sendable {
    /// Whether the Marmot root holds anything MDK wrote, such as accounts or a saved network
    /// policy.
    let rootHoldsData: @Sendable () -> Bool

    /// MDK's root lease file, which stays after a deletion.
    static let runtimeLockName = ".marmot-runtime.lock"

    /// Reads the root production runtimes open, without creating it. Under a test run every
    /// workspace sits on a fake runtime the test means to open, so the flavor's real root is
    /// never read; tests of the deferral inject their own gate.
    static let production = RuntimeLaunchGate {
        guard !AppLaunchConfiguration.isRunningUnderTest else { return true }
        guard let path = MarmotStorageRoot.existingRootPath() else { return false }
        return holdsData(contentsOf: URL(fileURLWithPath: path, isDirectory: true))
    }

    static func holdsData(contentsOf root: URL, fileManager: FileManager = .default) -> Bool {
        do {
            return holdsData(entryNames: try fileManager.contentsOfDirectory(atPath: root.path))
        } catch let error as NSError where isNotFoundError(error) {
            return false
        } catch {
            // An unreadable root is not known to be empty; opening it reports the problem.
            return true
        }
    }

    /// What Finder leaves in a folder someone opened; it says nothing about accounts or a saved
    /// setting.
    static let finderMetadataName = ".DS_Store"

    static func holdsData(entryNames: [String]) -> Bool {
        entryNames.contains { $0 != runtimeLockName && $0 != finderMetadataName }
    }

    static func isNotFoundError(_ error: NSError) -> Bool {
        (error.domain == NSCocoaErrorDomain
            && (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError))
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
    }
}
