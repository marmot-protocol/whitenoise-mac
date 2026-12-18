import Foundation

@testable import whitenoise_mac

extension SidebarGlobalSearchViewModel {
    /// A model whose search answers every query with one page and no older one, for tests about
    /// the section's state rather than paging.
    convenience init(
        debounce: Duration = .zero,
        resultsRunner:
            @escaping @MainActor (
                _ query: String,
                _ checkCancellation: @escaping @Sendable () throws -> Void
            ) async throws -> [GlobalMessageSearchResult]
    ) {
        self.init(debounce: debounce) { query, _, checkCancellation in
            GlobalMessageSearchPage(results: try await resultsRunner(query, checkCancellation))
        }
    }
}
