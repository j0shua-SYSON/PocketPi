import XCTest

extension XCTestCase {
    func waitForTap(_ element:XCUIElement,timeout:TimeInterval = 12,file:StaticString = #filePath,line:UInt = #line) {
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true AND hittable == true"),object:element)
        guard XCTWaiter.wait(for:[ready],timeout:timeout) == .completed else {
            XCTFail("Control did not become tappable: " + element.debugDescription,file:file,line:line)
            return
        }
        element.tap()
    }

    func expectText(_ expected:String,in field:XCUIElement,file:StaticString = #filePath,line:UInt = #line) {
        let visible = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value == %@",expected),object:field)
        if XCTWaiter.wait(for:[visible],timeout:6) != .completed {
            XCTAssertEqual(field.value as? String,expected,file:file,line:line)
        }
    }

    func revealSidebar(_ app:XCUIApplication) {
        let show = app.buttons["Show Sidebar"].firstMatch
        if show.waitForExistence(timeout:2), show.isHittable { show.tap() }
    }

    func dismissKeyboardIntroduction(_ app:XCUIApplication) {
        // First boot can put QuickPath's tutorial over a visible software keyboard.
        let intro = app.otherElements["UIContinuousPathIntroductionView"].firstMatch
        if intro.exists {
            let next = intro.buttons["Continue"].firstMatch
            if next.exists { next.tap() }
            XCTAssertTrue(intro.waitForNonExistence(timeout:8),app.debugDescription)
        }
    }

    func openSection(_ name:String,in app:XCUIApplication) {
        // Scene restoration can return us to a terminal with its own keyboard.
        let hide = app.buttons["terminal-hide-keyboard"].firstMatch
        let terminal = app.descendants(matching:.any)["terminal-screen"].firstMatch
        if (hide.exists || (terminal.exists && hide.waitForExistence(timeout:6))) && hide.isHittable {
            hide.tap()
            XCTAssertTrue(hide.waitForNonExistence(timeout:10),app.debugDescription)
        }
        let control = app.buttons[name].firstMatch
        if !control.waitForExistence(timeout:3) || !control.isHittable {
            if UIDevice.current.userInterfaceIdiom == .pad { revealSidebar(app) }
            else if app.keyboards.firstMatch.exists {
                let composer = app.textViews["composer"].firstMatch
                if composer.exists && composer.isHittable { dragThroughKeyboard(from:composer,in:app) }
            }
        }
        if hide.exists && hide.isHittable && (!control.exists || !control.isHittable) {
            hide.tap()
            XCTAssertTrue(hide.waitForNonExistence(timeout:10),app.debugDescription)
        }
        waitForTap(control,timeout:20)
    }

    func dragThroughKeyboard(from element:XCUIElement,in app:XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout:8),app.debugDescription)
        let start = element.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.5))
        let end = keyboard.coordinate(withNormalizedOffset:CGVector(dx:0.45,dy:0.85))
        start.press(forDuration:0.01,thenDragTo:end,withVelocity:.fast,thenHoldForDuration:0.1)
        let dismissed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:keyboard)
        XCTAssertEqual(XCTWaiter.wait(for:[dismissed],timeout:8),.completed,app.debugDescription)
    }

    func focusComposer(_ app:XCUIApplication) {
        let editor = app.textViews["composer"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout:20),app.debugDescription)
        let keyboard = app.keyboards.firstMatch
        if !keyboard.exists || !app.buttons["Choose model"].firstMatch.exists {
            // During startup the compact editor can still have its old hit
            // region. Wait for a stable target before presenting the keyboard.
            let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true AND hittable == true"),object:editor)
            if XCTWaiter.wait(for:[ready],timeout:15) == .completed { editor.tap() }
            else {
                let center = CGPoint(x:editor.frame.midX,y:editor.frame.midY)
                XCTAssertTrue(editor.isEnabled && app.frame.contains(center),app.debugDescription)
                app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:center.x-app.frame.minX,dy:center.y-app.frame.minY)).tap()
            }
        }
        if !keyboard.waitForExistence(timeout:5) {
            // Launch and a session change may finish while the editor is moving.
            waitForTap(editor)
        }
        XCTAssertTrue(keyboard.waitForExistence(timeout:10),app.debugDescription)
        dismissKeyboardIntroduction(app)
        XCTAssertTrue(app.buttons["Choose model"].firstMatch.waitForExistence(timeout:10),app.debugDescription)
    }

    func openChatScreen(_ app:XCUIApplication) {
        // Keep persisted drafts within a test (including a relaunch), never across cases.
        app.launchEnvironment["POCKETPI_TEST_DRAFT_STORE"] = UUID().uuidString
        app.launchEnvironment["POCKETPI_TEST_SOFTWARE_KEYBOARD"] = "1"
        app.launchArguments += ["-currentFolder","workspace"]
        app.launch()
        let editor = app.textViews["composer"].firstMatch
        if !editor.waitForExistence(timeout:12) { openSection("Chat",in:app) }
        focusComposer(app)
    }
}

final class PocketPiTests: XCTestCase {
    private func rendered(_ text:String,in app:XCUIApplication,id:String = "assistant-output") -> XCUIElement {
        app.descendants(matching:.any).matching(NSPredicate(format:"identifier == %@ AND (value CONTAINS %@ OR label CONTAINS %@)",id,text,text)).firstMatch
    }
    private func launchChat(_ app:XCUIApplication,fresh:Bool = false) {
        openChatScreen(app)
        let pill = app.buttons["Choose model"].firstMatch
        let available = NSPredicate { _,_ in pill.exists && (pill.value as? String)?.contains(", ") == true }
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:available,object:nil)],timeout:170),.completed,app.debugDescription)
        if fresh {
            let start = app.buttons["new-chat-toolbar"].firstMatch
            let ready = NSPredicate(format:"exists == true AND enabled == true AND hittable == true")
            XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:ready,object:start)],timeout:120),.completed,app.debugDescription)
            start.tap()
            let editor = app.textViews["composer"].firstMatch
            let empty = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
                // An empty draft shows Dictate in place of Send.
                let send = app.buttons["Send message"].firstMatch
                return start.isEnabled && editor.exists && (editor.value as? String ?? "").isEmpty && !(send.exists && send.isEnabled)
            },object:nil)
            XCTAssertEqual(XCTWaiter.wait(for:[empty],timeout:30),.completed,app.debugDescription)
            focusComposer(app)
        }
    }
    private func openSettings(_ app:XCUIApplication) {
        let sidebar = app.buttons["settings-sidebar"].firstMatch
        if sidebar.exists && sidebar.isHittable { sidebar.tap(); return }
        app.buttons["Chat actions"].firstMatch.tap()
        app.buttons["Settings"].firstMatch.tap()
    }
    private func scrollToControl(_ control:XCUIElement,in app:XCUIApplication,anchor:XCUIElement) {
        // Stay within the actual collection, especially for a keyboard-sized
        // iPad popover. Gestures outside it would dismiss it and type into chat.
        XCTAssertTrue(anchor.waitForExistence(timeout:10),app.debugDescription)
        let point = CGPoint(x:anchor.frame.midX,y:anchor.frame.midY)
        let visible = app.collectionViews.allElementsBoundByIndex.map { $0.frame.intersection(app.frame) }
        let frame = visible.filter { $0.contains(point) }.min { $0.width < $1.width } ?? app.frame
        let top = app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:point.x-app.frame.minX,dy:frame.minY-app.frame.minY+frame.height*0.35))
        let bottom = top.withOffset(CGVector(dx:0,dy:min(240,frame.height*0.32)))
        for _ in 0..<8 {
            if control.exists && control.isHittable { return }
            bottom.press(forDuration:0.08,thenDragTo:top,withVelocity:.slow,thenHoldForDuration:0.15)
        }
    }
    private func flip(_ toggle:XCUIElement,in app:XCUIApplication) {
        if !toggle.isHittable || toggle.frame.midY > app.frame.height-80 { app.swipeUp() }
        toggle.coordinate(withNormalizedOffset:CGVector(dx:0.91,dy:0.5)).tap()
    }
    private func selectTestModel(in app:XCUIApplication) {
        let pill = app.buttons["Choose model"].firstMatch
        guard (pill.value as? String)?.localizedCaseInsensitiveContains("offline-test") != true else { return }
        pill.tap()
        waitForTap(app.buttons["models-provider-fixture"].firstMatch)
        waitForTap(app.buttons["model-fixture/offline-test"].firstMatch)
        let switched = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS[c] 'offline-test'"),object:pill)
        XCTAssertEqual(XCTWaiter.wait(for:[switched],timeout:60),.completed,app.debugDescription)
    }
    private func filesItem(_ name:String,in app:XCUIApplication,timeout:TimeInterval = 12) -> XCUIElement? {
        let query = app.cells.matching(NSPredicate(format:"label BEGINSWITH[c] %@",name))
        let first = query.firstMatch
        guard first.waitForExistence(timeout:timeout) else { return nil }
        if first.isHittable { return first }
        return query.allElementsBoundByIndex.first { $0.isHittable }
    }
    private func openFilesContainer(_ name:String,containing item:String,in app:XCUIApplication) throws {
        let nav = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        let picker = app.descendants(matching:.any).matching(NSPredicate(format:"identifier == 'File View' OR identifier == 'Browse View (Picker)' OR identifier BEGINSWITH 'DOC.browsingRoot'")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:25),app.debugDescription)
        func cell(_ prefix:String) -> XCUIElement {
            app.cells.matching(NSPredicate(format:"label BEGINSWITH[c] %@",prefix)).firstMatch
        }
        func visible(_ element:XCUIElement) -> Bool { element.exists && element.isHittable }
        let browse = app.buttons["Browse"].firstMatch
        let location = cell("On My i")
        let back = nav.buttons["BackButton"].firstMatch
        let history = app.buttons["DOC.navBarButton.backInHistory"].firstMatch
        let folder = cell(name)
        let marker = cell(item)
        let title = nav.buttons[name + ", Actions Menu"].firstMatch
        var openedBrowse = false
        var openedLocation = false
        // Browse may restore a directory inside another app instead of showing Locations.
        for _ in 0..<9 {
            if visible(title) || visible(marker) { return }
            if visible(folder) {
                folder.tap()
                XCTAssertNotNil(filesItem(item,in:app,timeout:25),app.debugDescription)
                return
            }
            if !openedBrowse && visible(browse) && !browse.isSelected {
                openedBrowse = true
                browse.tap()
            } else if !openedLocation && visible(location) {
                openedLocation = true
                location.tap()
            } else if visible(back) { back.tap() }
            else if visible(history) { history.tap() }
            else if !openedBrowse && visible(browse) {
                openedBrowse = true
                browse.tap()
            }
            // Let the restored directory publish its listings before moving back another level.
            let listed = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
                visible(marker) || visible(folder)
            },object:nil)
            _ = XCTWaiter.wait(for:[listed],timeout:4)
        }
        XCTFail("Files did not reach the directory containing " + item + "\n" + app.debugDescription)
    }
    private func terminal(in app:XCUIApplication) -> XCUIElement {
        openSection("Terminal",in:app)
        let screen = app.descendants(matching:.any)["terminal-screen"].firstMatch
        let prompt = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            guard screen.exists, let value = screen.value as? String else { return false }
            return value.contains("#") || value.contains("$")
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[prompt],timeout:170),.completed,app.debugDescription)
        screen.tap()
        let keys = app.buttons["terminal-hide-keyboard"].firstMatch
        let keyboardReady = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND hittable == true"),object:keys)
        XCTAssertEqual(XCTWaiter.wait(for:[keyboardReady],timeout:12),.completed,app.debugDescription)
        return screen
    }
    private func expectTerminal(_ text:String,on screen:XCUIElement,in app:XCUIApplication) {
        let output = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS %@",text),object:screen)
        XCTAssertEqual(XCTWaiter.wait(for:[output],timeout:60),.completed,app.debugDescription)
    }
    private func capture(_ app:XCUIApplication,_ name:String) {
        let shot = XCTAttachment(screenshot:app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    private func rotateChat(_ app:XCUIApplication,to orientation:UIDeviceOrientation) {
        let window = app.windows.firstMatch
        let landscape = orientation.isLandscape
        if (window.frame.width > window.frame.height) != landscape { XCUIDevice.shared.orientation = orientation }
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            let frame = window.frame
            return !frame.isEmpty && (frame.width > frame.height) == landscape
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:15),.completed,app.debugDescription)
    }

    func testPiProviderSelectionAndShellCommand() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app,fresh:true)
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        if tablet { rotateChat(app,to:.portrait) }
        let picker = app.buttons["Choose model"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:30))
        if tablet {
            capture(app,"Portrait chat")
            picker.tap()
            let portraitModels = app.navigationBars["Models"].firstMatch
            XCTAssertTrue(portraitModels.waitForExistence(timeout:15),app.debugDescription)
            waitForTap(app.buttons["close-sheet"].firstMatch)
            let closed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:portraitModels)
            XCTAssertEqual(XCTWaiter.wait(for:[closed],timeout:10),.completed,app.debugDescription)
            rotateChat(app,to:.landscapeLeft)
            if !app.buttons["Folders"].firstMatch.exists { revealSidebar(app) }
            XCTAssertTrue(app.buttons["Folders"].firstMatch.waitForExistence(timeout:10))
        }
        focusComposer(app)
        capture(app,"Chat")
        picker.tap()
        let provider = app.buttons["models-provider-fixture"].firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout:60),app.debugDescription)
        XCTAssertTrue(provider.label.contains("Workbench"),provider.label)
        provider.tap()
        let model = app.buttons["model-fixture/offline-test"]
        if !model.waitForExistence(timeout:8) {
            let search = app.searchFields["Search models"].firstMatch
            if search.exists { search.tap(); search.typeText("offline-test") }
        }
        capture(app,"Models")
        XCTAssertTrue(model.waitForExistence(timeout:60), app.debugDescription)
        if tablet {
            XCTAssertLessThan(model.frame.width,app.frame.width * 0.65)
            // Opening a popover may move its source when the software keyboard retracts.
            XCTAssertLessThan(model.frame.midY,picker.frame.midY)
        }
        model.tap()
        let composer = app.textViews["composer"].firstMatch
        focusComposer(app)
        app.textViews["composer"].firstMatch.typeText("Write result.txt.")
        dragThroughKeyboard(from:composer,in:app)
        XCTAssertEqual(composer.value as? String,"Write result.txt.")
        capture(app,"Draft after keyboard dismissal")
        app.buttons["Send message"].tap()
        XCTAssertTrue(rendered("Finished.",in:app).waitForExistence(timeout:120), app.debugDescription)
        let code = rendered("let proof = 42",in:app,id:"code-output")
        XCTAssertTrue(code.waitForExistence(timeout:8),app.debugDescription)
        // A horizontal swipe inside the reply must neither move it nor reveal Chats.
        let initial = code.frame
        let origin = code.coordinate(withNormalizedOffset:CGVector(dx:0.2,dy:0.5))
        origin.press(forDuration:0.01,thenDragTo:origin.withOffset(CGVector(dx:initial.width*0.7,dy:0)))
        XCTAssertEqual(code.frame.minX,initial.minX,accuracy:1)
        XCTAssertTrue(code.isHittable,app.debugDescription)
        let write = app.descendants(matching:.any)["tool-write"].firstMatch
        XCTAssertTrue(write.waitForExistence(timeout:8))
        write.tap()
        app.buttons["activity-step-file1"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Copy result"].firstMatch.waitForExistence(timeout:5),app.debugDescription)
        write.tap()
        let shell = terminal(in:app)
        shell.typeText("saved=41; tty; cat result.txt\n")
        expectTerminal("Pi wrote this.",on:shell,in:app)
        expectTerminal("/dev/pts/",on:shell,in:app)
        shell.typeText("sleep 600\n")
        app.buttons["terminal-key-Control"].firstMatch.tap()
        shell.typeText("c")
        shell.typeText("echo signal-status=$?\n")
        expectTerminal("signal-status=130",on:shell,in:app)
        shell.typeText("echo $((saved+1))\n")
        expectTerminal("42",on:shell,in:app)
        app.buttons["terminal-hide-keyboard"].firstMatch.tap()
        openSection("Chat",in:app)
        let resumed = terminal(in:app)
        resumed.typeText("echo $((saved+8))\n")
        expectTerminal("49",on:resumed,in:app)
        resumed.typeText("echo ARRO-X")
        app.buttons["terminal-key-Left arrow"].tap()
        resumed.typeText("W\n")
        expectTerminal("ARRO-WX",on:resumed,in:app)
        resumed.typeText("exit 7\n")
        XCTAssertTrue(app.staticTexts["Shell ended with status 7."].waitForExistence(timeout:15),app.debugDescription)
        app.buttons["Restart Shell"].firstMatch.tap()
        let restarted = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS '#'"),object:resumed)
        XCTAssertEqual(XCTWaiter.wait(for:[restarted],timeout:30),.completed,app.debugDescription)
        openSection("Chat",in:app)
        XCTAssertTrue(rendered("Finished.",in:app).waitForExistence(timeout:10),app.debugDescription)
    }

    func testPiSharedBrowserAndSearch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        launchChat(app,fresh:true)
        if tablet { rotateChat(app,to:.landscapeLeft) }
        let keyboard = app.keyboards.firstMatch
        let composer = app.textViews["composer"].firstMatch
        focusComposer(app)
        composer.typeText("Browse the fixture.")
        dragThroughKeyboard(from:composer,in:app)
        app.buttons["Send message"].tap()
        let visibleRow = rendered("Browser verified.",in:app)
        XCTAssertTrue(visibleRow.waitForExistence(timeout:160),app.debugDescription)
        let scroll = app.scrollViews["chat-transcript"].firstMatch
        XCTAssertTrue(scroll.exists)
        let from = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.55,dy:0.40))
        from.press(forDuration:0.10,thenDragTo:from.withOffset(CGVector(dx:0,dy:110)),withVelocity:.slow,thenHoldForDuration:0.25)
        XCTAssertTrue(visibleRow.frame.intersects(scroll.frame))
        let before = visibleRow.frame.minY
        capture(app,"Chat")
        openSection("Browser",in:app)
        XCTAssertTrue(app.webViews.staticTexts["Browser proof"].firstMatch.waitForExistence(timeout:30), app.debugDescription)
        capture(app,"Shared browser")
        let address = app.textFields["Website Address"].firstMatch
        address.tap()
        address.typeText("/unsent")
        let addressDraft = address.value as? String
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:8))
        // A short drag above the keyboard must not commit or discard the address.
        let page = app.webViews.firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.55,dy:0.2))
        page.press(forDuration:0.08,thenDragTo:page.withOffset(CGVector(dx:0,dy:60)))
        XCTAssertTrue(keyboard.exists)
        XCTAssertEqual(address.value as? String,addressDraft)
        dragThroughKeyboard(from:app.webViews.firstMatch,in:app)
        XCTAssertEqual(address.value as? String,addressDraft)
        XCTAssertTrue(app.webViews.staticTexts["Browser proof"].firstMatch.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertTrue(app.buttons["Folders"].firstMatch.isHittable, "An agent action captured the keyboard.")
        openSection("Chat",in:app)
        XCTAssertTrue(visibleRow.frame.intersects(scroll.frame),app.debugDescription)
        XCTAssertEqual(visibleRow.frame.minY,before,accuracy:28,"Returning from Browser moved the chat.")
        focusComposer(app); app.textViews["composer"].firstMatch.typeText("Search the index.")
        app.buttons["Send message"].tap()
        XCTAssertTrue(rendered("Native search verified.",in:app).waitForExistence(timeout:90),app.debugDescription)
        if keyboard.exists { dragThroughKeyboard(from:composer,in:app) }
        let settled = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:app.buttons["Stop"].firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for:[settled],timeout:45),.completed,app.debugDescription)
        let searchActivity = app.buttons["tool-web_search"].firstMatch
        if searchActivity.frame.maxY >= composer.frame.minY {
            let end = scroll.coordinate(withNormalizedOffset:CGVector(dx:0.65,dy:0.39))
            end.withOffset(CGVector(dx:0,dy:180)).press(forDuration:0.1,thenDragTo:end)
        }
        XCTAssertEqual(searchActivity.value as? String,"Collapsed")
        XCTAssertFalse(app.buttons["activity-step-search1"].exists)
        searchActivity.tap()
        let firstQuery = app.buttons["activity-step-search1"].firstMatch
        XCTAssertTrue(firstQuery.waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons["activity-step-search2"].exists)
        XCTAssertTrue(app.buttons["activity-step-index-proof"].exists,app.debugDescription)
        firstQuery.tap()
        XCTAssertTrue(app.buttons["source-https://example.org/search-proof"].firstMatch.waitForExistence(timeout:5))
        capture(app,"Search activity")
        searchActivity.tap()
        let sources = app.buttons["reply-sources"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout:6))
        XCTAssertTrue(sources.label.contains("1 source"),sources.label)
        sources.tap()
        XCTAssertTrue(app.navigationBars["Search Sources"].waitForExistence(timeout:6))
        XCTAssertEqual(app.buttons.matching(identifier:"source-https://example.org/search-proof").count,1)
        capture(app,"Reply sources")
        if app.navigationBars["Search Sources"].buttons["close-sheet"].firstMatch.isHittable {
            app.navigationBars["Search Sources"].buttons["close-sheet"].firstMatch.tap()
        } else {
            app.coordinate(withNormalizedOffset:CGVector(dx:0.04,dy:0.5)).tap()
        }
        openSection("Browser",in:app)
        XCTAssertTrue(app.webViews.staticTexts["Browser proof"].firstMatch.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertEqual(address.value as? String,addressDraft,"Switching to chat discarded the unsent URL.")
        app.webViews.links["Page details"].firstMatch.tap()
        let changedAddress = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value ENDSWITH %@", "#details"),object:address)
        XCTAssertEqual(XCTWaiter.wait(for:[changedAddress],timeout:8),.completed,"The address field did not follow the page navigation.")
        openSection("Chat",in:app)
        if tablet {
            revealSidebar(app)
            let search = app.searchFields["Search Chats"].firstMatch
            XCTAssertTrue(search.waitForExistence(timeout:8))
            search.tap()
            search.typeText("fixture\n")
            let saved = app.buttons.matching(NSPredicate(format:"label CONTAINS[c] %@", "Browse the fixture")).firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout:12),app.debugDescription)
            saved.press(forDuration:1)
            waitForTap(app.buttons["Pin"].firstMatch)
            let cancel = app.buttons["Cancel"].firstMatch
            if cancel.exists && cancel.isHittable { cancel.tap() }
            else {
                let clear = search.buttons.firstMatch
                if clear.exists && clear.isHittable { clear.tap() }
                else { search.tap(); search.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:7)) }
            }
            XCTAssertTrue(app.staticTexts["Pinned"].firstMatch.waitForExistence(timeout:6),app.debugDescription)
            capture(app,"Session sidebar")
        }
    }

    func testPiCommandsAndSearchInsertion() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        launchChat(app,fresh:true)
        if tablet { rotateChat(app,to:.landscapeLeft) }
        let composer = app.textViews["composer"].firstMatch
        if app.keyboards.firstMatch.exists { dragThroughKeyboard(from:composer,in:app) }
        let add = app.buttons["Add to Message"].firstMatch
        waitForTap(add)
        app.buttons["Skills and Commands"].firstMatch.tap()
        let commandBar = app.navigationBars["Skills and Commands"].firstMatch
        XCTAssertTrue(commandBar.waitForExistence(timeout:15),app.debugDescription)
        if tablet {
            XCTAssertLessThan(commandBar.frame.width,app.frame.width * 0.65)
            XCTAssertLessThan(commandBar.frame.midY,add.frame.midY)
        }
        let commandSearch = app.searchFields["Search commands"].firstMatch
        commandSearch.tap()
        commandSearch.typeText("check-project")
        let command = app.buttons["pi-command-check-project"]
        XCTAssertTrue(command.waitForExistence(timeout:10),app.debugDescription)
        capture(app,"Commands")
        command.tap()
        let inserted = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value BEGINSWITH '/check-project'"),object:composer)
        XCTAssertEqual(XCTWaiter.wait(for:[inserted],timeout:10),.completed,app.debugDescription)
        add.tap()
        app.buttons["Search the Web"].firstMatch.tap()
        let query = app.searchFields["Search the web"].firstMatch
        XCTAssertTrue(query.waitForExistence(timeout:8),app.debugDescription)
        query.tap(); query.typeText("PocketPi native search\n")
        let hit = app.buttons["Add Search proof to message"].firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout:25),app.debugDescription)
        hit.tap()
        XCTAssertTrue(app.buttons["Added to message"].firstMatch.waitForExistence(timeout:8),app.debugDescription)
        let close = app.buttons["close-sheet"].firstMatch
        if !tablet && !close.isHittable {
            let cancel = app.buttons["Cancel"].firstMatch
            if cancel.exists && cancel.isHittable { cancel.tap() }
        }
        if close.exists && close.isHittable { close.tap() }
        else if tablet { app.coordinate(withNormalizedOffset:CGVector(dx:0.04,dy:0.5)).tap() }
        else { app.navigationBars.firstMatch.swipeDown() }
        let linked = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS 'https://example.org/search-proof'"),object:composer)
        XCTAssertEqual(XCTWaiter.wait(for:[linked],timeout:10),.completed,app.debugDescription)
    }

    // Closing or revealing a secure field can bring up the system's
    // password-saving prompt. Never let the simulator store a fixture key.
    private func declineSavingTestKey(_ app:XCUIApplication) {
        let decline = app.buttons["Not Now"].firstMatch
        if decline.waitForExistence(timeout:3), decline.isHittable {
            decline.tap()
            XCTAssertTrue(decline.waitForNonExistence(timeout:10),app.debugDescription)
        }
    }

    func testProviderManagementAndSettings() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        openChatScreen(app)
        let picker = app.buttons["Choose model"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:20))
        picker.tap()
        let label = app.staticTexts["provider-status"].firstMatch
        if label.waitForExistence(timeout:2) {
            let center = app.navigationBars["Models"].frame.midX
            XCTAssertEqual(label.frame.midX,center,accuracy:3)
            let spinner = app.descendants(matching:.any)["provider-spinner"].firstMatch
            if spinner.exists { XCTAssertEqual(spinner.frame.midX,center,accuracy:3) }
            capture(app,"Centered model loading")
        }
        waitForTap(app.buttons["manage-providers"].firstMatch)
        let add = app.buttons["add-provider"].firstMatch
        let ready = NSPredicate(format:"exists == true AND enabled == true")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:ready,object:add)],timeout:120),.completed,app.debugDescription)
        add.tap()
        app.buttons["OpenAI-compatible endpoint"].firstMatch.tap()
        let identifier = app.textFields["endpoint-id"].firstMatch
        identifier.tap(); identifier.typeText("ui-check")
        let base = app.textFields["endpoint-base-url"].firstMatch
        base.tap(); base.typeText("http://127.0.0.1:18397/v1")
        let key = app.secureTextFields["endpoint-key"].firstMatch
        key.tap(); key.typeText("fixture-only")
        let saveProvider = app.buttons["save-provider"].firstMatch
        saveProvider.tap()
        XCTAssertTrue(app.descendants(matching:.any)["provider-error"].firstMatch.waitForExistence(timeout:16),app.debugDescription)
        declineSavingTestKey(app)
        flip(app.switches["Show API Key"].firstMatch,in:app)
        let visibleKey = app.textFields["endpoint-key"].firstMatch
        XCTAssertTrue(visibleKey.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertEqual(visibleKey.value as? String,"fixture-only")
        declineSavingTestKey(app)
        waitForTap(app.buttons["clear-entered-key"].firstMatch)
        waitForTap(visibleKey)
        visibleKey.typeText("fixture-only-key")
        XCTAssertEqual(visibleKey.value as? String,"fixture-only-key")
        // Save checks the connection and, when it passes with one model, saves in the same tap.
        saveProvider.tap()
        declineSavingTestKey(app)
        let saved = app.buttons["provider-ui-check"].firstMatch
        if !saved.waitForExistence(timeout:16) {
            XCTAssertTrue(app.descendants(matching:.any)["provider-connection"].firstMatch.exists,app.debugDescription)
            saveProvider.tap()
            XCTAssertTrue(saved.waitForExistence(timeout:12),app.debugDescription)
        }
        XCTAssertTrue(app.buttons["provider-fixture"].firstMatch.exists)
        waitForTap(saved)
        let remove = app.buttons["remove-provider"].firstMatch
        let idField = app.textFields["endpoint-id"].firstMatch
        XCTAssertTrue(idField.waitForExistence(timeout:15),app.debugDescription)
        scrollToControl(remove,in:app,anchor:idField)
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:ready,object:remove)],timeout:160),.completed,app.debugDescription)
        waitForTap(remove)
        waitForTap(app.buttons["Remove"].firstMatch)
        XCTAssertTrue(app.buttons["provider-fixture"].firstMatch.waitForExistence(timeout:10))
        XCTAssertFalse(saved.exists)
        app.navigationBars["Providers"].buttons["close-sheet"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout:8),app.debugDescription)
        if app.navigationBars["Models"].buttons["close-sheet"].firstMatch.isHittable {
            app.navigationBars["Models"].buttons["close-sheet"].firstMatch.tap()
        } else {
            app.coordinate(withNormalizedOffset:CGVector(dx:0.04,dy:0.5)).tap()
        }
        openSettings(app)
        let retry = app.switches["retry-enabled"].firstMatch
        scrollToControl(retry,in:app,anchor:app.navigationBars["Settings"].firstMatch)
        XCTAssertTrue(retry.waitForExistence(timeout:8),app.debugDescription)
        if retry.value as? String != "0" { flip(retry,in:app) }
        XCTAssertEqual(retry.value as? String,"0")
        let editedRetry = retry.value as? String
        capture(app,"Settings")
        app.navigationBars["Settings"].buttons["close-sheet"].tap()
        openSettings(app)
        scrollToControl(retry,in:app,anchor:app.navigationBars["Settings"].firstMatch)
        XCTAssertEqual(retry.value as? String,editedRetry)
        app.navigationBars["Settings"].buttons["close-sheet"].tap()
    }

    func testRetryPiAfterWorkerExitKeepsDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app,fresh:true)
        let composer = app.textViews["composer"].firstMatch
        let send = app.buttons["Send message"].firstMatch
        focusComposer(app)
        app.textViews["composer"].firstMatch.typeText("/stop-test-worker")
        send.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(app.buttons["Restart Pi"].firstMatch.waitForExistence(timeout:45),app.debugDescription)
        XCTAssertFalse(alert.exists)
        focusComposer(app)
        app.textViews["composer"].firstMatch.typeText("Resume this draft")
        XCTAssertFalse(send.isEnabled)
        app.buttons["Restart Pi"].firstMatch.tap()
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:send)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:160),.completed,app.debugDescription)
        XCTAssertEqual(composer.value as? String,"Resume this draft")
    }

    func testRestoredModelAndMoreModels() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app)
        let pill = app.buttons["Choose model"].firstMatch
        pill.tap()
        waitForTap(app.buttons["models-provider-google"].firstMatch)
        let current = app.buttons["model-google/gemini-4-neon"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout:8),app.debugDescription)
        let oldID = "model-google/gemini-3.1-pro-preview"
        let existing = app.buttons[oldID].firstMatch
        let listedAsPreferred = existing.exists
        if listedAsPreferred { XCTAssertTrue(app.staticTexts["Suggested"].exists) }
        capture(app,"Google releases")
        let googleArchive = app.buttons["more-models"].firstMatch
        scrollToControl(googleArchive,in:app,anchor:current)
        XCTAssertTrue(googleArchive.waitForExistence(timeout:5),app.debugDescription)
        if !listedAsPreferred { waitForTap(googleArchive) }
        let older = app.buttons[oldID].firstMatch
        let providerSearch = app.searchFields.firstMatch
        if !older.exists && providerSearch.exists { providerSearch.tap(); providerSearch.typeText("gemini-3.1-pro-preview") }
        XCTAssertTrue(older.waitForExistence(timeout:8),app.debugDescription)
        older.tap()
        let switched = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS[c] %@","Gemini 3.1 Pro"),object:pill)
        XCTAssertEqual(XCTWaiter.wait(for:[switched],timeout:45),.completed,app.debugDescription)
        pill.tap()
        let provider = app.buttons["models-provider-fixture"].firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout:120),app.debugDescription)
        provider.tap()
        let more = app.buttons["more-models"].firstMatch
        let archived = app.buttons["model-fixture/legacy-1"].firstMatch
        if !archived.waitForExistence(timeout:2) { waitForTap(more) }
        XCTAssertTrue(archived.waitForExistence(timeout:8),app.debugDescription)
        waitForTap(archived)
        let selected = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS[c] %@","legacy-1"),object:pill)
        XCTAssertEqual(XCTWaiter.wait(for:[selected],timeout:45),.completed,app.debugDescription)
        app.terminate()
        app.launch()
        focusComposer(app)
        let restored = XCTNSPredicateExpectation(predicate:NSPredicate(format:"value CONTAINS[c] %@","legacy-1"),object:pill)
        XCTAssertEqual(XCTWaiter.wait(for:[restored],timeout:180),.completed,app.debugDescription)
        let newChat = app.buttons["new-chat-toolbar"].firstMatch
        let enabled = NSPredicate(format:"exists == true AND enabled == true AND hittable == true")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:enabled,object:newChat)],timeout:90),.completed,app.debugDescription)
        newChat.tap()
        XCTAssertTrue(app.staticTexts["What would you like to build?"].waitForExistence(timeout:60),app.debugDescription)
        let composer = app.descendants(matching:.any)["composer"].firstMatch
        focusComposer(app); app.textViews["composer"].firstMatch.typeText("Model identity")
        app.buttons["Send message"].tap()
        XCTAssertTrue(rendered("Serving legacy-1",in:app).waitForExistence(timeout:90),app.debugDescription)
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:enabled,object:newChat)],timeout:30),.completed,app.debugDescription)
        newChat.tap()
        XCTAssertTrue(app.staticTexts["What would you like to build?"].waitForExistence(timeout:25))
        // iPhone keeps the chat list in a drawer opened from the chat's top-left button.
        if UIDevice.current.userInterfaceIdiom != .pad { app.buttons["open-chats"].firstMatch.tap() }
        else {
            if app.keyboards.firstMatch.exists { dragThroughKeyboard(from:composer,in:app) }
            revealSidebar(app)
        }
        let savedChat = app.buttons["Model identity"].firstMatch
        XCTAssertTrue(savedChat.waitForExistence(timeout:15),app.debugDescription)
        capture(app,"Chat picker")
        waitForTap(savedChat)
        XCTAssertTrue(app.textViews["composer"].firstMatch.waitForExistence(timeout:3))
        let reply = rendered("Serving legacy-1",in:app)
        XCTAssertTrue(reply.waitForExistence(timeout:30),app.debugDescription)
        reply.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:20,dy:10)).press(forDuration:1)
        let copy = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@","Copy")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout:6),app.debugDescription)
        capture(app,"Native reply selection")
        copy.tap()
        composer.tap()
        composer.coordinate(withNormalizedOffset:CGVector(dx:0.15,dy:0.5)).press(forDuration:1)
        let paste = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@","Paste")).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout:6),app.debugDescription)
        paste.tap()
        XCTAssertEqual(composer.value as? String,"Serving")
        pill.tap(); waitForTap(provider)
        waitForTap(app.buttons["model-fixture/offline-test"].firstMatch)
    }

    func testSelectedPhotosReachPi() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app,fresh:true)
        let ready = NSPredicate(format:"enabled == true AND exists == true")
        let fresh = app.buttons["new-chat-toolbar"].firstMatch
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:ready,object:fresh)],timeout:160),.completed,app.debugDescription)
        fresh.tap()
        let add = app.buttons["Add to Message"].firstMatch
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:ready,object:add)],timeout:60),.completed,app.debugDescription)
        selectTestModel(in:app)
        for caption in ["","Caption proof"] {
            if !caption.isEmpty {
                focusComposer(app)
                waitForTap(app.buttons["Choose model"].firstMatch)
                waitForTap(app.buttons["models-provider-fixture"].firstMatch)
                let utility = app.buttons["model-fixture/utility-1"].firstMatch
                if !utility.waitForExistence(timeout:2) { waitForTap(app.buttons["more-models"].firstMatch) }
                waitForTap(utility)
            }
            waitForTap(add)
            app.buttons["Photo Library"].firstMatch.tap()
            pickPhoto(in:app)
            if !caption.isEmpty {
                let composer = app.descendants(matching:.any)["composer"].firstMatch
                focusComposer(app); app.textViews["composer"].firstMatch.typeText(caption)
                expectText(caption,in:composer)
                XCTAssertTrue(app.buttons["remove-photo"].exists)
                let changeModel = app.buttons["photo-needs-model"].firstMatch
                XCTAssertTrue(changeModel.waitForExistence(timeout:15),app.debugDescription)
                XCTAssertFalse(app.buttons["Send message"].isEnabled)
                changeModel.tap()
                waitForTap(app.buttons["models-provider-fixture"].firstMatch)
                let compatible = app.buttons["model-fixture/offline-test"].firstMatch
                XCTAssertTrue(compatible.waitForExistence(timeout:10))
                XCTAssertFalse(app.buttons["model-fixture/utility-1"].exists)
                compatible.tap()
                XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:ready,object:app.buttons["Send message"].firstMatch)],timeout:15),.completed)
            }
            capture(app,"Photo composer")
            app.buttons["Send message"].tap()
            XCTAssertTrue(rendered(caption.isEmpty ? "Photo received." : "Caption and photo received.",in:app).waitForExistence(timeout:120),app.debugDescription)
        }
        capture(app,"Photo chat")
    }

    func testCancelAndConfirmNewChatPreservesTheDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app,fresh:true)
        let composer = app.textViews["composer"].firstMatch
        let newChat = app.buttons["new-chat-toolbar"].firstMatch
        let enabled = NSPredicate(format:"exists == true AND enabled == true")
        focusComposer(app); app.textViews["composer"].firstMatch.typeText("/confirm-next-chat")
        app.buttons["Send message"].tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:enabled,object:newChat)],timeout:30),.completed)
        let original = "Keep this draft in the current chat"
        focusComposer(app); app.textViews["composer"].firstMatch.typeText(original)
        newChat.tap()
        let confirmation = app.alerts["Start the test conversation?"]
        XCTAssertTrue(confirmation.waitForExistence(timeout:20),app.debugDescription)
        confirmation.buttons["Cancel"].tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:enabled,object:newChat)],timeout:20),.completed)
        XCTAssertEqual(composer.value as? String,original)
        XCTAssertTrue(app.buttons["Send message"].isEnabled)
        newChat.tap()
        XCTAssertTrue(confirmation.waitForExistence(timeout:20),app.debugDescription)
        confirmation.buttons["Continue"].tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:enabled,object:newChat)],timeout:30),.completed)
        XCTAssertFalse((composer.value as? String ?? "").contains(original))
        let send = app.buttons["Send message"].firstMatch
        XCTAssertFalse(send.exists && send.isEnabled)
        XCTAssertTrue(app.buttons["dictate"].exists)
    }

    private func pickPhoto(in app:XCUIApplication) {
        let asset = app.images.matching(NSPredicate(format:"label BEGINSWITH[c] 'Photo,' OR label BEGINSWITH[c] 'Screenshot,' OR label BEGINSWITH[c] 'Image,'")).firstMatch
        let preview = app.buttons["remove-photo"].firstMatch
        let confirm = app.buttons.matching(NSPredicate(format:"identifier == 'Add' OR label == 'Add'")).firstMatch
        func readyToAdd() -> Bool {
            confirm.exists && confirm.isEnabled && confirm.isHittable
        }
        XCTAssertTrue(asset.waitForExistence(timeout:60),app.debugDescription)

        // The remote picker can expose its grid before it accepts its first tap.
        // Repeat only while Photos still displays the asset with no selection.
        for _ in 0..<3 {
            if preview.exists || !asset.exists { break }
            if asset.isSelected {
                waitForTap(confirm)
                break
            }
            if asset.isHittable {
                asset.tap()
            } else {
                // Some iPads expose a visible image with no accessibility hit point.
                let center = CGPoint(x:asset.frame.midX,y:asset.frame.midY)
                let window = app.frame
                XCTAssertTrue(window.contains(center),app.debugDescription)
                app.coordinate(withNormalizedOffset:.zero)
                    .withOffset(CGVector(dx:center.x-window.minX,dy:center.y-window.minY)).tap()
            }
            let transitioned = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
                preview.exists || !asset.exists || asset.isSelected || readyToAdd()
            },object:app)
            if XCTWaiter.wait(for:[transitioned],timeout:6) == .completed {
                if !preview.exists && asset.exists { waitForTap(confirm) }
                break
            }
        }
        XCTAssertTrue(preview.waitForExistence(timeout:25),app.debugDescription)
    }

    func testLongDraftKeepsInlineFocusAndText() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app,fresh:true)
        let inline = app.textViews["composer"].firstMatch
        focusComposer(app)
        let short = "One\nTwo\nThree\nFour\nFive\nSix"
        app.textViews["composer"].firstMatch.typeText(short)
        expectText(short,in:inline)
        app.textViews["composer"].firstMatch.typeText("\nSeven")
        let expected = short + "\nSeven"
        expectText(expected,in:inline)
        XCTAssertFalse(app.textViews["full-message-editor"].exists)
        app.buttons["Add to Message"].firstMatch.tap()
        app.buttons["Search the Web"].firstMatch.tap()
        let query = app.searchFields["Search the web"].firstMatch
        query.tap(); query.typeText("PocketPi native search\n")
        let hit = app.buttons["Add Search proof to message"].firstMatch
        XCTAssertTrue(hit.waitForExistence(timeout:25),app.debugDescription)
        hit.tap()
        if app.buttons["close-sheet"].firstMatch.isHittable { app.buttons["close-sheet"].firstMatch.tap() }
        else { app.coordinate(withNormalizedOffset:CGVector(dx:0.04,dy:0.5)).tap() }
        XCTAssertTrue(inline.waitForExistence(timeout:12),app.debugDescription)
        XCTAssertEqual(inline.value as? String,expected + " https://example.org/search-proof")
    }

    func testIdleBackgroundLocationRequiresOptInAndCanBeStopped() {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app)
        openSettings(app)
        app.buttons["Background Activity"].firstMatch.tap()
        let mode = app.buttons["background-location-mode"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout:10),app.debugDescription)
        mode.tap()
        app.buttons["Always, Including Idle"].firstMatch.tap()
        let active = app.descendants(matching:.any).matching(NSPredicate(format:"label == 'Receiving location updates'")).firstMatch
        XCTAssertTrue(active.waitForExistence(timeout:30),app.debugDescription)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(active.waitForExistence(timeout:10),app.debugDescription)
        mode.tap()
        app.buttons["Off"].firstMatch.tap()
        let stopped = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:active)
        XCTAssertEqual(XCTWaiter.wait(for:[stopped],timeout:10),.completed,app.debugDescription)
        mode.tap()
        app.buttons["During Tasks"].firstMatch.tap()
        XCTAssertFalse(active.exists,app.debugDescription)
    }

    func testTurnInBackground() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app)
        let newChat = app.buttons["new-chat-toolbar"].firstMatch
        let available = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true"),object:newChat)
        XCTAssertEqual(XCTWaiter.wait(for:[available],timeout:90),.completed,app.debugDescription)
        newChat.tap()
        XCTAssertTrue(app.staticTexts["What would you like to build?"].waitForExistence(timeout:60),app.debugDescription)
        selectTestModel(in:app)
        openSettings(app)
        app.buttons["Background Activity"].firstMatch.tap()
        let policy = app.buttons["background-location-mode"].firstMatch
        XCTAssertTrue(policy.waitForExistence(timeout:8),app.debugDescription)
        policy.tap()
        app.buttons["During Tasks"].firstMatch.tap()
        if #available(iOS 26,*) {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH 'Your device manages active tasks'")).firstMatch.exists)
        }
        app.navigationBars["Background Activity"].buttons.element(boundBy:0).tap()
        app.navigationBars["Settings"].buttons["close-sheet"].tap()
        focusComposer(app)
        app.textViews["composer"].firstMatch.typeText("Run the background command.")
        app.buttons["Send message"].tap()
        let row = app.buttons["tool-bash"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout:60),app.debugDescription)
        XCTAssertFalse(row.label.isEmpty)
        XCUIDevice.shared.press(.home)
        let stayedAway = XCTestExpectation(description:"Stay on the Home Screen until the guest command finishes")
        DispatchQueue.main.asyncAfter(deadline:.now()+55) { stayedAway.fulfill() }
        wait(for:[stayedAway],timeout:60)
        let returned = Int(Date().timeIntervalSince1970)
        app.activate()
        XCTAssertTrue(row.waitForExistence(timeout:35),app.debugDescription)
        row.tap()
        app.buttons["activity-step-background1"].firstMatch.tap()
        let output = app.descendants(matching:.any).matching(NSPredicate(format:"identifier == %@ AND (value MATCHES %@ OR label MATCHES %@)","output-text","background-[0-9]+\\s*","background-[0-9]+\\s*")).firstMatch
        XCTAssertTrue(output.waitForExistence(timeout:8),app.debugDescription)
        let value = output.value as? String ?? output.label
        let stamp = try XCTUnwrap(value.range(of:"background-[0-9]+",options:.regularExpression))
        let timestamp = try XCTUnwrap(Int(value[stamp].dropFirst("background-".count)))
        XCTAssertLessThan(timestamp,returned,"The shell command finished after returning to the app.")
    }

    func testWebAccountSignIn() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app)
        app.buttons["Choose model"].firstMatch.tap()
        waitForTap(app.buttons["manage-providers"].firstMatch)
        let addProvider = app.buttons["add-provider"].firstMatch
        let enabled = NSPredicate(format:"exists == true AND enabled == true AND hittable == true")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:enabled,object:addProvider)],timeout:100),.completed,app.debugDescription)
        addProvider.tap()
        let search = app.searchFields["Search providers"].firstMatch
        search.tap(); search.typeText("OpenRouter")
        app.buttons["preset-openrouter"].firstMatch.tap()
        let start = app.buttons["sign-in-provider"].firstMatch
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:enabled,object:start)],timeout:25),.completed,app.debugDescription)
        start.tap()
        let open = app.buttons["Open sign-in page"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout:140),app.debugDescription)
        capture(app,"OpenRouter sign-in")
        open.tap()
        let system = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        // Only cancel the authentication permission. Other system alerts (for
        // example Local Network) don't imply that this sheet is finished.
        let permission = system.alerts.matching(NSPredicate(format:"label CONTAINS[c] 'Sign In' OR label CONTAINS[c] 'openrouter'")).firstMatch
        if permission.waitForExistence(timeout:15) {
            waitForTap(permission.buttons["Cancel"].firstMatch)
            XCTAssertTrue(permission.waitForNonExistence(timeout:10))
        } else {
            // The system may already have consent from a previous attempt.
            let close = app.buttons["Cancel"].firstMatch
            if close.exists && close.isHittable && close.identifier != "cancel-provider-sign-in" { close.tap() }
        }
        app.activate()
        waitForTap(app.buttons["cancel-provider-sign-in"].firstMatch)
        waitForTap(app.buttons["End Sign-in"].firstMatch)
        let signIn = app.buttons["sign-in-provider"].firstMatch
        let available = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true"),object:signIn)
        XCTAssertEqual(XCTWaiter.wait(for:[available],timeout:160),.completed,app.debugDescription)
    }

    func testWorkspaceAndSystemAttachmentsReferToOriginal() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        launchChat(app,fresh:true)
        for external in [false, true] {
            app.buttons["Add to Message"].firstMatch.tap()
            app.buttons["Attach File"].firstMatch.tap()
            if external {
                waitForTap(app.buttons["browse-in-files"].firstMatch,timeout:25)
                try openFilesContainer("PocketPi",containing:"Attach fixture",in:app)
                try XCTUnwrap(filesItem("Attach fixture",in:app,timeout:25),app.debugDescription).tap()
                let open = app.buttons["Open"].firstMatch
                if open.exists && open.isHittable && open.isEnabled { open.tap() }
            } else {
                let item = app.buttons["workspace-item-Attach fixture.txt"].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout:12), app.debugDescription)
                item.tap()
            }
            let chip = app.buttons["remove-file"].firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout:20),app.debugDescription)
            XCTAssertTrue(chip.label.contains("Attach fixture"),chip.label)
            waitForTap(chip)
            XCTAssertTrue(chip.waitForNonExistence(timeout:10),app.debugDescription)
        }
    }

    func testSetupGuideReturnsFromPermissions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-completedWelcome","NO","-welcomePending","YES"]
        app.launch()
        let next = app.buttons["welcome-continue"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout:30),app.debugDescription)
        if !next.isHittable { app.swipeUp() }
        waitForTap(next)
        let permissions = app.buttons["welcome-permissions"].firstMatch
        XCTAssertTrue(permissions.waitForExistence(timeout:10),app.debugDescription)
        if !permissions.isHittable { app.swipeUp() }
        waitForTap(permissions)
        XCTAssertTrue(app.buttons["permission-level-ask"].firstMatch.waitForExistence(timeout:10),app.debugDescription)
        waitForTap(app.buttons["close-sheet"].firstMatch)
        waitForTap(app.buttons["welcome-close"].firstMatch)
        XCTAssertTrue(next.waitForNonExistence(timeout:10),app.debugDescription)
    }

    func testFolderDetailsYieldToSectionChanges() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["POCKETPI_TEST_SOFTWARE_KEYBOARD"] = "1"
        app.launchArguments += ["-currentFolder","workspace"]
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad { rotateChat(app,to:.landscapeLeft) }
        let add = app.buttons["add-secret"].firstMatch
        for target in ["Chat","Browser"] {
            openSection("Folders",in:app)
            waitForTap(app.buttons["folder-secrets"].firstMatch)
            XCTAssertTrue(add.waitForExistence(timeout:15),app.debugDescription)
            openSection(target,in:app)
            XCTAssertTrue(add.waitForNonExistence(timeout:10),app.debugDescription)
            let field = target == "Chat" ? app.textViews["composer"].firstMatch : app.textFields["Website Address"].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout:15),app.debugDescription)
        }
        openSection("Chat",in:app)
    }

    func testWorkingFolderFromFiles() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["POCKETPI_TEST_SOFTWARE_KEYBOARD"] = "1"
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad { rotateChat(app,to:.landscapeLeft) }
        openSection("Folders",in:app)
        let mount = app.buttons["add-folder"].firstMatch
        let booted = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND enabled == true"),object:mount)
        XCTAssertEqual(XCTWaiter.wait(for:[booted],timeout:180),.completed,app.debugDescription)
        waitForTap(mount)
        let browse = app.buttons["browse-in-files"].firstMatch
        if !browse.waitForExistence(timeout:6), !app.sheets.firstMatch.exists && mount.isHittable {
            // On iPad an overlaid sidebar can consume the first touch in the detail.
            mount.tap()
        }
        XCTAssertTrue(browse.waitForExistence(timeout:20),app.debugDescription)
        waitForTap(browse)
        capture(app,"Files folder picker")
        try openFilesContainer("Provider fixture",containing:"Clipboard project",in:app)
        XCTAssertNotNil(filesItem("Clipboard project",in:app,timeout:25),app.debugDescription)
        let open = app.buttons["Open"].firstMatch
        let canOpen = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND hittable == true AND enabled == true"),object:open)
        XCTAssertEqual(XCTWaiter.wait(for:[canOpen],timeout:10),.completed,app.debugDescription)
        open.tap()
        let external = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH 'working-folder-' AND identifier != 'working-folder-workspace' AND selected == true")).firstMatch
        XCTAssertTrue(external.waitForExistence(timeout:30),app.debugDescription)
        let mounted = app.buttons[external.identifier].firstMatch
        let shell = terminal(in:app)
        shell.typeText("fd -j 1 -d 1 -t f source.txt | xargs rg -j 1 --no-filename Folder > guest-proof.txt && cat guest-proof.txt\n")
        expectTerminal("Folder-mounted.",on:shell,in:app)
        capture(app,"Mounted workspace")
        waitForTap(app.buttons["terminal-hide-keyboard"].firstMatch)
        openSection("Folders",in:app)
        XCTAssertTrue(mounted.waitForExistence(timeout:12),app.debugDescription)
        let owner = XCUIApplication(bundleIdentifier:"com.j0shua.PocketPi.FilesFixture")
        owner.activate()
        owner.buttons["Read guest file"].tap()
        XCTAssertEqual(owner.staticTexts["guest-file-content"].firstMatch.label,"Folder-mounted.",owner.debugDescription)
        app.launch()
        openSection("Folders",in:app)
        XCTAssertTrue(mounted.waitForExistence(timeout:90),app.debugDescription)
        XCTAssertTrue(mounted.isSelected,app.debugDescription)
        // Select a different project without presenting the system picker.
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:mount)],timeout:165),.completed)
        mount.tap()
        app.buttons["workspace-item-Local project"].firstMatch.tap()
        let useFolder = app.buttons["Use This Folder"].firstMatch
        XCTAssertTrue(useFolder.waitForExistence(timeout:10),app.debugDescription)
        useFolder.tap()
        let localProject = app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Local project")).firstMatch
        XCTAssertTrue(localProject.waitForExistence(timeout:20),app.debugDescription)
        XCTAssertTrue(localProject.isSelected,app.debugDescription)
        app.launch()
        openSection("Folders",in:app)
        XCTAssertTrue(localProject.waitForExistence(timeout:90),app.debugDescription)
        XCTAssertTrue(localProject.isSelected,app.debugDescription)
    }

    func testWorkspacePasteFromAnotherApp() throws {
        continueAfterFailure = false
        let source = XCUIApplication(bundleIdentifier:"com.j0shua.PocketPi.FilesFixture")
        source.launch()
        source.buttons["Copy project folder"].tap()
        let app = XCUIApplication()
        app.launch()
        openSection("Folders",in:app)
        let mount = app.buttons["add-folder"].firstMatch
        let enabled = NSPredicate(format:"exists == true AND enabled == true")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:enabled,object:mount)],timeout:180),.completed,app.debugDescription)
        waitForTap(mount)
        let paste = app.buttons["paste-from-files"].firstMatch
        if !paste.waitForExistence(timeout:6), !app.sheets.firstMatch.exists && mount.isHittable {
            waitForTap(mount)
        }
        waitForTap(paste,timeout:20)
        let project = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH 'working-folder-' AND label CONTAINS 'Clipboard project'")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout:30),app.debugDescription)
        XCTAssertTrue(project.isSelected,app.debugDescription)
    }
}
