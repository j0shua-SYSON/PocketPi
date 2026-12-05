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
        app.buttons["Mount folder"].tap()
        let fixture = app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@", "Mount fixture")).firstMatch
        if !fixture.waitForExistence(timeout:8) {
            let browse = app.buttons["Browse"].firstMatch
            if browse.exists { browse.tap() }
            let device = app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@", "On My i")).firstMatch
            XCTAssertTrue(device.waitForExistence(timeout:8),app.debugDescription)
            device.tap()
            let directory = app.descendants(matching:.any).matching(NSPredicate(format:"label BEGINSWITH %@", "PocketPi")).firstMatch
            XCTAssertTrue(directory.waitForExistence(timeout:8),app.debugDescription)
            directory.tap()
        }
        XCTAssertTrue(fixture.waitForExistence(timeout:12),app.debugDescription)
        fixture.tap()
        let open = app.buttons["Open"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout:8),app.debugDescription)
        open.tap()
        let mounted = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Mount fixture")).firstMatch
        XCTAssertTrue(mounted.waitForExistence(timeout:30),app.debugDescription)
        app.buttons["Chat"].firstMatch.tap()
        app.buttons["Conversation actions"].tap()
        app.buttons["Shell command"].tap()
        composer.tap()
        composer.typeText("cat source.txt | tee guest-proof.txt")
        let send = app.buttons["Send message"]
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:send)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:180),.completed,app.debugDescription)
        send.tap()
        XCTAssertTrue(app.staticTexts["Folder-mounted."].firstMatch.waitForExistence(timeout:60),app.debugDescription)
        let screenshot = XCTAttachment(screenshot:app.screenshot())
        screenshot.name = "PocketPi workspace"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
