import Foundation
import MarmotKit
import Observation

enum QuarantinedGroupsError: Equatable {
    case unavailable(String)

    var message: String {
        switch self {
        case .unavailable(let message): message
        }
    }
}

@MainActor
@Observable
final class QuarantinedGroupsViewModel {
    private(set) var groups: [AppQuarantinedGroupFfi] = []
    private(set) var hasReadGroups = false
    private(set) var isLoading = false
    private(set) var retryingGroupIDs: Set<String> = []
    /// The last failed read of the list.
    private(set) var error: QuarantinedGroupsError?
    /// The last recovery that failed, apart from read failures: reading the list again does not
    /// retry a group, so it neither answers nor clears this.
    private(set) var recoveryError: QuarantinedGroupsError?
    /// The group `recoveryError` is about: a successful list read also clears it once the group leaves quarantine.
    @ObservationIgnored private var recoveryErrorGroupID: String?

    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?

    init(accountRef: String, runtime: (any MarmotRuntime)?) {
        self.accountRef = accountRef
        self.runtime = runtime
    }

    func load() async {
        guard let runtime, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        await readGroups(from: runtime)
    }

    func retry(_ groupID: String) async {
        guard let runtime, !retryingGroupIDs.contains(groupID) else { return }
        retryingGroupIDs.insert(groupID)
        defer { retryingGroupIDs.remove(groupID) }
        if recoveryErrorGroupID == groupID {
            recoveryError = nil
            recoveryErrorGroupID = nil
        }
        let recovered: Bool
        do {
            recovered = try await runtime.retryHydrateQuarantinedGroup(
                accountRef: accountRef,
                groupIdHex: groupID
            )
        } catch is CancellationError {
            return
        } catch {
            recoveryError = .unavailable(UserFacingError.message(for: error))
            recoveryErrorGroupID = groupID
            return
        }
        guard !Task.isCancelled else { return }
        if recovered {
            groups.removeAll { $0.groupIdHex == groupID }
            return
        }
        // Still quarantined: the list is read again, and that read fails or succeeds as a read.
        await readGroups(from: runtime)
    }

    private func readGroups(from runtime: any MarmotRuntime) async {
        do {
            var shown: [AppQuarantinedGroupFfi]
            var loaded: [AppQuarantinedGroupFfi]
            // A list that was read while a group was recovered may still name it, so it is read again.
            repeat {
                shown = groups
                loaded = try await FFIExecutor.runToEnd { [accountRef] in
                    try await runtime.quarantinedGroups(accountRef: accountRef)
                }
            } while groups != shown
            applyLoadedGroups(loaded)
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    private func applyLoadedGroups(_ loaded: [AppQuarantinedGroupFfi]) {
        groups = loaded
        hasReadGroups = true
        error = nil
        if let recoveryErrorGroupID, !loaded.contains(where: { $0.groupIdHex == recoveryErrorGroupID }) {
            recoveryError = nil
            self.recoveryErrorGroupID = nil
        }
    }

    static func preview() -> QuarantinedGroupsViewModel {
        let model = QuarantinedGroupsViewModel(accountRef: "preview", runtime: nil)
        model.applyLoadedGroups([])
        return model
    }

    #if DEBUG
        static func preview(groups: [AppQuarantinedGroupFfi]) -> QuarantinedGroupsViewModel {
            let model = QuarantinedGroupsViewModel(accountRef: "preview", runtime: nil)
            model.applyLoadedGroups(groups)
            return model
        }
    #endif
}
