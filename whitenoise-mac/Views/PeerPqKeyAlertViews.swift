import MarmotKit
import SwiftUI

/// Copy helpers for peer post-quantum key-change alerts.
nonisolated enum PeerPqKeyAlertPresentation {
    static func title(for alert: PeerPqKeyAlertFfi, peerName: String) -> String {
        if alert.observedPqKeyHashHex == nil {
            return String(
                format: L10n.string("%@ appeared without a quantum-safe security key"),
                PeerDisplayText.templateFragment(peerName)
            )
        }
        return String(
            format: L10n.string("%@’s security key changed"),
            PeerDisplayText.templateFragment(peerName)
        )
    }

    static func detail(for alert: PeerPqKeyAlertFfi) -> String {
        switch alert.source {
        case .welcome:
            return L10n.string(
                "Check with them before confirming. Accepting this invitation is blocked until you confirm their key."
            )
        case .keyPackage:
            return L10n.string(
                "Check with them before confirming. Inviting them to new chats is blocked until you confirm their key."
            )
        case .commit:
            return L10n.string(
                "Their device was added or updated in this chat with a different key. Check with them to make sure this is really them."
            )
        @unknown default:
            return L10n.string("Check with them to make sure this is really them before confirming.")
        }
    }

    static func confirmButtonTitle(for alert: PeerPqKeyAlertFfi) -> String {
        if alert.observedPqKeyHashHex == nil {
            return L10n.string("Confirm Without Key")
        }
        return L10n.string("Confirm New Key")
    }
}

/// Inline alert banner shown in a chat or contact profile when MDK reports one or more peer
/// post-quantum key-change alerts.
struct PeerPqKeyAlertsBanner: View {
    let alerts: [PeerPqKeyAlertFfi]
    let model: PeerPqKeyAlertsViewModel
    let displayName: (String) -> String

    var body: some View {
        if !alerts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(alerts, id: \.alertKey) { alert in
                    PeerPqKeyAlertRow(
                        alert: alert,
                        peerName: displayName(alert.accountIdHex),
                        isBusy: model.isBusy(alert),
                        onConfirm: { Task { await model.confirm(alert) } },
                        onDismiss: { Task { await model.dismiss(alert) } }
                    )
                }
                if let error = model.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(WNColor.intentionErrorContent)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("peerPqKeyAlerts.banner")
        }
    }
}

private struct PeerPqKeyAlertRow: View {
    let alert: PeerPqKeyAlertFfi
    let peerName: String
    let isBusy: Bool
    let onConfirm: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill")
                    .foregroundStyle(WNColor.intentionWarningContent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(PeerPqKeyAlertPresentation.title(for: alert, peerName: peerName))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(PeerPqKeyAlertPresentation.detail(for: alert))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 8) {
                Button(PeerPqKeyAlertPresentation.confirmButtonTitle(for: alert), action: onConfirm)
                    .wnPrimaryButtonStyle()
                    .controlSize(.small)
                    .disabled(isBusy)
                    .accessibilityIdentifier("peerPqKeyAlert.confirm")

                Button(L10n.string("Dismiss"), action: onDismiss)
                    .wnSecondaryButtonStyle()
                    .controlSize(.small)
                    .disabled(isBusy)
                    .accessibilityIdentifier("peerPqKeyAlert.dismiss")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(WNColor.intentionWarningBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(WNColor.intentionWarningContent.opacity(0.25), lineWidth: 1)
        )
    }
}

private nonisolated extension PeerPqKeyAlertFfi {
    var alertKey: PeerPqKeyAlertKey { PeerPqKeyAlertKey(self) }
}

#Preview("Peer PQ key alerts") {
    let sampleAlerts = [
        PeerPqKeyAlertFfi(
            accountIdHex: String(repeating: "a", count: 64),
            observedPqKeyHashHex: String(repeating: "1", count: 64),
            pinnedPqKeyHashHex: String(repeating: "0", count: 64),
            groupIdHex: String(repeating: "2", count: 64),
            leafIndex: 1,
            source: .commit,
            firstSeenAt: 1_760_000_000
        ),
        PeerPqKeyAlertFfi(
            accountIdHex: String(repeating: "b", count: 64),
            observedPqKeyHashHex: nil,
            pinnedPqKeyHashHex: String(repeating: "0", count: 64),
            groupIdHex: String(repeating: "2", count: 64),
            leafIndex: 2,
            source: .welcome,
            firstSeenAt: 1_760_000_000
        ),
    ]
    PeerPqKeyAlertsBanner(
        alerts: sampleAlerts,
        model: .preview(alerts: sampleAlerts),
        displayName: { $0.hasPrefix("a") ? "Alice" : "Bob" }
    )
    .padding()
    .frame(width: 460)
}
