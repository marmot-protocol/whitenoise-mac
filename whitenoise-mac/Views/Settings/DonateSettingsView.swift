//
//  DonateSettingsView.swift
//  whitenoise-mac
//
//  The Donate page: a choice between the ways to give, the selected one's address as both a
//  QR code and a value you can copy, and a link to give by card instead.
//

import SwiftUI

/// A grouped form like every other settings page (M-33): the method is the page's one
/// question, asked with a segmented control because there are three short modes (M-23); the
/// reason to give sits under it as its explanation; the selected method's code and address
/// follow; and the card donation is a link row of its own. No hero art.
///
/// The copy is the Flutter client's: "As a 501(c)3 non-profit…" is the shipped product line and
/// is already written in all ten of this catalog's languages.
///
/// No wallet, payment or network integration — the same boundary the prototype's spec draws.
struct DonateSettingsView: View {
    @State private var selectedMethod = DonationMethod.lightning

    var body: some View {
        SettingsScaffold(title: L10n.string("Donate")) {
            SettingsSection(
                footer: L10n.string(
                    "As a 501(c)3 non-profit, White Noise exists solely for your privacy and freedom, not for profit. Your support keeps us independent and uncompromised."
                )
            ) {
                Picker(L10n.string("Donation method"), selection: $selectedMethod) {
                    ForEach(DonationMethod.allCases) { method in
                        Text(method.switcherLabel).tag(method)
                    }
                }
                .pickerStyle(.segmented)
            }

            SettingsSection {
                DonationMethodDetail(method: selectedMethod)
            }

            SettingsSection {
                SettingsLinkRow(
                    title: L10n.string("Donate with a credit card"),
                    destination: DonationMethod.cardDonationURL
                )
                .accessibilityIdentifier("settings.donate.card")
            }
        }
    }
}

/// One donation method: the code, centred in its own row, then the address beside a Copy button.
///
/// The QR takes the identity sheet's recipe — `QRCodeImageView` on an explicit
/// `backgroundPrimary` card with a hair of quiet zone and no stroke. The explicit ground is
/// not decoration: the code is rasterized into a bitmap with no appearance of its own, so it
/// needs a surface it is guaranteed to contrast with rather than whatever shows through.
///
/// The address row shows `displayAddress` — the readable form — and copies `address`, the
/// whole one the code also encodes.
private struct DonationMethodDetail: View {
    let method: DonationMethod

    private let codeSize: CGFloat = 256
    private let codePadding: CGFloat = 10

    var body: some View {
        QRCodeImageView(payload: method.address)
            .padding(codePadding)
            .frame(width: codeSize, height: codeSize)
            .background(WNColor.backgroundPrimary, in: .rect(cornerRadius: 16, style: .continuous))
            .accessibilityElement()
            .accessibilityLabel(Text(method.qrCodeAccessibilityLabel))
            .frame(maxWidth: .infinity)

        HStack(spacing: 8) {
            SettingsValueRow(
                title: method.addressLabel,
                value: method.displayAddress,
                // Bitcoin and Monero addresses are read character by character; Lightning's
                // address is a readable handle.
                monospaced: method != .lightning,
                truncatesMiddle: true
            )
            SettingsCopyButton(
                title: L10n.string("Copy"),
                value: method.address,
                actionDescription: method.copyActionDescription
            )
        }
    }
}

#Preview("Donate settings") {
    DonateSettingsView()
        .environment(WorkspaceState.preview())
        .frame(width: 560, height: 640)
}
