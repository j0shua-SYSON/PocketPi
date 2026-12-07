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
    /// Thrown by `revert` when a file was changed after Pi finished: its newer contents are kept.
    struct ChangedSince: LocalizedError {
        var errorDescription: String? { String(localized:"This file changed after Pi finished. Its newer contents have been kept.") }
    }
    static func revert(_ item:Change, folders:[MountedFolder]) throws {
        guard let target = WorkspacePath.url(item.path,folders:folders) else { throw PocketError(String(localized:"Reconnect this folder before restoring the file.")) }
        var problem:NSError?
        var result:Result<Void,Error>?
        NSFileCoordinator().coordinate(writingItemAt:target,options:[],error:&problem) { url in
            result = Result {
                let current = try digest(url)
                if current == item.before { return }
                guard current == item.after else { throw ChangedSince() }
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

/// A unified line diff in file order, with a few lines of context around each change.
struct LineDiff {
    enum Kind { case context, added, removed, gap }
    struct Row:Identifiable {
        let id:Int
        let kind:Kind
        let text:String
        let old:Int?
        let new:Int?
    }
    let rows:[Row]
    let added:Int
    let removed:Int
    static func make(old:[String],new:[String],context:Int = 3) -> LineDiff {
        var removedOld = Set<Int>(), insertedNew = Set<Int>()
        for change in new.difference(from:old) {
            switch change {
            case let .remove(offset,_,_): removedOld.insert(offset)
            case let .insert(offset,_,_): insertedNew.insert(offset)
            }
        }
        // Walk both files together so each removal sits just before the lines that replaced it.
        var all:[(Kind,String,Int?,Int?)] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, removedOld.contains(i) || j >= new.count { all.append((.removed,old[i],i+1,nil)); i += 1 }
            else if j < new.count, insertedNew.contains(j) || i >= old.count { all.append((.added,new[j],nil,j+1)); j += 1 }
            else { all.append((.context,new[j],i+1,j+1)); i += 1; j += 1 }
        }
        var keep = Set<Int>()
        for index in all.indices where all[index].0 != .context {
            for near in max(0,index-context)...min(all.count-1,index+context) { keep.insert(near) }
        }
        var rows:[Row] = [], last = -1
        for index in all.indices where keep.contains(index) {
            if index > last + 1 { rows.append(Row(id:rows.count,kind:.gap,text:"",old:nil,new:nil)) }
            let entry = all[index]
            rows.append(Row(id:rows.count,kind:entry.0,text:entry.1,old:entry.2,new:entry.3))
            last = index
        }
        if last >= 0 && last < all.count - 1 { rows.append(Row(id:rows.count,kind:.gap,text:"",old:nil,new:nil)) }
        return LineDiff(rows:rows,added:insertedNew.count,removed:removedOld.count)
    }
}

struct TurnChangesView:View {
    let report:FileChangeSet
    let folders:[MountedFolder]
    @State private var requested:[FileChangeSet.Change] = []
    @State private var restored:Set<String> = []
    /// Files changed after Pi finished, which a revert kept.
    @State private var kept:Set<String> = []
    @State private var issue:String?
    @State private var outcome:String?
    @State private var working = false
    private func symbol(_ file:FileChangeSet.Change) -> String {
        if restored.contains(file.path) { return "arrow.uturn.backward.circle.fill" }
        if kept.contains(file.path) { return "exclamationmark.triangle.fill" }
        return file.before == nil ? "plus.circle.fill" : file.after == nil ? "minus.circle.fill" : "pencil.circle.fill"
    }
    private func tint(_ file:FileChangeSet.Change) -> Color {
        if restored.contains(file.path) { return .secondary }
        if kept.contains(file.path) { return .orange }
        return file.before == nil ? .green : file.after == nil ? .red : .orange
    }
    private func status(_ file:FileChangeSet.Change) -> String {
        if restored.contains(file.path) { return String(localized:"Reverted") }
        if kept.contains(file.path) { return String(localized:"Changed Since, Kept") }
        return file.before == nil ? String(localized:"Added") : file.after == nil ? String(localized:"Deleted") : String(localized:"Modified")
    }
    /// Files Revert All still has to try: not reverted yet, and not already kept because they changed since.
    private var remaining:[FileChangeSet.Change] { report.files.filter { !restored.contains($0.path) && !kept.contains($0.path) } }
    var body:some View {
        List {
            if let issue { Section { IssueLabel(issue) } }
            if let outcome { Section { IssueLabel(outcome,warning:true) } }
            Section {
                ForEach(report.files) { file in
                    DisclosureGroup {
                        ChangePreview(file:file)
                        Button("Revert This File",systemImage:"arrow.uturn.backward",role:.destructive) { requested = [file] }
                            .disabled(working || restored.contains(file.path))
                    } label: {
                        Label {
                            VStack(alignment:.leading,spacing:2) {
                                Text(verbatim:(file.path as NSString).lastPathComponent).foregroundStyle(Color.primary)
                                Text(verbatim:status(file) + " · " + (file.path as NSString).deletingLastPathComponent)
                                    .font(.caption).foregroundStyle(Color.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        } icon: { Image(systemName:symbol(file)).foregroundStyle(tint(file)) }
                    }
                    .swipeActions(edge:.trailing) {
                        if !restored.contains(file.path) { Button("Revert",systemImage:"arrow.uturn.backward") { requested = [file] }.tint(.red) }
                    }
                }
            } header: {
                if let date = report.recordedAt { Text("From \(date.formatted(date:.abbreviated,time:.shortened))") }
            } footer: {
                Text("Reverting restores each file to how it was before this task. Files you changed afterwards are kept.")
            }
            Section {
                Button("Revert All Changes",systemImage:"arrow.uturn.backward.circle",role:.destructive) { requested = remaining }
                    .disabled(working || remaining.isEmpty)
            }
        }
        .navigationTitle("Files Changed").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Restore files to their contents before this task?",isPresented:Binding(get:{ !requested.isEmpty },set:{ if !$0 { requested = [] } }),titleVisibility:.visible,presenting:requested) { items in
            Button("Revert",role:.destructive) { Task { await revert(items) } }
        }
    }

    /// Reverts every file it can. Files changed since Pi finished are kept and marked, and reported together at the
    /// end, like Rewind; other problems are listed by file without stopping the rest.
    @MainActor private func revert(_ items:[FileChangeSet.Change]) async {
        working = true; issue = nil; outcome = nil
        defer { working = false }
        let folders:[MountedFolder] = self.folders
        var count = 0, newer = 0
        var problems:[String] = []
        for item in items {
            do {
                try await Task.detached { try FileChangeSet.revert(item,folders:folders) }.value
                restored.insert(item.path); kept.remove(item.path); count += 1
            } catch is FileChangeSet.ChangedSince {
                kept.insert(item.path); newer += 1
            } catch {
                let name:String = (item.path as NSString).lastPathComponent
                problems.append(name + ": " + error.localizedDescription)
            }
        }
        if items.count == 1 && newer == 1 {
            outcome = FileChangeSet.ChangedSince().errorDescription
        } else if newer > 0 {
            outcome = String(localized:"Restored \(count) files; \(newer) changed since and were kept.")
        }
        if !problems.isEmpty { issue = problems.joined(separator:"\n") }
    }
}
private struct ChangePreview: View {
    let file:FileChangeSet.Change
    @State private var diff:LineDiff?
    @State private var note:String?
    @State private var loaded = false
    private static let rowLimit = 600
    var body:some View {
        Group {
            if let diff {
                VStack(alignment:.leading,spacing:6) {
                    DiffCounts(added:diff.added,removed:diff.removed)
                    VStack(alignment:.leading,spacing:0) {
                        ForEach(diff.rows.prefix(Self.rowLimit)) { DiffRow(row:$0) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius:PocketCorner.thumbnail,style:.continuous))
                    .background(PocketFill.inset,in:RoundedRectangle(cornerRadius:PocketCorner.thumbnail,style:.continuous))
                    if diff.rows.count > Self.rowLimit { Text("Showing the first \(Self.rowLimit) lines of this change.").font(.caption).foregroundStyle(.secondary) }
                    if let note { Text(verbatim:note).font(.caption).foregroundStyle(.secondary) }
                }
            } else if let note {
                Text(verbatim:note).font(.caption).foregroundStyle(.secondary)
            } else if !loaded {
                ProgressView().frame(maxWidth:.infinity)
            }
        }
        .task(id:file.path) {
            let item = file
            let result = await Task.detached(priority:.userInitiated) { () -> (LineDiff?,String?) in
                func lines(_ url:URL?) -> ([String],Bool)? {
                    guard let url else { return ([],false) }
                    guard let handle = try? FileHandle(forReadingFrom:url) else { return nil }
                    defer { try? handle.close() }
                    guard let data = try? handle.read(upToCount:262144) else { return nil }
                    let cut = data.count >= 262144
                    var text = String(data:data,encoding:.utf8)
                    // The read limit can split a multi-byte character; that's still text, not a binary file.
                    if text == nil && cut { for drop in 1...3 where text == nil { text = String(data:data.dropLast(drop),encoding:.utf8) } }
                    guard let text else { return nil }
                    var all = text.components(separatedBy:"\n")
                    // A final newline ends the last line; it doesn't start an empty one.
                    if all.last == "" { all.removeLast() }
                    return (Array(all.prefix(3000)),all.count > 3000 || cut)
                }
                guard let old = lines(item.before.flatMap { try? FileChangeSet.blob($0) }),
                      let new = lines(item.after.flatMap { try? FileChangeSet.blob($0) }) else {
                    return (nil,String(localized:"This is a binary file, so there’s no line-by-line view."))
                }
                let diff = LineDiff.make(old:old.0,new:new.0)
                if diff.rows.isEmpty { return (nil,String(localized:"No text changes.")) }
                return (diff,old.1 || new.1 ? String(localized:"Only the start of this large file is compared.") : nil)
            }.value
            diff = result.0; note = result.1; loaded = true
        }
    }
}

/// One line of a diff, shared by Files Changed and Source Control.
struct DiffRow: View {
    let row:LineDiff.Row
    @ScaledMetric(relativeTo:.caption) private var numberWidth:CGFloat = 30
    var body:some View {
        if row.kind == .gap {
            Text(verbatim:"⋯").font(.caption.monospaced()).foregroundStyle(.secondary)
                .frame(maxWidth:.infinity,minHeight:18).accessibilityLabel("Unchanged lines")
        } else {
            HStack(alignment:.firstTextBaseline,spacing:6) {
                Text(verbatim:row.old.map { String($0) } ?? "").frame(width:numberWidth,alignment:.trailing).foregroundStyle(.tertiary)
                Text(verbatim:row.new.map { String($0) } ?? "").frame(width:numberWidth,alignment:.trailing).foregroundStyle(.tertiary)
                Text(verbatim:row.kind == .added ? "+" : row.kind == .removed ? "−" : " ").foregroundStyle(marker)
                Text(verbatim:row.text.isEmpty ? " " : row.text).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
            }
            .font(.caption.monospaced())
            .padding(.horizontal,6).padding(.vertical,1)
            .background(background)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(row.kind == .added ? String(localized:"Added line \(row.new ?? 0): \(row.text)")
                                : row.kind == .removed ? String(localized:"Removed line \(row.old ?? 0): \(row.text)")
                                : String(localized:"Line \(row.new ?? 0): \(row.text)"))
        }
    }
    private var marker:Color { row.kind == .added ? .green : row.kind == .removed ? .red : .secondary }
    private var background:Color { row.kind == .added ? Color.green.opacity(0.14) : row.kind == .removed ? Color.red.opacity(0.14) : .clear }
}
