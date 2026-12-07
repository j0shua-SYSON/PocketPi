import XCTest

final class PiSettingsFileTests:XCTestCase {
    func testPendingSettingsSurviveReopeningAndMergeWithPiChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let url = folder.appendingPathComponent("settings.json")
        let file = PiSettingsFile(url:url)
        try file.stage("retry.enabled",value:false)
        try file.stage("images.autoResize",value:true)
        let reopened = PiSettingsFile(url:url)
        XCTAssertEqual(PiSettingsFile.value("retry.enabled",in:try reopened.effective()) as? Bool,false)
        try Data(#"{"defaultModel":"other","retry":{"maxRetries":7}}"#.utf8).write(to:url)
        try reopened.commitPending()
        try reopened.commitPending()
        let saved = try reopened.read()
        XCTAssertEqual(saved["defaultModel"] as? String,"other")
        XCTAssertEqual(PiSettingsFile.value("retry.maxRetries",in:saved) as? Int,7)
        XCTAssertEqual(PiSettingsFile.value("images.autoResize",in:saved) as? Bool,true)
    }
    func testDiskFailureLeavesLocalPreferenceUntouchedAndEditsCanBeRetried() throws {
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let file = PiSettingsFile(url:folder.appendingPathComponent("settings.json"))
        let defaults = try XCTUnwrap(UserDefaults(suiteName:id))
        defer {
            defaults.removePersistentDomain(forName:id)
            try? FileManager.default.removeItem(at:folder)
        }
        defaults.set("steer",forKey:"duringTurn")
        let changes:PiSettingsFile.Values = ["retry.enabled":false, "retry.maxRetries":7, "enableSkillCommands":false]

        XCTAssertThrowsError(try file.save(changes,duringTurn:"followUp",defaults:defaults))
        XCTAssertEqual(defaults.string(forKey:"duringTurn"),"steer")

        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data(#"{"defaultProvider":"fixture","retry":{"extra":1}}"#.utf8).write(to:file.url)
        try file.save(changes,duringTurn:"followUp",defaults:defaults)
        let saved = try file.read()
        XCTAssertEqual(defaults.string(forKey:"duringTurn"),"followUp")
        XCTAssertEqual(saved["defaultProvider"] as? String,"fixture")
        XCTAssertEqual(saved["enableSkillCommands"] as? Bool,false)
        XCTAssertEqual(PiSettingsFile.value("retry.extra",in:saved) as? Int,1)
        XCTAssertEqual(PiSettingsFile.value("retry.maxRetries",in:saved) as? Int,7)
        XCTAssertEqual(PiSettingsFile.value("retry.enabled",in:saved) as? Bool,false)
    }
}
