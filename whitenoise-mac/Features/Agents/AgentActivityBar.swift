import SwiftUI

/// Sits above the composer whenever an agent is active in the chat: running turn & Stop,
/// liveness status (`D-199`), active subagents (`subagents.md`), waiting count, compact context
/// meter (`D-198`), and the Agent Session popover (settings, per-chat permissions, actions, and
/// slash commands).
struct AgentActivityBar: View {
    let runningTurn: AgentItem?
    let session: AgentItem?
    let waiting: [AgentItem]
    let activeSubagents: [MessageItem]
    let agents: [AgentChatParticipant]
    let livenessNotice: AgentItem?
    let failure: String?
    let actions: AgentRowActions
    let onDismissFailure: () -> Void
    private let waitingCountOverride: Int?
    @State private var isSessionPresented = false
    @State private var isSubagentsPresented = false
    @State private var selectedAgentId: String?

    init(
        transcript: AgentTranscript,
        failure: String?,
        actions: AgentRowActions,
        onDismissFailure: @escaping () -> Void
    ) {
        self.runningTurn = transcript.runningTurn
        self.session = transcript.session
        self.waiting = transcript.waiting
        self.waitingCountOverride = nil
        self.activeSubagents = transcript.activeSubagents
        self.agents = transcript.agents
        self.livenessNotice = transcript.livenessNotice
        self.failure = failure
        self.actions = actions
        self.onDismissFailure = onDismissFailure
    }

    init(
        runningTurn: AgentItem?,
        session: AgentItem?,
        waitingCount: Int,
        failure: String?,
        actions: AgentRowActions,
        onDismissFailure: @escaping () -> Void
    ) {
        self.runningTurn = runningTurn
        self.session = session
        self.waiting = []
        self.waitingCountOverride = waitingCount
        self.activeSubagents = []
        self.agents = []
        self.livenessNotice = nil
        self.failure = failure
        self.actions = actions
        self.onDismissFailure = onDismissFailure
    }

    private var effectiveWaitingCount: Int {
        waitingCountOverride ?? waiting.count
    }

    /// The participant shown in the Session popover and context/liveness indicators.
    private var activeParticipant: AgentChatParticipant? {
        if let selectedAgentId, let match = agents.first(where: { $0.agentAccountIdHex == selectedAgentId }) {
            return match
        }
        if let runningTurn,
            let match = agents.first(where: {
                $0.agentAccountIdHex == runningTurn.agentAccountIdHex.lowercased()
            })
        {
            return match
        }
        if let session,
            let match = agents.first(where: { $0.agentAccountIdHex == session.agentAccountIdHex.lowercased() })
        {
            return match
        }
        return agents.last
    }

    private var displayedSession: AgentItem? {
        activeParticipant?.session ?? session
    }

    private var displayedSessionBody: AgentSessionBody? {
        if case .session(let body) = displayedSession?.body { return body }
        return nil
    }

    private var displayedLiveness: AgentLiveness? {
        if let liveness = activeParticipant?.liveness { return liveness }
        if case .notice(let notice) = livenessNotice?.body, notice.kind == "status" {
            return notice.liveness
        }
        return nil
    }

    private var displayedTurn: AgentItem? {
        activeParticipant?.runningTurn ?? runningTurn
    }

    private var canInterruptTurn: Bool {
        guard let turn = displayedTurn else { return false }
        if let participant = agents.first(where: {
            $0.agentAccountIdHex == turn.agentAccountIdHex.lowercased()
        }) {
            return participant.canInterrupt && actions.canInterrupt(turn.agentAccountIdHex)
        }
        if let caps = displayedSessionBody?.capabilities {
            return caps.canInterrupt && actions.canInterrupt(turn.agentAccountIdHex)
        }
        return actions.canInterrupt(turn.agentAccountIdHex)
    }

    private var midTurnRunningNotice: String? {
        guard displayedTurn != nil else { return nil }
        let midTurn = displayedSessionBody?.capabilities?.mid_turn
        guard midTurn == "restart" || midTurn == "queue" else { return nil }
        return AgentItemPresentation.midTurnRunningHint(midTurn)
    }

    private var sessionButtonLabel: String {
        if let model = displayedSessionBody?.modelValue {
            return model
        }
        return L10n.string("Agent Session")
    }

    private var hasPendingSessionRequests: Bool {
        activeParticipant?.hasPendingSessionRequests == true
    }

    private var hasPendingTurnRequests: Bool {
        activeParticipant?.hasPendingTurnRequests == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let failure {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(verbatim: failure).lineLimit(2)
                    Spacer(minLength: 0)
                    Button(L10n.string("Dismiss"), action: onDismissFailure)
                        .buttonStyle(.borderless)
                }
                .font(.caption)
                .foregroundStyle(WNColor.intentionErrorContent)
            }
            HStack(spacing: 8) {
                if let turn = displayedTurn {
                    ProgressView().controlSize(.small)
                    Text(verbatim: AgentItemPresentation.title(for: turn))
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if canInterruptTurn {
                        AgentStopButton(item: turn, actions: actions, isPending: hasPendingTurnRequests)
                            .keyboardShortcut(".", modifiers: .command)
                    }
                    if let midTurnRunningNotice {
                        Text(verbatim: midTurnRunningNotice)
                            .font(.caption)
                            .foregroundStyle(WNColor.backgroundContentTertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(-1)
                    }
                } else if let liveness = displayedLiveness {
                    AgentLivenessBadge(liveness: liveness)
                } else if let title = displayedSessionBody?.title, !title.isEmpty {
                    Text(verbatim: title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                }

                if !activeSubagents.isEmpty {
                    Button {
                        isSubagentsPresented.toggle()
                    } label: {
                        Label(
                            AgentItemPresentation.subagentsRunningLabel(count: activeSubagents.count),
                            systemImage: "person.2"
                        )
                        .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .popover(isPresented: $isSubagentsPresented, arrowEdge: .top) {
                        AgentSubagentsPopover(
                            subagents: activeSubagents,
                            actions: actions,
                            onSelectThread: { id in
                                isSubagentsPresented = false
                                actions.openThread(id)
                            }
                        )
                    }
                }

                if effectiveWaitingCount > 0 {
                    let label = Label(
                        String(format: L10n.string("Waiting for you: %@"), String(effectiveWaitingCount)),
                        systemImage: "exclamationmark.bubble"
                    )
                    .font(.callout)
                    .foregroundStyle(WNColor.intentionWarningContent)
                    if let firstWaiting = waiting.first {
                        Button {
                            actions.navigateToMessage(firstWaiting.firstEventIdHex)
                        } label: {
                            label
                        }
                        .buttonStyle(.plain)
                        .help(L10n.string("Jump to waiting item"))
                    } else {
                        label
                    }
                }

                Spacer(minLength: 0)

                if let context = displayedSessionBody?.context, context.size > 0 {
                    AgentContextMeterView(context: context, compact: true)
                }

                if let currentSession = displayedSession, case .session(let body) = currentSession.body {
                    Button {
                        isSessionPresented.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            if hasPendingSessionRequests {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "slider.horizontal.3")
                            }
                            Text(verbatim: sessionButtonLabel)
                                .lineLimit(1)
                        }
                    }
                    .controlSize(.small)
                    .popover(isPresented: $isSessionPresented, arrowEdge: .top) {
                        sessionPopover(session: currentSession, body: body)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background { GlassCapsuleBackground() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Agent"))
    }

    @ViewBuilder
    private func sessionPopover(session: AgentItem, body: AgentSessionBody) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if agents.count > 1 {
                Picker(
                    L10n.string("Agent"),
                    selection: Binding(
                        get: { activeParticipant?.agentAccountIdHex ?? session.agentAccountIdHex.lowercased() },
                        set: { selectedAgentId = $0 }
                    )
                ) {
                    ForEach(agents) { participant in
                        Text(verbatim: participant.displayName).tag(participant.agentAccountIdHex)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(
                    verbatim: body.title?.isEmpty == false
                        ? (body.title ?? "") : AgentItemPresentation.title(for: session)
                )
                .font(.headline)
                .lineLimit(1)
                Spacer(minLength: 4)
                if let liveness = displayedLiveness {
                    AgentLivenessBadge(liveness: liveness)
                }
            }
            if !session.text.isEmpty {
                Text(verbatim: session.text)
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
            if let participant = activeParticipant, !participant.sessionRequests.isEmpty {
                AgentRequestStatusList(requests: participant.sessionRequests, answeredBy: nil)
            }
            AgentSessionControls(item: session, session: body, actions: actions)
            if let commands = body.commands, !commands.isEmpty {
                AgentSlashCommandsView(
                    commands: commands,
                    actions: actions,
                    onCommandSelected: { isSessionPresented = false }
                )
            }
        }
        .padding(14)
        .frame(width: 380, alignment: .leading)
    }
}

private struct AgentSubagentsPopover: View {
    let subagents: [MessageItem]
    let actions: AgentRowActions
    let onSelectThread: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AgentItemPresentation.subagentsRunningLabel(count: subagents.count))
                .font(.headline)
            ForEach(subagents) { subagent in
                if let item = subagent.agent?.item {
                    let summary = subagent.agent?.threadSummary
                    Button {
                        onSelectThread(item.firstEventIdHex)
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: AgentThreadBar.title(for: subagent))
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(WNColor.backgroundContentPrimary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    TimelineView(.periodic(from: .now, by: 30)) { context in
                                        let elapsed = max(0, context.date.timeIntervalSince(subagent.sentAt))
                                        Text(verbatim: AgentItemPresentation.elapsedText(seconds: elapsed))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(WNColor.backgroundContentTertiary)
                                    }
                                    if let count = summary?.rowCount, count > 0 {
                                        Text(verbatim: "· \(count)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(WNColor.backgroundContentTertiary)
                                    }
                                    if let waiting = summary?.waiting, !waiting.isEmpty {
                                        Label(
                                            String(format: L10n.string("Waiting for you: %@"), String(waiting.count)),
                                            systemImage: "exclamationmark.bubble"
                                        )
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(WNColor.intentionWarningContent)
                                    }
                                }
                            }
                            Spacer(minLength: 8)
                            AgentStateBadge(state: item.state)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(WNColor.backgroundContentTertiary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(WNColor.fillQuaternary))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
    }
}

#if DEBUG
    #Preview("Agent activity bar") {
        let transcript = AgentPreviewFixtures.transcript
        AgentActivityBar(
            transcript: transcript,
            failure: nil,
            actions: .inert,
            onDismissFailure: {}
        )
        .padding()
        .frame(width: 680)
    }
#endif
