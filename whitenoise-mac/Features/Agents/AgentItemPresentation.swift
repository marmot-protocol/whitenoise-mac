import Foundation

/// The words and symbols an agent row draws from its item. Pure, so tests can read them.
nonisolated enum AgentItemPresentation {
    /// The most of any one text a row lays out; the disclosure’s Copy action still copies the full text.
    static let maxDisplayedCharacters = 20_000

    static func bounded(_ text: String) -> String {
        guard text.count > maxDisplayedCharacters else { return text }
        return String(text.prefix(maxDisplayedCharacters)) + "…"
    }

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    static func title(for item: AgentItem) -> String {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        return L10n.string("Agent activity")
    }

    static func systemImage(for item: AgentItem) -> String {
        switch item.body {
        case .turn: return "arrow.triangle.2.circlepath"
        case .message: return "text.bubble"
        case .reasoning: return "brain"
        case .tool(let tool):
            switch tool.kind {
            case "command": return "terminal"
            case "edit": return "pencil"
            case "read": return "doc.text"
            case "search": return "magnifyingglass"
            case "fetch": return "globe"
            case "mcp": return "puzzlepiece.extension"
            case "subagent": return "person.2"
            default: return "wrench.and.screwdriver"
            }
        case .approval: return "hand.raised"
        case .question: return "questionmark.bubble"
        case .plan: return "checklist"
        case .task: return "person.2"
        case .notice(let notice):
            switch notice.kind {
            case "refused": return "hand.raised.slash"
            case "status": return "waveform.path.ecg"
            default: return "info.circle"
            }
        case .error: return "exclamationmark.triangle"
        case .session: return "slider.horizontal.3"
        case .unknown: return "waveform.path"
        }
    }

    /// Started: who or what started it. Ended: how it ended, how long it took, what it used.
    static func turnSummary(item: AgentItem, turn: AgentTurnBody) -> String? {
        var parts: [String] = []
        if item.state.isOpen {
            switch turn.started_by {
            case "user": parts.append(L10n.string("Started by a message"))
            case "agent": parts.append(L10n.string("Started by the agent"))
            case "control": parts.append(L10n.string("Started by a control"))
            default: break
            }
        } else {
            switch item.state {
            case .done: parts.append(L10n.string("Finished"))
            case .failed: parts.append(L10n.string("Failed"))
            case .cancelled: parts.append(L10n.string("Stopped"))
            case .declined: parts.append(L10n.string("Declined"))
            case .running, .waiting: break
            }
            if let duration = turn.duration_ms { parts.append(durationText(milliseconds: duration)) }
            if let usage = turn.usage, let line = usageLine(usage) { parts.append(line) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func usageLine(_ usage: AgentUsage) -> String? {
        switch (usage.input_tokens, usage.output_tokens) {
        case (let input?, let output?):
            return String(
                format: L10n.string("%@ tokens in, %@ out"), compactNumber(input), compactNumber(output))
        case (let input?, nil):
            return String(format: L10n.string("%@ tokens in"), compactNumber(input))
        case (nil, let output?):
            return String(format: L10n.string("%@ tokens out"), compactNumber(output))
        case (nil, nil):
            return nil
        }
    }

    static func compactNumber(_ value: UInt64) -> String {
        Int(clamping: value).formatted(.number.notation(.compactName))
    }

    static func durationText(milliseconds: UInt64) -> String {
        let duration = Duration.milliseconds(Int64(clamping: milliseconds))
        if milliseconds < 1_000 {
            return duration.formatted(.units(allowed: [.milliseconds], width: .narrow))
        }
        return duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow))
    }

    /// Exit code and duration, once a tool has finished.
    static func toolResultLine(_ tool: AgentToolBody) -> String? {
        var parts: [String] = []
        if let exitCode = tool.exit_code {
            parts.append(String(format: L10n.string("Exit code %@"), String(exitCode)))
        }
        if let duration = tool.duration_ms, duration > 0 { parts.append(durationText(milliseconds: duration)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func changeLine(_ change: AgentToolChange) -> String {
        switch change.change {
        case "add": return String(format: L10n.string("Added %@"), change.path)
        case "delete": return String(format: L10n.string("Deleted %@"), change.path)
        default: return String(format: L10n.string("Changed %@"), change.path)
        }
    }

    static func diff(_ tool: AgentToolBody) -> String? {
        let changes = tool.changes ?? []
        guard !changes.isEmpty else { return nil }
        return changes.map { "--- \($0.path)\n\($0.diff)" }.joined(separator: "\n")
    }

    /// Where the core cut a command's output to fit the 64 KB limit (`cut` tag `output`).
    static func outputCutNote(_ item: AgentItem, _ tool: AgentToolBody) -> String? {
        guard let full = item.cuts["output"] else { return nil }
        let shown = tool.output?.count ?? 0
        return String(
            format: L10n.string("Output cut: showing %@ of %@ characters."), compactNumber(UInt64(shown)),
            compactNumber(full))
    }

    static func diffCutNote(_ item: AgentItem) -> String? {
        if let cut = item.cuts["diffs"] {
            return String(format: L10n.string("Diffs cut to fit: %@"), String(cut))
        }
        if let cut = item.cuts["changes"] {
            return String(format: L10n.string("Only some of %@ changed files are shown."), String(cut))
        }
        return nil
    }

    static func refusedLine(item: AgentItem, notice: AgentNoticeBody) -> String {
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        switch notice.reason {
        case "not_allowed": return L10n.string("Not acted on: not allowed.")
        case "busy": return L10n.string("Not acted on: the agent is busy.")
        case "not_supported": return L10n.string("Not acted on: not supported by this agent.")
        case "no_effect": return L10n.string("Not acted on: it had no effect.")
        default: return L10n.string("Not acted on.")
        }
    }

    static func errorDetail(_ error: AgentErrorBody) -> String? {
        var parts: [String] = []
        if let request = error.request, !request.isEmpty { parts.append(request) }
        if let code = error.code { parts.append(String(format: L10n.string("Code %@"), String(code))) }
        if error.will_retry == true { parts.append(L10n.string("Retrying")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func planSymbol(_ state: String) -> String {
        switch state {
        case "done": "checkmark.circle.fill"
        case "running": "circle.dotted.circle"
        default: "circle"
        }
    }

    static func planStateLabel(_ state: String) -> String {
        switch state {
        case "done": L10n.string("Done")
        case "running": L10n.string("Running")
        default: L10n.string("Not started")
        }
    }

    static func contextPercentageText(_ context: AgentSessionContext) -> String? {
        guard let percent = context.fillPercent else { return nil }
        return String(format: L10n.string("Context: %@%%"), String(percent))
    }

    static func contextTokenDetail(_ context: AgentSessionContext) -> String? {
        guard context.size > 0 else { return nil }
        return String(
            format: L10n.string("%@ / %@ tokens"),
            compactNumber(context.used),
            compactNumber(context.size)
        )
    }

    static func livenessLabel(for liveness: AgentLiveness, at now: Date = .now) -> String {
        switch liveness.effectiveState(at: now) {
        case .running: return L10n.string("Online")
        case .stopped: return L10n.string("Offline")
        case .stale: return L10n.string("Not responding")
        }
    }

    static func livenessDetail(for liveness: AgentLiveness, at now: Date = .now) -> String {
        let elapsed = max(0, now.timeIntervalSince(liveness.updatedAtDate))
        let formatted = elapsedText(seconds: elapsed)
        return String(format: L10n.string("Last seen %@"), formatted)
    }

    static func elapsedText(seconds: TimeInterval) -> String {
        let clamped = max(0, Int64(seconds.rounded()))
        if clamped < 60 {
            return Duration.seconds(clamped).formatted(.units(allowed: [.seconds], width: .narrow))
        }
        if clamped < 3_600 {
            return Duration.seconds(clamped).formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
        }
        return Duration.seconds(clamped).formatted(.units(allowed: [.hours, .minutes], width: .narrow))
    }

    static func midTurnRunningHint(_ midTurn: String?) -> String? {
        switch midTurn {
        case "restart": return L10n.string("Sending a message restarts this turn")
        case "queue": return L10n.string("Messages wait until this turn finishes")
        default: return nil
        }
    }

    static func midTurnShortLabel(_ midTurn: String?) -> String? {
        switch midTurn {
        case "fold": return L10n.string("Folds into turn")
        case "restart": return L10n.string("Restarts turn")
        case "queue": return L10n.string("Queues until done")
        default: return nil
        }
    }

    static func filesInLabel(_ filesIn: String?) -> String? {
        switch filesIn {
        case "none": return L10n.string("Text only")
        case "images": return L10n.string("Images only")
        case "any": return L10n.string("Any file")
        default: return nil
        }
    }

    /// Builds the `kind 1202` `set` control for `setting`: always sends `rawValue` on the wire
    /// while rendering the human-readable display title in the plain-text fallback `content`.
    static func setSettingRequest(item: AgentItem, setting: AgentSetting, rawValue: String) -> AgentRequest {
        let display = settingOptionDisplay(setting: setting, value: rawValue)
        return AgentRequest(
            agentAccountIdHex: item.agentAccountIdHex,
            targetEventIdHex: nil,
            action: .set(setting: setting.id, value: rawValue),
            content: "\(setting.label): \(display.title)"
        )
    }

    /// Whether the viewer is known not to be the session's stated owner. Returns `false` when the
    /// agent does not state an owner (or when no local account id is supplied).
    static func isViewerNonOwner(
        ownerAccountIdHex: String?,
        localAccountIdHex: String
    ) -> Bool {
        guard let owner = ownerAccountIdHex?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            !owner.isEmpty
        else { return false }
        let local = localAccountIdHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !local.isEmpty else { return false }
        return owner != local
    }

    /// Whether `localAccountIdHex` can change `setting` in a session owned by `ownerAccountIdHex`.
    ///
    /// Settings marked `owner_only` are read-only for everyone except the stated owner. Settings
    /// without `owner_only`, and sessions without a stated owner, remain editable as before.
    static func canEditSetting(
        _ setting: AgentSetting,
        ownerAccountIdHex: String?,
        localAccountIdHex: String
    ) -> Bool {
        guard setting.owner_only else { return true }
        return !isViewerNonOwner(
            ownerAccountIdHex: ownerAccountIdHex,
            localAccountIdHex: localAccountIdHex
        )
    }

    /// Accessibility label and value for a read-only agent setting so VoiceOver announces it as a
    /// static setting value (never as a button).
    static func readOnlySettingAccessibility(for setting: AgentSetting) -> (label: String, value: String) {
        let display = setting.value.map { settingOptionDisplay(setting: setting, value: $0) }
        let title = display?.title ?? "—"
        if let subtitle = display?.parameterSubtitle, !subtitle.isEmpty {
            return (label: setting.label, value: "\(title), \(subtitle)")
        }
        return (label: setting.label, value: title)
    }

    /// Complete tooltip text for a read-only agent setting so sighted users can inspect long
    /// values that truncate on a single line.
    static func readOnlySettingHelpText(for setting: AgentSetting) -> String {
        let display = setting.value.map { settingOptionDisplay(setting: setting, value: $0) }
        let title = display?.title ?? "—"
        let base = "\(setting.label): \(title)"
        if let subtitle = display?.parameterSubtitle, !subtitle.isEmpty {
            return "\(base) · \(subtitle)"
        }
        return base
    }

    /// Human-readable display title and optional parameter subtitle for a setting option value
    /// (`D-201`); wire value stays unchanged when sending `kind 1202` `set` requests.
    static func settingOptionDisplay(setting: AgentSetting, value: String) -> AgentSettingOptionDisplay {
        if let mapped = setting.option_labels[value]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !mapped.isEmpty
        {
            return setting.optionDisplay(for: value)
        }
        if AgentSessionBody.permissionSettingIds.contains(setting.id) {
            return AgentSettingOptionDisplay(
                title: settingOptionLabel(settingId: setting.id, value: value),
                parameterSubtitle: nil
            )
        }
        return setting.optionDisplay(for: value)
    }

    /// Human-readable display label for a setting option value (wire value stays unchanged).
    static func settingOptionLabel(settingId: String, value: String) -> String {
        guard AgentSessionBody.permissionSettingIds.contains(settingId) else { return value }
        switch value {
        case "default": return L10n.string("Default")
        case "owner": return L10n.string("Owner")
        case "everyone": return L10n.string("Everyone")
        default: return value
        }
    }

    static func rightsSummaryLines(
        _ rights: AgentRights,
        ownerAccountIdHex: String?,
        localAccountIdHex: String
    ) -> [String] {
        var lines: [String] = []
        if let prompt = rights.prompt,
            let text = holdersLabel(prompt, ownerAccountIdHex: ownerAccountIdHex, localAccountIdHex: localAccountIdHex)
        {
            lines.append(String(format: L10n.string("Prompt: %@"), text))
        }
        if let approve = rights.approve,
            let text = holdersLabel(approve, ownerAccountIdHex: ownerAccountIdHex, localAccountIdHex: localAccountIdHex)
        {
            lines.append(String(format: L10n.string("Approve: %@"), text))
        }
        return lines
    }

    private static func holdersLabel(
        _ holders: AgentRightHolders,
        ownerAccountIdHex: String?,
        localAccountIdHex: String
    ) -> String? {
        switch holders {
        case .everyone:
            return L10n.string("Everyone")
        case .members(let ids):
            if ids.isEmpty { return nil }
            let localKey = localAccountIdHex.lowercased()
            let ownerKey = ownerAccountIdHex?.lowercased()
            let labels = ids.map { id -> String in
                if id == localKey { return L10n.string("You") }
                if let ownerKey, id == ownerKey { return L10n.string("Owner") }
                return DisplayText.short(id)
            }
            return ListFormatter.localizedString(byJoining: labels)
        case .unknown:
            return nil
        }
    }

    static func subagentsRunningLabel(count: Int) -> String {
        L10n.plural("%lld subagents running", Int64(count))
    }
}
