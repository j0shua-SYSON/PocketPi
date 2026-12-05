import XCTest

final class PocketPiTests: XCTestCase {
    func testPiProviderSelectionAndShellCommand() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let picker = app.buttons["Choose model"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:30))
        picker.tap()
        let model = app.buttons["model-fixture/offline-test"]
        XCTAssertTrue(model.waitForExistence(timeout:300), app.debugDescription)
        model.tap()
        let composer = app.descendants(matching:.any)["composer"].firstMatch
        composer.tap()
        composer.typeText("Write result.txt.")
        app.buttons["Send message"].tap()
        XCTAssertTrue(app.staticTexts["Finished."].waitForExistence(timeout:120), app.debugDescription)
        app.buttons["Conversation actions"].tap()
        app.buttons["Shell command"].tap()
        composer.tap()
        composer.typeText("cat result.txt")
        app.buttons["Send message"].tap()
        XCTAssertTrue(app.staticTexts["Pi wrote this."].waitForExistence(timeout:60), app.debugDescription)
        app.buttons["Conversation actions"].tap()
        app.buttons["Message Pi"].tap()
        composer.tap()
        composer.typeText("Browse the fixture.")
        app.buttons["Send message"].tap()
        XCTAssertTrue(app.staticTexts["Browser verified."].waitForExistence(timeout:160), app.debugDescription)
        app.buttons["Browser"].firstMatch.tap()
        XCTAssertTrue(app.webViews.staticTexts["Browser proof"].firstMatch.waitForExistence(timeout:30), app.debugDescription)
        app.buttons["Folders"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Mount folder"].exists)
        let screenshot = XCTAttachment(screenshot:app.screenshot())
        screenshot.name = "PocketPi workspace"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
