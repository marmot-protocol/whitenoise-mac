//
//  ExternalLinkAddress.swift
//  whitenoise-mac
//
//  How an external link's real destination is written out, for the hover tooltip and the
//  click confirmation alike.
//

import Foundation

nonisolated enum ExternalLinkAddress {
    /// The longest address shown whole.
    static let displayLimit = 300

    /// `url` as the browser will be handed it, with an internationalized host in its ASCII
    /// (punycode) form, so a look-alike host cannot pass for the real one. A long address is cut
    /// in the middle of what follows its host, never in the host: a sender could pad the host so
    /// the domain that matters falls in the cut.
    static func displayString(for url: URL, limit: Int = displayLimit) -> String {
        guard url.absoluteString.count > limit else { return url.absoluteString }
        // The host's range indexes the components' own string, so cut that one.
        let components = URLComponents(string: url.absoluteString)
        let text = components?.string ?? url.absoluteString
        let hostEnd = (components?.rangeOfPort ?? components?.rangeOfHost)?.upperBound ?? text.startIndex
        let origin = text[..<hostEnd]
        let rest = text[hostEnd...]
        let kept = max(limit - origin.count, 60) / 2
        guard rest.count > kept * 2 else { return text }
        return origin + rest.prefix(kept) + "…" + rest.suffix(kept)
    }
}
