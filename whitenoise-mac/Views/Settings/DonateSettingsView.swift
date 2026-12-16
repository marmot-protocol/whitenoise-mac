//
//  DonateSettingsView.swift
//  whitenoise-mac
//
//  The Donate page: a choice between the ways to give, the selected one's address as both a
//  QR code and a value you can copy, and a link to give by card instead.
//

import SwiftUI

/// A grouped form like every other settings page (M-33). The method is the page's one question,
/// asked with a full-width segmented control at the top because there are three short modes
/// (M-23); the segments name themselves, so the control carries no row label. The selected
/// method's code and address share one grouped card, the reason to give is the note under it,
/// and the card donation is a link row of its own. No hero art.
///
/// The copy is the Flutter client's: "As a 501(c)(3) non-profit…" is the shipped product line and
/// is already written in all ten of this catalog's languages.
///
/// No wallet, payment or network integration — the same boundary the prototype's spec draws.
struct DonateSettingsView: View {
    @State private var selectedMethod = DonationMethod.lightning

    var body: some View {
        SettingsScaffold(title: L10n.string("Donate")) {
            // The switcher heads the code's group rather than sitting in a card of its own: it
            // chooses what the card shows, and a control alone in a card is a box around a box.
            Section {
                DonationCodeCard(method: selectedMethod)
            } header: {
                DonationMethodPicker(selection: $selectedMethod)
                    .settingsSearchTarget(.donationMethod)
            } footer: {
                SettingsFooterText(
                    L10n.string(
                        "As a 501(c)(3) non-profit, White Noise exists solely for your privacy and freedom, not for profit. Your support keeps us independent and uncompromised."
                    )
                )
            }

            SettingsSection {
                SettingsLinkRow(
                    title: L10n.string("Donate with a credit card"),
                    destination: DonationMethod.cardDonationURL
                )
                .accessibilityIdentifier("settings.donate.card")
                .settingsSearchTarget(.cardDonation)
            }
        }
    }
}

/// Lightning, Bitcoin or Monero, as one large segmented control across the page.
private struct DonationMethodPicker: View {
    @Binding var selection: DonationMethod

    var body: some View {
        Picker(L10n.string("Donation method"), selection: $selection) {
            ForEach(DonationMethod.allCases) { method in
                Text(method.switcherLabel).tag(method)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .buttonBorderShape(.capsule)  // C15: a capsule, not the native rounded track.
        .wnStateControlTint()
        .frame(maxWidth: .infinity)
        .padding(.bottom, 8)
    }
}

/// The selected method's code, centred in the group's card, with its address under it as plain
/// selectable text and a copy glyph: the card is the one container, so the address is not boxed
/// again inside it.
///
/// The QR takes the identity sheet's recipe — `QRCodeImageView` on an explicit
/// `backgroundPrimary` plate with a hair of quiet zone and no stroke. The explicit ground is
/// not decoration: the code is rasterized into a bitmap with no appearance of its own, so it
/// needs a surface it is guaranteed to contrast with rather than the card's gray. Sized so it
/// scans from a phone held at arm's length without outweighing the rest of the page.
private struct DonationCodeCard: View {
    let method: DonationMethod

    private let codeSize: CGFloat = 200
    private let codePadding: CGFloat = 8

    var body: some View {
        VStack(spacing: 12) {
            QRCodeImageView(payload: method.address)
                .padding(codePadding)
                .frame(width: codeSize, height: codeSize)
                .background(WNColor.backgroundPrimary, in: .rect(cornerRadius: 16, style: .continuous))
                .accessibilityElement()
                .accessibilityLabel(Text(method.qrCodeAccessibilityLabel))

            DonationAddressLine(method: method)
                .id(method)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

/// Keep the compact address width beside the copy glyph. The selectable text holds the same
/// full address as the QR code, even when only the beginning and end fit on screen.
private struct DonationAddressLine: View {
    let method: DonationMethod

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: method.displayAddress)
                .lineLimit(1)
                .hidden()
                .accessibilityHidden(true)
                .overlay {
                    Text(verbatim: method.address)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .accessibilityLabel(Text(method.addressLabel))
                        .accessibilityValue(Text(verbatim: method.address))
                }
                .font(.body)
                .foregroundStyle(WNColor.backgroundContentSecondary)

            SettingsCopyIconButton(
                value: method.address,
                actionDescription: method.copyActionDescription
            )
        }
        .padding(.horizontal, 16)
    }
}

#Preview("Donate settings") {
    DonateSettingsView()
        .environment(WorkspaceState.preview())
        .frame(width: 560, height: 640)
}

#Preview("Method picker") {
    DonationMethodPicker(selection: .constant(.bitcoin))
        .frame(width: 520)
        .padding()
}

#Preview("Code and address") {
    Form {
        Section {
            DonationCodeCard(method: .monero)
        }
    }
    .formStyle(.grouped)
    .environment(WorkspaceState.preview())
    .frame(width: 560, height: 420)
}
