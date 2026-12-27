//
//  GroupDraftPictureTests.swift
//  whitenoise-macTests
//
//  The New group panel's picture: a failed pick's reason goes once the picture is chosen or removed.
//

import Foundation
import Testing

@testable import whitenoise_mac

@MainActor
struct GroupDraftPictureTests {
    private static func draftImage(byte: UInt8) -> GroupDraftImage {
        GroupDraftImage(
            attachment: PendingMediaAttachment(
                fileName: "avatar.jpg", mediaType: "image/jpeg", data: Data([0xFF, 0xD8, byte]), dim: "1x1"))
    }

    @Test func aFailedPickKeepsThePictureAndChoosingAnotherClearsTheError() {
        let first = Self.draftImage(byte: 0x01)
        let second = Self.draftImage(byte: 0x02)
        var picture = GroupDraftPicture()
        picture.choose(first)
        picture.reportPickError("x")
        #expect(picture.image == first)
        #expect(picture.pickError == "x")

        picture.choose(second)

        #expect(picture.image == second)
        #expect(picture.pickError == nil)
    }

    @Test func removingThePictureClearsTheError() {
        var picture = GroupDraftPicture()
        picture.choose(Self.draftImage(byte: 0x01))
        picture.reportPickError("x")

        picture.remove()

        #expect(picture == GroupDraftPicture())
    }

    @Test func clearingTheErrorKeepsThePicture() {
        let image = Self.draftImage(byte: 0x01)
        var picture = GroupDraftPicture()
        picture.choose(image)
        picture.reportPickError("x")

        picture.clearPickError()

        #expect(picture.image == image)
        #expect(picture.pickError == nil)
    }
}
