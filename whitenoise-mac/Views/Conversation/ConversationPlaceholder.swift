import SwiftUI

/// What an open chat shows before it has messages: why it could not be opened, its first page
/// loading, or nothing yet.
struct ConversationPlaceholder: View {
    @Environment(\.locale) private var locale
    /// There is no button to try again: the chat is opened again and again until it does.
    var failure: String? = nil
    let isLoading: Bool
    /// An invitation not yet answered has no history to show, and the footer already says what it
    /// is and how to answer it, so the pane stays empty rather than saying "No Messages" above it.
    var isAwaitingInvitation = false

    var body: some View {
        VStack {
            if let failure {
                ContentUnavailableView {
                    Label(
                        L10n.string("Couldn't load conversation", locale: locale),
                        systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                }
            } else if isLoading {
                TimelineInitialLoadingView()
            } else if !isAwaitingInvitation {
                EmptyConversationView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EmptyConversationView: View {
    @Environment(\.locale) private var locale

    var body: some View {
        ContentUnavailableView {
            Text(L10n.string("No Messages", locale: locale))
        }
        .frame(maxWidth: .infinity, minHeight: 360)
    }
}

#Preview("Conversation placeholder — loading") {
    ConversationPlaceholder(isLoading: true)
        .frame(width: 480, height: 360)
}

#Preview("Conversation placeholder — failed") {
    ConversationPlaceholder(failure: "This chat took too long to load. Please try again.", isLoading: true)
        .frame(width: 480, height: 360)
}

#Preview("Conversation placeholder — empty") {
    ConversationPlaceholder(isLoading: false)
        .frame(width: 480, height: 360)
}
