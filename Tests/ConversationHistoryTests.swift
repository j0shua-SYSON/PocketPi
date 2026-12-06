import XCTest

final class ConversationHistoryTests:XCTestCase {
    func testFailureRetryAndLateResponses() {
        var history = ConversationHistory()
        history.expect("switch")
        XCTAssertFalse(history.receive(id:nil,error:nil))
        XCTAssertTrue(history.receive(id:"switch",error:"History unavailable"))
        XCTAssertEqual(history.error,"History unavailable")
        history.expect("retry")
        XCTAssertTrue(history.isRetrying)
        XCTAssertFalse(history.receive(id:"switch",error:nil))
        XCTAssertEqual(history.error,"History unavailable")
        XCTAssertTrue(history.receive(id:"retry",error:nil))
        XCTAssertNil(history.error)
        XCTAssertFalse(history.isRetrying)
    }

    func testWorkspaceAndConversationChangesInvalidateOldHistory() {
        var history = ConversationHistory()
        XCTAssertTrue(history.awaitingStartup)
        XCTAssertTrue(history.receive(id:nil,error:nil))
        XCTAssertFalse(history.awaitingStartup)
        history.expect("old")
        history.invalidate()
        XCTAssertFalse(history.receive(id:"old",error:"Delayed failure"))
        XCTAssertFalse(history.receive(id:nil,error:"Old startup result"))
        XCTAssertNil(history.error)
        history = ConversationHistory()
        XCTAssertFalse(history.receive(id:"old",error:nil))
        XCTAssertTrue(history.receive(id:nil,error:nil))
    }
}
