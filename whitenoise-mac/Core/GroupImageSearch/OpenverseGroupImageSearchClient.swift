import Foundation

struct OpenverseGroupImageSearchClient: GroupImageSearchClient, Sendable {
    private let endpoint = URL(string: "https://api.openverse.org/v1/images/")!

    /// Openverse caps anonymous (unauthenticated) requests at page_size 20 and rejects anything
    /// larger with HTTP 401, so stay at the anonymous ceiling.
    static let pageSize = 20

    /// The deepest page this client asks for. Anonymous requests may only page so far into a
    /// result set, and a request past that is refused rather than answered empty, so the picker
    /// stops offering more at 240 results instead of ending every long scroll on an error.
    static let maximumPage = 12

    func searchImages(query: String, page: Int) async throws -> GroupImageSearchPage {
        let page = max(1, page)
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "page_size", value: String(Self.pageSize)),
            URLQueryItem(name: "mature", value: "false"),
        ]

        guard let url = components?.url else { throw GroupImageSearchError.invalidURL }

        var request = URLRequest(url: url)
        request.setValue("WhiteNoiseMac/1.0", forHTTPHeaderField: "User-Agent")

        // On the route MDK uses: through the proxy, or refused, never direct under one.
        let session = try HostNetworkRoute.session(for: url)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw GroupImageSearchError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw GroupImageSearchError.requestFailed(statusCode: httpResponse.statusCode)
        }

        let decoded = try JSONDecoder().decode(OpenverseImageSearchResponse.self, from: data)
        return GroupImageSearchPage(
            results: decoded.results.compactMap(\.groupImageSearchResult),
            page: page,
            hasMorePages: page < min(decoded.pageCount ?? page, Self.maximumPage)
        )
    }
}
