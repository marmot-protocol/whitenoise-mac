import Foundation

nonisolated struct GroupImageSearchResult: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let imageURL: String
    let thumbnailURL: String?
    let creator: String?
    let license: String?
    let attribution: String?
    let sourceURL: String?
    let width: Int?
    let height: Int?
    /// The licence's version, `"4.0"` for CC BY 4.0. Absent for licences that have none.
    var licenseVersion: String? = nil
    /// The licence deed, for the picker's attribution link. Only ever `http` or `https`.
    var licenseURL: String? = nil

    var dimension: String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width)x\(height)"
    }

    /// The URL used to render the search-result thumbnail. Only the
    /// Openverse-proxied `thumbnailURL` is used; the arbitrary origin
    /// `imageURL` is never fetched for previews (whitenoise-mac#315), so a
    /// result without a usable thumbnail renders the placeholder instead.
    var previewURL: URL? {
        guard let thumbnailURL = thumbnailURL?.nilIfBlank else { return nil }
        return URL(string: thumbnailURL)
    }

    /// The licence as people read it — `CC BY-SA 4.0`, `CC0 1.0`, `Public Domain Mark 1.0` —
    /// rather than Openverse's lowercase code. Licence names are proper names and stay
    /// untranslated, like the deeds they link to.
    var licenseLabel: String? {
        guard let code = license?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !code.isEmpty
        else { return nil }
        let name: String
        switch code {
        case "cc0":
            name = "CC0"
        case "pdm":
            name = "Public Domain Mark"
        default:
            name = "CC \(code.uppercased())"
        }
        guard let version = licenseVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty
        else { return name }
        return "\(name) \(version)"
    }

    /// The deed `licenseLabel` links to, when the record carried a safe one.
    var licenseLink: URL? {
        licenseURL?.nilIfBlank.flatMap(URL.init(string:))
    }

    /// The page the image was published on, which is where its attribution lives.
    var sourceLink: URL? {
        guard let sourceURL = sourceURL?.nilIfBlank,
            let url = URL(string: sourceURL),
            ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        else { return nil }
        return url
    }

    var creditLine: String {
        let creatorText = creator?.trimmingCharacters(in: .whitespacesAndNewlines)

        switch (creatorText?.isEmpty == false ? creatorText : nil, licenseLabel) {
        case (let creator?, let license?):
            return "\(creator) · \(license)"
        case (let creator?, nil):
            return creator
        case (nil, let license?):
            return license
        default:
            return L10n.string("Openverse")
        }
    }
}
