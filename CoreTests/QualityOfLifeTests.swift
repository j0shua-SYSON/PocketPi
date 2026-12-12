import XCTest
@testable import PocketPi

/// Approval details, notification previews and remembered permissions.
final class QualityOfLifeTests: XCTestCase {
    func testApprovalParsesCommandsEditsAndTheOlderFormat() throws {
        let command = try XCTUnwrap(ApprovalDetail.parse("pocketpi.approval.v2\n{\"kind\":\"command\",\"target\":\"npm test\",\"remember\":\"npm test\"}"))
        XCTAssertEqual(command.kind, .command)
        XCTAssertEqual(command.target, "npm test")
        XCTAssertEqual(command.remember, "npm test")

        let edit = try XCTUnwrap(ApprovalDetail.parse("pocketpi.approval.v2\n{\"kind\":\"edit\",\"target\":\"a.txt\",\"edits\":[{\"old\":\"one\",\"new\":\"two\"}]}"))
        XCTAssertEqual(edit.kind, .edit)
        XCTAssertEqual(edit.edits.count, 1)
        XCTAssertEqual(edit.edits.first?.new, "two")

        let older = try XCTUnwrap(ApprovalDetail.parse("pocketpi.approval.v1\nnote.txt"))
        XCTAssertEqual(older.kind, .other)
        XCTAssertEqual(older.target, "note.txt")

        XCTAssertNil(ApprovalDetail.parse("Continue?"))
        XCTAssertNil(ApprovalDetail.parse("pocketpi.approval.v2\nnot json"))
    }

    func testApprovalDiffPlacesEditsAtTheirLineInTheFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let file = folder.appendingPathComponent("notes.txt")
        try Data("first\nsecond\nthird\nfourth\n".utf8).write(to:file)

        let edit = ApprovalDetail(kind:.edit,target:"notes.txt",edits:[.init(old:"third",new:"THIRD")],content:nil,remember:"")
        let result = ApprovalDetail.rows(edit,file:file)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.removed, 1)
        XCTAssertEqual(result.rows.first { $0.kind == .removed }?.old, 3)

        let write = ApprovalDetail(kind:.write,target:"notes.txt",edits:[],content:"first\nsecond\nthird\nfourth\nfifth\n",remember:"")
        let written = ApprovalDetail.rows(write,file:file)
        XCTAssertEqual(written.added, 1)
        XCTAssertEqual(written.removed, 0)

        let created = ApprovalDetail.rows(write,file:folder.appendingPathComponent("missing.txt"))
        XCTAssertEqual(created.removed, 0)
        XCTAssertGreaterThanOrEqual(created.added, 5)
    }

    @MainActor func testNotificationPreviewIsPlainText() {
        let text = "## Done\n\nI **fixed** the `parser` in [main.swift](App/main.swift).\n\n```swift\nlet x = 1\n```\n- Tests pass"
        XCTAssertEqual(NotificationRouter.preview(text), "Done I fixed the parser in main.swift. [code] Tests pass")
    }

    func testGitHubRemotesParse() {
        let expected = GitHubRepository(owner:"octo",name:"tools")
        for remote in ["https://github.com/octo/tools.git","https://github.com/octo/tools","https://x-access-token:abc@github.com/octo/tools.git",
                       "git@github.com:octo/tools.git","ssh://git@github.com/octo/tools.git","https://github.com/octo/tools/\n"] {
            XCTAssertEqual(GitHubRepository.parse(remote), expected, remote)
        }
        XCTAssertNil(GitHubRepository.parse("https://gitlab.com/octo/tools.git"))
        XCTAssertNil(GitHubRepository.parse("https://github.com/octo"))
        XCTAssertNil(GitHubRepository.parse("/srv/git/tools.git"))
    }

    func testOlderNightShiftTasksDecodeWithoutRepeats() throws {
        let saved = try JSONEncoder().encode([NightTask(prompt:"Run the tests",folder:nil,folderName:"Files")])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with:saved) as? [[String:Any]])
        object[0].removeValue(forKey:"repeats"); object[0].removeValue(forKey:"notBefore")
        let tasks = try JSONDecoder().decode([NightTask].self,from:JSONSerialization.data(withJSONObject:object))
        XCTAssertNil(tasks.first?.repeats)
        XCTAssertEqual(tasks.first?.isDue, true)
        var later = tasks[0]
        later.notBefore = Date().addingTimeInterval(3600)
        XCTAssertFalse(later.isDue)
    }

    @MainActor func testMCPAnswersInitializeListsToolsAndRefusesEscapes() async throws {
        let mcp = PocketMCP.shared
        let saved = mcp.phone
        mcp.phone = true
        defer { mcp.phone = saved }

        let started = await mcp.handle(["jsonrpc":"2.0","id":1,"method":"initialize","params":["protocolVersion":"2025-03-26"]],book:nil,client:nil)
        let result = try XCTUnwrap(try XCTUnwrap(started)["result"] as? [String:Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        let unsupported = await mcp.handle(["jsonrpc":"2.0","id":2,"method":"initialize","params":["protocolVersion":"1999-01-01"]],book:nil,client:nil)
        XCTAssertEqual((unsupported?["result"] as? [String:Any])?["protocolVersion"] as? String, PocketMCP.versions[0])

        let notification = await mcp.handle(["jsonrpc":"2.0","method":"notifications/initialized"],book:nil,client:nil)
        XCTAssertNil(notification)

        let reply = await mcp.handle(["jsonrpc":"2.0","id":"3","method":"tools/list"],book:nil,client:nil)
        let listed = try XCTUnwrap(reply)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(listed))
        let tools = ((listed["result"] as? [String:Any])?["tools"] as? [[String:Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(tools.contains("calendar_events"))
        XCTAssertEqual(listed["id"] as? String, "3")

        let unknown = await mcp.handle(["jsonrpc":"2.0","id":4,"method":"resources/list"],book:nil,client:nil)
        XCTAssertEqual((unknown?["error"] as? [String:Any])?["code"] as? Int, -32601)

        XCTAssertThrowsError(try PocketMCP.file("../outside.txt"))
        XCTAssertNoThrow(try PocketMCP.file("notes/today.md"))
    }

    func testChatSearchFindsMessagesNotToolOutput() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let lines = [
            #"{"type":"session","cwd":"/workspace"}"#,
            #"{"type":"message","message":{"role":"user","content":[{"type":"text","text":"Please fix the Parser crash on empty input"}]}}"#,
            #"{"type":"message","message":{"role":"toolResult","content":[{"type":"text","text":"zebra appears only in tool output"}]}}"#,
        ]
        let chat = folder.appendingPathComponent("a.jsonl")
        try Data(lines.joined(separator:"\n").utf8).write(to:chat)
        let found = ChatSearch.find("parser crash",in:[(id:"a",url:chat)])
        XCTAssertEqual(found["a"], "Please fix the Parser crash on empty input")
        XCTAssertTrue(ChatSearch.find("zebra",in:[(id:"a",url:chat)]).isEmpty)
        XCTAssertTrue(ChatSearch.find("x",in:[(id:"a",url:chat)]).isEmpty)
    }

    func testSigningCheckFlagsWildcardAndMismatchedAppIDs() {
        XCTAssertTrue(SigningCheck.allows("ABCDE12345.*","ABCDE12345.com.example.app"))
        XCTAssertTrue(SigningCheck.allows("ABCDE12345.com.example.*","ABCDE12345.com.example.app"))
        XCTAssertTrue(SigningCheck.allows("ABCDE12345.com.example.app","ABCDE12345.com.example.app"))
        XCTAssertFalse(SigningCheck.allows("ABCDE12345.*","ZZZZZ99999.com.example.app"))
        XCTAssertFalse(SigningCheck.allows("ABCDE12345.*","ABCDE12345.*"))

        var good = SigningReport()
        good.bundleID = "com.example.app"
        good.readSignature = true
        good.signedAppID = "ABCDE12345.com.example.app"
        good.signedGroups = [ShareInbox.group]
        good.profileAppID = "ABCDE12345.*"
        XCTAssertEqual(SigningCheck.problems(good), [])

        var wildcard = good
        wildcard.signedAppID = "ABCDE12345.*"
        XCTAssertEqual(SigningCheck.problems(wildcard).count, 2)

        var mismatched = good
        mismatched.signedAppID = "ABCDE12345.com.other.app"
        XCTAssertEqual(SigningCheck.problems(mismatched).count, 1)

        var noGroup = good
        noGroup.signedGroups = []
        XCTAssertEqual(SigningCheck.problems(noGroup).count, 1)
        XCTAssertTrue(good.summary.contains("No problems found."))
    }

    func testAllowedCommandsSurviveDecoding() throws {
        let data = Data("{\"version\":2,\"commands\":\"ask\",\"allowedCommands\":[\"npm test\"]}".utf8)
        let controls = try JSONDecoder().decode(AgentControls.self,from:data)
        XCTAssertEqual(controls.allowedCommands, ["npm test"])
        XCTAssertEqual(controls.commands, "ask")
        let older = try JSONDecoder().decode(AgentControls.self,from:Data("{\"version\":2}".utf8))
        XCTAssertEqual(older.allowedCommands, [])
    }

    func testShareNamesAndRepositoryComponents() {
        for name in [".", "..", "README.md", "chat.jsonl"] {
            XCTAssertEqual(ChatExport.filename(name), "Chat")
        }
        XCTAssertNil(GitHubRepository.parse("https://github.com/octo/tools/issues/1"))
        XCTAssertNil(GitHubRepository.parse("git@github.com:../tools.git"))
    }

    func testExplicitLegacyPermissionSurvivesMigration() throws {
        let controls = try JSONDecoder().decode(AgentControls.self,from:Data(#"{"fileChanges":"ask","browserChanges":"deny"}"#.utf8))
        XCTAssertEqual(controls.commands,"ask")
        XCTAssertEqual(controls.browserChanges,"deny")
    }

    @MainActor func testRequestFramingAndIncompleteReads() throws {
        func request(_ headers:String,body:String = "") -> Data {
            Data("POST /mcp HTTP/1.1\r\n\(headers)\r\n\r\n\(body)".utf8)
        }
        XCTAssertNil(try PocketServer.parse(request("Content-Length: 4",body:"ok")))
        XCTAssertEqual(try PocketServer.parse(request("Content-Length: 2",body:"ok"))?.body,Data("ok".utf8))
        for invalid in ["Content-Length: -1","Content-Length: invalid","Content-Length: 99999999999999999999999",
                        "Content-Length: 1\r\nContent-Length: 2","Transfer-Encoding: chunked"] {
            XCTAssertThrowsError(try PocketServer.parse(request(invalid)))
        }
    }

    @MainActor func testInvalidSetupPreservesExistingFiles() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let state = root.appendingPathComponent("Pi"), incoming = root.appendingPathComponent("Incoming")
        for dir in [state,incoming] { try fm.createDirectory(at:dir,withIntermediateDirectories:true) }
        let current = state.appendingPathComponent("SOUL.md")
        try Data("original".utf8).write(to:current)
        try Data("replacement".utf8).write(to:incoming.appendingPathComponent("SOUL.md"))
        let settings = incoming.appendingPathComponent("settings.json")
        try Data("[".utf8).write(to:settings)
        XCTAssertThrowsError(try PiSetupView.installSetup(from:incoming,state:state))
        XCTAssertEqual(try Data(contentsOf:current),Data("original".utf8))
        try Data("{}".utf8).write(to:settings)
        XCTAssertEqual(try PiSetupView.installSetup(from:incoming,state:state),1)
        XCTAssertEqual(try Data(contentsOf:current),Data("replacement".utf8))
    }
}
