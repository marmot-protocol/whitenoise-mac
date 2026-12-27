//
//  GroupDraftPicture.swift
//  whitenoise-mac
//
//  The New group draft's picture, with why the last attempt to pick one failed.
//

import Foundation

/// The picture Create founds the group with, and the error of a file pick that failed.
///
/// The two are one value so that choosing or removing a picture always takes the error with it: a
/// reason left on screen would read as being about the picture that replaced it.
nonisolated struct GroupDraftPicture: Equatable, Sendable {
    private(set) var image: GroupDraftImage?
    private(set) var pickError: String?

    init() {}

    mutating func choose(_ image: GroupDraftImage) {
        self.image = image
        pickError = nil
    }

    mutating func remove() {
        image = nil
        pickError = nil
    }

    /// A file pick that failed. The picture chosen before it, if any, stays.
    mutating func reportPickError(_ message: String) {
        pickError = message
    }

    /// The user moved on, to Create or to another pane, without picking again.
    mutating func clearPickError() {
        pickError = nil
    }
}
