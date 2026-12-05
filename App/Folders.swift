import Foundation

struct MountedFolder: Codable, Identifiable {
    let id: UUID
    var name: String
    var bookmark: Data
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
                let url = try URL(resolvingBookmarkData: entries[index].bookmark, options: .withoutUI,
                                  relativeTo: nil, bookmarkDataIsStale: &stale)
                try mount(entries[index], at: url)
                if stale { entries[index].bookmark = try bookmark(url) }
            } catch { missing.append(entries[index].name) }
        }
        if let id = UserDefaults.standard.string(forKey: "currentFolder").flatMap(UUID.init(uuidString:)), scopes[id] != nil { active = id }
        save()
        return missing
    }

    func add(_ url: URL) throws {
        let scoped = try beginAccess(url)
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let existing = scopes.first(where: { $0.value.url.standardizedFileURL == url.standardizedFileURL }) {
            try select(existing.key)
            return
        }
        let entry = MountedFolder(id: UUID(), name: url.lastPathComponent, bookmark: try bookmark(url))
        try mount(entry, at: url)
        entries.append(entry)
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
    private func beginAccess(_ url:URL) throws -> Bool {
        if url.startAccessingSecurityScopedResource() { return true }
        // Files can return an ordinary sandbox URL for our own Documents.
        let documents = Workspace().documents.resolvingSymlinksInPath().standardizedFileURL.path
        let selected = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard selected == documents || selected.hasPrefix(documents + "/") else {
            throw PocketError("Select this folder again in Files to renew access.")
        }
        return false
    }
    private func mount(_ entry: MountedFolder, at url: URL) throws {
        let scoped = try beginAccess(url)
        let status = pp_folder(url.path, entry.point)
        guard status == 0 else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw PocketError("Linux could not mount the folder (\(status)).")
        }
        scopes[entry.id] = (url,scoped)
    }
    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(entries), forKey: "folderBookmarks")
        UserDefaults.standard.set(active?.uuidString, forKey: "currentFolder")
    }
}
