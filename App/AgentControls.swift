import Foundation

/// What Pi may do without asking. Pi's extension (Browser/pi.mjs) and the browser read this file before every
/// action, so changes apply immediately. Each permission is "allow", "ask" or "deny".
struct AgentControls:Codable,Equatable {
    var webSearch = false
    /// Shell commands (Pi's bash tool).
    var commands = "allow"
    /// File writes and edits, including files Pi saves with its iOS device tool.
    var fileChanges = "allow"
    /// Clicks and form input on Pi's browser page.
    var browserChanges = "allow"
    /// A site's own setting for clicks and form input ("allow", "ask" or "deny"), keyed by origin such as
    /// "https://example.com", from the browser's page menu. Never Allow in `browserChanges` still wins.
    var browserSites: [String:String] = [:]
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
        browserSites = try values.decodeIfPresent([String:String].self,forKey:.browserSites) ?? [:]
        let saved = try values.decodeIfPresent(Int.self,forKey:.version) ?? 1
        let files = try values.decodeIfPresent(String.self,forKey:.fileChanges)
        let browser = try values.decodeIfPresent(String.self,forKey:.browserChanges)
        if saved < 2 {
            fileChanges = files ?? "allow"
            browserChanges = browser ?? "allow"
            commands = fileChanges
        } else {
            fileChanges = files ?? "allow"
            browserChanges = browser ?? "allow"
            commands = try values.decodeIfPresent(String.self,forKey:.commands) ?? fileChanges
        }
        let valid = ["allow","ask","deny"]
        guard (1...2).contains(saved), [commands,fileChanges,browserChanges,phone].allSatisfy(valid.contains),
              browserSites.values.allSatisfy(valid.contains) else { throw PocketError("Invalid permission settings.") }
        version = 2
    }

    private static var file:URL { Workspace().state.appendingPathComponent("pocketpi-controls.json") }
    private static func read() throws -> Self {
        do { return try JSONDecoder().decode(Self.self,from:Data(contentsOf:file)) }
        catch CocoaError.fileReadNoSuchFile { return Self() }
    }
    static var needsRepair:Bool { (try? read()) == nil }

    static func repair() throws {
        guard needsRepair else { return }
        var fresh = Self()
        fresh.apply(.readOnly)
        let previous = file.deletingLastPathComponent().appendingPathComponent("permissions-" + UUID().uuidString + ".bak")
        try FileManager.default.copyItem(at:file,to:previous)
        try JSONEncoder().encode(fresh).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }

    static func load() -> Self {
        do { return try read() }
        catch {
            var controls = Self()
            controls.apply(.readOnly)
            return controls
        }
    }
    static func update(_ edit:(inout Self) -> Void) throws {
        var controls = try read()
        edit(&controls)
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(controls).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
    /// Where sites' own browser settings were kept before they moved into this file, which Pi can read.
    static let legacySitesKey = "browserSitePermissions"
    /// Rewrites an older file in the current format before Pi starts, since Pi reads the raw values.
    static func migrate() {
        let defaults = UserDefaults.standard
        // Leave an existing file that can't be read
        // right now (such as before the first unlock) is left alone; the sites move on a later launch.
        let present = FileManager.default.fileExists(atPath:file.path)
        let saved = try? JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
        if !present || saved != nil, let sites = defaults.dictionary(forKey:legacySitesKey) as? [String:String] {
            do {
                try update { controls in
                    for (site,value) in sites where controls.browserSites[site] == nil { controls.browserSites[site] = value }
                }
                defaults.removeObject(forKey:legacySitesKey)
            } catch {}
        }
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
            case .ask: String(localized:"Pi asks before it runs a command, changes a file, clicks or types in its browser page, or uses your iPhone’s data.")
            case .readOnly: String(localized:"Pi can read and search files, but can’t run commands, change files, click or type in its browser page, or use your iPhone’s data.")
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
