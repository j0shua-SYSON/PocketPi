import Foundation

struct AgentControls:Codable,Equatable {
    var webSearch = false
    var fileChanges = "ask"
    var browserChanges = "ask"
    private static var file:URL { Workspace().state.appendingPathComponent("pocketpi-controls.json") }
    static func load() -> Self {
        (try? JSONDecoder().decode(Self.self,from:Data(contentsOf:file))) ?? Self()
    }
    static func update(_ edit:(inout Self) -> Void) throws {
        var controls = load()
        edit(&controls)
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(controls).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
}
