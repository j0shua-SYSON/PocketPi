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
        .task { book.start(); NightShift.shared.attach(book); PocketServer.shared.attach(book) }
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
            // One ink in three strengths, so the mark matches the system in light and dark mode.
            block(Color.primary,[(0,0),(1,0),(2,0),(2,1)])
            block(Color.primary.opacity(0.55),[(0,1),(0,2),(1,2),(0,3)])
            block(Color.primary.opacity(0.3),[(3,2),(3,3)])
        }.accessibilityHidden(true)
    }
}

/// Keep focus in the hosting controller that owns the field, including the compact drawer.
struct WorkspaceFindBar: View {
    @Binding var query:String
    var prompt:LocalizedStringKey = "Find in Chat"
    let status:String?
    let canStep:Bool
    let step:(Int) -> Void
    let done:() -> Void
    @FocusState private var focused:Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var available:CGFloat = 0

    var body:some View {
        let compact = typeSize.isAccessibilitySize || (available > 0 && available < 430)
        let layout = compact ? AnyLayout(VStackLayout(spacing:0)) : AnyLayout(HStackLayout(spacing:PocketSpacing.tight))
        layout {
            HStack(spacing:6) {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(prompt,text:$query).focused($focused).submitLabel(.search)
                    .onSubmit { step(1); focused = true }
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !compact,let status { count(status) }
            }.padding(.horizontal,12).frame(minHeight:44).background(PocketFill.inset,in:Capsule())
            HStack(spacing:4) {
                if compact {
                    if let status { count(status) }
                    Spacer(minLength:0)
                }
                Button { step(-1) } label: { Image(systemName:"chevron.up").pocketIconTarget() }
                    .accessibilityLabel("Previous Match").disabled(!canStep)
                Button { step(1) } label: { Image(systemName:"chevron.down").pocketIconTarget() }
                    .accessibilityLabel("Next Match").disabled(!canStep)
                Button("Done",action:done).fontWeight(.semibold).frame(minHeight:44)
            }
        }
        .padding(.horizontal,12).padding(.vertical,2).background(.bar)
        .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { available = $0 }
        .onAppear { focused = true }
    }

    private func count(_ value:String) -> some View {
        Text(verbatim:value).font(.footnote.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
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
        enum Source { case library, camera, scanner, sketch }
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
    @SceneStorage("canvasPanel") private var showCanvasPanel = false
    @State private var chatWidth:CGFloat = 0
    @State private var canvasMounted = false
    @State private var returnAfterFolderChange = false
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
    @State private var showProviders = false
    @State private var finding = false
    @State private var transcriptQuery = ""
    @State private var matchIndex = 0
    @State private var matches:[TranscriptMatch] = []
    @State private var searchDisclosures = DisclosureMemory()
    @State private var windowCount = 120
    @State private var previewFile:URL?
    @SceneStorage("chatReadingPositions") private var storedPositions = Data()
    @State private var readingKey:String?
    /// Scroll tracking lives outside observation: the top row changes many times per fling, and storing it in
    /// @State re-rendered the whole chat screen on each change.
    @MainActor private final class RowTracker {
        var row:String?
        var saved = -1
        weak var scroll:UIScrollView?
        private var offset:CGFloat?
        private var width:CGFloat?
        var canResume:Bool { offset != nil && width == scroll?.bounds.width }
        func clearOffset() { offset = nil; width = nil }
        func remember() {
            guard let scroll, scroll.window != nil, scroll.bounds.width > 0 else { return }
            offset = scroll.contentOffset.y + scroll.adjustedContentInset.top
            width = scroll.bounds.width
        }
        func resume() {
            guard let y = offset, let width else { return }
            // Restore after the navigation bar and composer have supplied their insets.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.offset == y, let scroll = self.scroll,
                      scroll.window != nil, abs(scroll.bounds.width-width) < 1,
                      !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating else { return }
                let top = -scroll.adjustedContentInset.top
                let bottom = max(top,scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
                let target = min(bottom,max(top,top + y))
                if abs(scroll.contentOffset.y - target) > 0.5 {
                    scroll.setContentOffset(CGPoint(x:scroll.contentOffset.x,y:target),animated:false)
                }
            }
        }
    }
    private struct TranscriptMarker:UIViewRepresentable {
        let tracker:RowTracker
        final class Marker:UIView {
            weak var tracker:RowTracker?
            override func didMoveToWindow() {
                super.didMoveToWindow()
                guard window != nil else { return }
                var node = superview
                while let parent = node {
                    if let scroll = parent as? UIScrollView { tracker?.scroll = scroll; return }
                    node = parent.superview
                }
            }
        }
        func makeUIView(context:Context) -> Marker {
            let view = Marker()
            view.tracker = tracker
            view.isUserInteractionEnabled = false
            return view
        }
        func updateUIView(_ view:Marker,context:Context) {}
    }
    @State private var rowTracker = RowTracker()
    private var chatKey:String? { book.sessionPath.map { (book.currentFolder?.uuidString ?? "workspace") + "|" + $0 } }
    private func saveReadingPosition() {
        guard let readingKey else { return }
        var positions = (try? JSONDecoder().decode([String:Int].self,from:storedPositions)) ?? [:]
        if followsTail { positions.removeValue(forKey:readingKey) }
        else if rowTracker.saved >= 0 { positions[readingKey] = rowTracker.saved }
        if let data = try? JSONEncoder().encode(positions), data != storedPositions { storedPositions = data }
    }
    private func restoreReadingPosition(_ proxy:ScrollViewProxy) {
        let next = chatKey
        if readingKey == next, !followsTail, rowTracker.canResume {
            rowTracker.resume()
            return
        }
        if readingKey != next {
            saveReadingPosition()
            rowTracker.clearOffset()
            readingKey = next
            let positions = (try? JSONDecoder().decode([String:Int].self,from:storedPositions)) ?? [:]
            rowTracker.saved = next.flatMap { positions[$0] } ?? -1
            followsTail = rowTracker.saved < 0
        }
        let row = min(rowTracker.saved,book.lines.count-1)
        windowCount = max(120,book.lines.count - (row >= 0 && !followsTail ? row : book.lines.count))
        let restoreRow = !followsTail && row >= 0
        DispatchQueue.main.async {
            guard chatKey == next,destination == .chat else { return }
            proxy.scrollTo(restoreRow ? "message." + String(row) : "bottom",anchor:restoreRow ? .top : .bottom)
        }
    }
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
    @State private var folderPath = NavigationPath()
    @State private var instructionDrafts = InstructionDrafts()
    /// iPhone: whether the chat is showing rather than the chat list. Launch always starts on the chat.
    @State private var compactChatOpen = true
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
    @State private var encoding: Set<UUID> = []
    @State private var reviewingChanges: FileChangeSet?
    @State private var attachmentIssue: [UUID: String] = [:]
    @ScaledMetric(relativeTo: .body) private var controlSize: CGFloat = 36
    @State private var writing = false
    @State private var focusNextComposer = false
    @State private var showPalette = false
    @State private var showParallel = false
    @State private var showSnippets = false
    @State private var rewindTarget: Line?
    @State private var rewindFiles: Int?
    private enum ToolSheet: String, Identifiable { case sourceControl, secrets, usage, nightShift, pocketServer; var id: String { rawValue } }
    @State private var toolSheet: ToolSheet?
    // Haptic triggers: each change plays its feedback once.
    @State private var sentMessages = 0
    @State private var newChats = 0
    /// What the palette chose, run once it has closed so the action can present its own sheet.
    @State private var paletteAction:(() -> Void)?
    @State private var dictation = Dictation()
    @State private var dictationBase = ""
    @State private var lastDictatedDraft = ""
    @State private var dictationOwner:UUID?
    @State private var showExtensionDetails = false
    @State private var completion = ComposerCompletion()
    @State private var composerFocus = ComposerFocus()
    @State private var retryReplacement:PendingPrompt?
    /// The chat whose sketch is being attached for Attach and Build in Canvas.
    @State private var sketchToBuild:UUID?
    private var preparingPhoto:Bool { imports.items.contains { $0.composer == book.composerID && $0.error == nil } || encoding.contains(book.composerID) }
    private var draft:String {
        get { drafts[book.composerID].text }
        nonmutating set { drafts[book.composerID].text = newValue }
    }
    private var attachments: [DraftAttachment] { drafts[book.composerID].attachments }
    private var draftBinding: Binding<String> { Binding(get: { draft }, set: { draft = $0 }) }
    private func previewURL(_ item: DraftAttachment) -> URL? {
        guard let path = item.path else { return item.photoURL }
        return WorkspacePath.url(path,folders:book.folders)
    }
    // Keep one navigation hierarchy for the lifetime of the iPad window. Replacing
    // it with a TabView at compact widths discarded pushed views and web content.
    private var usesSplitNavigation:Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var showingCompactSidebar:Bool { usesSplitNavigation && widthClass == .compact && column == .sidebar }
    private var activeFolder: String { book.folders.first(where: { $0.id == book.currentFolder })?.name ?? "PocketPi" }
    private var usePopover: Bool { usesSplitNavigation && widthClass == .regular && !typeSize.isAccessibilitySize }
    private var pickerStyle:ComposerPresentation { usePopover ? .popover : .sheet }
    @State private var windowWidth:CGFloat = 0
    private var pickerWidth:CGFloat { WorkspaceLayout.pickerWidth(window:windowWidth > 0 ? windowWidth : 820) }
    private var blockingReason: String? {
        if book.changingSession || book.history.awaitingStartup { return "Opening chat…" }
        if book.history.error != nil { return "Load the chat to send a message" }
        if preparingPhoto { return "Preparing attachments…" }
        if book.configuredProviders.isEmpty && book.runtimeFailure == nil { return String(localized:"Connect a provider to start") }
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
        if dictation.isActive { endDictation() }
        let origin = book.composerID
        let original = drafts[origin]
        var message = original
        message.text = composerFocus.committedText(fallback: draft)
        let snapshot = message
        func finish() {
            sentMessages += 1
            followsTail = true
            attachmentIssue[origin] = nil
            for item in snapshot.attachments { item.keepSentFile() }
            // Keep anything typed while photos were being prepared; drop only what was sent.
            var current = drafts[origin]
            current.attachments.removeAll { snapshot.attachments.contains($0) }
            if current.text == snapshot.text || current.text == original.text { current.text = "" }
            drafts[origin] = current.text.isEmpty && current.attachments.isEmpty ? SavedDraft() : current
        }
        // Text and files go out immediately; only photos need encoding off the main thread.
        guard snapshot.attachments.contains(where:\.isPhoto) else {
            if book.submit(snapshot, photos: [], mode: mode) { finish() }
            return
        }
        guard encoding.insert(origin).inserted else { return }
        Task {
            defer { encoding.remove(origin) }
            do {
                let photos = try await Task.detached(priority: .userInitiated) {
                    try ComposerInputs.images(for: snapshot.attachments, model: model)
                }.value
                guard snapshot.attachments.allSatisfy({ drafts[origin].attachments.contains($0) }) else { return }
                guard book.composerID == origin, book.model?.id == model.id else {
                    attachmentIssue[origin] = String(localized:"The chat or model changed while the photos were being prepared. Send again.")
                    return
                }
                if book.submit(snapshot, photos: photos, mode: mode) { finish() }
                else { attachmentIssue[origin] = String(localized:"Pi can’t take a message right now. Try again in a moment.") }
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
    private var surface:Color { PocketBackground.raised }
    private var controlSurface:Color { PocketFill.inset }
    private var inkAccent:Color { .accentColor }
    var body: some View {
        sheets
        .background(RuntimePresenter(book:book,dialog:book.dialog,issue:book.currentIssue,chatVisible:destination == .chat && !showingCompactSidebar && (usesSplitNavigation || compactChatOpen)).frame(width:0,height:0))
        .confirmationDialog("Replace your current draft?",isPresented:Binding(get:{retryReplacement != nil},set:{ if !$0 { retryReplacement = nil } }),titleVisibility:.visible,presenting:retryReplacement) { prompt in
            Button("Replace Draft",role:.destructive) { editAgain(prompt) }
            Button("Keep Editing",role:.cancel) {}
        } message: { _ in Text("The failed message will replace the text and attachments in the composer.") }

    }
    private var sheets: some View {
        navigationWithState
        .sheet(item:$reviewingChanges) { report in NavigationStack { TurnChangesView(report:report,folders:book.folders).toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { reviewingChanges = nil } } } } }
        .sheet(isPresented:$showModelSheet,onDismiss:{ photoModels = false; restoreFocus() }) { ModelsView(book:book,photosOnly:photoModels || attachments.contains(where:\.isPhoto)).presentationDetents([.large]) }
        .sheet(isPresented:$showChatInfo) { ConversationInfo(book:book) }
        // First run goes straight to provider setup instead of through an empty Models sheet.
        .sheet(isPresented:$showProviders,onDismiss:{ book.applyProviderChanges(); restoreFocus() }) {
            ProviderManagement(book:book) { _ in showProviders = false }
        }
        .sheet(isPresented:$showSettings) { PiSettingsView(book:book) }
        .workspaceSheet(isPresented:$showParallel,onDismiss:restoreFocus) { ParallelView(book:book,prompt:draft) }
        .sheet(isPresented:$showSnippets,onDismiss:restoreFocus) { SnippetsView(draft:draft) { insertSnippet($0) } }
        .sheet(item:$toolSheet) { sheet in
            NavigationStack {
                Group {
                    switch sheet {
                    case .sourceControl: SourceControlView(book:book)
                    case .secrets: SecretsView(book:book)
                    case .usage: UsageView(book:book)
                    case .nightShift: NightShiftView(book:book,openSourceControl:{ toolSheet = .sourceControl })
                    case .pocketServer: PocketServerView(book:book)
                    }
                }
                .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { toolSheet = nil } } }
            }
        }
        .sheet(isPresented:$showPalette,onDismiss:{ let action = paletteAction; paletteAction = nil; action?() }) {
            CommandPalette(entries:paletteEntries) { entry in paletteAction = entry.run }
        }
        .sheet(isPresented:$searchSetup) { NavigationStack { SearchSettingsView(hasUnsavedChanges:$searchSettingsDirty).toolbar { if !searchSettingsDirty { ToolbarItem(placement:.topBarTrailing) { SheetClose { searchSetup = false } } } } } }
        .sheet(isPresented:$showPackages) { NavigationStack { PackageGallery(book:book,close:{ showPackages = false }) } }
        .workspaceSheet(item:$photoRequest, onDismiss: restoreFocus) { request in
            let receive: ([NSItemProvider]) -> Void = { providers in
                photoRequest = nil
                add(providers, to: request.id)
            }
            switch request.source {
            case .library: PhotoPicker(picked: receive).ignoresSafeArea()
            case .camera: CameraInput(picked: receive).ignoresSafeArea()
            case .scanner: DocumentScanner(picked: receive) { error in attachmentIssue[request.id] = error.localizedDescription; photoRequest = nil }.ignoresSafeArea()
            case .sketch:
                SketchPad(picked: receive) { buildSketchInCanvas(request.id) }
            }
        }
        // Attach and Build in Canvas sends once the sketch has been attached.
        .onChange(of:attachingSketch) { (_:Bool,attaching:Bool) in if !attaching { sendBuiltSketch() } }
        .workspacePicker(isPresented:$showFile,kind:.attachment,root:book.folders.first { $0.id == book.currentFolder }?.resolvedURL ?? book.rpc.workspace.documents, onDismiss: restoreFocus) { document in
            guard let origin = fileDestination else { return }
            imports.add(document, composer: origin, folders: book.folders, drafts: drafts)
        }
    }
    /// Sketch > Attach and Build in Canvas: the instruction joins whatever is already written, on its own line.
    private func buildSketchInCanvas(_ origin:UUID) {
        let instruction = String(localized:"Build this sketch as a working page in the Canvas.")
        let text = drafts[origin].text
        if !text.contains(instruction) {
            let empty = text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            let separator = text.hasSuffix("\n") ? "" : "\n"
            drafts[origin].text = empty ? instruction : text + separator + instruction
        }
        sketchToBuild = origin
    }
    private var attachingSketch:Bool {
        guard let origin = sketchToBuild else { return false }
        return imports.items.contains { $0.composer == origin && $0.error == nil }
    }
    /// Sends the sketch and its instruction if Pi can take them now; otherwise they wait in the composer.
    private func sendBuiltSketch() {
        guard let origin = sketchToBuild, !attachingSketch else { return }
        sketchToBuild = nil
        // Another chat was opened meanwhile: the request stays in its own chat's draft.
        guard origin == book.composerID, destination == .chat else { return }
        // Only with the sketch attached: if it failed or was removed, the instruction waits in the composer.
        let attached:Bool = drafts[origin].attachments.contains(where:\.isPhoto)
        if attached && canSend && !book.busy { sendDraft() } else { writing = true }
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
                var failures = [String]()
                for dir in dirs where UUID(uuidString:dir.lastPathComponent) != nil {
                    do {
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
                    } catch { failures.append(error.localizedDescription) }
                }
                if let first = failures.first {
                    book.noticeIsError = true
                    book.noticeText = String(localized:"Couldn’t import \(failures.count) shared items. \(first)")
                }
            } catch { book.noticeText = "Couldn’t finish importing the shared items. " + error.localizedDescription }
        }
    }
    /// A route taken into the chat or Canvas closes the tool sheets over it (Source Control's Ask Pi to Commit, for
    /// one), and the chat reader and file previews, so its result is in view. Sheets that may hold unsaved work
    /// (Settings, providers, the camera) stay.
    @discardableResult private func closeCoveringSheets() -> Bool {
        var covered:Bool = toolSheet != nil || reviewingChanges != nil
        covered = covered || showParallel || showSnippets || showChatInfo
        covered = covered || showPalette || showModelSheet
        covered = covered || commandPresentation != nil || modelPresentation != nil
        covered = covered || externalReader != nil || previewFile != nil
        toolSheet = nil; reviewingChanges = nil
        showParallel = false; showSnippets = false; showChatInfo = false
        showPalette = false; showModelSheet = false
        commandPresentation = nil; modelPresentation = nil
        externalReader = nil; previewFile = nil
        return covered
    }
    /// A sheet can't appear while another is still closing, so the reader waits for it.
    private func readAfterSheetsClose(_ row:SavedSession) {
        Task {
            try? await Task.sleep(for:.milliseconds(500))
            externalReader = row
        }
    }
    private func handleSystemAction() {
        guard let first = AppRoutes.shared.pending.first else { return }
        if case .canvas = first {
            _ = AppRoutes.shared.take()
            closeCoveringSheets()
            destination = .canvas; column = .detail
            return
        }
        if case let .draft(text) = first {
            _ = AppRoutes.shared.take()
            closeCoveringSheets()
            destination = .chat; compactChatOpen = true; column = .detail
            draft = draft.isEmpty ? text : draft + (draft.hasSuffix("\n") ? "" : "\n") + text
            writing = true
            return
        }
        destination = .chat; compactChatOpen = true; column = .detail
        switch first {
        case .canvas, .draft: break
        case .newChat:
            guard book.canOpenNewChat else { return }
            _ = AppRoutes.shared.take(); closeCoveringSheets(); newChat()
        case let .ask(message):
            guard book.canStartSession || book.runtimeFailure != nil || book.canConfigure && book.configuredProviders.isEmpty else { return }
            _ = AppRoutes.shared.take()
            closeCoveringSheets()
            if !book.submit(message) { draft += (draft.isEmpty ? "" : "\n") + message; writing = true }
        case let .conversation(id):
            guard book.workspaceReady else { return }
            _ = AppRoutes.shared.take()
            let covered:Bool = closeCoveringSheets()
            guard let file = book.sessionFile(id) else { book.noticeText = "This chat is no longer on this device."; return }
            let row = book.sessions.first { $0.id == id } ?? SavedSession(id:id,name:file.deletingPathExtension().lastPathComponent,date:Date(),cwd:"")
            let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
            if row.cwd == cwd && book.canStartSession { book.openSession(row) }
            else if covered { readAfterSheetsClose(row) }
            else { externalReader = row }
        }
    }
    private func requestRewind(_ line:Line) {
        Task {
            rewindFiles = await book.rewindCount(for:line)
            rewindTarget = line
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
        .alert("Rename Chat",isPresented:$renameChat) {
            TextField("Chat title",text:$proposedTitle)
            Button("Save") { if let row = book.sessions.first(where:{ $0.id == book.sessionPath }) { book.renameSession(row,to:proposedTitle) } }.keyboardShortcut(.defaultAction)
            Button("Cancel",role:.cancel) {}
        }
        .confirmationDialog("Rewind to before this message?",isPresented:Binding(get:{ rewindTarget != nil },set:{ if !$0 { rewindTarget = nil } }),
                            titleVisibility:.visible,presenting:rewindTarget) { line in
            Button("Rewind",role:.destructive) { Task { await book.rewind(to:line) } }
        } message: { _ in
            if let files = rewindFiles, files > 0 {
                Text("Pi’s \(files) file changes since this message are undone, and the chat continues from here in a new branch with your message ready to edit. This chat is kept.")
            } else {
                Text("Pi hasn’t changed any files since this message. The chat continues from here in a new branch with your message ready to edit. This chat is kept.")
            }
        }
        .confirmationDialog("Delete this chat?",isPresented:$deleteChat,titleVisibility:.visible) {
            Button("Delete Chat",role:.destructive) { if let row = book.sessions.first(where:{ $0.id == book.sessionPath }) { book.removeSession(row) } }
        } message: { Text("“\(book.activeTitle)” and its draft will be deleted from this device.") }
    }
    private var sceneActions:SceneActions {
        let start:(() -> Void)? = book.canOpenNewChat ? { newChat() } : nil
        let stop:(() -> Void)? = book.busy ? { book.stop() } : nil
        return SceneActions(newChat:start,settings:{ showSettings = true },focus:{
            destination = .chat
            compactChatOpen = true
            column = .detail
            writing = true
        },stop:stop,tab:{ (tab:Destination) in destination = tab; column = .detail },palette:{ showPalette = true })
    }

    // MARK: Command palette

    private func openChat(_ session:SavedSession) {
        let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
        if !session.id.isEmpty, session.id != book.sessionPath, !book.canStartSession || session.cwd != cwd {
            externalReader = session
            return
        }
        destination = .chat
        column = .detail
        compactChatOpen = true
        if !session.id.isEmpty && session.id != (book.openingSession?.id ?? book.sessionPath) {
            writing = false
            book.openSession(session)
        }
    }
    private func selectFolder(_ id:UUID?) {
        guard book.canChangeConfiguration else {
            book.noticeText = String(localized:"You can change folders when Pi finishes this task.")
            return
        }
        if let id, book.folders.first(where:{ $0.id == id })?.needsAccess == true { destination = .folders; column = .detail; return }
        book.rpc.editFolders { try $0.select(id) }
    }
    /// Adds a snippet to the message being written and opens the composer.
    private func insertSnippet(_ text:String) {
        destination = .chat; compactChatOpen = true; column = .detail
        draft = draft.isEmpty ? text : draft + (draft.hasSuffix("\n") ? "" : "\n") + text
        writing = true
    }
    private var paletteEntries:[PaletteEntry] {
        var items:[PaletteEntry] = []
        if book.canOpenNewChat {
            items.append(PaletteEntry(id:"new-chat",kind:.action,title:String(localized:"New Chat"),symbol:"square.and.pencil",keywords:"start conversation") { newChat() })
        }
        if book.busy {
            items.append(PaletteEntry(id:"stop",kind:.action,title:String(localized:"Stop Task"),symbol:"stop.circle",keywords:"cancel halt") { book.stop() })
        }
        items.append(PaletteEntry(id:"write",kind:.action,title:String(localized:"Write a Message"),symbol:"text.cursor",keywords:"composer type ask focus") {
            destination = .chat; compactChatOpen = true; column = .detail; writing = true
        })
        if let report = book.fileChanges.first, !book.busy {
            items.append(PaletteEntry(id:"review",kind:.action,title:String(localized:"Review Files Changed"),symbol:"doc.badge.clock",keywords:"diff revert undo") { reviewingChanges = report })
        }
        if usesSplitNavigation && canvasPanelFits {
            items.append(PaletteEntry(id:"canvas-panel",kind:.action,title:showsCanvasPanel && destination == .chat ? String(localized:"Hide Canvas Beside Chat") : String(localized:"Show Canvas Beside Chat"),
                                      symbol:"sidebar.right",keywords:"panel split") {
                let hide = destination == .chat && showsCanvasPanel
                column = .detail
                if canvasPanelFits {
                    destination = .chat
                    withAnimation(reduceMotion ? nil : .pocketLayout(false)) { showCanvasPanel = !hide }
                } else { destination = .canvas }
            })
        }
        items.append(PaletteEntry(id:"models",kind:.action,title:String(localized:"Choose Model"),symbol:"cpu",keywords:"provider") { showModelSheet = true })
        items.append(PaletteEntry(id:"providers",kind:.action,title:String(localized:"Manage Providers"),symbol:"key",keywords:"api key sign in account") { showProviders = true })
        items.append(PaletteEntry(id:"packages",kind:.action,title:String(localized:"Packages"),symbol:"shippingbox",keywords:"install extensions skills gallery") { showPackages = true })
        items.append(PaletteEntry(id:"source-control",kind:.action,title:String(localized:"Source Control"),symbol:"arrow.triangle.branch",keywords:"git commit push pull branch diff") { toolSheet = .sourceControl })
        items.append(PaletteEntry(id:"snippets",kind:.action,title:String(localized:"Snippets"),symbol:"text.quote",keywords:"saved prompts templates reuse") { showSnippets = true })
        for snippet in SnippetStore.shared.items {
            items.append(PaletteEntry(id:"snippet-" + snippet.id.uuidString,kind:.command,title:snippet.title,detail:String(localized:"Snippet"),
                                      symbol:"text.quote",keywords:String(snippet.text.prefix(200))) { insertSnippet(snippet.text) })
        }
        items.append(PaletteEntry(id:"parallel",kind:.action,title:String(localized:"Try in Parallel"),symbol:"square.split.2x1",keywords:"compare models attempts best of worktree") { showParallel = true })
        items.append(PaletteEntry(id:"pocket-server",kind:.action,title:String(localized:"Pocket Server"),symbol:"wifi",keywords:"ssh network browser laptop share remote web") { toolSheet = .pocketServer })
        items.append(PaletteEntry(id:"night-shift",kind:.action,title:String(localized:"Night Shift"),symbol:"moon.zzz",keywords:"overnight queue tasks schedule background") { toolSheet = .nightShift })
        items.append(PaletteEntry(id:"usage",kind:.action,title:String(localized:"Usage and Cost"),symbol:"chart.bar",keywords:"tokens spend money billing") { toolSheet = .usage })
        items.append(PaletteEntry(id:"secrets",kind:.action,title:String(localized:"Secrets"),symbol:"key.horizontal",keywords:"environment variables token api key env") { toolSheet = .secrets })
        items.append(PaletteEntry(id:"settings",kind:.action,title:String(localized:"Settings"),symbol:"gearshape",keywords:"preferences options") { showSettings = true })
        for place in Destination.allCases {
            items.append(PaletteEntry(id:"place-" + place.rawValue,kind:.place,title:String(localized:place.title),symbol:place.symbol,current:destination == place) {
                destination = place; column = .detail
                if place == .chat { compactChatOpen = true }
            })
        }
        for session in book.sessions.prefix(60) {
            items.append(PaletteEntry(id:"chat-" + session.id,kind:.chat,title:session.name,detail:session.date.formatted(.relative(presentation:.named)),
                                      symbol:"bubble.left",current:session.id == book.sessionPath) { openChat(session) })
        }
        items.append(PaletteEntry(id:"folder-files",kind:.folder,title:String(localized:"PocketPi Files"),detail:String(localized:"On this device"),symbol:"internaldrive",
                                  current:book.currentFolder == nil) { selectFolder(nil) })
        for folder in book.folders {
            items.append(PaletteEntry(id:"folder-" + folder.id.uuidString,kind:.folder,title:folder.name,detail:folder.point,symbol:folder.needsAccess ? "folder.badge.questionmark" : "folder",
                                      current:book.currentFolder == folder.id) { selectFolder(folder.id) })
        }
        for choice in book.models {
            items.append(PaletteEntry(id:"model-" + choice.id,kind:.model,title:choice.name,detail:book.providers.name(choice.provider),symbol:"cpu",
                                      keywords:choice.model,current:book.displayedModel?.id == choice.id) {
                if book.ready && !book.busy { book.select(choice) }
                else { book.noticeText = String(localized:"You can change models when Pi finishes this task.") }
            })
        }
        for command in book.commands {
            items.append(PaletteEntry(id:"command-" + command.name,kind:.command,title:"/" + command.name,detail:command.detail,symbol:"command") {
                destination = .chat; compactChatOpen = true; column = .detail
                composerFocus.insert("/" + command.name + " ",fallback:draftBinding,prefix:true)
                writing = true
            })
        }
        for server in GuestPorts.shared.servers {
            items.append(PaletteEntry(id:"server-" + String(server.port),kind:.server,title:server.title,detail:String(localized:"Open in Browser"),symbol:"network") {
                do { try book.openSource(server.url); destination = .browser; column = .detail }
                catch { book.problem = error.localizedDescription }
            })
        }
        return items
    }

    private func openSceneURL(_ url:URL) {
        if url.isFileURL { receiveFile(PickedDocument(url,inPlace:true)) }
        else if url.scheme == "pocketpi", let host = url.host?.lowercased() {
            // Home Screen widget and Live Activity links.
            switch host {
            case "new-chat":
                destination = .chat; compactChatOpen = true; column = .detail
                AppRoutes.shared.append(.newChat)
                handleSystemAction()
            case "palette":
                showPalette = true
            case "shortcut":
                // A Shortcut Pi ran is returning its output.
                PhoneTools.shortcutReturned(url)
            default:
                guard let place = Destination.allCases.first(where:{ $0.rawValue.lowercased() == host }) else { return }
                destination = place; column = .detail
                if place == .chat { compactChatOpen = true }
            }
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
        // Watch for servers in the guest only while PocketPi is on screen.
        .onChange(of:scenePhase,initial:true) { _,phase in
            if phase == .active { GuestPorts.shared.start() } else { GuestPorts.shared.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.willResignActiveNotification)) { _ in
            LocalLibrary.shared.interrupt()
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
            LocalLibrary.shared.interrupt()
        }
        .onReceive(NotificationCenter.default.publisher(for:.webSearchChanged)) { _ in
            webSearchEnabled = AgentControls.load().webSearch
            book.searchServiceChanged()
        }
        .onChange(of:destination) {
            if destination != .chat { writing = false; endDictation() } else { unreadReply = false }
            // Leaving Folders without choosing one cancels "return to Chat after changing folder".
            if destination != .folders {
                returnAfterFolderChange = false
                if !folderPath.isEmpty { folderPath = NavigationPath() }
            }
        }
    }
    private var chatFocusNavigation:some View {
        sceneNavigation
            .onChange(of:book.busy) { (was:Bool,busy:Bool) in
                if was && !busy && destination != .chat { unreadReply = true }
            }
            // Only raise the keyboard when someone asked for it (New Chat) or a hardware keyboard means no keyboard appears.
            .onChange(of:book.composerID) {
                if destination == .chat && (focusNextComposer || GCKeyboard.coalesced != nil) { writing = true }
                focusNextComposer = false
            }
            .onChange(of:book.creatingSession) { (was:Bool,creating:Bool) in
                if was && !creating { focusNextComposer = false }
            }
            .onAppear { if destination == .chat && GCKeyboard.coalesced != nil && book.ready { writing = true } }
    }

    /// Read and write the saved sidebar state directly, so launch never shows one layout and then animates to another.
    private var splitVisibility:Binding<NavigationSplitViewVisibility> {
        Binding(get:{ () -> NavigationSplitViewVisibility in
            switch sidebarVisibility {
            case "detail": return .detailOnly
            case "all": return .all
            default: return .automatic
            }
        },set:{ value in
            // Give the newly revealed list the whole column. Otherwise the
            // software keyboard can lift its floating buttons over the first chat.
            if value == .all || value == .doubleColumn { writing = false }
            sidebarVisibility = value == .detailOnly ? "detail" : (value == .all || value == .doubleColumn) ? "all" : "automatic"
        })
    }
    private var chatTitle:String { book.activeTitle.isEmpty ? String(localized:"New Chat") : book.activeTitle }

    private var navigationWithState:some View {
        let folderIDs:[UUID] = book.folders.map(\.id)
        return chatFocusNavigation
            .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
            .onChange(of:book.transcriptIdentity) { finding = false; transcriptQuery = ""; matches = []; matchIndex = 0; expandedActivities.removeAll(); disclosures.reset(); searchDisclosures.reset() }
            .onChange(of:showingCompactSidebar) { if showingCompactSidebar { writing = false; endDictation() } }
            .onChange(of:folderIDs) { terminals.keepFolders(Set(folderIDs)) }
            .onChange(of:book.currentFolder) {
                if !folderPath.isEmpty { folderPath = NavigationPath() }
                if returnAfterFolderChange { returnAfterFolderChange = false; destination = .chat; compactChatOpen = true; column = .detail }
            }
    }
    private var navigation: some View {
        Group {
            if usesSplitNavigation {
                NavigationSplitView(columnVisibility:splitVisibility,preferredCompactColumn:$column) {
                    sidebar.navigationSplitViewColumnWidth(min:238,ideal:typeSize.isAccessibilitySize ? 350 : 292,max:typeSize.isAccessibilitySize ? 440 : 356)
                } detail: {
                    // The split view's implicit stack would leave pushed screens in
                    // front of a newly selected detail. Own the path across all routes.
                    NavigationStack(path:$folderPath) {
                        ZStack {
                            // Chat stays mounted so returning to it keeps its scroll position and open disclosures.
                            chatWithCanvas
                            if destination == .browser { browserScreen }
                            if destination == .terminal { terminal }
                            if destination == .folders { FolderView(instructionDrafts:instructionDrafts,book:book,terminals:terminals) }
                        }.navigationTitle(destination == .chat ? chatTitle : String(localized:destination.title))
                         .navigationBarTitleDisplayMode(.inline)
                         .toolbar { if destination == .chat { chatActions } }
                    }
                }.navigationSplitViewStyle(.balanced)
            } else {
                // iPhone: the chat is the main screen and the chat list is a drawer under it. Each side is hosted
                // on its own, so it gets the scene's commands too.
                SideDrawer(isOpen:Binding(get:{ !compactChatOpen },set:{ compactChatOpen = !$0 }),swipeEnabled:destination == .chat,
                           book:book,scenePhase:scenePhase) {
                    sidebar.focusedSceneValue(\.pocketActions,sceneActions)
                } content: {
                    phoneTabs.focusedSceneValue(\.pocketActions,sceneActions)
                }
                // Each side lays out the status bar, home indicator and keyboard itself.
                .ignoresSafeArea()
            }
        }
    }
    private var phoneTabs: some View {
                TabView(selection:$destination) {
                    NavigationStack {
                        conversation.navigationTitle(chatTitle).navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement:.topBarLeading) {
                                    Button("Chats",systemImage:"line.3.horizontal") { writing = false; compactChatOpen = false }
                                        .accessibilityHint("Shows your chats")
                                        .accessibilityIdentifier("open-chats")
                                }
                                chatActions
                            }
                    }
                        .tabItem { Label("Chat",systemImage:Destination.chat.symbol) }.tag(Destination.chat).badge(unreadReply ? 1 : 0)
                    NavigationStack { browserScreen }
                        .tabItem { Label("Browser",systemImage:Destination.browser.symbol) }.tag(Destination.browser)
                    NavigationStack { terminal.navigationTitle("Terminal").navigationBarTitleDisplayMode(.inline) }
                        .tabItem { Label("Terminal",systemImage:Destination.terminal.symbol) }.tag(Destination.terminal)
                    NavigationStack(path:$folderPath) { FolderView(instructionDrafts:instructionDrafts,book:book,terminals:terminals) }
                        .tabItem { Label("Folders",systemImage:Destination.folders.symbol) }.tag(Destination.folders)
                    NavigationStack { canvas.navigationTitle("Canvas").navigationBarTitleDisplayMode(.inline) }
                        .tabItem { Label("Canvas",systemImage:Destination.canvas.symbol) }.tag(Destination.canvas)
                }
                // Leaving the chat (a tab, Manage Folders) closes the drawer; opening it puts the keyboard away.
                .onChange(of:destination) { if destination != .chat && !compactChatOpen { compactChatOpen = true } }
                .onChange(of:compactChatOpen) { if !compactChatOpen { writing = false; endDictation() } }
    }
    private func askFromCanvas(_ request:String) {
        // A starter from the empty canvas lands in the composer, ready to send or edit.
        draft = draft.isEmpty ? request : draft + "\n" + request
        destination = .chat; compactChatOpen = true; column = .detail
        writing = !book.configuredProviders.isEmpty
    }
    private var reportDestination:ReportDestination {
        ReportDestination(composer:book.composerID,folder:book.currentFolder) { id,folder,message,image in
            guard book.composerID == id, book.currentFolder == folder, !book.changingSession else {
                book.problem = String(localized:"The conversation changed. Select the problem again in the intended chat.")
                return
            }
            if let image {
                let provider = NSItemProvider(object:image)
                provider.suggestedName = "Bug report.png"
                add([provider],to:id)
            }
            askFromCanvas(message)
        }
    }
    private var canvas: some View {
        LiveCanvas(book:book,reportDestination:reportDestination,visible:destination == .canvas,chat:{
            destination = .chat; compactChatOpen = true; column = .detail
        },ask:askFromCanvas)
    }
    /// The panel needs 320 points and the chat beside it at least 360.
    private var canvasPanelFits:Bool { chatWidth >= 680 && !typeSize.isAccessibilitySize }
    /// Keep the split width while other sections cover the chat.
    private var showsCanvasPanel:Bool { usesSplitNavigation && showCanvasPanel && canvasPanelFits }
    /// On iPad the canvas can sit beside the chat, so the page updates in view while Pi works on it.
    private var chatWithCanvas: some View {
        let standalone = destination == .canvas
        let visible = standalone || (destination == .chat && showsCanvasPanel)
        let panelWidth = showsCanvasPanel ? min(max(320,chatWidth * 0.42),chatWidth - 360) : 0
        // The panel and full-width page share one view identity, including its
        // live DOM, navigation delegate, pending prompts and scroll position.
        return ZStack(alignment:.trailing) {
            conversation
                .padding(.trailing,panelWidth)
                .opacity(destination == .chat ? 1 : 0)
                .allowsHitTesting(destination == .chat)
                .accessibilityHidden(destination != .chat).disabled(destination != .chat)
            if canvasMounted || visible {
                LiveCanvas(book:book,reportDestination:reportDestination,visible:visible,chat:{ destination = .chat; column = .detail },
                           ask:askFromCanvas,embedded:!standalone,
                           close:{ withAnimation(reduceMotion ? nil : .pocketLayout(false)) { showCanvasPanel = false } },
                           expand:{ destination = .canvas; column = .detail })
                    .frame(width:standalone || panelWidth == 0 ? nil : panelWidth)
                    .overlay(alignment:.leading) {
                        if !standalone {
                            Rectangle().fill(Color(uiColor:.separator)).frame(width:1).ignoresSafeArea().allowsHitTesting(false)
                        }
                    }
                    .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
                    .onAppear { canvasMounted = true }
                    .transition(.opacity)
            }
        }
        .onGeometryChange(for:CGFloat.self) { proxy in proxy.size.width } action: { width in chatWidth = width }
    }
    /// From a tool step that edited the canvas: beside the chat when there's room, otherwise the Canvas tab.
    private func openCanvas() {
        if usesSplitNavigation && canvasPanelFits { withAnimation(reduceMotion ? nil : .pocketLayout(false)) { showCanvasPanel = true } }
        else { destination = .canvas; column = .detail }
    }
    private var browserScreen: some View {
        BrowserView(browser:book.selectedBrowser,profile:$book.browserProfile,reportDestination:reportDestination,backToChat:{
            destination = .chat; compactChatOpen = true; column = .detail
        }).id(book.browserProfile)
    }
    private var terminal: some View {
        TerminalScreen(session:terminals.session(in:book.currentFolder,rpc:book.rpc,background:book.background),visible:destination == .terminal,
                       workspaceReady:book.workspaceReady,folderName:activeFolder,startupStatus:book.status,failure:book.runtimeFailure,retry:book.retryRuntime,openLink:{ url in
            do { try book.openSource(url); destination = .browser } catch { book.problem = error.localizedDescription }
        },showChat:{ destination = .chat; compactChatOpen = true; column = .detail })
            .id(book.currentFolder)
    }
    private var initialModelDetent:PresentationDetent {
        .large
    }
    private var sidebar: some View {
        SessionSidebar(book:book,destination:Binding(get:{ destination },set:{ target in
            if !folderPath.isEmpty { folderPath = NavigationPath() }
            destination = target
            column = .detail
        }),open:openChat,newChat:newChat,settings:{ showSettings = true },
                       showsDestinations:usesSplitNavigation,drawerOpen:!compactChatOpen,collapsed:widthClass == .compact)
    }
    @ViewBuilder private var chatContents:some View {
        // A folder that is only reconnecting at launch keeps the cached chat on screen; only a folder that needs
        // the user (or an empty chat) gets the full-screen explanation.
        if let folder = book.unavailableFolder, folder.needsAccess || book.lines.isEmpty {
            ContentUnavailableView {
                Label(folder.name,systemImage:"folder.badge.questionmark")
            } description: { Text(folder.accessIssue ?? "Connecting folder…") } actions: {
                Button("Open Folders") { destination = .folders }
                Button("Try Again") { book.rpc.retryFolders() }.disabled(folder.connecting)
                Button("Use PocketPi Instead") { book.rpc.editFolders { try $0.select(nil) } }
            }
        } else if book.creatingSession && book.lines.isEmpty {
            ObservedPanel { emptyChat }
        } else if let session = book.openingSession {
            // Never show the previous chat under the new title while the switch completes.
            VStack(spacing:PocketSpacing.control) {
                Text(verbatim:session.name).font(.headline).multilineTextAlignment(.center).adaptiveLines(2)
                DelayedProgress("Opening Chat…")
            }.padding(PocketSpacing.page).frame(maxWidth:440).accessibilityElement(children:.combine)
        } else if let error = book.history.error {
            ContentUnavailableView {
                Label("Chat Unavailable",systemImage:"text.bubble")
            } description: { Text(error) } actions: {
                if book.history.isRetrying { DelayedProgress("Loading history…") }
                else { Button("Try Again") { book.retryHistory() }.disabled(!book.ready) }
            }
        } else if book.ready && book.history.awaitingStartup && book.lines.isEmpty && book.pending.isEmpty {
            DelayedProgress("Loading chat…")
        } else if book.lines.isEmpty && !book.stream.hasText && book.pending.isEmpty && !book.busy {
            // Its own observation scope: the empty state reads the draft, which changes on every keystroke.
            ObservedPanel { emptyChat }
        } else {
            chatTranscript
        }
    }
    private var emptyChat:some View {
        GeometryReader { geometry in ScrollView { VStack(spacing:PocketSpacing.control) {
            PiMark().frame(width:52,height:52).padding(.bottom,PocketSpacing.tight)
            if book.ready && (book.model != nil || !book.configuredProviders.isEmpty) {
                Text("What would you like to build?").accessibilityAddTraits(.isHeader).font(.system(.title,design:.serif).weight(.semibold))
                Label(activeFolder,systemImage:"folder").font(.subheadline).foregroundStyle(.secondary)
                    .accessibilityLabel("Working folder: \(activeFolder)")
                if draft.isEmpty {
                    Button("Explore This Folder") { draft = String(localized:"Explain the structure of this project."); writing = true }
                        .buttonStyle(.bordered).padding(.top,PocketSpacing.small)
                }
            } else if book.configuredProviders.isEmpty && book.runtimeFailure == nil {
                Text("Welcome to PocketPi").accessibilityAddTraits(.isHeader).font(.system(.title,design:.serif).weight(.semibold))
                Text("Pi runs on this device. Connect a model provider to start a chat, or open a folder to work on code.")
                    .font(.body).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                Button("Connect a Provider") { writing = false; showProviders = true }
                    .buttonStyle(.borderedProminent).controlSize(.large).padding(.top,PocketSpacing.small)
                if !book.workspaceReady { DelayedProgress(verbatim:book.status,inline:true).font(.footnote).foregroundStyle(.secondary) }
            } else if book.runtimeFailure == nil {
                DelayedProgress(verbatim:book.status).font(.body)
            }
        }.multilineTextAlignment(.center).padding(.horizontal,24).padding(.vertical,32).frame(maxWidth:440)
         .frame(maxWidth:.infinity,minHeight:geometry.size.height,alignment:.center)
         .contentShape(Rectangle()).onTapGesture { writing = false }
        }.scrollBounceBehavior(.always).scrollDismissesKeyboard(.interactively) }
    }
    private var chatTranscript:some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in scrollTimeline(viewport,proxy) }
        }.id(book.transcriptIdentity)
    }
    private func messageList(_ viewport:GeometryProxy,_ proxy:ScrollViewProxy) -> some View {
        let width = max(0,viewport.size.width)
        let column = min(readingWidth,800,max(0,width - 2 * PocketSpacing.section))
        return ScrollView(.vertical) {
            LazyVStack(alignment:.leading,spacing:PocketSpacing.small) {
                if book.lines.count > windowCount { Button("Load Earlier Messages") { windowCount += 120 }.frame(minHeight:44) }
                ObservedPanel { transcriptRows }
                Color.clear.frame(height:1).id("bottom")
                    .onAppear { if #unavailable(iOS 18.0), destination == .chat { followsTail = true } }
                    .onDisappear { if #unavailable(iOS 18.0), destination == .chat { followsTail = false } }
            }
             // No stack-wide implicit animation: it cross-faded every finished reply against its streamed copy
             // and slid all visible rows whenever a line was added.
             .scrollTargetLayout().frame(minHeight:max(0,viewport.size.height-20),alignment:.top).frame(width:column,alignment:.leading).padding(.top,20).frame(width:width)
             .background { TranscriptMarker(tracker:rowTracker).allowsHitTesting(false) }
        }.scrollPosition(id:Binding(get:{ rowTracker.row },set:{ value in
            rowTracker.row = value
            if readingKey == chatKey,destination == .chat,let value,value.hasPrefix("message."),let row = Int(value.dropFirst(8)) { rowTracker.saved = row }
         }),anchor:.top)
         .modifier(TranscriptRestoration(key:chatKey,active:destination == .chat) { restoreReadingPosition(proxy) })
         .onAppear { if !followsTail && readingKey == chatKey { rowTracker.resume() } }
         .onDisappear { saveReadingPosition() }
         .onChange(of:followsTail) { if followsTail { rowTracker.clearOffset() } }
         .simultaneousGesture(TapGesture().onEnded { writing = false }).accessibilityIdentifier("chat-transcript").chatScroll(followsTail:$followsTail,distant:$distantTail,active:destination == .chat) { rowTracker.remember() }
         .scrollBounceBehavior(.basedOnSize,axes:.horizontal).scrollBounceBehavior(.always,axes:.vertical).scrollDismissesKeyboard(.interactively)
    }
    private func searchableTimeline(_ viewport:GeometryProxy,_ proxy:ScrollViewProxy) -> some View {
        messageList(viewport,proxy)
        .safeAreaInset(edge:.top) {
            if finding {
                VStack(spacing:0) {
                    WorkspaceFindBar(query:$transcriptQuery,status:findStatus,canStep:matches.count >= 2,step:moveMatch) {
                        finding = false; transcriptQuery = ""; matches = []; searchDisclosures.reset()
                    }
                    if matches.indices.contains(matchIndex) {
                        Text(matches[matchIndex].excerpt).lineLimit(2).font(.footnote)
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .padding(.horizontal,16).padding(.bottom,6).background(.bar)
                    }
                }
            }
        }
        .onChange(of:transcriptQuery) { matches = []; matchIndex = 0; searchDisclosures.reset() }
        .task(id:searchRequest) { await refreshMatches(proxy) }
        .onChange(of:matchIndex) { _,_ in revealMatch(proxy) }
    }
    private var canFollowTail:Bool {
        destination == .chat && followsTail && !composerFocus.dragging
    }
    private func scrollTimeline(_ viewport:GeometryProxy,_ proxy:ScrollViewProxy) -> some View {
        searchableTimeline(viewport,proxy)
        .onChange(of:book.lines.last?.steps.count) {
            if #unavailable(iOS 18.0), canFollowTail { proxy.scrollTo("bottom",anchor:.bottom) }
        }
        .onChange(of:book.stream.hasText) { _,streaming in
            if streaming && canFollowTail { proxy.scrollTo("bottom",anchor:.bottom) }
        }
        .onChange(of:book.lines.count + book.pending.count) {
            guard canFollowTail else { return }
            withAnimation(reduceMotion ? nil : .pocketLayout(false)) { proxy.scrollTo("bottom",anchor:.bottom) }
        }
        .onChange(of:destination) {
            if canFollowTail { proxy.scrollTo("bottom",anchor:.bottom) }
            else if destination == .chat && readingKey == chatKey { rowTracker.resume() }
        }
        // Only when the keyboard rises; dismissing it by dragging must not yank the transcript back under the finger.
        .onChange(of:writing) { _,now in if now && canFollowTail { proxy.scrollTo("bottom",anchor:.bottom) } }
        // The size-change anchor follows the keyboard continuously. Settle
        // once after it opens, without animating each inset increment.
        .onReceive(NotificationCenter.default.publisher(for:UIResponder.keyboardDidShowNotification)) { _ in
            guard writing, canFollowTail, composerFocus.view?.isFirstResponder == true else { return }
            proxy.scrollTo("bottom",anchor:.bottom)
        }
        .onChange(of:book.busy) { wasBusy,busy in
            if wasBusy && !busy && canFollowTail {
                proxy.scrollTo("bottom",anchor:.bottom)
            }
        }
        .overlay(alignment:.bottom) {
            ZStack {
                if distantTail || (!followsTail && ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 18 && !book.lines.isEmpty) {
                    Button {
                        followsTail = true
                        withAnimation(reduceMotion ? nil : .pocketLayout(false)) { proxy.scrollTo("bottom",anchor:.bottom) }
                    } label: {
                        Image(systemName:"arrow.down").font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                            .frame(width:40,height:40).pocketFloatingCircle().frame(width:44,height:44).contentShape(Circle())
                    }.buttonStyle(PocketPress()).accessibilityLabel("Jump to latest message").padding(.bottom,PocketSpacing.small)
                    .transition(reduceMotion ? .opacity : .scale(scale:0.7).combined(with:.opacity))
                }
            }.animation(.pocketLayout(reduceMotion),value:distantTail)
        }
    }
    private var showsRestartStatus:Bool { !book.ready && book.workspaceReady && !book.lines.isEmpty && book.runtimeFailure == nil }
    private var noticeState:[Bool] {
        [!book.networkAvailable,showsRestartStatus,book.unavailableFolder?.connecting == true,book.packageOperation != nil,book.dialog?.isFileApproval == true,book.noticeText != nil,book.runtimeFailure != nil]
    }
    private var chatNotices:some View {
        VStack(spacing:0) {
            if !book.networkAvailable {
                Label("You’re offline. Models on the internet need a connection.",systemImage:"wifi.slash")
                    .font(.footnote).foregroundStyle(.secondary).noticeBanner()
            }
            if let folder = book.unavailableFolder, folder.connecting, !folder.needsAccess, !book.lines.isEmpty {
                HStack(spacing:PocketSpacing.small) { ProgressView().controlSize(.small); Text("Connecting “\(folder.name)”…") }
                    .font(.footnote).foregroundStyle(.secondary).accessibilityElement(children:.combine).noticeBanner()
            }
            if showsRestartStatus && book.packageOperation == nil {
                HStack(spacing:PocketSpacing.small) { ProgressView().controlSize(.small); Text(verbatim:book.status) }
                    .font(.footnote).foregroundStyle(.secondary).accessibilityElement(children:.combine).noticeBanner()
            }
            if book.packageOperation != nil { PackageProgress(book:book).noticeBanner() }
            if let request = book.dialog,request.isFileApproval,let detail = request.approval {
                let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
                ApprovalCard(request:request,detail:detail,file:WorkspacePath.url(detail.target,folders:book.folders,cwd:cwd)) { allowed in
                    book.reply(request,["confirmed":allowed])
                }
                .id(request.id)
                .noticeBanner()
            }
            if let notice = book.noticeText {
                HStack(alignment:.center,spacing:PocketSpacing.small) {
                    if book.noticeIsError { IssueLabel(notice) } else { Text(notice) }
                    Spacer(minLength:0)
                    Button("Dismiss",systemImage:"xmark") { book.noticeText = nil }.labelStyle(.iconOnly).foregroundStyle(.secondary).frame(width:44,height:44)
                }.font(.callout).noticeBanner(vertical:0)
            }
            if let failure = book.runtimeFailure {
                VStack(alignment:.leading,spacing:PocketSpacing.small) {
                    IssueLabel(failure.message)
                    NoticeLayout {
                        if failure.canRetry { Button("Restart Pi",action:book.retryRuntime).buttonStyle(.borderedProminent) }
                        if failure.canRetry && book.retriedRuntime { Button("Start a New Chat",action:book.recoverInNewChat).buttonStyle(.bordered) }
                        ShareLink(item:book.rpc.workspace.support.appendingPathComponent("Runtime diagnostics.txt")) { Label("Diagnostics",systemImage:"square.and.arrow.up") }.buttonStyle(.bordered)
                    }
                }.font(.callout).noticeBanner()
            }
        }.animation(.pocketLayout(reduceMotion),value:noticeState)
         // Confirmations fade on their own; errors stay until dismissed (and always for VoiceOver users).
         .task(id:book.noticeText) {
             guard book.noticeText != nil, !book.noticeIsError, !UIAccessibility.isVoiceOverRunning else { return }
             do { try await Task.sleep(for:.seconds(5)); book.noticeText = nil } catch {}
         }
    }
    private var chatCanvas:some View {
        // Animate only the notice banners; animating the whole canvas on `ready` or `lines` slid every row.
        ZStack { chatContents }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background { PocketBackground.color.ignoresSafeArea() }
        .safeAreaInset(edge:.top,spacing:0) { chatNotices }
        // Failures are felt as well as seen: a crash, or a message that couldn't be sent.
        .haptic(.error,trigger:book.runtimeFailure != nil) { _,failed in failed }
        .haptic(.error,trigger:book.pending.filter { $0.error != nil }.count) { old,new in new > old }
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
            .toolbar(usesSplitNavigation || writing ? .hidden : .automatic, for:.tabBar)
    }
    @ViewBuilder private var transcriptRows:some View {
        let lines = book.lines
        let streaming = book.stream.hasText
        let active = book.busy ? Line.activityIndex(in:lines,after:book.workStart) : nil
        let highlighted = finding && matches.indices.contains(matchIndex) ? matches[matchIndex].row : nil
        ForEach(visibleRows(lines)) { row in
            switch row.content {
            case .pending(let prompt):
                pendingRow(prompt).padding(.vertical,5)
            case .message(let index):
            let line = lines[index]
            TranscriptLine(line:line,conversationID:book.sessionPath ?? book.composerID.uuidString,
                               searchTerm:highlighted == index ? transcriptQuery : "",working:index == active,
                               expanded:highlighted == index ? searchDisclosures.binding("activity",initial:true) : activityExpansion(line.id),onSelection:{ followsTail = false },
                           continueReply:index == lines.count - 1 && canContinue ? { continueResponse() } : nil,
                           branch:line.kind == .user && book.canStartSession && line.entryID != nil ? { book.branch(from:line) } : nil,
                           rewind:line.kind == .user && book.canStartSession && line.entryID != nil ? { requestRewind(line) } : nil,
                           regenerate:regeneration(for:index),openFile:{ path in
                               let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
                               if let url = WorkspacePath.url(path,folders:book.folders,cwd:cwd) { previewFile = url }
                               else { book.noticeText = "Reconnect the file’s folder to preview it." }
                           },memory:highlighted == index ? searchDisclosures : disclosures,authorName:line.authorModel.flatMap { id in book.models.first { $0.model == id || $0.id == id }?.name },
                           openCanvas:line.touchesCanvas ? { openCanvas() } : nil) { url in
                do { try book.openSource(url); destination = .browser }
                catch { book.problem = error.localizedDescription }
            }.transition(line.kind == .assistant || line.kind == .activity ? .identity : (reduceMotion ? .opacity : .opacity.combined(with:.offset(y:4)))).accessibilityRotorEntry(id:line.id,in:messageRotor)
             .padding(.vertical,line.kind == .activity ? 0 : 5).id("message." + String(index))
             .background(highlighted == index ? Color.accentColor.opacity(0.14) : Color.clear,in:RoundedRectangle(cornerRadius:PocketCorner.thumbnail,style:.continuous))
        }
        }
        if let report = book.fileChanges.first, !book.busy {
            Button { reviewingChanges = report } label: {
                Label("^[\(report.files.count) file](inflect: true) changed",systemImage:"doc.badge.clock")
                    .font(.subheadline.weight(.medium)).padding(.horizontal,PocketSpacing.control).frame(minHeight:36)
                    .background(PocketFill.inset,in:Capsule()).frame(minHeight:44).contentShape(Capsule())
            }.buttonStyle(.plain).foregroundStyle(Color.primary).accessibilityHint("Review the files Pi changed")
        }
        // Servers started in the guest (by Pi or the terminal) open in the Browser tab.
        if !GuestPorts.shared.servers.isEmpty {
            GuestServerStrip(servers:GuestPorts.shared.servers) { server in
                do { try book.openSource(server.url); destination = .browser }
                catch { book.problem = error.localizedDescription }
            }
        }
        // Reasoning comes before the answer it leads to; its own view keeps per-token updates out of every row.
        LiveReasoningRow(book:book,expanded:disclosures.binding("live-reasoning"))
        if streaming {
            StreamingRow(stream:book.stream,onSelection:{ followsTail = false }) { url in
                do { try book.openSource(url); destination = .browser } catch { book.problem = error.localizedDescription }
            }.transition(.identity)
        }
        if let status = book.turnStatus {
            Label(status,systemImage:"clock.arrow.circlepath").font(.footnote).foregroundStyle(.secondary).frame(minHeight:32)
        }
        if book.busy && !streaming && active == nil && book.turnStatus == nil && (lines.count <= book.workStart || lines.last?.reply == nil) {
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
    private struct SearchRequest:Equatable {
        let query:String
        let transcript:UUID
        let count:Int
        let steps:Int
        let result:String?
        let busy:Bool
    }
    private var searchRequest:SearchRequest {
        SearchRequest(query:finding ? transcriptQuery : "",transcript:book.transcriptIdentity,
                      count:book.lines.count,steps:book.lines.last?.steps.count ?? 0,
                      result:finding ? book.lines.last?.steps.last?.result : nil,busy:book.busy)
    }
    @MainActor private func refreshMatches(_ proxy:ScrollViewProxy) async {
        let request = searchRequest
        guard !request.query.isEmpty else { matches = []; matchIndex = 0; searchDisclosures.reset(); return }
        do { try await Task.sleep(for:.milliseconds(120)) } catch { return }
        let lines = book.lines
        let work = Task.detached(priority:.userInitiated) { TranscriptMatch.find(request.query,in:lines) }
        let results = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, request == searchRequest else { return }
        matches = results
        matchIndex = min(matchIndex,max(0,results.count-1))
        revealMatch(proxy)
    }
    private var findStatus:String? {
        guard !transcriptQuery.isEmpty else { return nil }
        return matches.isEmpty ? String(localized:"No matches") : String(localized:"\(matchIndex+1) of \(matches.count)")
    }
    private func moveMatch(_ delta:Int) {
        guard !matches.isEmpty else { return }
        matchIndex = (matchIndex + delta + matches.count) % matches.count
    }
    private func revealMatch(_ proxy:ScrollViewProxy) {
        guard matches.indices.contains(matchIndex) else { return }
        let match = matches[matchIndex]
        guard book.lines.indices.contains(match.row) else { return }
        let line = book.lines[match.row]
        searchDisclosures.reset()
        if let step = match.step, line.steps.indices.contains(step) {
            searchDisclosures.binding("step." + (line.steps[step].id ?? String(step))).wrappedValue = true
        }
        if line.kind == .summary { searchDisclosures.binding("summary.\(line.id)").wrappedValue = true }
        windowCount = max(windowCount,book.lines.count - match.row)
        followsTail = false
        DispatchQueue.main.async {
            guard finding else { return }
            proxy.scrollTo("message." + String(match.row),anchor:.top)
            if let step = match.step {
                DispatchQueue.main.async {
                    guard finding, matches.indices.contains(matchIndex), matches[matchIndex].row == match.row, matches[matchIndex].step == step else { return }
                    proxy.scrollTo("found-step." + String(step),anchor:.top)
                }
            }
        }
    }

    /// Continue and Continue Response appear only when Pi can take the message straight away.
    private var canContinue:Bool {
        guard book.ready, book.model != nil, book.history.error == nil else { return false }
        return !book.changingSession && !book.busy && !book.stopping
    }
    private func continueResponse() {
        if book.submit("Continue") { followsTail = true; return }
        // Pi stopped being ready after the button appeared: leave the word in the composer to send later.
        if !draft.hasSuffix("Continue") {
            let separator = draft.isEmpty || draft.hasSuffix("\n") ? "" : "\n"
            draft += separator + "Continue"
        }
        // The spending limit explains itself; anything else gets this notice, replacing an older one.
        if !SpendingGuard.shared.blocksNewTasks {
            book.noticeText = String(localized:"Pi can’t continue right now. “Continue” is in your message, ready to send.")
        }
        writing = true
    }
    private func regeneration(for index:Int) -> (() -> Void)? {
        guard book.canStartSession,book.lines[index].reply != nil || book.lines[index].kind == .failure,
              let last = book.lines[..<index].last(where:{ $0.kind == .user }),last.entryID != nil else { return nil }
        return { book.branch(from:last,regenerate:true) }
    }
    private func newChat() {
        // An empty chat is already new: just show it, even while Pi is still starting.
        if !book.currentChatIsEmpty {
            guard book.canStartSession else { return }
            focusNextComposer = true
            book.newSession()
        }
        // On a phone the closing drawer already provides the impact.
        if usesSplitNavigation || compactChatOpen { newChats += 1 }
        destination = .chat; column = .detail
        compactChatOpen = true
        writing = book.workspaceReady && book.unavailableFolder == nil && !book.configuredProviders.isEmpty
    }
    private func activityExpansion(_ id:Int) -> Binding<Bool> {
        Binding(get:{ expandedActivities.contains(id) },set:{ open in
            if open { expandedActivities.insert(id) } else { expandedActivities.remove(id) }
        })
    }
    @ToolbarContentBuilder private var chatActions:some ToolbarContent {
        if usesSplitNavigation && widthClass != .compact {
            ToolbarItem(placement:.topBarTrailing) {
                Button(showsCanvasPanel ? "Hide Canvas" : "Show Canvas",systemImage:"sidebar.right") {
                    // Too narrow for a panel (Split View, Slide Over): open the full canvas instead.
                    guard canvasPanelFits else { destination = .canvas; column = .detail; return }
                    withAnimation(reduceMotion ? nil : .pocketLayout(false)) { showCanvasPanel.toggle() }
                }.accessibilityIdentifier("toggle-canvas-panel")
            }
        }
        // iPad keeps New Chat in the detail toolbar too: in portrait the sidebar is usually hidden.
        ToolbarItem(placement:.topBarTrailing) {
            Button("New Chat",systemImage:"square.and.pencil") { newChat() }
                .disabled(!book.canOpenNewChat)
                .accessibilityIdentifier("new-chat-toolbar")
        }
        ToolbarItem(placement:.topBarTrailing) { actions.disabled(book.changingSession) }
    }
    private var actions: some View {
        Menu {
            Section {
                Button("Find in Chat",systemImage:"magnifyingglass") { writing = false; finding = true }.disabled(book.lines.isEmpty)
                if let session = book.sessions.first(where:{ $0.id == book.sessionPath }) {
                    Menu("Manage Chat",systemImage:"bubble.left") {
                        let pinned = book.pinnedSessions.contains(session.id)
                        Button(pinned ? "Unpin" : "Pin",systemImage:pinned ? "pin.slash" : "pin") { book.togglePin(session.id) }
                        Button("Rename…",systemImage:"pencil") { proposedTitle = session.name; renameChat = true }
                        Button("Duplicate",systemImage:"plus.square.on.square") { book.duplicateSession() }.disabled(!book.canStartSession)
                        if let url = book.sessionFile(session.id) {
                            ShareLink(item:ChatExport(title:session.name,file:url),preview:SharePreview(session.name)) { Label("Export as Markdown…",systemImage:"doc.richtext") }
                            ShareLink(item:url) { Label("Export Session File…",systemImage:"square.and.arrow.up") }
                            let folder = book.folders.first { $0.id == book.currentFolder }
                            ShareLink(item:ContinueExport(title:session.name,session:url,project:folder?.resolvedURL,
                                                          folderName:folder?.name ?? String(localized:"PocketPi Files"),cwd:folder?.point ?? "/workspace"),
                                      preview:SharePreview(session.name)) { Label("Continue on a Computer…",systemImage:"laptopcomputer") }
                        }
                        Divider()
                        Button("Delete Chat…",systemImage:"trash",role:.destructive) { deleteChat = true }.disabled(!book.canStartSession)
                    }
                }
                Button("Chat Info",systemImage:"info.circle") { book.send("get_session_stats"); showChatInfo = true }.disabled(!book.ready)
            }
            Section {
                Button("Models",systemImage:"cpu") { showModelSheet = true }
                Button("Packages",systemImage:"shippingbox") { showPackages = true }
                    .accessibilityIdentifier("package-gallery")
                Button("Settings",systemImage:"gearshape") { showSettings = true }
            }
            Section {
                Button("Change Working Folder",systemImage:"folder") { returnAfterFolderChange = true; destination = .folders }
                Button("Night Shift",systemImage:"moon.zzz") { toolSheet = .nightShift }
                Button("Go To…",systemImage:"magnifyingglass") { showPalette = true }.accessibilityIdentifier("command-palette")
            }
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
        // Return sends "/compact" when it is already typed in full, instead of inserting it again.
        guard let first = suggestions.first, first != completionToken?.value else { return false }
        insertSuggestion(first)
        return true
    }
    private func insertSuggestion(_ value: String) {
        guard let token = completionToken else { return }
        composerFocus.insert(value + " ", fallback: draftBinding, replacing: token.range)
    }
    private func updateFileSuggestions() async {
        // Keep the current suggestions while the next ones load, so the row doesn't flicker on every keystroke.
        guard let token = completionToken?.value, token.hasPrefix("@"), writing else {
            if !completion.files.isEmpty { completion.files = [] }
            return
        }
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
    /// Circles stay reachable at the largest text sizes; their glyphs offer the large-content viewer instead.
    private var circleSize:CGFloat { min(controlSize,52) }
    private var composerInset:CGFloat { max(0,(44-circleSize)/2) }
    private var sendGlyph: some View {
        Image(systemName: book.busy ? (duringTurn == "followUp" ? "text.append" : "arrow.turn.up.right") : "arrow.up")
            .font(.body.weight(.bold)).dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .foregroundStyle(canSend ? Color(uiColor:.systemBackground) : Color.secondary)
            .frame(width:circleSize,height:circleSize).background(canSend ? inkAccent : controlSurface,in:Circle())
            .contentTransition(.symbolEffect(.replace)).frame(minWidth:44,minHeight:44).contentShape(Circle())
            .animation(.pocketLayout(reduceMotion),value:canSend)
            .accessibilityShowsLargeContentViewer()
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
    private var modelChipTitle:String {
        if let model = book.displayedModel { return model.name }
        if book.configuredProviders.isEmpty && book.runtimeFailure == nil { return String(localized:"Connect Provider") }
        if book.unavailableModel != nil || book.modelName == "Models" { return String(localized:"Choose Model") }
        return book.modelName
    }
    private var effortTitle:String { book.effort == "xhigh" ? String(localized:"Extra High") : book.effort.capitalized }
    private var modelChipLabel:some View {
        HStack(spacing:PocketSpacing.small) {
            Text(verbatim:modelChipTitle).adaptiveLines(1).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
            modelContextIndicator
            if book.effort != "off" && book.effortLevels.count > 1 {
                Text(verbatim:effortTitle).font(.caption.weight(.medium)).foregroundStyle(Color.secondary).lineLimit(1)
            }
            Image(systemName:"chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(Color.secondary).accessibilityHidden(true)
        }.padding(.horizontal,PocketSpacing.control).frame(minHeight:circleSize).background(controlSurface,in:Capsule())
         .frame(minHeight:44).contentShape(Rectangle())
    }
    @ViewBuilder private var modelContextIndicator:some View {
        // Spin only while a model is genuinely on its way, never forever on first run or after a stop.
        if !book.ready { if !book.configuredProviders.isEmpty && book.runtimeFailure == nil { ProgressView().controlSize(.mini) } }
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
        if book.effort != "off" { labels.append(effortTitle) }
        return labels.joined(separator:", ")
    }
    private var modelChip:some View {
        Button {
            rememberFocus()
            if book.configuredProviders.isEmpty && book.runtimeFailure == nil { showProviders = true; return }
            modelDetent = initialModelDetent
            modelPresentation = pickerStyle
        } label: { modelChipLabel }
        .buttonStyle(.plain).accessibilityIdentifier("Choose model").accessibilityLabel("Model")
        .accessibilityInputLabels([Text(book.displayedModel?.name ?? book.modelName),Text("Choose model")])
        .accessibilityValue(modelDescription)
    }
    /// While the draft is empty, the reason Send is unavailable reads as the placeholder instead of a caption.
    private var composerPrompt:String {
        if !hasContent, let reason = blockingReason, reason != String(localized:"Choose a model that supports photos") { return reason }
        if book.busy { return duringTurn == "followUp" ? String(localized:"Send after this task") : String(localized:"Add to this task") }
        return String(localized:"Ask Pi")
    }
    private var showsBlockingCaption:Bool { blockingReason != nil && hasContent }
    /// At rest the composer is one row, as in Messages: Add, the field, and the mic (Stop while Pi works). It opens to
    /// two rows, with the model, while you write, once there's something to send, or when the model needs attention.
    private var compactComposer:Bool {
        if writing || modelPresentation != nil || (commandPresentation != nil && focusAfterPicker != nil) { return false }
        if hasContent || dictation.isActive || typeSize.isAccessibilitySize { return false }
        if book.model == nil || book.unavailableModel != nil { return false }
        return !book.configuredProviders.isEmpty
    }
    private var addMenu:some View {
        Menu {
            Section {
                Button("Photo Library", systemImage: "photo.on.rectangle") { pickImage(.library) }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Take Photo", systemImage: "camera") { pickImage(.camera) }
                }
                if VNDocumentCameraViewController.isSupported {
                    Button("Scan Document", systemImage: "doc.viewfinder") { pickImage(.scanner) }
                }
                Button("Sketch",systemImage:"scribble.variable") { pickImage(.sketch) }
                Button("Attach File",systemImage:"paperclip") { rememberFocus(); fileDestination = book.composerID; showFile = true }
            }
            Section {
                if webSearchEnabled { Button("Search the Web",systemImage:"globe") { rememberFocus(); searchPanel = true; commandPresentation = pickerStyle } }
                else if !SearchConfiguration.chosen { Button("Set Up Web Search…",systemImage:"globe") { searchSetup = true } }
                Button("Skills and Commands",systemImage:"command") { rememberFocus(); searchPanel = false; commandPresentation = pickerStyle }
                Button("Snippets…",systemImage:"text.quote") { rememberFocus(); showSnippets = true }
                Button("Try in Parallel…",systemImage:"square.split.2x1") { rememberFocus(); showParallel = true }
            }
        } label: {
            let symbol = Image(systemName:"plus").font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .foregroundStyle(Color.primary)
                .frame(width:circleSize,height:circleSize)
            if #available(iOS 26,*) {
                symbol.glassEffect(.regular.interactive(),in:Circle())
            } else {
                symbol.background(controlSurface,in:Circle())
            }
        }
        .frame(minWidth:44,minHeight:44).contentShape(Circle())
        // A Menu label is drawn in the tint colour unless the tint itself is neutral.
        .tint(Color.primary).menuIndicator(.hidden)
        .accessibilityLabel("Add to Message").accessibilityInputLabels(["Add","Attach","Add to Message"])
    }
    @ViewBuilder private var sendButton:some View {
        if book.busy {
            // A plain Button keeps the glyph visible (a Menu label would be tinted accent-on-accent);
            // the other queueing mode lives in the context menu.
            Button { sendDraft() } label: { sendGlyph }
                .buttonStyle(PocketPress())
                .contextMenu {
                    Button("Add to This Task",systemImage:"arrow.turn.up.right") { sendDraft(mode:"steer") }
                    Button("Send After This Task",systemImage:"text.append") { sendDraft(mode:"followUp") }
                }
                .accessibilityLabel(duringTurn == "followUp" ? "Send After This Task" : "Add to This Task")
                .accessibilityHint(blockingReason ?? String(localized:"Touch and hold for more ways to send."))
                .accessibilityInputLabels(["Send"])
                .keyboardShortcut(.return,modifiers:.command).disabled(!canSend)
        } else {
            Button { sendDraft() } label: { sendGlyph }
                .buttonStyle(PocketPress()).accessibilityLabel("Send message")
                .accessibilityHint(blockingReason ?? String(localized:"Sends your message to Pi."))
                .accessibilityInputLabels(["Send","Send message"])
                .keyboardShortcut(.return,modifiers:.command).disabled(!canSend)
        }
    }
    private func endDictation() {
        dictationOwner = nil
        if dictation.isActive { dictation.stop() }
    }
    /// Dictation: the words stream into the draft after whatever was already typed.
    private var micButton:some View {
        Button {
            if dictation.isActive { endDictation() }
            else {
                // A previous dictation error shouldn't linger once the person tries again.
                if let old = dictation.problem, attachmentIssue[book.composerID] == old { attachmentIssue[book.composerID] = nil }
                dictationBase = draft; lastDictatedDraft = draft
                dictationOwner = book.composerID
                dictation.toggle()
            }
        } label: {
            Image(systemName:dictation.isActive ? "waveform" : "mic")
                .font(.body.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .foregroundStyle(dictation.isActive ? Color.white : Color.primary)
                .symbolEffect(.variableColor.iterative,isActive:dictation.phase == .listening && !reduceMotion)
                .frame(width:circleSize,height:circleSize)
                .background(dictation.isActive ? Color.red : controlSurface,in:Circle())
                .frame(minWidth:44,minHeight:44).contentShape(Circle())
        }.buttonStyle(PocketPress())
         .accessibilityLabel(dictation.isActive ? "Stop Dictation" : "Dictate")
         .accessibilityInputLabels(["Dictate","Microphone"])
         .accessibilityIdentifier("dictate")
    }
    private var stopButton:some View {
        Button { book.stop() } label: {
            ZStack {
                Circle().fill(Color.primary).frame(width:circleSize,height:circleSize)
                if book.stopping { ProgressView().tint(Color(uiColor:.systemBackground)) }
                else { Image(systemName:"stop.fill").font(.body.weight(.bold)).foregroundStyle(Color(uiColor:.systemBackground)) }
            }.frame(minWidth:44,minHeight:44).contentShape(Circle())
        }.buttonStyle(PocketPress()).accessibilityLabel(book.stopping ? "Stopping…" : "Stop")
         .accessibilityInputLabels(["Stop"]).disabled(book.stopping)
         // Command-period, not Escape: Escape is for dismissing things and must never abort a task.
         .keyboardShortcut(".",modifiers:.command)
    }
    private var suggestionRow:some View {
        ScrollView(.horizontal) {
            HStack(spacing:PocketSpacing.small) {
                ForEach(suggestions, id: \.self) { value in
                    Button { insertSuggestion(value) } label: {
                        Text(verbatim:value).font(.subheadline.monospaced()).foregroundStyle(Color.primary).lineLimit(1)
                            .padding(.horizontal,PocketSpacing.control).frame(minHeight:32).background(controlSurface,in:Capsule())
                            .frame(minHeight:44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }.scrollIndicators(.hidden)
    }
    private var composer: some View {
        KeyboardDragSurface(enabled:writing) { composerContents }
            .frame(maxWidth:min(readingWidth,800)).padding(.horizontal,PocketSpacing.section).padding(.bottom,PocketSpacing.small)
    }
    private var extensionDetails: some View {
        NavigationStack {
            List {
                ForEach(book.extensionStatus.keys.sorted(),id:\.self) { key in
                    Section(key) { Text(verbatim:book.extensionStatus[key] ?? "").textSelection(.enabled) }
                }
                ForEach(book.extensionWidgets.keys.sorted(),id:\.self) { key in
                    Section(key) { Text(verbatim:(book.extensionWidgets[key] ?? []).joined(separator:"\n")).textSelection(.enabled) }
                }
            }
            .navigationTitle("Extension Details")
            .toolbar { ToolbarItem(placement:.confirmationAction) { SheetClose { showExtensionDetails = false } } }
        }.presentationDetents([.medium,.large])
    }
    private var composerContents: some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            // A Group, not a stack: absent rows must not leave stack spacing above the text field.
            Group {
                if !suggestions.isEmpty { suggestionRow.transition(.opacity) }
                if !book.extensionStatus.isEmpty || !book.extensionWidgets.isEmpty {
                    Button { showExtensionDetails = true } label: {
                        Label(book.extensionStatus.sorted { $0.key < $1.key }.first?.value ?? String(localized:"Extension Details"),
                              systemImage:"puzzlepiece.extension")
                        .font(.footnote).lineLimit(1).frame(minHeight:44)
                    }.accessibilityHint("Show extension details")
                }
                attachmentStrip
                if let issue = attachmentIssue[book.composerID] { IssueLabel(issue).font(.caption) }
                if showsBlockingCaption, let reason = blockingReason {
                    if attachments.contains(where: \.isPhoto) && book.model?.acceptsImages == false {
                        Button { rememberFocus(); photoModels = true; showModelSheet = true } label: {
                            Label(reason,systemImage:"exclamationmark.circle").font(.caption.weight(.medium))
                                .frame(minHeight:44,alignment:.leading).contentShape(Rectangle())
                        }.accessibilityIdentifier("photo-needs-model")
                    } else { Text(reason).font(.caption).foregroundStyle(.secondary).transition(.opacity) }
                }
            }.padding(.horizontal,composerInset)
            let editorID = book.composerID
            let compact:Bool = compactComposer
            // The field keeps one place in this row in both layouts, so it never loses focus when the layout changes.
            HStack(spacing:PocketSpacing.small) {
                if compact { addMenu.transition(.opacity) }
                ChatDraftField(readText:{ drafts[editorID].text },writeText:{ if dictationOwner != nil { endDictation() }; drafts[editorID].text = $0 },focused:$writing,identity:editorID,
                               prompt:composerPrompt,input:composerFocus,canSend:canSend,maximumHeight:heightClass == .compact ? 96 : typeSize.isAccessibilitySize ? 160 : 192,receive:{ add($0, to: editorID) }, complete: acceptSuggestion, selectionChanged:{ if completion.caret != $0 { completion.caret = $0 } }, submit:{ sendDraft() })
                    .padding(.horizontal,compact ? 0 : composerInset).padding(.top,compact ? 0 : PocketSpacing.tight)
                if compact {
                    Group { if book.busy { stopButton } else { micButton } }.transition(.opacity)
                }
            }
            if !compact {
                if typeSize.isAccessibilitySize { modelChip.padding(.leading,composerInset) }
                HStack(spacing:PocketSpacing.small) {
                    addMenu
                    if !typeSize.isAccessibilitySize { modelChip }
                    Spacer(minLength:0)
                    // The mic stands in for Send until there's something to send, as in Messages.
                    if dictation.isActive || (!hasContent && !book.busy) { micButton.transition(reduceMotion ? .opacity : .scale(scale:0.85).combined(with:.opacity)) }
                    if book.busy { stopButton.transition(reduceMotion ? .opacity : .scale(scale:0.85).combined(with:.opacity)) }
                    if hasContent { sendButton.transition(reduceMotion ? .opacity : .scale(scale:0.85).combined(with:.opacity)) }
                }
                .animation(.pocketLayout(reduceMotion),value:hasContent)
                .animation(.pocketLayout(reduceMotion),value:dictation.isActive)
                .transition(.opacity)
            }
        }.padding(.horizontal,PocketSpacing.control).padding(.vertical,PocketSpacing.small)
        .animation(reduceMotion ? nil : .smooth(duration:0.2),value:compactComposer)
        .pocketSurface(background:surface)
        .overlay { composerOutline }
        .sheet(isPresented:$showExtensionDetails) { extensionDetails }
        .composerPicker(presentation:$modelPresentation,preferred:pickerStyle,largeText:typeSize.isAccessibilitySize,width:pickerWidth,
                        height:460,detent:$modelDetent, onDismiss:{ modelDetent = initialModelDetent; restoreFocus() }) {
                ModelsView(book:book,photosOnly:attachments.contains(where:\.isPhoto))
            }
        .composerPicker(presentation:$commandPresentation,preferred:pickerStyle,largeText:typeSize.isAccessibilitySize,width:pickerWidth,
                        height:searchPanel ? 490 : (book.commands.isEmpty ? 300 : 420),
                        onDismiss:restoreFocus) {
            if searchPanel {
                WebSearchPanel(open:{ link in
                    do { try book.openSource(link); commandPresentation = nil; destination = .browser }
                    catch { book.problem = error.localizedDescription }
                },insert:{ link in composerFocus.insertLink(link,fallback:draftBinding) })
            } else {
                CommandsView(commands:book.commands, loaded:book.commandsLoaded) { command in
                    composerFocus.insert("/" + command.name + " ", fallback: draftBinding, prefix: true); commandPresentation = nil
                }
            }
        }
        .contentShape(RoundedRectangle(cornerRadius:PocketCorner.panel,style:.continuous))
        .task(id:completionToken?.value) { await updateFileSuggestions() }
        .onChange(of:dictation.transcript) { _,heard in
            guard !heard.isEmpty, dictationOwner == book.composerID, draft == lastDictatedDraft else { return }
            lastDictatedDraft = dictationBase.isEmpty ? heard : dictationBase + (dictationBase.hasSuffix(" ") || dictationBase.hasSuffix("\n") ? "" : " ") + heard
            draft = lastDictatedDraft
        }
        .onChange(of:dictation.problem) { _,problem in
            if let problem, dictationOwner == book.composerID { attachmentIssue[book.composerID] = problem }
        }
        .onChange(of:book.composerID) { endDictation() }
        .onChange(of:draft) { _,new in
            if dictation.isActive && new != lastDictatedDraft { endDictation() }
        }
        .haptic(.impact(weight:.light),trigger:dictation.isActive)
        // A message leaving, a new chat, a model change and Pi finishing each have their own feel.
        .haptic(.impact(weight:.light,intensity:0.8),trigger:sentMessages)
        .haptic(.impact(weight:.medium,intensity:1),trigger:newChats)
        .haptic(.selection,trigger:book.model?.id) { old,new in old != nil && new != nil }
        .haptic(.impact(flexibility:.soft,intensity:0.7),trigger:book.busy) { old,new in old && !new && book.runtimeFailure == nil }
        .haptic(.impact, trigger: book.stopping) { _,new in new }
        .animation(.pocketLayout(reduceMotion),value:attachments.count)
        .animation(.pocketLayout(reduceMotion),value:book.busy)
        .animation(.pocketLayout(reduceMotion),value:showsBlockingCaption)
        .animation(.pocketLayout(reduceMotion),value:suggestions.isEmpty)
    }
    private var composerOutline:some View {
        RoundedRectangle(cornerRadius:PocketCorner.panel,style:.continuous)
            .strokeBorder(writing ? inkAccent.opacity(contrast == .increased ? 0.65 : 0.24) : Color.primary.opacity(contrast == .increased ? 0.48 : 0.12),lineWidth:contrast == .increased ? 1.25 : 0.75)
            .animation(.pocketLayout(reduceMotion),value:writing)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// TabView keeps its scroll view when switching sections. Replaying a saved
// row on every appearance jumps to the beginning of a multi-screen reply.
private struct TranscriptRestoration:ViewModifier {
    let key:String?
    let active:Bool
    let restore:() -> Void
    @State private var restored = false
    @State private var previous:String?
    func body(content:Content) -> some View {
        content.onAppear { restoreIfNeeded() }
            .onChange(of:key) { restoreIfNeeded() }
            .onChange(of:active) { restoreIfNeeded() }
    }
    private func restoreIfNeeded() {
        guard active, !restored || previous != key else { return }
        previous = key
        restored = true
        restore()
    }
}

private extension View {
    @ViewBuilder func chatComposerBar<Bar:View>(@ViewBuilder bar:() -> Bar) -> some View {
        if #available(iOS 26,*), UIDevice.current.userInterfaceIdiom == .pad {
            safeAreaBar(edge:.bottom,spacing:0) { bar().background { ComposerFade() } }
        } else {
            // Keep the phone composer mounted as the tab bar reappears.
            safeAreaInset(edge:.bottom,spacing:0) { bar().background { ComposerFade() } }
        }
    }
    @ViewBuilder func chatScroll(followsTail:Binding<Bool>,distant:Binding<Bool>,active:Bool,remember:@escaping () -> Void) -> some View {
        if #available(iOS 18.0, *) {
            defaultScrollAnchor(.bottom,for:.initialOffset)
                .defaultScrollAnchor(.top,for:.alignment)
                .defaultScrollAnchor(followsTail.wrappedValue ? .bottom : nil,for:.sizeChanges)
                .onScrollGeometryChange(for:Bool.self) { geometry in
                    geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height > 80
                } action: { _,far in distant.wrappedValue = far }
                .onScrollPhaseChange { old,new,context in
                    guard active else { return }
                    if new == .interacting { followsTail.wrappedValue = false }
                    if new == .idle && (old == .decelerating || old == .interacting) {
                        // visibleRect includes content behind the composer. Use
                        // the scroll limit, including its actual bottom inset.
                        let g = context.geometry
                        let remaining = g.contentSize.height + g.contentInsets.bottom - g.contentOffset.y - g.containerSize.height
                        followsTail.wrappedValue = remaining < 28
                        if !followsTail.wrappedValue { remember() }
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

/// Messages fade out just above the composer and stay hidden below it, under the tab bar, instead of showing through
/// the gaps at full strength.
private struct ComposerFade:View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    private var backdrop:Color {
        PocketBackground.color.opacity(opaque || contrast == .increased ? 1 : 0.72)
    }
    var body:some View {
        VStack(spacing:0) {
            LinearGradient(colors:[PocketBackground.color.opacity(0),backdrop],startPoint:.top,endPoint:.bottom)
                .frame(height:PocketSpacing.page + PocketSpacing.small)
            backdrop
        }
        .padding(.top,-PocketSpacing.small)
        .ignoresSafeArea(.container,edges:.bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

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
                // Flexible rather than fixed, so the popover can shrink above an on-screen keyboard instead of clipping.
                panel().frame(minWidth:280,idealWidth:width,maxWidth:width,minHeight:180,idealHeight:height,maxHeight:height)
                    .presentationCompactAdaptation(.sheet).onDisappear(perform:onDismiss)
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
                    LabeledContent("Input Tokens",value:(tokens["input"] ?? 0).formatted())
                    LabeledContent("Output Tokens",value:(tokens["output"] ?? 0).formatted())
                }
                if let cost = stats["cost"] as? Double { LabeledContent("Estimated Cost",value:cost.formatted(.currency(code:"USD").precision(.fractionLength(2...6)))) }
                if let used = (stats["contextUsage"] as? [String:Any])?["percent"] as? Double { LabeledContent("Context Used",value:(used/100).formatted(.percent)) }
                if !book.fileChanges.isEmpty {
                    Section("File History") {
                        ForEach(book.fileChanges) { report in
                            NavigationLink {
                                TurnChangesView(report:report,folders:book.folders)
                            } label: {
                                VStack(alignment:.leading) {
                                    Text("^[\(report.files.count) file](inflect: true) changed")
                                    if let date = report.recordedAt {
                                        Text(date,format:.dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Button("Compact Now") { book.send("compact"); dismiss() }.disabled(!book.ready || book.busy || book.lines.isEmpty)
            }.navigationTitle("Chat Info").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } } }
        }
    }
}
