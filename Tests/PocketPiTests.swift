import XCTest

final class PocketPiTests: XCTestCase {
    func testPiRegistersTheLocalModelAndOpensNativeModelPicker() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let picker = app.buttons["Choose model"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:30))
        picker.tap()
        let model = app.buttons.containing(.staticText, identifier:"Apple Foundation Models").firstMatch
        XCTAssertTrue(model.waitForExistence(timeout:300), app.debugDescription)
        model.tap()
        XCTAssertTrue(app.textFields.firstMatch.exists || app.textViews.firstMatch.exists)
        let screenshot = XCTAttachment(screenshot:app.screenshot())
        screenshot.name = "PocketPi workspace"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
