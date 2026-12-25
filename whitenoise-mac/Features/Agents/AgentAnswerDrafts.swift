import Observation

/// What someone picked and typed into a question's form and has not sent, by question id.
struct AgentAnswerDraft: Equatable {
    var picked: [String: Set<String>] = [:]
    var typed: [String: String] = [:]
}

/// The answers half given to agents. The transcript makes a row anew each time it scrolls back into
/// view, and opening another chat closes the conversation, so neither can keep them.
///
/// Held in memory only, by the account's `AgentRequestLedger`. An answer that holds a secret never
/// gets here: it goes with its row.
@MainActor
@Observable
final class AgentAnswerDrafts {
    private struct Key: Hashable {
        let itemFirstEventIdHex: String
        /// An answer is for the question as it was asked: an edited question finds nothing here.
        let question: AgentQuestionBody
    }

    private var drafts: [Key: AgentAnswerDraft] = [:]

    subscript(item: AgentItem, question: AgentQuestionBody) -> AgentAnswerDraft {
        get { drafts[Key(itemFirstEventIdHex: item.firstEventIdHex, question: question)] ?? AgentAnswerDraft() }
        set { drafts[Key(itemFirstEventIdHex: item.firstEventIdHex, question: question)] = newValue }
    }
}
