//
//  ExternalLinkConfirmationTests.swift
//  whitenoise-macTests
//
//  A masked or look-alike link names its real destination before it opens (#1315).
//

import AppKit
import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

@MainActor
struct ExternalLinkConfirmationTests {
    private func maskedLinkURL(dest: String, label: String, host: MarkdownLinkDisplayHostFfi) throws -> URL {
        let attributed = MarkdownDisplayInlineBuilder.attributedString(
            from: [
                .link(
                    dest: dest,
                    title: nil,
                    children: [.text(content: label)],
                    classification: .web,
                    verdict: .external(url: dest, displayHost: host, confirmationReasons: [.labelNotUrl])
                )
            ],
            remainingDepth: 32
        )
        return try #require(attributed.runs.compactMap(\.link).first)
    }

    @Test func aMaskedLinkAsksAndNamesItsRealHostBeforeOpening() throws {
        let runtime = FakeMarmotRuntime(accounts: [])
        let workspace = WorkspaceState(clientFactory: { runtime })
        let controller = ExternalLinkConfirmationController(pasteboard: NSPasteboard(name: .init(UUID().uuidString)))
        let dest = "https://g00gle-login-\(UUID().uuidString.lowercased()).example/signin"
        let host = try #require(URL(string: dest)?.host)
        let url = try maskedLinkURL(
            dest: dest, label: "accounts.google.com", host: MarkdownLinkDisplayHostFfi(ascii: host, unicode: host))

        let result = workspace.handleMessageLinkOpen(url, confirmationController: controller)

        #expect(String(describing: result).contains("handled"))
        let pending = try #require(controller.pending)
        #expect(pending.message.contains(String(format: L10n.string("Destination: %@"), host)))
        #expect(pending.message.contains(dest))
        #expect(pending.message.contains(L10n.string("The link text doesn’t match the destination address.")))
    }

    @Test func copyLinkCopiesTheDestinationWithoutOpeningIt() throws {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        let controller = ExternalLinkConfirmationController(pasteboard: pasteboard)
        let url = try #require(URL(string: "https://xn--pple-43d.com/login"))
        controller.pending = PendingExternalLinkConfirmation(
            url: url,
            displayHost: MarkdownLinkDisplayHostFfi(ascii: "xn--pple-43d.com", unicode: "аpple.com"),
            confirmationReasons: [.internationalizedHost]
        )

        controller.copyLink()

        #expect(controller.pending == nil)
        #expect(pasteboard.string(forType: .string) == "https://xn--pple-43d.com/login")
    }

    @Test func copyLinkWithNothingPendingLeavesThePasteboardAlone() {
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("unchanged", forType: .string)
        let controller = ExternalLinkConfirmationController(pasteboard: pasteboard)

        controller.copyLink()

        #expect(pasteboard.string(forType: .string) == "unchanged")
    }

    @Test func aLookAlikeHostIsShownInBothFormsAndFlagged() throws {
        let url = try #require(URL(string: "https://xn--pple-43d.com/login"))
        let confirmation = PendingExternalLinkConfirmation(
            url: url,
            displayHost: MarkdownLinkDisplayHostFfi(ascii: "xn--pple-43d.com", unicode: "аpple.com"),
            confirmationReasons: [.internationalizedHost]
        )

        #expect(confirmation.formattedHost == "аpple.com (xn--pple-43d.com)")
        #expect(
            confirmation.message.contains(
                L10n.string("The domain uses internationalized characters that can look like another site.")))
    }

    @Test func aPaddedAddressKeepsItsWholeHostInTheConfirmation() throws {
        let host =
            "bank.example." + String(repeating: "a", count: 60) + "." + String(repeating: "b", count: 60) + "."
            + String(repeating: "c", count: 30) + ".evil.example"
        let url = try #require(URL(string: "https://\(host)/" + String(repeating: "x", count: 400)))
        let confirmation = PendingExternalLinkConfirmation(
            url: url,
            displayHost: MarkdownLinkDisplayHostFfi(ascii: host, unicode: host),
            confirmationReasons: [.labelNotUrl]
        )

        let addressLine = try #require(confirmation.message.split(separator: "\n").dropFirst().first)

        #expect(addressLine.hasPrefix("https://\(host)/"))
        #expect(addressLine.contains("…"))
        #expect(addressLine == ExternalLinkAddress.displayString(for: url))
    }
}
