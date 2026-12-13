import XCTest
import WebKit
@testable import PocketPi

final class ReportComparisonTests:XCTestCase {
    @MainActor func testTargetUsesIsolatedDOMGeometryWithoutClickingOrCollectingText() async throws {
        let web = WKWebView(frame:CGRect(x:0,y:0,width:360,height:500))
        web.scrollView.contentInsetAdjustmentBehavior = .never
        let host = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.windows.first
        host?.addSubview(web)
        defer { web.removeFromSuperview() }
        web.loadHTMLString("""
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>button { position:fixed; box-sizing:border-box; top:0; left:0; width:150px; height:90px;
          white-space:nowrap; overflow:hidden; font-size:24px; }</style>
        <button id="private-id" onclick="window.clicked=true">private text in a very long label which will overflow</button>
        <script>document.elementFromPoint = () => null;</script>
        """,baseURL:nil)
        for _ in 0..<100 {
            if !web.isLoading, (try? await web.evaluateJavaScript("!!document.querySelector('button')")) as? Bool == true { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        let result = try await ReportTarget.read(in:web,point:CGPoint(x:0.1,y:0.05))
        let target = try XCTUnwrap(result)
        XCTAssertTrue(target.path.hasSuffix("button:nth-child(1)"))
        XCTAssertFalse(target.description.contains("private"))
        XCTAssertGreaterThan(target.horizontalOverflow,0)
        XCTAssertEqual(target.width,150)
        XCTAssertEqual(target.height,90)
        let wasClicked = try await web.evaluateJavaScript("!!window.clicked")
        XCTAssertEqual(wasClicked as? Bool,false)
    }

    func testTargetClipsToSnapshotAfterResize() {
        let target = ReportTarget(path:"div",x:-20,y:380,width:100,height:90,viewportWidth:200,viewportHeight:400,horizontalOverflow:0)
        XCTAssertEqual(target.box(in:CGSize(width:600,height:1200)),CGRect(x:0,y:1140,width:240,height:60))
    }

    func testAttemptUsageRequiresBothFilenameAndHeader() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let priced = #"{"type":"message","message":{"role":"assistant","timestamp":100000,"usage":{"input":3,"output":2,"cacheRead":4,"cacheWrite":1,"cost":{"total":0.01}}}}"#
        let unpriced = #"{"type":"message","message":{"role":"assistant","timestamp":100001,"usage":{"input":3}}}"#
        func write(_ name:String,_ id:String,_ records:[String]) throws {
            let header = #"{"type":"session","id":"\#(id)","cwd":"/same"}"#
            try ([header]+records).joined(separator:"\n").write(to:folder.appendingPathComponent(name+".jsonl"),atomically:true,encoding:.utf8)
        }
        try write("first_a","a",[priced,priced])
        try write("second_b","b",[priced,unpriced])
        try write("other_a","b",[unpriced])
        try write("other_c","a",[unpriced])
        func usage(_ id:String) -> ParallelUsage {
            ParallelUsage(records:UsageLedger.load(sessions:folder,since:nil,sessionID:id))
        }
        XCTAssertEqual(usage("a").tokens,20)
        XCTAssertEqual(usage("a").cost,0.02)
        XCTAssertEqual(usage("b").tokens,13)
        XCTAssertNil(usage("b").cost)
        XCTAssertNil(usage("missing").cost)
    }

    func testCompareParsesLiteralGitPathsAndRejectsPartialResults() throws {
        let path = "A\t한글\n[folder]*.txt"
        let result = try XCTUnwrap(ParallelChanges("4\t2\t\(path)\0-\t-\tbinary\0\0M\0\(path)\0A\0binary\0"))
        XCTAssertEqual(result.added,4)
        XCTAssertEqual(result.removed,2)
        XCTAssertEqual(result.files.map(\.path),[path,"binary"])
        XCTAssertEqual(result.files.map(\.status),["M","A"])
        XCTAssertEqual(ParallelChanges("\0")?.files.count,0)
        XCTAssertNil(ParallelChanges("4\t2\tpath\0\0M\0wrong\0"))
        XCTAssertNil(ParallelChanges("4\t2\tpath\0\0M\0"))
        XCTAssertNil(ParallelChanges(""))
    }

    func testChecksAcceptOnlyValidCommandsAndPinnedRevisions() throws {
        let revision = String(repeating:"a",count:40)
        for invalid in ["", "  \n", "test\0", String(repeating:"é",count:2049), String(repeating:"'",count:1000)] {
            XCTAssertNil(ParallelCheck.script(revision:revision,command:invalid))
        }
        for invalid in ["HEAD", "main", "abc123", revision + ";", String(repeating:"g",count:40)] {
            XCTAssertNil(ParallelCheck.script(revision:invalid,command:"true"))
        }
        let command = "test -f 'two words' && echo \"$HOME\""
        let script = try XCTUnwrap(ParallelCheck.script(revision:revision,command:command))
        XCTAssertTrue(script.contains("sh -c " + Shell.quote(command)))
        XCTAssertTrue(script.contains("--detach \"$check_dir\" " + Shell.quote(revision)))
        XCTAssertTrue(script.contains("trap cleanup_check EXIT"))
        XCTAssertFalse(ParallelCheck.Result(status:1,log:"",seconds:0).passed)
    }
}
