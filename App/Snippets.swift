import SwiftUI

/// A saved prompt you reuse, inserted into the message from + → Snippets or ⌘K.
struct Snippet: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var text: String
}

@MainActor @Observable final class SnippetStore {
    static let shared = SnippetStore()
    private static let key = "snippets"
    var items: [Snippet] {
        didSet { if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data,forKey:Self.key) } }
    }
    init() {
        if let data = UserDefaults.standard.data(forKey:Self.key), let saved = try? JSONDecoder().decode([Snippet].self,from:data) {
            items = saved
        } else {
            items = [
                Snippet(title:String(localized:"Review My Changes"),text:String(localized:"Review the uncommitted changes in this project. Point out bugs, risky edits and anything missing, most important first.")),
                Snippet(title:String(localized:"Write Tests"),text:String(localized:"Write tests for the code you just changed, run them and fix any failures.")),
                Snippet(title:String(localized:"Explain This Project"),text:String(localized:"Give me a short tour of this project: what it does, how it’s organized and where to start reading.")),
            ]
        }
    }
}

struct SnippetsView: View {
    /// The current draft, which can be saved as a new snippet.
    let draft: String
    let insert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var store = SnippetStore.shared
    @State private var editing: Snippet?
    @State private var inserted = 0

    var body: some View {
        NavigationStack {
            List {
                if store.items.isEmpty {
                    ContentUnavailableView("No Snippets",systemImage:"text.quote",description:Text("Save prompts you use often, then insert them into a message."))
                }
                ForEach(store.items) { snippet in
                    Button {
                        inserted += 1
                        insert(snippet.text)
                        dismiss()
                    } label: {
                        VStack(alignment:.leading,spacing:2) {
                            Text(verbatim:snippet.title).foregroundStyle(Color.primary)
                            Text(verbatim:snippet.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }
                    .accessibilityHint("Inserts this text into your message")
                    .swipeActions(edge:.trailing) {
                        Button("Delete",systemImage:"trash") { store.items.removeAll { $0.id == snippet.id } }.tint(.red)
                        Button("Edit",systemImage:"pencil") { editing = snippet }
                    }
                    .contextMenu {
                        Button("Edit",systemImage:"pencil") { editing = snippet }
                        Button("Delete",systemImage:"trash",role:.destructive) { store.items.removeAll { $0.id == snippet.id } }
                    }
                }
                .onDelete { store.items.remove(atOffsets:$0) }
                .onMove { store.items.move(fromOffsets:$0,toOffset:$1) }
                Section {
                    let text = draft.trimmingCharacters(in:.whitespacesAndNewlines)
                    if !text.isEmpty {
                        Button("Save Draft as Snippet…",systemImage:"square.and.arrow.down") {
                            editing = Snippet(title:String(text.prefix(40)),text:text)
                        }
                    }
                    Button("New Snippet…",systemImage:"plus") { editing = Snippet(title:"",text:"") }
                }
            }
            .navigationTitle("Snippets").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) { EditButton() }
                ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } }
            }
            .sheet(item:$editing) { snippet in
                SnippetEditor(snippet:snippet) { saved in
                    if let index = store.items.firstIndex(where:{ $0.id == saved.id }) { store.items[index] = saved }
                    else { store.items.append(saved) }
                }
            }
            .haptic(.selection,trigger:inserted)
        }
    }
}

private struct SnippetEditor: View {
    @State var snippet: Snippet
    let save: (Snippet) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("Name",text:$snippet.title) }
                Section("Text") { TextEditor(text:$snippet.text).frame(minHeight:160) }
            }
            .navigationTitle("Snippet").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Save") {
                        var item = snippet
                        item.title = item.title.trimmingCharacters(in:.whitespacesAndNewlines)
                        if item.title.isEmpty { item.title = String(item.text.prefix(40)) }
                        save(item); dismiss()
                    }
                    .disabled(snippet.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
