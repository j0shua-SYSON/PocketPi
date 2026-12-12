import XCTest
import UIKit
import WebKit
@testable import PocketPi

final class InteractionTests:XCTestCase {
    func testFindEnumeratesOccurrencesInsideStepsAndPreservesUnicode() throws {
        let lines = [
            Line(id:0,kind:.user,text:"Pi π"),
            Line(id:1,kind:.activity,text:"",steps:[
                ToolCall(id:"read",name:"read",arguments:[:],result:"No matches here"),
                ToolCall(id:"shell",name:"bash",arguments:["command":"echo ok"],result:"🌙 café\nCAFE")
            ])
        ]
        let matches = TranscriptMatch.find("cafe",in:lines)
        XCTAssertEqual(matches.map(\.row),[1,1])
        XCTAssertTrue(matches.allSatisfy { $0.step == 1 })
        XCTAssertEqual(matches.map { String($0.source[$0.range]) },["café","CAFE"])
        XCTAssertTrue(TranscriptMatch.find("",in:lines).isEmpty)
    }

    func testPhotoPickerUsesOnlyImageModelsAndConsistentKeyboardOrder() throws {
        let a = try XCTUnwrap(ModelChoice(["provider":"a","id":"one","input":["image","text"]]))
        let b = try XCTUnwrap(ModelChoice(["provider":"b","id":"two","input":["image","text"]]))
        let text = try XCTUnwrap(ModelChoice(["provider":"a","id":"plain","input":["text"]]))
        let other = try XCTUnwrap(ModelChoice(["provider":"c","id":"text","input":["text"]]))
        let models = [b,text,other,a]
        let all = ModelResults(models:models,configured:["a","b","c"],query:"",photosOnly:true,name:{ $0 })
        XCTAssertEqual(all.providers,["a","b"])
        XCTAssertEqual(all.groups["a"],[a])
        let hits = ModelResults(models:models,configured:[],query:"/",photosOnly:true,name:{ $0 })
        XCTAssertEqual(hits.matches,[a,b])
        let regular = ModelResults(models:models,configured:["disconnected"],query:"",photosOnly:false,name:{ $0 })
        XCTAssertTrue(regular.providers.contains("disconnected"))
    }

    @MainActor func testAddressDraftAndFailedNavigationAreIndependent() throws {
        let browser = PocketBrowser(profile:.privatePage)
        browser.setAddressEditing(true)
        browser.address = "unfinished search"
        browser.setAddressEditing(false)
        XCTAssertTrue(browser.hasAddressDraft)
        XCTAssertEqual(browser.address,"unfinished search")
        browser.cancelAddressEdit()
        XCTAssertFalse(browser.hasAddressDraft)
        let web = WKWebView()
        let failed = try XCTUnwrap(URL(string:"https://example.invalid/test"))
        let error = NSError(domain:NSURLErrorDomain,code:NSURLErrorCannotFindHost,
                            userInfo:[NSURLErrorFailingURLErrorKey:failed])
        browser.webView(web,didFailProvisionalNavigation:nil,withError:error)
        XCTAssertEqual(browser.failedAddress,failed)
        browser.webView(web,didFinish:nil)
        XCTAssertNil(browser.failedAddress)
        XCTAssertNil(browser.errorMessage)
    }

    @MainActor func testNavigationConsumesOneShotModifiers() throws {
        let session = PocketTerminalSession(rpc:RPC(),folder:nil,background:.shared)
        let keys = TerminalKeys(display:session.display)
        let scroller = try XCTUnwrap(keys.subviews.compactMap { $0 as? UIScrollView }.first)
        let row = try XCTUnwrap(scroller.subviews.compactMap { $0 as? UIStackView }.first)
        func key(_ label:String) throws -> UIButton {
            try XCTUnwrap(row.arrangedSubviews.first { $0.accessibilityIdentifier == "terminal-key-" + label } as? UIButton)
        }
        let control = try key("Control")
        let option = try key("Option")
        for label in ["Left arrow","Home","End","PgUp","PgDn","Escape","Tab"] {
            control.sendActions(for:.touchUpInside)
            option.sendActions(for:.touchUpInside)
            XCTAssertTrue(control.isSelected && option.isSelected)
            try key(label).sendActions(for:.touchUpInside)
            XCTAssertFalse(control.isSelected,label)
            XCTAssertFalse(option.isSelected,label)
        }
    }
}
