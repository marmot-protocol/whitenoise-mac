import Observation

/// What someone picked and typed for one question and has not sent.
struct AgentAnswerDraft {
    var picked: Set<String> = []
    var typed = ""
}

/// The answers half given to agents. The transcript makes a row anew each time it scrolls back into
/// view, and opening another chat closes the conversation, so neither can keep them.
///
/// Held in memory only, by the account's `AgentRequestLedger`. The answer to a question that asks for a
/// secret never gets here: it goes with its row.
@MainActor
@Observable
final class AgentAnswerDrafts {
    private struct Form {
        let question: AgentQuestionBody
        let answers: [String: AgentAnswerDraft]
    }

    /// By the first event of the item that asks. An answer that was sent stays too: the agent may refuse
    /// it, and then it is corrected and sent again.
    private var forms: [String: Form] = [:]

    /// The answers in the form of `item`, by the id of what is asked. They are for the question as it was
    /// asked: once the agent edits it, there are none.
    subscript(item: AgentItem, question: AgentQuestionBody) -> [String: AgentAnswerDraft] {
        get {
            guard let form = forms[item.firstEventIdHex], form.question == question else { return [:] }
            return form.answers
        }
        set { forms[item.firstEventIdHex] = Form(question: question, answers: newValue) }
    }
}
