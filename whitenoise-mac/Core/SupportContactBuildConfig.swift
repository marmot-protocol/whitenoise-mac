import Foundation

/// The White Noise Support account this build chats with, ported from whitenoise-ios
/// (`WhiteNoiseSupportContact`).
///
/// The key is a build setting (`WN_SUPPORT_PUBKEY`, see `Config/AppBuild.xcconfig`) surfaced through
/// `Config/Info.plist`. iOS uses the same account in every build, and so does every flavor here. A
/// build without a key, or with one MDK cannot read, has no support chat: Settings → Support then
/// shows the Website and Email links on their own rather than a chat that cannot start.
nonisolated struct SupportContactBuildConfig: Equatable, Sendable {
    static let infoDictionaryKey = "WhiteNoiseSupportPubkey"

    /// The support account as configured: an `npub` or hex key, normalized by MDK when used.
    let pubkey: String

    static func current(
        infoDictionary: [String: Any] = Bundle.main.infoDictionary ?? [:]
    ) -> SupportContactBuildConfig? {
        let raw = (infoDictionary[infoDictionaryKey] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // An unset build setting reaches the plist as `$(NAME)` rather than as nothing.
        guard let raw, !raw.isEmpty, !(raw.hasPrefix("$(") && raw.hasSuffix(")")) else { return nil }
        return SupportContactBuildConfig(pubkey: raw)
    }
}
