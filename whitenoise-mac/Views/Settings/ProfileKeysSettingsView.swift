//
//  ProfileKeysSettingsView.swift
//  whitenoise-mac
//
//  The Profile Keys page: the public key you hand out, the private key you never do, and
//  the two ways the private one leaves this Mac as a file.
//
//  Ported from `wn-ios-prototype`'s `ProfileKeysSettingsView` and the Profile Keys section
//  of its `docs/screens/settings.md`. Three groups, each one key or one task, and each one
//  explained by the note under it rather than by a page subtitle. What the page used to
//  carry and no longer does:
//
//  - **The subtitle.** "Public identity details and local signing state" described the page
//    to someone already reading it. The three group names say the same thing in place.
//  - **The Account group.** An avatar, a name and a signing-mode caption, none of which is a
//    key. The identity the page acts on is the active one — the same one the drawer's
//    profile card and the account rail both show — so restating it here only pushed the
//    first key below the fold.
//  - **Account Removal.** Removing an identity is a way *out* of it, so it belongs with the
//    other one: see `SignOutSheet`, where it is the sheet's wipe toggle.
//

import SwiftUI

struct ProfileKeysSettingsView: View {
    @Environment(WorkspaceState.self) private var workspace
    let model: ProfileKeysViewModel

    var body: some View {
        // With an account, the purpose paragraph shares the first group's header with its "Public
        // Key" title rather than going to the scaffold, which would demote that title to a caption.
        SettingsScaffold(
            title: L10n.string("Profile Keys"),
            purpose: workspace.activeAccount == nil ? Self.purpose : nil
        ) {
            if let account = workspace.activeAccount {
                ProfileKeyGroups {
                    ProfileKeysPublicKeySection(account: account, purpose: Self.purpose)
                    ProfileKeysPrivateKeySection(model: model, localSigning: account.localSigning)
                    if account.localSigning {
                        ProfileKeysBackupSection(
                            isExporting: workspace.isExportingPrivateKey,
                            exportWithoutPassword: {
                                model.hidePrivateKey()
                                await workspace.exportActiveAccountPrivateKey(.raw)
                            },
                            willExportWithPassword: model.hidePrivateKey
                        )
                    }
                }
                if !account.localSigning {
                    // The "Private Key" title closes the groups above; its card follows in a
                    // section with no header of its own, as Settings → Profile puts its fields
                    // under the avatar.
                    Section {
                        SettingsValueRow(
                            title: L10n.string("Private key"),
                            value: L10n.string("Not stored on this Mac")
                        )
                    }
                }
            } else {
                SettingsSection {
                    ContentUnavailableView("No active account", systemImage: "person.crop.circle.badge.exclamationmark")
                        .frame(minHeight: 220)
                }
            }
        }
        // Revealing is per-visit. The model outlives the page (it is account-scoped), so leaving
        // Settings must put the key back behind its bullets and drop any read still in flight.
        .onDisappear { model.reset() }
    }

    static var purpose: String {
        L10n.string(
            "Your profile is a pair of keys: a public key that identifies you to others, and a private key that proves the profile is yours."
        )
    }
}

/// The key you hand to other people: the whole thing, on one line, with the copy and QR controls at
/// the field's trailing edge.
///
/// One line and middle-truncated rather than the three wrapped lines this used to draw. An npub is
/// an opaque 63-character string — nobody reads the middle of one, they check the ends against
/// another copy of itself. The full value is still selectable, and the copy button is what anyone
/// actually uses.
private struct ProfileKeysPublicKeySection: View {
    @Environment(WorkspaceState.self) private var workspace
    let account: AccountItem
    let purpose: String

    var body: some View {
        let npub = workspace.npub(forAccountIdHex: account.accountIdHex)
        ProfileKeyFieldGroup(
            helper: L10n.string("Share this key so people can find and connect with you.")
        ) {
            SettingsPurposeTitleHeader(purpose: purpose, title: L10n.string("Public Key"))
        } field: {
            ProfileKeyField {
                Text(verbatim: npub)
                    .font(.body.monospaced())
                    .foregroundStyle(WNColor.backgroundContentSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } accessory: {
                CopyToClipboardButton(
                    value: npub,
                    actionDescription: L10n.string("Copy npub")
                ) { isConfirming in
                    // Monochrome (M-22): the checkmark itself is the confirmation.
                    Image(systemName: isConfirming ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(WNColor.backgroundContentPrimary)
                        .keyRowIconFrame()
                }
                .buttonStyle(.borderless)

                // Kept where the prototype has nothing, because on iOS the QR code is Share &
                // Connect's job and this app has no such screen — the sheet this opens is the only
                // scannable form of the key anywhere in Settings besides the Profile page.
                PublicIdentityQRCodeButton(
                    account: account,
                    displayName: account.displayName
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(L10n.string("Public Key")))
        }
    }
}

/// The key you never hand to anyone: concealed by default, revealed by the eye, and copyable
/// without being revealed at all.
///
/// Laid out like the iOS client's private-key row (whitenoise-ios #1264): the value, the copy
/// control inside the field, and the eye beside it — the same shape as the public key above, so
/// the two keys read as a pair. Both controls ask first; see `ProfileKeysViewModel`.
struct ProfileKeysPrivateKeySection: View {
    let model: ProfileKeysViewModel
    let localSigning: Bool

    var body: some View {
        Group {
            if localSigning {
                ProfileKeyFieldGroup(
                    helper: L10n.string(
                        "Keep this key private. Anyone with it can use your profile, and White Noise can't recover it.")
                ) {
                    Text(L10n.string("Private Key"))
                } field: {
                    PrivateKeyField(model: model)
                } status: {
                    if let error = model.error {
                        SettingsStatusNote(
                            text: error,
                            intention: .failure,
                            systemImage: "exclamationmark.triangle.fill"
                        )
                    }
                }
            } else {
                // One answer for both the watch-only and the external-signer case, because it is
                // the same answer: there is no key here to conceal, copy or export. Which of the
                // two it is belongs to the drawer's profile card, not to a key page. Only the
                // title is drawn here; the page puts the "Not stored on this Mac" card under it.
                Text(L10n.string("Private Key"))
            }
        }
        .alert(
            L10n.string(model.pendingConfirmation?.confirmationTitleKey ?? ""),
            isPresented: Binding(
                get: { model.pendingConfirmation != nil },
                set: { if !$0 { model.cancelRequest() } }
            ),
            presenting: model.pendingConfirmation
        ) { action in
            Button(L10n.string("Cancel"), role: .cancel) { model.cancelRequest() }
            Button(L10n.string(action.confirmButtonKey), role: .destructive) {
                model.confirm(action)
            }
        } message: { _ in
            Text(L10n.string(ProfileKeysViewModel.PrivateKeyAction.confirmationMessageKey))
        }
    }
}

/// The page's key groups, all on the window background in the header of one section with no rows,
/// the way Settings → Profile puts its avatar there: a grouped form draws its card around rows
/// whatever their background, so a field in a row would be a box inside a box.
///
/// One section for all of them, never one each. After a section with no rows the form demotes the
/// next section's header — its title drops to small grey regular text, glued to the note above it
/// with no gap between the groups. Inside one header every title is plain `Text` taking the form's
/// own header style, as "Public Key" always did, and the gap between groups is stated here.
private struct ProfileKeyGroups<Content: View>: View {
    @ViewBuilder let content: Content

    /// Between one group's last line and the next group's title: the gap the grouped form leaves
    /// between a group and the next group's title on the other Settings pages.
    static var groupSpacing: CGFloat { 28 }

    var body: some View {
        Section {
            EmptyView()
        } header: {
            VStack(alignment: .leading, spacing: Self.groupSpacing) {
                content
            }
            .textCase(nil)
        }
    }
}

/// One key as the onboarding panes draw an input: its group title, the field, and the note under
/// the field, all on the page rather than in a card. Placed inside `ProfileKeyGroups`.
///
/// The note takes the field's text inset, as the sign-in pane's hint does, so the key and the
/// sentence about it start on one line.
private struct ProfileKeyFieldGroup<Title: View, Field: View, Status: View>: View {
    let helper: String
    @ViewBuilder let title: Title
    @ViewBuilder let field: Field
    @ViewBuilder let status: Status

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            title
            field
            VStack(alignment: .leading, spacing: 4) {
                SettingsFooterText(helper)
                status
            }
            .padding(.leading, WNInputMetrics.horizontalPadding)
        }
    }
}

extension ProfileKeyFieldGroup where Status == EmptyView {
    init(
        helper: String,
        @ViewBuilder title: () -> Title,
        @ViewBuilder field: () -> Field
    ) {
        self.init(helper: helper, title: title, field: field, status: { EmptyView() })
    }
}

/// The onboarding input's box around a value that is read, not typed: `WNInput`'s ground, outline,
/// insets and 40pt height, with the key's controls in its trailing edge.
///
/// Cut with the radius a one-line field's capsule has, applied to a rounded rectangle, as `WNInput`
/// does for its multi-line field: at one line it is the onboarding pill, and a revealed private key
/// that wraps grows into a box with the pill's corners rather than a lozenge.
private struct ProfileKeyField<Value: View, Accessory: View>: View {
    @ViewBuilder let value: Value
    @ViewBuilder let accessory: Accessory

    private var shape: AnyShape {
        AnyShape(RoundedRectangle(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous))
    }

    var body: some View {
        HStack(spacing: WNInputMetrics.accessorySpacing) {
            value
            accessory
        }
        .padding(.leading, WNInputMetrics.horizontalPadding)
        .padding(.trailing, 8)
        .padding(.vertical, WNInputMetrics.verticalPadding)
        .frame(minHeight: WNInputMetrics.singleLineHeight)
        // Stated, because the field sits in a section header, whose emphasised style would
        // otherwise reach the control glyphs.
        .font(.body)
        .background { shape.fill(WNColor.fillSecondary) }
        .wnInputOutline(shape, isFocused: false)
    }
}

/// The private key's field: the value, its copy control, and the eye.
private struct PrivateKeyField: View {
    let model: ProfileKeysViewModel

    var body: some View {
        ProfileKeyField {
            PrivateKeyValue(revealedNsec: model.revealedNsec)
        } accessory: {
            Button {
                model.request(.copy)
            } label: {
                PrivateKeyControlGlyph(
                    systemImage: model.copyConfirmation.isConfirming ? "checkmark" : "doc.on.doc",
                    tint: WNColor.backgroundContentPrimary,
                    isLoading: model.actionInFlight == .copy
                )
            }
            .buttonStyle(.borderless)
            .disabled(model.actionInFlight != nil)
            .help(L10n.string("Copy Private Key"))
            .accessibilityLabel(
                Text(model.copyConfirmation.isConfirming ? L10n.string("Copied") : L10n.string("Copy Private Key")))

            Button {
                model.request(.reveal)
            } label: {
                PrivateKeyControlGlyph(
                    systemImage: model.isRevealed ? "eye.slash" : "eye",
                    tint: WNColor.backgroundContentPrimary,
                    isLoading: model.actionInFlight == .reveal
                )
            }
            .buttonStyle(.borderless)
            .disabled(model.actionInFlight != nil)
            .help(model.isRevealed ? L10n.string("Hide private key") : L10n.string("Show private key"))
            .accessibilityLabel(
                Text(model.isRevealed ? L10n.string("Hide private key") : L10n.string("Show private key")))
        }
    }
}

/// The key itself, or as many bullets as fit where it would be.
private struct PrivateKeyValue: View {
    let revealedNsec: String?

    var body: some View {
        Group {
            if let revealedNsec {
                // Wraps in full once revealed: someone checking a backup by eye has to be able to
                // compare every character, which a middle-truncated line hides.
                Text(revealedNsec)
                    .fixedSize(horizontal: false, vertical: true)
                    // Disabled outright, not merely left unset: ContentView turns selection on for
                    // the whole window, and a selectable key could be copied without passing the
                    // "Copy Private Key?" confirmation or getting the concealed pasteboard marker.
                    .textSelection(.disabled)
            } else {
                ConcealedKeyBullets()
            }
        }
        .font(.body.monospaced())
        .foregroundStyle(WNColor.backgroundContentSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .privacySensitive()
        // Hidden from speech even while it is on screen: a screen reader reading an nsec
        // aloud is the one disclosure the eye control cannot take back.
        .accessibilityHidden(true)
    }
}

/// A row control's glyph, swapped for a spinner of the same footprint while its read is out, so
/// the row does not shift when the core answers.
private struct PrivateKeyControlGlyph: View {
    let systemImage: String
    let tint: Color
    let isLoading: Bool

    var body: some View {
        Image(systemName: systemImage)
            .contentTransition(.symbolEffect(.replace))
            .foregroundStyle(tint)
            .opacity(isLoading ? 0 : 1)
            .overlay {
                if isLoading { ProgressView().controlSize(.small) }
            }
            .keyRowIconFrame()
    }
}

/// The concealed private key: as many whole bullets as fit the value area, and not one partial one.
///
/// A fixed run of bullets is the obvious thing and it is wrong in both directions — too few leaves
/// a gap that reads as an empty field, too many overflow or truncate with an ellipsis that reads as
/// part of the key. Measuring one bullet and drawing `floor(width / bulletWidth)` of them is the
/// shape `wn-ios-prototype` draws, and it is why the row looks like a filled field at every pane
/// width.
private struct ConcealedKeyBullets: View {
    var body: some View {
        // The hidden `Text` is the height source: a `Canvas` alone has no intrinsic size, so it
        // would collapse the row. It also pins the font the `Canvas` resolves against.
        Text(verbatim: "•")
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                Canvas { context, size in
                    let bullet = context.resolve(Text(verbatim: "•").font(.body.monospaced()))
                    let bulletSize = bullet.measure(in: size)
                    guard bulletSize.width > 0 else { return }

                    for index in 0..<Int(size.width / bulletSize.width) {
                        context.draw(
                            bullet,
                            at: CGPoint(x: CGFloat(index) * bulletSize.width, y: size.height / 2),
                            anchor: .leading
                        )
                    }
                }
            }
    }
}

/// The two ways the private key becomes a file, under the iOS client's framing: a backup, with the
/// password-protected one first and recommended.
///
/// Ordered rather than presented as equals. The password-protected backup is a NIP-49
/// `ncryptsec1` file that is useless to whoever finds it without the password; the other one is
/// the account itself, in a file, and it goes behind a confirmation that says so.
struct ProfileKeysBackupSection: View {
    @Environment(\.locale) private var locale
    let isExporting: Bool
    let exportWithoutPassword: @MainActor () async -> Void
    /// Runs as the password sheet opens, so a revealed key is not left on the page behind it.
    var willExportWithPassword: @MainActor () -> Void = {}

    @State private var isShowingEncryptedExport = false
    @State private var isConfirmingRawExport = false

    var body: some View {
        // No rows: the group is a task, so its title and explanation sit on the page with the keys
        // above (`ProfileKeyGroups`), and the backup is its actions trailing under the note, as a
        // section footer draws them (M-33), with an ellipsis because a sheet or alert follows. Two
        // plain buttons side by side: the recommended, password-protected backup is the primary
        // one, at the trailing edge as a Mac dialog puts its default; the unprotected one is
        // secondary, and still goes behind its own confirmation.
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("Back Up Your Private Key"))
            SettingsFooterText(
                L10n.string(
                    "Keep your private key somewhere safe. If you lose it, White Noise can't recover it. We recommend protecting your backup with a password."
                )
            )
            HStack {
                Button(L10n.string("Back Up Without a Password…")) {
                    isConfirmingRawExport = true
                }
                .disabled(isExporting)

                Button(L10n.string("Back Up With a Password…")) {
                    willExportWithPassword()
                    isShowingEncryptedExport = true
                }
                .wnPrimaryButtonStyle()
                .disabled(isExporting)
            }
            // Stated, because the buttons sit in a section header, whose emphasised style would
            // otherwise reach their labels.
            .font(.body)
            .fontWeight(.regular)
            .wnSecondaryButtonStyle()
            .wnSettingsRowButton()
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .sheet(isPresented: $isShowingEncryptedExport) {
            EncryptedPrivateKeyExportSheet()
                .environment(\.locale, locale)
                // The sheet inherits the settings scaffold's capsule; sheets keep their own shape.
                .wnButtonShape(.rounded)
        }
        .confirmationDialog(
            L10n.string("Export Without a Password?"),
            isPresented: $isConfirmingRawExport,
            titleVisibility: .visible
        ) {
            Button(L10n.string("Export Key"), role: .destructive) {
                Task { await exportWithoutPassword() }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "We recommend exporting with a password to protect your private key. Without one, anyone with the exported key can use your profile. Keep it safe and don't share it."
                ))
        }
    }
}

#Preview("Private key, concealed, then backup") {
    Form {
        ProfileKeyGroups {
            ProfileKeysPrivateKeySection(model: .preview(), localSigning: true)
            ProfileKeysBackupSection(isExporting: false, exportWithoutPassword: {})
        }
    }
    .formStyle(.grouped)
    .frame(width: 520)
}

#Preview("Private key, revealed") {
    Form {
        ProfileKeyGroups {
            ProfileKeysPrivateKeySection(
                model: .preview(revealedNsec: "nsec1qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0jqxz3xm"),
                localSigning: true
            )
        }
    }
    .formStyle(.grouped)
    .frame(width: 520)
}

#Preview("Key field group") {
    Form {
        ProfileKeyGroups {
            ProfileKeyFieldGroup(helper: "Share this key so people can find and connect with you.") {
                Text(verbatim: "Public Key")
            } field: {
                ProfileKeyField {
                    Text(verbatim: "npub1qy88wumn8ghj7mn0wvhxcmmv9uq3zamnwvaz7tmwdaehgu3wd3skuep0")
                        .font(.body.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } accessory: {
                    Image(systemName: "doc.on.doc").keyRowIconFrame()
                    Image(systemName: "qrcode").keyRowIconFrame()
                }
            }
        }
    }
    .formStyle(.grouped)
    .frame(width: 520)
}
