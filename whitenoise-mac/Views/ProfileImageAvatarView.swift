import SwiftUI

struct ProfileImageAvatarView: View {
    let seed: String
    let initials: String
    /// Already passed through `RemoteImageURLPolicy` (https only). Drawn only when there is no
    /// `localImagePayload`, and fetched through MDK's `downloadProfileImage`, never the app's
    /// own socket.
    let sanitizedPictureURL: URL?
    let localImagePayload: DownloadedMediaPayload?
    let size: CGFloat
    let isSelected: Bool
    let accountRef: String?
    let loader: ProfileImageLoader

    init(
        seed: String,
        initials: String,
        sanitizedPictureURL: URL?,
        localImagePayload: DownloadedMediaPayload? = nil,
        size: CGFloat,
        isSelected: Bool,
        accountRef: String? = nil,
        loader: ProfileImageLoader = .shared
    ) {
        self.seed = seed
        self.initials = initials
        self.sanitizedPictureURL = sanitizedPictureURL
        self.localImagePayload = localImagePayload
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
    @Environment(\.locale) private var locale

    /// The URL to fetch, or nil for a person who is or may be blocked (the block list has not
    /// loaded): for a person `seed` is their account id, and fetching a picture from the server
    /// they chose would tell them this device is online. Bytes MDK already holds
    /// (`localImagePayload`) still draw.
    private var fetchedPictureURL: URL? {
        policy.mayBeBlocked(seed) ? nil : sanitizedPictureURL
    }

    private var isHeldByLockdownMode: Bool {
        policy.isLockdownModeEnabled
            && (localImagePayload != nil || fetchedPictureURL != nil)
            && lockdownAvatarReveals?.isRevealed(seed) != true
    }

    var body: some View {
        if let hold {
            // Neither decoded nor fetched until the user asks. Held even with no picture in hand:
            // MDK fetches nothing of an invitation's until asked, so the click is what brings it.
            HeldAvatarImageButton(seed: seed, size: size, isSelected: isSelected, reveal: hold.reveal)
        } else if isHeldByLockdownMode {
            // Under macOS Lockdown Mode, peer avatars wait for an explicit click before decoding
            // or fetching (#1313).
            let revealLabel = L10n.string("Load profile photo", locale: locale)
            HeldAvatarImageButton(
                seed: seed,
                size: size,
                isSelected: isSelected,
                helpText: revealLabel,
                accessibilityLabelText: revealLabel
            ) {
                lockdownAvatarReveals?.reveal(seed)
            }
        } else {
            Group {
                if let localImagePayload {
                    DownsampledDataImage(payload: localImagePayload, maxPixelSize: size * 2) { image in
                        image
                            .resizable()
                            .scaledToFill()
                    } placeholder: {
                        AvatarView(
                            seed: seed, initials: initials, size: size, isSelected: isSelected, drawsChrome: false)
                    }
                } else if let imageURL = fetchedPictureURL {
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
            .modifier(AvatarChromeModifier(isSelected: isSelected, ringColor: ringColor))
        }
    }

    /// A picture keeps the neutral hairline; the initials fallback wears its accent border, whose
    /// pale fill needs the ring to read as an object. Keyed on whether an image will be *attempted*
    /// rather than on whether one has decoded, so the ring does not change color mid-load.
    private var ringColor: Color {
        let showsPicture = localImagePayload != nil || fetchedPictureURL != nil
        return showsPicture ? AvatarChromeModifier.neutralRing : AvatarPalette.colors(for: seed).border
    }
}

extension EnvironmentValues {
    /// Session-only avatar reveals for the active account under Lockdown Mode.
    @Entry var lockdownAvatarReveals: LockdownAvatarReveals?
}
