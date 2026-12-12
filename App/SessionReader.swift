import SwiftUI

struct SessionReader:View {
    let session:SavedSession
    let file:URL?
    var stopTask:(() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var rows:[Line]?
    @State private var issue:String?
    /// Pi writes a chat's file after its first reply, so a brand-new chat has nothing to read yet.
    @State private var notSaved = false
    @State private var expanded = Set<Int>()
    var body:some View {
        NavigationStack {
            Group {
                if let rows {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:PocketSpacing.control) {
                            ForEach(rows) { row in
                                TranscriptLine(line:row,conversationID:session.id,expanded:Binding(get:{expanded.contains(row.id)},set:{ value in
                                    if value { expanded.insert(row.id) } else { expanded.remove(row.id) }
                                }),openLink:{ openURL($0) })
                            }
                        }.padding().frame(maxWidth:760)
                    }
                } else if notSaved {
                    ContentUnavailableView("Not Saved Yet",systemImage:"clock",
                                           description:Text("Pi saves a chat after its first reply. Open it again once Pi has answered."))
                } else if let issue { ContentUnavailableView("Couldn’t Open Chat",systemImage:"text.bubble",description:Text(issue)) }
                else { DelayedProgress("Opening chat…") }
            }
            .navigationTitle(session.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
            // A system bottom bar spans the width and matches the platform, instead of a box around the words.
            .toolbar {
                ToolbarItemGroup(placement:.bottomBar) {
                    if let stopTask {
                        Text("Pi is working in another chat.").font(.footnote).foregroundStyle(.secondary)
                        Spacer()
                        Button("Stop Task",action:stopTask)
                    } else {
                        Label("Read Only",systemImage:"lock").labelStyle(.titleAndIcon).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }.task(id:session.id) {
            do {
                guard let file else { notSaved = true; return }
                rows = try await Task.detached(priority:.userInitiated) { try SavedTranscript.lines(file) }.value
            } catch { issue = error.localizedDescription }
        }
    }
}


enum SavedTranscript {
    static func lines(_ file:URL) throws -> [Line] {
        let data = try Data(contentsOf:file,options:.mappedIfSafe)
        var headers:[String:(parent:String?,bytes:Range<Data.Index>)] = [:]
        var cursor = data.startIndex, leaf:String?
        while cursor < data.endIndex {
            let end = data[cursor...].firstIndex(of:10) ?? data.endIndex
            let range = cursor..<end
            cursor = end == data.endIndex ? end : data.index(after:end)
            guard !range.isEmpty else { continue }
            guard let object = try JSONSerialization.jsonObject(with:data[range]) as? [String:Any], object["type"] as? String != "session",let id = object["id"] as? String else { continue }
            headers[id] = (object["parentId"] as? String,range); leaf = id
        }
        var branch:[Range<Data.Index>] = []
        while let id = leaf {
            guard let next = headers.removeValue(forKey:id) else { throw PocketError(String(localized:"The saved chat is incomplete.")) }
            branch.append(next.bytes); leaf = next.parent
        }
        var lines:[Line] = []
        for range in branch.reversed() {
            if let entry = try JSONSerialization.jsonObject(with:data[range]) as? [String:Any] { Line.addEntry(entry,to:&lines) }
        }
        return lines
    }
}
