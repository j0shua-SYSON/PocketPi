import OSLog
import Foundation

struct MountedFolder: Codable, Identifiable {
    let id: UUID
    var name: String
    var bookmark: Data?
    var workspacePath: String?
    var needsAccess = false
    var connecting = false
    var accessIssue:String?
    var resolvedURL:URL?
    private enum CodingKeys: String, CodingKey { case id, name, bookmark, workspacePath }
    var point: String { "/mnt/" + id.uuidString.lowercased() }
}

// Accessed on the RPC control queue. A security scope lives as long as its mount.
final class Folders {
    private(set) var entries: [MountedFolder] = []
    private(set) var active: UUID?
    // Detached folder identities contain no access grants. Reconnection requires a fresh pick.
    private var detached:[String:UUID] = (UserDefaults.standard.dictionary(forKey:"detachedFolderIDs") as? [String:String] ?? [:]).compactMapValues(UUID.init(uuidString:))
    private var scopes: [UUID: (url:URL, scoped:Bool)] = [:]
    var cwd: String { entries.first(where: { $0.id == active })?.point ?? "/workspace" }

    static func savedEntries(in defaults:UserDefaults = .standard) -> [MountedFolder] {
        defaults.data(forKey:"folderBookmarks").flatMap { try? JSONDecoder().decode([MountedFolder].self,from:$0) } ?? []
    }
    private var attempts:[UUID:UUID] = [:]
    func restoreSelection() {
        entries = Self.savedEntries()
        active = UserDefaults.standard.string(forKey:"currentFolder").flatMap(UUID.init(uuidString:))
        if let active, !entries.contains(where:{ $0.id == active }) {
            self.active = nil
            UserDefaults.standard.removeObject(forKey:"currentFolder")
        }
        for i in entries.indices { entries[i].connecting = true }
    }
    var activeReady:Bool { active == nil || active.flatMap { scopes[$0] } != nil }
    func connect(_ id:UUID,on queue:DispatchQueue,changed:@escaping () -> Void) {
        guard let index = entries.firstIndex(where:{ $0.id == id }), scopes[id] == nil, attempts[id] == nil else { return }
        let entry = entries[index], ticket = UUID()
        attempts[id] = ticket; entries[index].connecting = true; entries[index].accessIssue = nil
        changed()
        func finish(_ result:Result<PickedDocument,Error>) {
            guard attempts[id] == ticket, let i = entries.firstIndex(where:{ $0.id == id }) else { return }
            attempts[id] = nil; entries[i].connecting = false
            do {
                let access = try result.get()
                try withExtendedLifetime(access) {
                    let url = access.url
                    try mount(entry,at:url,checked:true)
                    entries[i].resolvedURL = url
                    entries[i].name = displayName(url)
                    entries[i].workspacePath = Self.workspacePath(url,root:Workspace().documents)
                    if let data = try? bookmark(url) { entries[i].bookmark = data }
                }
                entries[i].needsAccess = false; save()
            } catch {
                entries[i].needsAccess = true
                let code = (error as NSError).code
                entries[i].accessIssue = code == NSFileReadNoSuchFileError || code == NSFileNoSuchFileError ? "Folder moved or drive disconnected" : error.localizedDescription
            }
            changed()
        }
        queue.asyncAfter(deadline:.now()+12) { finish(.failure(PocketError(String(localized:"The file provider hasn’t responded. Reconnect the drive or try again.")))) }
        DispatchQueue.global(qos:.utility).async {
            let result = Result { () throws -> PickedDocument in
                let root = Workspace().documents
                let path = entry.workspacePath.map { root.appendingPathComponent($0,isDirectory:true) }
                let target:URL
                if let path, Self.workspacePath(path,root:root) == entry.workspacePath, FileManager.default.fileExists(atPath:path.path) { target = path }
                else if let data = entry.bookmark {
                    var stale = false
                    target = try URL(resolvingBookmarkData:data,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
                } else { throw PocketError(String(localized:"This folder moved. Reconnect it in Files.")) }
                let access = PickedDocument(target,inPlace:true)
                var issue:NSError?, isFolder = false
                NSFileCoordinator().coordinate(readingItemAt:target,options:[],error:&issue) { url in
                    isFolder = (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true
                }
                if let issue { throw issue }
                guard isFolder else { throw PocketError(String(localized:"This folder is unavailable. Reconnect it in Files.")) }
                return access
            }
            queue.async { finish(result) }
        }
    }
    func add(_ url: URL, renewing id: UUID? = nil) throws {
        let scoped = try beginAccess(url)
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        if let existing = scopes.first(where: { $0.value.url.resolvingSymlinksInPath().standardizedFileURL == canonical }) {
            if let id, existing.key != id { throw PocketError(String(localized:"That folder is already connected. Choose the folder you want to reconnect.")) }
            if id == nil { try select(existing.key) }
            return
        }
        let path = Self.workspacePath(url, root: Workspace().documents)
        // PocketPi Files is always available; mounting it again would split its chats into a second list.
        if path == "" {
            guard id == nil else { throw PocketError(String(localized:"Choose the folder you’re reconnecting, not PocketPi Files.")) }
            try select(nil); return
        }
        let known = entries.firstIndex { entry in
            if let id { return entry.id == id }
            if let path, entry.workspacePath == path { return true }
            guard entry.needsAccess, let data = entry.bookmark else { return false }
            var stale = false
            let old = try? URL(resolvingBookmarkData:data,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
            return old?.resolvingSymlinksInPath().standardizedFileURL == canonical
        }
        let index = known
        let key = path.map { "workspace:" + $0 } ?? canonical.path
        if let id, index == nil || scopes[id] != nil { throw PocketError(String(localized:"This folder connection changed. Reopen Folders and reconnect it.")) }
        let entry = MountedFolder(id: known.map { entries[$0].id } ?? detached[key] ?? UUID(), name: displayName(url),
                                  bookmark: path == nil ? try bookmark(url) : try? bookmark(url), workspacePath: path,resolvedURL:url)
        try mount(entry, at: url)
        attempts[entry.id] = nil
        if let index { entries[index] = entry } else { entries.append(entry) }
        detached.removeValue(forKey:key)
        if id == nil { try select(entry.id) } else { save() }
    }

    func select(_ id: UUID?) throws {
        if let id, scopes[id] == nil { throw PocketError(String(localized:"Reconnect this folder in Files.")) }
        active = id
        save()
    }

    func remove(_ id: UUID) throws {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        guard active != id else { throw PocketError(String(localized:"Select another working folder first.")) }
        if let access = scopes[id] {
            guard pp_folder(nil, entry.point) == 0 else { throw PocketError(String(localized:"Pi is still using this folder. Stop the task or close its terminal and try again.")) }
            if access.scoped { access.url.stopAccessingSecurityScopedResource() }
            scopes[id] = nil
        }
        if let path = entry.workspacePath { detached["workspace:" + path] = id }
        else if let url = entry.resolvedURL { detached[url.resolvingSymlinksInPath().standardizedFileURL.path] = id }
        else if let data = entry.bookmark {
            var stale = false
            if let old = try? URL(resolvingBookmarkData:data,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale) {
                detached[old.resolvingSymlinksInPath().standardizedFileURL.path] = id
            }
        }
        attempts[id] = nil
        entries.removeAll { $0.id == id }
        save()
    }

    private func bookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    static func workspacePath(_ url: URL, root: URL) -> String? {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        let selected = url.resolvingSymlinksInPath().standardizedFileURL.path
        if selected == base { return "" }
        guard selected.hasPrefix(base + "/") else { return nil }
        return String(selected.dropFirst(base.count + 1))
    }
    private func beginAccess(_ url:URL) throws -> Bool {
        if url.startAccessingSecurityScopedResource() { return true }
        // Files can return an ordinary sandbox URL for our own Documents.
        guard Self.workspacePath(url, root: Workspace().documents) != nil else {
            throw PocketError(String(localized:"Reconnect this folder in Files."))
        }
        return false
    }
    private func mount(_ entry: MountedFolder, at url: URL,checked:Bool = false) throws {
        let scoped = try beginAccess(url)
        do {
            if checked {
                guard pp_folder(url.path,entry.point) == 0 else { throw PocketError(String(localized:"Couldn’t connect this folder. Try again.")) }
                scopes[entry.id] = (url,scoped); return
            }
            var coordination:NSError?
            var mountResult:Result<Void,Error>?
            NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&coordination) { resolved in
                mountResult = Result {
                    guard try resolved.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true else {
                        throw PocketError(String(localized:"Choose a folder in Files."))
                    }
                    let status = pp_folder(resolved.path,entry.point)
                    guard status == 0 else {
                        Logger(subsystem:"com.j0shua.PocketPi",category:"Folders").error("Folder connection failed with status \(status)")
                        throw PocketError(String(localized:"PocketPi couldn’t open this folder. Reconnect it in Files."))
                    }
                }
            }
            if let coordination { throw coordination }
            guard let mountResult else { throw PocketError(String(localized:"Files did not grant access to this folder.")) }
            try mountResult.get()
            scopes[entry.id] = (url,scoped)
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
    private func displayName(_ url:URL) -> String {
        (try? url.resourceValues(forKeys:[.localizedNameKey]).localizedName) ?? url.lastPathComponent
    }
    private func save() {
        UserDefaults.standard.set(detached.mapValues(\.uuidString),forKey:"detachedFolderIDs")
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: "folderBookmarks")
        UserDefaults.standard.set(active?.uuidString, forKey: "currentFolder")
    }
}
