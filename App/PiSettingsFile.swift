import Foundation

struct PiSettingsFile {
    let url:URL
    typealias Values = [String:Any]

    func read() throws -> Values {
        guard FileManager.default.fileExists(atPath:url.path) else { return [:] }
        guard let value = try JSONSerialization.jsonObject(with:Data(contentsOf:url)) as? Values else {
            throw PocketError("Pi’s settings file could not be read.")
        }
        return value
    }
    static func value(_ path:String,in root:Values) -> Any? {
        let parts = path.split(separator:".",maxSplits:1).map(String.init)
        if parts.count == 2 { return (root[parts[0]] as? Values)?[parts[1]] }
        return root[path]
    }
    func apply(_ changes:Values) throws {
        var root = try read()
        for (path,value) in changes {
            let parts = path.split(separator:".",maxSplits:1).map(String.init)
            if parts.count == 2 {
                if root[parts[0]] != nil && !(root[parts[0]] is Values) { throw PocketError("Check the existing Pi setting for " + parts[0] + ".") }
                var section = root[parts[0]] as? Values ?? [:]
                section[parts[1]] = value
                root[parts[0]] = section
            } else { root[path] = value }
        }
        try JSONSerialization.data(withJSONObject:root,options:[.prettyPrinted,.sortedKeys]).write(to:url,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }

    func save(_ changes:Values,duringTurn:String,defaults:UserDefaults = .standard) throws {
        if !changes.isEmpty { try apply(changes) }
        defaults.set(duringTurn,forKey:"duringTurn")
    }
}
