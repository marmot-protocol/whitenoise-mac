//
//  TypographyTests.swift
//  whitenoise-macTests
//

import SwiftUI
import Testing

@testable import whitenoise_mac

/// Guards what fails *silently* in the type ramp: every rung staying on the Flutter client's
/// ladder, and in the weight it is named for.

private let flutterLadder: [CGFloat] = [10, 12, 14, 16, 18, 20, 24, 28, 32, 36, 48, 60, 72, 96]

/// Every named rung, so a token added off the ladder fails here.
private let allTokens: [WNTextStyle] = [
    .medium10, .semiBold10, .bold10, .medium12, .semiBold12, .bold12,
    .medium14, .semiBold14, .bold14, .medium16, .semiBold16, .bold16,
    .medium18, .semiBold18, .bold18, .medium20, .semiBold20, .bold20,
    .medium24, .semiBold24, .bold24, .medium28, .semiBold28, .bold28,
    .medium32, .semiBold32, .bold32, .medium36, .semiBold36, .bold36,
    .medium48, .semiBold48, .bold48, .medium60, .semiBold60, .bold60,
    .medium72, .semiBold72, .bold72, .medium96, .semiBold96, .bold96,
]

@Suite struct TypographyTests {
    // MARK: - The ramp matches the Flutter ladder

    @Test func theLadderIsTheFlutterLadder() {
        #expect(WNTextStyle.ladder == flutterLadder)
    }

    @Test func everyTokenSitsOnTheLadder() {
        let ladder = Set(flutterLadder)

        for token in allTokens {
            #expect(ladder.contains(token.size), "\(token.size)pt is not a rung of the ladder")
        }
    }

    @Test func tokensNameTheirOwnWeightAndSize() {
        #expect(WNTextStyle.medium14.weight == .medium)
        #expect(WNTextStyle.semiBold14.weight == .semiBold)
        #expect(WNTextStyle.bold14.weight == .bold)
        #expect(WNTextStyle.bold14.size == 14)
        #expect(WNTextStyle.medium10.size == 10)
        #expect(WNTextStyle.semiBold96.size == 96)
    }

    /// The escape hatch honours the size it is handed — it is there for text scaled at runtime,
    /// like an avatar monogram sized to its circle.
    @Test func customHonoursARuntimeSize() {
        let style = WNTextStyle.custom(size: 37.4, weight: .bold)

        #expect(style.size == 37.4)
        #expect(style.weight == .bold)
    }

    /// Medium, the body weight, is set one step lighter than the Flutter rung it is named for.
    @Test func eachRungKeepsItsWeight() {
        #expect(WNFontWeight.medium.swiftUI == .regular)
        #expect(WNFontWeight.semiBold.swiftUI == .semibold)
        #expect(WNFontWeight.bold.swiftUI == .bold)
    }

    // MARK: - Messages

    /// A message reads body first (#1039, F04): Markdown heading levels step down distinctly and
    /// quoted sender labels stay visually distinct from quoted body text.
    @Test func messageTypographyDistinguishesHeadingsAndQuoteRoles() {
        #expect(MessageTypography.quoteSender != MessageTypography.quoteBody)
        #expect(MessageTypography.body != MessageTypography.footer)
        #expect(MarkdownHeadingStyle.font(for: 1) != MarkdownHeadingStyle.font(for: 2))
        #expect(MarkdownHeadingStyle.font(for: 2) != MarkdownHeadingStyle.font(for: 3))
    }
}
