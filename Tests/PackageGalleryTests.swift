import XCTest

final class PackageGalleryTests: XCTestCase {
    private func openGallery(_ app:XCUIApplication) {
        let menu = app.buttons["Chat actions"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout:25),app.debugDescription)
        waitForTap(menu)
        let gallery = app.buttons["package-gallery"].firstMatch
        if !gallery.waitForExistence(timeout:5), menu.isHittable { waitForTap(menu) }
        XCTAssertTrue(gallery.waitForExistence(timeout:10),app.debugDescription)
        // UIKit scrolls a long menu to the requested row on tap.
        gallery.tap()
    }

    private func waitUntilReady(_ button:XCUIElement, in app:XCUIApplication) {
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true"),object:button)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:190),.completed,app.debugDescription)
    }

    func testDiscoverInstallAndRemovePromptPackage() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let name = "pocketpi-fixture-package"
        let source = "npm:" + name + "@1.2.3"
        openChatScreen(app)
        openGallery(app)
        let search = app.searchFields.firstMatch
        if !search.isHittable, app.buttons["Search"].firstMatch.isHittable { app.buttons["Search"].firstMatch.tap() }
        XCTAssertTrue(search.waitForExistence(timeout:8),app.debugDescription)
        search.tap()
        search.typeText(name)
        let result = app.buttons["gallery-package-" + name].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout:25),app.debugDescription)
        result.tap()
        XCTAssertTrue(app.staticTexts[source].firstMatch.waitForExistence(timeout:8),app.debugDescription)
        let install = app.buttons["gallery-install"].firstMatch
        waitUntilReady(install,in:app)
        install.tap()
        app.buttons["confirm-gallery-install"].firstMatch.tap()
        waitUntilReady(app.buttons["gallery-remove"].firstMatch,in:app)
        app.buttons["gallery-done"].firstMatch.tap()

        app.buttons["Add to Message"].firstMatch.tap()
        app.buttons["Skills and Commands"].firstMatch.tap()
        let commandSearch = app.searchFields["Search commands"].firstMatch
        waitForTap(commandSearch); app.typeText("package-proof")
        XCTAssertTrue(app.buttons["pi-command-package-proof"].firstMatch.waitForExistence(timeout:90),app.debugDescription)
        app.buttons["pi-command-package-proof"].firstMatch.tap()
        let inserted = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value BEGINSWITH '/package-proof'"),object:app.textViews["composer"].firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for:[inserted],timeout:10),.completed,app.debugDescription)

        openGallery(app)
        waitForTap(app.buttons["Installed"].firstMatch)
        let installed = app.buttons["installed-package-" + source].firstMatch
        XCTAssertTrue(installed.waitForExistence(timeout:8),app.debugDescription)
        installed.tap()
        app.buttons["gallery-remove"].firstMatch.tap()
        app.buttons["Remove"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Packages"].firstMatch.waitForExistence(timeout:190),app.debugDescription)
        XCTAssertFalse(installed.exists,app.debugDescription)
    }
}
