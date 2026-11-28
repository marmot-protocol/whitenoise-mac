import SwiftUI

struct AIAgentsSettingsView: View {
    let model: AgentSettingsViewModel

    var body: some View {
        SettingsScaffold(title: L10n.string("AI Agents")) {
            // M-33 allows no purpose header here, so what the page used to say in an "About"
            // card sits under the control it explains: how the prompts work under the
            // connectors, and what an agent is under the npub you hand one.
            SettingsSection(
                title: L10n.string("Connectors"),
                footer: L10n.string(
                    "These are installation prompts. Choose your agent, copy its prompt, and paste it into that agent to connect it to White Noise. The prompt includes your npub (a public key, not a secret) and asks the agent to explain how the connector works before requesting your approval to install it. Only use an agent you run and trust; your private key is never included."
                )
            ) {
                ForEach(AIAgentConnector.allCases) { connector in
                    AIAgentConnectorSettingsRow(
                        connector: connector,
                        npub: model.publicNpub
                    )
                }
            }

            SettingsSection(
                title: L10n.string("Manual Setup"),
                footer: L10n.string(
                    "White Noise works with AI agents. Your agent runs on your own machine or server as a separate Marmot account; you chat with it here like any contact, end-to-end encrypted."
                )
            ) {
                if let npub = model.publicNpub {
                    HStack(spacing: 8) {
                        SettingsValueRow(title: "npub", value: npub, monospaced: true, isSelectable: true)
                        SettingsCopyButton(
                            title: L10n.string("Copy"),
                            value: npub,
                            actionDescription: L10n.string("Copy npub"),
                            concealed: false
                        )
                    }
                } else {
                    Text(L10n.string("No active account."))
                        .font(.subheadline)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }

                SettingsLinkRow(
                    title: L10n.string("Agent connector documentation"),
                    destination: AIAgentConnector.documentationURL
                )
            }
        }
    }
}

private struct AIAgentConnectorSettingsRow: View {
    let connector: AIAgentConnector
    let npub: String?
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            if let npub {
                Text(connector.prompt(npub: npub))
                    .font(.caption.monospaced())
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            } else {
                Text(L10n.string("No active account."))
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(connector.name)
                        .font(.body)
                    Text(connector.subtitle)
                        .font(.caption)
                        .foregroundStyle(WNColor.backgroundContentSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                SettingsCopyButton(
                    title: L10n.string("Copy Prompt"),
                    value: npub.map { connector.prompt(npub: $0) } ?? "",
                    actionDescription: L10n.string("Copy Prompt"),
                    concealed: false
                )
                .disabled(npub == nil)
            }
        }
        .padding(.vertical, 3)
    }
}

#Preview {
    AIAgentsSettingsView(model: .preview())
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
}

#if DEBUG
    #Preview("No active account") {
        AIAgentsSettingsView(model: .preview(publicNpub: nil))
            .environment(WorkspaceState.preview())
            .frame(width: 760, height: 640)
    }
#endif
