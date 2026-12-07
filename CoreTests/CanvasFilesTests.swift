import XCTest
@testable import PocketPi

/// The canvas can read files from the working folder; these keep that read-only path from escaping it.
final class CanvasFilesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("canvas-files-" + UUID().uuidString, isDirectory:true)
        let canvas = root.appendingPathComponent(".pocketpi/canvas", isDirectory:true)
        try FileManager.default.createDirectory(at:canvas, withIntermediateDirectories:true)
        try FileManager.default.createDirectory(at:root.appendingPathComponent("data", isDirectory:true), withIntermediateDirectories:true)
        try Data("<h1>Hi</h1>".utf8).write(to:canvas.appendingPathComponent("index.html"))
        try Data("a,b\n1,2\n".utf8).write(to:root.appendingPathComponent("data/sales.csv"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at:root) }

    private var files: CanvasFiles { CanvasFiles(directory:root.appendingPathComponent(".pocketpi/canvas", isDirectory:true)) }

    func testReadsCanvasPageAndWorkingFolderData() throws {
        XCTAssertEqual(String(decoding:try files.read("index.html"), as:UTF8.self), "<h1>Hi</h1>")
        XCTAssertEqual(String(decoding:try files.readWorkspace("data/sales.csv"), as:UTF8.self), "a,b\n1,2\n")
    }

    func testRejectsPathsThatLeaveTheFolder() {
        for path in ["../outside.txt", "data/../../outside.txt", "/etc/hosts", "data//sales.csv", "", "./data/sales.csv"] {
            XCTAssertThrowsError(try files.readWorkspace(path), path)
        }
        XCTAssertThrowsError(try files.read("../../data/sales.csv"))
    }

    func testRejectsSymlinksAndDirectories() throws {
        let link = root.appendingPathComponent("data/link.csv")
        try FileManager.default.createSymbolicLink(at:link, withDestinationURL:root.appendingPathComponent("data/sales.csv"))
        XCTAssertThrowsError(try files.readWorkspace("data/link.csv"))
        XCTAssertThrowsError(try files.readWorkspace("data"))
    }

    func testCapsFileSize() throws {
        try Data(count:4 * 1024 * 1024 + 1).write(to:root.appendingPathComponent("data/big.bin"))
        XCTAssertThrowsError(try files.readWorkspace("data/big.bin"))
    }

    func testStateRoundTripKeepsOnlyObjects() throws {
        let directory = root.appendingPathComponent(".pocketpi/canvas", isDirectory:true)
        XCTAssertEqual(CanvasState.load(directory), "{}")
        CanvasState.save(#"{"count":3}"#, for:directory)
        let saved = expectation(description:"state saved")
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now() + 0.5) { saved.fulfill() }
        wait(for:[saved], timeout:3)
        XCTAssertEqual(CanvasState.load(directory), #"{"count":3}"#)
        CanvasState.save("[1,2]", for:directory)
        XCTAssertEqual(CanvasState.load(directory), #"{"count":3}"#, "Only JSON objects are kept")
    }
}
