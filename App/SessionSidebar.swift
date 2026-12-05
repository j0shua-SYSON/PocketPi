import SwiftUI

struct SessionSidebar: View {
    @ObservedObject var book: Notebook
    @Binding var destination: Destination
    let open: (SavedSession) -> Void
    let newChat: () -> Void
    let settings: () -> Void
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var searching = false
    @State private var renaming = false
    @State private var proposedName = ""
    @FocusState private var searchFocused: Bool
    private var matches: [SavedSession] {
        search.isEmpty ? book.sessions : book.sessions.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if searching {
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find a conversation",text:$search)
                        .focused($searchFocused).autocorrectionDisabled().submitLabel(.search)
                    if !search.isEmpty {
                        Button("Clear search",systemImage:"xmark.circle.fill") { search = "" }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary)
                    }
                }.listRowBackground(Color.clear)
            }
            if !searching && widthClass == .regular {
                Section {
                    ForEach(Destination.allCases,id:\.self) { item in
                        Button { destination = item } label: {
                            Label(item.rawValue,systemImage:item.symbol)
                                .symbolRenderingMode(.monochrome).foregroundStyle(.primary)
                        }
                        .listRowBackground(destination == item ? Color.primary.opacity(0.075) : Color.clear)
                        .accessibilityAddTraits(destination == item ? .isSelected : [])
                    }
                }
            }
            if !searching && matches.contains(where:{ book.pinnedSessions.contains($0.id) }) {
                Section("Pinned") {
                    ForEach(matches.filter { book.pinnedSessions.contains($0.id) }) { sessionRow($0) }
                }
            }
            Section(searching ? "Search results" : "Recents") {
                ForEach(matches.filter { searching || !book.pinnedSessions.contains($0.id) }) { sessionRow($0) }
                if matches.isEmpty {
                    Text(search.isEmpty ? "No conversations yet" : "No matching conversations").foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle(widthClass == .regular ? "" : "PocketPi")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if widthClass == .regular {
                ToolbarItem(placement:.topBarLeading) {
                    Text("PocketPi").font(.system(.title3,design:.serif).weight(.semibold)).accessibilityAddTraits(.isHeader)
                }
            }
            ToolbarItem(placement:.primaryAction) {
                Button(searching ? "Close search" : "Find a conversation",systemImage:searching ? "xmark" : "magnifyingglass") {
                    withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) { searching.toggle() }
                    if searching { searchFocused = true } else { search = "" }
                }.keyboardShortcut("f",modifiers:.command)
            }
        }
        .safeAreaInset(edge:.bottom,alignment:.trailing) {
            HStack {
                Button("Settings",systemImage:"gearshape",action:settings).labelStyle(.iconOnly)
                    .buttonStyle(.bordered).buttonBorderShape(.circle).keyboardShortcut(",",modifiers:.command)
                Spacer()
                Button("New chat",systemImage:"square.and.pencil",action:newChat)
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .keyboardShortcut("n",modifiers:.command).disabled(!book.ready || book.busy)
            }.padding(.horizontal,16).padding(.vertical,10)
        }
        .onChange(of:searching) { if searching { searchFocused = true } }
        .alert("Rename chat",isPresented:$renaming) {
            TextField("Conversation title",text:$proposedName)
            Button("Cancel",role:.cancel) {}
            Button("Save") { book.send("set_session_name",["name":proposedName]) }
                .disabled(proposedName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }

    private func sessionRow(_ session:SavedSession) -> some View {
        let selected = destination == .chat && book.sessionPath == session.id
        let pinned = book.pinnedSessions.contains(session.id)
        return Button {
            open(session)
            searchFocused = false
        } label: {
            Text(session.name).lineLimit(1).foregroundStyle(.primary)
                .frame(maxWidth:.infinity,minHeight:32,alignment:.leading)
        }
        .disabled(!book.ready || book.busy)
        .listRowBackground(selected ? Color.primary.opacity(0.075) : Color.clear)
        .accessibilityValue(session.date.formatted(date:.abbreviated,time:.shortened))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
            if selected {
                Button("Rename chat",systemImage:"pencil") { proposedName = session.name; renaming = true }
            }
        }
        .swipeActions(edge:.trailing,allowsFullSwipe:false) {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
        }
    }
}
