import MarmotKit
import SwiftUI

/// The sidebar's relay warning, with the way to Settings → Relays (E07). A critical one stays until it
/// is fixed; any other can be dismissed, and stays listed on that page.
struct RelayWarningBanner: View {
    @Environment(\.locale) private var locale
    let model: RelayHealthViewModel
    let warning: AccountRelayWarningFfi
    let onOpenRelaysSettings: () -> Void

    var body: some View {
        WNCallout(
            title: RelayWarningPresentation.title(for: warning.kind, locale: locale),
            message: RelayWarningPresentation.message(
                for: warning, affectsInbox: model.affectsInbox(warning), locale: locale),
            systemImage: "exclamationmark.triangle",
            action: WNCalloutAction(
                title: L10n.string("Edit Relays", locale: locale),
                accessibilityIdentifier: "sidebar.relayWarning.open",
                perform: onOpenRelaysSettings
            ),
            dismiss: warning.severity == .critical
                ? nil
                : WNCalloutAction(
                    title: L10n.string("Dismiss", locale: locale),
                    isDisabled: model.isDismissing,
                    accessibilityIdentifier: "sidebar.relayWarning.dismiss",
                    perform: { Task { await model.dismiss(warning) } }
                )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.relayWarning")
    }
}

#Preview {
    RelayWarningBanner(
        model: RelayHealthViewModel(accountRef: "preview", accountIdHex: "preview", runtime: nil),
        warning: AccountRelayWarningFfi(
            kind: .inboxRelayRestrictsSenders, severity: .warning, relays: ["wss://relay.example.com"], actions: [],
            observedValue: nil, recommendedValue: nil, dismissed: false, affectedRelaysFingerprint: "",
            dismissedUntilUnix: nil),
        onOpenRelaysSettings: {}
    )
    .padding(.horizontal, 10)
    .environment(\.wnCalloutPlacement, .sidebarRow)
    .frame(width: 300)
}
