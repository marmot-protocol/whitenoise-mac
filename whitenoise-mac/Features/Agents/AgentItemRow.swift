import SwiftUI

/// What an agent row can do, handed in by the conversation that shows it.
struct AgentRowActions {
    /// Whether a secret question can be answered here: only in a chat of the person and the agent.
    var canAnswerSecret: Bool
    /// A direct chat, where the agent hears every message; in a group it hears one that mentions it.
    var isDirectChat: Bool
    /// The person or agent a direct chat is with; an item from anyone else in it names its sender.
    var directPeerAccountIdHex: String?
    /// The signed-in user's account id, used only for display-only rights/owner hints (`D-182`).
    var localAccountIdHex: String = ""
    /// The agents (lowercased account ids) that take no interrupts (`D-196`).
    var uninterruptibleAgents: Set<String> = []
    var send: @MainActor (AgentRequest) -> Void
    var isSending: @MainActor (AgentRequest) -> Bool
    var answerDrafts: AgentAnswerDrafts
    var openThread: @MainActor (_ taskFirstEventIdHex: String) -> Void
    var navigateToMessage: @MainActor (_ messageIdHex: String) -> Void = { _ in }
    var insertCommand: @MainActor (_ commandName: String, _ agentAccountIdHex: String) -> Void = { _, _ in }
    /// Copies an item's text the way the app copies any message: concealed from clipboard history.
    var copyText: @MainActor @Sendable (String) -> Void

    func canInterrupt(_ agentAccountIdHex: String) -> Bool {
        !uninterruptibleAgents.contains(agentAccountIdHex.lowercased())
    }

    /// Whether an item's row names who sent it: always in a group, and in a direct chat only when
    /// the chat's title does not already (`ChatLineSenderPrefix`).
    func namesSender(of message: MessageItem) -> Bool {
        ChatLineSenderPrefix.resolve(
            isDirect: isDirectChat,
            directPeerAccountIdHex: directPeerAccountIdHex,
            senderAccountIdHex: message.senderAccountIdHex,
            isOutgoing: message.isOutgoing
        ) == .name
    }

    static var inert: AgentRowActions {
        AgentRowActions(
            canAnswerSecret: true, isDirectChat: true, send: { _ in }, isSending: { _ in false },
            answerDrafts: AgentAnswerDrafts(), openThread: { _ in }, copyText: { _ in })
    }
}

/// One agent item (kind 1201) at its latest version: its title, a badge for its state, and a body
/// drawn from its type. Approvals and questions that wait take answers here; a running turn
/// offers Stop. An item this app cannot read falls back to its title and plain text.
struct AgentItemRow: View {
    let message: MessageItem
    let item: AgentItem
    let timeLabel: String
    let actions: AgentRowActions
    /// Drawn inside another row (a waiting item lifted out of a subagent's thread).
    var isNested = false

    private var agent: MessageAgentContext { message.agent ?? MessageAgentContext() }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if actions.namesSender(of: message) || item.firstEventMissing, !isNested, !message.senderName.isEmpty {
                    Text(verbatim: message.senderName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                }
                if item.firstEventMissing {
                    AgentCaption(text: L10n.string("Earlier activity"), systemImage: "clock.arrow.circlepath")
                }
                if agent.isOutsideItsThread {
                    AgentCaption(text: L10n.string("In a subagent’s thread"), systemImage: "arrow.turn.down.right")
                }
                if let startedBy = agent.startedByPreview {
                    AgentStartedByQuote(preview: startedBy) {
                        actions.navigateToMessage(startedBy.targetMessageId)
                    }
                }
                AgentItemHeader(item: item, timeLabel: timeLabel)
                AgentItemBodyView(message: message, item: item, actions: actions)
                AgentRequestStatusList(requests: agent.requests, answeredBy: agent.answeredBy)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: isNested ? .infinity : 620, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isNested ? WNColor.backgroundSecondary : WNColor.backgroundMessageIncoming)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(item.state == .waiting ? WNColor.borderPrimary : WNColor.borderTertiary)
            )
            .contextMenu {
                Button {
                    actions.copyText(item.text)
                } label: {
                    Label(L10n.string("Copy Text"), systemImage: "doc.on.doc")
                }
            }
            Spacer(minLength: isNested ? 0 : 24)
        }
    }
}

private struct AgentStartedByQuote: View {
    let preview: MessageReplyContext
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(WNColor.borderPrimary)
                    .frame(width: 2.5)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: preview.senderName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                    if !preview.body.isEmpty {
                        Text(verbatim: AgentItemPresentation.oneLine(preview.body))
                            .font(.caption)
                            .foregroundStyle(WNColor.backgroundContentTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(WNColor.fillQuaternary))
        }
        .buttonStyle(.plain)
    }
}

struct AgentCaption: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.caption)
            .foregroundStyle(WNColor.backgroundContentTertiary)
    }
}

private struct AgentItemHeader: View {
    let item: AgentItem
    let timeLabel: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: AgentItemPresentation.systemImage(for: item))
                .font(.callout.weight(.semibold))
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .frame(width: 18)
            Text(verbatim: AgentItemPresentation.title(for: item))
                .font(.callout.weight(.semibold))
                .foregroundStyle(WNColor.backgroundContentPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if case .session = item.body {
                // Sessions remain `running` across turns until closed, so skip the turn-like spinner badge.
            } else {
                AgentStateBadge(state: item.state)
            }
            Text(verbatim: timeLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(WNColor.backgroundContentTertiary)
        }
    }
}

struct AgentStateBadge: View {
    let state: AgentItemState

    var body: some View {
        HStack(spacing: 4) {
            if state == .running {
                ProgressView().controlSize(.mini)
            }
            Text(state.label)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(foreground)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(background))
        .accessibilityLabel(state.label)
    }

    private var foreground: Color {
        switch state {
        case .failed: WNColor.intentionErrorContent
        case .waiting: WNColor.intentionWarningContent
        default: WNColor.backgroundContentSecondary
        }
    }

    private var background: Color {
        switch state {
        case .failed: WNColor.intentionErrorBackground
        case .waiting: WNColor.intentionWarningBackground
        default: WNColor.fillTertiary
        }
    }
}

/// This account's presses on the item, pending until a version settles them, and who answered.
struct AgentRequestStatusList: View {
    let requests: [AgentRequestStatus]
    let answeredBy: String?

    var body: some View {
        let pending = requests.filter { !$0.isSettled }
        if !pending.isEmpty || answeredBy != nil {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(pending, id: \.idHex) { request in
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(
                            String(
                                format: L10n.string("You sent “%@”. Waiting for the agent…"),
                                request.label))
                    }
                }
                if let answeredBy, pending.isEmpty {
                    Label(
                        String(format: L10n.string("Answered by %@"), answeredBy),
                        systemImage: "checkmark.circle"
                    )
                }
            }
            .font(.caption)
            .foregroundStyle(WNColor.backgroundContentSecondary)
        }
    }
}

// MARK: - Bodies

private struct AgentItemBodyView: View {
    let message: MessageItem
    let item: AgentItem
    let actions: AgentRowActions

    var body: some View {
        switch item.body {
        case .turn(let turn):
            AgentTurnBodyView(message: message, item: item, turn: turn, actions: actions)
        case .message:
            AgentPlainText(text: item.text)
        case .reasoning:
            AgentCollapsedText(
                label: L10n.string("Reasoning"),
                text: item.text,
                monospaced: false,
                onCopy: { actions.copyText($0) }
            )
        case .tool(let tool):
            AgentToolBodyView(item: item, tool: tool, actions: actions)
        case .approval(let approval):
            AgentApprovalBodyView(message: message, item: item, approval: approval, actions: actions)
        case .question(let question):
            AgentQuestionBodyView(message: message, item: item, question: question, actions: actions)
        case .plan(let plan):
            AgentPlanBodyView(item: item, plan: plan)
        case .task(let task):
            AgentTaskBodyView(message: message, item: item, task: task, actions: actions)
        case .notice(let notice):
            AgentNoticeBodyView(item: item, notice: notice)
        case .error(let error):
            AgentErrorBodyView(item: item, error: error)
        case .session(let session):
            AgentSessionBodyView(item: item, session: session, actions: actions)
        case .unknown:
            AgentPlainText(text: item.text)
        }
    }
}

struct AgentPlainText: View {
    let text: String
    var lineLimit: Int? = 12

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            Text(verbatim: AgentItemPresentation.bounded(trimmed))
                .font(.callout)
                .foregroundStyle(WNColor.backgroundContentPrimary)
                .lineLimit(lineLimit)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Text that starts collapsed: reasoning, command output, a diff.
struct AgentCollapsedText: View {
    let label: String
    let text: String
    var monospaced = true
    var note: String?
    /// Copies the full, untruncated `text` concealed from clipboard history.
    var onCopy: (@MainActor @Sendable (String) -> Void)?
    @State private var isExpanded = false
    @State private var copyConfirmation = CopyConfirmation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if !text.isEmpty {
            DisclosureGroup(isExpanded: $isExpanded) {
                VStack(alignment: .leading, spacing: 4) {
                    // Bounded at 360 points, so long output scrolls down as well as across.
                    ScrollView(monospaced ? [.horizontal, .vertical] : .vertical) {
                        Text(verbatim: AgentItemPresentation.bounded(text))
                            .font(monospaced ? .system(.caption, design: .monospaced) : .callout)
                            .foregroundStyle(WNColor.backgroundContentPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: monospaced, vertical: true)
                            .frame(maxWidth: monospaced ? nil : .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 360)
                    .background(RoundedRectangle(cornerRadius: 6).fill(WNColor.fillQuaternary))
                    if let note {
                        Text(verbatim: note)
                            .font(.caption)
                            .foregroundStyle(WNColor.intentionWarningContent)
                    }
                }
                .padding(.top, 4)
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                    if let onCopy {
                        Spacer(minLength: 8)
                        Button {
                            onCopy(text)
                            copyConfirmation.confirm(reduceMotion: reduceMotion)
                            AccessibilityNotification.Announcement(L10n.string("Copied")).post()
                        } label: {
                            Label(
                                copyConfirmation.isConfirming ? L10n.string("Copied") : L10n.string("Copy"),
                                systemImage: copyConfirmation.isConfirming ? "checkmark" : "doc.on.doc"
                            )
                            .font(.caption)
                            .foregroundStyle(
                                copyConfirmation.isConfirming
                                    ? WNColor.intentionSuccessContent : WNColor.backgroundContentSecondary
                            )
                            .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .help(L10n.string("Copy"))
                        .accessibilityLabel(L10n.string("Copy"))
                    }
                }
            }
            .onDisappear {
                copyConfirmation.reset()
            }
        }
    }
}

private struct AgentMonospacedLine: View {
    let text: String
    var lineLimit = 3

    var body: some View {
        Text(verbatim: text)
            .font(.system(.callout, design: .monospaced))
            .foregroundStyle(WNColor.backgroundContentPrimary)
            .lineLimit(lineLimit)
            .textSelection(.enabled)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(WNColor.fillQuaternary))
    }
}

private struct AgentDetailLine: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(WNColor.backgroundContentTertiary)
            .lineLimit(2)
    }
}

private struct AgentTurnBodyView: View {
    let message: MessageItem
    let item: AgentItem
    let turn: AgentTurnBody
    let actions: AgentRowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let summary = AgentItemPresentation.turnSummary(item: item, turn: turn) {
                AgentDetailLine(text: summary)
            }
            AgentPlainText(text: item.text, lineLimit: 4)
            if item.state == .running, actions.canInterrupt(item.agentAccountIdHex) {
                AgentStopButton(item: item, actions: actions)
            }
        }
    }
}

struct AgentStopButton: View {
    let item: AgentItem
    let actions: AgentRowActions
    var isPending = false

    private var request: AgentRequest {
        AgentRequest(
            agentAccountIdHex: item.agentAccountIdHex,
            targetEventIdHex: item.firstEventIdHex,
            action: .interrupt,
            content: L10n.string("Stop")
        )
    }

    private var isDisabled: Bool {
        isPending || actions.isSending(request)
    }

    var body: some View {
        Button {
            actions.send(request)
        } label: {
            Image(systemName: "stop.circle.fill")
                .font(.title3)
                .foregroundStyle(isDisabled ? WNColor.backgroundContentTertiary : WNColor.backgroundContentPrimary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(L10n.string("Stop the agent’s turn"))
        .accessibilityLabel(L10n.string("Stop"))
        .accessibilityIdentifier("agent.stopButton")
    }
}

private struct AgentToolBodyView: View {
    let item: AgentItem
    let tool: AgentToolBody
    let actions: AgentRowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch tool.kind {
            case "command",
                "read" where tool.command != nil:
                if let command = tool.command { AgentMonospacedLine(text: command) }
                if let cwd = tool.cwd { AgentDetailLine(text: cwd) }
            case "edit":
                ForEach(Array((tool.changes ?? []).enumerated()), id: \.offset) { _, change in
                    AgentDetailLine(text: AgentItemPresentation.changeLine(change))
                }
                if tool.changes?.isEmpty ?? true { AgentPlainText(text: item.text, lineLimit: 3) }
            case "search":
                AgentMonospacedLine(text: tool.query ?? item.text)
            case "read":
                AgentMonospacedLine(text: tool.path ?? item.text)
            default:
                if let name = tool.name, !name.isEmpty { AgentDetailLine(text: name) }
                AgentPlainText(text: item.text, lineLimit: 3)
            }
            if let detail = AgentItemPresentation.toolResultLine(tool) {
                AgentDetailLine(text: detail)
            }
            if let error = tool.error, !error.isEmpty {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(WNColor.intentionErrorContent)
                    .lineLimit(4)
            }
            if tool.kind == "edit", let diff = AgentItemPresentation.diff(tool) {
                AgentCollapsedText(
                    label: L10n.string("Diff"),
                    text: diff,
                    note: AgentItemPresentation.diffCutNote(item),
                    onCopy: { actions.copyText($0) }
                )
            }
            if let input = tool.input, !input.isEmpty, tool.kind != "command" {
                AgentCollapsedText(label: L10n.string("Input"), text: input, onCopy: { actions.copyText($0) })
            }
            if let output = tool.output, !output.isEmpty {
                AgentCollapsedText(
                    label: L10n.string("Output"),
                    text: output,
                    note: AgentItemPresentation.outputCutNote(item, tool),
                    onCopy: { actions.copyText($0) }
                )
            } else if let note = AgentItemPresentation.outputCutNote(item, tool) {
                AgentDetailLine(text: note)
            }
        }
    }
}

private struct AgentApprovalBodyView: View {
    let message: MessageItem
    let item: AgentItem
    let approval: AgentApprovalBody
    let actions: AgentRowActions

    var body: some View {
        let hasPending = message.agent?.requests.contains { !$0.isSettled } ?? false
        VStack(alignment: .leading, spacing: 8) {
            if item.state == .waiting {
                AgentMonospacedLine(text: AgentItemPresentation.bounded(item.text), lineLimit: 8)
                if let waitingFor = message.agent?.waitingForText {
                    AgentCaption(text: waitingFor, systemImage: "person.2")
                }
                AgentChoiceButtons(
                    item: item, choices: approval.choices, actions: actions, isDisabled: hasPending)
            } else {
                AgentPlainText(text: item.text, lineLimit: 4)
            }
        }
    }
}

private struct AgentChoiceButtons: View {
    let item: AgentItem
    let choices: [AgentChoice]
    let actions: AgentRowActions
    let isDisabled: Bool

    var body: some View {
        // Wraps onto as many lines as the labels need: Codex offers four, some long.
        AgentFlowLayout(spacing: 6) {
            ForEach(choices) { choice in
                let request = AgentRequest(
                    agentAccountIdHex: item.agentAccountIdHex,
                    targetEventIdHex: item.firstEventIdHex,
                    action: .choice(choice.id),
                    content: choice.label
                )
                Button(role: choice.effect == "deny" ? .destructive : nil) {
                    actions.send(request)
                } label: {
                    Text(verbatim: choice.label)
                        .lineLimit(2)
                }
                .wnSecondaryButtonStyle()
                .controlSize(.regular)
                .disabled(isDisabled || actions.isSending(request))
            }
        }
    }
}

private struct AgentQuestionBodyView: View {
    let message: MessageItem
    let item: AgentItem
    let question: AgentQuestionBody
    let actions: AgentRowActions

    var body: some View {
        if item.state == .waiting {
            if question.asksSecret && !actions.canAnswerSecret {
                VStack(alignment: .leading, spacing: 6) {
                    AgentQuestionList(question: question)
                    Label(
                        L10n.string("This asks for a secret, and others read this chat. Answer it at the terminal."),
                        systemImage: "lock"
                    )
                    .font(.callout)
                    .foregroundStyle(WNColor.intentionWarningContent)
                }
            } else if question.answeredByMessage {
                VStack(alignment: .leading, spacing: 6) {
                    AgentQuestionList(question: question)
                    Label(
                        actions.isDirectChat
                            ? L10n.string("Reply with a message: the agent takes your next one.")
                            : L10n.string(
                                "Reply with a message that mentions the agent: in a group it hears only those."),
                        systemImage: "text.bubble"
                    )
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let waitingFor = message.agent?.waitingForText {
                        AgentCaption(text: waitingFor, systemImage: "person.2")
                    }
                    AgentQuestionForm(
                        item: item,
                        question: question,
                        actions: actions,
                        isDisabled: message.agent?.requests.contains { !$0.isSettled } ?? false
                    )
                    // An answer is for the question as it was asked. Once the agent edits it, nothing
                    // picked or typed before may go out: a secret would reach the whole chat.
                    .id(question)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                AgentQuestionList(question: question)
                AgentPlainText(text: item.text, lineLimit: 4)
            }
        }
    }
}

/// The questions and their options, read only.
private struct AgentQuestionList: View {
    let question: AgentQuestionBody

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(question.questions) { asked in
                VStack(alignment: .leading, spacing: 2) {
                    AgentAskedHeading(asked: asked)
                    ForEach(asked.offered) { option in
                        Text(verbatim: "• \(option.label)")
                            .font(.callout)
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                    }
                }
            }
        }
    }
}

private struct AgentAskedHeading: View {
    let asked: AgentAsked

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let header = asked.header, !header.isEmpty {
                Text(verbatim: header)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(WNColor.backgroundContentTertiary)
            }
            HStack(spacing: 4) {
                if asked.isSecret {
                    Image(systemName: "lock.fill").font(.caption)
                }
                Text(verbatim: asked.text)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(WNColor.backgroundContentPrimary)
                    .textSelection(.enabled)
            }
        }
    }
}

/// Options to pick, or a box to type in, for each question, and one Send for them all.
private struct AgentQuestionForm: View {
    let item: AgentItem
    let question: AgentQuestionBody
    let actions: AgentRowActions
    let isDisabled: Bool
    /// Kept by the row alone, so they go when it does.
    @State private var secretAnswers: [String: AgentAnswerDraft] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(question.questions) { asked in
                let answer = answer(to: asked)
                VStack(alignment: .leading, spacing: 6) {
                    AgentAskedHeading(asked: asked)
                    if !asked.offered.isEmpty {
                        AgentFlowLayout(spacing: 6) {
                            ForEach(asked.offered) { option in
                                let isOn = answer.wrappedValue.picked.contains(option.id)
                                Toggle(isOn: isPicked(option, for: asked)) {
                                    Text(verbatim: option.label).lineLimit(2)
                                }
                                .toggleStyle(.button)
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .help(option.description ?? "")
                                .accessibilityValue(isOn ? L10n.string("Selected") : "")
                            }
                        }
                    }
                    if asked.takesText {
                        Group {
                            if asked.isSecret {
                                SecureField(L10n.string("Answer"), text: answer.typed)
                                    .wnRoundedField()
                            } else {
                                TextField(L10n.string("Answer"), text: answer.typed, axis: .vertical)
                                    .lineLimit(1...5)
                                    .wnRoundedField()
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                    }
                }
            }
            Button(L10n.string("Send Answer")) {
                actions.send(request)
            }
            .wnPrimaryButtonStyle()
            .disabled(isDisabled || replies.isEmpty || actions.isSending(request))
        }
    }

    private var replies: [AgentQuestionReply] {
        question.questions.compactMap { asked in
            let answer = answer(to: asked).wrappedValue
            let options = asked.offered.map(\.id).filter(answer.picked.contains)
            let isBlank = answer.typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let text = asked.takesText && !isBlank ? answer.typed : nil
            guard !options.isEmpty || text != nil else { return nil }
            return AgentQuestionReply(question: asked.id, options: options, text: text)
        }
    }

    private var request: AgentRequest {
        AgentRequest(
            agentAccountIdHex: item.agentAccountIdHex,
            targetEventIdHex: item.firstEventIdHex,
            action: .questions(replies),
            // Never the answer itself: a secret one would reach every member.
            content: L10n.string("Answered"),
            containsSecret: question.asksSecret
        )
    }

    private func answer(to asked: AgentAsked) -> Binding<AgentAnswerDraft> {
        Binding(
            get: {
                let answers = asked.isSecret ? secretAnswers : actions.answerDrafts[item, question]
                return answers[asked.id] ?? AgentAnswerDraft()
            },
            set: { answer in
                if asked.isSecret {
                    secretAnswers[asked.id] = answer
                } else {
                    actions.answerDrafts[item, question][asked.id] = answer
                }
            }
        )
    }

    private func isPicked(_ option: AgentOffered, for asked: AgentAsked) -> Binding<Bool> {
        let picked = answer(to: asked).picked
        return Binding(
            get: { picked.wrappedValue.contains(option.id) },
            set: { isOn in
                var selection = asked.allowsMultiple ? picked.wrappedValue : []
                if isOn { selection.insert(option.id) } else { selection.remove(option.id) }
                picked.wrappedValue = selection
            }
        )
    }
}

private struct AgentPlanBodyView: View {
    let item: AgentItem
    let plan: AgentPlanBody
    @State private var isExpanded = false

    private static let inlineLimit = 5
    private static let collapsedPreviewCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let entries = plan.entries, !entries.isEmpty {
                if entries.count <= Self.inlineLimit {
                    ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                        AgentPlanEntryRow(entry: entry)
                    }
                } else {
                    ForEach(Array(entries.prefix(Self.collapsedPreviewCount).enumerated()), id: \.offset) { _, entry in
                        AgentPlanEntryRow(entry: entry)
                    }
                    let remaining = Array(entries.dropFirst(Self.collapsedPreviewCount))
                    DisclosureGroup(isExpanded: $isExpanded) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(remaining.enumerated()), id: \.offset) { _, entry in
                                AgentPlanEntryRow(entry: entry)
                            }
                        }
                        .padding(.top, 4)
                    } label: {
                        Text(String(format: L10n.string("Show %@ steps"), String(remaining.count)))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(WNColor.backgroundContentSecondary)
                    }
                }
            } else {
                AgentPlainText(text: plan.text ?? item.text)
            }
        }
    }
}

private struct AgentPlanEntryRow: View {
    let entry: AgentPlanEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: AgentItemPresentation.planSymbol(entry.state))
                .foregroundStyle(WNColor.backgroundContentSecondary)
            Text(verbatim: entry.text)
                .font(.callout)
                .strikethrough(entry.state == "done", color: WNColor.backgroundContentTertiary)
                .foregroundStyle(
                    entry.state == "done"
                        ? WNColor.backgroundContentTertiary : WNColor.backgroundContentPrimary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(AgentItemPresentation.planStateLabel(entry.state))
    }
}

private struct AgentTaskBodyView: View {
    let message: MessageItem
    let item: AgentItem
    let task: AgentTaskBody
    let actions: AgentRowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AgentPlainText(text: task.description ?? item.text, lineLimit: 4)
            if item.state.isOpen {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(message.sentAt))
                    if elapsed >= 5 {
                        AgentDetailLine(
                            text: String(
                                format: L10n.string("Running for %@"),
                                AgentItemPresentation.elapsedText(seconds: elapsed)))
                    }
                }
            }
            if let usage = task.usage, let line = AgentItemPresentation.usageLine(usage) {
                AgentDetailLine(text: line)
            }
            if item.isSubagentTask || message.agent?.threadSummary != nil {
                let summary = message.agent?.threadSummary ?? AgentThreadSummary()
                HStack(spacing: 10) {
                    Button {
                        actions.openThread(item.firstEventIdHex)
                    } label: {
                        Label(
                            summary.rowCount == 0
                                ? L10n.string("Open Thread")
                                : String(format: L10n.string("Open Thread (%@)"), String(summary.rowCount)),
                            systemImage: "bubble.left.and.text.bubble.right"
                        )
                    }
                    .controlSize(.small)
                    if item.state == .running, actions.canInterrupt(item.agentAccountIdHex) {
                        AgentStopButton(item: item, actions: actions)
                    }
                }
                if !summary.waiting.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(L10n.string("Needs you in this subagent’s thread"), systemImage: "exclamationmark.bubble")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(WNColor.intentionWarningContent)
                        ForEach(summary.waiting) { waiting in
                            if let waitingItem = waiting.agent?.item {
                                AgentItemRow(
                                    message: waiting,
                                    item: waitingItem,
                                    timeLabel: "",
                                    actions: actions,
                                    isNested: true
                                )
                            }
                        }
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(WNColor.intentionWarningBackground))
                }
            }
        }
    }
}

private struct AgentNoticeBodyView: View {
    let item: AgentItem
    let notice: AgentNoticeBody

    var body: some View {
        if notice.kind == "refused" {
            Label {
                Text(verbatim: AgentItemPresentation.refusedLine(item: item, notice: notice))
            } icon: {
                Image(systemName: "hand.raised")
            }
            .font(.callout)
            .foregroundStyle(WNColor.backgroundContentPrimary)
            .lineLimit(3)
        } else if notice.kind == "status", let liveness = notice.liveness {
            AgentLivenessBadge(liveness: liveness, showsDetail: true)
        } else {
            Text(verbatim: AgentItemPresentation.oneLine(item.text))
                .font(.callout)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .lineLimit(1)
                .help(item.text)
        }
    }
}

private struct AgentErrorBodyView: View {
    let item: AgentItem
    let error: AgentErrorBody

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: AgentItemPresentation.bounded(item.text.isEmpty ? item.title : item.text))
                .font(.callout)
                .foregroundStyle(WNColor.intentionErrorContent)
                .textSelection(.enabled)
            if let line = AgentItemPresentation.errorDetail(error) {
                AgentDetailLine(text: line)
            }
        }
    }
}

/// Live liveness indicator computed from a core `status` notice (`D-199`).
struct AgentLivenessBadge: View {
    let liveness: AgentLiveness
    var showsDetail = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let state = liveness.effectiveState(at: context.date)
            let label = AgentItemPresentation.livenessLabel(for: liveness, at: context.date)
            let detail = AgentItemPresentation.livenessDetail(for: liveness, at: context.date)
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor(for: state))
                    .frame(width: 7, height: 7)
                Text(verbatim: label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(textColor(for: state))
                    .lineLimit(1)
                if showsDetail {
                    Text(verbatim: "· \(detail)")
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentTertiary)
                        .lineLimit(1)
                }
            }
            .help(detail)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(label), \(detail)")
        }
    }

    private func dotColor(for state: AgentLiveness.EffectiveState) -> Color {
        switch state {
        case .running: WNColor.intentionSuccessContent
        case .stale: WNColor.intentionWarningContent
        case .stopped: WNColor.backgroundContentTertiary
        }
    }

    private func textColor(for state: AgentLiveness.EffectiveState) -> Color {
        switch state {
        case .running: WNColor.backgroundContentSecondary
        case .stale: WNColor.intentionWarningContent
        case .stopped: WNColor.backgroundContentTertiary
        }
    }
}

/// Compact or detailed context-window meter (`D-198`).
struct AgentContextMeterView: View {
    let context: AgentSessionContext
    var compact = true

    var body: some View {
        if let fraction = context.fillFraction,
            let percent = context.fillPercent,
            let detail = AgentItemPresentation.contextTokenDetail(context)
        {
            let fillColor: Color =
                percent >= 85 ? WNColor.intentionWarningContent : WNColor.backgroundContentSecondary
            if compact {
                HStack(spacing: 5) {
                    AgentProgressBar(fraction: fraction, fillColor: fillColor, minFillWidth: 3)
                        .frame(width: 28, height: 5)
                    Text(verbatim: "\(percent)%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(fillColor)
                        .lineLimit(1)
                }
                .help(detail)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(AgentItemPresentation.contextPercentageText(context) ?? "\(percent)%")
                .accessibilityValue(detail)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(verbatim: AgentItemPresentation.contextPercentageText(context) ?? "\(percent)%")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(fillColor)
                        Spacer(minLength: 4)
                        Text(verbatim: detail)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(WNColor.backgroundContentTertiary)
                    }
                    AgentProgressBar(fraction: fraction, fillColor: fillColor, minFillWidth: 4)
                        .frame(height: 5)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(AgentItemPresentation.contextPercentageText(context) ?? "\(percent)%")
                .accessibilityValue(detail)
            }
        }
    }
}

private struct AgentProgressBar: View {
    let fraction: Double
    let fillColor: Color
    let minFillWidth: CGFloat

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.14))
                Capsule()
                    .fill(fillColor)
                    .frame(width: max(minFillWidth, proxy.size.width * fraction))
            }
        }
    }
}

/// The session's settings, permissions, capabilities, actions and slash commands, kept compact.
private struct AgentSessionBodyView: View {
    let item: AgentItem
    let session: AgentSessionBody
    let actions: AgentRowActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AgentSessionControls(item: item, session: session, actions: actions)
            if let commands = session.commands, !commands.isEmpty {
                AgentSlashCommandsView(
                    commands: commands, agentAccountIdHex: item.agentAccountIdHex, actions: actions)
            }
        }
    }
}

/// Interactive collapsible list of harness slash commands: clicking one inserts it into the
/// composer draft, while Copy still copies the full list.
struct AgentSlashCommandsView: View {
    let commands: [AgentCommand]
    let agentAccountIdHex: String
    let actions: AgentRowActions
    var onCommandSelected: (() -> Void)?
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 4) {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(commands.enumerated()), id: \.offset) { _, command in
                            Button {
                                actions.insertCommand(command.name, agentAccountIdHex)
                                onCommandSelected?()
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(verbatim: "/\(command.name)")
                                        .font(.system(.caption, design: .monospaced).weight(.medium))
                                        .foregroundStyle(WNColor.backgroundContentPrimary)
                                    if let hint = command.hint, !hint.isEmpty {
                                        Text(verbatim: hint)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(WNColor.backgroundContentTertiary)
                                            .lineLimit(1)
                                    }
                                    if let description = command.description, !description.isEmpty {
                                        Text(verbatim: description)
                                            .font(.caption)
                                            .foregroundStyle(WNColor.backgroundContentSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(String(format: L10n.string("Insert %@"), "/\(command.name)"))
                        }
                    }
                    .padding(4)
                }
                .frame(maxHeight: 200)
                .background(RoundedRectangle(cornerRadius: 6).fill(WNColor.fillQuaternary))
            }
            .padding(.top, 4)
        } label: {
            Text(String(format: L10n.string("Slash commands: %@"), String(commands.count)))
                .font(.caption.weight(.medium))
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .lineLimit(1)
        }
    }
}

/// The session's metadata, context meter, settings, permissions (`D-200`), capabilities (`D-196`),
/// actions and New Session. Shared by the session row and the bottom bar's Session popover.
struct AgentSessionControls: View {
    let item: AgentItem
    let session: AgentSessionBody
    let actions: AgentRowActions

    private var metadataLine: String? {
        var parts: [String] = []
        if let title = session.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            parts.append(title)
        }
        if let label = session.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            parts.append(label)
        }
        let harnessText: String = {
            if let version = session.harness_version, !version.isEmpty {
                return "\(item.harness) \(version)"
            }
            return item.harness
        }()
        if !harnessText.isEmpty { parts.append(harnessText) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var capabilitiesLine: String? {
        guard let caps = session.capabilities else { return nil }
        var parts: [String] = []
        if let midTurn = AgentItemPresentation.midTurnShortLabel(caps.mid_turn) {
            parts.append(String(format: L10n.string("Mid-turn: %@"), midTurn))
        }
        if let filesIn = AgentItemPresentation.filesInLabel(caps.files_in) {
            parts.append(String(format: L10n.string("Attachments: %@"), filesIn))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var isViewerNonOwner: Bool {
        AgentItemPresentation.isViewerNonOwner(
            ownerAccountIdHex: session.owner,
            localAccountIdHex: actions.localAccountIdHex
        )
    }

    private func canEdit(_ setting: AgentSetting) -> Bool {
        AgentItemPresentation.canEditSetting(
            setting,
            ownerAccountIdHex: session.owner,
            localAccountIdHex: actions.localAccountIdHex
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let metadataLine {
                AgentDetailLine(text: metadataLine)
            }
            if let context = session.context, context.size > 0 {
                AgentContextMeterView(context: context, compact: false)
            }
            let standardSettings = session.standardSettings
            let harnessActions = session.actions ?? []
            AgentFlowLayout(spacing: 6) {
                ForEach(standardSettings) { setting in
                    AgentSettingControl(
                        item: item,
                        setting: setting,
                        canEdit: canEdit(setting),
                        actions: actions
                    )
                }
                ForEach(harnessActions) { action in
                    let request = AgentRequest(
                        agentAccountIdHex: item.agentAccountIdHex,
                        targetEventIdHex: nil,
                        action: .own(action.id),
                        content: action.label
                    )
                    Button(action.label) {
                        actions.send(request)
                    }
                    .disabled(actions.isSending(request))
                    .help(action.description ?? "")
                    .controlSize(.small)
                }
                let newSessionRequest = AgentRequest(
                    agentAccountIdHex: item.agentAccountIdHex,
                    targetEventIdHex: nil,
                    action: .newSession,
                    content: L10n.string("New session")
                )
                Button {
                    actions.send(newSessionRequest)
                } label: {
                    Label(L10n.string("New Session"), systemImage: "arrow.counterclockwise")
                }
                .disabled(actions.isSending(newSessionRequest))
                .controlSize(.small)
            }
            let permissionSettings = session.permissionSettings
            let rightsLines =
                session.rights.map {
                    AgentItemPresentation.rightsSummaryLines(
                        $0, ownerAccountIdHex: session.owner, localAccountIdHex: actions.localAccountIdHex)
                } ?? []
            if !permissionSettings.isEmpty || !rightsLines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.string("Permissions"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                    if !permissionSettings.isEmpty {
                        AgentFlowLayout(spacing: 6) {
                            ForEach(permissionSettings) { setting in
                                AgentSettingControl(
                                    item: item,
                                    setting: setting,
                                    canEdit: canEdit(setting),
                                    actions: actions
                                )
                            }
                        }
                    }
                    if !rightsLines.isEmpty {
                        AgentDetailLine(text: rightsLines.joined(separator: " · "))
                    }
                    if !permissionSettings.isEmpty, isViewerNonOwner {
                        AgentDetailLine(text: L10n.string("Only the owner can change chat permissions."))
                    }
                }
            }
            if let capabilitiesLine {
                AgentDetailLine(text: capabilitiesLine)
            }
        }
    }
}

/// Renders an agent setting as an interactive menu/editor when the viewer can change it, or as a
/// non-interactive read-only value when `owner_only` restricts it to the session owner.
struct AgentSettingControl: View {
    let item: AgentItem
    let setting: AgentSetting
    let canEdit: Bool
    let actions: AgentRowActions

    var body: some View {
        if canEdit {
            AgentSettingMenu(item: item, setting: setting, actions: actions)
        } else {
            AgentReadOnlySettingValue(setting: setting)
        }
    }
}

/// Non-interactive display for an `owner_only` setting viewed by someone other than the agent's
/// owner. Exposed to VoiceOver as static text carrying the label and current value, never a button.
private struct AgentReadOnlySettingValue: View {
    let setting: AgentSetting

    private var activeDisplay: AgentSettingOptionDisplay? {
        setting.value.map { AgentItemPresentation.settingOptionDisplay(setting: setting, value: $0) }
    }

    private var valueTitle: String {
        activeDisplay?.title ?? "—"
    }

    private var accessibility: (label: String, value: String) {
        AgentItemPresentation.readOnlySettingAccessibility(for: setting)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(setting.label): \(valueTitle)")
                .font(.caption)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(WNColor.fillQuaternary)
                )
                .help(AgentItemPresentation.readOnlySettingHelpText(for: setting))

            if let subtitle = activeDisplay?.parameterSubtitle {
                Text(verbatim: subtitle)
                    .font(.caption2)
                    .foregroundStyle(WNColor.backgroundContentTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(Text(verbatim: accessibility.label))
        .accessibilityValue(Text(verbatim: accessibility.value))
        .accessibilityIdentifier("agent.setting.readonly.\(setting.id)")
    }
}

private struct AgentSettingMenu: View {
    let item: AgentItem
    let setting: AgentSetting
    let actions: AgentRowActions
    @State private var isEditing = false
    @State private var draft = ""

    private var activeDisplay: AgentSettingOptionDisplay? {
        setting.value.map { AgentItemPresentation.settingOptionDisplay(setting: setting, value: $0) }
    }

    private var helpText: String {
        var parts: [String] = []
        if let subtitle = activeDisplay?.parameterSubtitle {
            parts.append(subtitle)
        }
        if setting.approve == true {
            parts.append(L10n.string("Changing this needs the right to approve"))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let title = "\(setting.label): \(activeDisplay?.title ?? "—")"
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if let options = setting.options, !options.isEmpty {
                    Menu {
                        ForEach(options, id: \.self) { option in
                            let display = AgentItemPresentation.settingOptionDisplay(setting: setting, value: option)
                            Toggle(
                                isOn: Binding(
                                    get: { option == setting.value },
                                    set: { _ in send(option) }
                                )
                            ) {
                                Text(verbatim: display.title)
                                if let subtitle = display.parameterSubtitle {
                                    Text(verbatim: subtitle)
                                }
                            }
                        }
                    } label: {
                        Text(verbatim: title)
                    }
                    .menuStyle(.button)
                } else {
                    Button {
                        draft = setting.value ?? ""
                        isEditing = true
                    } label: {
                        Text(verbatim: title)
                    }
                    .popover(isPresented: $isEditing) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: setting.label).font(.headline)
                            TextField(setting.label, text: $draft)
                                .wnRoundedField()
                                .frame(minWidth: 220)
                                .onSubmit(submitDraft)
                            HStack {
                                Spacer()
                                Button(L10n.string("Cancel")) { isEditing = false }
                                Button(L10n.string("Set"), action: submitDraft)
                                    .keyboardShortcut(.defaultAction)
                                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                            }
                        }
                        .padding(12)
                    }
                }
            }
            .controlSize(.small)
            .help(helpText)

            if let subtitle = activeDisplay?.parameterSubtitle {
                Text(verbatim: subtitle)
                    .font(.caption2)
                    .foregroundStyle(WNColor.backgroundContentTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 2)
            }
        }
    }

    private func submitDraft() {
        let value = draft.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        isEditing = false
        send(value)
    }

    private func send(_ value: String) {
        actions.send(AgentItemPresentation.setSettingRequest(item: item, setting: setting, rawValue: value))
    }
}

/// Lays its children out left to right, wrapping onto new lines.
struct AgentFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let added = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if added > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row(indices: [index], width: size.width, height: size.height)
            } else {
                current.indices.append(index)
                current.width = added
                current.height = max(current.height, size.height)
            }
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

#if DEBUG
    #Preview("Agent items") {
        let actions = AgentRowActions.inert
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(AgentPreviewFixtures.transcript.mainItems) { row in
                    if let item = row.message.agent?.item {
                        AgentItemRow(message: row.message, item: item, timeLabel: "14:02", actions: actions)
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 720, height: 900)
    }

    #Preview("Agent status badges and commands") {
        VStack(alignment: .leading, spacing: 12) {
            AgentLivenessBadge(
                liveness: AgentLiveness(
                    status: "running", updated_at: UInt64(Date.now.timeIntervalSince1970), heartbeat_secs: 60),
                showsDetail: true
            )
            AgentContextMeterView(context: AgentSessionContext(used: 120_000, size: 200_000), compact: true)
            AgentContextMeterView(context: AgentSessionContext(used: 180_000, size: 200_000), compact: false)
            AgentSlashCommandsView(
                commands: [
                    AgentCommand(name: "review", description: "Review local changes", hint: "[path]"),
                    AgentCommand(name: "compact", description: "Compact conversation", hint: ""),
                ],
                agentAccountIdHex: AgentPreviewFixtures.agent,
                actions: .inert
            )
        }
        .padding(16)
        .frame(width: 360)
    }

    #Preview("Agent settings editable vs read-only") {
        let record = AgentPreviewFixtures.record(
            id: AgentPreviewFixtures.eventId(99),
            event: ["type": "session", "state": "done", "title": "Session", "body": [:]]
        )
        let ownerOnlySetting = AgentSetting(
            id: "answers",
            label: "Answers in this group",
            value: "mentions",
            options: ["mentions", "all"],
            option_labels: ["mentions": "Mentions", "all": "All messages"],
            owner_only: true
        )
        let unrestrictedSetting = AgentSetting(
            id: "model",
            label: "Model",
            value: "claude-opus",
            options: ["claude-opus", "claude-sonnet"],
            owner_only: false
        )
        VStack(alignment: .leading, spacing: 10) {
            if let item = MessageAgentContext.make(record: record)?.item {
                AgentSettingControl(item: item, setting: ownerOnlySetting, canEdit: true, actions: .inert)
                AgentSettingControl(item: item, setting: ownerOnlySetting, canEdit: false, actions: .inert)
                AgentSettingControl(item: item, setting: unrestrictedSetting, canEdit: true, actions: .inert)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
#endif

#Preview("Read-only agent setting") {
    VStack(alignment: .leading, spacing: 8) {
        AgentReadOnlySettingValue(
            setting: AgentSetting(
                id: "answers",
                label: "Answers in this group",
                value: "mentions",
                options: ["mentions", "all"],
                option_labels: ["mentions": "Mentions", "all": "All messages"],
                owner_only: true
            )
        )
        AgentReadOnlySettingValue(
            setting: AgentSetting(
                id: "model",
                label: "Model",
                value: "grok[reasoning_effort=high]",
                option_labels: ["grok[reasoning_effort=high]": "grok-4.7"],
                owner_only: true
            )
        )
    }
    .padding(16)
}
