import Foundation

struct PiSettingsFile {
    let url:URL
    typealias Values = [String:Any]

    func read() throws -> Values {
        guard FileManager.default.fileExists(atPath:url.path) else { return [:] }
        guard let value = try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? Values else {
            throw PocketError(String(localized:"Pi’s settings file could not be read."))
        }
        return value
    }
    // Only quarantine bytes that were successfully read and have invalid content.
    // A protected or offline file must never be mistaken for a corrupt one.
    func recoverForBoot() throws -> URL? {
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        let bytes = try Data(contentsOf:url)
        if let object = (try? JSONSerialization.jsonObject(with:bytes)) as? Values,
           object["images"] == nil || object["images"] is Values { return nil }
        return try backup()
    }

    @discardableResult func backup() throws -> URL {
        let fm = FileManager.default
        var target = url.appendingPathExtension("bak")
        if fm.fileExists(atPath:target.path) { target = url.appendingPathExtension(UUID().uuidString + ".bak") }
        try fm.moveItem(at:url,to:target)
        return target
    }
    static func value(_ path:String,in root:Values) -> Any? {
        let parts = path.split(separator:".",maxSplits:1).map(String.init)
        if parts.count == 2 { return (root[parts[0]] as? Values)?[parts[1]] }
        return root[path]
    }
    private var pendingFile:URL { url.deletingLastPathComponent().appendingPathComponent("settings-pending.json") }
    private static let lock = NSLock()
    private func pending() throws -> Values {
        guard FileManager.default.fileExists(atPath:pendingFile.path) else { return [:] }
        guard let values = try JSONSerialization.jsonObject(with:Data(contentsOf:pendingFile)) as? Values else { throw PocketError(String(localized:"Couldn’t read saved settings changes.")) }
        return values
    }
    func effective() throws -> Values {
        Self.lock.lock(); defer { Self.lock.unlock() }
        return try Self.merging(pending(),into:read())
    }
    func stage(_ key:String,value:Any) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var changes = try pending()
        changes[key] = value
        try FileManager.default.createDirectory(at:pendingFile.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:changes).write(to:pendingFile,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
    func commitPending() throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let changes = try pending()
        guard !changes.isEmpty else { return }
        try apply(changes)
        try FileManager.default.removeItem(at:pendingFile)
    }
    private static func merging(_ changes:Values,into values:Values) throws -> Values {
        var root = values
        for (path,value) in changes {
            let parts = path.split(separator:".",maxSplits:1).map(String.init)
            if parts.count == 2 {
                if root[parts[0]] != nil && !(root[parts[0]] is Values) { throw PocketError("Check the existing Pi setting for " + parts[0] + ".") }
                var section = root[parts[0]] as? Values ?? [:]
                section[parts[1]] = value
                root[parts[0]] = section
            } else { root[path] = value }
        }
        return root
    }
    func apply(_ changes:Values) throws {
        let root = try Self.merging(changes,into:read())
        try JSONSerialization.data(withJSONObject:root,options:[.prettyPrinted,.sortedKeys]).write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }

    func save(_ changes:Values,duringTurn:String,defaults:UserDefaults = .standard) throws {
        if !changes.isEmpty { try apply(changes) }
        defaults.set(duringTurn,forKey:"duringTurn")
    }
}
