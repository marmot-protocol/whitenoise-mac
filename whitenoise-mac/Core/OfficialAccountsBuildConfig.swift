import Foundation

/// The official accounts' keys this build carries.
///
/// Each key is a build setting surfaced through `Config/Info.plist`, as the support key is
/// (`SupportContactBuildConfig`): `WN_WHITENOISE_PUBKEY` and `WN_MARMOT_PUBKEY` in
/// `Config/AppBuild.xcconfig`, and `WN_SUPPORT_PUBKEY` for White Noise Support. A key left empty or
/// unset badges no account for that role.
nonisolated struct OfficialAccountsBuildConfig: Equatable, Sendable {
    static let whiteNoiseInfoDictionaryKey = "WhiteNoiseOfficialPubkey"
    static let marmotInfoDictionaryKey = "WhiteNoiseMarmotPubkey"

    /// Each account as configured: an `npub` or hex key, or nil when the build has none.
    let whiteNoisePubkey: String?
    let marmotPubkey: String?
    let supportPubkey: String?

    static func current(
        infoDictionary: [String: Any] = Bundle.main.infoDictionary ?? [:]
    ) -> OfficialAccountsBuildConfig {
        OfficialAccountsBuildConfig(
            whiteNoisePubkey: value(whiteNoiseInfoDictionaryKey, in: infoDictionary),
            marmotPubkey: value(marmotInfoDictionaryKey, in: infoDictionary),
            supportPubkey: SupportContactBuildConfig.current(infoDictionary: infoDictionary)?.pubkey
        )
    }

    private static func value(_ key: String, in infoDictionary: [String: Any]) -> String? {
        let raw = (infoDictionary[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        // An unset build setting reaches the plist as `$(NAME)` rather than as nothing.
        guard let raw, !raw.isEmpty, !(raw.hasPrefix("$(") && raw.hasSuffix(")")) else { return nil }
        return raw
    }
}
