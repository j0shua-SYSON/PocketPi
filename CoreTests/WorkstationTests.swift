import Foundation
import XCTest
@testable import PocketPi

final class WorkstationTests: XCTestCase {
    func testFullAndPortableArchivesWithRollback() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        func store(_ label:String) -> WorkstationArchive {
            let path = root.appendingPathComponent(label)
            let domain = "com.j0shua.PocketPi.tests." + UUID().uuidString
            let prefs = UserDefaults(suiteName:domain)!
            addTeardownBlock { prefs.removePersistentDomain(forName:domain) }
            return WorkstationArchive(workspace:Workspace(documents:path.appendingPathComponent("Documents"),support:path.appendingPathComponent("Support")),
                                      defaults:prefs,domain:domain,resetCredentials:{})
        }
        func write(_ text:String, _ url:URL) throws {
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(text.utf8).write(to:url)
        }
        let origin = store("original"), target = store("destination")
        try write("dashboard",origin.workspace.documents.appendingPathComponent(".pocketpi/canvas/index.html"))
        try write("persona",origin.workspace.state.appendingPathComponent("SOUL.md"))
        try write("secret",origin.workspace.state.appendingPathComponent("auth.json"))
        try write(#"{"providers":{"mine":{"apiKey":"never-upload","headers":{"Authorization":"secret"},"models":[{"id":"local-model"}]}}}"#,origin.workspace.state.appendingPathComponent("models.json"))
        origin.defaults.set("mine/local-model",forKey:"model")
        let seed = root.appendingPathComponent("seed.tar.gz")
        try XCTUnwrap(Data(base64Encoded:"H4sIANAnFmsC/+3U0Q6CIBhAYR7FFyjAMp8HjaWLpAFu9fYxb5rda3Oe7+Zn3DDGDk0/yNiJRamsrqppZr9TKV1+19N+rc4XUSixgjEmE/KRYp+SjamInXVOYIfGGKTzrXGyyT9BMw5/6V/N+9dal5r+V+t/mWfHBgTvk2xzBP5xeJr2bm72mF5p3f5z7PP+y1Ot6H8N/ZDv75y9Fs27GKMNJAEAAAAAAAAAAAAAm/QBCbfMdQAoAAA=")).write(to:seed)
        let linux = "Linux-1.8.0-v1"
        var message = [CChar](repeating:0,count:1024)
        let installed = origin.workspace.support.appendingPathComponent(linux)
        XCTAssertEqual(pp_import(seed.path,installed.path,&message,1024),0,String(cString:message))
        let previous = target.workspace.documents.appendingPathComponent("previous.txt")
        try write("keep for undo",previous)
        target.defaults.set("original",forKey:"model")
        let portable = root.appendingPathComponent("workstation.tar.gz"), full = root.appendingPathComponent("full.tar.gz")
        _ = try origin.create(at:portable,linux:false)
        _ = try origin.create(at:full,linux:true)
        for (archive,expectsLinux) in [(portable,false),(full,true)] {
            try target.stageRestore(from:archive)
            XCTAssertTrue(fm.fileExists(atPath:previous.path))
            try target.performPending()
            XCTAssertEqual(try String(contentsOf:target.workspace.state.appendingPathComponent("SOUL.md"),encoding:.utf8),"persona")
            XCTAssertEqual(try Data(contentsOf:target.workspace.documents.appendingPathComponent(".pocketpi/canvas/index.html")),Data("dashboard".utf8))
            XCTAssertFalse(fm.fileExists(atPath:target.workspace.state.appendingPathComponent("auth.json").path))
            let models = try String(contentsOf:target.workspace.state.appendingPathComponent("models.json"),encoding:.utf8)
            XCTAssertFalse(models.contains("never-upload")); XCTAssertFalse(models.contains("Authorization"))
            XCTAssertEqual(target.defaults.string(forKey:"model"),"mine/local-model")
            XCTAssertTrue(target.defaults.bool(forKey:ProjectSecrets.reviewKey))
            let installedFile = target.workspace.support.appendingPathComponent(linux + "/data/root/custom-package.txt")
            XCTAssertEqual(fm.fileExists(atPath:installedFile.path),expectsLinux)
            if expectsLinux { XCTAssertEqual(try String(contentsOf:installedFile,encoding:.utf8),"installed by user") }
            try target.requestUndo()
            let marker = try Data(contentsOf:target.undoRequest)
            XCTAssertFalse(marker.isEmpty)
            try target.performPending()
            XCTAssertEqual(try String(contentsOf:previous,encoding:.utf8),"keep for undo")
            XCTAssertEqual(target.defaults.string(forKey:"model"),"original")
            XCTAssertFalse(target.defaults.bool(forKey:ProjectSecrets.reviewKey))
        }
    }

    @MainActor func testNativeDeviceBridgeUsesGrantedFolderAndVersionedWrites() async throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        let old = UserDefaults.standard.object(forKey:"deviceBridgeAccess")
        defer { if let old { UserDefaults.standard.set(old,forKey:"deviceBridgeAccess") } else { UserDefaults.standard.removeObject(forKey:"deviceBridgeAccess") } }
        UserDefaults.standard.set("edit",forKey:"deviceBridgeAccess")
        let id = UUID()
        let mounts = [MountedFolder(id:id,name:"Test",resolvedURL:root)]
        func command(_ args:[String:Any]) async throws -> [String:Any] {
            try await DeviceBridge.run(args.merging(["root":id.uuidString]) { a,_ in a },folders:mounts)
        }
        let initial = try await command(["action":"write","path":"note.txt","text":"first"])
        let hash = try XCTUnwrap(initial["sha256"] as? String)
        let read = try await command(["action":"read","path":"note.txt"])
        XCTAssertEqual(read["text"] as? String,"first")
        _ = try await command(["action":"write","path":"note.txt","text":"second","sha256":hash])
        do { _ = try await command(["action":"write","path":"note.txt","text":"stale","sha256":hash]); XCTFail("Accepted stale update") } catch {}
        do { _ = try await command(["action":"read","path":"../note.txt"]); XCTFail("Accepted parent path") } catch {}
        XCTAssertEqual(try String(contentsOf:root.appendingPathComponent("note.txt"),encoding:.utf8),"second")
    }
}
