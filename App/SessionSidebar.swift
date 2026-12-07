import SwiftUI

struct SessionSidebar: View {
    @Bindable var book:Notebook
    @Binding var destination: Destination
    let open: (SavedSession) -> Void
    let newChat: () -> Void
    let settings: () -> Void
    let showsDestinations:Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var searching = false
    @State private var removing:SavedSession?
    @State private var renameTarget:SavedSession?
    @State private var reading:SavedSession?
    @State private var renaming = false
    @State private var proposedName = ""
    private enum DayGroup:Hashable {
        case today,yesterday,lastWeek,lastMonth,month(Date),year(Int)
        var title:LocalizedStringResource {
            switch self {
            case .today:"Today"
            case .yesterday:"Yesterday"
            case .lastWeek:"Previous 7 Days"
            case .lastMonth:"Previous 30 Days"
            case .month(let date):"\(date,format:.dateTime.month(.wide))"
            case .year(let year):"\(String(year))"
            }
        }
    }
    @State private var groups:[(DayGroup,[SavedSession])] = []
    @State private var pinned:[SavedSession] = []
    @FocusState private var searchFocused: Bool
    private func regroup() {
        var groups = [(DayGroup,[SavedSession])](), pinned = [SavedSession]()
        let calendar = Calendar.autoupdatingCurrent, today = calendar.startOfDay(for:Date())
        for row in book.sessions {
            if book.pinnedSessions.contains(row.id) { pinned.append(row); continue }
            let days = calendar.dateComponents([.day],from:calendar.startOfDay(for:row.date),to:today).day ?? 0
            let title:DayGroup
            switch days {
            case ...0: title = .today
            case 1: title = .yesterday
            case 2...8: title = .lastWeek
            case 9...30: title = .lastMonth
            default: title = calendar.component(.year,from:row.date) == calendar.component(.year,from:today) ? .month(calendar.dateInterval(of:.month,for:row.date)?.start ?? row.date) : .year(calendar.component(.year,from:row.date))
            }
            if groups.last?.0 == title { groups[groups.count-1].1.append(row) } else { groups.append((title,[row])) }
        }
        self.groups = groups; self.pinned = pinned
    }
    private var selection:Binding<String?> {
        Binding(get:{ destination == .chat ? book.sessionPath ?? "section.Chat" : "section." + destination.rawValue },set:{ value in
            if let value, value.hasPrefix("section."),let tab = Destination(rawValue:String(value.dropFirst(8))) { destination = tab }
            else if let row = book.sessions.first(where:{ $0.id == value }) { select(row) }
        })
    }
    private func select(_ row:SavedSession) {
        let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
        if row.id == book.sessionPath || book.canStartSession && row.cwd == cwd { open(row) } else { reading = row }
    }
    private var matches: [SavedSession] {
        search.isEmpty ? book.sessions : book.sessions.filter { $0.name.localizedStandardContains(search) }
    }

    @ViewBuilder private var destinationSection:some View {
        if showsDestinations {
            Section {
                ForEach(Destination.allCases,id:\.self) { item in
                    Button { destination = item } label: {
                        HStack {
                            Label(String(localized:item.title),systemImage:item.symbol)
                                .symbolRenderingMode(.monochrome).foregroundStyle(.primary)
                            if item == .chat && book.busy { Spacer(); ProgressView().controlSize(.mini).accessibilityLabel("Pi is replying") }
                        }
                    }
                    .tag("section." + item.rawValue)
                    .accessibilityAddTraits(destination == item ? .isSelected : [])
                }
            }
        }
    }
    @ViewBuilder private var sessionSections:some View {
        if search.isEmpty && !pinned.isEmpty {
            Section("Pinned") {
                ForEach(pinned) { sessionRow($0) }
            }
        }
        if !search.isEmpty {
            Section("Search results") { ForEach(matches) { sessionRow($0) } }
        } else {
            ForEach(groups.indices,id:\.self) { index in
                Section(String(localized:groups[index].0.title)) { ForEach(groups[index].1) { sessionRow($0) } }
            }
        }
    }
    @ViewBuilder private var sessionStatus:some View {
        if matches.isEmpty {
            if book.listingSessions { ProgressView("Loading chats…") }
            else if !search.isEmpty { ContentUnavailableView.search(text:search) }
            else { ContentUnavailableView("No chats yet",systemImage:"bubble.left",description:Text("Start a chat or choose another folder.")) }
        }
        if (book.busy || !book.ready) && !showsDestinations {
            Button(book.busy ? "Return to current task" : "Return to chat",systemImage:"bubble.left") {
                open(SavedSession(id:book.sessionPath ?? "",name:"Current chat",date:Date()))
            }
        }
    }
    private var sessionList:some View {
        let selected:Binding<String?>? = showsDestinations ? selection : nil
        return List(selection:selected) {
            destinationSection
            sessionSections
            sessionStatus
        }.modifier(ChatListAppearance(sidebar:showsDestinations))
        .onChange(of:book.sessions,initial:true) { _,_ in regroup() }
        .onChange(of:book.pinnedSessions) { _,_ in regroup() }
        .searchable(text:$search,isPresented:$searching,prompt:"Search chats")
        .refreshable { book.refreshSessions() }
        .animation(.pocketLayout(reduceMotion),value:book.sessions.map(\.id))
        .animation(.pocketLayout(reduceMotion),value:book.pinnedSessions)
    }
    private var chatListActions:some View {
        sessionList
        .sheet(item:$reading) { item in SessionReader(session:item,file:book.sessionFile(item.id),stopTask:book.busy ? book.stop : nil) }
        .confirmationDialog("Delete chat?",isPresented:Binding(get:{removing != nil},set:{if !$0 { removing = nil }}),titleVisibility:.visible,presenting:removing) { item in
            Button("Delete",role:.destructive) { book.removeSession(item) }
        } message: { item in Text("“" + item.name + "” and its draft will be deleted from this device.") }
        .navigationTitle(showsDestinations ? "PocketPi" : "Chats")
        .toolbarTitleDisplayMode(showsDestinations ? .inlineLarge : .large)
        .toolbar { folderFilter }
    }

    private var folderFilter:some ToolbarContent {
        ToolbarItem(placement:.primaryAction) {
            Menu {
                Picker("Chats",selection:$book.browseAllFolders) {
                    Text("Working folder").tag(false)
                    Text("All folders").tag(true)
                }
            } label: {
                Label("Chat folders",systemImage:"line.3.horizontal.decrease")
            }
        }
    }

    var body:some View {
        chatListActions.safeAreaInset(edge:.bottom,alignment:.trailing) {
            HStack {
                Button("Settings",systemImage:"gearshape",action:settings).labelStyle(.iconOnly)
                    .sidebarAction(circular:true).accessibilityIdentifier("settings-sidebar")
                Spacer()
                Button("New Chat",systemImage:"square.and.pencil",action:newChat)
                .sidebarAction(circular:false).accessibilityIdentifier("new-chat-toolbar")
                .disabled(!book.canStartSession)
            }.padding(.horizontal,16).padding(.vertical,10).background(.bar)
        }
        .onChange(of:searching) { if searching { searchFocused = true } }
        .alert("Rename Chat…",isPresented:$renaming) {
            TextField("Chat title",text:$proposedName)
            Button("Cancel",role:.cancel) {}
            Button("Save") { if let renameTarget { book.renameSession(renameTarget,to:proposedName) } }.keyboardShortcut(.defaultAction)
                .disabled(proposedName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }

    private func sessionRow(_ session:SavedSession) -> some View {
        let selected = destination == .chat && (book.openingSession?.id ?? book.sessionPath) == session.id
        let pinned = book.pinnedSessions.contains(session.id)
        return Button {
            select(session)
            searchFocused = false
        } label: {
            HStack(spacing:PocketSpacing.small) {
                VStack(alignment:.leading,spacing:PocketSpacing.tight) {
                    Text(session.name).font(.body).adaptiveLines(2)
                    Text(session.date,format:.dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                if selected && book.busy { ProgressView().controlSize(.mini).accessibilityLabel("Pi is replying") }
                if pinned { Image(systemName:"pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true) }
                if !showsDestinations { Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
            }.foregroundStyle(.primary).padding(.horizontal,12).padding(.vertical,8)
                .frame(minHeight:46).contentShape(Rectangle())
        }
        .tag(session.id).buttonStyle(SessionButtonStyle(selected:false)).hoverEffect(.highlight)
        .contentShape(.contextMenuPreview,RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top:2,leading:10,bottom:2,trailing:10))
        .accessibilityValue((pinned ? String(localized:"Pinned") + ", " : "") + session.date.formatted(date:.abbreviated,time:.shortened))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
            Button("Rename Chat…",systemImage:"pencil") { renameTarget = session; proposedName = session.name; renaming = true }
            if let file = book.sessionFile(session.id) { ShareLink(item:file) { Label("Export Chat",systemImage:"square.and.arrow.up") } }
            Button("Delete",systemImage:"trash",role:.destructive) { removing = session }
        }
        .swipeActions(edge:.trailing,allowsFullSwipe:false) {
            Button("Delete",systemImage:"trash",role:.destructive) { removing = session }
        }
        .swipeActions(edge:.leading,allowsFullSwipe:true) {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
        }
    }
}

private struct ChatListAppearance:ViewModifier {
    let sidebar:Bool
    func body(content:Content) -> some View { if sidebar { content.listStyle(.sidebar) } else { content.listStyle(.plain) } }
}
private struct SessionButtonStyle:ButtonStyle {
    let selected:Bool
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.background {
            RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous)
                .fill(configuration.isPressed || selected ? PocketFill.selected : Color.clear)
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
