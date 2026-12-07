import XCTest
@testable import PocketPi

/// Pure logic behind the change review, chat export and new-project features.
final class FeatureTests: XCTestCase {
    func testLineDiffKeepsFileOrderAndContext() {
        let old = (1...12).map { "line \($0)" }
        var new = old
        new[5] = "changed 6"
        new.insert("added", at:9)
        let diff = LineDiff.make(old:old,new:new,context:1)
        XCTAssertEqual(diff.added, 2)
        XCTAssertEqual(diff.removed, 1)
        let kinds = diff.rows.map(\.kind)
        // A gap, then the replaced line with one line of context each side, then the insertion.
        XCTAssertEqual(kinds.first, .gap)
        let removed = diff.rows.firstIndex { $0.kind == .removed }!
        XCTAssertEqual(diff.rows[removed].text, "line 6")
        XCTAssertEqual(diff.rows[removed].old, 6)
        XCTAssertEqual(diff.rows[removed + 1].kind, .added)
        XCTAssertEqual(diff.rows[removed + 1].text, "changed 6")
        XCTAssertEqual(diff.rows[removed + 1].new, 6)
        XCTAssertEqual(diff.rows.last?.kind, .gap)
        XCTAssertEqual(diff.rows.filter { $0.kind == .added }.map(\.text), ["changed 6","added"])
    }

    func testLineDiffOfIdenticalFilesIsEmptyAndNewFilesAreAllAdded() {
        XCTAssertTrue(LineDiff.make(old:["a","b"],new:["a","b"]).rows.isEmpty)
        let created = LineDiff.make(old:[],new:["a","b"])
        XCTAssertEqual(created.rows.map(\.kind), [.added,.added])
        XCTAssertEqual(created.rows.map(\.new), [1,2])
    }

    func testMarkdownExportReadsLikeAConversation() {
        let lines = [
            Line(id:0,kind:.user,text:"Fix the build",files:["/workspace/build.log"]),
            Line(id:1,kind:.activity,text:"",steps:[ToolCall(id:nil,name:"bash",arguments:["command":"make `all`"])]),
            Line(id:2,kind:.assistant,text:"Done. The **build** passes."),
            Line(id:3,kind:.failure,text:"Network lost\nTry again")
        ]
        let markdown = ChatExport.markdown(title:"Build fix",lines:lines)
        XCTAssertTrue(markdown.hasPrefix("# Build fix\n\n**You**\n\nFix the build"))
        XCTAssertTrue(markdown.contains("📎 /workspace/build.log"))
        XCTAssertTrue(markdown.contains("- Shell command: `make 'all'`"))
        XCTAssertTrue(markdown.contains("**Pi**\n\nDone. The **build** passes."))
        XCTAssertTrue(markdown.contains("> ⚠️ Network lost\n> Try again"))
        XCTAssertEqual(ChatExport.filename("a/b: c?"), "a b  c")
        XCTAssertEqual(ChatExport.filename("  "), "Chat")
    }

    func testSecretsParseEnvFilesAndRejectReservedNames() {
        let pairs = ProjectSecrets.parse("# comment\nexport API_KEY=\"abc 123\"\nEMPTY=\n bad line\nTOKEN='x=y'\n")
        XCTAssertEqual(pairs.map { $0.0 }, ["API_KEY","EMPTY","TOKEN"])
        XCTAssertEqual(pairs.map { $0.1 }, ["abc 123","","x=y"])
        XCTAssertNil(ProjectSecrets.problem(name:"GITHUB_TOKEN", value:"ghp_x"))
        for name in ["PATH","HOME","PI_OFFLINE","BUN_X","1ABC","WITH SPACE",""] {
            XCTAssertNotNil(ProjectSecrets.problem(name:name, value:"x"), name)
        }
        XCTAssertNotNil(ProjectSecrets.problem(name:"OK", value:"a\0b"))
        XCTAssertEqual(SecretsView.masked("ghp_1234567890abcd"), "••••••••abcd")
        XCTAssertEqual(SecretsView.masked("short"), "•••••")
    }

    func testGitStatusAndDiffParsing() {
        let status = "## main...origin/main [ahead 2, behind 1]\0 M App/a.swift\0A  new.txt\0R  b.txt\0old.txt\0?? notes.md\0"
        let parsed = GitRepository.parseStatus(status)
        XCTAssertEqual(parsed.branch, "main")
        XCTAssertEqual(parsed.upstream, "origin/main")
        XCTAssertEqual(parsed.ahead, 2)
        XCTAssertEqual(parsed.behind, 1)
        XCTAssertEqual(parsed.changes.map(\.path), ["App/a.swift","new.txt","b.txt","notes.md"])
        XCTAssertEqual(parsed.changes.filter(\.staged).map(\.path), ["new.txt","b.txt"])
        XCTAssertEqual(parsed.changes.filter(\.unstaged).map(\.path), ["App/a.swift","notes.md"])
        XCTAssertEqual(parsed.changes[2].original, "old.txt")
        XCTAssertTrue(parsed.changes[3].untracked)
        XCTAssertEqual(GitRepository.parseStatus("## No commits yet on main\0").branch, "main")

        let diff = GitRepository.diffRows("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,3 +1,3 @@\n line1\n-old\n+new\n line3\n")
        XCTAssertEqual(diff.rows.map(\.kind), [.context,.removed,.added,.context])
        XCTAssertEqual(diff.rows.map(\.old), [1,2,nil,3])
        XCTAssertEqual(diff.rows.map(\.new), [1,nil,2,3])
        XCTAssertEqual(diff.added, 1)
        XCTAssertEqual(diff.removed, 1)
    }

    func testUsageLedgerReadsRepliesAndUsageEntries() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("usage-" + UUID().uuidString, isDirectory:true)
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let lines = [
            #"{"type":"session","id":"s","cwd":"/mnt/abc"}"#,
            #"{"type":"message","id":"1","timestamp":"2026-12-07T01:02:03.000Z","message":{"role":"user","content":"hi"}}"#,
            #"{"type":"message","id":"2","timestamp":"2026-12-07T01:02:04.000Z","message":{"role":"assistant","provider":"anthropic","model":"m1","usage":{"input":10,"output":5,"cacheRead":3,"cacheWrite":2,"cost":{"total":0.25}}}}"#,
            #"{"type":"usage","timestamp":"2026-12-07T02:00:00Z","provider":"openai","model":"m2","usage":{"input":1,"output":1,"cost":{"total":0.5}}}"#
        ]
        try Data((lines.joined(separator:"\n") + "\n").utf8).write(to:dir.appendingPathComponent("a.jsonl"))
        let records = UsageLedger.load(sessions:dir, since:nil)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records[0].project, "/mnt/abc")
        XCTAssertEqual(records[0].provider, "anthropic")
        XCTAssertEqual(records[0].tokens, 20)
        XCTAssertEqual(records[0].cost, 0.25, accuracy:0.0001)
        XCTAssertEqual(records[1].model, "m2")
        XCTAssertEqual(records[1].cost, 0.5, accuracy:0.0001)
        XCTAssertTrue(UsageLedger.load(sessions:dir, since:Date(timeIntervalSince1970:4_102_444_800)).isEmpty)
    }

    func testProjectTemplatesCreateFilesAndAvoidNameClashes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("templates-" + UUID().uuidString, isDirectory:true)
        try FileManager.default.createDirectory(at:root, withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let first = try ProjectTemplate.webPage.create(named:"My Site", in:root)
        XCTAssertEqual(first.lastPathComponent, "My Site")
        for file in ["AGENTS.md","index.html","style.css","script.js"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath:first.appendingPathComponent(file).path), file)
        }
        let second = try ProjectTemplate.node.create(named:"My Site", in:root)
        XCTAssertEqual(second.lastPathComponent, "My Site 2")
        let package = try String(contentsOf:second.appendingPathComponent("package.json"), encoding:.utf8)
        XCTAssertTrue(package.contains("\"name\": \"my-site-2\""))
        for bad in ["", "a/b", ".hidden", "Attachments"] {
            XCTAssertThrowsError(try ProjectTemplate.empty.create(named:bad, in:root), bad)
        }
    }
}
