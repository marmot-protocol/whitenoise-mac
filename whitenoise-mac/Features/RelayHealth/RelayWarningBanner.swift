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
                title: L10n.string("Open Relays", locale: locale),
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

#Preview("Relay warnings") {
    let model = RelayHealthViewModel.preview(
        health: AccountRelayHealthFfi(
            inboxList: .published,
            rows: [],
            warnings: [
                AccountRelayWarningFfi(
                    kind: .inboxListEmpty, severity: .critical, relays: [], actions: [.addInboxRelay],
                    observedValue: nil, recommendedValue: nil, dismissed: false,
                    affectedRelaysFingerprint: "a", dismissedUntilUnix: nil),
                AccountRelayWarningFfi(
                    kind: .inboxRelayRestrictsSenders, severity: .warning, relays: ["wss://relay.example.com"],
                    actions: [.removeInboxRelay], observedValue: nil, recommendedValue: nil,
                    dismissed: false, affectedRelaysFingerprint: "b", dismissedUntilUnix: nil),
            ],
            highestSeverity: .critical,
            fallsBackToDefaults: false,
            activeHighestSeverity: .critical
        ))
    VStack(spacing: 0) {
        ForEach(model.warnings, id: \.self) { warning in
            RelayWarningBanner(model: model, warning: warning, onOpenRelaysSettings: {})
        }
    }
    .padding(.horizontal, 10)
    .environment(\.wnCalloutPlacement, .sidebarRow)
    .frame(width: 300)
}
