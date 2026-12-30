import MarmotKit
import SwiftUI

/// The sidebar's critical relay warning, with the way to Settings → Relays (E07). It stays until it is
/// fixed: MDK lets nobody dismiss a critical one.
struct RelayWarningBanner: View {
    @Environment(\.locale) private var locale
    let warning: AccountRelayWarningFfi
    let onOpenRelaysSettings: () -> Void

    var body: some View {
        WNCallout(
            title: RelayWarningPresentation.title(for: warning.kind, locale: locale),
            // Every critical warning is about the inbox list.
            message: RelayWarningPresentation.message(for: warning, affectsInbox: true, locale: locale),
            systemImage: "exclamationmark.triangle",
            action: WNCalloutAction(
                title: L10n.string("Edit Relays", locale: locale),
                accessibilityIdentifier: "sidebar.relayWarning.open",
                perform: onOpenRelaysSettings
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar.relayWarning")
    }
}

#Preview {
    RelayWarningBanner(
        warning: AccountRelayWarningFfi(
            kind: .noAllowedInboxRelay, severity: .critical, relays: ["wss://relay.example.com"], actions: [],
            observedValue: nil, recommendedValue: nil, dismissed: false, affectedRelaysFingerprint: "",
            dismissedUntilUnix: nil),
        onOpenRelaysSettings: {}
    )
    .padding(.horizontal, 10)
    .environment(\.wnCalloutPlacement, .sidebarRow)
    .frame(width: 300)
}
