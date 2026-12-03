import Foundation

/// Searches a stock-image source for an avatar picture. `OpenverseGroupImageSearchClient` is the
/// production implementation; injecting a stub keeps the search UI testable without network access.
nonisolated protocol GroupImageSearchClient: Sendable {
    /// One page of results for `query`. Pages count from 1.
    func searchImages(query: String, page: Int) async throws -> GroupImageSearchPage
}

/// One page of a search, and whether asking for the next one can return anything.
struct GroupImageSearchPage: Equatable, Sendable {
    let results: [GroupImageSearchResult]
    /// The page these results are, counted from 1.
    let page: Int
    /// False once this is the last page the service will hand out for the query.
    let hasMorePages: Bool
}
