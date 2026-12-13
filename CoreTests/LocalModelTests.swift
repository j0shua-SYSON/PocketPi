import XCTest
@testable import PocketPi

final class LocalModelTests:XCTestCase {
    func testCatalogPinsEveryAssetAndExcludesCode() throws {
        let models = LocalModel.all
        XCTAssertGreaterThan(models.count,90)
        XCTAssertEqual(Set(models.map(\.id)).count,models.count)
        for model in models {
            XCTAssertNotNil(model.id.range(of:"^[A-Za-z0-9._-]+$",options:.regularExpression))
            XCTAssertEqual(model.revision.count,40)
            XCTAssertTrue(model.revision.allSatisfy(\.isHexDigit))
            XCTAssertGreaterThan(model.kv,0)
            let files = Set(model.files.map(\.file))
            XCTAssertEqual(files.count,model.files.count)
            XCTAssertTrue(["config.json","tokenizer_config.json","tokenizer.json"].allSatisfy(files.contains))
            XCTAssertTrue(files.contains { $0.hasSuffix(".safetensors") })
            for file in model.files {
                XCTAssertFalse(file.file.contains("/"))
                XCTAssertTrue(["json","safetensors","jinja"].contains((file.file as NSString).pathExtension))
                XCTAssertGreaterThan(file.bytes,0)
                XCTAssertTrue(file.digest.allSatisfy(\.isHexDigit))
                XCTAssertTrue([40,64].contains(file.digest.count))
                if file.file.hasSuffix(".safetensors") { XCTAssertEqual(file.digest.count,64) }
            }
        }
    }

    @MainActor func testCompatibleQuantizationAndDeviceFilters() throws {
        let mb = LocalCapacity.mb
        func device(_ ram:Int64,tablet:Bool = false,free:Int64 = 9000,gpu:Int64 = 11000) -> LocalCapacity {
            LocalCapacity(tablet:tablet,ram:ram*1024*mb,available:free*mb,gpu:gpu*mb)
        }
        let small = try XCTUnwrap(LocalModel.all.first { $0.id == "Qwen3.5-0.8B-4bit" })
        let large = try XCTUnwrap(LocalModel.all.first { $0.id == "Qwen3.5-9B-4bit" })
        XCTAssertTrue(small.tools && small.current)
        XCTAssertTrue(device(6).canRun(small))
        XCTAssertFalse(device(6,gpu:0).canRun(small))
        XCTAssertFalse(device(8,free:300).canRun(small))
        XCTAssertFalse(device(8).canRun(large))
        XCTAssertFalse(device(12).canRun(large))
        XCTAssertFalse(device(6,tablet:true).canRun(large))
        XCTAssertTrue(device(16,tablet:true).canRun(large))
        XCTAssertFalse(device(16,tablet:true,free:3100).canRun(large))
        let group = try XCTUnwrap(LocalModelsView.groups(LocalModel.all).first { $0.id == small.name })
        XCTAssertEqual(group.first.id,small.id)
        XCTAssertTrue(group.options.contains { $0.quantization == "8-bit" })
    }

    func testVerifiedWeightsAndLocalOnlyStartup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = Workspace(documents:root,support:root)
        let ipc = workspace.state.appendingPathComponent("browser-ipc")
        try FileManager.default.createDirectory(at:ipc,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let file = root.appendingPathComponent("model.safetensors")
        let asset = LocalModel.Asset(file:"model.safetensors",bytes:3,digest:"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data("abc".utf8).write(to:file)
        try LocalModelDownload.verify(file,asset:asset)
        try Data("bad".utf8).write(to:file)
        XCTAssertThrowsError(try LocalModelDownload.verify(file,asset:asset))
        try Data("ab".utf8).write(to:file)
        XCTAssertThrowsError(try LocalModelDownload.verify(file,asset:asset))
        let manifest = ipc.appendingPathComponent("local.json")
        try Data("[]".utf8).write(to:manifest)
        XCTAssertFalse(workspace.hasConfiguration)
        let model = try XCTUnwrap(LocalModel.all.first)
        try JSONSerialization.data(withJSONObject:[model.manifestEntry]).write(to:manifest)
        XCTAssertTrue(workspace.hasConfiguration)
    }
}
