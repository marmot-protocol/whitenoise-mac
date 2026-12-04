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
                    // Named as Profile Keys names the same value. The npub sits in a read-only
                    // field with one copy glyph, rather than a pill with a titled button: it is a
                    // value to read and take, not a search field.
                    SettingsSingleLineValueRow(title: L10n.string("Public Key")) {
                        AIAgentPublicKeyField(npub: npub)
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

/// One agent: its name and what it is, then the info button and Copy Prompt on the trailing edge,
/// where every Settings row keeps its button (the owner's call, 2026-12-04). The info button opens
/// the prompt in a sheet, so it can be read before it is pasted anywhere.
private struct AIAgentConnectorSettingsRow: View {
    let connector: AIAgentConnector
    let npub: String?
    @State private var isShowingPrompt = false

    var body: some View {
        let prompt = npub.map { connector.prompt(npub: $0) } ?? ""

        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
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
            .sheet(isPresented: $isShowingPrompt) {
                AIAgentPromptSheet(title: connector.name, prompt: prompt)
                    // The sheet inherits the settings scaffold's capsule; sheets keep their own shape.
                    .wnButtonShape(.rounded)
            }

            SettingsCopyButton(
                title: L10n.string("Copy Prompt"),
                value: prompt,
                actionDescription: L10n.string("Copy Prompt"),
                concealed: false
            )
            .disabled(npub == nil)
        }
        .padding(.vertical, 4)
    }
}

/// A System Settings-style info sheet: the connector's name, its full installation prompt in a gray
/// box (the text Copy Prompt puts on the pasteboard) with its links live, then Copy Prompt and Done.
/// Return and Escape both close it.
private struct AIAgentPromptSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let prompt: String

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.headline)

            GroupBox {
                ScrollView {
                    // Prose, so body text rather than a code face; selectable so a part can be
                    // taken, and its URLs open in the browser.
                    Text(PromptLinks.attributed(prompt))
                        .font(.body)
                        .foregroundStyle(WNColor.backgroundContentPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                SettingsCopyButton(
                    title: L10n.string("Copy Prompt"),
                    value: prompt,
                    actionDescription: L10n.string("Copy Prompt"),
                    concealed: false
                )
                Button {
                    dismiss()
                } label: {
                    Text(L10n.string("Done"))
                        .frame(minWidth: 72)
                }
                .wnPrimaryButtonStyle()
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background {
            // Escape closes the sheet too, through an invisible cancel button behind it.
            Button(L10n.string("Done")) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }
}

/// The prompt with each web address it mentions made a link.
enum PromptLinks {
    static func attributed(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return result }
        let whole = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, range: whole) {
            guard let url = match.url,
                  let range = Range(match.range, in: text),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result)
            else { continue }
            result[lower..<upper].link = url
        }
        return result
    }
}

/// The npub as a read-only value in a plain text field's chrome — rounded-rect corners on the
/// text background, not the search pill — with its copy glyph inside the trailing edge. The text
/// holds the whole key and is selectable; only the layout shortens it.
private struct AIAgentPublicKeyField: View {
    let npub: String

    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        HStack(spacing: 4) {
            Text(verbatim: npub)
                .font(.body)
                .foregroundStyle(WNColor.backgroundContentSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(Text(L10n.string("Public Key")))
                .accessibilityValue(Text(verbatim: npub))

            SettingsCopyIconButton(
                value: npub,
                actionDescription: L10n.string("Copy Public Key"),
                concealed: false
            )
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(minHeight: WNPillFieldMetrics.height(for: controlSize))
        .background(WNColor.backgroundPrimary, in: shape)
        .overlay(shape.strokeBorder(WNColor.borderTertiary, lineWidth: 1))
    }
}

#Preview("Prompt sheet") {
    AIAgentPromptSheet(
        title: AIAgentConnector.allCases[0].name,
        prompt: AIAgentConnector.allCases[0].prompt(npub: "npub1example")
    )
}

#Preview("Public key field") {
    AIAgentPublicKeyField(npub: "npub1qy88wumn8ghj7mn0wvhxcmmv9uq3zamnwvaz7tmwdaehgu3wd3skuep0")
        .environment(WorkspaceState.preview())
        .frame(width: 420)
        .padding()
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
