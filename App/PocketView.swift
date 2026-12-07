import SwiftUI
import CoreSpotlight
import QuickLook
import UniformTypeIdentifiers
import PhotosUI
import VisionKit
import GameController

struct PocketView: View {
    @Environment(Notebook.self) var book
    var body: some View {
        ConversationView(book:book)
        .task { book.start() }
        .task {
            while !Task.isCancelled {
                if !book.busy, book.packageOperation == nil, book.canConfigure || book.ready {
                    await WorkstationBackups.shared.backup()
                }
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
    }
}

private struct PiMark: View {
    var body: some View {
        Canvas { context, size in
            let u = min(size.width,size.height)/4
            func block(_ color:Color,_ columns:[(Int,Int)]) {
                var path = Path()
                for (x,y) in columns { path.addRect(CGRect(x:CGFloat(x)*u,y:CGFloat(y)*u,width:u,height:u)) }
                context.fill(path,with:.color(color))
            }
            block(Color(red:0.94,green:0.56,blue:0.53),[(0,0),(1,0),(2,0),(2,1)])
            block(Color(red:0.30,green:0.60,blue:0.75),[(0,1),(0,2),(1,2),(0,3)])
            block(Color(red:0.95,green:0.75,blue:0.35),[(3,2),(3,3)])
        }.accessibilityHidden(true)
    }
}

enum Destination: String, CaseIterable {
    case chat = "Chat", browser = "Browser", terminal = "Terminal", folders = "Folders", canvas = "Canvas"
    var title:LocalizedStringResource {
        switch self { case .chat:"Chat"; case .browser:"Browser"; case .terminal:"Terminal"; case .folders:"Folders"; case .canvas:"Canvas" }
    }

    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .browser: return "globe"
        case .terminal: return "terminal"
        case .folders: return "folder"
        case .canvas: return "rectangle.on.rectangle"
        }
    }
}

@MainActor @Observable private final class ComposerCompletion {
    var caret = NSRange(location:0,length:0)
    var files:[String] = []
}

private struct ConversationView: View {
    private struct PhotoRequest:Identifiable {
        let id:UUID
        enum Source { case library, camera, scanner }
        let source: Source
    }
    @Bindable var book:Notebook
    @StateObject private var terminals = WindowTerminals()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase
    @State private var unreadReply = false
    @Environment(\.verticalSizeClass) private var heightClass
    @SceneStorage("destination") private var destination = Destination.chat
    @State private var visibility: NavigationSplitViewVisibility = .all
    @ScaledMetric(relativeTo:.body) private var readingWidth: CGFloat = 680
    private let drafts:DraftStore
    init(book:Notebook) {
        self.book = book
        self.drafts = book.drafts
    }
    @State private var modelPresentation:ComposerPresentation?
    @State private var modelDetent = PresentationDetent.large
    @State private var showModelSheet = false
    @State private var photoModels = false
    @State private var showChatInfo = false
    @State private var finding = false
    @State private var transcriptQuery = ""
    @State private var matchIndex = 0
    @State private var windowCount = 120
    @State private var previewFile:URL?
    @SceneStorage("chatReadingPositions") private var storedPositions = Data()
    @State private var readingKey:String?
    @State private var savedChatRow = -1
    private var chatKey:String? { book.sessionPath.map { (book.currentFolder?.uuidString ?? "workspace") + "|" + $0 } }
    private func saveReadingPosition() {
        guard let readingKey else { return }
        var positions = (try? JSONDecoder().decode([String:Int].self,from:storedPositions)) ?? [:]
        if followsTail { positions.removeValue(forKey:readingKey) }
        else if savedChatRow >= 0 { positions[readingKey] = savedChatRow }
        if let data = try? JSONEncoder().encode(positions), data != storedPositions { storedPositions = data }
    }
    private func restoreReadingPosition(_ proxy:ScrollViewProxy) {
        let next = chatKey
        if readingKey != next {
            saveReadingPosition()
            readingKey = next
            let positions = (try? JSONDecoder().decode([String:Int].self,from:storedPositions)) ?? [:]
            savedChatRow = next.flatMap { positions[$0] } ?? -1
            followsTail = savedChatRow < 0
        }
        let row = min(savedChatRow,book.lines.count-1)
        windowCount = max(120,book.lines.count - (row >= 0 && !followsTail ? row : book.lines.count))
        let restoreRow = !followsTail && row >= 0
        DispatchQueue.main.async {
            guard chatKey == next,destination == .chat else { return }
            proxy.scrollTo(restoreRow ? "message." + String(row) : "bottom",anchor:restoreRow ? .top : .bottom)
        }
    }
    @State private var trackedChatRow:String?
    @State private var renameChat = false
    @State private var proposedTitle = ""
    @State private var deleteChat = false
    @SceneStorage("sidebarVisibility") private var sidebarVisibility = "automatic"
    @State private var inboundFolder:PickedDocument?
    @State private var externalReader:SavedSession?
    @State private var receivingShares = false
    @State private var showSettings = false
    @State private var showPackages = false
    @State private var followsTail = true
    @State private var distantTail = false
    @State private var disclosures = DisclosureMemory()
    @State private var expandedActivities = Set<Int>()
    @AppStorage("duringTurn") private var duringTurn = "steer"
    @State private var column: NavigationSplitViewColumn = .detail
    @SceneStorage("chatOpen") private var compactChatOpen = true
    @Namespace private var messageRotor
    @State private var commandPresentation:ComposerPresentation?
    @State private var focusAfterPicker:UUID?
    @State private var searchPanel = false
    @State private var searchSetup = false
    @State private var searchSettingsDirty = false
    @State private var webSearchEnabled = AgentControls.load().webSearch
    @State private var photoRequest:PhotoRequest?
    @State private var showFile = false
    @State private var fileDestination:UUID?
    @State private var imports = AttachmentImports()
    @State private var encoding: UUID?
    @State private var reviewingChanges: FileChangeSet?
    @State private var attachmentIssue: [UUID: String] = [:]
    @ScaledMetric(relativeTo: .body) private var controlSize: CGFloat = 36
    @State private var writing = false
    @State private var completion = ComposerCompletion()
    @State private var composerFocus = ComposerFocus()
    @State private var retryReplacement:PendingPrompt?
    private var preparingPhoto:Bool { imports.items.contains { $0.composer == book.composerID && $0.error == nil } || encoding == book.composerID }
    private var draft:String {
        get { drafts[book.composerID].text }
        nonmutating set { drafts[book.composerID].text = newValue }
    }
    private var attachments: [DraftAttachment] { drafts[book.composerID].attachments }
    private var draftBinding: Binding<String> { Binding(get: { draft }, set: { draft = $0 }) }
    private func previewURL(_ item: DraftAttachment) -> URL? {
        guard let path = item.path else { return item.photoURL }
        if path.hasPrefix("/workspace/") { return book.rpc.workspace.documents.appendingPathComponent(String(path.dropFirst(11))) }
        for folder in book.folders where path.hasPrefix(folder.point + "/") {
            return folder.resolvedURL?.appendingPathComponent(String(path.dropFirst(folder.point.count + 1)))
        }
        return nil
    }
    private var usesSplitNavigation:Bool { UIDevice.current.userInterfaceIdiom == .pad && widthClass == .regular }
    private var activeFolder: String { book.folders.first(where: { $0.id == book.currentFolder })?.name ?? "PocketPi" }
    private var usePopover: Bool { usesSplitNavigation && !typeSize.isAccessibilitySize }
    private var pickerStyle:ComposerPresentation { usePopover ? .popover : .sheet }
    private var pickerWidth: CGFloat { 392 }
    private var blockingReason: String? {
        if book.changingSession { return "Opening chat…" }
        if book.history.error != nil { return "Load the chat to send a message" }
        if preparingPhoto { return "Preparing attachments…" }
        if !book.ready { return book.status }
        if book.selectingModel { return "Switching models…" }
        if book.model == nil { return "Choose a model" }
        if book.stopping { return "Stopping…" }
        if attachments.contains(where: \.isPhoto) && book.model?.acceptsImages != true { return "Choose a model that supports photos" }
        if imports.items.contains(where: { $0.composer == book.composerID && $0.error != nil }) { return "Remove the failed attachment to send" }
        return nil
    }
    private var hasContent: Bool { !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !attachments.isEmpty }
    private var canSend: Bool { blockingReason == nil && destination == .chat && hasContent }
    private func sendDraft(mode: String? = nil) {
        guard canSend, let model = book.model else { return }
        let origin = book.composerID
        var message = drafts[origin]
        message.text = composerFocus.committedText(fallback: draft)
        let snapshot = message
        let original = drafts[origin]
        encoding = origin
        Task {
            defer { if encoding == origin { encoding = nil } }
            do {
                let photos = try await Task.detached(priority: .userInitiated) {
                    try ComposerInputs.images(for: snapshot.attachments, model: model)
                }.value
                guard book.composerID == origin, book.model?.id == model.id, drafts[origin] == original,
                      book.submit(snapshot, photos: photos, mode: mode) else { return }
                followsTail = true
                attachmentIssue[origin] = nil
                for item in snapshot.attachments { item.keepSentFile() }
                drafts[origin] = SavedDraft()
            } catch { attachmentIssue[origin] = error.localizedDescription }
        }
    }
    private func editAgain(_ prompt:PendingPrompt) {
        let old = drafts[book.composerID]
        for item in old.attachments where !prompt.draft.attachments.contains(item) { drafts.remove(item, from: book.composerID) }
        drafts[book.composerID] = prompt.draft
        book.pending.removeAll { $0.id == prompt.id }
        writing = true
    }
    private var surface:Color { Color(uiColor:.secondarySystemBackground) }
    private var controlSurface:Color { PocketFill.inset }
    private var inkAccent:Color { .accentColor }
    var body: some View {
        sheets
        .background(RuntimePresenter(book:book,dialog:book.dialog,issue:book.currentIssue,chatVisible:destination == .chat && (usesSplitNavigation || compactChatOpen)).frame(width:0,height:0))
        .confirmationDialog("Replace your current draft?",isPresented:Binding(get:{retryReplacement != nil},set:{ if !$0 { retryReplacement = nil } }),titleVisibility:.visible,presenting:retryReplacement) { prompt in
            Button("Replace Draft",role:.destructive) { editAgain(prompt) }
            Button("Keep Editing",role:.cancel) {}
        } message: { _ in Text("The failed message will replace the text and attachments in the composer.") }

    }
    private var sheets: some View {
        navigationWithState
        .sheet(item:$reviewingChanges) { report in NavigationStack { TurnChangesView(report:report,folders:book.folders).toolbar { SheetClose { reviewingChanges = nil } } } }
        .sheet(isPresented:$showModelSheet,onDismiss:{ photoModels = false; restoreFocus() }) { ModelsView(book:book,photosOnly:photoModels).presentationDetents([.large]) }
        .sheet(isPresented:$showChatInfo) { ConversationInfo(book:book) }
        .sheet(isPresented:$showSettings) { PiSettingsView(book:book) }
        .sheet(isPresented:$searchSetup) { NavigationStack { SearchSettingsView(hasUnsavedChanges:$searchSettingsDirty).toolbar { if !searchSettingsDirty { SheetClose { searchSetup = false } } } } }
        .sheet(isPresented:$showPackages) { NavigationStack { PackageGallery(book:book,close:{ showPackages = false }) } }
        .sheet(item:$photoRequest, onDismiss: restoreFocus) { request in
            let receive: ([NSItemProvider]) -> Void = { providers in
                photoRequest = nil
                add(providers, to: request.id)
            }
            switch request.source {
            case .library: PhotoPicker(picked: receive).ignoresSafeArea()
            case .camera: CameraInput(picked: receive).ignoresSafeArea()
            case .scanner: DocumentScanner(picked: receive) { error in attachmentIssue[request.id] = error.localizedDescription; photoRequest = nil }.ignoresSafeArea()
            }
        }
        .workspacePicker(isPresented:$showFile,kind:.attachment,root:book.folders.first { $0.id == book.currentFolder }?.resolvedURL ?? book.rpc.workspace.documents, onDismiss: restoreFocus) { document in
            guard let origin = fileDestination else { return }
            imports.add(document, composer: origin, folders: book.folders, drafts: drafts)
        }
    }
    private func add(_ providers: [NSItemProvider], to origin: UUID) {
        for provider in providers { imports.add(provider, composer: origin, folders: book.folders, drafts: drafts) }
    }
    private func receiveFile(_ document:PickedDocument) {
        if (try? document.url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true { inboundFolder = document }
        else {
            destination = .chat; compactChatOpen = true; column = .detail
            imports.add(document,composer:book.composerID,folders:book.folders,drafts:drafts)
        }
    }
    private func receiveShares() {
        guard !receivingShares,book.workspaceReady else { return }
        receivingShares = true
        let composer = book.composerID, folders = book.folders
        Task {
            defer { receivingShares = false }
            guard let inbox = try? ShareInbox.directory() else { return }
            do {
                let dirs = try FileManager.default.contentsOfDirectory(at:inbox,includingPropertiesForKeys:[.creationDateKey],options:.skipsHiddenFiles).sorted {
                    ((try? $0.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? .distantPast) < ((try? $1.resourceValues(forKeys:[.creationDateKey]).creationDate) ?? .distantPast)
                }
                for dir in dirs where UUID(uuidString:dir.lastPathComponent) != nil {
                    let (text,items) = try await Task.detached(priority:.userInitiated) {
                        let manifest = try JSONDecoder().decode(ShareInbox.self,from:Data(contentsOf:dir.appendingPathComponent("manifest.json")))
                        var added = [DraftAttachment]()
                        do {
                            for path in manifest.files {
                                let file = dir.appendingPathComponent(path)
                                guard Folders.workspacePath(file,root:dir) == path else { throw CocoaError(.fileReadInvalidFileName) }
                                added.append(try ComposerInputs.prepare(PickedDocument(file),folders:folders,id:UUID()))
                            }
                        } catch { added.forEach { $0.discard() }; throw error }
                        return (manifest.text.joined(separator:"\n"),added)
                    }.value
                    var draft = drafts[composer]
                    if !draft.receivedShares.contains(dir.lastPathComponent) {
                        if !text.isEmpty { draft.text += (draft.text.isEmpty ? "" : "\n") + text }
                        draft.attachments += items; draft.receivedShares.insert(dir.lastPathComponent)
                        drafts[composer] = draft
                    } else { items.forEach { $0.discard() } }
                    try drafts.persist(composer)
                    try FileManager.default.removeItem(at:dir)
                    destination = .chat; compactChatOpen = true; column = .detail
                }
            } catch { book.noticeText = "Couldn’t finish importing the shared items. " + error.localizedDescription }
        }
    }
    private func handleSystemAction() {
        guard let first = AppRoutes.shared.pending.first else { return }
        destination = .chat; compactChatOpen = true; column = .detail
        switch first {
        case .newChat:
            guard book.canStartSession else { return }
            _ = AppRoutes.shared.take(); newChat()
        case let .ask(message):
            guard book.canStartSession || book.runtimeFailure != nil || book.canConfigure && book.configuredProviders.isEmpty else { return }
            _ = AppRoutes.shared.take()
            if !book.submit(message) { draft += (draft.isEmpty ? "" : "\n") + message; writing = true }
        case let .conversation(id):
            guard book.workspaceReady else { return }
            _ = AppRoutes.shared.take()
            guard let file = book.sessionFile(id) else { book.noticeText = "This chat is no longer on this device."; return }
            let row = book.sessions.first { $0.id == id } ?? SavedSession(id:id,name:file.deletingPathExtension().lastPathComponent,date:Date(),cwd:"")
            let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
            if row.cwd == cwd && book.canStartSession { book.openSession(row) } else { externalReader = row }
        }
    }
    private func rememberFocus() { focusAfterPicker = writing ? book.composerID : nil }
    private func restoreFocus() {
        if focusAfterPicker == book.composerID && destination == .chat { writing = true }
        focusAfterPicker = nil
    }
    private func pickImage(_ source: PhotoRequest.Source) {
        rememberFocus()
        photoRequest = PhotoRequest(id: book.composerID, source: source)
    }
    private var chatNavigation:some View {
        navigation
        .alert("Rename Chat…",isPresented:$renameChat) {
            TextField("Chat title",text:$proposedTitle)
            Button("Save") { if let row = book.sessions.first(where:{ $0.id == book.sessionPath }) { book.renameSession(row,to:proposedTitle) } }.keyboardShortcut(.defaultAction)
            Button("Cancel",role:.cancel) {}
        }
        .confirmationDialog("Delete this chat?",isPresented:$deleteChat,titleVisibility:.visible) {
            Button("Delete",role:.destructive) { if let row = book.sessions.first(where:{ $0.id == book.sessionPath }) { book.removeSession(row) } }
        }
    }
    private var sceneActions:SceneActions {
        let start:(() -> Void)? = book.canStartSession ? { newChat() } : nil
        let stop:(() -> Void)? = book.busy ? { book.stop() } : nil
        return SceneActions(newChat:start,settings:{ showSettings = true },focus:{
            destination = .chat
            compactChatOpen = true
            column = .detail
            writing = true
        },stop:stop,tab:{ (tab:Destination) in destination = tab; column = .detail })
    }

    private func openSceneURL(_ url:URL) {
        if url.isFileURL { receiveFile(PickedDocument(url,inPlace:true)) }
        else if url.scheme == "pocketpi" && url.host == "chat" {
            destination = .chat
            compactChatOpen = true
            column = .detail
        }
    }

    private func openSpotlightChat(_ activity:NSUserActivity) {
        guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
        AppRoutes.shared.append(.conversation(id))
    }

    private var routedNavigation:some View {
        chatNavigation
            .focusedSceneValue(\.pocketActions,sceneActions)
            .onOpenURL(perform:openSceneURL)
            .onContinueUserActivity(CSSearchableItemActionType,perform:openSpotlightChat)
    }

    private var queuedNavigation:some View {
        let pending:Int = AppRoutes.shared.pendingCount
        return routedNavigation
            .onChange(of:pending,initial:true) { handleSystemAction() }
            .onChange(of:book.workspaceReady) { if book.workspaceReady { handleSystemAction(); receiveShares() } }
            .onChange(of:book.canConfigure) { handleSystemAction() }
            .onChange(of:book.canStartSession) { if book.canStartSession { handleSystemAction() } }
    }

    private func readExternalChat(_ chat:SavedSession) -> some View {
        let stop:(() -> Void)? = book.busy ? { book.stop() } : nil
        return SessionReader(session:chat,file:book.sessionFile(chat.id),stopTask:stop)
    }

    private func addIncomingFolder(_ document:PickedDocument) {
        book.rpc.editFolders { folders in
            try withExtendedLifetime(document) { try folders.add(document.url) }
        }
        destination = .folders
    }

    private var documentNavigation:some View {
        let presented = Binding<Bool>(get:{ inboundFolder != nil },set:{ if !$0 { inboundFolder = nil } })
        return queuedNavigation
            .sheet(item:$externalReader,content:readExternalChat)
            .confirmationDialog("Connect this folder to Pi?",isPresented:presented,titleVisibility:.visible,presenting:inboundFolder) { (document:PickedDocument) in
                Button("Connect " + document.url.lastPathComponent) { addIncomingFolder(document) }
                Button("Cancel",role:.cancel) {}
            }
    }
    private var sceneNavigation:some View {
        documentNavigation
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in drafts.releaseCachedDrafts() }
        .onChange(of:scenePhase) { book.background.sceneChanged(scenePhase)
            if scenePhase != .active { drafts.flush(); saveReadingPosition(); book.browser.saveInteraction(); book.personalBrowser.saveInteraction() } else { book.rpc.retryFolders(); receiveShares() } }
        .onReceive(NotificationCenter.default.publisher(for:.webSearchChanged)) { _ in
            webSearchEnabled = AgentControls.load().webSearch
            book.searchServiceChanged()
        }
        .onChange(of:destination) { if destination != .chat { writing = false } else { unreadReply = false } }
    }
    private var chatFocusNavigation:some View {
        sceneNavigation
            .onChange(of:book.busy) { (was:Bool,busy:Bool) in
                if was && !busy && destination != .chat { unreadReply = true }
            }
            .onChange(of:book.composerID) { writing = destination == .chat && (usesSplitNavigation || GCKeyboard.coalesced != nil || book.creatingSession) }
            .onChange(of:book.creatingSession) { (was:Bool,creating:Bool) in
                if was && !creating && destination == .chat { writing = true }
            }
            .onAppear { if destination == .chat && (usesSplitNavigation || GCKeyboard.coalesced != nil) { writing = true } }
    }

    private func restoreSidebar() {
        switch sidebarVisibility {
        case "detail": visibility = .detailOnly
        case "all": visibility = .all
        default: visibility = .automatic
        }
    }

    private var navigationWithState:some View {
        let folderIDs:[UUID] = book.folders.map(\.id)
        return chatFocusNavigation
            .onAppear(perform:restoreSidebar)
            .onChange(of:visibility) { sidebarVisibility = visibility == .detailOnly ? "detail" : visibility == .all ? "all" : "automatic" }
            .onChange(of:book.transcriptIdentity) { matchIndex = 0; expandedActivities.removeAll(); disclosures.reset() }
            .onChange(of:folderIDs) { terminals.keepFolders(Set(folderIDs)) }
    }
    private var navigation: some View {
        Group {
            if usesSplitNavigation {
                NavigationSplitView(columnVisibility:$visibility,preferredCompactColumn:$column) {
                    sidebar.navigationSplitViewColumnWidth(min:238,ideal:typeSize.isAccessibilitySize ? 350 : 292,max:typeSize.isAccessibilitySize ? 440 : 356)
                } detail: {
                    ZStack {
                        if destination == .chat { conversation }
                        if destination == .browser { browserScreen }
                        if destination == .terminal { terminal }
                        if destination == .canvas { canvas }
                        if destination == .folders { FolderView(book:book,terminals:terminals) }
                    }.navigationTitle(destination == .chat ? (book.activeTitle.isEmpty ? activeFolder : book.activeTitle) : String(localized:destination.title))
                     .navigationBarTitleDisplayMode(.inline)
                     .toolbar { if destination == .chat { chatActions } }
                }.navigationSplitViewStyle(.balanced)
            } else {
                TabView(selection:$destination) {
                    NavigationStack {
                        sidebar.navigationDestination(isPresented:$compactChatOpen) {
                            conversation.navigationTitle(book.activeTitle.isEmpty ? activeFolder : book.activeTitle).navigationBarTitleDisplayMode(.inline)
                                .toolbar { chatActions }
                        }
                    }
                        .tabItem { Label("Chat",systemImage:Destination.chat.symbol) }.tag(Destination.chat).badge(unreadReply ? 1 : 0)
                    NavigationStack { browserScreen }
                        .tabItem { Label("Browser",systemImage:Destination.browser.symbol) }.tag(Destination.browser)
                    NavigationStack { terminal.navigationTitle("Terminal").navigationBarTitleDisplayMode(.inline) }
                        .tabItem { Label("Terminal",systemImage:Destination.terminal.symbol) }.tag(Destination.terminal)
                    NavigationStack { FolderView(book:book,terminals:terminals) }
                        .tabItem { Label("Folders",systemImage:Destination.folders.symbol) }.tag(Destination.folders)
                    NavigationStack { canvas }
                        .tabItem { Label("Canvas",systemImage:Destination.canvas.symbol) }.tag(Destination.canvas)
                }
            }
        }
    }
    private var canvas: some View {
        LiveCanvas(book:book,visible:destination == .canvas) {
            destination = .chat; compactChatOpen = true; column = .detail
        }
    }
    private var browserScreen: some View {
        BrowserView(browser:book.selectedBrowser,profile:$book.browserProfile,backToChat:{
            destination = .chat; compactChatOpen = true; column = .detail
        }).id(book.browserProfile)
    }
    private var terminal: some View {
        TerminalScreen(session:terminals.session(in:book.currentFolder,rpc:book.rpc,background:book.background),visible:destination == .terminal,
                       workspaceReady:book.workspaceReady,folderName:activeFolder,startupStatus:book.status,failure:book.runtimeFailure,retry:book.retryRuntime,openLink:{ url in
            do { try book.openSource(url); destination = .browser } catch { book.problem = error.localizedDescription }
        })
            .id(book.currentFolder)
    }
    private var initialModelDetent:PresentationDetent {
        .large
    }
    private var sidebar: some View {
        SessionSidebar(book:book,destination:Binding(get:{ destination },set:{ destination = $0; column = .detail }),open:{ session in
            destination = .chat
            column = .detail
            compactChatOpen = true
            if !session.id.isEmpty && session.id != (book.openingSession?.id ?? book.sessionPath) {
                writing = false
                book.openSession(session)
            }
        },newChat:newChat,settings:{ showSettings = true },showsDestinations:usesSplitNavigation)
    }
    @ViewBuilder private var chatContents:some View {
        if let folder = book.unavailableFolder {
            ContentUnavailableView {
                Label(folder.name,systemImage:"folder.badge.questionmark")
            } description: { Text(folder.accessIssue ?? "Connecting folder…") } actions: {
                Button("Open Folders") { destination = .folders }
                Button("Try Again") { book.rpc.retryFolders() }.disabled(folder.connecting)
                Button("Use PocketPi Instead") { book.rpc.editFolders { try $0.select(nil) } }
            }
        } else if book.creatingSession && book.lines.isEmpty {
            DelayedProgress("Starting chat…")
        } else if let session = book.openingSession,book.lines.isEmpty {
            VStack(spacing:PocketSpacing.control) {
                ProgressView()
                Text(session.name).font(.headline).multilineTextAlignment(.center).adaptiveLines(2)
                Text("Opening chat…").font(.subheadline).foregroundStyle(.secondary)
            }.padding().accessibilityElement(children:.combine)
        } else if let error = book.history.error {
            ContentUnavailableView {
                Label("Chat unavailable",systemImage:"text.bubble")
            } description: { Text(error) } actions: {
                if book.history.isRetrying { DelayedProgress("Loading history…") }
                else { Button("Try Again") { book.retryHistory() }.disabled(!book.ready) }
            }
        } else if book.ready && book.history.awaitingStartup && book.lines.isEmpty && book.pending.isEmpty {
            DelayedProgress("Loading chat…")
        } else if book.lines.isEmpty && !book.stream.hasText && book.pending.isEmpty && !book.busy {
            emptyChat
        } else {
            chatTranscript
        }
    }
    private var emptyChat:some View {
        GeometryReader { geometry in ScrollView { VStack(spacing:PocketSpacing.section) {
            PiMark().frame(width:48,height:48)
            if book.ready && (book.model != nil || !book.configuredProviders.isEmpty) {
                Text("What would you like to build?").accessibilityAddTraits(.isHeader).font(.system(.title,design:.serif).weight(.semibold)).multilineTextAlignment(.center)
                if draft.isEmpty {
                    Button("Explore This Folder") { draft = "Explain the structure of this project."; writing = true }.buttonStyle(.bordered)
                }
            } else if book.configuredProviders.isEmpty && book.runtimeFailure == nil {
                Text("Welcome to PocketPi").accessibilityAddTraits(.isHeader).font(.system(.title,design:.serif).weight(.semibold))
                Text("Run Pi on this device. Connect a model provider, then ask a question or open a folder to work on code.")
                    .font(.body).foregroundStyle(.secondary)
                Button("Connect a Provider") { showModelSheet = true }.buttonStyle(.borderedProminent)
                if !book.workspaceReady { DelayedProgress(verbatim:book.status).controlSize(.small) }
            } else if book.runtimeFailure == nil {
                DelayedProgress(verbatim:book.status).font(.body)
            }
        }.multilineTextAlignment(.center).padding().frame(maxWidth:420)
         .frame(maxWidth:.infinity,minHeight:geometry.size.height,alignment:.center)
         .contentShape(Rectangle()).onTapGesture { writing = false }
        }.scrollBounceBehavior(.always).scrollDismissesKeyboard(.immediately) }
    }
    private var chatTranscript:some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in scrollTimeline(viewport,proxy) }
        }.id(book.transcriptIdentity)
    }
    private func messageList(_ viewport:GeometryProxy,_ proxy:ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:PocketSpacing.small) {
                if book.lines.count > windowCount { Button("Load Earlier Messages") { windowCount += 120 }.frame(minHeight:44) }
                ObservedPanel { transcriptRows }
                Color.clear.frame(height:1).id("bottom")
                    .onAppear { if #unavailable(iOS 18.0), destination == .chat { followsTail = true } }
                    .onDisappear { if #unavailable(iOS 18.0), destination == .chat { followsTail = false } }
            }.animation(.pocketLayout(reduceMotion),value:book.lines.count).animation(.pocketLayout(reduceMotion),value:book.busy)
             .scrollTargetLayout().frame(minHeight:max(0,viewport.size.height-20),alignment:.top).frame(maxWidth:min(readingWidth,800)).padding(.horizontal,12).padding(.top,20).frame(maxWidth:.infinity)
        }.scrollPosition(id:$trackedChatRow,anchor:.top)
         .onChange(of:trackedChatRow) { _,value in
             if readingKey == chatKey,destination == .chat,let value,value.hasPrefix("message."),let row = Int(value.dropFirst(8)) { savedChatRow = row }
         }
         .onAppear { restoreReadingPosition(proxy) }
         .onChange(of:chatKey) { restoreReadingPosition(proxy) }
         .onDisappear { saveReadingPosition() }
         .simultaneousGesture(TapGesture().onEnded { writing = false }).accessibilityIdentifier("chat-transcript").chatScroll(followsTail:$followsTail,distant:$distantTail).scrollDismissesKeyboard(.immediately)
    }
    private func searchableTimeline(_ viewport:GeometryProxy,_ proxy:ScrollViewProxy) -> some View {
        messageList(viewport,proxy)
        .safeAreaInset(edge:.top) {
            if finding {
                HStack {
                    TextField("Find in Chat",text:$transcriptQuery).submitLabel(.search).onSubmit { moveMatch(1) }
                    Text(matches.isEmpty ? "0" : "\(matchIndex+1)/\(matches.count)").font(.caption.monospacedDigit())
                    Button("Previous Match",systemImage:"chevron.up") { moveMatch(-1) }
                    Button("Next Match",systemImage:"chevron.down") { moveMatch(1) }
                    Button("Done") { finding = false; transcriptQuery = "" }
                }.labelStyle(.iconOnly).padding(8).background(.bar)
            }
        }
        .onChange(of:transcriptQuery) { _,_ in matchIndex = 0; revealMatch(proxy) }
        .onChange(of:matchIndex) { _,_ in revealMatch(proxy) }
    }
    private func scrollTimeline(_ viewport:GeometryProxy,_ proxy:ScrollViewProxy) -> some View {
        searchableTimeline(viewport,proxy)
        .onChange(of:book.lines.last?.steps.count) {
            if #unavailable(iOS 18.0), destination == .chat && followsTail { proxy.scrollTo("bottom",anchor:.bottom) }
        }
        .onChange(of:book.stream.hasText) {
            if destination == .chat && followsTail { proxy.scrollTo("bottom",anchor:.bottom) }
        }
        .onChange(of:book.lines.count + book.pending.count) {
            guard destination == .chat, followsTail else { return }
            withAnimation(reduceMotion ? nil : .pocketLayout(false)) { proxy.scrollTo("bottom",anchor:.bottom) }
        }
        .onChange(of:destination) { if destination == .chat && followsTail { proxy.scrollTo("bottom",anchor:.bottom) } }
        .onChange(of:writing) { if followsTail { proxy.scrollTo("bottom",anchor:.bottom) } }
        .onChange(of:book.busy) { wasBusy,busy in
            if wasBusy && !busy && followsTail && destination == .chat {
                proxy.scrollTo("bottom",anchor:.bottom)
            }
        }
        .overlay(alignment:.bottom) {
            if distantTail || (!followsTail && ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 18) {
                Button {
                    followsTail = true
                    withAnimation(reduceMotion ? nil : .pocketLayout(false)) { proxy.scrollTo("bottom",anchor:.bottom) }
                } label: {
                    Image(systemName:"arrow.down").font(.body.weight(.semibold)).pocketIconTarget()
                        .background(.regularMaterial,in:Circle())
                }.buttonStyle(.plain).accessibilityLabel("Jump to latest message").padding(.bottom,4)
            }
        }
    }
    @ViewBuilder private var chatNotices:some View {
        if !book.networkAvailable { Label("Offline · Network models will need a connection.",systemImage:"wifi.slash").font(.footnote).foregroundStyle(.secondary) }
        if !book.ready && book.workspaceReady && !book.lines.isEmpty && book.runtimeFailure == nil { DelayedProgress(verbatim:book.status).controlSize(.small) }
        if book.packageOperation != nil { PackageProgress(book:book).padding(.horizontal) }
        if let request = book.dialog,request.isFileApproval {
            VStack(alignment:.leading,spacing:PocketSpacing.small) {
                Label(request.title,systemImage:"hand.raised").font(.headline)
                ScrollView { Text(verbatim:request.message).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:100)
                HStack {
                    Button("Deny") { book.reply(request,["confirmed":false]) }.buttonStyle(.bordered)
                    Button("Allow") { book.reply(request,["confirmed":true]) }.buttonStyle(.borderedProminent)
                }
            }.padding().frame(maxWidth:.infinity,alignment:.leading).background(.bar)
        }
        if let notice = book.noticeText {
            NoticeLayout {
                if book.noticeIsError { IssueLabel(notice) } else { Text(notice) }
                Spacer()
                Button("Dismiss",systemImage:"xmark") { book.noticeText = nil }.labelStyle(.iconOnly).frame(minWidth:44,minHeight:44)
            }.font(.callout).padding(.horizontal).background(.bar)
        }
        if let failure = book.runtimeFailure {
            VStack(alignment:.leading,spacing:PocketSpacing.small) {
                IssueLabel(failure.message)
                NoticeLayout {
                    if failure.canRetry { Button("Restart Pi",action:book.retryRuntime) }
                    if failure.canRetry && book.retriedRuntime { Button("Start a New Chat",action:book.recoverInNewChat) }
                    ShareLink(item:book.rpc.workspace.support.appendingPathComponent("Runtime diagnostics.txt")) { Label("Diagnostics",systemImage:"square.and.arrow.up") }
                }.buttonStyle(.bordered)
            }.font(.callout).padding(.horizontal).padding(.vertical,8).frame(maxWidth:.infinity,alignment:.leading).background(.bar)
        }
    }
    private var chatCanvas:some View {
        ZStack { chatContents }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color(uiColor:.systemBackground))
        .safeAreaInset(edge:.top) { chatNotices }
        .animation(.pocketLayout(reduceMotion),value:book.runtimeFailure != nil)
        .animation(.pocketLayout(reduceMotion),value:book.noticeText != nil)
        .animation(.pocketLayout(reduceMotion),value:book.creatingSession)
        .animation(.pocketLayout(reduceMotion),value:book.ready)
        .animation(.pocketLayout(reduceMotion),value:book.lines.isEmpty)
    }
    private var conversation:some View {
        chatCanvas
            .onDrop(of: [UTType.image.identifier, UTType.fileURL.identifier], isTargeted: nil) { providers in
                add(providers, to: book.composerID); return !providers.isEmpty
            }
            .quickLookPreview($previewFile)
            .chatComposerBar { ObservedPanel { composer } }
            .accessibilityAction(.magicTap) { if book.busy { book.stop() } else { writing = true } }
            .accessibilityRotor("Messages") {
                ForEach(book.lines.suffix(windowCount)) { line in
                    AccessibilityRotorEntry(line.rotorLabel,line.id,in:messageRotor)
                }
            }
            .toolbar(usesSplitNavigation ? .hidden : .automatic, for:.tabBar)
    }
    @ViewBuilder private var transcriptRows:some View {
        let lines = book.lines
        let streaming = book.stream.hasText
        let active = book.busy ? Line.activityIndex(in:lines,after:book.workStart) : nil
        ForEach(visibleRows(lines)) { row in
            switch row.content {
            case .pending(let prompt):
                pendingRow(prompt).padding(.vertical,5)
            case .message(let index):
            let line = lines[index]
            TranscriptLine(line:line,working:index == active,expanded:activityExpansion(line.id),onSelection:{ followsTail = false },continueReply:{ book.submit("Continue") },
                           branch:line.kind == .user && book.canStartSession && line.entryID != nil ? { book.branch(from:line) } : nil,
                           regenerate:regeneration(for:index),openFile:{ path in
                               let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
                               if let url = WorkspacePath.url(path,folders:book.folders,cwd:cwd) { previewFile = url }
                               else { book.noticeText = "Reconnect the file’s folder to preview it." }
                           },memory:disclosures) { url in
                do { try book.openSource(url); destination = .browser }
                catch { book.problem = error.localizedDescription }
            }.transition(reduceMotion ? .opacity : .opacity.combined(with:.offset(y:4))).accessibilityRotorEntry(id:line.id,in:messageRotor)
             .padding(.vertical,line.kind == .activity ? 0 : 5).id("message." + String(index))
             .background(finding && !transcriptQuery.isEmpty && matches.indices.contains(matchIndex) && matches[matchIndex] == index ? Color.accentColor.opacity(0.14) : Color.clear)
        }
        }
        if let report = book.fileChanges.first, !book.busy {
            Button { reviewingChanges = report } label: { Label("\(report.files.count) files changed",systemImage:"doc.badge.clock") }
        }
        if streaming {
            StreamingRow(stream:book.stream,onSelection:{ followsTail = false }) { url in
                do { try book.openSource(url); destination = .browser } catch { book.problem = error.localizedDescription }
            }
        }
        if !book.liveThinking.isEmpty { DisclosureGroup("Reasoning",isExpanded:disclosures.binding("live-reasoning")) { Text(verbatim:book.liveThinking).textSelection(.enabled) } }
        if let status = book.turnStatus { Label(status,systemImage:"clock.arrow.circlepath").font(.footnote) }
        if book.busy && !streaming && active == nil && (lines.count <= book.workStart || lines.last?.reply == nil) {
            ToolActivity(steps:[],working:true,expanded:activityExpansion(lines.count + book.pending.count),openLink:{ _ in })
        }
    }
    private func pendingRow(_ prompt:PendingPrompt) -> some View {
            VStack(alignment:.trailing,spacing:PocketSpacing.tight) {
                UserBubble(text:prompt.draft.text,photos:prompt.photos,files:prompt.draft.attachments.filter { !$0.isPhoto }.map(\.name))
                if let error = prompt.error {
                    IssueLabel(error).font(.caption)
                    if let detail = prompt.detail {
                        ErrorDetails(detail:detail)
                    }
                    NoticeLayout {
                    Button("Try Again") { if book.submit(prompt.draft,photos:prompt.photos,mode:prompt.queue) { book.pending.removeAll { $0.id == prompt.id } } }.disabled(!book.ready)
                    Button("Delete",role:.destructive) { book.pending.removeAll { $0.id == prompt.id } }
                    Button("Edit and Retry") {
                        if !hasContent { editAgain(prompt) } else { retryReplacement = prompt }
                    } }.buttonStyle(.bordered)
                } else { DelayedCaption(prompt.queue == "steer" ? "Adding to the current task…" : prompt.queue == "followUp" ? "Queued for the next task" : "Sending to Pi…").font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth:.infinity,alignment:.trailing)
    }
    private struct ChatRow:Identifiable {
        enum Content { case message(Int), pending(PendingPrompt) }
        let id:String
        let content:Content
    }
    private func visibleRows(_ lines:[Line]) -> [ChatRow] {
        let start = max(0,lines.count - windowCount)
        let waiting = Dictionary(grouping:book.pending,by:{ max(start,min(lines.count,$0.position)) })
        var rows:[ChatRow] = []
        for i in start...lines.count {
            for prompt in waiting[i] ?? [] { rows.append(ChatRow(id:prompt.id,content:.pending(prompt))) }
            if i < lines.count { rows.append(ChatRow(id:lines[i].deliveryID ?? "history." + String(i),content:.message(i))) }
        }
        return rows
    }
    private var matches:[Int] {
        guard finding && !transcriptQuery.isEmpty else { return [] }
        return book.lines.indices.filter { i in
            let row = book.lines[i]
            return row.text.localizedStandardContains(transcriptQuery) || row.steps.contains { $0.summary.localizedStandardContains(transcriptQuery) || $0.result?.localizedStandardContains(transcriptQuery) == true }
        }
    }
    private func moveMatch(_ delta:Int) {
        guard !matches.isEmpty else { return }
        matchIndex = (matchIndex + delta + matches.count) % matches.count
    }
    private func revealMatch(_ proxy:ScrollViewProxy) {
        guard matches.indices.contains(matchIndex) else { return }
        let match = matches[matchIndex]; windowCount = max(windowCount,book.lines.count-match)
        followsTail = false
        DispatchQueue.main.async { proxy.scrollTo("message." + String(match),anchor:.center) }
    }
    private func regeneration(for index:Int) -> (() -> Void)? {
        guard book.canStartSession,book.lines[index].reply != nil || book.lines[index].kind == .failure,
              let last = book.lines[..<index].last(where:{ $0.kind == .user }),last.entryID != nil else { return nil }
        return { book.branch(from:last,regenerate:true) }
    }
    private func newChat() {
        guard book.canStartSession else { return }
        book.newSession()
        destination = .chat; column = .detail
        compactChatOpen = true; writing = true
    }
    private func activityExpansion(_ id:Int) -> Binding<Bool> {
        Binding(get:{ expandedActivities.contains(id) },set:{ open in
            if open { expandedActivities.insert(id) } else { expandedActivities.remove(id) }
        })
    }
    @ToolbarContentBuilder private var chatActions:some ToolbarContent {
        if !usesSplitNavigation || visibility == .detailOnly {
            ToolbarItem(placement:.topBarTrailing) {
            Button("New Chat",systemImage:"square.and.pencil") { newChat() }
                .disabled(!book.canStartSession)
                .accessibilityIdentifier("new-chat-toolbar")
            }
            if #available(iOS 26,*) { ToolbarSpacer(.fixed,placement:.topBarTrailing) }
        }
        ToolbarItem(placement:.topBarTrailing) { actions.disabled(book.changingSession) }
    }
    private var actions: some View {
        Menu {
            Button("Find in Chat",systemImage:"magnifyingglass") { finding = true }.keyboardShortcut("f").disabled(book.lines.isEmpty)
            if let session = book.sessions.first(where:{ $0.id == book.sessionPath }) {
                Button("Rename Chat…",systemImage:"pencil") { proposedTitle = session.name; renameChat = true }
                Button("Duplicate Chat",systemImage:"plus.square.on.square") { book.send("clone") }.disabled(!book.canStartSession)
                if let url = book.sessionFile(session.id) { ShareLink(item:url) { Label("Export Chat",systemImage:"square.and.arrow.up") } }
                Button("Delete Chat",systemImage:"trash",role:.destructive) { deleteChat = true }.disabled(!book.canStartSession)
            }
            Button("Change Working Folder",systemImage:"folder") { destination = .folders }
            Button("Models",systemImage:"cpu") { showModelSheet = true }
            Button("Chat Info",systemImage:"info.circle") { book.send("get_session_stats"); showChatInfo = true }.disabled(!book.ready)
            Button("Packages",systemImage:"shippingbox") { showPackages = true }
                .accessibilityIdentifier("package-gallery")
            if !usesSplitNavigation || visibility == .detailOnly { Button("Settings",systemImage:"gearshape") { showSettings = true } }
        } label: {
            if #available(iOS 26,*) { Image(systemName:"ellipsis") } else { Image(systemName:"ellipsis.circle") }
        }.accessibilityLabel("Chat actions")
    }
    private var completionToken: (range: NSRange, value: String)? {
        let ns = draft as NSString
        let end = min(completion.caret.location, ns.length)
        guard end > 0, completion.caret.length == 0 else { return nil }
        let before = ns.substring(to:end) as NSString
        let separator = before.rangeOfCharacter(from:.whitespacesAndNewlines,options:.backwards)
        let start = separator.location == NSNotFound ? 0 : NSMaxRange(separator)
        let token = before.substring(from:start)
        guard (start == 0 && token.hasPrefix("/")) || token.hasPrefix("@") else { return nil }
        return (NSRange(location:start,length:end - start),token)
    }
    private var suggestions: [String] {
        guard let token = completionToken?.value, writing else { return [] }
        if token.hasPrefix("/") {
            return Array(book.commands.map { "/" + $0.name }.filter { $0.lowercased().hasPrefix(token.lowercased()) }.prefix(5))
        }
        return completion.files
    }
    private func acceptSuggestion() -> Bool {
        guard let first = suggestions.first else { return false }
        insertSuggestion(first)
        return true
    }
    private func insertSuggestion(_ value: String) {
        guard let token = completionToken else { return }
        composerFocus.insert(value + " ", fallback: draftBinding, replacing: token.range)
    }
    private func updateFileSuggestions() async {
        completion.files = []
        guard let token = completionToken?.value, token.hasPrefix("@"), writing else { return }
        let query = String(token.dropFirst())
        let root = book.folders.first { $0.id == book.currentFolder }?.resolvedURL ?? book.rpc.workspace.documents
        let parent = (query as NSString).deletingLastPathComponent
        let directory = root.appendingPathComponent(parent).standardizedFileURL
        let prefix = query.hasSuffix("/") ? "" : (query as NSString).lastPathComponent
        let results = await Task.detached(priority:.utility) { () -> [String] in
            guard Folders.workspacePath(directory,root:root) != nil,
                  let entries = try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) else { return [] }
            return entries.map(\.lastPathComponent).filter { $0.localizedStandardContains(prefix) || prefix.isEmpty }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(5)
                .map { "@" + (parent.isEmpty ? "" : parent + "/") + $0 }
        }.value
        if !Task.isCancelled, completionToken?.value == token { completion.files = results }
    }
    private var sendGlyph: some View {
        Image(systemName: book.busy ? (duringTurn == "followUp" ? "text.append" : "arrow.turn.up.right") : "arrow.up")
            .font(.body.weight(.bold)).foregroundStyle(canSend ? Color(uiColor:.systemBackground) : .secondary)
            .frame(width:controlSize,height:controlSize).background(canSend ? inkAccent : controlSurface,in:Circle())
            .contentTransition(.symbolEffect(.replace)).frame(minWidth:44,minHeight:44)
    }
    @ViewBuilder private var attachmentStrip: some View {
        let pending = imports.items.filter { $0.composer == book.composerID }
        if !attachments.isEmpty || !pending.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(attachments) { item in
                        DraftAttachmentChip(item:item,preview:previewURL(item)) { drafts.remove(item,from:book.composerID) }
                    }
                    ForEach(pending) { item in
                        HStack {
                            if let error = item.error { IssueLabel(error).font(.caption) }
                            else { DelayedProgress(verbatim:item.name,inline:true) }
                            Button { imports.remove(item.id) } label: { Image(systemName:"xmark").pocketIconTarget() }
                                .accessibilityLabel("Remove " + item.name)
                        }
                    }
                }
            }.scrollIndicators(.hidden).transition(reduceMotion ? .opacity : .scale(scale:0.9).combined(with:.opacity))
        }
    }
    private var modelChipLabel:some View {
        HStack(spacing:PocketSpacing.small) {
            Text(book.displayedModel?.name ?? (book.unavailableModel == nil ? book.modelName : "Choose a model")).adaptiveLines(1).font(.subheadline.weight(.semibold))
            modelContextIndicator
            if book.effort != "off" && book.effortLevels.count > 1 {
                Text(book.effort == "xhigh" ? "Extra high" : book.effort.capitalized).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            Image(systemName:"chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
        }.padding(.horizontal,PocketSpacing.control).padding(.vertical,PocketSpacing.small).background(controlSurface,in:Capsule())
         .foregroundStyle(.primary).frame(minHeight:44).contentShape(Rectangle())
    }
    @ViewBuilder private var modelContextIndicator:some View {
        if !book.ready { ProgressView().controlSize(.mini) }
        else if let context = book.sessionStats["contextUsage"] as? [String:Any], let percent = context["percent"] as? Double {
            let fraction = CGFloat(min(1,max(0,percent / 100)))
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.25),lineWidth:2)
                Circle().trim(from:0,to:fraction).stroke(Color.accentColor,lineWidth:2).rotationEffect(.degrees(-90))
            }.frame(width:12,height:12).accessibilityLabel("Context " + (percent / 100).formatted(.percent))
        }
    }
    private var modelDescription:String {
        guard let model = book.displayedModel else { return String(localized:"Choose a model") }
        var labels = [model.name,book.providers.name(model.provider)]
        if book.effort != "off" { labels.append(book.effort) }
        return labels.joined(separator:", ")
    }
    private var modelChip:some View {
        Button {
            rememberFocus()
            modelDetent = initialModelDetent
            modelPresentation = pickerStyle
        } label: { modelChipLabel }
        .buttonStyle(.plain).accessibilityIdentifier("Choose model").accessibilityLabel("Model")
        .accessibilityInputLabels([Text(book.displayedModel?.name ?? book.modelName),Text("Choose model")])
        .accessibilityValue(modelDescription)
        .composerPicker(presentation:$modelPresentation,preferred:pickerStyle,largeText:typeSize.isAccessibilitySize,width:pickerWidth,
                        height:460,detent:$modelDetent, onDismiss:{ modelDetent = initialModelDetent; restoreFocus() }) {
                ModelsView(book:book)
            }
    }
    private var composer: some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            if !suggestions.isEmpty {
                ScrollView(.horizontal) {
                    HStack { ForEach(suggestions, id: \.self) { value in Button(value) { insertSuggestion(value) }.frame(minHeight:44) } }
                }.scrollIndicators(.hidden)
            }
            ForEach(book.extensionStatus.keys.sorted(),id:\.self) { key in
                if let text = book.extensionStatus[key] { Text(verbatim:text).font(.caption).foregroundStyle(.secondary) }
            }
            ForEach(book.extensionWidgets.keys.sorted(),id:\.self) { key in
                DisclosureGroup(key) { Text(verbatim:(book.extensionWidgets[key] ?? []).joined(separator:"\n")).textSelection(.enabled) }
            }
            attachmentStrip
            if let issue = attachmentIssue[book.composerID] { IssueLabel(issue).font(.caption) }
            if let reason = blockingReason, hasContent {
                if attachments.contains(where: \.isPhoto) && book.model?.acceptsImages == false {
                    Button(reason) { rememberFocus(); photoModels = true; showModelSheet = true }.accessibilityIdentifier("photo-needs-model")
                } else { Text(reason).font(.caption).foregroundStyle(.secondary) }
            }
            let editorID = book.composerID
            ChatDraftField(text:Binding(get:{ drafts[editorID].text },set:{ drafts[editorID].text = $0 }),focused:$writing,
                           prompt:book.busy ? (duringTurn == "followUp" ? String(localized:"Send after this task") : String(localized:"Add to this task")) : String(localized:"Ask Pi"),input:composerFocus,canSend:canSend,maximumHeight:heightClass == .compact ? 96 : typeSize.isAccessibilitySize ? 160 : 192,receive:{ add($0, to: editorID) }, complete: acceptSuggestion, selectionChanged:{ if completion.caret != $0 { completion.caret = $0 } }, submit:{ sendDraft() })
                .id(editorID).padding(.horizontal,max(0,(44-controlSize)/2)).padding(.top,PocketSpacing.tight)
            if typeSize.isAccessibilitySize { modelChip.padding(.leading,max(0,(44-controlSize)/2)) }
            HStack(spacing:PocketSpacing.small) {
                Menu {
                    Button("Photo", systemImage: "photo") { pickImage(.library) }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("Take Photo", systemImage: "camera") { pickImage(.camera) }
                    }
                    if VNDocumentCameraViewController.isSupported {
                        Button("Scan Document", systemImage: "document.viewfinder") { pickImage(.scanner) }
                    }
                    Button("File",systemImage:"doc") { rememberFocus(); fileDestination = book.composerID; showFile=true }
                    if !webSearchEnabled && !SearchConfiguration.chosen { Button("Set Up Web Search",systemImage:"globe") { searchSetup = true } }
                    if webSearchEnabled { Button("Web Search",systemImage:"globe") { rememberFocus(); searchPanel = true; commandPresentation = pickerStyle } }
                    Button("Skills and Commands",systemImage:"text.badge.star") { rememberFocus(); searchPanel = false; commandPresentation = pickerStyle }
                } label: {
                    Image(systemName:"plus").font(.body.weight(.medium)).foregroundStyle(.primary)
                        .frame(width:controlSize,height:controlSize).background(controlSurface,in:Circle()).frame(minWidth:44,minHeight:44)
                }
                .accessibilityLabel("Add to Message").accessibilityInputLabels(["Add","Add to Message"])
                .composerPicker(presentation:$commandPresentation,preferred:pickerStyle,largeText:typeSize.isAccessibilitySize,width:pickerWidth,
                                height:searchPanel ? 490 : (book.commands.isEmpty ? 300 : 420),
                                onDismiss:restoreFocus) {
                    if searchPanel {
                        WebSearchPanel(open:{ link in
                            do { try book.openSource(link); commandPresentation = nil; destination = .browser }
                            catch { book.problem = error.localizedDescription }
                        },insert:{ link in composerFocus.insertLink(link,fallback:draftBinding) },popover:usePopover)
                    } else {
                        CommandsView(commands:book.commands, loaded:book.commandsLoaded, popover:usePopover) { command in
                            composerFocus.insert("/" + command.name + " ", fallback: draftBinding, prefix: true); commandPresentation = nil
                        }
                    }
                }
                if !typeSize.isAccessibilitySize { modelChip }
                Spacer()
                if book.busy {
                    Button { book.stop() } label: {
                        ZStack {
                            Circle().fill(Color.primary).frame(width:controlSize,height:controlSize)
                            if book.stopping { ProgressView().tint(Color(uiColor:.systemBackground)) }
                            else { Image(systemName:"stop.fill").font(.body.weight(.bold)).foregroundStyle(Color(uiColor:.systemBackground)) }
                        }.frame(minWidth:44,minHeight:44)
                    }.buttonStyle(PocketPress()).accessibilityLabel(book.stopping ? "Stopping…" : "Stop").disabled(book.stopping).keyboardShortcut(.cancelAction)
                }
                if !book.busy || hasContent {
                    if book.busy {
                        Menu {
                            Button("Add to This Task") { sendDraft(mode: "steer") }
                            Button("Send after This Task") { sendDraft(mode: "followUp") }
                        } label: { sendGlyph } primaryAction: { sendDraft() }
                        .accessibilityLabel(duringTurn == "followUp" ? "Send after This Task" : "Add to This Task")
                        .disabled(!canSend)
                    } else {
                        Button { sendDraft() } label: { sendGlyph }
                            .buttonStyle(PocketPress()).accessibilityLabel("Send message")
                            .accessibilityHint(blockingReason ?? "Send to Pi")
                            .keyboardShortcut(.return,modifiers:.command).disabled(!canSend)
                    }
                }
            }
        }.padding(.horizontal,PocketSpacing.control).padding(.vertical,PocketSpacing.small)
        .pocketSurface(background:surface)
        .overlay { RoundedRectangle(cornerRadius:PocketCorner.panel,style:.continuous)
                .strokeBorder(writing ? inkAccent.opacity(0.7) : Color.primary.opacity(contrast == .increased ? 0.48 : 0.16),lineWidth:writing ? 1.5 : 1)
                .allowsHitTesting(false).accessibilityHidden(true) }
        .task(id:completionToken?.value) { await updateFileSuggestions() }
        .sensoryFeedback(.impact, trigger: book.stopping) { _,new in new }
        .animation(.pocketLayout(reduceMotion),value:canSend)
        .animation(.pocketLayout(reduceMotion),value:writing)
        .animation(.pocketLayout(reduceMotion),value:preparingPhoto)
        .frame(maxWidth:min(readingWidth,800)).padding(.horizontal,12).padding(.bottom,8)
        .animation(.pocketLayout(reduceMotion),value:attachments.count)
        .animation(.pocketLayout(reduceMotion),value:book.busy)
    }
}

private extension View {
    @ViewBuilder func chatComposerBar<Bar:View>(@ViewBuilder bar:() -> Bar) -> some View {
        if #available(iOS 26,*) { safeAreaBar(edge:.bottom,spacing:0) { bar() } }
        else { safeAreaInset(edge:.bottom,spacing:0) { bar().background {
            VStack(spacing:0) {
                LinearGradient(colors:[.clear,Color(uiColor:.systemBackground)],startPoint:.top,endPoint:.bottom).frame(height:12)
                Color(uiColor:.systemBackground)
            }.padding(.top,-12).ignoresSafeArea(edges:.bottom)
        } } }
    }
    @ViewBuilder func chatScroll(followsTail:Binding<Bool>,distant:Binding<Bool>) -> some View {
        if #available(iOS 18.0, *) {
            defaultScrollAnchor(.bottom,for:.initialOffset)
                .defaultScrollAnchor(.top,for:.alignment)
                .defaultScrollAnchor(followsTail.wrappedValue ? .bottom : nil,for:.sizeChanges)
                .onScrollGeometryChange(for:Bool.self) { geometry in
                    geometry.contentSize.height - geometry.visibleRect.maxY > 80
                } action: { _,far in distant.wrappedValue = far }
                .onScrollPhaseChange { old,new,context in
                    if new == .interacting { followsTail.wrappedValue = false }
                    if new == .idle {
                        followsTail.wrappedValue = context.geometry.contentSize.height - context.geometry.visibleRect.maxY < 72
                    }
                }
        }
        else { defaultScrollAnchor(.bottom) }
    }
    func composerPicker<Panel:View>(presentation:Binding<ComposerPresentation?>,preferred:ComposerPresentation,largeText:Bool,width:CGFloat,height:CGFloat,detent:Binding<PresentationDetent>? = nil,
                                    onDismiss:@escaping () -> Void = {},@ViewBuilder panel:@escaping () -> Panel) -> some View {
        modifier(ComposerPicker(presentation:presentation,preferred:preferred,largeText:largeText,width:width,height:height,detent:detent,onDismiss:onDismiss,panel:panel))
    }
}

private enum ComposerPresentation:Equatable { case popover, sheet }

private struct ComposerPicker<Panel:View>:ViewModifier {
    @Binding var presentation:ComposerPresentation?
    let preferred:ComposerPresentation
    let largeText:Bool
    let width:CGFloat
    let height:CGFloat
    let detent:Binding<PresentationDetent>?
    let onDismiss:() -> Void
    let panel:() -> Panel
    @State private var sheetDetent:PresentationDetent = .medium

    func body(content:Content) -> some View {
        switch presentation ?? preferred {
        case .popover:
            content.popover(isPresented:visible(.popover),attachmentAnchor:.rect(.bounds)) {
                panel().frame(width:width,height:height).presentationCompactAdaptation(.popover).onDisappear(perform:onDismiss)
            }
        case .sheet:
            content.sheet(isPresented:visible(.sheet),onDismiss:{
                sheetDetent = .medium
                onDismiss()
            }) {
                panel()
                    .presentationDetents(largeText ? [.large] : [.medium,.large],selection:largeText ? .constant(.large) : (detent ?? $sheetDetent))
                    .presentationDragIndicator(.visible)
            }
        }
    }

    private func visible(_ style:ComposerPresentation) -> Binding<Bool> {
        Binding(get:{ presentation == style },set:{ visible in
            if !visible && presentation == style { presentation = nil }
        })
    }
}


private struct ConversationInfo:View {
    @Bindable var book:Notebook
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            List {
                if let model = book.model { LabeledContent("Model",value:model.name) }
                let stats = book.sessionStats
                if let tokens = stats["tokens"] as? [String:Int] {
                    LabeledContent("Input tokens",value:(tokens["input"] ?? 0).formatted())
                    LabeledContent("Output tokens",value:(tokens["output"] ?? 0).formatted())
                }
                if let cost = stats["cost"] as? Double { LabeledContent("Estimated cost",value:cost.formatted(.currency(code:"USD").precision(.fractionLength(2...6)))) }
                if let used = (stats["contextUsage"] as? [String:Any])?["percent"] as? Double { LabeledContent("Context used",value:(used/100).formatted(.percent)) }
                if !book.fileChanges.isEmpty {
                    Section("File history") {
                        ForEach(book.fileChanges) { report in
                            NavigationLink {
                                TurnChangesView(report:report,folders:book.folders)
                            } label: {
                                VStack(alignment:.leading) {
                                    Text("\(report.files.count) files changed")
                                    if let date = report.recordedAt {
                                        Text(date,format:.dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Button("Compact Now") { book.send("compact"); dismiss() }.disabled(!book.ready || book.busy || book.lines.isEmpty)
            }.navigationTitle("Chat Info").toolbar { ToolbarItem(placement:.confirmationAction) { SheetClose { dismiss() } } }
        }
    }
}
