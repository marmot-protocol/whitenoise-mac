import AppKit
import SwiftUI
import Testing

@testable import whitenoise_mac

@MainActor
struct DebugScreensBrowseTests {
    private func browser() -> DebugBrowser {
        let key = DebugScreen("key", "A made-up key.", DebugScenario()).council("entry-preview")
        let signIn = DebugSection(
            "Sign In",
            [
                DebugScreen("wrong key", "", DebugScenario()),
                DebugScreen("signing in", "", DebugScenario()),
                DebugScreen("empty", "", DebugScenario()),
                key,
                DebugScreen("visible", "", DebugScenario()),
            ])
        let setup = DebugSection("Setup", [DebugScreen("first", "", DebugScenario())])
        let extra = DebugSection("New Screen", [DebugScreen("first", "Elsewhere", DebugScenario())])
        return DebugBrowser(parts: [
            DebugPart(title: "Onboarding", sections: [signIn, setup]),
            DebugPart(title: "Other", sections: [extra]),
        ])
    }

    @Test func panelControlsFitAtTheMinimumWidth() {
        let browser = DebugBrowser()
        browser.reveal("Sign In: wrong key")
        browser.rows = ["Sign In: wrong key": DebugBrowserStatus(status: "ready", light: true, dark: true)]
        browser.reviews = [.ready]
        browser.changed = ["Sign In: wrong key"]
        browser.changedOnly = true
        let available = CGSize(width: 340, height: 235)
        let host = NSHostingController(rootView: DebugBrowserView(browser: browser, appearance: .constant(.system)))
        let size = host.sizeThatFits(in: available)
        #expect(size.width <= available.width)
        #expect(size.height <= available.height)
        let build = DebugBuild(
            id: "sample", branch: "sign-in-with-a-very-long-branch-name", inputs: [:],
            builtAt: 1, app: "", areas: [], screens: [], shared: false)
        let header = DebugVersionHeader(
            versions: DebugVersions(current: build), state: browser.active,
            appearance: .system, locked: false)
        let width = NSHostingController(rootView: header.padding(.horizontal, 12)).sizeThatFits(in: available).width
        #expect(width <= available.width)
    }

    @Test func browsingTheFullCatalogKeepsEveryStateExactlyOnce() throws {
        let browser = DebugBrowser()
        let names = DebugParts.all.flatMap(\.sections).flatMap(\.screens).map(\.name)
        #expect(browser.ordered.sorted() == names.sorted())
        for (earlier, later) in [
            ("Broken Chat: upgrade dismissed", "Broken Chat: needs to be rejoined"),
            ("Ending a Group: sending request", "Ending a Group: your devices"),
            ("Group Ending Status: ended", "Group Ending Status: accepted"),
            ("Approve a Device: linking", "Approve a Device: two requests at once"),
            (
                "Unlink and Sign Out: deleting a profile with other devices",
                "Unlink and Sign Out: signed out, chats handed over"
            ),
            ("Group Member List: empty roster", "Group Member List: changing a role"),
            ("White Noise Locked: unlocking", "White Noise Locked: canceled"),
            ("Chat Recovery: rejoining again", "Chat Recovery: rejoining, chat still settling"),
            ("Edit Group: saving changes", "Edit Group: picture saved"),
            ("Edit Group: saving changes", "Edit Group: name saved"),
            ("Message Dictation: downloading", "Message Dictation: microphone access"),
            ("Private Key Backup: with a password", "Private Key Backup: without a password"),
            ("Older Sidebar Results: loading more", "Older Sidebar Results: try again"),
            ("Photos in Chat: loading", "Photos in Chat: damaged picture"),
            ("Shared Media Viewer: saving", "Shared Media Viewer: damaged picture"),
            ("GIF Search: searching", "GIF Search: too many words"),
            ("Translating Messages: translating", "Translating Messages: unsupported language"),
        ] {
            let first = try #require(browser.ordered.firstIndex(of: earlier))
            let second = try #require(browser.ordered.firstIndex(of: later))
            #expect(first < second, "\(earlier) should appear before \(later)")
        }
        let diagnostic = try #require(names.first { $0.hasPrefix("Diagnostic Log Settings: ") })
        browser.reveal(diagnostic)
        #expect(browser.selectedAreas.isEmpty)
        #expect(
            browser.groups.first { $0.title == "Privacy & Security" }?.children.contains {
                $0.title == "Diagnostic Log Settings"
            } == true)
    }

    @Test func fixedOrderAndProgressSurviveFoldingAndBranchChanges() throws {
        let browser = browser()
        let original = ["key", "visible", "empty", "signing in", "wrong key"].map { "Sign In: \($0)" }
        #expect(browser.groups.first?.shown == original)
        browser.rows = [
            original[0]: DebugBrowserStatus(status: "settled"),
            original[1]: DebugBrowserStatus(status: "settled", detail: "Settled in example"),
        ]
        let group = try #require(browser.groups.first)
        #expect(group.progress == "1 of 5")
        #expect(group.children.last?.title == "Settled")
        #expect(group.children.last?.children.first?.title == original[0])
        #expect(group.children.first?.all == original)
        #expect(group.shown == Array(original.dropFirst()) + [original[0]])
        browser.rows = Dictionary(uniqueKeysWithValues: original.map { ($0, DebugBrowserStatus(status: "settled")) })
        #expect(browser.groups.filter { $0.id == .group("Onboarding", "Profiles") }.first?.all == original)
        #expect(browser.groups.first?.id == .group("Onboarding", "Profile Setup"))
        browser.rows = [:]
        #expect(browser.groups.first?.shown == original)
    }

    @Test func searchingAcrossAreasAndFilteringPreservesFullMenuMembership() throws {
        let browser = browser()
        browser.search = "elsewhere"
        #expect(browser.ordered == ["New Screen: first"])
        browser.search = "profiles entry-preview made-up"
        let screen = try #require(browser.groups.first?.children.first)
        #expect(screen.shown == ["Sign In: key"])
        #expect(screen.all.count == 5)
        browser.search = ""
        browser.changed = ["Sign In: key", "Sign In: visible"]
        browser.changedOnly = true
        browser.reviews = [.ready]
        browser.rows = [
            "Sign In: key": DebugBrowserStatus(status: "ready"),
            "Sign In: visible": DebugBrowserStatus(status: "ready", detail: "Ready in example"),
            "Setup: first": DebugBrowserStatus(status: "ready"),
        ]
        #expect(browser.ordered == ["Sign In: key"])
        browser.changed = nil
        #expect(browser.ordered == ["Sign In: key", "Setup: first"])
    }

    @Test func screenMenuRequiresAnExplicitChoiceToChangeHiddenStates() throws {
        let browser = browser()
        browser.search = "entry-preview"
        let outline = DebugStateOutline(frame: NSRect(x: 0, y: 0, width: 340, height: 160))
        outline.configure()
        outline.update(browser)
        var calls: [([String], String, Bool)] = []
        browser.onStatus = { calls.append(($0, $1, $2)) }
        let screen = try #require(browser.groups.first?.children.first)
        let menu = try #require(outline.statusMenu(for: screen))
        let actions = menu.items.compactMap(\.submenu)
        try #require(actions.count == 2)
        for submenu in actions {
            let settled = submenu.indexOfItem(withTitle: "Settled")
            try #require(settled >= 0)
            submenu.performActionForItem(at: settled)
        }
        try #require(calls.count == 2)
        #expect(calls[0].0 == ["Sign In: key"])
        #expect(calls[0].1 == "settled")
        #expect(!calls[0].2)
        #expect(calls[1].0.count == 5)
        #expect(calls[1].2)
    }

    @Test func selectionFollowsVisibleRangesAndKeepsLastClickedPreview() {
        let browser = browser()
        let visible = ["Sign In: key", "Sign In: empty", "Setup: first"]
        var previews: [String] = []
        browser.onSelect = { previews.append($0) }
        browser.reveal(visible[0])
        browser.click(visible[2], visible: visible, shift: true, command: false)
        #expect(browser.selected == Set(visible))
        browser.click(visible[1], visible: visible, shift: false, command: true)
        #expect(browser.selected == [visible[0], visible[2]])
        #expect(browser.active == visible[1])
        #expect(previews == [visible[2], visible[1]])
        browser.search = "setup"
        #expect(browser.selected == [visible[2]])
    }

    @Test(arguments: [true, false])
    func navigationContinuesFromTheOldPositionWhenRowsDisappear(fromSearch: Bool) {
        let browser = browser()
        if fromSearch { browser.search = "visible" }
        browser.reveal("Sign In: visible")
        browser.search = ""
        browser.rows["Sign In: visible"] = DebugBrowserStatus(status: "settled")
        browser.move(1)
        #expect(browser.active == "Sign In: empty")
        browser.reviews = [.unreviewed, .needsWork, .ready]
        browser.rows["Sign In: empty"] = DebugBrowserStatus(status: "settled")
        browser.move(-1)
        #expect(browser.active == "Sign In: key")
        browser.reveal("Setup: first")
        browser.move(1)
        #expect(browser.active == "New Screen: first")
    }

    @Test func settlingTheOnlySearchResultBeforeClearingSearchKeepsItsNeighbors() {
        let browser = browser()
        browser.search = "visible"
        browser.reveal("Sign In: visible")
        browser.rows["Sign In: visible"] = DebugBrowserStatus(status: "settled")
        browser.search = ""
        browser.move(1)
        #expect(browser.active == "Sign In: empty")
    }

    @Test func removedNamesStayReachableAndNeverDuplicateCurrentStates() {
        let browser = browser()
        browser.orphanNames = ["Old: first", "Old: first", "Sign In: key"]
        browser.reveal("Old: first")
        #expect(browser.groups.last?.shown == ["Old: first"])
        #expect(browser.ordered.filter { $0 == "Sign In: key" }.count == 1)
    }

    @Test func foldingARowAboveTheViewportPreservesTheFirstVisibleState() throws {
        let states = (0..<40).map { DebugScreen("row \($0)", "", DebugScenario()) }
        let section = DebugSection("Rows", states)
        let browser = DebugBrowser(parts: [DebugPart(title: "Sample", sections: [section])])
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 160))
        let outline = DebugStateOutline(frame: scroll.contentView.bounds)
        outline.configure()
        scroll.documentView = outline
        browser.reveal("Rows: row 20")
        outline.update(browser)
        outline.scroll(NSPoint(x: 0, y: outline.rect(ofRow: 16).minY + 3))
        func topState() throws -> String? {
            let row = outline.rows(in: outline.visibleRect)
            try #require(row.length > 0)
            return (outline.item(atRow: row.location) as? DebugBrowserNode)?.name
        }
        let anchor = try #require(try topState())
        browser.rows["Rows: row 1"] = DebugBrowserStatus(status: "settled")
        outline.update(browser)
        let after = try topState()
        #expect(after == anchor)
        #expect(browser.active == "Rows: row 20")
    }

    @Test func differentFixesAreReadyOnlyInAVersionWithBothCommits() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DebugNoteStore(root: folder)
        let name = "Sign In: wrong key"
        let base = DebugNoteVersion(branch: "develop", inputs: ["develop": "base"])
        let layout = DebugNoteVersion(branch: "layout", inputs: ["layout": "first"])
        let copy = DebugNoteVersion(branch: "copy", inputs: ["copy": "second"])
        for fix in [layout, copy] {
            let comment = try store.publish(
                DebugNoteDraft(
                    names: [name], captured: name, version: base, window: "Main", theme: "light",
                    mark: nil, picture: Data([1]), text: "Check the spacing"))
            try store.ready(id: comment.id, revision: comment.revision, version: fix)
        }
        let notes = try store.load()
        #expect(notes.fixCommits == ["first", "second"])
        #expect(notes.browserRows(current: copy, included: ["first"])[name]?.hasComments == true)
        #expect(notes.browserRows(current: copy, included: [])[name]?.detail == "Missing fix from layout")
        #expect(notes.browserRows(current: base, included: ["first", "second"])[name]?.ready == true)
        let clear = try store.setStatus(nil, names: [name], version: base, expected: notes)
        let cleared = try store.load()
        #expect(cleared.browserRows(current: copy, included: [])[name]?.detail == "Missing fix from layout")
        try store.undo(clear)
        _ = try store.setStatus(.settled, names: [name], version: layout, expected: notes)
        let settled = try store.load()
        #expect(settled.browserRows(current: base, included: [])[name]?.detail == "Settled in layout")
        #expect(settled.browserRows(current: base, included: ["first"])[name]?.settled == true)
        let fromCurrent = DebugNotes(states: [name: DebugNoteState(status: .settled, version: base)])
        let older = DebugNoteVersion(branch: "copy", inputs: ["develop": "old", "copy": "second"])
        #expect(fromCurrent.fixCommits == ["base"])
        #expect(fromCurrent.browserRows(current: older, included: [])[name]?.settled == false)
        #expect(fromCurrent.browserRows(current: older, included: ["base"])[name]?.settled == true)
        let newer = DebugNoteVersion(branch: "copy", inputs: ["develop": "new", "copy": "second"])
        let anotherBase = DebugNotes(states: [name: DebugNoteState(status: .settled, version: newer)])
        #expect(anotherBase.browserRows(current: older, included: [])[name]?.detail == "Settled in copy")
    }

    @Test(arguments: [true, false])
    func aSingleUndoRestoresTheWholeSelectionAndKeepsThemeVisits(filtered: Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let build = DebugBuild(
            id: "sample", branch: "develop", inputs: ["develop": "base"], builtAt: 0, app: "",
            areas: [], screens: [], shared: false)
        let board = DebugReviewBoard(root: folder, build: build)
        let window = NSPanel(
            contentRect: .zero, styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        board.picker = window
        let manager = try #require(window.undoManager)
        let names = ["Sign In: wrong key", "Sign In: signing in"]
        if filtered { board.browser.reviews = [.unreviewed, .needsWork, .ready] }
        board.browser.reveal(names[0])
        board.browser.onStatus(names, "settled", false)
        board.seen(names[0], theme: "dark")
        #expect(names.allSatisfy { board.browser.rows[$0]?.settled == true })
        manager.undo()
        #expect(board.browser.selected == [names[0]])
        #expect(names.allSatisfy { board.browser.rows[$0]?.settled != true })
        #expect(board.browser.rows[names[0]]?.dark == true)
        manager.redo()
        #expect(names.allSatisfy { board.browser.rows[$0]?.settled == true })
    }

    @Test func aDesignerReplyStaysWithItsThreadAndPreservesReviewDecisions() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let build = DebugBuild(
            id: "sample", branch: "develop", inputs: ["develop": "base"], builtAt: 0, app: "",
            areas: [], screens: [], shared: false)
        let board = DebugReviewBoard(root: folder, build: build)
        let store = try #require(board.store)
        let version = try #require(board.version)
        let names = ["Sign In: wrong key", "Sign In: signing in"]
        let note = try store.publish(
            DebugNoteDraft(
                names: names, captured: names[0], version: version, window: "Main", theme: "light",
                mark: nil, picture: Data([1]), text: "Move the field."))
        board.refresh()
        board.replyDrafts[note.id] = .init(text: "Keep it where it is.")
        let missing = UUID()
        board.replyDrafts[missing] = .init(text: "Another reply")
        board.saveReply(to: missing)
        #expect(board.replyDrafts[missing]?.text == "Another reply")
        #expect(board.replyDrafts[missing]?.error != nil)
        #expect(board.issue == nil)
        try store.ready(id: note.id, revision: note.revision, version: version, names: [names[0]])
        board.saveReply(to: note.id)
        #expect(board.replyDrafts[note.id] == nil)
        let saved = try #require(board.notes.comments.first)
        #expect(saved.replies.map(\.text) == ["Designer · Keep it where it is."])
        #expect(saved.targets[names[0]]?.status == .ready)
        #expect(saved.targets[names[1]]?.status == .open)
        #expect(try store.load().comments == [saved])

        board.replyDrafts[missing] = nil
        board.replyDrafts[note.id] = .init(text: "Keep the same spacing too.")
        let undo = try store.apply(.remove(saved, nil))
        board.refresh()
        #expect(board.detachedReplies == [note.id])
        _ = try store.apply(undo)
        board.refresh()
        #expect(board.detachedReplies.isEmpty)
        #expect(board.replyDrafts[note.id]?.text == "Keep the same spacing too.")
    }

    @Test func realOnboardingFailuresFollowTheBusyStates() throws {
        let order = DebugBrowser(parts: [DebugOnboarding.part]).ordered
        for (busy, failures) in [
            ("Launch: starting", ["Launch: Keychain locked", "Launch: no storage left"]),
            (
                "Remote Signer: finishing sign-in",
                [
                    "Remote Signer: link refused", "Remote Signer: this Mac was removed",
                    "Remote Signer: private key, not a link",
                ]
            ),
            ("Create Profile: finishing setup", ["Create Profile: created, but not finished"]),
            ("Setup: opening chats", ["Setup: relays need fixing", "Setup: secure messaging needs fixing"]),
            ("Setup Profile: saving", ["Setup Profile: unreadable photo", "Setup Profile: service too slow"]),
            ("Setup Secure Messaging: preparing", ["Setup Secure Messaging: signer declined"]),
        ] {
            let position = try #require(order.firstIndex(of: busy))
            for name in failures {
                let failure = try #require(order.firstIndex(of: name))
                #expect(position < failure, "\(name) belongs after \(busy)")
            }
        }
    }

    @Test func nextAndPreviousSkipFoldedWorkAcrossScreens() {
        let browser = browser()
        browser.rows["Sign In: key"] = DebugBrowserStatus(status: "settled")
        browser.reveal("Sign In: wrong key")
        browser.move(1)
        #expect(browser.active == "Setup: first")
        browser.move(-1)
        #expect(browser.active == "Sign In: wrong key")
    }

    @Test(arguments: [true, false])
    func movingToOrFromSettledDropsOnlyMovedRowsAndKeepsThePreview(settling: Bool) {
        let browser = browser()
        let first = "Sign In: key"
        let last = "Setup: first"
        let settled = DebugBrowserStatus(status: "settled")
        if !settling { browser.rows[last] = settled }
        browser.click(first, visible: browser.ordered, shift: false, command: false)
        browser.click(last, visible: browser.ordered, shift: false, command: true)
        #expect(browser.selected == [first, last])
        browser.rows[last] = settling ? settled : nil
        #expect(browser.selected == [first])
        #expect(browser.active == last)
    }

    @Test func clearingSearchRevealsEveryTargetOfASelectionAcrossScreens() throws {
        let browser = DebugBrowser()
        let outline = DebugStateOutline(frame: NSRect(x: 0, y: 0, width: 340, height: 300))
        outline.configure()
        outline.update(browser)
        browser.search = "empty"
        outline.update(browser)
        let names = ["Sign In: empty", "Remote Signer: empty"]
        for name in names {
            try #require(browser.ordered.contains(name))
            browser.click(name, visible: browser.ordered, shift: false, command: true)
            outline.update(browser)
        }
        browser.search = ""
        outline.update(browser)
        #expect(browser.active == names.last)
        #expect(browser.selected == Set(names))
        #expect(outline.selectedRowIndexes.count == 2)
        let leaf = try #require(outline.item(atRow: outline.selectedRow) as? DebugBrowserNode)
        var targets = Set<String>()
        browser.onStatus = { names, _, _ in targets = Set(names) }
        let menu = try #require(outline.statusMenu(for: leaf))
        let index = menu.indexOfItem(withTitle: "Needs Work")
        try #require(index >= 0)
        menu.performActionForItem(at: index)
        #expect(targets == browser.selected)
    }

    @Test func clearingSearchRevealsTheLastChosenRowWithoutOpeningItAgain() {
        let browser = browser()
        let outline = DebugStateOutline(frame: NSRect(x: 0, y: 0, width: 340, height: 160))
        outline.configure()
        browser.search = "entry-preview"
        outline.update(browser)
        var previews: [String] = []
        browser.onSelect = { previews.append($0) }
        browser.click("Sign In: key", visible: browser.ordered, shift: false, command: false)
        outline.update(browser)
        browser.search = "Elsewhere"
        outline.update(browser)
        browser.search = ""
        outline.update(browser)
        #expect(outline.selectedRow >= 0)
        browser.search = "temporarily no matches"
        outline.update(browser)
        #expect(outline.selectedRow == -1)
        browser.search = ""
        outline.update(browser)
        #expect(previews == ["Sign In: key"])
        #expect(outline.selectedRow >= 0)
        if outline.selectedRow >= 0 {
            #expect((outline.item(atRow: outline.selectedRow) as? DebugBrowserNode)?.name == "Sign In: key")
        }
        browser.click("Sign In: empty", visible: browser.ordered, shift: true, command: false)
        #expect(browser.selected == ["Sign In: key", "Sign In: visible", "Sign In: empty"])
    }

    @Test func sharedCommentsCountOncePerVisibleGroupAndScreen() throws {
        let browser = browser()
        let shared = UUID()
        browser.rows = [
            "Sign In: key": DebugBrowserStatus(threads: [shared: .ready, UUID(): .closed]),
            "Sign In: visible": DebugBrowserStatus(threads: [shared: .open]),
        ]
        let group = try #require(browser.groups.first)
        let screen = try #require(group.children.first)
        #expect(browser.commentCounts(for: group) == [.open: 1, .closed: 1])
        #expect(browser.commentCounts(for: screen) == [.open: 1, .closed: 1])
        browser.search = "entry-preview"
        let filtered = try #require(browser.groups.first)
        #expect(browser.commentCounts(for: filtered) == [.ready: 1, .closed: 1])
    }

    @Test func areaStatusAndCommentFiltersCombineWithoutLosingHiddenChoices() {
        let browser = browser()
        browser.rows = [
            "Sign In: key": DebugBrowserStatus(threads: [UUID(): .open, UUID(): .open]),
            "Setup: first": DebugBrowserStatus(status: "settled", threads: [UUID(): .closed]),
            "New Screen: first": DebugBrowserStatus(status: "ready", threads: [UUID(): .ready]),
        ]
        browser.comments = .open
        #expect(browser.ordered == ["Sign In: key"])
        #expect(browser.areaCounts["Onboarding"]?[.needsWork] == 1)
        browser.comments = .any
        browser.reviews = [.needsWork, .ready]
        browser.selectedAreas = ["Other"]
        #expect(browser.ordered == ["New Screen: first"])
        #expect(browser.areaCounts["Onboarding"]?[.needsWork] == 1)
        browser.search = "entry-preview"
        #expect(browser.ordered.isEmpty)
        browser.selectedAreas.insert("Onboarding")
        #expect(browser.ordered == ["Sign In: key"])
        browser.search = ""
        #expect(browser.ordered == ["Sign In: key", "New Screen: first"])
        #expect(browser.reviewCounts[.settled] == 1)
        browser.clearFilters()
        browser.comments = .none
        #expect(browser.ordered.count == 4)
        #expect(!browser.ordered.contains("Setup: first"))
    }

    @Test func downArrowContinuesAfterThePreviewEvenWhenItsScreenIsFolded() throws {
        let browser = browser()
        let outline = DebugStateOutline(frame: NSRect(x: 0, y: 0, width: 340, height: 300))
        outline.configure()
        browser.reveal("Setup: first")
        outline.update(browser)
        browser.reveal("Sign In: visible")
        outline.update(browser)
        let screens = browser.groups.flatMap(\.children)
        let signIn = try #require(screens.first { $0.title == "Sign In" })
        let setup = try #require(screens.first { $0.title == "Setup" })
        outline.collapseItem(signIn)
        try #require(outline.isItemExpanded(setup))
        try #require(browser.active == "Sign In: visible")
        outline.keyDown(with: try downArrow())
        #expect(browser.active == "Sign In: empty")
        #expect(outline.isItemExpanded(signIn))
    }

    @Test(arguments: [true, false])
    func returningToAnAreaThenSettlingContinuesAtTheNextRow(filtered: Bool) throws {
        let browser = browser()
        if filtered { browser.reviews = [.unreviewed, .needsWork, .ready] }
        let outline = DebugStateOutline(frame: NSRect(x: 0, y: 0, width: 340, height: 300))
        outline.configure()
        browser.reveal("Sign In: visible")
        outline.update(browser)
        browser.selectedAreas = ["Other"]
        outline.update(browser)
        browser.selectedAreas = ["Onboarding"]
        outline.update(browser)
        browser.rows["Sign In: visible"] = DebugBrowserStatus(status: "settled")
        outline.update(browser)
        outline.keyDown(with: try downArrow())
        #expect(browser.active == "Sign In: empty")
    }

    @Test func downArrowOpensTheChosenFinishedAreaWhenOtherWorkRemains() throws {
        let browser = browser()
        browser.rows["New Screen: first"] = DebugBrowserStatus(status: "settled")
        let outline = DebugStateOutline(frame: NSRect(x: 0, y: 0, width: 340, height: 300))
        outline.configure()
        browser.reveal("Sign In: visible")
        outline.update(browser)
        browser.selectedAreas = ["Other"]
        outline.update(browser)
        outline.keyDown(with: try downArrow())
        #expect(browser.active == "New Screen: first")
        #expect(outline.selectedRow >= 0)
    }

    private func downArrow() throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
    }

    @Test(arguments: [true, false])
    func settlingAnEntireViewportKeepsTheNextGroupInView(filtered: Bool) throws {
        let states = (0..<40).map { DebugScreen("row \($0)", "", DebugScenario()) }
        let sections = ["Welcome", "Sign In", "Setup"].map { DebugSection($0, states) }
        let browser = DebugBrowser(parts: [DebugPart(title: "Sample", sections: sections)])
        if filtered { browser.reviews = [.unreviewed, .needsWork, .ready] }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 340, height: 160))
        let outline = DebugStateOutline(frame: scroll.contentView.bounds)
        outline.configure()
        scroll.documentView = outline
        for section in ["Welcome", "Setup", "Sign In"] {
            browser.reveal("\(section): row 20")
            outline.update(browser)
        }
        let middle = try #require(browser.groups.first { $0.title == "Profiles" })
        let row = outline.row(forItem: middle.children[0].children[16])
        try #require(row >= 0)
        outline.scroll(NSPoint(x: 0, y: outline.rect(ofRow: row).minY))
        browser.rows = Dictionary(uniqueKeysWithValues: middle.all.map { ($0, DebugBrowserStatus(status: "settled")) })
        outline.update(browser)
        let next = try #require(browser.groups.first { $0.title == "Profile Setup" })
        let heading = outline.row(forItem: next)
        try #require(heading >= 0)
        #expect(abs(outline.rect(ofRow: heading).minY - outline.visibleRect.minY) < outline.rowHeight)

        browser.reveal("Setup: row 20")
        outline.update(browser)
        for name in next.all { browser.rows[name] = DebugBrowserStatus(status: "settled") }
        outline.update(browser)
        let previous = try #require(browser.groups.first { $0.title == "Getting Started" })
        let last = try #require(previous.children.first?.children.last)
        let previousRow = outline.row(forItem: last)
        try #require(previousRow >= 0)
        #expect(outline.visibleRect.intersects(outline.rect(ofRow: previousRow)))
    }

    @Test func recoveringNotesClearsOnlyTheReadError() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let build = DebugBuild(
            id: "test", branch: "develop", inputs: [:], builtAt: 0, app: "",
            areas: [], screens: [], shared: false)
        let board = DebugReviewBoard(root: root, build: build)
        board.refresh()
        let file = root.appending(path: "notes.json")
        for laterIssue in [nil, "The window moved."] {
            try Data(#"{"schema":2}"#.utf8).write(to: file, options: .atomic)
            board.refresh()
            #expect(!board.readable)
            #expect(board.issue != nil)
            if let laterIssue { board.issue = laterIssue }
            try JSONEncoder().encode(DebugNotes()).write(to: file, options: .atomic)
            board.refresh()
            #expect(board.readable)
            #expect(board.issue == laterIssue)
        }
    }

    @Test func progressSurvivesARelaunchButNeverLeaksAcrossBuilds() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func board(_ id: String) -> DebugReviewBoard {
            let build = DebugBuild(
                id: id, branch: "develop", inputs: ["develop": "head"], builtAt: 0, app: "",
                areas: [], screens: [], shared: false)
            return DebugReviewBoard(root: folder, build: build)
        }
        let name = "Sign In: wrong key"
        let store = DebugNoteStore(root: folder)
        let version = DebugNoteVersion(branch: "layout", inputs: ["layout": "earlier"])
        _ = try store.setStatus(.settled, names: [name], version: version, expected: store.load())
        let id = String(repeating: "1", count: 32)
        board(id).refresh(included: ["earlier"])
        let again = board(id)
        again.refresh()
        #expect(again.browser.rows[name]?.settled == true)
        let other = board(String(repeating: "2", count: 32))
        other.refresh()
        #expect(other.browser.rows[name]?.detail == "Settled in layout")
    }
}
