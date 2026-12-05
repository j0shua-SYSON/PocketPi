import XCTest

final class PocketPiTests: XCTestCase {
    private func capture(_ app:XCUIApplication,_ name:String) {
        let shot = XCTAttachment(screenshot:app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPiProviderSelectionAndShellCommand() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.activate()
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        if tablet { XCUIDevice.shared.orientation = .portrait }
        let picker = app.buttons["Choose model"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:30))
        if tablet {
            capture(app,"Portrait chat")
            XCUIDevice.shared.orientation = .landscapeLeft
            XCTAssertTrue(app.buttons["Folders"].firstMatch.waitForExistence(timeout:10))
            XCTAssertTrue(picker.isHittable)
        }
        capture(app,"Chat")
        let modelAnchor = picker.frame
        picker.tap()
        let model = app.buttons["model-fixture/offline-test"]
        if !model.waitForExistence(timeout:8) {
            let search = app.searchFields["Search models"].firstMatch
            if search.exists { search.tap(); search.typeText("offline-test") }
        }
        capture(app,"Models")
        XCTAssertTrue(model.waitForExistence(timeout:60), app.debugDescription)
        if tablet {
            XCTAssertLessThan(model.frame.width,app.frame.width * 0.65)
            XCTAssertLessThan(model.frame.midY,modelAnchor.midY)
        }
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
        capture(app,"Conversation")
        app.buttons["Browser"].firstMatch.tap()
        XCTAssertTrue(app.webViews.staticTexts["Browser proof"].firstMatch.waitForExistence(timeout:30), app.debugDescription)
        capture(app,"Shared browser")
        XCTAssertTrue(app.buttons["Folders"].firstMatch.isHittable, "An agent action captured the keyboard.")
        app.buttons["Chat"].firstMatch.tap()
        if tablet {
            app.buttons["Find a conversation"].tap()
            let search = app.textFields["Find a conversation"]
            XCTAssertTrue(search.waitForExistence(timeout:8))
            search.tap()
            search.typeText("fixture")
            let saved = app.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Browse the fixture")).firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout:12),app.debugDescription)
            saved.press(forDuration:1)
            app.buttons["Pin"].firstMatch.tap()
            app.buttons["Close search"].tap()
            XCTAssertTrue(app.staticTexts["Pinned"].firstMatch.waitForExistence(timeout:6),app.debugDescription)
            capture(app,"Session sidebar")
        }
        let add = app.buttons["Add to message"]
        let anchor = add.frame
        add.tap()
        app.buttons["Skills and commands"].tap()
        let command = app.buttons["pi-command-check-project"]
        XCTAssertTrue(command.waitForExistence(timeout:15),app.debugDescription)
        if tablet {
            XCTAssertLessThan(command.frame.width,app.frame.width * 0.65)
            XCTAssertLessThan(command.frame.midY,anchor.midY)
        }
        capture(app,"Commands")
        command.tap()
        XCTAssertTrue((composer.value as? String)?.hasPrefix("/check-project") == true)
    }

    func testWorkingFolderFromFiles() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        app.buttons["Folders"].firstMatch.tap()
        let mount = app.buttons["Mount folder"]
        let booted = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true"),object:mount)
        XCTAssertEqual(XCTWaiter.wait(for:[booted],timeout:180),.completed,app.debugDescription)
        mount.tap()
        capture(app,"Files folder picker")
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
        let composer = app.descendants(matching:.any)["composer"].firstMatch
        composer.tap()
        composer.typeText("fd -j 1 -t f source.txt | xargs rg -j 1 --no-filename Folder-mounted | tee guest-proof.txt")
        let send = app.buttons["Send message"]
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:send)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:180),.completed,app.debugDescription)
        send.tap()
        let output = app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH %@", "Folder-mounted.")).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout:60),app.debugDescription)
        capture(app,"Mounted workspace")
        app.launch()
        app.buttons["Folders"].firstMatch.tap()
        XCTAssertTrue(mounted.waitForExistence(timeout:90),app.debugDescription)
        XCTAssertTrue(mounted.isSelected,app.debugDescription)
    }
}
