import SwiftUI

struct AIAgentsSettingsView: View {
    let model: AgentSettingsViewModel

    var body: some View {
        SettingsScaffold(title: L10n.string("AI Agents")) {
            // M-33 allows no purpose header here, so the one thing to do first sits under the
            // group's name, before the first Copy Prompt; what the prompt carries and how it is
            // installed is the note under the group.
            Section {
                ForEach(AIAgentConnector.allCases) { connector in
                    AIAgentConnectorSettingsRow(
                        connector: connector,
                        npub: model.publicNpub
                    )
                }
            } header: {
                AIAgentConnectorsHeader()
            } footer: {
                SettingsFooterText(
                    L10n.string(
                        "Each prompt includes your npub, a public key, never your private key. The agent explains the connector and asks for your approval before installing it. Only use an agent you trust."
                    )
                )
            }

            SettingsSection(
                title: L10n.string("Manual Setup"),
                footer: L10n.string(
                    "White Noise works with AI agents. Your agent runs on your own machine or server as a separate Marmot account; you chat with it here like any contact, end-to-end encrypted."
                )
            ) {
                if let npub = model.publicNpub {
                    HStack(spacing: 8) {
                        // Named as Profile Keys names the same value; the value itself is the npub.
                        SettingsValueRow(
                            title: L10n.string("Public Key"),
                            value: npub,
                            monospaced: true,
                            truncatesMiddle: true,
                            isSelectable: true
                        )
                        SettingsCopyButton(
                            title: L10n.string("Copy"),
                            value: npub,
                            actionDescription: L10n.string("Copy Public Key"),
                            concealed: false
                        )
                    }
                } else {
                    Text(L10n.string("No active account"))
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

/// The Connectors group's name, with the instruction under it.
private struct AIAgentConnectorsHeader: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.string("Connectors"))
            Text(L10n.string("Copy a prompt and paste it into the agent you run."))
                .font(.subheadline)
                .fontWeight(.regular)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One agent: its name and what it is, with Copy Prompt trailing. The prompt itself stays
/// readable from the info button before the reader pastes it anywhere.
private struct AIAgentConnectorSettingsRow: View {
    let connector: AIAgentConnector
    let npub: String?
    @State private var isShowingPrompt = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(connector.name)
                Text(connector.subtitle)
                    .font(.caption)
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                isShowingPrompt = true
            } label: {
                Image(systemName: "info.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(WNColor.backgroundContentSecondary)
            .help(L10n.string("Preview Prompt"))
            .accessibilityLabel(L10n.string("Preview Prompt"))
            .disabled(npub == nil)
            .popover(isPresented: $isShowingPrompt, arrowEdge: .bottom) {
                AIAgentPromptPopover(prompt: npub.map { connector.prompt(npub: $0) } ?? "")
            }

            SettingsCopyButton(
                title: L10n.string("Copy Prompt"),
                value: npub.map { connector.prompt(npub: $0) } ?? "",
                actionDescription: L10n.string("Copy Prompt"),
                concealed: false
            )
            .disabled(npub == nil)
        }
        .padding(.vertical, 3)
    }
}

/// The full installation prompt, selectable, for reading before it is pasted.
private struct AIAgentPromptPopover: View {
    let prompt: String

    var body: some View {
        ScrollView {
            Text(prompt)
                .font(.caption.monospaced())
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .frame(width: 420)
        .frame(maxHeight: 320)
    }
}

#Preview("Prompt popover") {
    AIAgentPromptPopover(prompt: AIAgentConnector.allCases[0].prompt(npub: "npub1example"))
}

#Preview("Connectors header") {
    AIAgentConnectorsHeader()
        .padding()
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
