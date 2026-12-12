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
        let staged = try FilesImport.stage(source,name:nil,type:.folder)
        let copied = try FilesImport.installFolder(staged,in:workspace)
        XCTAssertEqual(copied.url.lastPathComponent,"Project 2")
        let note = copied.url.appendingPathComponent("note.txt")
        XCTAssertEqual(try Data(contentsOf:note),Data("original".utf8))
        try Data("changed".utf8).write(to:note)
        XCTAssertEqual(try Data(contentsOf:original),Data("original".utf8))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath:existing.path).isEmpty)
        XCTAssertThrowsError(try FilesImport.stage(original,name:nil,type:.folder))
    }

    func testAttachmentCopySurvivesProviderCleanup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let source = root.appendingPathComponent("report.txt")
        try Data("fixture".utf8).write(to:source)
        var document:PickedDocument? = try FilesImport.stage(source,name:nil,type:.item)
        let copy = try XCTUnwrap(document?.url)
        try fm.removeItem(at:source)
        XCTAssertEqual(try Data(contentsOf:copy),Data("fixture".utf8))
        document = nil
        XCTAssertFalse(fm.fileExists(atPath:copy.path))
    }

    func testFolderProviderCanSupplyACopyInsteadOfAnOpenURL() throws {
        let fm = FileManager.default
        let source = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:source,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:source) }
        try Data("proof".utf8).write(to:source.appendingPathComponent("readme.txt"))
        let provider = NSItemProvider()
        provider.suggestedName = "Project"
        provider.registerFileRepresentation(forTypeIdentifier:UTType.folder.identifier,fileOptions:[],visibility:.all) { reply in
            reply(source,false,nil)
            return nil
        }
        let done = expectation(description:"Imported provider copy")
        let progress = FilesImport.load(provider,type:.folder) { result in
            do {
                let copy = try result.get()
                XCTAssertEqual(copy.url.lastPathComponent,"Project")
                XCTAssertEqual(try Data(contentsOf:copy.url.appendingPathComponent("readme.txt")),Data("proof".utf8))
            } catch { XCTFail(error.localizedDescription) }
            done.fulfill()
        }
        withExtendedLifetime(progress) { wait(for:[done],timeout:12) }
    }

    func testUnavailableRepresentationFallsBackToFileURL() throws {
        let fm = FileManager.default
        let source = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:source,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:source) }
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier:UTType.folder.identifier,fileOptions:.openInPlace,visibility:.all) { reply in
            reply(nil,false,PocketError("Representation unavailable"))
            return nil
        }
        provider.registerDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier,visibility:.all) { reply in
            reply(source.dataRepresentation,nil)
            return nil
        }
        let done = expectation(description:"Passed a readable folder to the importer")
        let progress = FilesImport.load(provider,type:.folder) { result in
            do { let folder = try result.get(); XCTAssertEqual(folder.url.lastPathComponent,source.lastPathComponent) }
            catch { XCTFail(error.localizedDescription) }
            done.fulfill()
        }
        withExtendedLifetime(progress) { wait(for:[done],timeout:12) }
    }
}
