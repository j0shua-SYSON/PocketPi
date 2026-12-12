import XCTest

/// Uses the simulator's loopback provider. Leave the Canvas fixture intact for CanvasTests.
final class WorkstationSmokeTests:XCTestCase {
    func testChatAndWorkstation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        openChatScreen(app)
        let chooser = app.buttons["Choose model"].firstMatch
        let loaded = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            chooser.exists && (chooser.value as? String)?.contains(", ") == true
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[loaded],timeout:180),.completed,app.debugDescription)
        let newChat = app.buttons["new-chat-toolbar"].firstMatch
        waitForTap(newChat,timeout:180)
        focusComposer(app)
        let editor = app.textViews["composer"].firstMatch
        waitForTap(app.buttons["Choose model"].firstMatch)
        XCTAssertTrue(app.buttons["models-provider-fixture"].firstMatch.waitForExistence(timeout:20))
        waitForTap(app.buttons["close-sheet"].firstMatch)
        focusComposer(app)

        let prompt = "Smoke check Model identity"
        editor.typeText(prompt)
        XCTAssertEqual(editor.value as? String,prompt)
        let start = editor.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.6))
        start.press(forDuration:0.01,thenDragTo:start.withOffset(CGVector(dx:0,dy:35)),withVelocity:.slow,thenHoldForDuration:0.2)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        dragThroughKeyboard(from:editor,in:app)
        XCTAssertEqual(editor.value as? String,prompt)
        waitForTap(app.buttons["Send message"].firstMatch)
        let response = app.descendants(matching:.any).matching(NSPredicate(
            format:"identifier == 'assistant-output' AND (value CONTAINS 'Serving ' OR label CONTAINS 'Serving ')")).firstMatch
        XCTAssertTrue(response.waitForExistence(timeout:120),app.debugDescription)
        focusComposer(app)
        editor.typeText("Draft for A")
        XCTAssertEqual(editor.value as? String,"Draft for A")
        waitForTap(newChat,timeout:30)
        XCTAssertTrue(app.staticTexts["What would you like to build?"].firstMatch.waitForExistence(timeout:45))
        focusComposer(app)
        XCTAssertTrue(editor.exists)
        XCTAssertEqual(editor.value as? String ?? "","")
        editor.typeText("Draft for B")
        dragThroughKeyboard(from:editor,in:app)
        if UIDevice.current.userInterfaceIdiom == .pad { revealSidebar(app) }
        else { waitForTap(app.buttons["open-chats"].firstMatch) }
        waitForTap(app.buttons.matching(NSPredicate(format:"label CONTAINS %@",prompt)).firstMatch)
        let restored = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == 'Draft for A'"),object:editor)
        XCTAssertEqual(XCTWaiter.wait(for:[restored],timeout:35),.completed,app.debugDescription)

        openSection("Canvas",in:app)
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.buttons["Update dashboard"].firstMatch.waitForExistence(timeout:20))
        openSection("Terminal",in:app)
        let terminal = app.descendants(matching:.any)["terminal-screen"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            guard terminal.exists, let contents = terminal.value as? String else { return false }
            return contents.contains("#") || contents.contains("$")
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:60),.completed,app.debugDescription)
        openSection("Chat",in:app)
        XCTAssertTrue(editor.waitForExistence(timeout:10),app.debugDescription)
        XCTAssertEqual(editor.value as? String,"Draft for A")
    }
}
