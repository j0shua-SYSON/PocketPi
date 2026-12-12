import CryptoKit
import Foundation

struct WorkstationArchive {
    struct Manifest: Codable {
        let format: Int
        let created: Date
        let linux: String?
        let checksum: String
    }

    let workspace: Workspace
    private let fm = FileManager.default
    let defaults: UserDefaults
    let resetCredentials: () throws -> Void
    let domain: String
    init(workspace:Workspace,defaults:UserDefaults = .standard,domain:String = Bundle.main.bundleIdentifier ?? "com.j0shua.PocketPi",
         resetCredentials:@escaping () throws -> Void = {
            try DeviceSecret.set(nil,account:"pi.provider.credentials")
            // The Brave key is bound to the same fixed service on this device.
         }) {
        self.workspace = workspace; self.defaults = defaults; self.domain = domain
        self.resetCredentials = resetCredentials
    }
    private static let currentRoot = "Linux-1.8.0-v1"
    private static let legacyRoot = "Linux-1.0.2-v3"
    private let sections = ["Documents", "Pi", "Drafts", "DraftMedia", "WebSearch.json"]
    private let preferences = ["duringTurn", "keepScreenAwake", "terminalFontSize", "terminalOptionMeta", "workspaceFileSort", "sessionTitles", "draftLocations", "model", "recentModelIDs", "lastModelName", "pinnedSessions", "knownProviderModels", "latestProviderModels", "currentFolder", "browserHistory.agent", "browserHistory.personal", "notifyWhenFinished", "backgroundLocationMode", "restoreProviderIDs", "snippets", "defaultThinkingLevel", "haptics", "usagePeriod", "budget.enabled", "budget.limit", "budget.stop"]

    var directory: URL { workspace.support.appendingPathComponent("Workstation Transfers", isDirectory: true) }
    var recovery: URL { directory.appendingPathComponent("Last Restore") }
    var undoRequest: URL { directory.appendingPathComponent("Undo Requested") }
    var pending: URL { directory.appendingPathComponent("Pending") }
    var exportRequest: URL { directory.appendingPathComponent("Export Requested") }
    var exported: URL { directory.appendingPathComponent("PocketPi-System.tar.gz") }
    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    func prepare() throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var url = directory, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    private func newFolder() throws -> URL {
        try prepare()
        let folder = directory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func location(_ name: String) -> URL {
        name == "Documents" ? workspace.documents : workspace.support.appendingPathComponent(name)
    }

    private func portablePreference(_ name: String) -> Bool {
        preferences.contains(name) || name.hasPrefix("lastSession.")
    }

    private func excludedState(_ name: String) -> Bool {
        ["browser-ipc", "device-ipc", "test-package-registry", "guest-stderr.log", "trace.log"].contains(name) ||
        ["auth.json", "models.json.", "provider-change.json"].contains(where: { name.hasPrefix($0) })
    }

    // Model metadata is portable. Credentials can also appear in per-model headers or endpoint URLs.
    private func portableModels(_ value: Any) throws -> Any {
        if let rows = value as? [Any] { return try rows.map(portableModels) }
        guard let dict = value as? [String:Any] else { return value }
        var result = [String:Any]()
        for (key, item) in dict {
            if ["headers","apikey","env","token","authorization","credentials","password","secret"].contains(key.lowercased()) {
                if key == "apiKey", item as? String == "local" { result[key] = "local" }
                continue
            }
            if key.lowercased() == "baseurl", let raw = item as? String {
                guard var url = URLComponents(string:raw) else { continue }
                url.user = nil; url.password = nil; url.query = nil; url.fragment = nil
                result[key] = url.string
            } else { result[key] = try portableModels(item) }
        }
        return result
    }

    private func copyState(to target: URL) throws {
        try fm.createDirectory(at:target,withIntermediateDirectories:false)
        guard exists(workspace.state) else { return }
        for file in try fm.contentsOfDirectory(at:workspace.state,includingPropertiesForKeys:nil) {
            try Task.checkCancellation()
            let name = file.lastPathComponent
            guard !excludedState(name) else { continue }
            let out = target.appendingPathComponent(name)
            if name == "models.json" {
                try regular(file)
                let data = try JSONSerialization.data(withJSONObject:portableModels(JSONSerialization.jsonObject(with:Data(contentsOf:file))),options:.sortedKeys)
                try data.write(to:out)
            } else { try fm.copyItem(at:file,to:out) }
        }
    }

    private func regular(_ url: URL) throws {
        let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw PocketError("Expected an ordinary file in the backup.") }
    }

    private func digest(_ folder: URL) throws -> String {
        var hash = SHA256()
        func field(_ s: String) { hash.update(data:Data(s.utf8)); hash.update(data:Data([0])) }
        func visit(_ dir: URL, _ prefix: String) throws {
            for item in try fm.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil).sorted(by:{ $0.lastPathComponent < $1.lastPathComponent }) {
                try Task.checkCancellation()
                let path = prefix + item.lastPathComponent
                if path == "manifest.json" { continue }
                let info = try item.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey])
                field(path)
                if info.isSymbolicLink == true {
                    let link = try fm.destinationOfSymbolicLink(atPath:item.path)
                    let top = folder.appendingPathComponent(String(path.split(separator:"/")[0])).resolvingSymlinksInPath().standardizedFileURL.path
                    let target = item.deletingLastPathComponent().appendingPathComponent(link).resolvingSymlinksInPath().standardizedFileURL.path
                    guard path.contains("/"), !link.hasPrefix("/"), target.hasPrefix(top + "/") || target == top else { throw PocketError("A symbolic link points outside its backup folder: " + path) }
                    field("link"); field(link)
                } else if info.isDirectory == true {
                    field("folder"); try visit(item,path + "/")
                } else {
                    try regular(item)
                    let handle = try FileHandle(forReadingFrom:item)
                    defer { try? handle.close() }
                    var content = SHA256()
                    while let bytes = try handle.read(upToCount:256 * 1024), !bytes.isEmpty { try Task.checkCancellation(); content.update(data:bytes) }
                    field("file"); hash.update(data:Data(content.finalize()))
                }
            }
        }
        try visit(folder,"")
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    private func transfer(_ a: URL, _ b: URL, using operation: (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafeMutablePointer<CChar>?, Int32) -> Int32) throws {
        var message = [CChar](repeating:0,count:1024)
        guard operation(a.path,b.path,&message,1024) == 0 else { throw PocketError(String(cString:message)) }
    }

    private func portableFolders(in stage: URL, backupFolder: URL?) throws -> [MountedFolder] {
        let selected = Set(defaults.stringArray(forKey:"backupIncludedFolderIDs") ?? [])
        var entries = Folders.savedEntries(in:defaults)
        for i in entries.indices {
            let entry = entries[i]
            entries[i].bookmark = nil
            guard selected.contains(entry.id.uuidString), entry.workspacePath == nil else { continue }
            guard let bookmark = entry.bookmark else { throw PocketError("Reconnect " + entry.name + " before backing up its files.") }
            var stale = false
            let url = try URL(resolvingBookmarkData:bookmark,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
            let grant = PickedDocument(url,inPlace:true)
            try withExtendedLifetime(grant) {
                if Folders.workspacePath(stage,root:url) != nil || backupFolder.map({ Folders.workspacePath($0,root:url) != nil }) == true {
                    throw PocketError("Choose a backup destination outside " + entry.name + " to include that folder.")
                }
                let docs = stage.appendingPathComponent("Documents")
                let name = (entry.name as NSString).lastPathComponent
                let display = ["",".","..","/"].contains(name) ? "Project" : name
                var path = "Restored Folders/" + entry.id.uuidString + "/" + display
                var suffix = 1
                while exists(docs.appendingPathComponent(path)) {
                    suffix += 1
                    path = "Restored Folders/" + entry.id.uuidString + "-" + String(suffix) + "/" + display
                }
                let dest = docs.appendingPathComponent(path)
                guard Folders.workspacePath(dest,root:docs) == path else { throw PocketError("The restored folder destination is unavailable.") }
                try fm.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
                try WorkstationBackups.coordinate(url,write:false) { try fm.copyItem(at:$0,to:dest) }
                entries[i].workspacePath = path
            }
        }
        return entries
    }

    func create(at output: URL, linux: Bool, skipChecksum: String? = nil, backupFolder: URL? = nil) throws -> String {
        let stage = try newFolder()
        defer { try? fm.removeItem(at:stage) }
        for name in sections {
            try Task.checkCancellation()
            let source = location(name), out = stage.appendingPathComponent(name)
            if name == "Pi" { try copyState(to:out) }
            else if name == "WebSearch.json", exists(source) {
                try regular(source)
                var search = try JSONDecoder().decode(SearchConfiguration.self,from:Data(contentsOf:source))
                search.key = ""
                try JSONEncoder().encode(search).write(to:out)
            } else if exists(source) { try fm.copyItem(at:source,to:out) }
            else if name != "WebSearch.json" { try fm.createDirectory(at:out,withIntermediateDirectories:false) }
        }
        var prefs = defaults.persistentDomain(forName:domain)?.filter { portablePreference($0.key) } ?? [:]
        if let auth = try? JSONSerialization.jsonObject(with:Data(contentsOf:workspace.state.appendingPathComponent("auth.json"))) as? [String:Any] {
            prefs["restoreProviderIDs"] = Array(auth.keys).sorted()
        } else {
            prefs.removeValue(forKey:"restoreProviderIDs")
        }
        let folders = try portableFolders(in:stage,backupFolder:backupFolder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        prefs["folderBookmarks"] = try encoder.encode(folders)
        try PropertyListSerialization.data(fromPropertyList:prefs,format:.xml,options:0).write(to:stage.appendingPathComponent("preferences.plist"))
        var root: String?
        if linux {
            let installed = exists(location(Self.currentRoot)) ? Self.currentRoot : Self.legacyRoot
            try transfer(location(installed),stage.appendingPathComponent("linux.tar.gz"),using:pp_export)
            root = installed
        }
        let checksum = try digest(stage)
        if checksum == skipChecksum { return checksum }
        let manifest = Manifest(format:1,created:Date(),linux:root,checksum:checksum)
        try JSONEncoder().encode(manifest).write(to:stage.appendingPathComponent("manifest.json"))
        try transfer(stage,output,using:pp_pack)
        return checksum
    }

    func stageRestore(from archive: URL) throws {
        try prepare()
        guard !exists(pending) else { throw PocketError("A restore is already queued. Reopen PocketPi first.") }
        let stage = try newFolder()
        defer { if exists(stage) { try? fm.removeItem(at:stage) } }
        let content = stage.appendingPathComponent("Contents")
        try fm.createDirectory(at:content,withIntermediateDirectories:false)
        try transfer(archive,content.resolvingSymlinksInPath(),using:pp_unpack)
        let manifestURL = content.appendingPathComponent("manifest.json")
        try regular(manifestURL)
        guard (try manifestURL.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max) < 4096 else { throw PocketError("Invalid backup manifest.") }
        let manifest = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:manifestURL))
        guard manifest.format == 1, [nil,Self.currentRoot,Self.legacyRoot].contains(manifest.linux),
              try digest(content) == manifest.checksum else { throw PocketError("The backup is incomplete or uses an unsupported format.") }
        let names = Set(try fm.contentsOfDirectory(atPath:content.path))
        let required = Set(["manifest.json","preferences.plist","Documents","Pi","Drafts","DraftMedia"])
        let optional: Set<String> = manifest.linux == nil ? ["WebSearch.json"] : ["WebSearch.json","linux.tar.gz"]
        guard required.isSubset(of:names), names.isSubset(of:required.union(optional)) else { throw PocketError("The backup is missing workstation data.") }
        for name in ["Documents","Pi","Drafts","DraftMedia"] {
            let v = try content.appendingPathComponent(name).resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard v.isDirectory == true, v.isSymbolicLink != true else { throw PocketError("Invalid workstation folder.") }
        }
        let pi = content.appendingPathComponent("Pi")
        guard try !fm.contentsOfDirectory(atPath:pi.path).contains(where:excludedState) else { throw PocketError("This backup contains device-specific Pi credentials or requests.") }
        let models = pi.appendingPathComponent("models.json")
        if exists(models) {
            try regular(models)
            let json = try JSONSerialization.jsonObject(with:Data(contentsOf:models))
            guard json is [String:Any] else { throw PocketError("Invalid model configuration.") }
            let safe = try portableModels(json)
            try JSONSerialization.data(withJSONObject:safe,options:.sortedKeys).write(to:models,options:.atomic)
        }
        let search = content.appendingPathComponent("WebSearch.json")
        if exists(search) {
            try regular(search)
            var settings = try JSONDecoder().decode(SearchConfiguration.self,from:Data(contentsOf:search))
            settings.key = ""
            try JSONEncoder().encode(settings).write(to:search,options:.atomic)
        }
        _ = try readPreferences(content)
        if let installed = manifest.linux {
            let tar = content.appendingPathComponent("linux.tar.gz"), root = content.appendingPathComponent(installed)
            try regular(tar)
            try transfer(tar,root,using:pp_import_checked)
            guard exists(root.appendingPathComponent("data/bin/sh")), exists(root.appendingPathComponent("data/usr/local/bin/bun")) else { throw PocketError("The archive does not contain a PocketPi Linux installation.") }
            try fm.removeItem(at:tar)
        }
        try fm.createDirectory(at:stage.appendingPathComponent("Previous"),withIntermediateDirectories:false)
        try fm.moveItem(at:stage,to:pending)
    }

    private func readPreferences(_ content: URL) throws -> [String:Any] {
        let file = content.appendingPathComponent("preferences.plist")
        try regular(file)
        guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 32*1024*1024,
              let prefs = try PropertyListSerialization.propertyList(from:Data(contentsOf:file),format:nil) as? [String:Any] else { throw PocketError("The backup preferences are invalid.") }
        guard let bytes = prefs["folderBookmarks"] as? Data else { throw PocketError("Missing saved folder list.") }
        do {
            let folders = try JSONDecoder().decode([MountedFolder].self,from:bytes)
            let ids = Set(folders.map(\.id))
            if let active = prefs["currentFolder"] {
                guard let key = active as? String, key == "workspace" || UUID(uuidString:key).map(ids.contains) == true else {
                    throw PocketError("The selected folder isn’t in this backup.")
                }
            }
            guard ids.count == folders.count, folders.allSatisfy({ $0.bookmark == nil && !($0.workspacePath?.hasPrefix("/") ?? false) && !($0.workspacePath?.split(separator:"/").contains("..") ?? false) }) else { throw PocketError("Invalid saved folder connection.") }
        }
        return prefs
    }

    // Runs before creating Notebook or mounting Linux. Each rename is recoverable
    // after termination. Source and previous locations are on the same volume.
    private func backupPreferences(to old: URL) throws {
        let file = old.appendingPathComponent(".original-preferences")
        if !exists(file) {
            let prefs = defaults.persistentDomain(forName:domain) ?? [:]
            try PropertyListSerialization.data(fromPropertyList:prefs,format:.binary,options:0).write(to:file,options:.atomic)
        }
    }
    func requestUndo() throws {
        let transaction = exists(pending) ? pending : recovery
        guard exists(transaction) else { throw PocketError("There’s no restore to undo.") }
        let token = Data(UUID().uuidString.utf8)
        try token.write(to:transaction.appendingPathComponent(".undo-id"),options:.atomic)
        try token.write(to:undoRequest,options:.atomic)
    }

    private func undo() throws {
        if try Data(contentsOf:undoRequest).isEmpty {
            guard exists(pending) || exists(recovery) else { try fm.removeItem(at:undoRequest); return }
            try requestUndo()
        }
        let token = try Data(contentsOf:undoRequest)
        let transaction = exists(pending) ? pending : recovery
        guard (try? Data(contentsOf:transaction.appendingPathComponent(".undo-id"))) == token else {
            try fm.removeItem(at:undoRequest)
            return
        }
        guard exists(transaction) else { try fm.removeItem(at:undoRequest); return }
        let old = transaction.appendingPathComponent("Previous")
        let prefs = old.appendingPathComponent(".original-preferences")
        for name in sections + [Self.currentRoot,Self.legacyRoot,"PiModules-1.8.0"] {
            let dst = location(name), prev = old.appendingPathComponent(name)
            if exists(prev) {
                if exists(dst) { try fm.removeItem(at:dst) }
                try fm.moveItem(at:prev,to:dst)
            } else if exists(old.appendingPathComponent(".absent-" + name)), exists(dst) {
                try fm.removeItem(at:dst)
            }
        }
        if exists(prefs), let original = try PropertyListSerialization.propertyList(from:Data(contentsOf:prefs),format:nil) as? [String:Any] {
            try resetCredentials()
            for key in defaults.dictionaryRepresentation().keys where portablePreference(key) || ["folderBookmarks","detachedFolderIDs",ProjectSecrets.reviewKey].contains(key) { defaults.removeObject(forKey:key) }
            for (key,value) in original where portablePreference(key) || ["folderBookmarks","detachedFolderIDs",ProjectSecrets.reviewKey].contains(key) { defaults.set(value,forKey:key) }
            defaults.synchronize()
        }
        let retired = directory.appendingPathComponent(UUID().uuidString)
        try fm.moveItem(at:transaction,to:retired)
        try fm.removeItem(at:undoRequest)
        try? fm.removeItem(at:retired)
    }

    func performPending() throws {
        if exists(undoRequest) { try undo() }
        if exists(pending) {
            let content = pending.appendingPathComponent("Contents"), old = pending.appendingPathComponent("Previous")
            let manifest = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:content.appendingPathComponent("manifest.json")))
            let prefs = try readPreferences(content)
            try backupPreferences(to:old)
            var entries = sections
            if manifest.linux != nil { entries += [Self.currentRoot,Self.legacyRoot,"PiModules-1.8.0"] }
            for name in entries {
                let src = content.appendingPathComponent(name), dest = location(name), prev = old.appendingPathComponent(name)
                let done = old.appendingPathComponent(".installed-" + name)
                if exists(done) { continue }
                let absent = old.appendingPathComponent(".absent-" + name)
                if !exists(prev) && !exists(absent) {
                    if exists(dest) { try fm.moveItem(at:dest,to:prev) }
                    else { try Data().write(to:absent,options:.atomic) }
                }
                if exists(src) { try fm.moveItem(at:src,to:dest) }
                try Data().write(to:done,options:.atomic)
            }
            try resetCredentials()
            for key in defaults.dictionaryRepresentation().keys where portablePreference(key) || ["folderBookmarks","detachedFolderIDs",ProjectSecrets.reviewKey].contains(key) { defaults.removeObject(forKey:key) }
            for (key,value) in prefs where portablePreference(key) || key == "folderBookmarks" { defaults.set(value,forKey:key) }
            // A backup may include executable extensions and projects. Keep
            // this device’s environment out until its owner has reviewed them.
            defaults.set(true,forKey:ProjectSecrets.reviewKey)
            defaults.synchronize()
            if exists(recovery) { try fm.removeItem(at:recovery) }
            try fm.moveItem(at:pending,to:recovery)
        }
        if exists(exportRequest) {
            let tmp = directory.appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at:tmp) }
            _ = try create(at:tmp,linux:true)
            if exists(exported) { _ = try fm.replaceItemAt(exported,withItemAt:tmp) }
            else { try fm.moveItem(at:tmp,to:exported) }
            try fm.removeItem(at:exportRequest)
        }
    }
}
