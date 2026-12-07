import XCTest

final class ConversationHistoryTests:XCTestCase {
    func testActiveBranchKeepsPreCompactionMessagesAndOmitsSiblings() throws {
        let entries:[[String:Any]] = [
            ["id":"a","type":"message"], ["id":"b","parentId":"a","type":"message"],
            ["id":"c","parentId":"a","type":"compaction"], ["id":"d","parentId":"c","type":"custom_message"]]
        let branch = try XCTUnwrap(SessionBranch.entries(from:["entries":entries,"leafId":"d"]))
        XCTAssertEqual(branch.compactMap { $0["id"] as? String },["a","c","d"])
        XCTAssertNil(SessionBranch.entries(from:["entries":entries,"leafId":"missing"]))
        XCTAssertNil(SessionBranch.entries(from:["entries":[["id":"a","parentId":"a"]],"leafId":"a"]))
        XCTAssertEqual(SessionBranch.entries(from:["entries":[],"leafId":NSNull()])?.count,0)
    }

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
