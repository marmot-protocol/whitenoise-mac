import MarmotKit
import SwiftUI

/// Settings offers a Support conversation. Open Chat and Start Chat take it to the main window.
struct SupportSettingsView: View {
    let model: SupportChatViewModel
    let source: SupportChatSource

    var body: some View {
        Group {
            if model.isUnavailable {
                SupportLinksSettingsView()
            } else if model.isStarting {
                SupportChatIntroView(action: .start(isStarting: true), onAction: {})
            } else if model.contact == nil {
                SupportChatIntroView(action: nil, onAction: {})
            } else if let chatId = model.supportChatId(from: source) {
                SupportChatIntroView(action: .open, onAction: { model.open(chatId, from: source) })
            } else {
                SupportChatIntroView(
                    action: .start(isStarting: false), onAction: { Task { await model.start(from: source) } })
            }
        }
        .task { await model.resolveContact() }
        .onDisappear { model.leave() }
        .alert(
            L10n.string("Couldn’t connect to support"),
            isPresented: Binding(
                get: { model.showsFailure },
                set: { model.showsFailure = $0 }
            )
        ) {
            Button(L10n.string("Try Again")) {
                Task { await model.start(from: source) }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.string("Please check your connection and try again."))
        }
    }
}

/// What the support introduction offers. None while the support chat is being found or opened.
enum SupportChatIntroAction: Equatable {
    /// No support chat yet: create it. Busy while the start is in flight.
    case start(isStarting: Bool)
    /// An existing Support conversation can be opened in the main window.
    case open
}

/// The pane before the support chat is on screen, in the form of the app's empty conversation
/// pane: who Support is, what to ask, and the one action that opens or starts the chat.
struct SupportChatIntroView: View {
    let action: SupportChatIntroAction?
    let onAction: () -> Void

    private var isStarting: Bool {
        if case .start(isStarting: true) = action { return true }
        return false
    }

    var body: some View {
        ContentUnavailableView {
            Label(L10n.string("White Noise Support"), systemImage: "questionmark.bubble")
        } description: {
            Text(L10n.string("Ask how something works, report a problem, or share a suggestion."))
        } actions: {
            if let action {
                Button(action: onAction) {
                    HStack(spacing: 6) {
                        if isStarting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(action == .open ? L10n.string("Open Chat") : L10n.string("Start Chat"))
                    }
                }
                .wnPrimaryButtonStyle()
                .disabled(isStarting)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(L10n.string("Support"))
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                SupportLinksMenu()
            }
        }
    }
}

/// Website and Email Support, for anyone who would rather not chat.
struct SupportLinksMenu: View {
    var body: some View {
        Menu {
            Link(L10n.string("Website"), destination: SupportLinks.website)
            Link(L10n.string("Email Support"), destination: SupportLinks.email)
        } label: {
            Label(L10n.string("Other Ways to Get Help"), systemImage: "questionmark.circle")
        }
        .help(L10n.string("Other Ways to Get Help"))
    }
}

/// The page in a build with no support account: the links on their own.
struct SupportLinksSettingsView: View {
    var body: some View {
        SettingsScaffold(title: L10n.string("Support")) {
            SettingsSection(
                title: L10n.string("White Noise Support"),
                footer: L10n.string("Ask how something works, report a problem, or share a suggestion.")
            ) {
                SettingsLinkRow(title: L10n.string("Website"), destination: SupportLinks.website)
                SettingsLinkRow(title: L10n.string("Email Support"), destination: SupportLinks.email)
            }
        }
    }
}

nonisolated enum SupportLinks {
    static let website = URL(string: "https://whitenoise.chat")!
    static let email = URL(string: "mailto:support@whitenoise.chat")!

    /// Destinations the app itself writes into Settings. They bypass the untrusted-Markdown
    /// policy, which drops every `mailto:` link, so Email Support can open Mail.
    static let appAuthored: Set<URL> = [website, email]

    /// The Settings window's link handler: an app-authored destination goes to the system, and
    /// anything else (peer-controlled text the window may show) through `messageLink`.
    @MainActor
    static func openInSettingsWindow(
        _ url: URL,
        messageLink: (URL) -> OpenURLAction.Result
    ) -> OpenURLAction.Result {
        appAuthored.contains(url) ? .systemAction : messageLink(url)
    }
}

private extension SupportChatSource {
    static func preview(chats: [ChatItem] = []) -> Self {
        Self(
            activeAccountId: { "preview" },
            conversations: { (chats, []) },
            navigation: { nil },
            isVisiting: { true },
            selectChat: { _ in false },
            startDirectChat: { _, _ in nil }
        )
    }
}

private let previewSupportContact = MemberRefFfi(
    memberRef: "npub1zymqqmvktw8lkr5dp6zzw5xk3fkdqcynj4l3f080k3amy28ses6setzznv",
    accountIdHex: String(repeating: "a", count: 64),
    npub: "npub1zymqqmvktw8lkr5dp6zzw5xk3fkdqcynj4l3f080k3amy28ses6setzznv"
)

#Preview("No support chat yet") {
    SupportSettingsView(
        model: SupportChatViewModel(resolvedContact: previewSupportContact),
        source: .preview()
    )
    .frame(width: 760, height: 640)
}

#Preview("Existing Support chat") {
    let chat = ChatItem(
        id: "support",
        title: "White Noise Support",
        subtitle: "",
        preview: "",
        updatedAt: .now,
        avatarSeed: previewSupportContact.accountIdHex,
        directPeerAccountIdHex: previewSupportContact.accountIdHex,
        pictureURL: nil,
        unreadCount: 0,
        isDirect: true
    )
    SupportSettingsView(
        model: SupportChatViewModel(resolvedContact: previewSupportContact),
        source: .preview(chats: [chat])
    )
    .frame(width: 760, height: 640)
}

#Preview("No support account in this build") {
    SupportSettingsView(
        model: SupportChatViewModel(pubkey: nil, runtime: nil),
        source: .preview()
    )
    .frame(width: 760, height: 640)
}

#Preview("Intro: open again") {
    SupportChatIntroView(action: .open, onAction: {})
        .frame(width: 760, height: 640)
}

#Preview("Links menu") {
    SupportLinksMenu()
        .padding()
}

#Preview("Links only") {
    SupportLinksSettingsView()
        .frame(width: 760, height: 640)
}
