import SwiftUI

/// One thing the palette can do: an action, a place, a chat, a folder, a model, a Pi command or a server.
struct PaletteEntry: Identifiable {
    enum Kind: Int, CaseIterable {
        case action, place, chat, folder, model, command, server
        var title: String {
            switch self {
            case .action: String(localized:"Actions")
            case .place: String(localized:"Go To")
            case .chat: String(localized:"Chats")
            case .folder: String(localized:"Folders")
            case .model: String(localized:"Models")
            case .command: String(localized:"Skills and Commands")
            case .server: String(localized:"Running on This Device")
            }
        }
        /// How many show before you type, so the list stays short.
        var initialLimit: Int {
            switch self {
            case .action, .place: 12
            case .chat, .folder, .server: 5
            case .model, .command: 4
            }
        }
    }
    let id: String
    let kind: Kind
    let title: String
    var detail = ""
    let symbol: String
    var keywords = ""
    var current = false
    let run: () -> Void

    /// Lower is better; nil means no match.
    func rank(_ query: String) -> Int? {
        if title.range(of:query,options:[.caseInsensitive,.diacriticInsensitive,.anchored]) != nil { return 0 }
        if title.localizedStandardContains(query) { return 1 }
        if detail.localizedStandardContains(query) || keywords.localizedStandardContains(query) { return 2 }
        // Every word typed appears somewhere, in any order ("open term" finds "Terminal").
        let words = query.split(separator:" ").map(String.init)
        let text = title + " " + detail + " " + keywords
        return words.count > 1 && words.allSatisfy { text.localizedStandardContains($0) } ? 3 : nil
    }
}

/// ⌘K: search everything PocketPi can do and jump to it.
struct CommandPalette: View {
    let entries: [PaletteEntry]
    /// Runs after the palette has closed, so actions that present a sheet can do so.
    let choose: (PaletteEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlighted:String?

    private struct Shelf: Identifiable {
        let kind: PaletteEntry.Kind
        let items: [PaletteEntry]
        var id: Int { kind.rawValue }
    }
    private struct Scored {
        let entry: PaletteEntry
        let score: Int
    }
    /// Better matches first; equal matches alphabetically.
    private static func ordered(_ a:Scored,_ b:Scored) -> Bool {
        if a.score != b.score { return a.score < b.score }
        return a.entry.title.localizedStandardCompare(b.entry.title) == .orderedAscending
    }
    private func shelf(_ kind:PaletteEntry.Kind,_ text:String) -> Shelf? {
        let group:[PaletteEntry] = entries.filter { $0.kind == kind }
        if text.isEmpty {
            let shown:[PaletteEntry] = Array(group.prefix(kind.initialLimit))
            return shown.isEmpty ? nil : Shelf(kind:kind,items:shown)
        }
        var scored:[Scored] = []
        for entry in group {
            if let score = entry.rank(text) { scored.append(Scored(entry:entry,score:score)) }
        }
        scored.sort(by:Self.ordered)
        let items:[PaletteEntry] = scored.prefix(20).map { $0.entry }
        return items.isEmpty ? nil : Shelf(kind:kind,items:items)
    }
    private var sections: [Shelf] {
        let text = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return PaletteEntry.Kind.allCases.compactMap { shelf($0,text) }
    }
    var body: some View {
        let groups = sections
        let rows = groups.flatMap(\.items)
        let current = rows.first { $0.id == highlighted } ?? rows.first
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(groups) { group in
                        Section(group.kind.title) {
                            ForEach(group.items) { entry in
                                row(entry,highlighted:(!query.isEmpty || highlighted != nil) && entry.id == current?.id)
                                    .id(entry.id)
                            }
                        }
                    }
                }
                .listSectionSpacing(.compact)
                .overlay {
                    if groups.isEmpty { ContentUnavailableView.search(text:query) }
                }
                .onChange(of:highlighted) { if let highlighted { proxy.scrollTo(highlighted,anchor:.center) } }
                .onChange(of:query) { highlighted = nil }
                .onKeyPress(.downArrow) { move(1,rows) }
                .onKeyPress(.upArrow) { move(-1,rows) }
            }
            .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:"Search actions, chats, folders and models")
            .onSubmit(of:.search) { if let current { pick(current) } }
            .navigationTitle("Go To").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
        }
    }

    private func move(_ delta:Int,_ rows:[PaletteEntry]) -> KeyPress.Result {
        guard !rows.isEmpty else { return .ignored }
        let index = rows.firstIndex { $0.id == highlighted } ?? (delta > 0 ? (query.isEmpty ? -1 : 0) : rows.count)
        highlighted = rows[min(rows.count-1,max(0,index+delta))].id
        return .handled
    }

    private func row(_ entry:PaletteEntry,highlighted:Bool) -> some View {
        Button { pick(entry) } label: {
            HStack(spacing:PocketSpacing.control) {
                Image(systemName:entry.symbol).foregroundStyle(.tint).frame(width:28)
                VStack(alignment:.leading,spacing:2) {
                    Text(verbatim:entry.title).foregroundStyle(Color.primary).adaptiveLines(2)
                    if !entry.detail.isEmpty { Text(verbatim:entry.detail).font(.caption).foregroundStyle(Color.secondary).adaptiveLines(2) }
                }
                Spacer(minLength:0)
                if entry.current { Image(systemName:"checkmark").foregroundStyle(.tint).accessibilityHidden(true) }
                if highlighted { Image(systemName:"return").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .listRowBackground(highlighted ? PocketFill.selected : nil)
        .accessibilityAddTraits(entry.current ? .isSelected : [])
        .accessibilityIdentifier("palette-" + entry.id)
    }

    private func pick(_ entry:PaletteEntry) {
        choose(entry)
        dismiss()
    }
}
