//
//  ProfileImagePickerTests.swift
//  whitenoise-macTests
//

import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

/// Guards the profile picker's destination, and the tile the shared web search draws. The search
/// itself, and the two-step choice it makes, are `WebImageSearchViewModelTests`.
///
/// `.serialized` and `@MainActor` because the rasterizing tests switch `NSAppearance`:
/// `performAsCurrentDrawingAppearance` off the main thread takes the test host down with it, and
/// the failure lands on whichever suite happened to be running.
@Suite(.serialized) @MainActor struct ProfileImagePickerTests {

    // MARK: - The file source no longer needs the sheet

    /// **Choose from Files** goes straight to the system open panel, so the destination that
    /// `beginProfileImageSelection()` switches on has to be set without presenting anything. The
    /// guards are the ones each entry point used to make for itself.
    @Test func preparingADestinationGuardsWithoutPresentingThePicker() async {
        let state = WorkspaceState()

        // No account yet: the settings path has nothing to upload under.
        #expect(!state.prepareProfileImageDestination(.activeAccount))
        // Not on the sign-up pane: nowhere to stage bytes.
        #expect(!state.prepareProfileImageDestination(.signUpDraft))

        state.authenticationMode = .signUp

        #expect(state.prepareProfileImageDestination(.signUpDraft))
        #expect(state.profileImagePickerDestination == .signUpDraft)
        #expect(!state.isProfileImagePickerPresented)
    }

    // MARK: - The tile is a square, and the badge is what says "this one"

    /// The prototype's tile is `Color.clear` at a 1:1 aspect ratio with the image clipped over it.
    /// The card this replaced was 1.18:1 — a landscape crop of a picture destined for a circle —
    /// and the difference is a ratio, which nothing else in the app would catch.
    @Test func theResultTileIsSquare() throws {
        let size = try #require(
            ImageRenderer(
                content: ProfileImageResultTile(result: Self.result(id: "first"), isSelected: false)
                    .frame(width: 120)
            ).nsImage?.size)

        #expect(
            abs(size.width - size.height) < 1,
            "the tile rendered \(size.width)x\(size.height) — that is not square")
    }

    /// Selection has to be visible on the pixels, in both appearances, and it has to be *absent*
    /// when nothing is selected — the negative control is the half that matters, since a badge
    /// drawn unconditionally would satisfy every positive check.
    ///
    /// The probe is the tile's bottom-trailing corner, which is where the prototype puts the
    /// badge, against a tile whose result carries no thumbnail so the ground under it is the flat
    /// `fillSecondary` placeholder in both states.
    @Test func theSelectedTileDrawsABadgeAndAnUnselectedOneDoesNot() throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let plain = try Self.badgeCornerLuminances(isSelected: false, appearance: appearance)
            let badged = try Self.badgeCornerLuminances(isSelected: true, appearance: appearance)

            #expect(
                Set(plain).count == 1,
                "the unselected tile's corner is not flat in \(appearance.rawValue) — something is drawn there")
            #expect(
                Set(badged).count > 1,
                "the selected tile's corner is flat in \(appearance.rawValue) — the badge is missing")
        }
    }

    // MARK: - Helpers

    private static let renderScale: CGFloat = 2
    private static let tileWidth: CGFloat = 120

    private static func result(id: String) -> GroupImageSearchResult {
        GroupImageSearchResult(
            id: id,
            title: "Portrait",
            imageURL: "https://example.com/\(id).png",
            thumbnailURL: nil,
            creator: "A Photographer",
            license: "cc0",
            attribution: nil,
            sourceURL: nil,
            width: 640,
            height: 640
        )
    }

    /// Luminances sampled along the bottom edge of the tile's trailing corner, where the badge is.
    ///
    /// Both halves of the appearance are set: `performAsCurrentDrawingAppearance` switches what
    /// `NSColor` dynamic providers resolve to, but a `Color(nsColor:)` inside a SwiftUI body is
    /// resolved by SwiftUI against `\.colorScheme` instead, so setting only the `NSAppearance`
    /// renders the whole palette in its light values under a dark appearance.
    private static func badgeCornerLuminances(
        isSelected: Bool,
        appearance: NSAppearance.Name
    ) throws -> [CGFloat] {
        let scheme: ColorScheme = appearance == .darkAqua ? .dark : .light
        let renderer = ImageRenderer(
            content: ProfileImageResultTile(result: result(id: "first"), isSelected: isSelected)
                .frame(width: tileWidth)
                .environment(\.colorScheme, scheme)
        )
        renderer.scale = renderScale

        var image: NSImage?
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            image = renderer.nsImage
        }

        let tiff = try #require(image?.tiffRepresentation)
        let bitmap = try #require(NSBitmapImageRep(data: tiff))

        // The badge is a 24pt disc inset 6pt from both edges, so its centre sits 18pt in from the
        // trailing and bottom edges. The scan crosses it horizontally.
        let row = bitmap.pixelsHigh - Int(18 * renderScale)
        return ((bitmap.pixelsWide - Int(30 * renderScale))..<(bitmap.pixelsWide - Int(6 * renderScale)))
            .compactMap { column in
                guard let color = bitmap.colorAt(x: column, y: row) else { return nil }
                let converted = color.usingColorSpace(.deviceRGB) ?? color
                return 0.2126 * converted.redComponent
                    + 0.7152 * converted.greenComponent
                    + 0.0722 * converted.blueComponent
            }
    }
}
