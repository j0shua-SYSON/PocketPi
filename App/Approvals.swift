import SwiftUI

/// What Pi asks to do when an action needs approval, from its permission gate (Browser/pi.mjs).
struct ApprovalDetail: Sendable {
    enum Kind: String, Sendable { case command, edit, write, phone, other }
    struct Edit: Sendable {
        let old: String
        let new: String
    }
    let kind: Kind
    let target: String
    let edits: [Edit]
    let content: String?
    /// The command prefix "Always Allow" would remember, or empty when the command can't be remembered.
    let remember: String

    /// Reads "pocketpi.approval.v2" followed by a JSON description, or the older v1 tag followed by the target.
    static func parse(_ message:String) -> ApprovalDetail? {
        let old = "pocketpi.approval.v1\n", tag = "pocketpi.approval.v2\n"
        if message.hasPrefix(old) {
            return ApprovalDetail(kind:.other,target:String(message.dropFirst(old.count)),edits:[],content:nil,remember:"")
        }
        guard message.hasPrefix(tag),
              let object = (try? JSONSerialization.jsonObject(with:Data(message.dropFirst(tag.count).utf8))) as? [String:Any] else { return nil }
        let rawEdits = object["edits"] as? [[String:Any]] ?? []
        let edits = rawEdits.map { Edit(old:$0["old"] as? String ?? "",new:$0["new"] as? String ?? "") }
        let kind = Kind(rawValue:object["kind"] as? String ?? "") ?? .other
        return ApprovalDetail(kind:kind,target:object["target"] as? String ?? "",edits:edits,
                              content:object["content"] as? String,remember:object["remember"] as? String ?? "")
    }

    /// The lines that would change. Edits are placed at their line in the file when it can be read.
    static func rows(_ detail:ApprovalDetail,file:URL?) -> (rows:[LineDiff.Row],added:Int,removed:Int) {
        let existing: String? = file.flatMap { url -> String? in
            let size = (try? url.resourceValues(forKeys:[.fileSizeKey]))?.fileSize ?? 0
            guard size <= 2_000_000 else { return nil }
            return try? String(contentsOf:url,encoding:.utf8)
        }
        var rows:[LineDiff.Row] = [], added = 0, removed = 0
        func append(_ diff:LineDiff,offset:Int) {
            if !rows.isEmpty { rows.append(LineDiff.Row(id:rows.count,kind:.gap,text:"",old:nil,new:nil)) }
            for row in diff.rows {
                rows.append(LineDiff.Row(id:rows.count,kind:row.kind,text:row.text,old:row.old.map { $0 + offset },new:row.new.map { $0 + offset }))
            }
            added += diff.added; removed += diff.removed
        }
        switch detail.kind {
        case .write:
            let before = existing.map { $0.components(separatedBy:"\n") } ?? []
            append(LineDiff.make(old:before,new:(detail.content ?? "").components(separatedBy:"\n")),offset:0)
        case .edit:
            for edit in detail.edits {
                var offset = 0
                if let existing, !edit.old.isEmpty, let range = existing.range(of:edit.old) {
                    offset = existing[..<range.lowerBound].utf8.reduce(0) { $1 == 10 ? $0 + 1 : $0 }
                }
                append(LineDiff.make(old:edit.old.components(separatedBy:"\n"),new:edit.new.components(separatedBy:"\n"),context:2),offset:offset)
            }
        default: break
        }
        return (Array(rows.prefix(1500)),added,removed)
    }
}

/// The approval card above the composer: the command, or the file with a preview of the change.
struct ApprovalCard: View {
    let request: Dialog
    let detail: ApprovalDetail
    let file: URL?
    let reply: (Bool) -> Void
    @State private var rows: [LineDiff.Row] = []
    @State private var added = 0
    @State private var removed = 0
    @State private var loaded = false
    @State private var problem: String?

    private var symbol: String {
        switch detail.kind {
        case .command: "terminal"
        case .edit, .write: "doc.badge.gearshape"
        case .phone: "iphone"
        case .other: "hand.raised"
        }
    }
    private var changesFile: Bool { detail.kind == .edit || detail.kind == .write }

    var body: some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            Label(request.title,systemImage:symbol).font(.headline)
            if changesFile {
                HStack(spacing:PocketSpacing.small) {
                    Text(verbatim:detail.target).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:0)
                    if added + removed > 0 {
                        Text(verbatim:"+\(added) −\(removed)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .accessibilityLabel(String(localized:"\(added) lines added, \(removed) removed"))
                    }
                }
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0) { ForEach(rows) { DiffRow(row:$0) } }
                }
                .frame(maxHeight:loaded && rows.isEmpty ? 0 : 190)
                .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:8,style:.continuous))
                .overlay { if !loaded { ProgressView() } }
            } else {
                ScrollView {
                    Text(verbatim:detail.target).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(maxHeight:100)
            }
            if let problem { IssueLabel(problem) }
            HStack {
                Button("Deny") { reply(false) }.buttonStyle(.bordered)
                Button("Allow") { reply(true) }.buttonStyle(.borderedProminent)
            }
            if detail.kind == .command && !detail.remember.isEmpty {
                Button { remember() } label: {
                    Text("Always Allow “\(detail.remember)” Commands").font(.footnote)
                }
                .accessibilityHint("Pi won’t ask again before running commands that start this way. Change it in Settings, Permissions.")
            }
        }
        .task(id:request.id) {
            guard changesFile else { loaded = true; return }
            let detail = detail, file = file
            let result = await Task.detached(priority:.userInitiated) { ApprovalDetail.rows(detail,file:file) }.value
            rows = result.rows; added = result.added; removed = result.removed; loaded = true
        }
    }

    private func remember() {
        let prefix = detail.remember
        do {
            try AgentControls.update { controls in
                if !controls.allowedCommands.contains(prefix) { controls.allowedCommands.append(prefix) }
            }
            reply(true)
        } catch { problem = error.localizedDescription }
    }
}
