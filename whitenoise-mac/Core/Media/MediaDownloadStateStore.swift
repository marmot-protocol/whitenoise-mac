import Foundation
import Observation

@MainActor
@Observable
final class MediaDownloadStateStore {
    private(set) var state: MediaDownloadState = .idle
    @ObservationIgnored private var settledWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    var shouldStartAutomaticDownload: Bool {
        if case .idle = state {
            return true
        }
        return false
    }

    func update(_ newState: MediaDownloadState) {
        guard state != newState else { return }
        state = newState
        if case .loading = newState { return }
        resumeSettledWaiters()
    }

    /// Suspends while this attachment is `.loading` until it settles to `.loaded`, `.failed`, or
    /// `.idle`, or until the caller's task is cancelled.
    func waitUntilSettled() async {
        guard case .loading = state, !Task.isCancelled else { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard case .loading = self.state, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                self.settledWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.settledWaiters.removeValue(forKey: waiterID)?.resume()
            }
        }
    }

    private func resumeSettledWaiters() {
        let waiters = settledWaiters.values
        settledWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}
