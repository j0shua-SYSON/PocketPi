import SwiftUI

struct SessionSidebar: View {
    @Bindable var book:Notebook
    @Binding var destination: Destination
    let open: (SavedSession) -> Void
    let newChat: () -> Void
    let settings: () -> Void
    let showsDestinations:Bool
    /// Whether the iPhone drawer is showing. Closing it ends a search, so its keyboard and text don't linger, and
    /// closes the reader opened from it.
    var drawerOpen = true
    let collapsed:Bool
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
    /// iPhone shows the list in a side drawer: a title, Pinned and Recents, and two floating buttons.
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
        Binding(get:{
            // In a collapsed split view the current row must still be tappable to reopen it.
            if collapsed { return nil }
            return destination == .chat ? book.openingSession?.id ?? book.sessionPath ?? "section.Chat" : "section." + destination.rawValue
        },set:{ value in
            if let value, value.hasPrefix("section."),let tab = Destination(rawValue:String(value.dropFirst(8))) {
                if destination != tab { taps += 1 }
                destination = tab
            }
            else if let row = book.sessions.first(where:{ $0.id == value }) { select(row) }
        })
    }
    private func select(_ row:SavedSession) {
        // On iPhone the drawer closing gives the feedback; the iPad sidebar has its own selection highlight.
        let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
        if row.id == book.sessionPath || book.canStartSession && row.cwd == cwd {
            if !drawer && !isOpenChat(row) { taps += 1 }
            open(row)
        } else {
            taps += 1
            reading = row
        }
    }
    private var matches: [SavedSession] {
        search.isEmpty ? book.sessions : book.sessions.filter { $0.name.localizedStandardContains(search) || contentMatches[$0.id] != nil }
    }
    private struct SearchScope:Equatable {
        let term:String
        let all:Bool
        let folder:UUID?
        let sessions:[SavedSession]
    }
    private var searchScope:SearchScope {
        SearchScope(term:search,all:book.browseAllFolders,folder:book.currentFolder,sessions:book.sessions)
    }
    /// Looks inside the chats a moment after typing stops.
    private func searchContents() async {
        let scope = searchScope
        contentMatches = [:]
        let query = scope.term.trimmingCharacters(in:.whitespacesAndNewlines)
        guard query.count >= 2 else { return }
        try? await Task.sleep(for:.milliseconds(300))
        guard !Task.isCancelled else { return }
        var files:[(id:String,url:URL)] = []
        for session in scope.sessions {
            if let url = book.sessionFile(session.id) { files.append((id:session.id,url:url)) }
        }
        let work = Task.detached(priority:.userInitiated) { ChatSearch.find(query,in:files) }
        let found = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if !Task.isCancelled && scope == searchScope { contentMatches = found }
    }
    private var folderName:String { book.folders.first { $0.id == book.currentFolder }?.name ?? "PocketPi" }
    private func folderName(for cwd:String) -> String {
        cwd == "/workspace" ? "PocketPi" : book.folders.first { $0.point == cwd }?.name ?? (cwd as NSString).lastPathComponent
    }
    private func isOpenChat(_ session:SavedSession) -> Bool {
        destination == .chat && (book.openingSession?.id ?? book.sessionPath) == session.id
    }

    // MARK: Sidebar (iPad)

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
    private var sidebarList:some View {
        List(selection:selection) {
            destinationSection
            classicSections
        }
        .listStyle(.sidebar)
        .refreshable { book.refreshSessions() }
        .searchable(text:$search,isPresented:$searching,prompt:"Search Chats")
        .task(id:searchScope) { await searchContents() }
        // Like Mail's mailbox scope: search this folder or every folder.
        .searchScopes($book.browseAllFolders,activation:.onSearchPresentation) {
            Text(folderName).tag(false)
            Text("All Folders").tag(true)
        }
    }
    private func sessionRow(_ session:SavedSession) -> some View {
        let selected = isOpenChat(session)
        let pinned = book.pinnedSessions.contains(session.id)
        return classicRowLabel(session,selected:selected,pinned:pinned)
            .accessibilityAddTraits(.isButton)
            .tag(session.id)
            .listRowSeparator(.hidden)
            // The visible date is already part of the row's label; the value only adds what isn't shown as text.
            .accessibilityValue(pinned ? String(localized:"Pinned") : "")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu { rowMenu(session,pinned:pinned) }
            .swipeActions(edge:.trailing,allowsFullSwipe:false) {
                // Not role:.destructive, which removes the row before the confirmation is answered.
                Button("Delete",systemImage:"trash") { removing = session }.tint(.red)
            }
            .swipeActions(edge:.leading,allowsFullSwipe:true) {
                Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }.tint(.orange)
            }
    }

    // MARK: Drawer (iPhone)

    /// A scroll view rather than a List: no separators, no sticky headers and no row swipes, so a sideways drag over
    /// the drawer always closes it. Pin, rename, export and delete are in each row's context menu.
    private var drawerList:some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:0) {
                if search.isEmpty { drawerSections } else { drawerResults }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .overlay { emptyList }
        .refreshable { book.refreshSessions() }
        .background(PocketBackground.color)
        .drawerBar(edge:.top) { drawerHeader }
        .drawerBar(edge:.bottom) { drawerButtons }
        .task(id:searchScope) { await searchContents() }
        // A closed drawer also puts away the chat it was showing in the reader, so the chat it closed for is in view.
        .onChange(of:drawerOpen) { if !drawerOpen { endSearch(); reading = nil } }
    }

    @ViewBuilder private var drawerSections:some View {
        if !pinned.isEmpty {
            Button { withAnimation(.pocketLayout(reduceMotion)) { pinnedCollapsed.toggle() }; taps += 1 } label: {
                HStack(spacing:PocketSpacing.small) {
                    Text("Pinned")
                    Spacer(minLength:0)
                    Image(systemName:pinnedCollapsed ? "chevron.down" : "chevron.up").font(.footnote.weight(.semibold))
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .modifier(DrawerSectionTitle(first:true))
            .accessibilityLabel(pinnedCollapsed ? "Show Pinned Chats" : "Hide Pinned Chats")
            .accessibilityAddTraits(.isHeader)
            if !pinnedCollapsed {
                ForEach(showAllPinned ? pinned : Array(pinned.prefix(5))) { drawerRow($0) }
                if pinned.count > 5 { showAllPinnedRow }
            }
        }
        if !recents.isEmpty {
            Text("Recents")
                .modifier(DrawerSectionTitle(first:pinned.isEmpty))
                .accessibilityAddTraits(.isHeader)
            ForEach(recents) { drawerRow($0) }
        }
    }

    private var showAllPinnedRow:some View {
        Button { withAnimation(.pocketLayout(reduceMotion)) { showAllPinned.toggle() }; taps += 1 } label: {
            HStack(spacing:PocketSpacing.small) {
                Text(showAllPinned ? "Show Less" : "Show All \(pinned.count)").lineLimit(1)
                Spacer(minLength:0)
                Image(systemName:showAllPinned ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold))
            }
            .font(.body).foregroundStyle(Color.secondary)
            .padding(.horizontal,DrawerMetrics.rowPadding).padding(.vertical,DrawerMetrics.rowVertical)
        }
        .buttonStyle(DrawerRowStyle(selected:false))
        .padding(.horizontal,DrawerMetrics.rowInset)
    }

    @ViewBuilder private var drawerResults:some View {
        ForEach(matches) { drawerRow($0,detailed:true) }
    }

    /// One line of body text, 52 points apart at the default size; only the open chat is highlighted, and the only
    /// trailing mark is a spinner on the chat Pi is working in.
    private func drawerRow(_ session:SavedSession,detailed:Bool = false) -> some View {
        let selected = isOpenChat(session)
        let pinned = book.pinnedSessions.contains(session.id)
        return Button { select(session) } label: {
            Group {
                if detailed {
                    classicRowLabel(session,selected:selected,pinned:pinned)
                        .padding(.vertical,PocketSpacing.control)
                } else {
                    HStack(spacing:PocketSpacing.small) {
                        Text(session.name).font(.body).foregroundStyle(Color.primary).lineLimit(1).truncationMode(.tail)
                            .frame(maxWidth:.infinity,alignment:.leading)
                        if selected && book.busy { ProgressView().controlSize(.small).accessibilityLabel("Pi is working") }
                    }
                    .padding(.vertical,DrawerMetrics.rowVertical)
                }
            }
            .padding(.horizontal,DrawerMetrics.rowPadding)
        }
        .buttonStyle(DrawerRowStyle(selected:selected))
        .accessibilityValue(pinned ? String(localized:"Pinned") : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contentShape(.contextMenuPreview,RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
        .contextMenu { rowMenu(session,pinned:pinned) }
        .padding(.horizontal,DrawerMetrics.rowInset)
    }

    /// Aligned with the chat's top bar: the working folder's name, which switches folders, and two round buttons.
    private var drawerHeader:some View {
        VStack(alignment:.leading,spacing:PocketSpacing.control) {
            HStack(spacing:PocketSpacing.control) {
                folderMenu.layoutPriority(1)
                Spacer(minLength:0)
                drawerCircle("folder",label:"Folders",id:"drawer-folders") { destination = .folders }
                drawerCircle(searching ? "xmark" : "magnifyingglass",label:searching ? "Close Search" : "Search Chats",id:"drawer-search",action:toggleSearch)
            }
            .padding(.leading,DrawerMetrics.titleInset).padding(.trailing,PocketSpacing.page)
            if searching { searchControls }
        }
        .padding(.bottom,PocketSpacing.small)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .modifier(DrawerBarFade(edge:.top))
    }

    /// The title never leaves the drawer: it has first claim on the row's width, then shrinks a little, then truncates.
    private var folderMenu:some View {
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
            HStack(spacing:PocketSpacing.tight) {
                Text(verbatim:folderName).font(.system(.title,design:.serif).weight(.semibold)).foregroundStyle(Color.primary)
                    .lineLimit(1).truncationMode(.tail).minimumScaleFactor(0.8)
                Image(systemName:"chevron.down").font(.footnote.weight(.bold)).foregroundStyle(Color.secondary)
            }
            .frame(minHeight:44).contentShape(Rectangle())
        }
        .accessibilityLabel(String(localized:"Working folder, \(folderName)"))
        .accessibilityIdentifier("drawer-folder")
    }

    private func drawerCircle(_ symbol:String,label:LocalizedStringKey,id:String,
                              large:Bool = false,primary:Bool = false,action:@escaping () -> Void) -> some View {
        Group {
            if #available(iOS 26,*) {
                let button = Button(action:action) {
                    Image(systemName:symbol)
                        .font(large ? .title3.weight(.medium) : .body.weight(.medium))
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonBorderShape(.circle)
                .controlSize(large ? .extraLarge : .large)
                if primary {
                    button.buttonStyle(.glassProminent).tint(Color.primary)
                        .foregroundStyle(Color(uiColor:.systemBackground))
                } else {
                    button.buttonStyle(.glass).foregroundStyle(Color.primary)
                }
            } else {
                let size:CGFloat = large ? 52 : 44
                Button(action:action) {
                    Image(systemName:symbol)
                        .font(large ? .title3.weight(.medium) : .body.weight(.medium))
                        .foregroundStyle(primary ? Color(uiColor:.systemBackground) : Color.primary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width:size,height:size)
                        .background { if primary { Circle().fill(Color.primary) } else { Circle().fill(.regularMaterial) } }
                        .contentShape(Circle())
                }.buttonStyle(PocketPress())
            }
        }
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(id)
        .accessibilityShowsLargeContentViewer()
    }

    private var searchControls:some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            HStack(spacing:PocketSpacing.small) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search Chats",text:$search).focused($searchFocused).submitLabel(.search)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !search.isEmpty {
                    Button("Clear",systemImage:"xmark.circle.fill") { search = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal,PocketSpacing.control).frame(minHeight:40)
            .background(PocketFill.inset,in:Capsule())
            Picker("Search In",selection:$book.browseAllFolders) {
                Text(verbatim:folderName).tag(false)
                Text("All Folders").tag(true)
            }.pickerStyle(.segmented)
        }
        .padding(.horizontal,PocketSpacing.section)
        .transition(reduceMotion ? .opacity : .move(edge:.top).combined(with:.opacity))
    }

    private func toggleSearch() {
        withAnimation(.pocketLayout(reduceMotion)) { searching.toggle() }
        if searching { searchFocused = true } else { searchFocused = false; search = "" }
    }

    private func endSearch() {
        searchFocused = false
        searching = false
        search = ""
    }

    /// Settings and New Chat float over the end of the list, which fades out beneath them.
    private var drawerButtons:some View {
        HStack(alignment:.bottom) {
            drawerCircle("gearshape",label:"Settings",id:"settings-sidebar",large:true) { taps += 1; settings() }
            Spacer(minLength:PocketSpacing.small)
            drawerCircle("square.and.pencil",label:"New Chat",id:drawer ? "new-chat-toolbar" : "new-chat-sidebar",
                         large:true,primary:true,action:newChat)
                .disabled(!book.canOpenNewChat)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal,DrawerMetrics.buttonInset).padding(.top,PocketSpacing.small).padding(.bottom,PocketSpacing.tight)
        .modifier(DrawerBarFade(edge:.bottom))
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

    // MARK: Shared

    @ViewBuilder private var sessionList:some View {
        if drawer { drawerList }
        else { sidebarList.drawerBar(edge:.bottom) { drawerButtons } }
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
            .haptic(.impact(weight:.medium,intensity:1),trigger:taps)
            .haptic(.impact(weight:.heavy,intensity:0.9),trigger:book.pinnedSessions)
        .onChange(of:book.sessions,initial:true) { _,_ in regroup() }
        .onChange(of:book.pinnedSessions) { _,_ in regroup() }
        .onChange(of:searching) { if !searching && book.browseAllFolders { book.browseAllFolders = false } }
        .sheet(item:$reading) { item in SessionReader(session:item,file:book.sessionFile(item.id),stopTask:book.busy ? { book.stop() } : nil) }
        .confirmationDialog("Delete this chat?",isPresented:Binding(get:{removing != nil},set:{if !$0 { removing = nil }}),titleVisibility:.visible,presenting:removing) { item in
            Button("Delete Chat",role:.destructive) { book.removeSession(item) }
        } message: { item in Text("“\(item.name)” and its draft will be deleted from this device.") }
        .navigationTitle(Text(showsDestinations ? "PocketPi" : "Chats"))
        .toolbarTitleDisplayMode(showsDestinations ? .inline : .large)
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
        }.contentShape(Rectangle())
    }

    @ViewBuilder private func rowMenu(_ session:SavedSession,pinned:Bool) -> some View {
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
}

/// The drawer's measured layout on a 402-point iPhone: the title clears the screen's rounded corner, row text sits
/// 26 points in, rows are 52 points apart at the default text size, and the floating buttons sit 28 points in.
private enum DrawerMetrics {
    static let titleInset:CGFloat = 30
    /// From the drawer's edges to a row's highlight.
    static let rowInset:CGFloat = PocketSpacing.control
    /// From the highlight to the row's text.
    static let rowPadding:CGFloat = 14
    /// Above and below a one-line row: a 22-point body line plus 30 makes 52.
    static let rowVertical:CGFloat = 15
    static let buttonInset:CGFloat = 28
}

/// Pinned and Recents: small grey titles aligned with the rows' text.
private struct DrawerSectionTitle:ViewModifier {
    let first:Bool
    func body(content:Content) -> some View {
        content.font(.footnote.weight(.semibold)).foregroundStyle(Color.secondary)
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,DrawerMetrics.rowInset + DrawerMetrics.rowPadding)
            .padding(.top,first ? PocketSpacing.page + PocketSpacing.small : PocketSpacing.page + PocketSpacing.page)
            .padding(.bottom,PocketSpacing.section)
    }
}

/// No row background except a soft rounded highlight on the open chat, and while a row is pressed.
private struct DrawerRowStyle:ButtonStyle {
    let selected:Bool
    func makeBody(configuration:Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous)
        let strength:Double = selected ? 1 : (configuration.isPressed ? 0.7 : 0)
        return configuration.label
            .frame(maxWidth:.infinity,alignment:.leading)
            .background { shape.fill(PocketFill.selected).opacity(strength) }
            .contentShape(shape)
            .hoverEffect(.highlight)
    }
}

/// Before iOS 26, the list fades under the header and the floating buttons; iOS 26 bars draw the system's soft edge.
private struct DrawerBarFade:ViewModifier {
    let edge:VerticalEdge
    func body(content:Content) -> some View {
        if #available(iOS 26,*) { content } else { faded(content) }
    }
    @ViewBuilder private func faded(_ content:Content) -> some View {
        let solid = PocketBackground.color
        if edge == .top {
            // Solid behind the title, then a short fade the rows scroll into.
            content.background {
                VStack(spacing:0) {
                    solid
                    LinearGradient(colors:[solid,solid.opacity(0)],startPoint:.top,endPoint:.bottom).frame(height:PocketSpacing.page)
                }
                .padding(.bottom,-PocketSpacing.page)
                .ignoresSafeArea(edges:.top)
                .allowsHitTesting(false)
            }
        } else {
            // The buttons float: rows stay faintly visible between them and fade out toward the bottom.
            content.background {
                LinearGradient(colors:[solid.opacity(0),solid.opacity(0.9),solid],startPoint:.top,endPoint:.bottom)
                    .padding(.top,-PocketSpacing.page)
                    .ignoresSafeArea(edges:.bottom)
                    .allowsHitTesting(false)
            }
        }
    }
}

private extension View {
    /// A bar the list scrolls under: iOS 26 gives it the system's soft scroll edge.
    @ViewBuilder func drawerBar<Bar:View>(edge:VerticalEdge,@ViewBuilder bar:() -> Bar) -> some View {
        if #available(iOS 26,*) { safeAreaBar(edge:edge,spacing:0) { bar() } }
        else { safeAreaInset(edge:edge,spacing:0) { bar() } }
    }
}
