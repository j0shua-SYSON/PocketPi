import SwiftUI

struct SessionSidebar: View {
    @ObservedObject var book: Notebook
    @Binding var destination: Destination
    let open: (SavedSession) -> Void
    let newChat: () -> Void
    let settings: () -> Void
    let showsDestinations:Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var searching = false
    @State private var renaming = false
    @State private var proposedName = ""
    @FocusState private var searchFocused: Bool
    private enum DayGroup:String,CaseIterable {
        case today = "Today", yesterday = "Yesterday", week = "Previous 7 days", earlier = "Earlier"
        static func group(_ date:Date) -> Self {
            let calendar = Calendar.current
            if calendar.isDateInToday(date) { return .today }
            if calendar.isDateInYesterday(date) { return .yesterday }
            let start = calendar.startOfDay(for:Date())
            if let week = calendar.date(byAdding:.day,value:-6,to:start), date >= week { return .week }
            return .earlier
        }
    }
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
            if !searching && showsDestinations {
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
            if searching {
                Section("Search results") { ForEach(matches) { sessionRow($0) } }
            } else {
                let groups = Dictionary(grouping:matches.filter { !book.pinnedSessions.contains($0.id) },by:{ DayGroup.group($0.date) })
                ForEach(DayGroup.allCases,id:\.self) { group in
                    if let sessions = groups[group] { Section(group.rawValue) { ForEach(sessions) { sessionRow($0) } } }
                }
            }
            if matches.isEmpty {
                Text(search.isEmpty ? "No conversations yet" : "No matching conversations").foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle(showsDestinations ? "" : "Chats")
        .navigationBarTitleDisplayMode(showsDestinations ? .inline : .large)
        .toolbar {
            if showsDestinations {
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
                    .sidebarAction(circular:true).keyboardShortcut(",",modifiers:.command)
                Spacer()
                Button("New chat",systemImage:"square.and.pencil",action:newChat)
                .sidebarAction(circular:false)
                .keyboardShortcut("n",modifiers:.command).disabled(!book.ready || book.busy || book.openingSession != nil)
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
        let selected = destination == .chat && (book.openingSession?.id ?? book.sessionPath) == session.id
        let pinned = book.pinnedSessions.contains(session.id)
        return Button {
            open(session)
            searchFocused = false
        } label: {
            HStack(spacing:10) {
                Text(session.name).font(.body.weight(selected ? .semibold : .regular)).lineLimit(2)
                    .multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                if pinned { Image(systemName:"pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true) }
                if !showsDestinations { Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
            }.foregroundStyle(.primary).padding(.horizontal,12).padding(.vertical,8)
                .frame(minHeight:46).contentShape(Rectangle())
        }
        .buttonStyle(SessionButtonStyle(selected:selected))
        .disabled(!book.ready || book.busy || book.shellRunning)
        .listRowSeparator(.hidden).listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top:2,leading:10,bottom:2,trailing:10))
        .accessibilityValue(session.date.formatted(date:.abbreviated,time:.shortened))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
            if selected && book.openingSession == nil {
                Button("Rename chat",systemImage:"pencil") { proposedName = session.name; renaming = true }
            }
        }
        .swipeActions(edge:.trailing,allowsFullSwipe:false) {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
        }
    }
}

private struct SessionButtonStyle:ButtonStyle {
    let selected:Bool
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.background {
            RoundedRectangle(cornerRadius:13,style:.continuous)
                .fill(Color.primary.opacity(configuration.isPressed ? 0.14 : (selected ? 0.075 : 0)))
        }
    }
}

private extension View {
    @ViewBuilder func sidebarAction(circular:Bool) -> some View {
        if #available(iOS 26, *) {
            self.buttonStyle(.glass).buttonBorderShape(circular ? .circle : .capsule).controlSize(.large)
        } else {
            self.buttonStyle(.bordered).buttonBorderShape(circular ? .circle : .capsule).controlSize(.large)
        }
    }
}
