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
    /// Chats whose messages contain the search, with an excerpt.
    @State private var contentMatches: [String:String] = [:]
    @State private var searching = false
    @State private var removing:SavedSession?
    @State private var renameTarget:SavedSession?
    @State private var reading:SavedSession?
    @State private var renaming = false
    @State private var proposedName = ""
    /// iPhone shows the list in a side drawer: a compact header, Pinned and Recents, and floating buttons.
    private var drawer:Bool { !showsDestinations }
    @AppStorage("pinnedCollapsed") private var pinnedCollapsed = false
    @State private var showAllPinned = false
    @State private var taps = 0
    @FocusState private var searchFocused:Bool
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
        // On iPhone the drawer closing gives the feedback; the iPad sidebar has its own selection highlight.
        let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
        if row.id == book.sessionPath || book.canStartSession && row.cwd == cwd { open(row) } else { reading = row }
    }
    private var matches: [SavedSession] {
        search.isEmpty ? book.sessions : book.sessions.filter { $0.name.localizedStandardContains(search) || contentMatches[$0.id] != nil }
    }
    /// Looks inside the chats a moment after typing stops.
    private func searchContents() async {
        let query = search.trimmingCharacters(in:.whitespacesAndNewlines)
        guard query.count >= 2 else { contentMatches = [:]; return }
        try? await Task.sleep(for:.milliseconds(300))
        guard !Task.isCancelled else { return }
        var files:[(id:String,url:URL)] = []
        for session in book.sessions {
            if let url = book.sessionFile(session.id) { files.append((id:session.id,url:url)) }
        }
        let work = Task.detached(priority:.userInitiated) { ChatSearch.find(query,in:files) }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled { contentMatches = found }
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
    private var recents:[SavedSession] { groups.flatMap(\.rows) }
    @ViewBuilder private var drawerSections:some View {
        if !pinned.isEmpty {
            Section {
                if !pinnedCollapsed {
                    ForEach(showAllPinned ? pinned : Array(pinned.prefix(5))) { sessionRow($0) }
                    if pinned.count > 5 {
                        Button { withAnimation(.pocketLayout(reduceMotion)) { showAllPinned.toggle() }; taps += 1 } label: {
                            HStack {
                                Text(showAllPinned ? "Show Less" : "Show All \(pinned.count)")
                                Spacer(minLength:0)
                                Image(systemName:showAllPinned ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold))
                            }
                            .font(.subheadline).foregroundStyle(Color.secondary)
                            .padding(.horizontal,12).frame(minHeight:40).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top:0,leading:8,bottom:0,trailing:8)).listRowSeparator(.hidden).listRowBackground(Color.clear)
                    }
                }
            } header: {
                Button { withAnimation(.pocketLayout(reduceMotion)) { pinnedCollapsed.toggle() }; taps += 1 } label: {
                    HStack {
                        Text("Pinned")
                        Spacer(minLength:0)
                        Image(systemName:pinnedCollapsed ? "chevron.down" : "chevron.up").font(.caption.weight(.semibold))
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(DrawerSectionHeader())
                .accessibilityLabel(pinnedCollapsed ? "Show Pinned Chats" : "Hide Pinned Chats")
            }
        }
        if !recents.isEmpty {
            Section { ForEach(recents) { sessionRow($0) } } header: { Text("Recents").modifier(DrawerSectionHeader()) }
        }
    }
    @ViewBuilder private var sessionSections:some View {
        if drawer && search.isEmpty {
            drawerSections
        } else {
            classicSections
        }
    }
    @ViewBuilder private var classicSections:some View {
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
        let list = List(selection:selected) {
            destinationSection
            sessionSections
        }.modifier(ChatListAppearance(sidebar:showsDestinations))
        .overlay { emptyList }
        .onChange(of:book.sessions,initial:true) { _,_ in regroup() }
        .onChange(of:book.pinnedSessions) { _,_ in regroup() }
        .onChange(of:searching) { if !searching && book.browseAllFolders { book.browseAllFolders = false } }
        .refreshable { book.refreshSessions() }
        return Group {
            if drawer {
                list
                    .scrollContentBackground(.hidden)
                    .background(Color(uiColor:.systemBackground))
                    .safeAreaInset(edge:.top,spacing:0) { drawerHeader }
                    .safeAreaInset(edge:.bottom,spacing:0) { drawerButtons }
                    .haptic(.selection,trigger:taps)
                    .haptic(.impact(weight:.medium,intensity:0.8),trigger:book.pinnedSessions)
                    .task(id:search) { await searchContents() }
            } else {
                list
                    .searchable(text:$search,isPresented:$searching,prompt:"Search Chats")
                    .task(id:search) { await searchContents() }
                    // Like Mail's mailbox scope: search this folder or every folder.
                    .searchScopes($book.browseAllFolders,activation:.onSearchPresentation) {
                        Text(folderName).tag(false)
                        Text("All Folders").tag(true)
                    }
            }
        }
    }

    // MARK: Drawer (iPhone)

    private var drawerHeader:some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            HStack(spacing:PocketSpacing.tight) {
                Menu {
                    Section("Working Folder") {
                        Button { chooseFolder(nil) } label: {
                            Label("PocketPi Files",systemImage:book.currentFolder == nil ? "checkmark" : "internaldrive")
                        }
                        ForEach(book.folders) { folder in
                            Button { chooseFolder(folder.id) } label: {
                                Label(folder.name,systemImage:book.currentFolder == folder.id ? "checkmark" : folder.needsAccess ? "folder.badge.questionmark" : "folder")
                            }
                        }
                    }
                    Button("Manage Folders…",systemImage:"folder.badge.gearshape") { destination = .folders }
                } label: {
                    HStack(spacing:6) {
                        Text(verbatim:folderName).font(.title2.weight(.bold)).foregroundStyle(Color.primary).lineLimit(1)
                        Image(systemName:"chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Color.secondary)
                    }
                    .frame(minHeight:44).contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized:"Working folder, \(folderName)"))
                .accessibilityIdentifier("drawer-folder")
                Spacer(minLength:PocketSpacing.small)
                Button {
                    withAnimation(.pocketLayout(reduceMotion)) { searching.toggle() }
                    if searching { searchFocused = true } else { search = "" }
                } label: {
                    Image(systemName:searching ? "xmark" : "magnifyingglass").font(.body.weight(.semibold))
                        .contentTransition(.symbolEffect(.replace)).pocketIconTarget()
                }
                .buttonStyle(PocketPress())
                .accessibilityLabel(searching ? "Close Search" : "Search Chats")
                .accessibilityIdentifier("drawer-search")
            }
            if searching {
                VStack(alignment:.leading,spacing:PocketSpacing.small) {
                    HStack(spacing:PocketSpacing.small) {
                        Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search Chats",text:$search).focused($searchFocused).submitLabel(.search)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        if !search.isEmpty {
                            Button("Clear",systemImage:"xmark.circle.fill") { search = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal,12).frame(minHeight:40)
                    .background(PocketFill.inset,in:Capsule())
                    Picker("Search In",selection:$book.browseAllFolders) {
                        Text(verbatim:folderName).tag(false)
                        Text("All Folders").tag(true)
                    }.pickerStyle(.segmented)
                }
                .transition(.move(edge:.top).combined(with:.opacity))
            }
        }
        .padding(.horizontal,PocketSpacing.section).padding(.top,PocketSpacing.small).padding(.bottom,PocketSpacing.tight)
        .background(Color(uiColor:.systemBackground))
    }

    private var drawerButtons:some View {
        HStack(alignment:.bottom) {
            Button(action:settings) {
                Image(systemName:"gearshape").font(.title3).foregroundStyle(Color.primary)
                    .frame(width:48,height:48).pocketFloatingCircle()
            }
            .buttonStyle(PocketPress())
            .accessibilityLabel("Settings").accessibilityIdentifier("settings-sidebar")
            Spacer()
            Button(action:newChat) {
                Image(systemName:"square.and.pencil").font(.title3.weight(.semibold)).foregroundStyle(Color(uiColor:.systemBackground))
                    .frame(width:52,height:52).background(Color.primary,in:Circle())
                    .shadow(color:.black.opacity(0.18),radius:8,y:3)
            }
            .buttonStyle(PocketPress())
            .disabled(!book.canOpenNewChat)
            .accessibilityLabel("New Chat").accessibilityIdentifier("new-chat-toolbar")
        }
        .padding(.horizontal,PocketSpacing.section).padding(.top,PocketSpacing.small).padding(.bottom,PocketSpacing.small)
        .background(alignment:.bottom) {
            // Rows fade out under the buttons instead of ending at a hard edge.
            LinearGradient(colors:[Color(uiColor:.systemBackground).opacity(0),Color(uiColor:.systemBackground)],startPoint:.top,endPoint:.bottom)
                .padding(.top,-24).ignoresSafeArea(edges:.bottom).allowsHitTesting(false)
        }
    }

    private func chooseFolder(_ id:UUID?) {
        guard id != book.currentFolder else { return }
        guard book.canChangeConfiguration else {
            book.noticeText = String(localized:"You can change folders when Pi finishes this task.")
            return
        }
        if let id, book.folders.first(where:{ $0.id == id })?.needsAccess == true { destination = .folders; return }
        taps += 1
        book.rpc.editFolders { try $0.select(id) }
    }
    private var chatListActions:some View {
        sessionList
        .sheet(item:$reading) { item in SessionReader(session:item,file:book.sessionFile(item.id),stopTask:book.busy ? { book.stop() } : nil) }
        .confirmationDialog("Delete this chat?",isPresented:Binding(get:{removing != nil},set:{if !$0 { removing = nil }}),titleVisibility:.visible,presenting:removing) { item in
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
        // The iPhone drawer has its own floating buttons instead.
        if showsDestinations { ToolbarItemGroup(placement:.bottomBar) { settingsButton; Spacer() } }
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
    @ViewBuilder private func rowLabel(_ session:SavedSession,selected:Bool,pinned:Bool) -> some View {
        if drawer && search.isEmpty {
            // Drawer rows are just the title; the open chat is highlighted.
            HStack(spacing:PocketSpacing.small) {
                Text(session.name).font(.body).foregroundStyle(Color.primary).lineLimit(1)
                Spacer(minLength:0)
                if selected && book.busy { ProgressView().controlSize(.small).accessibilityLabel("Pi is working") }
            }
            .padding(.horizontal,12).frame(minHeight:44)
            .background(selected ? PocketFill.selected : Color.clear,in:RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
            .contentShape(Rectangle())
        } else {
            classicRowLabel(session,selected:selected,pinned:pinned)
        }
    }
    private func classicRowLabel(_ session:SavedSession,selected:Bool,pinned:Bool) -> some View {
        HStack(spacing:PocketSpacing.small) {
            VStack(alignment:.leading,spacing:2) {
                Text(session.name).font(.body).foregroundStyle(Color.primary).adaptiveLines(2)
                Text(verbatim:book.browseAllFolders ? rowDate(session.date) + " · " + folderName(for:session.cwd) : rowDate(session.date))
                    .font(.footnote).foregroundStyle(Color.secondary).lineLimit(1)
                if !search.isEmpty, !session.name.localizedStandardContains(search), let excerpt = contentMatches[session.id] {
                    Text(verbatim:excerpt).font(.caption).foregroundStyle(Color.secondary).lineLimit(2)
                }
            }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
            if selected && book.busy { ProgressView().controlSize(.small).accessibilityLabel("Pi is working") }
            if pinned { Image(systemName:"pin.fill").font(.caption).foregroundStyle(Color.secondary).accessibilityHidden(true) }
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
        .listRowInsets(drawer ? EdgeInsets(top:1,leading:8,bottom:1,trailing:8) : nil)
        .listRowBackground(drawer ? Color.clear : nil)
        // The visible date is already part of the row's label; the value only adds what isn't shown as text.
        .accessibilityValue(pinned ? String(localized:"Pinned") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
            Button("Rename…",systemImage:"pencil") { renameTarget = session; proposedName = session.name; renaming = true }
            if let file = book.sessionFile(session.id) {
                ShareLink(item:ChatExport(title:session.name,file:file),preview:SharePreview(session.name)) { Label("Export as Markdown…",systemImage:"doc.richtext") }
                ShareLink(item:file) { Label("Export Session File…",systemImage:"square.and.arrow.up") }
                let folder = book.folders.first { $0.point == session.cwd }
                ShareLink(item:ContinueExport(title:session.name,session:file,project:folder?.resolvedURL,
                                              folderName:folder?.name ?? String(localized:"PocketPi Files"),cwd:session.cwd),
                          preview:SharePreview(session.name)) { Label("Continue on a Computer…",systemImage:"laptopcomputer") }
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

/// Small grey section titles, like a sidebar's, in the drawer.
private struct DrawerSectionHeader:ViewModifier {
    func body(content:Content) -> some View {
        content.font(.footnote.weight(.semibold)).foregroundStyle(Color.secondary).textCase(nil)
            .padding(.horizontal,4).padding(.top,PocketSpacing.small)
    }
}

private struct ChatListAppearance:ViewModifier {
    let sidebar:Bool
    func body(content:Content) -> some View { if sidebar { content.listStyle(.sidebar) } else { content.listStyle(.plain) } }
}
