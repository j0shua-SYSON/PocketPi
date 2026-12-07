import Combine
import Darwin
import Foundation
import UniformTypeIdentifiers

struct CanvasFiles {
    let directory: URL
    static let limit = 8 * 1024 * 1024
    var workspace: URL { directory.deletingLastPathComponent().deletingLastPathComponent() }

    /// A file inside `.pocketpi/canvas`, for the page and its assets.
    func read(_ path: String) throws -> Data { try read(path,under:[".pocketpi","canvas"],limit:Self.limit) }
    /// A text or data file anywhere in the working folder, for `pocketpi.read` (read-only, no symlinks, 4 MiB).
    func readWorkspace(_ path: String) throws -> Data { try read(path,under:[],limit:4 * 1024 * 1024) }
    private func read(_ path: String,under prefix:[String],limit:Int) throws -> Data {
        let parts = path.components(separatedBy:"/")
        guard parts.count <= 64, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) && $0.utf8.count <= 255 }) else { throw PocketError("Invalid canvas resource.") }
        var fd = open(workspace.resolvingSymlinksInPath().path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw PocketError("Reconnect the working folder.") }
        defer { close(fd) }
        for part in prefix + Array(parts.dropLast()) {
            let next = openat(fd,part,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { throw PocketError(prefix.isEmpty ? "That folder isn’t in the working folder." : "The canvas folder is unavailable.") }
            close(fd); fd = next
        }
        let item = openat(fd,parts.last!,O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard item >= 0 else { throw PocketError(prefix.isEmpty ? "That file isn’t in the working folder." : "This canvas resource is unavailable.") }
        let handle = FileHandle(fileDescriptor:item,closeOnDealloc:true)
        var st = stat()
        let megabytes = limit / (1024 * 1024)
        guard fstat(item,&st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= limit else { throw PocketError("Choose a regular file smaller than \(megabytes) MiB.") }
        var data = Data()
        while data.count <= limit, let chunk = try handle.read(upToCount:min(65536,limit + 1 - data.count)), !chunk.isEmpty { data.append(chunk) }
        guard data.count <= limit else { throw PocketError("The file is too large.") }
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
