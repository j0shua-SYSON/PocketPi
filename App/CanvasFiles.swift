import Combine
import Darwin
import Foundation
import UniformTypeIdentifiers

struct CanvasFiles {
    let directory: URL
    static let limit = 8 * 1024 * 1024
    var workspace: URL { directory.deletingLastPathComponent().deletingLastPathComponent() }

    func read(_ path: String) throws -> Data {
        let parts = path.components(separatedBy:"/")
        guard parts.count <= 64, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) && $0.utf8.count <= 255 }) else { throw PocketError("Invalid canvas resource.") }
        var fd = open(workspace.resolvingSymlinksInPath().path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw PocketError("Reconnect the working folder.") }
        defer { close(fd) }
        for part in [".pocketpi","canvas"] + Array(parts.dropLast()) {
            let next = openat(fd,part,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { throw PocketError("The canvas folder is unavailable.") }
            close(fd); fd = next
        }
        let item = openat(fd,parts.last!,O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard item >= 0 else { throw PocketError("This canvas resource is unavailable.") }
        let handle = FileHandle(fileDescriptor:item,closeOnDealloc:true)
        var st = stat()
        guard fstat(item,&st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= Self.limit else { throw PocketError("Choose a regular canvas file smaller than 8 MiB.") }
        var data = Data()
        while data.count <= Self.limit, let chunk = try handle.read(upToCount:min(65536,Self.limit + 1 - data.count)), !chunk.isEmpty { data.append(chunk) }
        guard data.count <= Self.limit else { throw PocketError("The canvas resource is too large.") }
        return data
    }
    static func mime(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "js","mjs": return "text/javascript"
        case "css": return "text/css"
        case "html","htm": return "text/html"
        case "svg": return "image/svg+xml"
        case "json": return "application/json"
        default: return UTType(filenameExtension:(path as NSString).pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}

// Watch parent directories for atomic replacement and files for in-place writes.
// File handles exist only while this workspace's canvas is visible.
@MainActor final class CanvasWatch: ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var paths = [String]()
    private var sources = [DispatchSourceFileSystemObject]()
    private var debounce: Task<Void,Never>?
    private var files: CanvasFiles?
    func start(_ directory: URL?) {
        stop()
        if let directory { files = CanvasFiles(directory:directory); rebuild() }
    }
    func stop() { debounce?.cancel(); sources.forEach { $0.cancel() }; sources.removeAll(); paths = []; files = nil; signature = "" }
    /// Off screen: drop the file handles but keep the page, its paths and its revision, so returning doesn't reload it.
    func pause() { debounce?.cancel(); sources.forEach { $0.cancel() }; sources.removeAll() }
    func resume() { if files != nil && sources.isEmpty { rebuild() } }
    private var signature = ""
    private func rebuild() {
        guard let files else { return }
        sources.forEach { $0.cancel() }; sources.removeAll()
        var names = [String]()
        var stamp = ""
        func watch(_ url: URL) {
            let fd = open(url.path,O_EVTONLY | O_NOFOLLOW)
            guard fd >= 0 else { return }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.rename,.delete,.extend,.attrib],queue:.main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in self?.changed() }
            source.resume(); sources.append(source)
        }
        watch(files.workspace)
        let parent = files.directory.deletingLastPathComponent()
        if (try? parent.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false {
            watch(parent)
            if (try? files.directory.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) == false {
                watch(files.directory)
                let urls = FileManager.default.enumerator(at:files.directory,includingPropertiesForKeys:[.isSymbolicLinkKey,.isRegularFileKey],options:[.skipsHiddenFiles])
                while let url = urls?.nextObject() as? URL, sources.count < 256 {
                    guard let flags = try? url.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey,.contentModificationDateKey]), flags.isSymbolicLink != true else { urls?.skipDescendants(); continue }
                    watch(url)
                    if flags.isRegularFile == true {
                        let name = String(url.path.dropFirst(files.directory.path.count+1))
                        names.append(name)
                        stamp += name + ":" + String(flags.fileSize ?? 0) + ":" + String(flags.contentModificationDate?.timeIntervalSince1970 ?? 0) + "\n"
                    }
                }
            }
        }
        let sorted = names.sorted()
        if paths != sorted { paths = sorted }
        // Reload only when the canvas files themselves change, not for every event in the working folder.
        if stamp != signature { signature = stamp; revision &+= 1 }
    }
    private func changed() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(140)) } catch { return }
            self?.rebuild()
        }
    }
}
