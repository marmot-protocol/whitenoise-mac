import SwiftUI

/// Resolves which agent participant's state `AgentActivityBar` shows without ever mixing fields
/// across two different agents.
nonisolated struct AgentActivityBarSelection: Equatable, Sendable {
    let participant: AgentChatParticipant?

    var session: AgentItem? { participant?.session }
    var sessionBody: AgentSessionBody? { participant?.sessionBody }
    var liveness: AgentLiveness? { participant?.liveness }
    var runningTurn: AgentItem? { participant?.runningTurn }
    var hasPendingSessionRequests: Bool { participant?.hasPendingSessionRequests == true }
    var hasPendingTurnRequests: Bool { participant?.hasPendingTurnRequests == true }

    static func resolve(
        agents: [AgentChatParticipant],
        selectedAgentId: String?
    ) -> AgentActivityBarSelection {
        if let selectedAgentId {
            let key = selectedAgentId.lowercased()
            if let match = agents.first(where: { $0.agentAccountIdHex == key }) {
                return AgentActivityBarSelection(participant: match)
            }
        }
        if let running = agents.last(where: { $0.runningTurn != nil }) {
            return AgentActivityBarSelection(participant: running)
        }
        if let withSession = agents.last(where: { $0.session != nil }) {
            return AgentActivityBarSelection(participant: withSession)
        }
        return AgentActivityBarSelection(participant: agents.last)
    }
}

/// Sits above the composer whenever an agent is active in the chat: running turn & Stop,
/// liveness status (`D-199`), active subagents (`subagents.md`), waiting count, compact context
/// meter (`D-198`), and the Agent Session popover (settings, per-chat permissions, actions, and
/// slash commands).
struct AgentActivityBar: View {
    let waiting: [AgentItem]
    let activeSubagents: [MessageItem]
    let agents: [AgentChatParticipant]
    let failure: String?
    let actions: AgentRowActions
    let onDismissFailure: () -> Void
    @State private var isSessionPresented = false
    @State private var isSubagentsPresented = false
    @State private var selectedAgentId: String?

    init(
        transcript: AgentTranscript,
        failure: String?,
        actions: AgentRowActions,
        onDismissFailure: @escaping () -> Void
    ) {
        self.waiting = transcript.waiting
        self.activeSubagents = transcript.activeSubagents
        self.agents = transcript.agents
        self.failure = failure
        self.actions = actions
        self.onDismissFailure = onDismissFailure
    }

    private var selection: AgentActivityBarSelection {
        AgentActivityBarSelection.resolve(agents: agents, selectedAgentId: selectedAgentId)
    }

    private var canInterruptTurn: Bool {
        guard selection.runningTurn != nil else { return false }
        return selection.participant?.canInterrupt ?? true
    }

    private var midTurnRunningNotice: String? {
        guard selection.runningTurn != nil else { return nil }
        return AgentItemPresentation.midTurnRunningHint(selection.sessionBody?.capabilities?.mid_turn)
    }

    private var showsAgentPopoverButton: Bool {
        selection.sessionBody != nil || agents.count > 1
    }

    private var sessionButtonLabel: String {
        if let model = selection.sessionBody?.modelValue {
            return model
        }
        if agents.count > 1, let name = selection.participant?.displayName {
            return name
        }
        return L10n.string("Agent Session")
    }

    private var sessionButtonHelp: String {
        guard let model = selection.sessionBody?.modelDisplay,
            let subtitle = model.parameterSubtitle
        else { return "" }
        return "\(model.title) — \(subtitle)"
    }

    var body: some View {
        let current = selection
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
                if let turn = current.runningTurn {
                    ProgressView().controlSize(.small)
                    Text(verbatim: AgentItemPresentation.title(for: turn))
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if canInterruptTurn {
                        AgentStopButton(item: turn, actions: actions, isPending: current.hasPendingTurnRequests)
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
                } else if let liveness = current.liveness {
                    AgentLivenessBadge(liveness: liveness)
                } else if let title = current.sessionBody?.title, !title.isEmpty {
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

                if !waiting.isEmpty {
                    let label = Label(
                        String(format: L10n.string("Waiting for you: %@"), String(waiting.count)),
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

                if let context = current.sessionBody?.context, context.size > 0 {
                    AgentContextMeterView(context: context, compact: true)
                }

                if showsAgentPopoverButton {
                    let currentSession = current.session
                    let currentSessionBody = current.sessionBody
                    Button {
                        isSessionPresented.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            if current.hasPendingSessionRequests {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(
                                    systemName: currentSessionBody != nil
                                        ? "slider.horizontal.3" : "chevron.up.chevron.down")
                            }
                            Text(verbatim: sessionButtonLabel)
                                .lineLimit(1)
                        }
                    }
                    .controlSize(.small)
                    .help(sessionButtonHelp)
                    .popover(isPresented: $isSessionPresented, arrowEdge: .top) {
                        AgentSessionPopover(
                            agents: agents,
                            selectedAgentId: Binding(
                                get: {
                                    current.participant?.agentAccountIdHex
                                        ?? currentSession?.agentAccountIdHex.lowercased()
                                        ?? agents.first?.agentAccountIdHex
                                        ?? ""
                                },
                                set: { selectedAgentId = $0 }
                            ),
                            participant: current.participant,
                            session: currentSession,
                            sessionBody: currentSessionBody,
                            actions: actions,
                            onDismiss: { isSessionPresented = false }
                        )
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
}

private struct AgentSessionPopover: View {
    let agents: [AgentChatParticipant]
    @Binding var selectedAgentId: String
    let participant: AgentChatParticipant?
    let session: AgentItem?
    let sessionBody: AgentSessionBody?
    let actions: AgentRowActions
    let onDismiss: () -> Void

    private var headerTitle: String {
        if let session, let sessionBody {
            return sessionBody.title?.isEmpty == false
                ? (sessionBody.title ?? "") : AgentItemPresentation.title(for: session)
        }
        return participant?.displayName ?? L10n.string("Agent")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if agents.count > 1 {
                Picker(L10n.string("Agent"), selection: $selectedAgentId) {
                    ForEach(agents) { agent in
                        Text(verbatim: agent.displayName).tag(agent.agentAccountIdHex)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: headerTitle)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let liveness = participant?.liveness {
                    AgentLivenessBadge(liveness: liveness)
                }
            }
            if let session, !session.text.isEmpty {
                Text(verbatim: session.text)
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
            if let participant, !participant.sessionRequests.isEmpty {
                AgentRequestStatusList(requests: participant.sessionRequests, answeredBy: nil)
            }
            if let session, let sessionBody {
                AgentSessionControls(item: session, session: sessionBody, actions: actions)
                if let commands = sessionBody.commands, !commands.isEmpty {
                    AgentSlashCommandsView(
                        commands: commands,
                        agentAccountIdHex: session.agentAccountIdHex,
                        actions: actions,
                        onCommandSelected: onDismiss
                    )
                }
            } else if let turn = participant?.runningTurn {
                HStack(spacing: 8) {
                    Text(verbatim: AgentItemPresentation.title(for: turn))
                        .font(.callout)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    AgentStateBadge(state: turn.state)
                }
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

    #Preview("Agent session popover") {
        let transcript = AgentPreviewFixtures.transcript
        if let session = transcript.session, case .session(let body) = session.body {
            AgentSessionPopover(
                agents: transcript.agents,
                selectedAgentId: .constant(session.agentAccountIdHex.lowercased()),
                participant: transcript.agents.first,
                session: session,
                sessionBody: body,
                actions: .inert,
                onDismiss: {}
            )
        }
    }

    #Preview("Agent subagents popover") {
        let transcript = AgentPreviewFixtures.transcript
        AgentSubagentsPopover(
            subagents: transcript.activeSubagents,
            actions: .inert,
            onSelectThread: { _ in }
        )
    }
#endif
