import XCTest

final class CanvasTests: XCTestCase {
    func testLiveWorkspacePageAndCallbacks() {
        continueAfterFailure = false
        let app = XCUIApplication()
        openChatScreen(app)
        let chooser = app.buttons["Choose model"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            (chooser.value as? String)?.contains(", ") == true
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:180),.completed)
        let tab = app.buttons["Canvas"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout:10)); tab.tap()
        let html = app.webViews.firstMatch
        let update = html.buttons["Update dashboard"]
        XCTAssertTrue(update.waitForExistence(timeout:20)); update.tap()
        let send = app.buttons["Send to Pi"]
        XCTAssertTrue(send.waitForExistence(timeout:8)); send.tap()
        let follow = html.buttons["Ask a follow-up"]
        XCTAssertTrue(follow.waitForExistence(timeout:100),"The live WKWebView did not load the file written by Pi.")
        follow.tap()
        XCTAssertTrue(send.waitForExistence(timeout:8)); send.tap()
        app.buttons["Return to chat"].firstMatch.tap()
        let output = app.descendants(matching:.any).matching(NSPredicate(format:"identifier == 'assistant-output' AND (value CONTAINS %@ OR label CONTAINS %@)","Canvas callback reached Pi.","Canvas callback reached Pi.")).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout:90))
    }
}
