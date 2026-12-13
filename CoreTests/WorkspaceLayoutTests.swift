import XCTest
@testable import PocketPi

final class WorkspaceLayoutTests:XCTestCase {
    func testSplitWindowsLeaveEnoughRoomForBothPanes() {
        for threshold:CGFloat in [740,780,820,830,904] {
            XCTAssertTrue(WorkspaceLayout.columns(width:threshold,height:500,minimum:threshold,largeText:false))
            XCTAssertFalse(WorkspaceLayout.columns(width:threshold-1,height:500,minimum:threshold,largeText:false))
            XCTAssertFalse(WorkspaceLayout.columns(width:1366,height:250,minimum:threshold,largeText:false))
            XCTAssertFalse(WorkspaceLayout.columns(width:1366,height:1024,minimum:threshold,largeText:true))
        }
    }

    func testKeyboardPopoversAndBrowserControlsRespectAvailableWidth() {
        for width:CGFloat in [375,507,620,768,834,1024,1366,1600] {
            let panel = WorkspaceLayout.pickerWidth(window:width)
            XCTAssertLessThanOrEqual(panel,width-52)
            XCTAssertLessThanOrEqual(panel,480)
            XCTAssertGreaterThanOrEqual(panel,280)
        }
        XCTAssertFalse(WorkspaceLayout.browserToolbar(width:530,largeText:false))
        XCTAssertTrue(WorkspaceLayout.browserToolbar(width:834,largeText:false))
        XCTAssertFalse(WorkspaceLayout.browserToolbar(width:834,largeText:true))
    }
}
