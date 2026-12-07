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
    private struct SessionGroup:Identifiable {
        let day:DayGroup
        var rows:[SavedSession]
        var id:DayGroup { day }
    }
    @State private var groups:[SessionGroup] = []
    @State private var pinned:[SavedSession] = []
    private func regroup() {
        var groups = [SessionGroup](), pinned = [SavedSession]()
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
            if groups.last?.day == title { groups[groups.count-1].rows.append(row) } else { groups.append(SessionGroup(day:title,rows:[row])) }
        }
        withAnimation(.pocketLayout(reduceMotion)) { self.groups = groups; self.pinned = pinned }
    }
    /// iPad sidebar selection. Rows carry tags, so taps and arrow keys both go through here.
    private var selection:Binding<String?> {
        Binding(get:{ destination == .chat ? book.openingSession?.id ?? book.sessionPath ?? "section.Chat" : "section." + destination.rawValue },set:{ value in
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
    private var folderName:String { book.folders.first { $0.id == book.currentFolder }?.name ?? "PocketPi" }
    private func folderName(for cwd:String) -> String {
        cwd == "/workspace" ? "PocketPi" : book.folders.first { $0.point == cwd }?.name ?? (cwd as NSString).lastPathComponent
    }

    @ViewBuilder private var destinationSection:some View {
        if showsDestinations {
            Section {
                ForEach(Destination.allCases,id:\.self) { item in
                    HStack {
                        Label(String(localized:item.title),systemImage:item.symbol)
                        if item == .chat && book.busy {
                            Spacer()
                            ProgressView().controlSize(.small).accessibilityLabel("Pi is working")
                        }
                    }
                    .tag("section." + item.rawValue)
                    .accessibilityAddTraits(.isButton)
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
            if !matches.isEmpty { Section { ForEach(matches) { sessionRow($0) } } }
        } else {
            ForEach(groups) { group in
                Section(String(localized:group.day.title)) { ForEach(group.rows) { sessionRow($0) } }
            }
        }
        if showsDestinations && matches.isEmpty && !book.listingSessions {
            // The sidebar keeps its destinations, so its empty state stays a quiet row.
            Section("Chats") {
                Text(search.isEmpty ? "No chats in \(folderName) yet." : "No chats match “\(search)”.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .selectionDisabled()
            }
        }
    }
    @ViewBuilder private var emptyList:some View {
        if !showsDestinations && matches.isEmpty {
            if book.listingSessions { ProgressView("Loading Chats…") }
            else if !search.isEmpty { ContentUnavailableView.search(text:search) }
            else {
                ContentUnavailableView {
                    Label("No Chats Yet",systemImage:"bubble.left.and.bubble.right")
                } description: {
                    Text(book.browseAllFolders ? "Chats you start appear here." : "Chats in \(folderName) appear here.")
                } actions: {
                    Button("New Chat",action:newChat).buttonStyle(.borderedProminent).disabled(!book.canOpenNewChat)
                }
            }
        }
    }
    private var sessionList:some View {
        let selected:Binding<String?>? = showsDestinations ? selection : nil
        return List(selection:selected) {
            destinationSection
            sessionSections
        }.modifier(ChatListAppearance(sidebar:showsDestinations))
        .overlay { emptyList }
        .onChange(of:book.sessions,initial:true) { _,_ in regroup() }
        .onChange(of:book.pinnedSessions) { _,_ in regroup() }
        .searchable(text:$search,isPresented:$searching,prompt:"Search Chats")
        // Like Mail's mailbox scope: search this folder or every folder.
        .searchScopes($book.browseAllFolders,activation:.onSearchPresentation) {
            Text(folderName).tag(false)
            Text("All Folders").tag(true)
        }
        .onChange(of:searching) { if !searching && book.browseAllFolders { book.browseAllFolders = false } }
        .refreshable { book.refreshSessions() }
    }
    private var chatListActions:some View {
        sessionList
        .sheet(item:$reading) { item in SessionReader(session:item,file:book.sessionFile(item.id),stopTask:book.busy ? { book.stop() } : nil) }
        .confirmationDialog("Delete Chat?",isPresented:Binding(get:{removing != nil},set:{if !$0 { removing = nil }}),titleVisibility:.visible,presenting:removing) { item in
            Button("Delete Chat",role:.destructive) { book.removeSession(item) }
        } message: { item in Text("“\(item.name)” and its draft will be deleted from this device.") }
        .navigationTitle(Text(showsDestinations ? "PocketPi" : "Chats"))
        .toolbarTitleDisplayMode(showsDestinations ? .inline : .large)
        .toolbar { listToolbar }
    }

    private var settingsButton:some View {
        Button("Settings",systemImage:"gearshape",action:settings)
            .accessibilityIdentifier("settings-sidebar")
    }
    private var newChatButton:some View {
        Button("New Chat",systemImage:"square.and.pencil",action:newChat)
            .disabled(!book.canOpenNewChat)
            .accessibilityIdentifier("new-chat-toolbar")
    }
    @ToolbarContentBuilder private var listToolbar:some ToolbarContent {
        // iPad: New Chat lives in the detail toolbar, which is visible whether or not the sidebar is.
        if showsDestinations { ToolbarItemGroup(placement:.bottomBar) { settingsButton; Spacer() } }
        if !showsDestinations {
            ToolbarItem(placement:.topBarLeading) { settingsButton }
            ToolbarItem(placement:.topBarTrailing) { newChatButton }
        }
    }

    var body:some View {
        chatListActions
        .alert("Rename Chat",isPresented:$renaming) {
            TextField("Chat title",text:$proposedName)
            Button("Cancel",role:.cancel) {}
            Button("Save") { if let renameTarget { book.renameSession(renameTarget,to:proposedName) } }.keyboardShortcut(.defaultAction)
                .disabled(proposedName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }

    private func rowDate(_ date:Date) -> String {
        Calendar.autoupdatingCurrent.isDateInToday(date) ? date.formatted(date:.omitted,time:.shortened) : date.formatted(.dateTime.month(.abbreviated).day())
    }
    private func rowLabel(_ session:SavedSession,selected:Bool,pinned:Bool) -> some View {
        HStack(spacing:PocketSpacing.small) {
            VStack(alignment:.leading,spacing:2) {
                Text(session.name).font(.body).foregroundStyle(Color.primary).adaptiveLines(2)
                Text(verbatim:book.browseAllFolders ? rowDate(session.date) + " · " + folderName(for:session.cwd) : rowDate(session.date))
                    .font(.footnote).foregroundStyle(Color.secondary).lineLimit(1)
            }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
            if selected && book.busy { ProgressView().controlSize(.small).accessibilityLabel("Pi is working") }
            if pinned { Image(systemName:"pin.fill").font(.caption).foregroundStyle(Color.secondary).accessibilityHidden(true) }
            if !showsDestinations { Image(systemName:"chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor:.tertiaryLabel)).accessibilityHidden(true) }
        }.padding(.vertical,2).frame(minHeight:44).contentShape(Rectangle())
    }

    @ViewBuilder private func rowContainer(_ session:SavedSession,selected:Bool,pinned:Bool) -> some View {
        if showsDestinations {
            rowLabel(session,selected:selected,pinned:pinned).accessibilityAddTraits(.isButton)
        } else {
            Button { select(session) } label: { rowLabel(session,selected:selected,pinned:pinned) }
        }
    }

    private func sessionRow(_ session:SavedSession) -> some View {
        let selected = destination == .chat && (book.openingSession?.id ?? book.sessionPath) == session.id
        let pinned = book.pinnedSessions.contains(session.id)
        return rowContainer(session,selected:selected,pinned:pinned)
        .tag(session.id)
        .listRowSeparator(.hidden)
        // The visible date is already part of the row's label; the value only adds what isn't shown as text.
        .accessibilityValue(pinned ? String(localized:"Pinned") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
            Button("Rename…",systemImage:"pencil") { renameTarget = session; proposedName = session.name; renaming = true }
            if let file = book.sessionFile(session.id) {
                ShareLink(item:ChatExport(title:session.name,file:file),preview:SharePreview(session.name)) { Label("Export as Markdown…",systemImage:"doc.richtext") }
                ShareLink(item:file) { Label("Export Session File…",systemImage:"square.and.arrow.up") }
            }
            Divider()
            Button("Delete…",systemImage:"trash",role:.destructive) { removing = session }
        }
        .swipeActions(edge:.trailing,allowsFullSwipe:false) {
            // Not role:.destructive, which removes the row before the confirmation is answered.
            Button("Delete",systemImage:"trash") { removing = session }.tint(.red)
        }
        .swipeActions(edge:.leading,allowsFullSwipe:true) {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }.tint(.orange)
        }
    }
}

private struct ChatListAppearance:ViewModifier {
    let sidebar:Bool
    func body(content:Content) -> some View { if sidebar { content.listStyle(.sidebar) } else { content.listStyle(.plain) } }
}
