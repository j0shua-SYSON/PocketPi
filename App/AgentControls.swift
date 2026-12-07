import Foundation

/// What Pi may do without asking. Pi's extension (Browser/pi.mjs) and the browser read this file before every
/// action, so changes apply immediately. Each permission is "allow", "ask" or "deny".
struct AgentControls:Codable,Equatable {
    var webSearch = false
    /// Shell commands (Pi's bash tool).
    var commands = "allow"
    /// File writes and edits.
    var fileChanges = "allow"
    /// Clicks and form input on Pi's browser page.
    var browserChanges = "allow"
    /// Pi's phone tool: calendar, reminders, contacts, photos, location, notifications and Shortcuts.
    var phone = "allow"
    /// Command prefixes, such as "npm test", that run without asking when commands are set to Ask First.
    var allowedCommands: [String] = []
    /// 1: one setting for commands and edits, "ask" written by default. 2: separate settings, full access by default.
    var version = 2

    init() {}
    init(from decoder:Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        webSearch = try values.decodeIfPresent(Bool.self,forKey:.webSearch) ?? false
        phone = try values.decodeIfPresent(String.self,forKey:.phone) ?? "allow"
        allowedCommands = try values.decodeIfPresent([String].self,forKey:.allowedCommands) ?? []
        let saved = try values.decodeIfPresent(Int.self,forKey:.version) ?? 1
        let files = try values.decodeIfPresent(String.self,forKey:.fileChanges)
        let browser = try values.decodeIfPresent(String.self,forKey:.browserChanges)
        if saved < 2 {
            // Version 1 saved "ask" whether or not anyone chose it, so it becomes full access;
            // a deliberate "Never Allow" stays.
            fileChanges = files == "deny" ? "deny" : "allow"
            browserChanges = browser == "deny" ? "deny" : "allow"
            commands = fileChanges
        } else {
            fileChanges = files ?? "allow"
            browserChanges = browser ?? "allow"
            commands = try values.decodeIfPresent(String.self,forKey:.commands) ?? fileChanges
        }
        version = 2
    }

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
    /// Rewrites an older file in the current format before Pi starts, since Pi reads the raw values.
    static func migrate() {
        guard let data = try? Data(contentsOf:file),
              let raw = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              (raw["version"] as? Int ?? 1) < 2 else { return }
        try? update { _ in }
    }

    /// The overall level shown in Settings.
    enum Level:String,CaseIterable,Identifiable {
        case full, ask, readOnly, custom
        var id:String { rawValue }
        var title:String {
            switch self {
            case .full: String(localized:"Full Access")
            case .ask: String(localized:"Ask First")
            case .readOnly: String(localized:"Read Only")
            case .custom: String(localized:"Custom")
            }
        }
        var detail:String {
            switch self {
            case .full: String(localized:"Pi runs commands, changes files, uses its browser page and your iPhone’s data and Shortcuts without asking.")
            case .ask: String(localized:"Pi asks before each command, file change, browser action and use of your iPhone’s data.")
            case .readOnly: String(localized:"Pi can read and search files, but can’t run commands, change files, click in its browser page or use your iPhone’s data.")
            case .custom: String(localized:"Set each kind of action below.")
            }
        }
        var policy:String? {
            switch self { case .full: "allow"; case .ask: "ask"; case .readOnly: "deny"; case .custom: nil }
        }
    }
    var level:Level {
        let all = Set([commands,fileChanges,browserChanges,phone])
        guard all.count == 1, let only = all.first else { return .custom }
        return Level.allCases.first { $0.policy == only } ?? .custom
    }
    mutating func apply(_ level:Level) {
        guard let policy = level.policy else { return }
        commands = policy; fileChanges = policy; browserChanges = policy; phone = policy
    }
}
