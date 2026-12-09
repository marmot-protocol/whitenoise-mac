import Foundation
import SwiftUI

/// The open `/query` the composer is completing right now: the typed text after `/` and the
/// UTF-16 range of the whole `/token` in the field.
nonisolated struct ComposerSlashCommandContext: Equatable, Sendable {
    let query: String
    let tokenRange: NSRange
    /// Whether the character immediately after `tokenRange` is already whitespace, so accepting a
    /// completion doesn't insert a duplicate space.
    let followedByWhitespace: Bool
}

/// The text and optional leading mention marker inserted when the user picks an agent slash command.
nonisolated struct AgentSlashCommandInsertion: Equatable, Sendable {
    let text: String
    /// Present in group chats when the selected agent is not already mentioned in the draft, so
    /// sending canonicalizes the mention (`@npub…` + `p` tag) and `marmot-agent` delivers the
    /// command to that exact agent (`D-075`, `D-031`).
    let mention: ComposerMentionSelection?
}

/// One slash command offered by an agent in the active chat.
nonisolated struct AgentSlashCommandCandidate: Identifiable, Equatable, Sendable {
    let id: String
    let command: AgentCommand
    /// Lowercased hex account id of the agent offering this command.
    let agentAccountIdHex: String
    /// Display name for the offering agent (used for group-chat addressing and multi-agent rows).
    let agentDisplayName: String
    /// Bech32 `npub` for the offering agent, when known.
    let agentNpub: String?
    /// Shown only when two or more agents in the same chat advertise slash commands.
    let agentName: String?

    init(
        id: String,
        command: AgentCommand,
        agentAccountIdHex: String = "",
        agentDisplayName: String = "",
        agentNpub: String? = nil,
        agentName: String?
    ) {
        self.id = id
        self.command = command
        self.agentAccountIdHex = agentAccountIdHex.lowercased()
        self.agentDisplayName = agentDisplayName.isEmpty ? (agentName ?? "") : agentDisplayName
        self.agentNpub = agentNpub
        self.agentName = agentName
    }

    func insertion(
        isDirectChat: Bool,
        followedByWhitespace: Bool,
        existingMentions: [ComposerMentionSelection] = [],
        existingDraft: String = ""
    ) -> AgentSlashCommandInsertion {
        let suffix = followedByWhitespace ? "" : " "
        let commandToken = "/\(command.name)\(suffix)"
        guard !isDirectChat, let npub = agentNpub, !npub.isEmpty else {
            return AgentSlashCommandInsertion(text: commandToken, mention: nil)
        }
        let alreadyMentionsAgent =
            existingMentions.contains { $0.npub.caseInsensitiveCompare(npub) == .orderedSame }
            || existingDraft.localizedCaseInsensitiveContains(npub)
        guard !alreadyMentionsAgent else {
            return AgentSlashCommandInsertion(text: commandToken, mention: nil)
        }
        let label = agentDisplayName.isEmpty ? npub : agentDisplayName
        let handle = "@\(label)"
        let mention = ComposerMentionSelection(
            range: NSRange(location: 0, length: (handle as NSString).length),
            displayText: handle,
            npub: npub
        )
        return AgentSlashCommandInsertion(text: "\(handle) \(commandToken)", mention: mention)
    }
}

/// Pure `/command` query detection and filtering for agent chats.
nonisolated enum AgentSlashCommandQuery {
    nonisolated struct Session: Equatable, Sendable {
        let query: String
        let tokenRange: Range<String.Index>
        let followedByWhitespace: Bool
    }

    /// Active when the draft begins with `/` and the caret sits inside that leading command token
    /// (before any whitespace). Once the user types a space after `/command`, this returns `nil`
    /// so arguments and Return-to-send behave normally.
    static func active(in draft: String, upTo caret: String.Index) -> Session? {
        guard draft.first == "/", caret > draft.startIndex else { return nil }
        let afterSlash = draft.index(after: draft.startIndex)
        let prefix = draft[afterSlash..<caret]
        guard !prefix.contains(where: \.isWhitespace) else { return nil }
        let tokenEnd = draft[caret...].firstIndex(where: \.isWhitespace) ?? draft.endIndex
        let followedByWhitespace = tokenEnd < draft.endIndex && draft[tokenEnd].isWhitespace
        return Session(
            query: String(prefix),
            tokenRange: draft.startIndex..<tokenEnd,
            followedByWhitespace: followedByWhitespace
        )
    }

    /// Collects all slash commands advertised by the chat's agents' current sessions.
    static func candidates(
        from agents: [AgentChatParticipant],
        npubForAccountIdHex: (String) -> String? = { _ in nil }
    ) -> [AgentSlashCommandCandidate] {
        let agentsWithCommands = agents.compactMap { participant -> (AgentChatParticipant, [AgentCommand])? in
            guard let commands = participant.sessionBody?.commands, !commands.isEmpty else { return nil }
            return (participant, commands)
        }
        guard !agentsWithCommands.isEmpty else { return [] }
        let showAgentName = agentsWithCommands.count > 1
        var seen: Set<String> = []
        var result: [AgentSlashCommandCandidate] = []
        for (participant, commands) in agentsWithCommands {
            let npub = npubForAccountIdHex(participant.agentAccountIdHex)
            for command in commands {
                let trimmedName = command.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty else { continue }
                let dedupKey =
                    showAgentName
                    ? "\(participant.agentAccountIdHex)|\(trimmedName.lowercased())"
                    : trimmedName.lowercased()
                guard seen.insert(dedupKey).inserted else { continue }
                let normalized = AgentCommand(
                    name: trimmedName,
                    description: command.description,
                    hint: command.hint
                )
                result.append(
                    AgentSlashCommandCandidate(
                        id: dedupKey,
                        command: normalized,
                        agentAccountIdHex: participant.agentAccountIdHex,
                        agentDisplayName: participant.displayName,
                        agentNpub: npub,
                        agentName: showAgentName ? participant.displayName : nil
                    )
                )
            }
        }
        return result
    }

    /// Filters and ranks `candidates` against the text typed after `/`.
    static func filter(
        _ candidates: [AgentSlashCommandCandidate],
        matching rawQuery: String
    ) -> [AgentSlashCommandCandidate] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return candidates }
        var exact: [AgentSlashCommandCandidate] = []
        var prefix: [AgentSlashCommandCandidate] = []
        var substring: [AgentSlashCommandCandidate] = []
        var descriptionMatch: [AgentSlashCommandCandidate] = []
        for candidate in candidates {
            let name = candidate.command.name.lowercased()
            if name == query {
                exact.append(candidate)
            } else if name.hasPrefix(query) {
                prefix.append(candidate)
            } else if name.contains(query) {
                substring.append(candidate)
            } else if candidate.command.description?.lowercased().contains(query) == true {
                descriptionMatch.append(candidate)
            }
        }
        return exact + prefix + substring + descriptionMatch
    }
}

/// Floating autocomplete picker above the composer while typing `/…` in an agent chat.
/// Mirrors `ComposerMentionPicker`'s surface, spacing, keyboard highlight, and scrolling.
struct ComposerSlashCommandPicker: View {
    let candidates: [AgentSlashCommandCandidate]
    let highlightedIndex: Int
    let onHighlight: (Int) -> Void
    let onSelect: (AgentSlashCommandCandidate) -> Void

    private static let width: CGFloat = 380
    private static let rowHeight: CGFloat = 44
    private static let visibleRows = 6

    private var pickerHeight: CGFloat {
        CGFloat(min(candidates.count, Self.visibleRows)) * Self.rowHeight
            + ComposerMentionPickerMetrics.verticalInset * 2
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                        ComposerSlashCommandRow(
                            candidate: candidate,
                            isHighlighted: index == highlightedIndex,
                            onHover: { hovering in
                                if hovering { onHighlight(index) }
                            }
                        ) {
                            onSelect(candidate)
                        }
                        .id(candidate.id)
                    }
                }
                .padding(.vertical, ComposerMentionPickerMetrics.verticalInset)
            }
            .scrollIndicators(.automatic)
            .scrollDisabled(candidates.count <= Self.visibleRows)
            .frame(height: pickerHeight)
            .onChange(of: highlightedIndex) { _, newIndex in
                guard candidates.indices.contains(newIndex) else { return }
                proxy.scrollTo(candidates[newIndex].id)
            }
        }
        .frame(maxWidth: Self.width)
        .modifier(
            ComposerMentionPickerSurface(
                shape: RoundedRectangle(
                    cornerRadius: ComposerMentionPickerMetrics.cornerRadius,
                    style: .continuous
                )
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.slashCommandPicker")
        .accessibilityLabel(L10n.string("Slash commands"))
    }
}

private struct ComposerSlashCommandRow: View {
    let candidate: AgentSlashCommandCandidate
    let isHighlighted: Bool
    let onHover: (Bool) -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "/\(candidate.command.name)")
                        .font(.system(.callout, design: .monospaced).weight(.medium))
                        .foregroundStyle(WNColor.backgroundContentPrimary)
                        .lineLimit(1)
                    if let hint = candidate.command.hint, !hint.isEmpty {
                        Text(verbatim: hint)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(WNColor.backgroundContentTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if let agentName = candidate.agentName {
                        Text(verbatim: agentName)
                            .font(.caption2)
                            .foregroundStyle(WNColor.backgroundContentTertiary)
                            .lineLimit(1)
                    }
                }
                if let description = candidate.command.description, !description.isEmpty {
                    Text(verbatim: description)
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 44)
            .background {
                if isHighlighted {
                    RoundedRectangle(
                        cornerRadius: ComposerMentionPickerMetrics.highlightCornerRadius,
                        style: .continuous
                    )
                    .fill(Color.primary.opacity(0.11))
                    .padding(.horizontal, ComposerMentionPickerMetrics.highlightInset)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}

#if DEBUG
    #Preview("Slash command picker") {
        let candidates = [
            AgentSlashCommandCandidate(
                id: "review",
                command: AgentCommand(name: "review", description: "Review local changes", hint: "[path]"),
                agentName: nil
            ),
            AgentSlashCommandCandidate(
                id: "compact",
                command: AgentCommand(name: "compact", description: "Summarize context to free space", hint: ""),
                agentName: nil
            ),
            AgentSlashCommandCandidate(
                id: "model",
                command: AgentCommand(name: "model", description: "Switch active model", hint: "<id>"),
                agentName: nil
            ),
        ]
        ComposerSlashCommandPicker(
            candidates: candidates,
            highlightedIndex: 0,
            onHighlight: { _ in },
            onSelect: { _ in }
        )
        .padding()
    }
#endif
