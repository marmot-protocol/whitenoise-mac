import Foundation
import MarmotKit
import Testing

@testable import whitenoise_mac

/// Browsing sticker packs or emoji sets: searching what the relays have, and opening one by its
/// link. A pack is a string here, because what it holds is no business of the browser.
@MainActor
struct PackBrowserModelTests {
    /// The relays and the store behind the browser.
    private final class Packs {
        var syncError: (any Error)?
        var lookupError: (any Error)?
        /// Holds a sync, a search or a lookup until its gate is released.
        var gates: [String: AsyncFfiGate] = [:]
        private(set) var lookedUp: [String] = []

        func gate(_ name: String) -> AsyncFfiGate {
            let gate = AsyncFfiGate()
            gate.isEnabled = true
            gates[name] = gate
            return gate
        }

        var source: PackBrowserModel<String>.Source {
            .init(
                sync: { search in
                    await self.gates["sync \(search)"]?.passIfArmed()
                    if search != "cats", let error = self.syncError { throw error }
                },
                discover: { search in
                    await self.gates[search]?.passIfArmed()
                    return ["pack for “\(search)”"]
                },
                lookUp: { link in
                    self.lookedUp.append(link)
                    await self.gates[link]?.passIfArmed()
                    if let error = self.lookupError { throw error }
                    return "pack at \(link)"
                }
            )
        }
    }

    private static let offline = MarmotKitError.StickerNetwork(details: "offline")

    /// Clearing the field starts the next search while the last one still unwinds. The page must not
    /// say there are no packs in between.
    @Test func aReplacedSearchLeavesTheSpinnerToItsSuccessor() async {
        let packs = Packs()
        let (first, second) = (packs.gate("cats"), packs.gate(""))
        defer { [first, second].forEach { $0.release() } }
        let model = PackBrowserModel(source: packs.source)

        model.search = "cats"
        let replaced = Task { await model.discover() }
        #expect(await waitFor { first.didReach })
        replaced.cancel()
        model.search = ""
        let current = Task { await model.discover() }
        #expect(await waitFor { second.didReach })
        first.release()
        await replaced.value

        #expect(model.isLoading)
        #expect(model.discovered.isEmpty)

        second.release()
        await current.value
        #expect(!model.isLoading)
        #expect(model.discovered == ["pack for “”"])
    }

    /// The first sync gets through after the search that replaced it was told the relays can't be
    /// reached. Try Again must stay.
    @Test func aReplacedSearchDoesNotHideItsSuccessorsFailure() async {
        let packs = Packs()
        packs.syncError = Self.offline
        let first = packs.gate("sync cats")
        defer { first.release() }
        let model = PackBrowserModel(source: packs.source)

        model.search = "cats"
        let replaced = Task { await model.discover() }
        #expect(await waitFor { first.didReach })
        replaced.cancel()
        model.search = ""
        await model.discover()
        #expect(model.syncError != nil)

        first.release()
        await replaced.value
        #expect(model.syncError == UserFacingError.message(for: Self.offline))
        #expect(model.discovered == ["pack for “”"])
    }

    @Test func aFailedRefreshStillListsStoredPacksAndTryAgainRunsTheSearchOnceMore() async {
        let packs = Packs()
        packs.syncError = Self.offline
        let model = PackBrowserModel(source: packs.source)

        await model.discover()
        #expect(model.syncError == UserFacingError.message(for: Self.offline))
        #expect(model.discovered == ["pack for “”"])

        packs.syncError = nil
        let failed = model.discovery
        model.retry()
        #expect(model.discovery != failed)
        await model.discover()
        #expect(model.syncError == nil)
    }

    @Test func aPastedLinkOpensItsPackAndLeavesTheField() async {
        let packs = Packs()
        let model = PackBrowserModel(source: packs.source)
        model.link = "  naddr1abc \n"
        #expect(model.canOpenLink)

        model.openLink()
        #expect(!model.canOpenLink, "a second press while the first runs")
        var opened: [String] = []
        await model.finishLookup { opened.append($0) }

        #expect(packs.lookedUp == ["naddr1abc"])
        #expect(opened == ["pack at naddr1abc"])
        #expect(model.link.isEmpty)
        #expect(model.lookup == nil)
    }

    @Test func aLinkThatCannotBeOpenedStaysInTheFieldWithTheReason() async {
        let packs = Packs()
        packs.lookupError = Self.offline
        let model = PackBrowserModel(source: packs.source)
        model.link = "naddr1abc"

        model.openLink()
        await model.finishLookup { _ in Issue.record("nothing was found") }

        #expect(model.errorMessage == UserFacingError.message(for: Self.offline))
        #expect(model.link == "naddr1abc")
        #expect(model.canOpenLink)
    }

    /// Back, or opening another pack, while a link is still being looked up.
    @Test func aLookupNobodyWaitsForOpensNothing() async {
        let packs = Packs()
        let gate = packs.gate("naddr1abc")
        defer { gate.release() }
        let model = PackBrowserModel(source: packs.source)
        model.link = "naddr1abc"

        model.openLink()
        let running = Task { await model.finishLookup { _ in Issue.record("the page was left") } }
        #expect(await waitFor { gate.didReach })
        model.cancelLookup()
        gate.release()
        await running.value

        #expect(model.link == "naddr1abc")
        #expect(model.errorMessage == nil)
    }

    @Test(arguments: ["", "   ", String(repeating: "x", count: 2_049)])
    func nothingIsLookedUpForAnEmptyOrOversizedLink(_ link: String) {
        let model = PackBrowserModel(source: Packs().source)
        model.link = link

        model.openLink()

        #expect(!model.canOpenLink)
        #expect(model.lookup == nil)
    }
}
