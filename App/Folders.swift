import Foundation

struct MountedFolder: Codable, Identifiable {
    let id: UUID
    var name: String
    var bookmark: Data?
    var workspacePath: String?
    var needsAccess = false
    private enum CodingKeys: String, CodingKey { case id, name, bookmark, workspacePath }
    var point: String { "/mnt/" + id.uuidString.lowercased() }
}

// Accessed on the RPC control queue. A security scope lives as long as its mount.
final class Folders {
    private(set) var entries: [MountedFolder] = []
    private(set) var active: UUID?
    private var scopes: [UUID: (url:URL, scoped:Bool)] = [:]
    var cwd: String { entries.first(where: { $0.id == active })?.point ?? "/workspace" }

    func restore() -> [String] {
        let saved = UserDefaults.standard.data(forKey: "folderBookmarks")
        entries = saved.flatMap { try? JSONDecoder().decode([MountedFolder].self, from: $0) } ?? []
        var missing: [String] = []
        for index in entries.indices {
            do {
                var stale = false
                let url: URL
                let root = Workspace().documents
                if let path = entries[index].workspacePath {
                    url = root.appendingPathComponent(path, isDirectory: true)
                    guard Self.workspacePath(url, root: root) == path else { throw PocketError("This workspace folder moved.") }
                } else if let saved = entries[index].bookmark {
                    url = try URL(resolvingBookmarkData: saved, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
                } else { throw PocketError("Select this folder again in Files.") }
                try mount(entries[index], at: url)
                if let path = Self.workspacePath(url, root: root) {
                    entries[index].workspacePath = path
                    entries[index].bookmark = nil
                } else if stale, let renewed = try? bookmark(url) { entries[index].bookmark = renewed }
            } catch {
                entries[index].needsAccess = true
                missing.append(entries[index].name)
            }
        }
        if let id = UserDefaults.standard.string(forKey: "currentFolder").flatMap(UUID.init(uuidString:)), scopes[id] != nil { active = id }
        save()
        return missing
    }

    func add(_ url: URL, renewing id: UUID? = nil) throws {
        let scoped = try beginAccess(url)
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        if let existing = scopes.first(where: { $0.value.url.resolvingSymlinksInPath().standardizedFileURL == canonical }) {
            if let id, existing.key != id { throw PocketError("That folder already has a mount. Choose the folder you want to reconnect.") }
            try select(existing.key)
            return
        }
        let path = Self.workspacePath(url, root: Workspace().documents)
        let index = entries.firstIndex { $0.id == id }
        if let id, index == nil || scopes[id] != nil { throw PocketError("This mount has changed. Open Folders again.") }
        let entry = MountedFolder(id: id ?? UUID(), name: url.lastPathComponent,
                                  bookmark: path == nil ? try bookmark(url) : nil, workspacePath: path)
        try mount(entry, at: url)
        if let index { entries[index] = entry } else { entries.append(entry) }
        try select(entry.id)
    }

    func select(_ id: UUID?) throws {
        if let id, scopes[id] == nil { throw PocketError("Select this folder again in Files to renew access.") }
        active = id
        save()
    }

    func remove(_ id: UUID) throws {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        guard active != id else { throw PocketError("Select another working folder first.") }
        if let access = scopes[id] {
            guard pp_folder(nil, entry.point) == 0 else { throw PocketError("A Linux process is still using this folder.") }
            if access.scoped { access.url.stopAccessingSecurityScopedResource() }
            scopes[id] = nil
        }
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
            throw PocketError("Select this folder again in Files to renew access.")
        }
        return false
    }
    private func mount(_ entry: MountedFolder, at url: URL) throws {
        let scoped = try beginAccess(url)
        do {
            var coordination:NSError?
            var mountResult:Result<Void,Error>?
            NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&coordination) { resolved in
                mountResult = Result {
                    guard try resolved.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true else {
                        throw PocketError("Choose a folder in Files.")
                    }
                    let status = pp_folder(resolved.path,entry.point)
                    guard status == 0 else { throw PocketError("Linux could not mount the folder (\(status)).") }
                }
            }
            if let coordination { throw coordination }
            guard let mountResult else { throw PocketError("Files did not grant access to this folder.") }
            try mountResult.get()
            scopes[entry.id] = (url,scoped)
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: "folderBookmarks")
        UserDefaults.standard.set(active?.uuidString, forKey: "currentFolder")
    }
}
