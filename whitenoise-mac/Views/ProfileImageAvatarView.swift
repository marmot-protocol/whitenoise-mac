import MarmotKit
import SwiftUI

struct ProfileImageAvatarView: View {
    let seed: String
    let initials: String
    /// Already passed through `RemoteImageURLPolicy` (https only). Drawn only when there is no
    /// `localImagePayload`, and fetched through MDK's `downloadProfileImage`, never the app's
    /// own socket.
    let sanitizedPictureURL: URL?
    let localImagePayload: DownloadedMediaPayload?
    let asset: ChatAvatarAsset?
    let profileID: String?
    let size: CGFloat
    let isSelected: Bool
    let accountRef: String?
    let loader: ProfileImageLoader

    init(
        seed: String,
        initials: String,
        sanitizedPictureURL: URL?,
        localImagePayload: DownloadedMediaPayload? = nil,
        asset: ChatAvatarAsset? = nil,
        profileID: String? = nil,
        size: CGFloat,
        isSelected: Bool,
        accountRef: String? = nil,
        loader: ProfileImageLoader = .shared
    ) {
        self.seed = seed
        self.initials = initials
        self.sanitizedPictureURL = sanitizedPictureURL
        self.localImagePayload = localImagePayload
        self.asset = asset
        self.profileID = profileID
        self.size = size
        self.isSelected = isSelected
        self.accountRef = accountRef
        self.loader = loader
    }

    /// Set inside a pending invitation whose pictures wait for a click (`InviteImageReveals`).
    @Environment(\.avatarImageHold) private var hold
    /// Session-only avatar reveals under macOS Lockdown Mode (`LockdownAvatarReveals`).
    @Environment(\.lockdownAvatarReveals) private var lockdownAvatarReveals
    /// Carries the account's blocked people and Lockdown Mode state (set for the whole window in
    /// `ContentView`, and per conversation in each transcript cell).
    @Environment(\.mediaAutoDownloadPolicy) private var policy
    @Environment(\.avatarAssetStore) private var store
    @Environment(\.locale) private var locale

    var body: some View {
        let projected = asset?.metadata ?? profileID.flatMap { store?.profileAsset($0) }
        let current = projected.map { store?.current($0) ?? $0 }
        let blocked = policy.mayBeBlocked(profileID ?? seed)
        // The URL helper cannot authorize a retained asset, even if its URL is identical.
        let url = projected == nil && !blocked ? sanitizedPictureURL : nil
        let image = picturePayload(for: current)
        let locked = policy.isLockdownModeEnabled && lockdownAvatarReveals?.isRevealed(seed) != true
        let encryptedHold = asset?.holdsEncryptedImage == true
        let demand = VisibleAvatar(
            asset: projected, storeID: store.map(ObjectIdentifier.init),
            allowsRequest: !blocked && !locked && !encryptedHold)
        Group {
            if let hold, projected == nil {
                HeldAvatarImageButton(seed: seed, size: size, isSelected: isSelected, reveal: hold.reveal)
            } else if let current, encryptedHold, image != nil,
                store?.revealedInvitationImages.contains(current.target) != true
            {
                HeldAvatarImageButton(seed: seed, size: size, isSelected: isSelected) {
                    if locked { lockdownAvatarReveals?.reveal(seed) }
                    store?.revealedInvitationImages.insert(current.target)
                }
            } else if locked && (image != nil || url != nil) {
                loadButton { lockdownAvatarReveals?.reveal(seed) }
            } else if let current, let store, image == nil, !blocked,
                current.needsClick(locallyHeld: locked || encryptedHold)
            {
                loadButton {
                    if locked { lockdownAvatarReveals?.reveal(seed) }
                    if encryptedHold { store.revealedInvitationImages.insert(current.target) }
                    store.loadExplicitly(current, locallyHeld: locked || encryptedHold)
                }
            } else {
                picture(image: image, url: url)
            }
        }
        .task(id: demand) {
            guard let projected, let store else { return }
            await store.show(projected, allowRequest: demand.allowsRequest, hasImage: image != nil)
        }
    }

    /// A recycled row can still carry the previous picture while the new reference loads.
    /// Never let that old payload hide a held target or replace an invalidated picture.
    private func picturePayload(for current: AvatarAssetFfi?) -> DownloadedMediaPayload? {
        guard let current else { return localImagePayload }
        if let payload = store?.payload(for: current) { return payload }
        guard AvatarAssetReads.isReadable(current.availability), let reference = current.reference,
            localImagePayload?.id == "\(reference)#\(current.contentRevision)"
        else { return nil }
        return localImagePayload
    }

    private func loadButton(_ action: @escaping @MainActor () -> Void) -> some View {
        let label = asset?.holdsEncryptedImage == true ? nil : L10n.string("Load profile photo", locale: locale)
        return HeldAvatarImageButton(
            seed: seed, size: size, isSelected: isSelected, helpText: label, accessibilityLabelText: label,
            reveal: action)
    }

    private func picture(image: DownloadedMediaPayload?, url: URL?) -> some View {
        Group {
            if let localImagePayload = image {
                DownsampledDataImage(payload: localImagePayload, maxPixelSize: size * 2) { image in
                    image
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    AvatarView(
                        seed: seed, initials: initials, size: size, isSelected: isSelected, drawsChrome: false)
                }
            } else if let imageURL = url {
                // Fetched through MDK only (`ProfileImageLoader`); if it cannot serve the URL,
                // the initials stay.
                ProfilePictureImage(
                    url: imageURL,
                    profileAccountIdHex: seed,
                    accountRef: accountRef,
                    maxPixelSize: size * 2,
                    loader: loader
                ) { image in
                    image
                        .resizable()
                        .scaledToFill()
                } placeholder: {
                    AvatarView(
                        seed: seed, initials: initials, size: size, isSelected: isSelected, drawsChrome: false)
                }
            } else {
                AvatarView(seed: seed, initials: initials, size: size, isSelected: isSelected, drawsChrome: false)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .modifier(
            AvatarChromeModifier(isSelected: isSelected, ringColor: ringColor(showsPicture: image != nil || url != nil))
        )
    }

    /// A picture keeps the neutral hairline; the initials fallback wears its accent border, whose
    /// pale fill needs the ring to read as an object. Keyed on whether an image will be *attempted*
    /// rather than on whether one has decoded, so the ring does not change color mid-load.
    private func ringColor(showsPicture: Bool) -> Color {
        return showsPicture ? AvatarChromeModifier.neutralRing : AvatarPalette.colors(for: seed).border
    }
}

/// Only changes to the projection or a local safety hold should restart visible demand.
private struct VisibleAvatar: Equatable {
    let asset: AvatarAssetFfi?
    let storeID: ObjectIdentifier?
    let allowsRequest: Bool
}

extension EnvironmentValues {
    @Entry var avatarAssetStore: AvatarAssetStore?
    /// Session-only avatar reveals for the active account under Lockdown Mode.
    @Entry var lockdownAvatarReveals: LockdownAvatarReveals?
}
