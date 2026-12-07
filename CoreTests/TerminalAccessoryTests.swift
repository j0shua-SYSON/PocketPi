import UIKit
import XCTest
@testable import PocketPi

final class TerminalAccessoryTests: XCTestCase {
    @MainActor func testAccessoryBuildsWithOrWithoutHardwareKeyboard() throws {
        let session = PocketTerminalSession(rpc:RPC(),folder:nil,background:.shared)
        let accessory = TerminalKeys(display:session.display)
        accessory.frame = CGRect(x:0,y:0,width:390,height:50)
        accessory.layoutIfNeeded()
        let scroll = try XCTUnwrap(accessory.subviews.compactMap { $0 as? UIScrollView }.first)
        let row = try XCTUnwrap(scroll.subviews.compactMap { $0 as? UIStackView }.first)
        for name in ["Escape","Tab","Control","Left arrow","Up arrow","Down arrow","Right arrow","Pipe","Slash"] {
            let key = try XCTUnwrap(row.arrangedSubviews.first { $0.accessibilityIdentifier == "terminal-key-" + name })
            XCTAssertTrue(key.superview === row)
            XCTAssertGreaterThanOrEqual(key.bounds.width,44)
            XCTAssertGreaterThan(key.bounds.height,0)
        }
    }
}
