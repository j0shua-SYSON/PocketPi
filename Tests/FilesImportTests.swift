import XCTest
import UniformTypeIdentifiers

final class FilesImportTests:XCTestCase {
    func testFolderCopyKeepsBothExistingFilesAndSource() throws {
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:sandbox) }
        let source = sandbox.appendingPathComponent("Provider/Project")
        let workspace = sandbox.appendingPathComponent("Workspace")
        let existing = workspace.appendingPathComponent("Project")
        try fm.createDirectory(at:source,withIntermediateDirectories:true)
        try fm.createDirectory(at:existing,withIntermediateDirectories:true)
        let original = source.appendingPathComponent("note.txt")
        try Data("original".utf8).write(to:original)
        let copied = try FilesImport.stage(source,name:nil,type:.folder,workspace:workspace)
        XCTAssertEqual(copied.url.lastPathComponent,"Project 2")
        let note = copied.url.appendingPathComponent("note.txt")
        XCTAssertEqual(try Data(contentsOf:note),Data("original".utf8))
        try Data("changed".utf8).write(to:note)
        XCTAssertEqual(try Data(contentsOf:original),Data("original".utf8))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:existing.path).isEmpty)
        XCTAssertThrowsError(try FilesImport.stage(original,name:nil,type:.folder,workspace:workspace))
    }

    func testAttachmentCopySurvivesProviderCleanup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let source = root.appendingPathComponent("report.txt")
        try Data("fixture".utf8).write(to:source)
        var document:PickedDocument? = try FilesImport.stage(source,name:nil,type:.item,workspace:root)
        let copy = try XCTUnwrap(document?.url)
        try fm.removeItem(at:source)
        XCTAssertEqual(try Data(contentsOf:copy),Data("fixture".utf8))
        document = nil
        XCTAssertFalse(fm.fileExists(atPath:copy.path))
    }
}
