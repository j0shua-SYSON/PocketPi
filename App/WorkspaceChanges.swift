import SwiftUI
import QuickLook
import CryptoKit

enum WorkspacePath {
    static func url(_ path:String,folders:[MountedFolder],cwd:String = "/workspace") -> URL? {
        let absolute = path.hasPrefix("/") ? path : cwd + "/" + path
        let roots = [("/workspace",Workspace().documents)] + folders.compactMap { folder in folder.resolvedURL.map { (folder.point,$0) } }
        for (point,root) in roots where absolute.hasPrefix(point + "/") || absolute == point {
            let relative = absolute == point ? "" : String(absolute.dropFirst(point.count+1))
            let item = root.appendingPathComponent(relative)
            guard Folders.workspacePath(item,root:root) == relative else { return nil }
            return item
        }
        return nil
    }
}

struct FileChangeSet: Decodable, Identifiable {
    struct Change:Decodable,Identifiable {
        var id:String { path }
        let path:String
        let before:String?
        let after:String?
    }
    let id:UUID
    let root:String
    let session:String?
    let date:String
    let files:[Change]
    var recordedAt:Date? {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return format.date(from:date)
    }
    static let directory = Workspace().state.appendingPathComponent("changes")
    static func load(session:String?) -> [FileChangeSet] {
        guard let session else { return [] }
        let turns = directory.appendingPathComponent("turns")
        return ((try? FileManager.default.contentsOfDirectory(at:turns,includingPropertiesForKeys:nil)) ?? [])
            .filter { $0.pathExtension == "json" }.compactMap { file in
                (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode(Self.self,from:$0) }
            }.filter { $0.session == session && !$0.files.isEmpty }.sorted { $0.date > $1.date }
    }
    static func blob(_ hash:String) throws -> URL {
        guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit }) else { throw PocketError(String(localized:"Invalid checkpoint.")) }
        return directory.appendingPathComponent("blobs").appendingPathComponent(hash)
    }
    static func digest(_ file:URL) throws -> String? {
        guard FileManager.default.fileExists(atPath:file.path) else { return nil }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount:131072), !data.isEmpty { hash.update(data:data) }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
    static func revert(_ item:Change, folders:[MountedFolder]) throws {
        guard let target = WorkspacePath.url(item.path,folders:folders) else { throw PocketError(String(localized:"Reconnect this folder before restoring the file.")) }
        var problem:NSError?
        var result:Result<Void,Error>?
        NSFileCoordinator().coordinate(writingItemAt:target,options:[],error:&problem) { url in
            result = Result {
                let current = try digest(url)
                if current == item.before { return }
                guard current == item.after else { throw PocketError(String(localized:"This file changed after Pi finished. Its newer contents have been kept.")) }
                if let before = item.before {
                    let original = try blob(before)
                    guard try digest(original) == before else { throw PocketError(String(localized:"The saved original is unavailable.")) }
                    try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try Data(contentsOf:original,options:.mappedIfSafe).write(to:url,options:.atomic)
                } else { try FileManager.default.removeItem(at:url) }
            }
        }
        if let problem { throw problem }
        guard let result else { throw PocketError(String(localized:"Files could not open this location.")) }; try result.get()
    }
}

struct TurnChangesView:View {
    let report:FileChangeSet
    let folders:[MountedFolder]
    @State private var requested:[FileChangeSet.Change] = []
    @State private var restored:Set<String> = []
    @State private var issue:String?
    @State private var working = false
    var body:some View {
        List {
            if let issue { IssueLabel(issue) }
            ForEach(report.files) { file in
                DisclosureGroup {
                    ChangePreview(file:file,folders:folders)
                    Button("Revert File",role:.destructive) { requested = [file] }.disabled(working || restored.contains(file.path))
                } label: {
                    Label((file.path as NSString).lastPathComponent,systemImage:restored.contains(file.path) ? "checkmark" : file.before == nil ? "plus" : file.after == nil ? "minus" : "pencil")
                }
            }
            Button("Revert All Changes",role:.destructive) { requested = report.files.filter { !restored.contains($0.path) } }.disabled(working || restored.count == report.files.count)
        }
        .navigationTitle("Files Changed")
        .confirmationDialog("Restore files to their contents before this task?",isPresented:Binding(get:{ !requested.isEmpty },set:{ if !$0 { requested = [] } }),titleVisibility:.visible,presenting:requested) { items in
            Button("Revert",role:.destructive) {
                working = true; issue = nil
                Task {
                    defer { working = false }
                    for item in items {
                        do { try await Task.detached { try FileChangeSet.revert(item,folders:folders) }.value; restored.insert(item.path) }
                        catch { issue = error.localizedDescription; break }
                    }
                }
            }
        }
    }
}
private struct ChangePreview: View {
    let file:FileChangeSet.Change
    let folders:[MountedFolder]
    @State private var preview = "Loading changes…"
    var body:some View {
        Text(verbatim:preview).font(.caption.monospaced()).textSelection(.enabled)
            .task(id:file.path) {
                preview = await Task.detached {
                    func lines(_ url:URL?) -> [String]? {
                        guard let url else { return [] }
                        guard let handle = try? FileHandle(forReadingFrom:url) else { return nil }
                        defer { try? handle.close() }
                        guard let data = try? handle.read(upToCount:32000), let text = String(data:data,encoding:.utf8) else { return nil }
                        return Array(text.components(separatedBy:"\n").prefix(400))
                    }
                    let original = file.before.flatMap { try? FileChangeSet.blob($0) }
                    guard let old = lines(original), let new = lines(file.after.flatMap { try? FileChangeSet.blob($0) }) else { return "Binary file changed." }
                    return new.difference(from:old).prefix(150).map { change in
                        switch change { case let .insert(_,line,_): return "+ " + line; case let .remove(_,line,_): return "− " + line }
                    }.joined(separator:"\n")
                }.value
            }
    }
}
