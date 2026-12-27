//
//  IsolatedSharedMediaCaches.swift
//  whitenoise-macTests
//
//  Scopes the process-wide media and link-preview caches to one test's task tree so parallel
//  suites that clear caches on sign-out, account removal, or Settings cache clears cannot race
//  with tests asserting pre-wipe population and post-wipe eviction.
//

import Foundation

@testable import whitenoise_mac

/// Runs `operation` with fresh task-local `RemoteImageLoader`, `ProfileImageLoader`,
/// `GiphyPlaybackCache`, and `LinkPreviewLoader` instances so neither concurrent suites nor the
/// test itself can observe or clobber another suite's global media cache state.
@MainActor
func withIsolatedSharedMediaCaches<T>(
    operation: @MainActor () async throws -> T
) async throws -> T {
    let remote = RemoteImageLoader()
    let profiles = ProfileImageLoader(decoder: remote)
    let giphy = GiphyPlaybackCache()
    let linkPreviews = LinkPreviewLoader()
    return try await RemoteImageLoader.$shared.withValue(remote) {
        try await ProfileImageLoader.$shared.withValue(profiles) {
            try await GiphyPlaybackCache.$shared.withValue(giphy) {
                try await LinkPreviewLoader.$shared.withValue(linkPreviews) {
                    try await operation()
                }
            }
        }
    }
}
