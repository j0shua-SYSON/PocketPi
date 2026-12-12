import XCTest
import UIKit
import UniformTypeIdentifiers
import WebKit
@testable import PocketPi

final class InteractionTests:XCTestCase {
    @MainActor func testDesktopWorkspacePermissionsAndSessionIsolation() throws {
        let book = Notebook()
        let server = PocketServer()
        server.attach(book)
        book.currentFolder = nil
        let local = SavedSession(id:"/internal/session-1",name:"Local",date:Date())
        book.sessions = [local,SavedSession(id:"/internal/session-2",name:"Another folder",date:Date(),cwd:"/other")]
        book.lines = (0..<81).map { Line(id:$0,kind:.user,text:"Message \($0)") }
        let basic = try XCTUnwrap(server.snapshot())
        XCTAssertFalse(basic.contains("session-1"))
        XCTAssertFalse(basic.contains("\"chats\""))
        XCTAssertFalse(basic.contains("\"files\""))
        let input = ["session":book.composerID.uuidString,"id":local.id]
        XCTAssertNotNil(server.desktopAction("/api/open",input,book))
        server.workspaceAccess = true
        let extended = try XCTUnwrap(server.snapshot())
        XCTAssertFalse(extended.contains("session-1"))
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(extended.utf8)) as? [String:Any])
        let chats = try XCTUnwrap(state["chats"] as? [[String:Any]])
        XCTAssertEqual(chats.count,1)
        XCTAssertEqual(chats.first?["title"] as? String,"Local")
        XCTAssertEqual((state["lines"] as? [[String:Any]])?.count,80)
        XCTAssertEqual(state["earlier"] as? Int,1)
        for action in ["open","send","stop","new","model","effort"] {
            XCTAssertNotNil(server.desktopAction("/api/" + action,["session":UUID().uuidString],book))
        }
        server.newPairingCode()
        XCTAssertFalse(server.workspaceAccess)
        XCTAssertFalse(try XCTUnwrap(server.snapshot()).contains("\"chats\""))
    }

    @MainActor func testDesktopResourcesAreBundled() {
        for file in ["pair.html","workspace.html","desktop.js","desktop.css","mark.svg"] {
            XCTAssertFalse(PocketServer.resource(file).isEmpty,file)
        }
    }

    @MainActor func testTranscriptCannotSlideWhenSelectingLongOutput() {
        let text = PlainCopyTextView()
        text.frame = CGRect(x:0,y:0,width:240,height:150)
        text.isEditable = false
        text.isScrollEnabled = false
        text.textContainer.widthTracksTextView = true
        text.text = String(repeating:"longIdentifier",count:80)
        text.layoutIfNeeded()
        text.selectedRange = NSRange(location:1,length:50)
        text.contentOffset = CGPoint(x:80,y:0)
        text.bounds.origin.x = -32
        XCTAssertEqual(text.bounds.origin.x,0)
        XCTAssertEqual(text.selectedRange.length,50)
        for rtl in [true,false] {
            XCTAssertTrue(DrawerController.inOpeningEdge(x:rtl ? 382 : 8,width:390,rtl:rtl))
            XCTAssertFalse(DrawerController.inOpeningEdge(x:195,width:390,rtl:rtl))
            XCTAssertFalse(DrawerController.inOpeningEdge(x:rtl ? 8 : 382,width:390,rtl:rtl))
        }
    }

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

    @MainActor func testComposerStaysPinnedUntilTextOverflows() {
        let view = ChatDraftField.TextView(frame:CGRect(x:0,y:0,width:280,height:48),textContainer:nil)
        view.contentInsetAdjustmentBehavior = .never
        view.font = .preferredFont(forTextStyle:.body)
        view.alwaysBounceVertical = true
        view.text = "short"
        view.layoutIfNeeded()
        view.contentOffset.y = -10
        view.updateScrolling()
        XCTAssertEqual(view.contentOffset.y,0,accuracy:0.5)
        XCTAssertEqual(view.keyboardDismissMode,.interactive)
        XCTAssertFalse(view.isScrollEnabled)
        let short = view.fittedHeight(width:280)
        view.text = String(repeating:"More lines\n",count:30)
        view.invalidateFit()
        view.layoutIfNeeded()
        view.contentOffset.y = 20
        view.updateScrolling()
        XCTAssertTrue(view.isScrollEnabled)
        XCTAssertGreaterThan(view.fittedHeight(width:280),short)
        XCTAssertGreaterThan(view.contentOffset.y,0)
        XCTAssertEqual(view.keyboardDismissMode,.none)
        view.contentOffset.y = 0
        view.updateScrolling()
        XCTAssertEqual(view.keyboardDismissMode,.interactive)
    }

    @MainActor func testExtensionlessPickerImageStaysAPhoto() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        let data = UIGraphicsImageRenderer(size:CGSize(width:16,height:16)).pngData { renderer in
            UIColor.red.setFill()
            renderer.fill(CGRect(x:0,y:0,width:16,height:16))
        }
        try data.write(to:url)
        let staged = try FilesImport.stage(url,name:"picker-proof",type:.image)
        let item = try ComposerInputs.prepare(staged,folders:[],id:UUID())
        defer { item.discard() }
        XCTAssertTrue(item.isPhoto)
        let model = try XCTUnwrap(ModelChoice(["provider":"mock","id":"vision","input":["image","text"]]))
        let images = try ComposerInputs.images(for:[item],model:model)
        XCTAssertEqual(images.count,1)
        XCTAssertNotNil(UIImage(data:try XCTUnwrap(images.first)))
    }

    @MainActor func testDarkChatCanvasIsBlackEvenInElevatedWindows() {
        for level in [UIUserInterfaceLevel.base,.elevated] {
            let traits = UITraitCollection(traitsFrom:[UITraitCollection(userInterfaceStyle:.dark),UITraitCollection(userInterfaceLevel:level)])
            var white:CGFloat = 1, alpha:CGFloat = 0
            XCTAssertTrue(PocketBackground.ui.resolvedColor(with:traits).getWhite(&white,alpha:&alpha))
            XCTAssertEqual(white,0)
            XCTAssertEqual(alpha,1)
        }
    }
}
