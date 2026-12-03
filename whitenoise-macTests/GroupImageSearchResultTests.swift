//
//  GroupImageSearchResultTests.swift
//  whitenoise-macTests
//

import Foundation
import Testing

@testable import whitenoise_mac

@MainActor struct GroupImageSearchResultTests {
    private func record(_ fields: [String: Any]) throws -> OpenverseImageRecord {
        var json: [String: Any] = ["id": "img-1"]
        json.merge(fields) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(OpenverseImageRecord.self, from: data)
    }

    private func result(creator: String?, license: String?) -> GroupImageSearchResult {
        GroupImageSearchResult(
            id: "img",
            title: "Title",
            imageURL: "https://example.com/a.jpg",
            thumbnailURL: nil,
            creator: creator,
            license: license,
            attribution: nil,
            sourceURL: nil,
            width: nil,
            height: nil
        )
    }

    @Test func recordMapsTrimmedFieldsAndDropsBlankOnes() throws {
        let mapped = try #require(
            try record([
                "title": "  Sunset  ",
                "url": "  https://cdn.example/sunset.jpg  ",
                "thumbnail": "   ",
                "creator": "Ada",
                "license": "",
                "attribution": "Photo by Ada",
                "foreign_landing_url": "https://openverse.org/image/img-1",
                "width": 640,
                "height": 480,
            ]).groupImageSearchResult
        )

        #expect(mapped.id == "img-1")
        #expect(mapped.title == "Sunset")
        #expect(mapped.imageURL == "https://cdn.example/sunset.jpg")
        #expect(mapped.thumbnailURL == nil)
        #expect(mapped.previewURL == nil)
        #expect(mapped.creator == "Ada")
        #expect(mapped.license == nil)
        #expect(mapped.attribution == "Photo by Ada")
        #expect(mapped.sourceURL == "https://openverse.org/image/img-1")
        #expect(mapped.dimension == "640x480")
    }

    @Test func recordWithoutATitleFallsBackToThePlaceholder() throws {
        let mapped = try #require(
            try record(["title": "  ", "url": "https://cdn.example/a.png"]).groupImageSearchResult
        )
        #expect(mapped.title == L10n.string("Untitled image"))
    }

    @Test func recordWithoutAnHTTPImageURLIsDropped() throws {
        #expect(try record([:]).groupImageSearchResult == nil)
        #expect(try record(["url": "   "]).groupImageSearchResult == nil)
        #expect(try record(["url": "ftp://cdn.example/a.png"]).groupImageSearchResult == nil)
        #expect(try record(["url": "file:///etc/passwd"]).groupImageSearchResult == nil)
        #expect(try record(["url": "HTTP://cdn.example/a.png"]).groupImageSearchResult != nil)
    }

    @Test func dimensionNeedsBothSidesPositive() {
        func dimension(_ width: Int?, _ height: Int?) -> String? {
            GroupImageSearchResult(
                id: "img", title: "t", imageURL: "https://x", thumbnailURL: nil, creator: nil,
                license: nil, attribution: nil, sourceURL: nil, width: width, height: height
            ).dimension
        }
        #expect(dimension(1024, 768) == "1024x768")
        #expect(dimension(nil, 768) == nil)
        #expect(dimension(1024, nil) == nil)
        #expect(dimension(0, 768) == nil)
        #expect(dimension(1024, -1) == nil)
    }

    @Test func creditLineCombinesCreatorAndLicenseName() {
        #expect(result(creator: " Ada ", license: " by-sa ").creditLine == "Ada · CC BY-SA")
        #expect(result(creator: "Ada", license: "  ").creditLine == "Ada")
        #expect(result(creator: nil, license: "cc0").creditLine == "CC0")
        #expect(result(creator: "", license: nil).creditLine == L10n.string("Openverse"))
    }

    @Test func licenseLabelNamesTheLicenseWithItsVersion() {
        func label(_ license: String?, _ version: String?) -> String? {
            var item = result(creator: nil, license: license)
            item.licenseVersion = version
            return item.licenseLabel
        }
        #expect(label("by", "4.0") == "CC BY 4.0")
        #expect(label("BY-NC-SA", " 2.0 ") == "CC BY-NC-SA 2.0")
        #expect(label("cc0", "1.0") == "CC0 1.0")
        #expect(label("pdm", "1.0") == "Public Domain Mark 1.0")
        #expect(label("by", "  ") == "CC BY")
        #expect(label(nil, "4.0") == nil)
    }

    @Test func recordKeepsLicenseDetailsAndOnlyWebLinks() throws {
        let mapped = try #require(
            try record([
                "url": "https://cdn.example/a.png",
                "license": "by",
                "license_version": "4.0",
                "license_url": "https://creativecommons.org/licenses/by/4.0/",
                "foreign_landing_url": "javascript:alert(1)",
            ]).groupImageSearchResult
        )
        #expect(mapped.licenseLabel == "CC BY 4.0")
        #expect(mapped.licenseLink == URL(string: "https://creativecommons.org/licenses/by/4.0/"))
        #expect(mapped.sourceURL == nil)
        #expect(mapped.sourceLink == nil)

        let unsafeLicense = try #require(
            try record(["url": "https://cdn.example/a.png", "license_url": "file:///etc/passwd"])
                .groupImageSearchResult
        )
        #expect(unsafeLicense.licenseLink == nil)
    }

    @Test func responseDecodesThePageCount() throws {
        let data = Data(#"{"results": [], "page_count": 7}"#.utf8)
        #expect(try JSONDecoder().decode(OpenverseImageSearchResponse.self, from: data).pageCount == 7)

        let legacy = Data(#"{"results": []}"#.utf8)
        #expect(try JSONDecoder().decode(OpenverseImageSearchResponse.self, from: legacy).pageCount == nil)
    }

    @Test func searchErrorsDescribeThemselves() throws {
        let errors: [GroupImageSearchError] = [.invalidURL, .invalidResponse, .requestFailed(statusCode: 503)]
        let descriptions = try errors.map { try #require($0.errorDescription) }
        #expect(descriptions.allSatisfy { !$0.isEmpty })
        #expect(Set(descriptions).count == errors.count)
        #expect(descriptions[2].contains("503"))
    }
}
