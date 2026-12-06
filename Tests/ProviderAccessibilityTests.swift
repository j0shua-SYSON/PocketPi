import XCTest

final class ProviderAccessibilityTests: XCTestCase {
    private func openProviders() -> XCUIApplication {
        let app = XCUIApplication()
        app.launch()
        let models = app.buttons["Choose model"].firstMatch
        XCTAssertTrue(models.waitForExistence(timeout:30))
        models.tap()
        app.buttons["manage-providers"].firstMatch.tap()
        return app
    }

    func testImportedProviderKeepsEndpointAndNamedAccountFields() {
        continueAfterFailure = false
        let app = openProviders()
        let provider = app.buttons["provider-cloudflare-workers-ai"].firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout:120))
        provider.tap()
        XCTAssertTrue(app.textFields["endpoint-base-url"].firstMatch.waitForExistence(timeout:8))
        app.buttons["Cloudflare Workers AI account and credentials"].firstMatch.tap()

        let key = app.secureTextFields["field-key"].firstMatch
        let account = app.textFields["field-CLOUDFLARE_ACCOUNT_ID"].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout:8))
        XCTAssertEqual(key.label,"Cloudflare API key")
        XCTAssertEqual(account.label,"Cloudflare account ID")
        XCTAssertEqual(account.placeholderValue,"Leave blank to keep saved value")
        XCTAssertNotEqual(account.value as? String,"fixture-account")
    }

    func testProviderSearchFindsSubscriptionAndShowsNoMatches() {
        continueAfterFailure = false
        let app = openProviders()
        let add = app.buttons["add-provider"].firstMatch
        let enabled = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true"),object:add)
        XCTAssertEqual(XCTWaiter.wait(for:[enabled],timeout:160),.completed)
        add.tap()
        let field = app.searchFields.firstMatch
        if !field.isHittable {
            let search = app.buttons["Search"].firstMatch
            if search.isHittable { search.tap() }
        }
        XCTAssertTrue(field.waitForExistence(timeout:8))
        field.tap()
        field.typeText("ChatGPT")
        let openAI = app.buttons["preset-openai"].firstMatch
        XCTAssertTrue(openAI.waitForExistence(timeout:8))
        field.typeText("zxy")
        XCTAssertTrue(app.descendants(matching:.any)["provider-no-matches"].firstMatch.waitForExistence(timeout:8))
        XCTAssertFalse(openAI.exists)
    }
}
