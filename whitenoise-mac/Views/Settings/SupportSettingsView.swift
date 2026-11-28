import SwiftUI

struct SupportSettingsView: View {
    var body: some View {
        SettingsScaffold(title: L10n.string("Support")) {
            SettingsSection(
                title: L10n.string("White Noise Support"),
                footer: L10n.string("Ask how something works, report a problem, or share a suggestion.")
            ) {
                SettingsLinkRow(
                    title: L10n.string("Website"),
                    destination: URL(string: "https://whitenoise.chat")!
                )

                SettingsLinkRow(
                    title: L10n.string("Email Support"),
                    destination: URL(string: "mailto:support@whitenoise.chat")!
                )
            }
        }
    }
}

#Preview {
    SupportSettingsView()
        .environment(WorkspaceState.preview())
        .frame(width: 760, height: 640)
}
