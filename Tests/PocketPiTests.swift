import XCTest

final class PocketPiTests: XCTestCase {
    func testPiRegistersTheLocalModelAndOpensNativeModelPicker() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let picker = app.buttons["Choose model"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:30))
        picker.tap()
        let model = app.buttons["model-apple/system"]
        XCTAssertTrue(model.waitForExistence(timeout:300), app.debugDescription)
        model.tap()
        app.buttons["Conversation actions"].tap()
        app.buttons["Shell command"].tap()
        let composer = app.descendants(matching:.any)["composer"].firstMatch
        composer.tap()
        composer.typeText("printf guest-%s ready")
        app.buttons["Send message"].tap()
        XCTAssertTrue(app.staticTexts["guest-ready"].waitForExistence(timeout:60), app.debugDescription)
        let screenshot = XCTAttachment(screenshot:app.screenshot())
        screenshot.name = "PocketPi workspace"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
