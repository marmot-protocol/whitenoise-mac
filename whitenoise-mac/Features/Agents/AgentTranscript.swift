import Foundation

/// One agent participating in a conversation, projected from its top-level items.
nonisolated struct AgentChatParticipant: Hashable, Sendable, Identifiable {
    /// Lowercased agent account ID.
    let agentAccountIdHex: String
    /// Display name for this agent from chat rows/profiles, or short hex fallback.
    let displayName: String
    /// Latest top-level `session` item from this agent.
    let session: AgentItem?
    /// Requests targeting this agent's session (or untargeted controls for this agent).
    let sessionRequests: [AgentRequestStatus]
    /// Running top-level `turn` item, only when this agent's latest turn is still `.running`.
    let runningTurn: AgentItem?
    /// Requests targeting `runningTurn` (e.g. a pending Stop), so the bottom bar can reflect them
    /// while non-failed turn rows stay out of the main transcript.
    let runningTurnRequests: [AgentRequestStatus]
    /// Latest liveness `notice` (`kind == "status"` with `liveness`) from this agent (`D-199`).
    let livenessNotice: AgentItem?
    /// Open (`running` or `waiting`) subagent `task` rows from this agent, oldest first.
    let activeSubagents: [MessageItem]

    var id: String { agentAccountIdHex }

    var sessionBody: AgentSessionBody? {
        if case .session(let body) = session?.body { return body }
        return nil
    }

    var liveness: AgentLiveness? {
        if case .notice(let notice) = livenessNotice?.body, notice.kind == "status" {
            return notice.liveness
        }
        return nil
    }

    /// Defaults to `true` when the agent has not advertised `capabilities` (`D-196`).
    var canInterrupt: Bool {
        sessionBody?.capabilities?.canInterrupt ?? true
    }

    var hasPendingSessionRequests: Bool {
        sessionRequests.contains { !$0.isSettled }
    }

    var hasPendingTurnRequests: Bool {
        runningTurnRequests.contains { !$0.isSettled }
    }
}

/// A conversation window as the agent parts of the transcript read it: which rows go in the main
/// chat, what each subagent's thread holds, which of this account's presses are settled and who
/// answered what, the running turn and each agent's session and liveness.
///
/// A pure projection of the window's rows and this account's sends, rebuilt whenever either
/// changes. It decorates the rows themselves (`MessageAgentContext`), so a press, a settle or a
/// change in a thread changes the row's value and the transcript re-measures it.
nonisolated struct AgentTranscript {
    /// The rows the main chat shows: everything except rows in a loaded subagent thread, raw
    /// liveness heartbeat rows, top-level `session` items, non-failed `turn` items (all surfaced in
    /// the bottom activity bar), and kind 1202 (MDK hides those already).
    let mainItems: [TimelineMessageDisplayItem]
    /// Each subagent thread's rows, oldest first, by the first event of its `task` item.
    let threads: [String: [MessageItem]]
    /// The latest top-level turn still running, for Stop.
    let runningTurn: AgentItem?
    /// The latest top-level session item: the agent's settings, actions and commands.
    let session: AgentItem?
    /// Approvals and questions waiting anywhere in the window, oldest first.
    let waiting: [AgentItem]
    /// The `task` row whose thread holds each row in `threads`, by the row's id.
    let threadOwners: [String: String]
    /// Per-agent summaries in this conversation (supports group chats with multiple agents).
    let agents: [AgentChatParticipant]
    /// All open (`running` or `waiting`) subagent `task` rows across the window, oldest first.
    let activeSubagents: [MessageItem]
    /// Latest liveness `status` notice in the window (for the owner's two-person chat, `D-199`).
    let livenessNotice: AgentItem?
    /// Message ids (items and kind-9 words) grouped under each top-level `turn` item's first event.
    let turnGroups: [String: [String]]

    var hasAgentActivity: Bool {
        session != nil || runningTurn != nil || !waiting.isEmpty || !activeSubagents.isEmpty || livenessNotice != nil
    }

    /// Whether the agent identified by `agentAccountIdHex` advertises interrupt support (`D-196`).
    func canInterrupt(agentAccountIdHex: String) -> Bool {
        let key = agentAccountIdHex.lowercased()
        return agents.first { $0.agentAccountIdHex == key }?.canInterrupt ?? true
    }

    /// The ids of the rows the main chat shows, oldest first: where its reader is measured from.
    var mainMessageIds: [String] { mainItems.map(\.message.id) }

    /// The threads to open, outermost first, to show `messageId`; nil when the main chat shows it.
    /// A nested subagent's thread opens on top of its parent's.
    func threadPath(to messageId: String) -> [String]? {
        var path: [String] = []
        var id = messageId
        while let owner = threadOwners[id], path.count < 16 {
            path.insert(owner, at: 0)
            id = owner
        }
        return path.isEmpty ? nil : path
    }

    /// The main chat's row for `messageId`: itself, or the outermost `task` row of the thread that
    /// holds it. The unread divider and an open's first scroll anchor there.
    func mainChatRow(for messageId: String) -> String {
        threadPath(to: messageId)?.first ?? messageId
    }

    /// `sends` gives this account's requests for an item's first event (nil for untargeted
    /// controls); `requestSender` names who sent a request id, when known.
    static func build(
        displayItems: [TimelineMessageDisplayItem],
        localAccountIdHex: String,
        sends: (_ targetEventIdHex: String?) -> [AgentSentRequest],
        requestSender: (_ requestIdHex: String) -> String?
    ) -> AgentTranscript {
        let rows = displayItems.filter { $0.message.timelineKind != AgentItem.requestKind }
        guard rows.contains(where: { $0.message.agent != nil }) else {
            return AgentTranscript(
                mainItems: carryingDayLabels(displayItems) { $0.timelineKind == AgentItem.requestKind ? nil : $0 },
                threads: [:], runningTurn: nil, session: nil, waiting: [], threadOwners: [:],
                agents: [], activeSubagents: [], livenessNotice: nil, turnGroups: [:])
        }

        let localKey = localAccountIdHex.lowercased()
        var itemsById: [String: AgentItem] = [:]
        var messagesById: [String: MessageItem] = [:]
        /// Settled request ids keyed by the settling event's sender account (`agentAccountIdHex`).
        /// A request is settled only by an event from the agent it was sent to.
        var settledByAgent: [String: Set<String>] = [:]
        var names: [String: String] = [localKey: L10n.string("You")]
        for row in rows {
            let message = row.message
            let senderKey = message.senderAccountIdHex.lowercased()
            messagesById[message.id] = message
            messagesById[message.id.lowercased()] = message
            if senderKey != localKey, !message.senderName.isEmpty {
                names[senderKey] = message.senderName
            }
            if let item = message.agent?.item {
                itemsById[message.id] = item
                if !item.settles.isEmpty {
                    settledByAgent[item.agentAccountIdHex.lowercased(), default: []].formUnion(item.settles)
                }
            }
            if let wordsSettles = message.agent?.wordsSettles, !wordsSettles.isEmpty {
                settledByAgent[senderKey, default: []].formUnion(wordsSettles)
            }
        }

        func isSettled(_ request: AgentSentRequest) -> Bool {
            settledByAgent[request.agentAccountIdHex.lowercased()]?.contains(request.idHex.lowercased()) == true
        }

        // A row is in a subagent's thread when MDK placed it under a loaded `task` item, the only
        // row that opens a thread: its parent's, else the thread its parent sits in (a reply to a
        // tool in a nested subagent's thread), else its root's. Rows come oldest first, so a
        // parent is placed before its replies. Anything else stays in the main chat, so nothing
        // whose `task` row is not loaded, or that answers a tool or plan outside one, disappears.
        func ownsThread(_ id: String) -> Bool {
            guard case .task = itemsById[id]?.body else { return false }
            return true
        }

        var threadRowIds: [String: [String]] = [:]
        var threadOwners: [String: String] = [:]
        for row in rows {
            guard let thread = row.message.agent?.thread else { continue }
            let owner =
                ownsThread(thread.parent)
                ? thread.parent : threadOwners[thread.parent] ?? (ownsThread(thread.root) ? thread.root : nil)
            if let owner, owner != row.message.id {
                threadRowIds[owner, default: []].append(row.message.id)
                threadOwners[row.message.id] = owner
            }
        }
        let inThread = Set(threadOwners.keys)

        // Identify top-level per-agent sessions, turns, and liveness notices before decorating rows
        // so rows can link to their turn and display rights hints from their agent's session.
        var latestSessionByAgent: [String: AgentItem] = [:]
        var sessionIdsByAgent: [String: [String]] = [:]
        var latestTurnByAgent: [String: AgentItem] = [:]
        var latestLivenessByAgent: [String: AgentItem] = [:]
        var livenessRowIds: Set<String> = []
        /// Top-level `session` items: surfaced in the bottom activity bar's Session popover rather
        /// than duplicating session controls as bubbles in the main transcript.
        var hiddenSessionRowIds: Set<String> = []
        /// Top-level non-failed `turn` items: shown in the bottom activity bar while running,
        /// omitted as standalone bubbles in the main transcript so they do not duplicate status.
        /// Failed turns remain visible in the transcript because they require attention.
        var hiddenTurnRowIds: Set<String> = []
        var turnItemIdByAgentAndTurn: [String: String] = [:]
        var agentOrder: [String] = []

        func noteAgent(_ agentKey: String) {
            if !agentOrder.contains(agentKey) { agentOrder.append(agentKey) }
        }

        for row in rows where !inThread.contains(row.message.id) {
            guard let item = row.message.agent?.item else { continue }
            let agentKey = item.agentAccountIdHex.lowercased()
            switch item.body {
            case .session:
                noteAgent(agentKey)
                latestSessionByAgent[agentKey] = item
                sessionIdsByAgent[agentKey, default: []].append(item.firstEventIdHex)
                hiddenSessionRowIds.insert(row.message.id)
            case .turn:
                noteAgent(agentKey)
                latestTurnByAgent[agentKey] = item
                if item.state != .failed {
                    hiddenTurnRowIds.insert(row.message.id)
                }
                if let turnId = item.turn, !turnId.isEmpty {
                    turnItemIdByAgentAndTurn["\(agentKey)|\(turnId)"] = item.firstEventIdHex
                }
            case .notice(let notice) where notice.kind == "status" && notice.liveness != nil:
                noteAgent(agentKey)
                latestLivenessByAgent[agentKey] = item
                livenessRowIds.insert(row.message.id)
            case .task where item.isSubagentTask:
                noteAgent(agentKey)
            default:
                break
            }
        }

        var turnGroups: [String: [String]] = [:]

        func waitingHint(for item: AgentItem) -> String? {
            guard Self.awaitsAnswer(item) else { return nil }
            let agentKey = item.agentAccountIdHex.lowercased()
            guard let session = latestSessionByAgent[agentKey], case .session(let body) = session.body,
                let rights = body.rights
            else { return nil }
            let holders: AgentRightHolders?
            let isApproval: Bool
            switch item.body {
            case .approval:
                holders = rights.approve
                isApproval = true
            case .question:
                holders = rights.prompt
                isApproval = false
            default:
                return nil
            }
            guard let holders else { return nil }
            switch holders {
            case .everyone:
                return isApproval
                    ? L10n.string("Anyone in this chat can approve")
                    : L10n.string("Anyone in this chat can answer")
            case .members(let ids):
                let resolved = ids.map { names[$0] ?? DisplayText.short($0) }
                guard !resolved.isEmpty else { return nil }
                let joined = ListFormatter.localizedString(byJoining: resolved)
                return String(format: L10n.string("Waiting for %@"), joined)
            case .unknown:
                return nil
            }
        }

        func decorated(_ message: MessageItem) -> MessageItem {
            guard var agent = message.agent else { return message }
            let senderKey = message.senderAccountIdHex.lowercased()
            if let item = agent.item {
                let itemAgentKey = item.agentAccountIdHex.lowercased()
                agent.requests = sends(item.firstEventIdHex)
                    .filter { $0.agentAccountIdHex.lowercased() == itemAgentKey }
                    .map { AgentRequestStatus(idHex: $0.idHex, label: $0.label, isSettled: isSettled($0)) }
                if item.state != .waiting, Self.isAnswerable(item) {
                    agent.answeredBy =
                        item.settles
                        .compactMap { requestSender($0).flatMap { names[$0.lowercased()] ?? DisplayText.short($0) } }
                        .first
                }
                agent.isOutsideItsThread = agent.thread != nil && !inThread.contains(message.id)
                if let startedBy = item.startedByMessageIdHex,
                    let target = messagesById[startedBy] ?? messagesById[startedBy.lowercased()],
                    target.id != message.id
                {
                    agent.startedByPreview = MessageReplyContext(
                        targetMessageId: target.id,
                        senderName: target.senderName,
                        body: target.body,
                        senderAccountIdHex: target.senderAccountIdHex
                    )
                }
                agent.waitingForText = waitingHint(for: item)
                if let agentSession = latestSessionByAgent[itemAgentKey],
                    case .session(let sessionBody) = agentSession.body
                {
                    agent.canInterrupt = sessionBody.capabilities?.canInterrupt ?? true
                }
                if let turnId = item.turn, !turnId.isEmpty,
                    let turnItemId = turnItemIdByAgentAndTurn["\(itemAgentKey)|\(turnId)"]
                {
                    agent.turnItemIdHex = turnItemId
                    if item.firstEventIdHex != turnItemId {
                        turnGroups[turnItemId, default: []].append(message.id)
                    }
                }
            } else if let wordsTurn = agent.wordsTurn, !wordsTurn.isEmpty,
                let turnItemId = turnItemIdByAgentAndTurn["\(senderKey)|\(wordsTurn)"]
            {
                agent.turnItemIdHex = turnItemId
                turnGroups[turnItemId, default: []].append(message.id)
            }
            var copy = message
            copy.agent = agent
            return copy
        }

        var decoratedById: [String: MessageItem] = [:]
        for row in rows { decoratedById[row.message.id] = decorated(row.message) }

        // Attach untargeted controls (and any still-unsettled controls targeting an earlier session
        // item of the same agent) to each agent's latest session row and participant record.
        let untargetedAll = sends(nil)
        var sessionRequestsByAgent: [String: [AgentRequestStatus]] = [:]
        for agentKey in agentOrder {
            guard let session = latestSessionByAgent[agentKey] else { continue }
            var combined: [AgentRequestStatus] = []
            var seenIds: Set<String> = []
            let earlierIds = (sessionIdsByAgent[agentKey] ?? []).filter { $0 != session.firstEventIdHex }
            for earlierId in earlierIds {
                for sent in sends(earlierId) where sent.agentAccountIdHex.lowercased() == agentKey {
                    let settled = isSettled(sent)
                    if !settled, seenIds.insert(sent.idHex).inserted {
                        combined.append(AgentRequestStatus(idHex: sent.idHex, label: sent.label, isSettled: false))
                    }
                }
            }
            for sent in sends(session.firstEventIdHex) where sent.agentAccountIdHex.lowercased() == agentKey {
                if seenIds.insert(sent.idHex).inserted {
                    combined.append(
                        AgentRequestStatus(idHex: sent.idHex, label: sent.label, isSettled: isSettled(sent)))
                }
            }
            for sent in untargetedAll where sent.agentAccountIdHex.lowercased() == agentKey {
                if seenIds.insert(sent.idHex).inserted {
                    combined.append(
                        AgentRequestStatus(idHex: sent.idHex, label: sent.label, isSettled: isSettled(sent)))
                }
            }
            sessionRequestsByAgent[agentKey] = combined
            if var message = decoratedById[session.firstEventIdHex] {
                message.agent?.requests = combined
                decoratedById[session.firstEventIdHex] = message
            }
        }

        func subtree(of owner: String, depth: Int = 0) -> [MessageItem] {
            guard depth < 16 else { return [] }
            return (threadRowIds[owner] ?? []).flatMap { id -> [MessageItem] in
                guard let message = decoratedById[id] else { return [] }
                return [message] + subtree(of: id, depth: depth + 1)
            }
        }

        var threads: [String: [MessageItem]] = [:]
        for (owner, ids) in threadRowIds {
            threads[owner] = ids.compactMap { decoratedById[$0] }
            let all = subtree(of: owner)
            guard var task = decoratedById[owner] else { continue }
            task.agent?.threadSummary = AgentThreadSummary(
                rowCount: all.count,
                waiting: all.filter { $0.agent?.item.map(Self.awaitsAnswer) == true }
            )
            decoratedById[owner] = task
        }
        // Re-read thread rows after task rows took their summaries (a nested task row is both).
        for (owner, ids) in threadRowIds {
            threads[owner] = ids.compactMap { decoratedById[$0] }
        }

        let mainItems = carryingDayLabels(displayItems) { message in
            if inThread.contains(message.id)
                || livenessRowIds.contains(message.id)
                || hiddenSessionRowIds.contains(message.id)
                || hiddenTurnRowIds.contains(message.id)
            {
                return nil
            }
            return decoratedById[message.id]
        }

        let activeSubagents: [MessageItem] = rows.compactMap { row -> MessageItem? in
            guard let decorated = decoratedById[row.message.id],
                let item = decorated.agent?.item,
                item.state.isOpen,
                item.isSubagentTask || decorated.agent?.threadSummary != nil
            else { return nil }
            return decorated
        }

        let topLevelItems = rows.compactMap { row -> AgentItem? in
            inThread.contains(row.message.id) ? nil : row.message.agent?.item
        }
        let latestSession = topLevelItems.last { $0.type == "session" }
        let latestLiveness = topLevelItems.last { item in
            if case .notice(let notice) = item.body, notice.kind == "status", notice.liveness != nil {
                return true
            }
            return false
        }

        let agents: [AgentChatParticipant] = agentOrder.map { agentKey in
            let latestTurn = latestTurnByAgent[agentKey]
            let runningTurn = latestTurn?.state == .running ? latestTurn : nil
            let runningTurnRequests =
                runningTurn.flatMap { decoratedById[$0.firstEventIdHex]?.agent?.requests } ?? []
            let subagents = activeSubagents.filter {
                $0.agent?.item?.agentAccountIdHex.lowercased() == agentKey
            }
            return AgentChatParticipant(
                agentAccountIdHex: agentKey,
                displayName: names[agentKey] ?? DisplayText.short(agentKey),
                session: latestSessionByAgent[agentKey],
                sessionRequests: sessionRequestsByAgent[agentKey] ?? [],
                runningTurn: runningTurn,
                runningTurnRequests: runningTurnRequests,
                livenessNotice: latestLivenessByAgent[agentKey],
                activeSubagents: subagents
            )
        }

        let runningTurn = agents.reversed().compactMap(\.runningTurn).first
        let allItems = rows.compactMap { $0.message.agent?.item }
        return AgentTranscript(
            mainItems: mainItems,
            threads: threads,
            runningTurn: runningTurn,
            session: latestSession,
            waiting: allItems.filter(awaitsAnswer),
            threadOwners: threadOwners,
            agents: agents,
            activeSubagents: activeSubagents,
            livenessNotice: latestLiveness,
            turnGroups: turnGroups
        )
    }

    /// The rows `keep` maps to a main-chat row, in order. A day's divider rides on its first row;
    /// when that row is dropped (moved into a thread, a liveness status notice, or a kind 1202),
    /// the next kept row carries it.
    private static func carryingDayLabels(
        _ displayItems: [TimelineMessageDisplayItem], keep: (MessageItem) -> MessageItem?
    ) -> [TimelineMessageDisplayItem] {
        var kept: [TimelineMessageDisplayItem] = []
        var carriedDayLabel: String?
        for row in displayItems {
            guard let message = keep(row.message) else {
                carriedDayLabel = row.dayLabel ?? carriedDayLabel
                continue
            }
            kept.append(TimelineMessageDisplayItem(message: message, dayLabel: row.dayLabel ?? carriedDayLabel))
            carriedDayLabel = nil
        }
        return kept
    }

    /// An approval or a question a person can answer now.
    static func awaitsAnswer(_ item: AgentItem) -> Bool {
        item.state == .waiting && isAnswerable(item)
    }

    /// An approval or a question: the items a person answers, as against controls such as Stop.
    static func isAnswerable(_ item: AgentItem) -> Bool {
        switch item.body {
        case .approval, .question: return true
        default: return false
        }
    }
}
