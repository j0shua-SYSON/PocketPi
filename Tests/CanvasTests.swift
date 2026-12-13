import XCTest

final class CanvasTests: XCTestCase {
    func testPointAtBugCreatesReviewableDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        openChatScreen(app)
        let composer = app.textViews["composer"].firstMatch
        composer.typeText("Existing note")
        expectText("Existing note",in:composer)
        openSection("Canvas",in:app)
        XCTAssertTrue(app.webViews.firstMatch.buttons.firstMatch.waitForExistence(timeout:30))
        waitForTap(app.buttons["Canvas Options"].firstMatch)
        waitForTap(app.buttons["Point at a Bug"].firstMatch)
        let surface = app.descendants(matching:.any)["report-surface"].firstMatch
        XCTAssertTrue(surface.waitForExistence(timeout:10))
        surface.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.55)).tap()
        waitForTap(app.buttons["report-attach"].firstMatch,timeout:30)
        let draft = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND value BEGINSWITH 'Existing note' AND value CONTAINS '.pocketpi/canvas/index.html'"),object:composer)
        XCTAssertEqual(XCTWaiter.wait(for:[draft],timeout:20),.completed)
        XCTAssertTrue(app.buttons["remove-photo"].firstMatch.waitForExistence(timeout:20))
    }

    func testLiveWorkspacePageAndCallbacks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        openChatScreen(app)
        let chooser = app.buttons["Choose model"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            chooser.exists && (chooser.value as? String)?.contains(", ") == true
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:180),.completed)
        openSection("Canvas",in:app)
        let html = app.webViews.firstMatch
        let update = html.buttons["Update dashboard"]
        XCTAssertTrue(update.waitForExistence(timeout:20)); update.tap()
        let send = app.buttons["Send to Pi"]
        XCTAssertTrue(send.waitForExistence(timeout:8)); send.tap()
        let follow = html.buttons["Ask a follow-up"]
        XCTAssertTrue(follow.waitForExistence(timeout:100),"The live WKWebView did not load the file written by Pi.")
        follow.tap()
        XCTAssertTrue(send.waitForExistence(timeout:8)); send.tap()
        app.buttons["Return to Chat"].firstMatch.tap()
        let output = app.descendants(matching:.any).matching(NSPredicate(format:"identifier == 'assistant-output' AND (value CONTAINS %@ OR label CONTAINS %@)","Canvas callback reached Pi.","Canvas callback reached Pi.")).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout:90))
    }
}
