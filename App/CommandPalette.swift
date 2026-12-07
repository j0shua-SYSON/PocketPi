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
    private var best: PaletteEntry? { sections.first?.items.first }

    var body: some View {
        NavigationStack {
            List {
                ForEach(sections) { group in
                    Section(group.kind.title) {
                        ForEach(group.items) { entry in row(entry,highlighted:!query.isEmpty && entry.id == best?.id) }
                    }
                }
            }
            .listSectionSpacing(.compact)
            .overlay {
                if sections.isEmpty { ContentUnavailableView.search(text:query) }
            }
            .searchable(text:$query,placement:.navigationBarDrawer(displayMode:.always),prompt:"Search actions, chats, folders and models")
            .onSubmit(of:.search) { if let best { pick(best) } }
            .navigationTitle("Go To").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
        }
    }

    private func row(_ entry:PaletteEntry,highlighted:Bool) -> some View {
        Button { pick(entry) } label: {
            HStack(spacing:PocketSpacing.control) {
                Image(systemName:entry.symbol).foregroundStyle(.tint).frame(width:28)
                VStack(alignment:.leading,spacing:2) {
                    Text(verbatim:entry.title).foregroundStyle(Color.primary).lineLimit(1)
                    if !entry.detail.isEmpty { Text(verbatim:entry.detail).font(.caption).foregroundStyle(Color.secondary).lineLimit(1) }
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
