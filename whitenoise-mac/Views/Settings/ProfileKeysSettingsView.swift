//
//  ProfileKeysSettingsView.swift
//  whitenoise-mac
//
//  The Profile Keys page: the public key you hand out, the private key you never do, and
//  the backup that takes the private one off this Mac as a file.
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
    var remoteSigner: RemoteSignerSettingsViewModel?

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
                        .settingsSearchTarget(.publicKey)
                    ProfileKeysPrivateKeySection(model: model, localSigning: account.localSigning)
                    if account.localSigning {
                        ProfileKeysBackupSection(
                            isExporting: workspace.isExportingPrivateKey,
                            exportWithoutPassword: {
                                await workspace.exportActiveAccountPrivateKey(.raw)
                            },
                            willBackUp: model.hidePrivateKey
                        )
                        .settingsSearchTarget(.backUpPrivateKey)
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
                    if account.externalSigning, let remoteSigner {
                        RemoteSignerSettingsSection(model: remoteSigner)
                            .settingsSearchTarget(.remoteSigner)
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
/// One line that never wraps (M-134): the whole npub is in the field, selectable, and scrolls
/// sideways inside it, as a text field's overflow does. The copy button is what anyone actually
/// uses.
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
                ProfileKeyScrollingValue {
                    Text(verbatim: npub)
                        .textSelection(.enabled)
                }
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
            // On the field's leading edge with the title, as Apple aligns a field's label and
            // its help text: one line for the title, the field and the note (owner, 2026-12-04).
            VStack(alignment: .leading, spacing: 4) {
                SettingsFooterText(helper)
                status
            }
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

/// The app's regular text field around a value that is read, not typed (M-134): rounded-rect
/// corners on the text background with a hairline border, the chrome AI Agents' Public Key field
/// has, never a pill, with the key's controls in its trailing edge. One line at the regular
/// field height.
private struct ProfileKeyField<Value: View, Accessory: View>: View {
    @ViewBuilder let value: Value
    @ViewBuilder let accessory: Accessory

    @Environment(\.controlSize) private var controlSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        HStack(spacing: 4) {
            value
            accessory
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(minHeight: WNPillFieldMetrics.height(for: controlSize))
        // Stated, because the field sits in a section header, whose emphasised style would
        // otherwise reach the value and the control glyphs.
        .font(.body)
        .fontWeight(.regular)
        .background(WNColor.backgroundPrimary, in: shape)
        .overlay(shape.strokeBorder(WNColor.borderTertiary, lineWidth: 1))
    }
}

/// A key on one line that scrolls sideways inside its field rather than wrapping or truncating, as
/// a text field's overflow does, with no scroll bar of its own.
private struct ProfileKeyScrollingValue<Value: View>: View {
    @ViewBuilder let value: Value

    var body: some View {
        ScrollView(.horizontal) {
            value
                .lineLimit(1)
                .fixedSize()
        }
        .scrollIndicators(.never)
        .foregroundStyle(WNColor.backgroundContentSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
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
                // One line once revealed, scrolling sideways inside the field (M-134): every
                // character can still be compared by eye, which a truncated line would hide.
                ProfileKeyScrollingValue {
                    Text(revealedNsec)
                        // Disabled outright, not merely left unset: ContentView turns selection on
                        // for the whole window, and a selectable key could be copied without
                        // passing the "Copy Private Key?" confirmation or getting the concealed
                        // pasteboard marker.
                        .textSelection(.disabled)
                }
            } else {
                ConcealedKeyBullets()
                    .foregroundStyle(WNColor.backgroundContentSecondary)
            }
        }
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
                    let bullet = context.resolve(Text(verbatim: "•").font(.body))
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

/// The backup, under the iOS client's framing: one button that opens a choice between a backup with
/// a password and one without (M-141).
///
/// The password-protected backup is a NIP-49 `ncryptsec1` file that is useless to whoever finds it
/// without the password; the other one is the account itself, in a file, so the alert that offers it
/// says so.
struct ProfileKeysBackupSection: View {
    @Environment(\.locale) private var locale
    let isExporting: Bool
    let exportWithoutPassword: @MainActor () async -> Void
    /// Runs as the backup alert opens, so a revealed key is not left on the page behind it.
    var willBackUp: @MainActor () -> Void = {}

    @State private var isChoosing = false
    @State private var isShowingPasswordSheet = false

    var body: some View {
        // No rows: the group is a task, so its title and explanation sit on the page with the keys
        // above (`ProfileKeyGroups`), and the backup is one action trailing under the note, as a
        // section footer draws them (M-33), with an ellipsis because a choice follows.
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("Back Up Your Private Key"))
            SettingsFooterText(
                L10n.string(
                    "Keep your private key somewhere safe. If you lose it, White Noise can't recover it. We recommend protecting your backup with a password."
                )
            )
            Button(L10n.string("Back Up Private Key…")) {
                willBackUp()
                isChoosing = true
            }
            .disabled(isExporting)
            // Stated, because the button sits in a section header, whose emphasised style would
            // otherwise reach its label.
            .font(.body)
            .fontWeight(.regular)
            .wnSecondaryButtonStyle()
            .wnSettingsRowButton()
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        // The choice, as three stacked alert buttons (M-141): with a password first and the
        // default, then without, then Cancel. The alert's text is the warning, so the no-password
        // way goes straight to the save panel with no second question.
        .alert(L10n.string("Back Up Private Key"), isPresented: $isChoosing) {
            Button(L10n.string("Export With a Password…")) {
                isShowingPasswordSheet = true
            }
            .keyboardShortcut(.defaultAction)
            Button(L10n.string("Export Without a Password…")) {
                Task { await exportWithoutPassword() }
            }
            Button(L10n.string("Cancel"), role: .cancel) {}
        } message: {
            Text(
                L10n.string(
                    "We recommend exporting with a password to protect your private key. Without one, anyone with the exported key can use your profile. Keep it safe and don't share it."
                ))
        }
        .sheet(isPresented: $isShowingPasswordSheet) {
            EncryptedPrivateKeyExportSheet()
                .environment(\.locale, locale)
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
                    ProfileKeyScrollingValue {
                        Text(verbatim: "npub1qy88wumn8ghj7mn0wvhxcmmv9uq3zamnwvaz7tmwdaehgu3wd3skuep0")
                    }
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
