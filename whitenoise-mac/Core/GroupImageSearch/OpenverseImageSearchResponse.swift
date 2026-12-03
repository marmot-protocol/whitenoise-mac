import Foundation

struct OpenverseImageSearchResponse: Decodable {
    let results: [OpenverseImageRecord]
    /// How many pages the query has. Absent from older responses, which then read as one page.
    let pageCount: Int?

    enum CodingKeys: String, CodingKey {
        case results
        case pageCount = "page_count"
    }
}
