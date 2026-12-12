import Foundation

nonisolated struct OpenverseImageRecord: Decodable, Sendable {
    let id: String
    let title: String?
    let url: String?
    let thumbnail: String?
    let creator: String?
    let license: String?
    let licenseVersion: String?
    let licenseURL: String?
    let attribution: String?
    let foreignLandingURL: String?
    let width: Int?
    let height: Int?

    nonisolated enum CodingKeys: String, CodingKey {
        case id
        case title
        case url
        case thumbnail
        case creator
        case license
        case licenseVersion = "license_version"
        case licenseURL = "license_url"
        case attribution
        case foreignLandingURL = "foreign_landing_url"
        case width
        case height
    }

    var groupImageSearchResult: GroupImageSearchResult? {
        guard let url = url?.trimmingCharacters(in: .whitespacesAndNewlines),
            !url.isEmpty,
            let parsedURL = URL(string: url),
            ["http", "https"].contains(parsedURL.scheme?.lowercased() ?? "")
        else { return nil }

        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return GroupImageSearchResult(
            id: id,
            title: title?.isEmpty == false ? title! : L10n.string("Untitled image"),
            imageURL: url,
            thumbnailURL: thumbnail?.nilIfBlank,
            creator: creator?.nilIfBlank,
            license: license?.nilIfBlank,
            attribution: attribution?.nilIfBlank,
            sourceURL: Self.webURL(foreignLandingURL),
            width: width,
            height: height,
            licenseVersion: licenseVersion?.nilIfBlank,
            licenseURL: Self.webURL(licenseURL)
        )
    }

    /// A link the picker may open in the browser: trimmed, and only `http` or `https`. Anything
    /// else in a third-party record is dropped rather than handed to `NSWorkspace`.
    private static func webURL(_ value: String?) -> String? {
        guard let trimmed = value?.nilIfBlank,
            let url = URL(string: trimmed),
            ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        else { return nil }
        return trimmed
    }
}
