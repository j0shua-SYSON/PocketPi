import XCTest

final class ProviderLibraryTests:XCTestCase {
    func testNewImportRetainsOlderModelsAndOtherProviders() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:base) }
        let library = ProviderLibrary(state:base)
        let preset = ProviderPreset(id:"test-key",name:"Test",fields:[.init(key:"key",label:"API key",secret:true)],defaultModel:nil)
        try library.savePreset(preset,values:["key":"local-test-only"])
        func imported(_ models:[ProviderLibrary.Object]) throws -> Data {
            try JSONSerialization.data(withJSONObject:["providers":["example":["api":"openai-completions","baseUrl":"https://example.org/v1","models":models]]])
        }
        try library.importProviders(imported([["id":"old","input":["text","image"]]]))
        try library.importProviders(imported([["id":"new"]]))
        try library.importProviders(imported([["id":"new","name":"Updated"]]))
        let entries = try XCTUnwrap(try library.custom("example")?["models"] as? [ProviderLibrary.Object])
        XCTAssertEqual(entries.compactMap { $0["id"] as? String },["new","old"])
        XCTAssertEqual(entries.first?["name"] as? String,"Updated")
        XCTAssertEqual(entries.last?["input"] as? [String],["text","image"])
        XCTAssertThrowsError(try library.importProviders(imported([["name":"Missing ID"]])))
        XCTAssertEqual(try library.credential("test-key")["key"] as? String,"local-test-only")
        try library.remove("example")
        XCTAssertEqual(try library.configured(),["test-key"])
    }
}
