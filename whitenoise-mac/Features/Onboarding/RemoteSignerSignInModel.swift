import Foundation
import MarmotKit
import Observation

/// Drives NIP-46 bunker-link pairing from link entry through explicit permission review,
/// bounded connection (including `https://` `auth_url` challenges), and either new-account
/// onboarding adoption (`beginNip46Onboarding` / `nip46Login`) or existing-account re-pairing
/// (`nip46Register`).
@MainActor
@Observable
final class RemoteSignerSignInModel {
    enum Step: Equatable {
        case enterLink
        case reviewPermissions(Nip46PermissionsFfi)
        case connecting
        case adopting
        case failed(String)
    }

    /// Outcome of adopting a verified `Ready` NIP-46 session.
    enum AdoptionOutcome: Equatable {
        case completed
        case accountUnlinked(AccountItem)
        case failed(String)
    }

    var bunkerLink = "" {
        didSet {
            // Typing and ⌘V replace the rejected value without going through the Paste button.
            if bunkerLink != oldValue, entryError != nil { entryError = nil }
        }
    }
    private(set) var step: Step = .enterLink
    /// The public key in the submitted link, independent of edits while the session is being prepared.
    private(set) var reviewedSignerPublicKey: String?
    private(set) var authChallenge: RemoteSignerAuthChallenge?
    private(set) var hasAcknowledgedAuth = false
    /// Inline error shown on `.enterLink` when MDK refuses the link before pairing starts.
    private(set) var entryError: String?
    /// Whether the last entered bunker URI has already been used for a connection attempt.
    /// Once spent, Back / Cancel / Try Again always return to an empty link field.
    private(set) var linkSpent = false

    @ObservationIgnored private var activeSession: (any Nip46SessionHandle)?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var statusPollTask: Task<Void, Never>?
    /// Monotonic token incremented on every new preparation, connection, cancel, or reset.
    /// Cancelling a Swift `Task` is asynchronous, so suspended `nip46New`, `reviewPermissions`,
    /// `connect`, and status-poll completions compare against their captured generation to fence
    /// out stale results and cancel any discarded session handle.
    @ObservationIgnored private var attemptGeneration: UInt64 = 0
    @ObservationIgnored private let clipboardScrubber: RemoteSignerClipboardScrubber
    @ObservationIgnored private let statusPollIntervalNanoseconds: UInt64

    var draft: BunkerLinkDraft {
        BunkerLinkDraft(bunkerLink)
    }

    var isConnectingOrAdopting: Bool {
        step == .connecting || step == .adopting
    }

    var canEditLink: Bool {
        step == .enterLink
    }

    init(
        clipboardScrubber: RemoteSignerClipboardScrubber? = nil,
        statusPollIntervalNanoseconds: UInt64 = 250_000_000
    ) {
        self.clipboardScrubber = clipboardScrubber ?? RemoteSignerClipboardScrubber()
        self.statusPollIntervalNanoseconds = statusPollIntervalNanoseconds
    }

    /// Reads the clipboard through the scrubber so a pasted bunker link can be removed once spent.
    func pasteFromClipboard() {
        guard canEditLink, let pasted = clipboardScrubber.pasteBunkerLink() else { return }
        entryError = nil
        bunkerLink = pasted
    }

    func clearLink() {
        guard canEditLink else { return }
        entryError = nil
        bunkerLink = ""
        clipboardScrubber.reset()
    }

    /// Starts at permission review directly when the user pasted a `bunker://` link into the
    /// Private Key field (matching Android ONB-027).
    func beginFromPastedLink(
        _ rawLink: String,
        runtimeProvider: @escaping @MainActor () async -> (any MarmotRuntime)?
    ) async {
        reset()
        bunkerLink = BunkerLinkDraft.singleLine(rawLink).trimmingCharacters(in: .whitespacesAndNewlines)
        await preparePermissionReview(runtimeProvider: runtimeProvider)
    }

    /// Creates an offline NIP-46 session via `nip46New` and reads `reviewPermissions()`
    /// without starting any network connection.
    func preparePermissionReview(
        runtimeProvider: @escaping @MainActor () async -> (any MarmotRuntime)?
    ) async {
        guard step == .enterLink else { return }
        entryError = nil
        guard let uri = draft.validURI else { return }
        attemptGeneration &+= 1
        let generation = attemptGeneration
        clipboardScrubber.trackSubmittedLinkIfMatchingClipboard(uri)

        // Sign In can start preparation before the link editor appears. A late error belongs
        // only to the submitted link, never to a replacement typed while we were checking it.
        guard let runtime = await runtimeProvider() else {
            guard !Task.isCancelled, attemptGeneration == generation, draft.validURI == uri else { return }
            entryError = L10n.string("Couldn’t start White Noise right now. Try again.")
            return
        }
        guard !Task.isCancelled, attemptGeneration == generation else { return }

        let configJSON: String
        do {
            configJSON = try Nip46SessionConfig(bunkerURI: uri).encodedJSON()
        } catch {
            guard !Task.isCancelled, attemptGeneration == generation, draft.validURI == uri else { return }
            entryError = RemoteSignerErrorCopy.message(for: error, context: .linkEntry)
            return
        }

        do {
            let session = try await FFIExecutor.run {
                try runtime.nip46New(configJson: configJSON)
            }
            guard !Task.isCancelled, attemptGeneration == generation else {
                session.cancel()
                return
            }
            let permissions = try await FFIExecutor.run {
                session.reviewPermissions()
            }
            guard !Task.isCancelled, attemptGeneration == generation else {
                session.cancel()
                return
            }
            cancelActiveSessionOnly()
            activeSession = session
            linkSpent = false
            authChallenge = nil
            hasAcknowledgedAuth = false
            reviewedSignerPublicKey = URLComponents(string: uri)?.host
            step = .reviewPermissions(permissions)
        } catch {
            guard !Task.isCancelled, attemptGeneration == generation, draft.validURI == uri else { return }
            entryError = RemoteSignerErrorCopy.message(for: error, context: .linkEntry)
        }
    }

    /// Approves the exact reviewed permission snapshot, pairs via bounded `connect()`,
    /// and invokes `adopt` once verified.
    func approveAndConnect(
        errorContext: RemoteSignerErrorCopy.Context = .signIn,
        adopt: @escaping @MainActor (any Nip46SessionHandle) async -> AdoptionOutcome,
        onAccountUnlinked: (@MainActor (AccountItem) -> Void)? = nil,
        onCompleted: (@MainActor () -> Void)? = nil
    ) {
        guard case .reviewPermissions(let reviewed) = step,
            let session = activeSession
        else { return }

        attemptGeneration &+= 1
        let generation = attemptGeneration
        // Mark the link spent and scrub it from both memory and the clipboard as soon as pairing
        // starts so a subsequent cancellation, timeout, or signer rejection never leaves the
        // credential on the pasteboard.
        linkSpent = true
        reviewedSignerPublicKey = nil
        bunkerLink = ""
        clipboardScrubber.scrubIfUnchanged()
        entryError = nil
        authChallenge = nil
        hasAcknowledgedAuth = false
        step = .connecting

        startStatusPolling(for: session, generation: generation)

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await session.approvePermissions(version: reviewed.version, grants: reviewed.grants)
                guard !Task.isCancelled, self.attemptGeneration == generation else {
                    session.cancel()
                    return
                }
                _ = try await session.connect()
                guard !Task.isCancelled, self.attemptGeneration == generation else {
                    session.cancel()
                    return
                }

                self.stopStatusPolling()
                self.authChallenge = nil
                self.hasAcknowledgedAuth = false
                self.step = .adopting

                let outcome = await adopt(session)
                guard !Task.isCancelled, self.attemptGeneration == generation else { return }
                self.activeTask = nil
                switch outcome {
                case .completed:
                    self.activeSession = nil
                    self.step = .enterLink
                    onCompleted?()
                case .accountUnlinked(let account):
                    self.cancelActiveSessionOnly()
                    let error = MarmotKitError.AccountUnlinked(accountRef: account.accountRef)
                    self.step = .failed(RemoteSignerErrorCopy.message(for: error, context: errorContext))
                    onAccountUnlinked?(account)
                case .failed(let message):
                    self.cancelActiveSessionOnly()
                    self.step = .failed(message)
                }
            } catch is CancellationError {
                guard self.attemptGeneration == generation else { return }
                self.finishCancelledAttempt()
            } catch Nip46ErrorFfi.Cancelled {
                guard self.attemptGeneration == generation else { return }
                self.finishCancelledAttempt()
            } catch {
                guard !Task.isCancelled, self.attemptGeneration == generation else { return }
                self.stopStatusPolling()
                self.authChallenge = nil
                self.hasAcknowledgedAuth = false
                self.cancelActiveSessionOnly()
                self.activeTask = nil
                self.step = .failed(RemoteSignerErrorCopy.message(for: error, context: errorContext))
            }
        }
    }

    /// Acknowledges the active `auth_url` challenge after the user finishes in the browser.
    func acknowledgeAuthChallenge() {
        guard let session = activeSession,
            let challenge = authChallenge
        else { return }
        do {
            try session.completeAuth(requestId: challenge.requestId)
            hasAcknowledgedAuth = true
        } catch {
            // Stale challenge id: status polling will refresh or connect() will settle.
        }
    }

    /// Steps back one screen within the remote-signer flow.
    /// Returns `true` if handled internally, or `false` if the caller should leave the remote-signer pane.
    func stepBack() -> Bool {
        switch step {
        case .enterLink:
            reset()
            return false
        case .reviewPermissions:
            // Back before approval preserves the unspent link in the field.
            cancelActiveSessionOnly()
            entryError = nil
            step = .enterLink
            return true
        case .connecting:
            cancelInFlightConnection()
            return true
        case .adopting:
            // Admitted adoption is runtime-owned; wait for it to finish.
            return true
        case .failed:
            startOver()
            return true
        }
    }

    /// Cancels an active `connect()` call and returns to link entry with an empty field.
    func cancelInFlightConnection() {
        guard step == .connecting else { return }
        attemptGeneration &+= 1
        stopStatusPolling()
        activeTask?.cancel()
        activeTask = nil
        cancelActiveSessionOnly()
        clipboardScrubber.scrubIfUnchanged()
        authChallenge = nil
        hasAcknowledgedAuth = false
        bunkerLink = ""
        entryError = nil
        step = .enterLink
    }

    /// Returns to an empty link-entry screen after a failure.
    func startOver() {
        attemptGeneration &+= 1
        stopStatusPolling()
        activeTask?.cancel()
        activeTask = nil
        cancelActiveSessionOnly()
        if linkSpent {
            clipboardScrubber.scrubIfUnchanged()
        }
        authChallenge = nil
        hasAcknowledgedAuth = false
        bunkerLink = ""
        entryError = nil
        linkSpent = false
        step = .enterLink
    }

    /// Tears down any in-flight work and scrubs all link state.
    func reset() {
        attemptGeneration &+= 1
        stopStatusPolling()
        activeTask?.cancel()
        activeTask = nil
        cancelActiveSessionOnly()
        if linkSpent {
            clipboardScrubber.scrubIfUnchanged()
        }
        bunkerLink = ""
        entryError = nil
        authChallenge = nil
        hasAcknowledgedAuth = false
        linkSpent = false
        clipboardScrubber.reset()
        step = .enterLink
    }

    /// Re-pairs an existing account: registers the pairing directly when unbound, or resumes and
    /// calls `nip46Replace` if MDK reports `.AccountBound`.
    func approveAndReconnect(
        accountRef: String,
        runtime: any MarmotRuntime,
        onCompleted: @escaping @MainActor () -> Void
    ) {
        approveAndConnect(
            errorContext: .reconnect,
            adopt: { session in
                do {
                    do {
                        try await runtime.nip46Register(accountRef: accountRef, session: session)
                    } catch MarmotKitError.Nip46(reason: .AccountBound) {
                        let existingSession = try await runtime.nip46Resume(accountRef: accountRef)
                        try await runtime.nip46Replace(current: existingSession, replacement: session)
                    }
                    return .completed
                } catch {
                    return .failed(RemoteSignerErrorCopy.message(for: error, context: .reconnect))
                }
            },
            onCompleted: onCompleted
        )
    }

    private func finishCancelledAttempt() {
        stopStatusPolling()
        activeTask = nil
        cancelActiveSessionOnly()
        authChallenge = nil
        hasAcknowledgedAuth = false
        bunkerLink = ""
        entryError = nil
        step = .enterLink
    }

    private func cancelActiveSessionOnly() {
        reviewedSignerPublicKey = nil
        let session = activeSession
        activeSession = nil
        session?.cancel()
    }

    private func startStatusPolling(for session: any Nip46SessionHandle, generation: UInt64) {
        stopStatusPolling()
        let interval = statusPollIntervalNanoseconds
        statusPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.attemptGeneration == generation else { return }
                let status = session.status()
                if let challenge = RemoteSignerAuthChallenge(status: status) {
                    if self.authChallenge?.requestId != challenge.requestId {
                        self.authChallenge = challenge
                        self.hasAcknowledgedAuth = false
                    }
                } else if status.state != .approval {
                    self.authChallenge = nil
                }
                if status.state == .ready || status.state == .cancelled || status.state == .loggedOut {
                    return
                }
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    return
                }
            }
        }
    }

    private func stopStatusPolling() {
        statusPollTask?.cancel()
        statusPollTask = nil
    }
}
