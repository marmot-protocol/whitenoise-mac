import MarmotKit

/// What a person is called without your nickname for them, which goes over it
/// (`ContactNicknames.displayName(forContactAccountIdHex:published:)`).
nonisolated enum PublishedName {
    /// The first of these that reads as a name: the display name in their profile, its short name,
    /// what the group's roster calls them, then MarmotKit's directory.
    static func resolve(_ profile: WorkspaceState.ResolvedPeerFFI?, rosterName: String? = nil) -> String? {
        [profile?.profileDisplayName, profile?.profileName, rosterName, profile?.directoryDisplayName]
            .lazy.compactMap(PeerDisplayText.sanitize).first
    }
}

nonisolated extension WorkspaceState.ResolvedPeerFFI {
    /// What MarmotKit already knows about a person. Reads its database, never the network.
    init(accountIdHex: String, client: any MarmotRuntime) {
        let profile = try? client.userProfile(accountIdHex: accountIdHex)
        self.init(
            profileDisplayName: profile?.displayName,
            profileName: profile?.name,
            profilePicture: profile?.picture,
            directoryDisplayName: client.displayName(accountIdHex: accountIdHex),
            profileAbout: profile?.about
        )
    }
}
