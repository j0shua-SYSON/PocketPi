import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

struct PocketView: View {
    @EnvironmentObject var book: Notebook
    var body: some View {
        ConversationView(book:book)
        .task { book.start() }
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
    case chat = "Chat", browser = "Browser", terminal = "Terminal", folders = "Folders"

    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .browser: return "safari"
        case .terminal: return "terminal"
        case .folders: return "folder"
        }
    }
}

private struct ConversationView: View {
    private struct SavedDraft {
        var text = ""
        var photo:Data?
    }
    private struct PhotoRequest:Identifiable {
        let id:UUID
        let side:Int
        let bytes:Int
    }
    @ObservedObject var book: Notebook
    @StateObject private var terminals = WindowTerminals()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scenePhase
    @State private var windowSize = CGSize(width:768,height:900)
    @State private var destination = Destination.chat
    @State private var visibility: NavigationSplitViewVisibility = .all
    @ScaledMetric(relativeTo:.body) private var readingWidth: CGFloat = 680
    @State private var drafts:[UUID:SavedDraft] = [:]
    @State private var modelPresentation:ComposerPresentation?
    @State private var modelDetent = PresentationDetent.medium
    @State private var showSettings = false
    @State private var showPackages = false
    @State private var followsTail = true
    @State private var expandedActivities = Set<Int>()
    @AppStorage("duringTurn") private var duringTurn = "steer"
    @State private var column: NavigationSplitViewColumn = .detail
    @State private var compactChatOpen = true
    @State private var dialogText = ""
    @State private var commandPresentation:ComposerPresentation?
    @State private var focusAfterPicker:UUID?
    @State private var searchPanel = false
    @State private var photoRequest:PhotoRequest?
    @State private var showFile = false
    @State private var fileDestination:UUID?
    @State private var pendingPhotos:Set<UUID> = []
    @State private var writing = false
    private var preparingPhoto:Bool { pendingPhotos.contains(book.composerID) }
    private var draft:String {
        get { drafts[book.composerID]?.text ?? "" }
        nonmutating set { drafts[book.composerID,default:SavedDraft()].text = newValue }
    }
    private var photoData:Data? {
        get { drafts[book.composerID]?.photo }
        nonmutating set { drafts[book.composerID,default:SavedDraft()].photo = newValue }
    }
    private var usesSplitNavigation:Bool { UIDevice.current.userInterfaceIdiom == .pad || widthClass == .regular }
    private var activeFolder: String { book.folders.first(where: { $0.id == book.currentFolder })?.name ?? "PocketPi" }
    private var usePopover: Bool { widthClass == .regular && !typeSize.isAccessibilitySize }
    private var pickerStyle:ComposerPresentation { usePopover ? .popover : .sheet }
    private var pickerWidth: CGFloat { min(392,max(260,windowSize.width-48)) }
    private var shortRequest: Dialog? {
        book.dialog.flatMap { ["confirm","input"].contains($0.method) ? $0 : nil }
    }
    private var canSend:Bool {
        !book.changingSession && book.history.error == nil && !preparingPhoto && book.ready && book.model != nil
        && (!draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || photoData != nil)
        && (photoData == nil || book.model?.acceptsImages == true)
    }
    private var surface:Color {
        colorScheme == .dark ? Color(red:0.165,green:0.172,blue:0.183) : Color(uiColor:.systemBackground)
    }
    private var controlSurface:Color { Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.055) }
    private var inkAccent:Color { colorScheme == .dark ? Color(red:0.99,green:0.70,blue:0.61) : Color(red:0.50,green:0.20,blue:0.15) }
    var body: some View {
        sheets
        .sheet(item:Binding(get:{ shortRequest == nil ? book.dialog : nil },set:{ _ in })) { dialog in
            NavigationStack {
                Form {
                    if !dialog.message.isEmpty { Text(dialog.message) }
                    if dialog.method == "select" {
                        ForEach(dialog.options,id:\.self) { choice in Button(choice) { book.reply(dialog, ["value":choice]) } }
                    } else {
                        TextEditor(text:$dialogText).frame(minHeight:200).accessibilityLabel("Response")
                        Button("Submit") { book.reply(dialog, ["value":dialogText]); dialogText = "" }
                    }
                }.navigationTitle(dialog.title).navigationBarTitleDisplayMode(.inline)
                 .toolbar { Button("Cancel") { book.reply(dialog, ["cancelled":true]) } }
            }.presentationDetents(dialog.method == "editor" || typeSize.isAccessibilitySize ? [.large] : [.medium,.large])
             .interactiveDismissDisabled()
        }
        .onChange(of:book.dialog?.id) { dialogText = book.dialog?.prefill ?? "" }
        .alert(shortRequest?.title ?? "PocketPi",isPresented:Binding(get:{ shortRequest != nil || book.problem != nil },set:{ _ in })) {
            if let dialog = shortRequest {
                if dialog.method == "input" { TextField(dialog.placeholder,text:$dialogText) }
                Button("Cancel",role:.cancel) { book.reply(dialog,["cancelled":true]) }
                if dialog.method == "input" { Button("Submit") { book.reply(dialog,["value":dialogText]) } }
                else { Button("Confirm") { book.reply(dialog,["confirmed":true]) } }
            } else if let failure = book.runtimeFailure, failure.canRetry && book.problem == failure.message {
                Button("Retry Pi") { book.retryRuntime() }
                Button("Close",role:.cancel) { book.problem = nil }
            } else { Button("OK") { book.problem = nil } }
        } message: { Text(shortRequest?.message ?? book.problem ?? "") }
    }
    private var sheets: some View {
        navigationWithState
        .sheet(isPresented:$showSettings) { PiSettingsView(book:book) }
        .sheet(isPresented:$showPackages) { NavigationStack { PackageGallery(book:book,close:{ showPackages = false }) } }
        .sheet(item:$photoRequest) { request in
            PhotoPicker { provider in
                photoRequest = nil
                guard let provider else { return }
                pendingPhotos.insert(request.id)
                Task {
                    defer { pendingPhotos.remove(request.id) }
                    do {
                        let prepared = try await ComposerInputs.photo(provider,maxDimension:request.side,maxBytes:request.bytes)
                        drafts[request.id,default:SavedDraft()].photo = prepared
                    }
                    catch { if book.composerID == request.id { book.problem = error.localizedDescription } }
                }
            }.ignoresSafeArea()
        }
        .workspacePicker(isPresented:$showFile,kind:.attachment,root:book.rpc.workspace.documents) { document in
            guard let origin = fileDestination else { return }
            Task {
                do {
                    let path = try await Task.detached {
                        try withExtendedLifetime(document) { try ComposerInputs.importFile(document.url) }
                    }.value
                    let separator = (drafts[origin]?.text ?? "").isEmpty ? "" : "\n"
                    drafts[origin,default:SavedDraft()].text += separator + path
                } catch { if book.composerID == origin { book.problem = error.localizedDescription } }
            }
        }
    }
    private var navigationWithState: some View {
        navigation
        .background {
            GeometryReader { geometry in
                Color.clear.onChange(of:geometry.size,initial:true) { windowSize = geometry.size }
            }
        }
        .onChange(of:scenePhase) { if scenePhase == .active { book.background.resume() } }
        .onChange(of:modelPresentation) { if modelPresentation == nil { modelDetent = initialModelDetent } }
        .onChange(of:book.configuredProviders.count,initial:true) { if modelPresentation == nil { modelDetent = initialModelDetent } }
        .onChange(of:destination) { if destination != .chat { writing = false } }
        .onChange(of:book.composerID) { writing = false }
        .onChange(of:book.transcriptIdentity) { followsTail = true; expandedActivities.removeAll() }
        .onChange(of:book.folders.map(\.id)) { _,folders in terminals.keepFolders(Set(folders)) }
    }
    private var navigation: some View {
        Group {
            if usesSplitNavigation {
                NavigationSplitView(columnVisibility:$visibility,preferredCompactColumn:$column) {
                    sidebar.navigationSplitViewColumnWidth(min:238,ideal:min(320,max(262,windowSize.width * 0.235)),max:356)
                } detail: {
                    ZStack {
                        conversation.opacity(destination == .chat ? 1 : 0)
                            .accessibilityHidden(destination != .chat).allowsHitTesting(destination == .chat)
                        if destination == .browser { BrowserView(browser:book.browser) }
                        if destination == .terminal { terminal }
                        if destination == .folders { FolderView(book:book) }
                    }.navigationTitle(destination == .chat ? activeFolder : destination.rawValue)
                     .navigationBarTitleDisplayMode(.inline)
                     .toolbar { if destination == .chat { chatActions } }
                }.navigationSplitViewStyle(.balanced)
            } else {
                TabView(selection:$destination) {
                    NavigationStack {
                        sidebar.navigationDestination(isPresented:$compactChatOpen) {
                            conversation.navigationTitle(activeFolder).navigationBarTitleDisplayMode(.inline)
                                .toolbar { chatActions }
                        }
                    }
                        .tabItem { Label("Chat",systemImage:Destination.chat.symbol) }.tag(Destination.chat)
                    NavigationStack { BrowserView(browser:book.browser) }
                        .tabItem { Label("Browser",systemImage:Destination.browser.symbol) }.tag(Destination.browser)
                    NavigationStack { terminal.navigationTitle("Terminal").navigationBarTitleDisplayMode(.inline) }
                        .tabItem { Label("Terminal",systemImage:Destination.terminal.symbol) }.tag(Destination.terminal)
                    NavigationStack { FolderView(book:book) }
                        .tabItem { Label("Folders",systemImage:Destination.folders.symbol) }.tag(Destination.folders)
                }
            }
        }
    }
    private var terminal: some View {
        TerminalScreen(session:terminals.session(in:book.currentFolder,rpc:book.rpc),visible:destination == .terminal,
                       workspaceReady:book.workspaceReady,failure:book.runtimeFailure,retry:book.retryRuntime)
            .id(book.currentFolder)
    }
    private var initialModelDetent:PresentationDetent {
        book.configuredProviders.count >= 3 ? .large : .medium
    }
    private var sidebar: some View {
        SessionSidebar(book:book,destination:Binding(get:{ destination },set:{ destination = $0; column = .detail }),open:{ session in
            destination = .chat
            column = .detail
            compactChatOpen = true
            if session.id != (book.openingSession?.id ?? book.sessionPath) {
                writing = false
                book.openSession(session)
            }
        },newChat:newChat,settings:{ showSettings = true },showsDestinations:usesSplitNavigation)
    }
    private var conversation: some View {
        ZStack {
            if book.creatingSession {
                ProgressView("Starting conversation…")
            } else if let session = book.openingSession {
                VStack(spacing:12) {
                    ProgressView()
                    Text(session.name).font(.headline).multilineTextAlignment(.center).lineLimit(2)
                    Text("Opening conversation…").font(.subheadline).foregroundStyle(.secondary)
                }.padding().accessibilityElement(children:.combine)
            } else if let error = book.history.error {
                ContentUnavailableView {
                    Label("Conversation unavailable",systemImage:"text.bubble")
                } description: { Text(error) } actions: {
                    if book.history.isRetrying { ProgressView("Loading history…") }
                    else { Button("Retry loading history") { book.retryHistory() }.disabled(!book.ready) }
                }
            } else if book.ready && book.history.awaitingStartup && book.lines.isEmpty && book.pending.isEmpty {
                ProgressView("Loading conversation…")
            } else if book.lines.isEmpty && book.draftReply.isEmpty && book.pending.isEmpty && !book.busy {
                VStack(spacing:16) {
                    PiMark().frame(width:48,height:48)
                    Text(book.ready ? "What are we building?" : book.status)
                        .font(.system(.title,design:.serif).weight(.semibold)).multilineTextAlignment(.center)
                    if !book.ready && book.runtimeFailure == nil {
                        if book.canConfigure { Button("Connect a provider") { modelPresentation = pickerStyle }.buttonStyle(.bordered) }
                        else { ProgressView().controlSize(.small) }
                    }
                }.multilineTextAlignment(.center).padding().frame(maxWidth:420)
                 .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.center)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:8) {
                            transcriptRows
                            Color.clear.frame(height:1).id("bottom")
                                .onAppear { if #unavailable(iOS 18.0), destination == .chat { followsTail = true } }
                                .onDisappear { if #unavailable(iOS 18.0), destination == .chat { followsTail = false } }
                        }.frame(maxWidth:min(readingWidth,800)).padding(20).frame(maxWidth:.infinity)
                    }.accessibilityIdentifier("chat-transcript").chatScroll(followsTail:$followsTail).scrollDismissesKeyboard(.interactively)
                    .onChange(of:book.draftReply.utf8.count / 128) {
                        if destination == .chat && followsTail { proxy.scrollTo("bottom",anchor:.bottom) }
                    }
                    .onChange(of:book.lines.count + book.pending.count) {
                        guard destination == .chat, followsTail else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) { proxy.scrollTo("bottom",anchor:.bottom) }
                    }
                    .onChange(of:book.busy) { wasBusy,busy in
                        if wasBusy && !busy && followsTail && destination == .chat {
                            proxy.scrollTo("bottom",anchor:.bottom)
                        }
                    }
                    .overlay(alignment:.bottom) {
                        if !followsTail {
                            Button {
                                followsTail = true
                                withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) { proxy.scrollTo("bottom",anchor:.bottom) }
                            } label: {
                                Image(systemName:"arrow.down").font(.body.weight(.semibold)).frame(width:44,height:44)
                                    .background(.regularMaterial,in:Circle())
                            }.buttonStyle(.plain).accessibilityLabel("Jump to latest message").padding(.bottom,4)
                        }
                    }
                }.id(book.transcriptIdentity)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(colorScheme == .dark && contrast == .standard ? Color(white:0.10) : Color(uiColor:.systemBackground))
        .safeAreaInset(edge:.top) {
            if let failure = book.runtimeFailure {
                HStack {
                    Text(failure.canRetry ? "Pi stopped responding." : "Close and reopen PocketPi to restart Linux.")
                    Spacer()
                    if failure.canRetry { Button("Retry Pi") { book.retryRuntime() }.buttonStyle(.bordered) }
                }.font(.callout).padding(.horizontal).padding(.vertical,8).background(.bar)
            }
        }
        .safeAreaInset(edge:.bottom) { composer.disabled(book.changingSession) }
        .toolbar(writing || usesSplitNavigation ? .hidden : .visible, for:.tabBar)
    }
    @ViewBuilder private var transcriptRows:some View {
        let lines = book.lines
        let streaming = book.draftReply
        let active = book.busy ? Line.activityIndex(in:lines,after:book.workStart) : nil
        ForEach(0..<(lines.count + (streaming.isEmpty ? 0 : 1)),id:\.self) { index in
            let line = index < lines.count ? lines[index] : Line(id:index,kind:.assistant,text:streaming)
            TranscriptLine(line:line,working:index == active,expanded:activityExpansion(line.id),onSelection:{ followsTail = false }) { url in
                do { try book.browser.navigate(url.absoluteString); destination = .browser }
                catch { book.problem = error.localizedDescription }
            }.padding(.vertical,line.kind == .activity ? 0 : 5)
        }
        ForEach(book.pending) { prompt in
            VStack(alignment:.trailing,spacing:5) {
                UserBubble(text:prompt.text,photos:prompt.photo.map { [$0] } ?? [])
                if let error = prompt.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                    Button("Edit and retry") {
                        draft = prompt.text; photoData = prompt.photo
                        book.pending.removeAll { $0.id == prompt.id }; writing = true
                    }
                } else { Text("Sending to Pi…").font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth:.infinity,alignment:.trailing)
        }
        if book.busy && active == nil && (lines.count <= book.workStart || lines.last?.reply == nil) {
            ToolActivity(steps:[],working:true,expanded:activityExpansion(lines.count + book.pending.count),openLink:{ _ in })
        }
    }
    private func newChat() {
        guard book.canStartSession else { return }
        book.newSession()
        destination = .chat; column = .detail
        compactChatOpen = true; writing = false
    }
    private func activityExpansion(_ id:Int) -> Binding<Bool> {
        Binding(get:{ expandedActivities.contains(id) },set:{ open in
            if open { expandedActivities.insert(id) } else { expandedActivities.remove(id) }
        })
    }
    @ToolbarContentBuilder private var chatActions:some ToolbarContent {
        ToolbarItemGroup(placement:.topBarTrailing) {
            Button("New chat",systemImage:"square.and.pencil") { newChat() }
                .disabled(!book.canStartSession)
                .accessibilityIdentifier("new-chat-toolbar")
            actions.disabled(book.changingSession)
        }
    }
    private var actions: some View {
        Menu {
            Button("Models",systemImage:"cpu") { modelPresentation = pickerStyle }
            Button("Packages",systemImage:"shippingbox") { showPackages = true }
                .accessibilityIdentifier("package-gallery")
            Button("Settings",systemImage:"gearshape") { showSettings = true }
        } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("Conversation actions")
    }
    private var composer: some View {
        VStack(alignment:.leading,spacing:9) {
            if preparingPhoto { ProgressView("Preparing photo").controlSize(.small).font(.caption).padding(.horizontal,8) }
            if let photoData, let image = UIImage(data:photoData) {
                HStack(spacing:10) {
                    Image(uiImage:image).resizable().scaledToFill().frame(width:52,height:52).clipShape(RoundedRectangle(cornerRadius:9))
                    if book.model?.acceptsImages == false {
                        Button("Choose a model that supports photos") { modelPresentation = pickerStyle }
                            .font(.subheadline).accessibilityIdentifier("photo-needs-model")
                    } else { Text("Photo").font(.subheadline.weight(.medium)) }
                    Button("Remove photo",systemImage:"xmark") { self.photoData=nil }.labelStyle(.iconOnly)
                        .frame(width:44,height:44).accessibilityIdentifier("remove-photo")
                }.padding(4).background(controlSurface,in:RoundedRectangle(cornerRadius:13))
                    .transition(reduceMotion ? .identity : .opacity.combined(with:.move(edge:.bottom)))
            }
            let editorID = book.composerID
            ChatDraftField(text:Binding(get:{ drafts[editorID]?.text ?? "" },set:{ drafts[editorID,default:SavedDraft()].text = $0 }),focused:$writing,
                           prompt:book.busy ? (duringTurn == "followUp" ? "Queue a follow-up" : "Steer Pi") : "Ask Pi")
                .id(editorID).padding(.horizontal,7).padding(.top,5)
            HStack(spacing:7) {
                Menu {
                    Button("Photo",systemImage:"photo") {
                        guard let model = book.model else { return }
                        writing = false
                        photoRequest = PhotoRequest(id:book.composerID,side:model.photoSide,bytes:model.photoBytes)
                    }.disabled(book.model?.acceptsImages != true || preparingPhoto)
                    Button("File",systemImage:"doc") { fileDestination = book.composerID; showFile=true }
                    Button("Web search",systemImage:"magnifyingglass") { searchPanel = true; commandPresentation = pickerStyle }
                    Button("Skills and commands",systemImage:"command") { searchPanel = false; commandPresentation = pickerStyle }
                } label: {
                    Image(systemName:"plus").font(.system(size:19,weight:.medium)).foregroundStyle(.primary)
                        .frame(width:38,height:38).background(controlSurface,in:Circle()).frame(minWidth:44,minHeight:44)
                }
                .accessibilityLabel("Add to message")
                .composerPicker(presentation:$commandPresentation,preferred:pickerStyle,largeText:typeSize.isAccessibilitySize,width:pickerWidth,
                                height:min(searchPanel ? 490 : (book.commands.isEmpty ? 300 : 420),max(240,windowSize.height-80)),
                                onDismiss:{
                                    if focusAfterPicker == book.composerID { writing = true }
                                    focusAfterPicker = nil
                                }) {
                    if searchPanel {
                        WebSearchPanel { link in
                            draft += (draft.isEmpty ? "" : " ") + link.absoluteString
                            focusAfterPicker = book.composerID; commandPresentation = nil
                        }
                    } else {
                        CommandsView(commands:book.commands) { command in
                            draft = "/" + command.name + " "; focusAfterPicker = book.composerID; commandPresentation = nil
                        }
                    }
                }
                Button { modelPresentation = pickerStyle } label: {
                    HStack(spacing:7) {
                        Text(book.model?.name ?? (book.unavailableModel == nil ? "Models" : "Choose a model")).lineLimit(1).font(.subheadline.weight(.semibold))
                        if usePopover && book.effort != "off" && book.effortLevels.count > 1 {
                            Text(book.effort.capitalized).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        }
                        Image(systemName:"chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }.padding(.horizontal,13).padding(.vertical,8).background(controlSurface,in:Capsule())
                     .foregroundStyle(.primary).frame(minHeight:44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Choose model").accessibilityValue(book.model?.id ?? "")
                .composerPicker(presentation:$modelPresentation,preferred:pickerStyle,largeText:typeSize.isAccessibilitySize,width:pickerWidth,
                                height:min(460,max(240,windowSize.height-80)),detent:$modelDetent) {
                        ModelsView(book:book,onNavigate:{ modelDetent = .large })
                    }
                Spacer()
                if book.busy {
                    Button { book.send("abort") } label: {
                        Image(systemName:"stop.fill").font(.caption).frame(width:36,height:36)
                            .background(controlSurface,in:Circle()).frame(minWidth:44,minHeight:44)
                    }.buttonStyle(.plain).accessibilityLabel("Stop")
                }
                Button {
                    followsTail = true
                    book.submit(draft,photo:photoData); photoData=nil
                    draft = ""; writing = false
                } label: {
                    Image(systemName:"arrow.up").font(.system(size:19,weight:.bold))
                        .foregroundStyle(canSend ? Color(uiColor:.systemBackground) : .secondary)
                        .frame(width:39,height:39).background(canSend ? inkAccent : controlSurface,in:Circle())
                        .frame(minWidth:44,minHeight:44)
                }.buttonStyle(.plain)
                    .accessibilityLabel("Send message")
                    .keyboardShortcut(.return,modifiers:.command)
                    .disabled(!canSend)
            }
        }.padding(.horizontal,11).padding(.top,10).padding(.bottom,7)
        .background(surface,in:RoundedRectangle(cornerRadius:26,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:26,style:.continuous)
                .strokeBorder(writing ? inkAccent.opacity(0.7) : Color.primary.opacity(contrast == .increased ? 0.48 : 0.16),lineWidth:writing ? 1.5 : 1)
                .allowsHitTesting(false).accessibilityHidden(true) }
        .dismissKeyboardOnDownwardSwipe(while:writing) { writing = false }
        .shadow(color:.black.opacity(colorScheme == .dark ? 0.22 : 0.10),radius:12,y:4)
        .frame(maxWidth:min(readingWidth,800)).padding(.horizontal,12).padding(.bottom,8)
        .animation(reduceMotion ? nil : .spring(response:0.26,dampingFraction:0.9),value:photoData != nil)
        .animation(reduceMotion ? nil : .easeOut(duration:0.2),value:book.busy)
    }
}

private extension View {
    @ViewBuilder func chatScroll(followsTail:Binding<Bool>) -> some View {
        if #available(iOS 18.0, *) {
            defaultScrollAnchor(.bottom,for:.initialOffset)
                .onScrollPhaseChange { old,new,context in
                    if new == .interacting { followsTail.wrappedValue = false }
                    if new == .idle && (old == .decelerating || old == .interacting || old == .tracking) {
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
            content.popover(isPresented:visible(.popover),attachmentAnchor:.rect(.bounds),arrowEdge:.bottom) {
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
