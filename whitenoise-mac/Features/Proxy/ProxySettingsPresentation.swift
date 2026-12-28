import Foundation
import MarmotKit

/// The proxy screen's wording, by route kind and result.
nonisolated enum ProxySettingsPresentation {
    static func kindTitle(_ kind: NetworkChoice.Kind, locale: Locale) -> String {
        switch kind {
        case .direct: L10n.string("Off", locale: locale)
        case .tor: "Tor"
        case .socks5: L10n.string("Other SOCKS5 Proxy", locale: locale)
        }
    }

    /// The Welcome entry's accessibility value.
    /// Empty until the saved setting has been read, rather than a guess.
    static func entryValue(_ kind: NetworkChoice.Kind?, locale: Locale) -> String {
        switch kind {
        case .tor: "Tor"
        case .socks5: "SOCKS5"
        case .direct: L10n.string("Off", locale: locale)
        case nil: ""
        }
    }

    static func loginExplanation(_ kind: NetworkChoice.Kind, locale: Locale) -> String {
        kind == .tor
            ? L10n.string(
                "With Tor, a login normally gives White Noise circuits of its own. It reaches the proxy unencrypted, so don’t reuse a password.",
                locale: locale)
            : L10n.string(
                "Use the login your proxy requires. It reaches the proxy unencrypted, so don’t reuse a password.",
                locale: locale)
    }

    static func kindFooter(_ kind: NetworkChoice.Kind, locale: Locale) -> String {
        switch kind {
        case .direct:
            L10n.string(
                "White Noise connects directly. Relays and media servers can see your IP address.", locale: locale)
        case .tor:
            L10n.string(
                "Use Tor’s SOCKS port, for example Tor on a computer in your network. White Noise connects only through it and stays offline while it can’t reach it.",
                locale: locale)
        case .socks5:
            L10n.string(
                "White Noise connects only through the proxy and stays offline while it can’t reach it. This network’s DNS looks up server names, so choose Tor if the proxy is Tor.",
                locale: locale)
        }
    }

    /// Wording for a problem the person can fix by typing; `nil` for an
    /// empty address, which only keeps Save off.
    static func problemMessage(_ problem: NetworkChoice.Problem, draft: NetworkChoice, locale: Locale) -> String? {
        switch problem {
        case .missingAddress:
            nil
        case .invalidAddress:
            L10n.string(
                "Use a numeric address with a port, such as 192.168.1.20:9050. Hostnames aren’t supported.",
                locale: locale)
        case .incompleteLogin:
            draft.username.isEmpty && draft.password.isEmpty
                ? nil
                : L10n.string("Enter both a username and a password.", locale: locale)
        case .loginTooLong:
            L10n.string("The username and password are too long together.", locale: locale)
        case .loginHasInvalidCharacters:
            L10n.string("The username or password has a character that can’t be used.", locale: locale)
        case .savedLoginNeedsReentry:
            nil
        }
    }

    static func checkFooter(_ kind: NetworkChoice.Kind, locale: Locale) -> String {
        kind == .tor
            ? L10n.string(
                "Asks check.torproject.org, through the proxy only, whether the connection arrives over Tor.",
                locale: locale)
            : L10n.string(
                "Asks check.torproject.org through the proxy. This network’s DNS looks up that name first.",
                locale: locale)
    }

    enum Tone: Equatable {
        case success
        case warning
        case failure
    }

    static func checkTone(_ outcome: NetworkCheckOutcomeFfi, kind: NetworkChoice.Kind) -> Tone {
        switch outcome {
        case .tor: .success
        case .notTor: kind == .tor ? .warning : .success
        case .off, .invalidCandidate, .proxyUnreachable, .timeout, .invalidResponse: .failure
        }
    }

    static func checkMessage(_ outcome: NetworkCheckOutcomeFfi, draft: NetworkChoice, locale: Locale) -> String {
        let kind = draft.kind
        return switch outcome {
        case .tor:
            kind == .tor
                ? L10n.string("Connected through Tor.", locale: locale)
                : L10n.string(
                    "Connected through Tor. Choose Tor above so server names are looked up through Tor too.",
                    locale: locale)
        case .notTor:
            kind == .tor
                ? L10n.string(
                    "The proxy works, but traffic doesn’t leave through Tor. Check the address, or choose Other SOCKS5 Proxy.",
                    locale: locale)
                : L10n.string("The proxy works.", locale: locale)
        case .proxyUnreachable:
            draft.usesLogin
                ? L10n.string(
                    "Nothing answered at this address, or the proxy refused the login. Check that the proxy is running and accepts connections from this device.",
                    locale: locale)
                : L10n.string(
                    "Nothing answered at this address. Check that the proxy is running and accepts connections from this device.",
                    locale: locale)
        case .timeout:
            kind == .tor
                ? L10n.string("The check timed out. Tor may still be starting; try again in a moment.", locale: locale)
                : L10n.string("The check timed out. Try again in a moment.", locale: locale)
        case .invalidResponse:
            L10n.string("The check couldn’t read the answer. Try again.", locale: locale)
        case .off, .invalidCandidate:
            L10n.string("These settings can’t be used.", locale: locale)
        }
    }

    /// A proxy on this network fails until iOS allows Local Network access,
    /// which the result alone doesn't say.
    static func localNetworkHint(_ outcome: NetworkCheckOutcomeFfi, draft: NetworkChoice, locale: Locale) -> String? {
        guard outcome == .proxyUnreachable || outcome == .timeout, draft.isLocalNetworkAddress else { return nil }
        return L10n.string(
            "A proxy on your local network also needs Local Network access for White Noise, which you can turn on in System Settings > Privacy & Security > Local Network.",
            locale: locale)
    }

    static func saveFailureMessage(_ failure: NetworkPolicyFailure, locale: Locale) -> String {
        switch failure {
        case .busy:
            L10n.string(
                "Couldn’t save the proxy setting because White Noise is busy. Save again in a moment.", locale: locale)
        case .unavailable:
            L10n.string("Couldn’t save the proxy setting. Save again, or close and reopen White Noise.", locale: locale)
        case .loginKeyLost:
            L10n.string(
                "This device no longer has the key that protects a saved proxy login, so a login can’t be saved. Save without a login, or use Erase App Data to start over.",
                locale: locale)
        case .invalid:
            L10n.string("These settings can’t be used.", locale: locale)
        case .loginNeeded:
            welcomeExitMessage(.loginNeeded, locale: locale)
        }
    }

    /// Why startup stopped at the saved proxy setting.
    static func startupMessage(_ failure: NetworkPolicyFailure, locale: Locale) -> String {
        switch failure {
        case .loginKeyLost:
            L10n.string(
                "White Noise can’t open the saved proxy login, because this device no longer has the key that protects it. Change the proxy setting to continue.",
                locale: locale)
        case .invalid:
            L10n.string(
                "White Noise can’t use its saved proxy setting. Change the proxy setting to continue.", locale: locale)
        case .busy, .unavailable, .loginNeeded:
            L10n.string(
                "White Noise couldn’t read its saved proxy setting. Change the proxy setting to continue.",
                locale: locale)
        }
    }

    /// Why Sign In or Sign Up couldn't save the proxy setting.
    static func welcomeExitMessage(_ failure: NetworkPolicyFailure, locale: Locale) -> String {
        failure == .loginNeeded
            ? L10n.string(
                "Enter the proxy login again in Proxy, or close and reopen White Noise to start without a proxy.",
                locale: locale)
            : L10n.string("Couldn’t save the proxy setting. Try again in a moment.", locale: locale)
    }
}
