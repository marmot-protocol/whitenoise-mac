//
//  ProfileChooserView.swift
//  whitenoise-mac
//
//  "Choose a profile": what the detail pane shows after the active profile was deleted or signed
//  out of while two or more signed-in profiles remain on this Mac. Ported from `whitenoise-ios`,
//  whose account exit asks for an explicit choice (`AccountExitProfileChooser` /
//  `SignedOutProfilesView`) instead of quietly moving the user into whichever identity happens to
//  be listed first. With exactly one profile left there is nothing to choose, so the workspace
//  switches straight into it and this view never appears. That is a deliberate divergence: iOS
//  asks even then (`AppState.requestProfileSelection()` runs for any number of survivors), and
//  this app does not put up a chooser with a single row.
//

import SwiftUI

/// Lists the signed-in profiles left on this Mac, and offers to add another one.
///
/// Takes everything through `init`: the shell decides what choosing a profile does. The one
/// workspace read left is `CopyableKeyLabel`'s npub encoding in each row.
struct ProfileChooserView: View {
    let accounts: [AccountItem]
    /// Disables the rows while another account change is still running.
    var isBusy = false
    let onChoose: (AccountItem) -> Void
    let onAddProfile: () -> Void

    @Environment(\.locale) private var locale

    private static let groupSpacing: CGFloat = 24

    var body: some View {
        let column = VStack(spacing: Self.groupSpacing) {
            VStack(spacing: Self.groupSpacing) {
                ProfileChooserHeader(isBusy: isBusy)

                LazyVStack(spacing: 0) {
                    ForEach(accounts) { account in
                        if account.id != accounts.first?.id {
                            Divider()
                                .padding(.leading, ProfileChooserRow.textInset)
                                .padding(.trailing, ProfileChooserRow.inset)
                        }
                        Button {
                            onChoose(account)
                        } label: {
                            ProfileChooserRow(account: account)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(WNColor.fillSecondary)
                .clipShape(.rect(cornerRadius: WNInputMetrics.multilineCornerRadius, style: .continuous))
                .disabled(isBusy)
            }
            .frame(maxHeight: .infinity)

            Button(action: onAddProfile) {
                Text(L10n.string("Add Profile…", locale: locale))
                    .frame(maxWidth: .infinity)
            }
            .wnSecondaryButtonStyle()
            .onboardingPaneControls()
            .disabled(isBusy)
        }
        .frame(maxWidth: OnboardingLayout.contentWidth)
        .padding(.top, Self.groupSpacing)
        .padding(.bottom, OnboardingLayout.cardBottomInset)

        // A short roster centres above Add Profile. Once it no longer fits,
        // scroll the whole column so every profile and the action remain reachable.
        ViewThatFits(in: .vertical) {
            column
            OnboardingCardScroll { column }
        }
        .frame(maxWidth: .infinity, maxHeight: OnboardingLayout.cardHeight)
    }
}

/// The status takes the title's place until the same profile rows can be chosen.
private struct ProfileChooserHeader: View {
    @Environment(\.locale) private var locale
    let isBusy: Bool

    var body: some View {
        VStack(spacing: OnboardingLayout.actionSpacing) {
            HStack(spacing: 8) {
                if isBusy {
                    ProgressView().controlSize(.small)
                }
                Text(L10n.string(isBusy ? "Updating profiles…" : "Choose a Profile", locale: locale))
            }
            .font(.title3.weight(.semibold))
            Text(L10n.string("These profiles are still signed in on this Mac.", locale: locale))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
    }
}

/// One signed-in profile: avatar, name and the start and end of its key.
private struct ProfileChooserRow: View {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false
    let account: AccountItem
    static let inset: CGFloat = 12
    static let textInset = inset + MessagesLayout.settingsProfileAvatarSize + inset

    var body: some View {
        HStack(spacing: Self.inset) {
            ProfileImageAvatarView(
                seed: account.accountIdHex,
                initials: account.initials,
                sanitizedPictureURL: account.sanitizedPictureURL,
                size: MessagesLayout.settingsProfileAvatarSize,
                isSelected: false,
                accountRef: account.accountRef
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(account.displayName)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                CopyableKeyLabel(accountIdHex: account.accountIdHex, showsCopyButton: false)
            }

            Spacer(minLength: 0)

            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(Self.inset)
        .background(isEnabled && isHovered ? WNColor.fillSecondaryHover : .clear)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

#Preview {
    ProfileChooserView(
        accounts: AccountItem.samples,
        onChoose: { _ in },
        onAddProfile: {}
    )
    .frame(width: 640, height: 520)
    // `CopyableKeyLabel` encodes each row's npub through the workspace.
    .environment(WorkspaceState.preview())
}
