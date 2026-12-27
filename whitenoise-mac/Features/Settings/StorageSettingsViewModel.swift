import Foundation
import MarmotKit
import Observation

enum StorageSettingsError: Equatable {
    case unavailable(String)

    var message: String {
        switch self {
        case .unavailable(let message): message
        }
    }
}

@MainActor
@Observable
final class StorageSettingsViewModel {
    private(set) var policy: AttachmentDownloadPolicyFfi?
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var error: StorageSettingsError?

    /// Whether a limit was saved since the running read began: what the read brings is older then.
    @ObservationIgnored private var hasSavedDuringRead = false
    @ObservationIgnored private let accountRef: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private let attachmentPolicyController: AttachmentPolicyController?

    init(
        accountRef: String,
        runtime: (any MarmotRuntime)?,
        attachmentPolicyController: AttachmentPolicyController?
    ) {
        self.accountRef = accountRef
        self.runtime = runtime
        self.attachmentPolicyController = attachmentPolicyController
    }

    func load() async {
        guard let runtime, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        hasSavedDuringRead = false
        do {
            let loaded = try await FFIExecutor.runToEnd { [accountRef] in
                try await runtime.attachmentDownloadPolicy(accountRef: accountRef)
            }
            if !hasSavedDuringRead {
                policy = loaded
            }
            error = nil
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    func saveLimits(retainedBytes: UInt64, diskReserve: UInt64, transferLimit: UInt64) async {
        guard let runtime, var updated = policy, !isSaving else { return }
        updated.retainedBytes = retainedBytes
        updated.diskReserve = diskReserve
        updated.transferLimit = transferLimit
        isSaving = true
        defer { isSaving = false }
        do {
            try await runtime.setAttachmentDownloadPolicy(accountRef: accountRef, policy: updated)
            guard !Task.isCancelled else { return }
            policy = updated
            hasSavedDuringRead = true
            error = nil
            await attachmentPolicyController?.refreshForCurrentConnectivity()
        } catch is CancellationError {
            return
        } catch {
            self.error = .unavailable(UserFacingError.message(for: error))
        }
    }

    static func preview() -> StorageSettingsViewModel {
        StorageSettingsViewModel(accountRef: "preview", runtime: nil, attachmentPolicyController: nil)
    }

    #if DEBUG
        static func preview(
            policy: AttachmentDownloadPolicyFfi?,
            error: StorageSettingsError? = nil
        ) -> StorageSettingsViewModel {
            let model = StorageSettingsViewModel(accountRef: "preview", runtime: nil, attachmentPolicyController: nil)
            model.policy = policy
            model.error = error
            return model
        }
    #endif
}
