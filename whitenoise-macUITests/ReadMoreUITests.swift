import XCTest

/// "Read more" on a long message at the transcript's foot: the heavy-chat fixture's newest row is
/// long enough to collapse, and opening it must grow the message downward from where its top is,
/// rather than keep the foot pinned and push the message's start up out of view.
@MainActor
final class ReadMoreUITests: XCTestCase {
    private var app: XCUIApplication?

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    override func tearDown() {
        app?.terminate()
        app = nil
        super.tearDown()
    }

    func testReadMoreOpensTheNewestMessageInPlace() throws {
        let app = XCUIApplication()
        // The fixture's text is English; the button is found by identifier, not by its label.
        app.launchArguments += ["-uiFixture", "heavy-chat", "-AppleLanguages", "(en)"]
        app.launch()
        self.app = app

        let transcript = app.tables["conversation.transcript"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 10))

        let body = transcript.staticTexts
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Long fixture message 899, paragraph 1:"))
            .firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        XCTAssertFalse(body.label.contains("paragraph 16"), "The newest message should open collapsed.")

        let readMore = transcript.buttons.matching(identifier: "message.readMore")
        XCTAssertTrue(readMore.firstMatch.waitForExistence(timeout: 5))
        let countBefore = readMore.count
        // The newest message's button is the lowest one on screen.
        let button = try XCTUnwrap(
            (0..<countBefore).map { readMore.element(boundBy: $0) }.max { $0.frame.minY < $1.frame.minY })
        let topBefore = body.frame.minY

        button.click()

        let opened = NSPredicate(format: "label CONTAINS %@", "paragraph 16")
        expectation(for: opened, evaluatedWith: body)
        waitForExpectations(timeout: 5)
        // Let the row settle at its measured height before reading its position.
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        XCTAssertEqual(body.frame.minY, topBefore, accuracy: 2, "The opened message's top moved.")
        XCTAssertEqual(readMore.count, countBefore - 1)
    }
}
