import Foundation
import MarmotKit
import Observation

/// One answer or control this account sent to an agent (kind 1202).
nonisolated struct AgentSentRequest: Hashable, Sendable {
    /// The kind-1202 event id, which an item version's `settles` names once it shows the effect.
    let idHex: String
    let groupIdHex: String
    /// The first event of the item it acts on; nil for a control that names none.
    let targetEventIdHex: String?
    let agentAccountIdHex: String
    /// The plain rendering, as sent: "Allow once", "Stop".
    let label: String
    let sentAt: Date
}

/// The answers and controls this account sends to agents, and who sent the ones others pressed.
///
/// A press is a request: it changes nothing by itself, and stays pending until a later version of
/// some item lists its event id in `settles` (marmot-agents' `answers-and-controls.md`). This
/// ledger keeps the sends; whether one is settled is read from the chat's items
/// (`AgentTranscript`). It also notes the sender of every kind-1202 event that arrives live, so a
/// settled answer can say who gave it. MDK keeps no row for kind 1202, so an answer given while
/// this app was closed can only say it was answered.
///
/// Owned by `AccountScope`: an account switch discards it. Held in memory only; nothing here is
/// ever logged.
@MainActor
@Observable
final class AgentRequestLedger {
    private struct TrackedSecretSend: Equatable {
        let messageIdHex: String
        let groupIdHex: String
        let clientToken: String
        let pressKey: String
        let targetKey: String?
    }

    /// Sends by event id.
    private(set) var sent: [String: AgentSentRequest] = [:]
    /// Why the last send in a group failed, until the next send there.
    private(set) var failures: [String: String] = [:]
    /// Presses in flight, by the key `pressKey` makes, so a second click is dropped.
    private(set) var inFlight: Set<String> = []
    /// Items with an answer on its way, by `targetKey`: every other choice for them waits, so a
    /// second tap never sends a conflicting answer.
    private(set) var inFlightTargets: Set<String> = []
    /// Secret answers admitted by MDK that have not yet settled past `.queued`/`.engineOwned`,
    /// keyed by lowercased `messageIdHex`. Tracked so delayed `.refusedNewMembers` retracts the
    /// pending entry and surfaces the terminal-fallback message instead of stranding the row.
    private var trackedSecretSends: [String: TrackedSecretSend] = [:]
    /// A press whose send failed and whose admission MDK could not confirm either way, by its item
    /// (`targetKey`, or `pressKey` for an untargeted control). Pressing it again reuses its client
    /// token: MDK answers a token it already admitted with that event and sends nothing, so the
    /// control never goes out twice. Every other choice for the item waits until MDK settles it.
    private var unconfirmed: [String: (pressKey: String, clientToken: String)] = [:]
    /// The sender of each kind-1202 event seen arrive, by event id (others' presses included).
    @ObservationIgnored private(set) var observedSenders: [String: String] = [:]
    /// Bumped when `observedSenders` changes, so rows that name who answered re-render.
    private(set) var observedRevision = 0

    @ObservationIgnored let accountRef: String
    @ObservationIgnored let accountIdHex: String
    @ObservationIgnored private let runtime: (any MarmotRuntime)?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var activeSendTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var secretStatusTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var isStopped = false
    @ObservationIgnored private let makeClientToken: () -> String
    @ObservationIgnored private let statusPollSleep: @Sendable (Duration) async throws -> Void

    private static let observedLimit = 512
    private static let secretStatusPollSchedule: [Duration] = [
        .milliseconds(50),
        .milliseconds(100),
        .milliseconds(250),
        .milliseconds(500),
        .seconds(1),
        .seconds(2),
    ]
    private static let secretStatusTransientErrorBackoff: [Duration] = [
        .milliseconds(250),
        .seconds(1),
        .seconds(2),
    ]
    private static let secretStatusSteadyPollDelay: Duration = .seconds(5)
    private static let maxConsecutiveStatusErrors = 3

    private static var secretAudienceFailureMessage: String {
        L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal.")
    }

    private static var secretSendRejectedMessage: String {
        L10n.string("The group changed while this was waiting to send. Check the chat, then try again.")
    }

    init(
        accountRef: String,
        accountIdHex: String,
        runtime: (any MarmotRuntime)?,
        makeClientToken: @escaping () -> String = { UUID().uuidString.lowercased() },
        statusPollSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.accountRef = accountRef
        self.accountIdHex = accountIdHex.lowercased()
        self.runtime = runtime
        self.makeClientToken = makeClientToken
        self.statusPollSleep = statusPollSleep
    }

    isolated deinit {
        eventsTask?.cancel()
        for task in activeSendTasks.values { task.cancel() }
        for task in secretStatusTasks.values { task.cancel() }
    }

    func start() {
        isStopped = false
        guard eventsTask == nil, let runtime else { return }
        let subscription = runtime.subscribeEvents()
        eventsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let event = try? await runtime.nextEvent(subscription: subscription) else { return }
                self?.observe(event)
            }
        }
    }

    func stop() {
        isStopped = true
        eventsTask?.cancel()
        eventsTask = nil
        for task in activeSendTasks.values { task.cancel() }
        activeSendTasks.removeAll()
        for task in secretStatusTasks.values { task.cancel() }
        secretStatusTasks.removeAll()
        trackedSecretSends.removeAll()
    }

    /// Starts sending `request` in a ledger-owned task so `stop()` cancels in-flight sends on
    /// account switch or sign-out while preserving pending sends across conversation switches.
    func submit(_ request: AgentRequest, groupIdHex: String, now: Date = Date()) {
        guard !isStopped else { return }
        let taskId = UUID()
        let task = Task { [weak self] in
            defer { self?.activeSendTasks[taskId] = nil }
            await self?.send(request, groupIdHex: groupIdHex, now: now)
        }
        activeSendTasks[taskId] = task
    }

    func observe(_ event: MarmotEventFfi) {
        guard !isStopped else { return }
        switch event {
        case .messageReceived(let received):
            guard received.accountIdHex.lowercased() == accountIdHex else { return }
            let id = received.message.messageIdHex.lowercased()
            if received.message.kind == AgentItem.requestKind {
                if observedSenders[id] == nil {
                    if observedSenders.count >= Self.observedLimit {
                        observedSenders.removeAll(keepingCapacity: true)
                    }
                    observedSenders[id] = received.message.sender.lowercased()
                    observedRevision &+= 1
                }
                if trackedSecretSends[id] != nil {
                    stopTrackingSecretSend(idHex: id)
                }
            } else {
                reconcileTrackedSecretSends(inGroup: received.message.groupIdHex)
            }
        case .groupStateUpdated(let eventAccountIdHex, _, let groupIdHex):
            guard eventAccountIdHex.lowercased() == accountIdHex else { return }
            reconcileTrackedSecretSends(inGroup: groupIdHex)
        case .groupEvent(let eventAccountIdHex, _, let groupIdHex, let groupEvent):
            guard eventAccountIdHex.lowercased() == accountIdHex else { return }
            switch groupEvent {
            case .queuedIntentRefused, .groupStateChanged, .epochChanged, .localGroupCopyTerminated,
                .groupUnrecoverable, .appMessageInvalidated:
                reconcileTrackedSecretSends(inGroup: groupIdHex)
            default:
                break
            }
        case .projectionUpdated(let update):
            guard update.accountIdHex.lowercased() == accountIdHex else { return }
            reconcileTrackedSecretSends(inGroup: update.update.groupIdHex)
        default:
            break
        }
    }

    /// Who sent the request `idHex`: this account for its own sends, else the sender seen arrive.
    func sender(ofRequest idHex: String) -> String? {
        let id = idHex.lowercased()
        if sent[id] != nil { return accountIdHex }
        return observedSenders[id]
    }

    /// This account's sends in `groupIdHex` that act on `targetEventIdHex`, oldest first.
    func sends(groupIdHex: String, targetEventIdHex: String?) -> [AgentSentRequest] {
        sent.values
            .filter { $0.groupIdHex == groupIdHex && $0.targetEventIdHex == targetEventIdHex }
            .sorted { $0.sentAt < $1.sentAt }
    }

    /// One press per agent, item and details: the same untargeted control (a setting, a new
    /// session) sent to two agents in one chat is two presses.
    static func pressKey(groupIdHex: String, request: AgentRequest) -> String {
        "\(groupIdHex)|\(request.agentAccountIdHex.lowercased())|\(request.targetEventIdHex ?? "")|\(request.detailsJSON)"
    }

    static func targetKey(groupIdHex: String, request: AgentRequest) -> String? {
        request.targetEventIdHex.map { "\(groupIdHex)|\($0.lowercased())" }
    }

    /// Whether this press, or any answer to the same item, is on its way, queued in MDK pending
    /// audience-checked encryption, or another answer to it may have gone out unconfirmed.
    func isInFlight(groupIdHex: String, request: AgentRequest) -> Bool {
        let key = Self.pressKey(groupIdHex: groupIdHex, request: request)
        if inFlight.contains(key) { return true }
        guard let target = Self.targetKey(groupIdHex: groupIdHex, request: request) else {
            return trackedSecretSends.values.contains { $0.pressKey == key }
        }
        if inFlightTargets.contains(target) { return true }
        if trackedSecretSends.values.contains(where: { $0.targetKey == target }) { return true }
        return unconfirmed[target].map { $0.pressKey != key } ?? false
    }

    /// Sends `request` to `groupIdHex` as kind 1202, crash-safely under a fresh client token.
    /// Secret answers (`containsSecret == true`) additionally verify the live direct-chat roster
    /// before admission and restrict MDK encryption to `[self, askingAgent]` via
    /// `sendCustomEventToMembersWithClientToken`.
    /// Returns the sent request, or nil when it failed (the reason is in `failures`).
    @discardableResult
    func send(_ request: AgentRequest, groupIdHex: String, now: Date = Date()) async -> AgentSentRequest? {
        guard !isStopped, let runtime else { return nil }
        guard !isInFlight(groupIdHex: groupIdHex, request: request) else { return nil }
        let key = Self.pressKey(groupIdHex: groupIdHex, request: request)
        let target = Self.targetKey(groupIdHex: groupIdHex, request: request)
        inFlight.insert(key)
        if let target { inFlightTargets.insert(target) }
        failures[groupIdHex] = nil
        defer {
            inFlight.remove(key)
            if let target { inFlightTargets.remove(target) }
        }
        let allowedMembers: [String]?
        if request.containsSecret {
            guard
                let members = Self.secretAllowedMembers(
                    selfAccountIdHex: accountIdHex,
                    agentAccountIdHex: request.agentAccountIdHex
                )
            else {
                failures[groupIdHex] = Self.secretAudienceFailureMessage
                return nil
            }
            do {
                let details = try await runtime.groupDetails(accountRef: accountRef, groupIdHex: groupIdHex)
                guard !Task.isCancelled, !isStopped else { return nil }
                guard
                    Self.canSendSecret(
                        in: details,
                        selfAccountIdHex: accountIdHex,
                        agentAccountIdHex: request.agentAccountIdHex
                    )
                else {
                    failures[groupIdHex] = Self.secretAudienceFailureMessage
                    return nil
                }
            } catch is CancellationError {
                return nil
            } catch {
                guard !Task.isCancelled, !isStopped else { return nil }
                failures[groupIdHex] = Self.secretAudienceFailureMessage
                return nil
            }
            allowedMembers = members
        } else {
            allowedMembers = nil
        }
        let slot = target ?? key
        if let previous = unconfirmed[slot],
            case .refusedNewMembers = Self.admission(runtime, accountRef, groupIdHex, previous.clientToken)
        {
            unconfirmed[slot] = nil
        }
        let clientToken = unconfirmed[slot]?.clientToken ?? makeClientToken()
        let messageIdHex: String
        do {
            if let allowedMembers {
                messageIdHex = try await runtime.sendCustomEventToMembersWithClientToken(
                    accountRef: accountRef,
                    groupIdHex: groupIdHex,
                    kind: AgentItem.requestKind,
                    tags: request.tags,
                    content: request.content,
                    members: allowedMembers,
                    clientToken: clientToken
                ).messageIdHex
            } else {
                messageIdHex = try await runtime.sendCustomEventWithClientToken(
                    accountRef: accountRef,
                    groupIdHex: groupIdHex,
                    kind: AgentItem.requestKind,
                    tags: request.tags,
                    content: request.content,
                    clientToken: clientToken
                ).messageIdHex
            }
        } catch {
            guard !isStopped else { return nil }
            // An interrupted await can race MDK's durable admission. Ask by the same token, so a
            // press that went out stays pending instead of being sent again as a second control.
            let admission = Self.admission(runtime, accountRef, groupIdHex, clientToken)
            switch admission {
            case .admitted(let admitted):
                messageIdHex = admitted
            case .refusedNewMembers:
                unconfirmed[slot] = nil
                if !(error is CancellationError) {
                    failures[groupIdHex] = Self.secretAudienceFailureMessage
                }
                return nil
            case .notAdmitted:
                unconfirmed[slot] = nil
                if !(error is CancellationError) {
                    failures[groupIdHex] = UserFacingError.message(for: error)
                }
                return nil
            case .unknown:
                unconfirmed[slot] = (key, clientToken)
                if !(error is CancellationError) {
                    failures[groupIdHex] = UserFacingError.message(for: error)
                }
                return nil
            }
        }
        guard !isStopped else { return nil }
        unconfirmed[slot] = nil
        let normalizedId = messageIdHex.lowercased()
        let sentRequest = AgentSentRequest(
            idHex: normalizedId,
            groupIdHex: groupIdHex,
            targetEventIdHex: request.targetEventIdHex,
            agentAccountIdHex: request.agentAccountIdHex,
            label: request.content,
            sentAt: now
        )
        if allowedMembers != nil {
            switch Self.readSecretSendStatus(
                runtime,
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                clientToken: clientToken
            ) {
            case .refusedNewMembers:
                failures[groupIdHex] = Self.secretAudienceFailureMessage
                return nil
            case .rejected:
                failures[groupIdHex] = Self.secretSendRejectedMessage
                return nil
            case .pending, .transientError:
                sent[sentRequest.idHex] = sentRequest
                trackSecretSend(
                    TrackedSecretSend(
                        messageIdHex: sentRequest.idHex,
                        groupIdHex: groupIdHex,
                        clientToken: clientToken,
                        pressKey: key,
                        targetKey: target
                    )
                )
                return sentRequest
            case .completed, .untracked, .terminalError:
                sent[sentRequest.idHex] = sentRequest
                return sentRequest
            }
        }
        sent[sentRequest.idHex] = sentRequest
        return sentRequest
    }

    private enum Admission {
        case admitted(String)
        /// MDK refused the send at encryption time because an unlisted account was present in the
        /// selected epoch. Final for this client token: nothing was sent, and a retry must re-check
        /// the roster and use a fresh token.
        case refusedNewMembers
        /// MDK rejected it, or holds nothing under the token: a new press may use a new token.
        case notAdmitted
        /// The status could not be read: the send may have gone out.
        case unknown
    }

    private enum SecretSendStatus {
        case pending
        case completed
        case refusedNewMembers
        case rejected
        case untracked
        case transientError
        case terminalError
    }

    private enum SecretSendPollResult {
        case pending
        case settled
        case transientError
    }

    /// What MDK did with the send under `clientToken`.
    private static func admission(
        _ runtime: any MarmotRuntime, _ accountRef: String, _ groupIdHex: String, _ clientToken: String
    ) -> Admission {
        let status: LocalSendStatusFfi?
        do {
            status = try runtime.localSendStatus(
                accountRef: accountRef, groupIdHex: groupIdHex, clientToken: clientToken)
        } catch {
            return .unknown
        }
        switch status {
        case .queued(let messageIdHex), .engineOwned(let messageIdHex):
            return .admitted(messageIdHex)
        case .completed(let summary):
            return summary.messageIds.first.map(Admission.admitted) ?? .unknown
        case .refusedNewMembers:
            return .refusedNewMembers
        case .rejected, nil:
            return .notAdmitted
        }
    }

    private static func readSecretSendStatus(
        _ runtime: any MarmotRuntime,
        accountRef: String,
        groupIdHex: String,
        clientToken: String
    ) -> SecretSendStatus {
        let status: LocalSendStatusFfi?
        do {
            status = try runtime.localSendStatus(
                accountRef: accountRef,
                groupIdHex: groupIdHex,
                clientToken: clientToken
            )
        } catch {
            return isTerminalStatusError(error) ? .terminalError : .transientError
        }
        switch status {
        case .queued, .engineOwned:
            return .pending
        case .completed:
            return .completed
        case .refusedNewMembers:
            return .refusedNewMembers
        case .rejected:
            return .rejected
        case nil:
            return .untracked
        }
    }

    private static func isTerminalStatusError(_ error: Error) -> Bool {
        guard let marmotError = error as? MarmotKitError else { return false }
        switch marmotError {
        case .StorageClosed, .RuntimeStopping, .UnknownAccount, .AccountUnlinked, .UnknownGroup, .GroupRemoved:
            return true
        default:
            return false
        }
    }

    private func trackSecretSend(_ tracked: TrackedSecretSend) {
        guard !isStopped, runtime != nil else { return }
        let idHex = tracked.messageIdHex
        trackedSecretSends[idHex] = tracked
        startSecretStatusTask(for: idHex)
    }

    private func startSecretStatusTask(for idHex: String) {
        guard !isStopped, runtime != nil, trackedSecretSends[idHex] != nil else { return }
        secretStatusTasks[idHex]?.cancel()
        secretStatusTasks[idHex] = Task { [weak self] in
            var attempt = 0
            var consecutiveErrors = 0
            while !Task.isCancelled {
                guard let self, !self.isStopped, self.trackedSecretSends[idHex] != nil else { return }
                let normalDelay =
                    attempt < Self.secretStatusPollSchedule.count
                    ? Self.secretStatusPollSchedule[attempt]
                    : Self.secretStatusSteadyPollDelay
                let delay: Duration
                if consecutiveErrors > 0 {
                    let backoffIndex = min(consecutiveErrors - 1, Self.secretStatusTransientErrorBackoff.count - 1)
                    delay = max(normalDelay, Self.secretStatusTransientErrorBackoff[backoffIndex])
                } else {
                    delay = normalDelay
                }
                attempt += 1
                do {
                    try await self.statusPollSleep(delay)
                } catch {
                    return
                }
                guard !Task.isCancelled, !self.isStopped, self.trackedSecretSends[idHex] != nil else { return }
                switch self.reconcileSecretSend(idHex: idHex) {
                case .settled:
                    return
                case .pending:
                    consecutiveErrors = 0
                case .transientError:
                    consecutiveErrors += 1
                    if consecutiveErrors >= Self.maxConsecutiveStatusErrors {
                        // Pause bounded polling while retaining `trackedSecretSends[idHex]` so later
                        // `queuedIntentRefused` / `groupStateUpdated` events still reconcile refusal
                        // and duplicate submissions stay blocked.
                        self.stopSecretStatusTask(idHex: idHex)
                        return
                    }
                }
            }
        }
    }

    private func reconcileTrackedSecretSends(inGroup groupIdHex: String) {
        guard !trackedSecretSends.isEmpty else { return }
        let ids = trackedSecretSends.values
            .filter { $0.groupIdHex.caseInsensitiveCompare(groupIdHex) == .orderedSame }
            .map(\.messageIdHex)
        for id in ids {
            if reconcileSecretSend(idHex: id) == .pending,
                trackedSecretSends[id] != nil,
                secretStatusTasks[id] == nil
            {
                startSecretStatusTask(for: id)
            }
        }
    }

    @discardableResult
    private func reconcileSecretSend(idHex: String) -> SecretSendPollResult {
        guard !isStopped, let runtime, let tracked = trackedSecretSends[idHex] else {
            return .settled
        }
        switch Self.readSecretSendStatus(
            runtime,
            accountRef: accountRef,
            groupIdHex: tracked.groupIdHex,
            clientToken: tracked.clientToken
        ) {
        case .pending:
            return .pending
        case .completed, .untracked, .terminalError:
            stopTrackingSecretSend(idHex: idHex)
            return .settled
        case .refusedNewMembers:
            stopTrackingSecretSend(idHex: idHex)
            sent.removeValue(forKey: idHex)
            clearUnconfirmed(matching: tracked.clientToken)
            failures[tracked.groupIdHex] = Self.secretAudienceFailureMessage
            return .settled
        case .rejected:
            stopTrackingSecretSend(idHex: idHex)
            sent.removeValue(forKey: idHex)
            clearUnconfirmed(matching: tracked.clientToken)
            failures[tracked.groupIdHex] = Self.secretSendRejectedMessage
            return .settled
        case .transientError:
            return .transientError
        }
    }

    private func stopSecretStatusTask(idHex: String) {
        let task = secretStatusTasks.removeValue(forKey: idHex)
        task?.cancel()
    }

    private func stopTrackingSecretSend(idHex: String) {
        trackedSecretSends.removeValue(forKey: idHex)
        stopSecretStatusTask(idHex: idHex)
    }

    private func clearUnconfirmed(matching clientToken: String) {
        unconfirmed = unconfirmed.filter { $0.value.clientToken != clientToken }
    }

    func dismissFailure(groupIdHex: String) {
        failures[groupIdHex] = nil
    }

    /// Normalized 64-character hex account pubkeys allowed to receive a secret answer: this
    /// account and the asking agent. Returns nil when either key is malformed or identical.
    nonisolated static func secretAllowedMembers(
        selfAccountIdHex: String,
        agentAccountIdHex: String
    ) -> [String]? {
        let selfId = selfAccountIdHex.lowercased()
        let agentId = agentAccountIdHex.lowercased()
        guard selfId.count == 64, agentId.count == 64, selfId != agentId else { return nil }
        guard isHexAccountId(selfId), isHexAccountId(agentId) else { return nil }
        return [selfId, agentId]
    }

    private nonisolated static func isHexAccountId(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { scalar in
            (0x30...0x39).contains(scalar.value) || (0x61...0x66).contains(scalar.value)
        }
    }

    /// Confirms the chat is an unnamed two-member direct chat containing only this account and the
    /// asking agent. Fails closed for named groups, expanded rosters, or chats where the asking
    /// agent is no longer the other member.
    nonisolated static func canSendSecret(
        in details: GroupDetailsFfi,
        selfAccountIdHex: String,
        agentAccountIdHex: String
    ) -> Bool {
        guard PeerDisplayText.sanitize(details.group.name) == nil else { return false }
        let selfId = selfAccountIdHex.lowercased()
        let agentId = agentAccountIdHex.lowercased()
        guard !selfId.isEmpty, !agentId.isEmpty, selfId != agentId else { return false }
        guard details.members.count == 2 else { return false }
        let memberIds = Set(details.members.map { $0.memberIdHex.lowercased() })
        return memberIds == [selfId, agentId]
    }
}
