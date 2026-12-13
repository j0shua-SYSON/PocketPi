import SwiftUI

struct LiveCanvas: View {
    let book: Notebook
    let reportDestination:ReportDestination
    let visible: Bool
    @State private var reporting = false
    let chat: () -> Void
    /// Puts a starter request in the chat composer.
    var ask: ((String) -> Void)? = nil
    /// Shown beside the chat on iPad: no navigation bar of its own, with a compact header instead.
    var embedded = false
    var close: (() -> Void)? = nil
    var expand: (() -> Void)? = nil
    @StateObject private var watch = CanvasWatch()
    @State private var handle = CanvasHandle()
    @State private var refresh = 0
    @State private var inspecting = false
    @State private var fullscreen = false
    @State private var pending: CanvasEvent?
    @State private var issue: String?
    @State private var pageError: String?
    @State private var updated = false
    @State private var sent = false
    @State private var copied = false
    @State private var picking = false
    @State private var selection: CanvasPick?
    @State private var request = ""
    @State private var logs: [CanvasLogEntry] = []
    @State private var showConsole = false
    @State private var exportFile: ExportFile?
    @FocusState private var requestFocused: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The page stays loaded while Canvas is off screen; only the file watcher pauses. Removing the web view
    /// whenever the tab or the app went inactive lost form input and scroll position.
    private var directory: URL? { book.canvasDirectory }
    private var active:Bool { visible && phase == .active }
    private var hasPage:Bool { directory != nil && watch.paths.contains("index.html") }
    private var errorCount:Int { logs.filter { $0.level == "error" }.count }

    private enum Status:Equatable { case none, picking, working, updated, sent, copied }
    private var status:Status {
        if picking { return .picking }
        if sent { return .sent }
        if copied { return .copied }
        if book.busy && hasPage { return .working }
        if updated { return .updated }
        return .none
    }
    private struct ExportFile:Identifiable { let url:URL; var id:URL { url } }
    private var starters:[String] {
        [String(localized:"Build a canvas dashboard that summarizes the files in this folder."),
         String(localized:"Make a canvas form I can fill in and send back to you."),
         String(localized:"Chart the numbers from a CSV file in this folder on the canvas.")]
    }

    var body: some View {
        VStack(spacing:0) {
            if embedded { embeddedHeader }
            core
        }
        .toolbar {
            if visible && !embedded {
                ToolbarItem(placement:.primaryAction) { Button("Return to Chat",systemImage:"bubble.left.and.bubble.right",action:chat) }
                if #available(iOS 26,*) { ToolbarSpacer(.fixed,placement:.primaryAction) }
                ToolbarItem(placement:.primaryAction) { optionsMenu }
            }
        }
        .toolbar(fullscreen ? .hidden : .automatic,for:.navigationBar)
        .toolbar(fullscreen ? .hidden : .automatic,for:.tabBar)
        .statusBarHidden(fullscreen)
        .persistentSystemOverlays(fullscreen ? .hidden : .automatic)
        .onChange(of:embedded) { if embedded { fullscreen = false } }
        .overlay(alignment:.topTrailing) {
            if fullscreen {
                Button { setFullscreen(false) } label: {
                    Image(systemName:"arrow.down.right.and.arrow.up.left").font(.body.weight(.semibold)).foregroundStyle(Color.primary)
                        .frame(width:40,height:40).pocketFloatingCircle().frame(width:44,height:44).contentShape(Circle())
                }.buttonStyle(PocketPress()).accessibilityLabel("Exit Full Screen").keyboardShortcut(.cancelAction)
                 .padding(PocketSpacing.control).transition(.opacity)
            }
        }
    }

    private var embeddedHeader: some View {
        HStack(spacing:PocketSpacing.tight) {
            Text("Canvas").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength:0)
            optionsMenu.labelStyle(.iconOnly).frame(width:44,height:44)
            if let close {
                Button("Hide Canvas",systemImage:"xmark",action:close).labelStyle(.iconOnly).frame(width:44,height:44)
            }
        }
        .padding(.leading,PocketSpacing.section).padding(.trailing,PocketSpacing.tight).frame(minHeight:44)
        .background(.bar).overlay(alignment:.bottom) { Divider() }
    }

    private var core: some View {
        panel
            .onChange(of:directory,initial:true) { _,url in pending = nil; issue = nil; pageError = nil; logs = []; picking = false; selection = nil; watch.start(url); if !active { watch.pause() } }
            .onChange(of:active) { _,now in
                if now { watch.resume() } else { watch.pause(); picking = false }
                if !visible {
                    reporting = false
                    fullscreen = false
                    requestFocused = false
                    handle.webView?.endEditing(true)
                }
            }
            .onChange(of:watch.revision) { pageError = nil; picking = false; reporting = false }
            .onChange(of:book.composerID) { pending = nil; selection = nil; picking = false }
            // Release file handles when the scene leaves the hierarchy.
            .onDisappear { watch.pause(); picking = false }
            .haptic(.success,trigger:sent) { _,new in new }
            .haptic(.error,trigger:pageError != nil) { _,new in new }
            .haptic(.selection,trigger:selection) { _,new in new != nil }
            .sheet(isPresented:$inspecting) { if let directory { CanvasSource(directory:directory,paths:watch.paths) } }
            .sheet(isPresented:$showConsole) {
                CanvasConsole(entries:logs,clear:{ logs = [] }) { text in
                    showConsole = false
                    send(CanvasEvent(name:"console",payload:text,isPrompt:true,session:book.composerID,folder:book.currentFolder))
                }
            }
            .sheet(item:$exportFile) { file in ActivitySheet(items:[file.url]).ignoresSafeArea() }
    }

    private var optionsMenu: some View {
        Menu {
            Section {
                Button("Reload",systemImage:"arrow.clockwise",action:reload)
                if embedded {
                    if let expand { Button("Open Full Canvas",systemImage:"arrow.up.left.and.arrow.down.right",action:expand) }
                } else {
                    Button("Full Screen",systemImage:"arrow.up.left.and.arrow.down.right") { setFullscreen(true) }.disabled(!hasPage)
                }
                Button("Point at a Bug",systemImage:"pencil.tip.crop.circle") {
                    selection = nil
                    requestFocused = false
                    handle.webView?.endEditing(true)
                    reporting = true
                }.disabled(!hasPage || picking || reporting).accessibilityIdentifier("report-canvas")
                Button("Select an Element…",systemImage:"cursorarrow.rays") { startPicking() }.disabled(!hasPage || picking || reporting)
            }
            Section {
                Button(errorCount > 0 ? String(localized:"Console (\(errorCount) errors)") : String(localized:"Console"),systemImage:"terminal") { showConsole = true }
                Button("Inspect Source",systemImage:"chevron.left.forwardslash.chevron.right") { inspecting = true }.disabled(watch.paths.isEmpty)
            }
            Section {
                Button("Export PDF",systemImage:"doc.richtext") { exportPDF() }.disabled(!hasPage)
                Button("Export Image",systemImage:"photo") { exportImage() }.disabled(!hasPage)
                if let directory, hasPage {
                    ShareLink(item:directory.appendingPathComponent("index.html")) { Label("Share Page File",systemImage:"square.and.arrow.up") }
                }
            }
        } label: {
            if #available(iOS 26,*) { Label("Canvas Options",systemImage:"ellipsis") } else { Label("Canvas Options",systemImage:"ellipsis.circle") }
        }
    }

    private var panel: some View {
        ZStack {
            if let directory, hasPage {
                CanvasWebView(directory:directory,revision:watch.revision &+ refresh,session:book.composerID,folder:book.currentFolder,
                              receive:{ event in withAnimation(.pocketLayout(reduceMotion)) { pending = event } },
                              failure:{ message in withAnimation(.pocketLayout(reduceMotion)) { issue = message } },
                              pageError:{ message in withAnimation(.pocketLayout(reduceMotion)) { pageError = message } },
                              reloaded:flashUpdated,
                              picking:picking,
                              picked:{ pick in
                                  withAnimation(.pocketLayout(reduceMotion)) { picking = false; selection = pick; request = "" }
                              },
                              logged:{ entry in
                                  logs.append(entry)
                                  if logs.count > 200 { logs.removeFirst(logs.count - 200) }
                              },
                              copied:{ flash(.copied,for:1.4) },
                              handle:handle,
                              active:active)
                    .id(directory)
                    .overlay {
                        ReportPicker(selecting:$reporting,destination:reportDestination,source:"Canvas (.pocketpi/canvas/index.html)") { handle.webView }
                    }
                    .ignoresSafeArea(.container,edges:fullscreen ? .all : [])
            } else { emptyState }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        // Status and cards float over the page; inserting them into the layout resized and re-laid-out the canvas.
        .overlay(alignment:.top) { if !reporting { statusPill.padding(.top,PocketSpacing.small) } }
        .overlay(alignment:.bottom) { if !reporting { cards } }
        .animation(.pocketLayout(reduceMotion),value:status)
    }

    @ViewBuilder private var emptyState: some View {
        ContentUnavailableView {
            Label("Your Canvas",systemImage:"rectangle.on.rectangle")
        } description: {
            Text(watch.paths.isEmpty
                 ? "Ask Pi to build a chart, form or interactive page. It appears here and updates live as Pi edits it."
                 : "The canvas folder has files but no index.html yet. Ask Pi to add one.")
        } actions: {
            if let ask {
                VStack(spacing:PocketSpacing.small) {
                    ForEach(starters,id:\.self) { prompt in
                        Button { ask(prompt) } label: { Text(verbatim:prompt).multilineTextAlignment(.center).frame(maxWidth:320) }
                            .buttonStyle(.bordered)
                    }
                }
            } else {
                Button("Go to Chat",action:chat).buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder private var statusPill: some View {
        switch status {
        case .picking:
            pill {
                Image(systemName:"cursorarrow.rays")
                Text("Tap part of the page to change it")
                Button("Cancel") { picking = false }.font(.footnote.weight(.semibold))
            }
        case .working:
            pill { ProgressView().controlSize(.mini); Text("Pi is working…") }
        case .updated:
            pill { Image(systemName:"arrow.triangle.2.circlepath"); Text("Updated") }
        case .copied:
            pill { Image(systemName:"doc.on.doc"); Text("Copied") }
        case .sent:
            pill {
                Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                Text("Sent to Pi")
                if !embedded { Button("View Chat",action:chat).font(.footnote.weight(.semibold)) }
            }
        case .none:
            EmptyView()
        }
    }
    private func pill<Content:View>(@ViewBuilder _ content:() -> Content) -> some View {
        HStack(spacing:PocketSpacing.small) { content() }
            .font(.footnote.weight(.medium)).padding(.horizontal,PocketSpacing.control).frame(minHeight:34)
            .background(.regularMaterial,in:Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
            .shadow(color:.black.opacity(0.08),radius:6,y:2)
            .transition(reduceMotion ? .opacity : .move(edge:.top).combined(with:.opacity))
            .accessibilityElement(children:.combine)
    }

    @ViewBuilder private var cards: some View {
        VStack(spacing:PocketSpacing.small) {
            if let issue {
                card {
                    HStack(alignment:.firstTextBaseline,spacing:PocketSpacing.small) {
                        IssueLabel(issue)
                        Spacer(minLength:0)
                        Button("Dismiss",systemImage:"xmark") { withAnimation(.pocketLayout(reduceMotion)) { self.issue = nil } }
                            .labelStyle(.iconOnly).foregroundStyle(.secondary).frame(width:44,height:44)
                    }
                    Button("Reload",systemImage:"arrow.clockwise",action:reload).buttonStyle(.bordered)
                }
            }
            if let pick = selection { pickCard(pick) }
            else if let message = pageError, pending == nil { errorCard(message) }
            if let item = pending, selection == nil { eventCard(item) }
        }
        .padding(.horizontal,PocketSpacing.control).padding(.bottom,PocketSpacing.small)
        .frame(maxWidth:560)
    }
    private func card<Content:View>(@ViewBuilder _ content:() -> Content) -> some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) { content() }
            .padding(PocketSpacing.section)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:PocketCorner.panel - 4,style:.continuous))
            .overlay { RoundedRectangle(cornerRadius:PocketCorner.panel - 4,style:.continuous).strokeBorder(Color.primary.opacity(0.08)) }
            .shadow(color:.black.opacity(0.12),radius:12,y:4)
            .transition(reduceMotion ? .opacity : .move(edge:.bottom).combined(with:.opacity))
    }
    private func eventCard(_ item:CanvasEvent) -> some View {
        card {
            Label {
                Text(item.isPrompt ? "Message from the Canvas" : "The canvas sent “\(item.name)”")
            } icon: { Image(systemName:item.isPrompt ? "text.bubble" : "hand.tap") }
            .font(.headline)
            let details = Text(verbatim:display(item)).font(item.isPrompt ? .callout : .callout.monospaced())
                .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
            // Short payloads show in full; long ones scroll within a fixed height.
            ViewThatFits(in:.vertical) { details; ScrollView { details } }.frame(maxHeight:120)
            HStack {
                Button("Dismiss") { withAnimation(.pocketLayout(reduceMotion)) { pending = nil } }
                Spacer()
                Button("Send to Pi") { send(item) }.buttonStyle(.borderedProminent)
            }
        }
    }
    /// After picking: say what should change, and Pi gets the element's selector and markup with the request.
    private func pickCard(_ pick:CanvasPick) -> some View {
        card {
            HStack(alignment:.firstTextBaseline,spacing:PocketSpacing.small) {
                Label("Change This Element",systemImage:"cursorarrow.rays").font(.headline)
                Spacer(minLength:0)
                Button("Pick Again",systemImage:"arrow.uturn.backward") { withAnimation(.pocketLayout(reduceMotion)) { selection = nil; startPicking() } }
                    .labelStyle(.iconOnly).frame(width:44,height:44)
            }
            Text(verbatim:pick.text.isEmpty ? pick.selector : "“" + String(pick.text.prefix(120)) + "”")
                .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            TextField("Describe the change",text:$request,axis:.vertical)
                .lineLimit(1...4).focused($requestFocused).submitLabel(.send)
                .padding(.horizontal,10).padding(.vertical,8)
                .background(PocketFill.inset,in:RoundedRectangle(cornerRadius:PocketCorner.control,style:.continuous))
                .onSubmit(sendPick)
                // A multi-line field inserts Return as text, so treat a typed newline at the end as Send.
                .onChange(of:request) { old,new in
                    guard new.hasSuffix("\n"), new.dropLast() == old else { return }
                    request = old
                    sendPick()
                }
                .task(id:pick.id) { requestFocused = true }
            HStack {
                Button("Cancel") { withAnimation(.pocketLayout(reduceMotion)) { selection = nil } }
                Spacer()
                Button("Send to Pi",action:sendPick).buttonStyle(.borderedProminent)
                    .disabled(request.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }
    }
    private func errorCard(_ message:String) -> some View {
        card {
            HStack(alignment:.firstTextBaseline,spacing:PocketSpacing.small) {
                IssueLabel(String(localized:"This page has an error"))
                Spacer(minLength:0)
                Button("Dismiss",systemImage:"xmark") { withAnimation(.pocketLayout(reduceMotion)) { pageError = nil } }
                    .labelStyle(.iconOnly).foregroundStyle(.secondary).frame(width:44,height:44)
            }
            Text(verbatim:message).font(.footnote.monospaced()).foregroundStyle(.secondary).lineLimit(4).textSelection(.enabled)
            Button("Ask Pi to Fix It",systemImage:"wrench.and.screwdriver") {
                if send(CanvasEvent(name:"error",payload:String(localized:"The canvas page (.pocketpi/canvas/index.html) shows this JavaScript error. Please fix it.\n\(message)"),
                                 isPrompt:true,session:book.composerID,folder:book.currentFolder)) { pageError = nil }
            }.buttonStyle(.borderedProminent)
        }
    }

    /// Event payloads arrive as JSON; show them readably.
    private func display(_ item:CanvasEvent) -> String {
        guard !item.isPrompt, let data = item.payload.data(using:.utf8),
              let value = try? JSONSerialization.jsonObject(with:data,options:.fragmentsAllowed) else { return item.payload }
        if let text = value as? String { return text }
        if value is NSNull { return String(localized:"No details") }
        guard JSONSerialization.isValidJSONObject(value),
              let pretty = try? JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) else { return item.payload }
        return String(decoding:pretty,as:UTF8.self)
    }
    @discardableResult private func send(_ item:CanvasEvent) -> Bool {
        if book.sendCanvasEvent(item) {
            withAnimation(.pocketLayout(reduceMotion)) { pending = nil; issue = nil; sent = true }
            Task { try? await Task.sleep(for:.seconds(3)); withAnimation(.pocketLayout(reduceMotion)) { sent = false } }
            return true
        } else if item.session != book.composerID || item.folder != book.currentFolder {
            issue = String(localized:"This came from a different chat. Open that chat to send it, or dismiss it.")
        } else {
            issue = String(localized:"Pi can’t take a message right now. Try again in a moment.")
        }
        return false
    }
    private func sendPick() {
        guard let pick = selection else { return }
        let change = request.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !change.isEmpty else { return }
        let fence = "```"
        let prompt = String(localized:"In the canvas (.pocketpi/canvas/index.html), change the element matching `\(pick.selector)`.") + "\n"
            + fence + "html\n" + pick.html + "\n" + fence + "\n" + change
        guard send(CanvasEvent(name:"pick",payload:prompt,isPrompt:true,session:book.composerID,folder:book.currentFolder)) else { return }
        withAnimation(.pocketLayout(reduceMotion)) { selection = nil; request = "" }
    }
    private func startPicking() {
        selection = nil; pending = nil
        withAnimation(.pocketLayout(reduceMotion)) { picking = true }
    }
    private func reload() {
        refresh &+= 1; issue = nil; pageError = nil; picking = false
        watch.start(directory)
        if !active { watch.pause() }
    }
    private func flashUpdated() {
        flash(.updated,for:1.6)
        PocketFeedback.announce(String(localized:"Canvas updated"))
    }
    private enum Flash { case updated, copied }
    /// Shows a status pill for a moment.
    private func flash(_ kind:Flash,for seconds:Double) {
        func set(_ value:Bool) {
            switch kind {
            case .updated: updated = value
            case .copied: copied = value
            }
        }
        withAnimation(.pocketLayout(reduceMotion)) { set(true) }
        Task { try? await Task.sleep(for:.seconds(seconds)); withAnimation(.pocketLayout(reduceMotion)) { set(false) } }
    }
    private func setFullscreen(_ value:Bool) {
        withAnimation(.pocketLayout(reduceMotion)) { fullscreen = value }
    }
    private func exportPDF() {
        guard let view = handle.webView else { return }
        view.createPDF { result in
            switch result {
            case .success(let data): share(data,named:"Canvas.pdf")
            case .failure(let error): issue = error.localizedDescription
            }
        }
    }
    private func exportImage() {
        guard let view = handle.webView else { return }
        view.takeSnapshot(with:nil) { image,error in
            if let data = image?.pngData() { share(data,named:"Canvas.png") }
            else { issue = error?.localizedDescription ?? String(localized:"Couldn’t capture the canvas.") }
        }
    }
    private func share(_ data:Data,named name:String) {
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Canvas Export",isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let file = folder.appendingPathComponent(name)
            try data.write(to:file,options:.atomic)
            exportFile = ExportFile(url:file)
        } catch { issue = error.localizedDescription }
    }
}

/// Console output and page errors, newest first, with a way to hand them to Pi.
private struct CanvasConsole: View {
    let entries:[CanvasLogEntry]
    let clear:() -> Void
    let askPi:(String) -> Void
    @Environment(\.dismiss) private var dismiss
    private var transcript:String {
        entries.map { "[" + $0.level + "] " + $0.text }.joined(separator:"\n")
    }
    var body: some View {
        NavigationStack {
            List(entries.reversed()) { entry in
                Label {
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:entry.text).font(.callout.monospaced()).textSelection(.enabled)
                        Text(entry.date,format:.dateTime.hour().minute().second()).font(.caption2).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName:entry.level == "error" ? "xmark.octagon.fill" : entry.level == "warn" ? "exclamationmark.triangle.fill" : "chevron.right")
                        .foregroundStyle(entry.level == "error" ? Color.red : entry.level == "warn" ? Color.orange : Color.secondary)
                }
            }
            .listStyle(.plain)
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView("No Console Output",systemImage:"terminal",description:Text("Messages from console.log and page errors appear here."))
                }
            }
            .navigationTitle("Console").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarLeading) {
                    Menu {
                        Button("Copy All",systemImage:"doc.on.doc") { UIPasteboard.general.string = transcript }
                        Button("Ask Pi About These",systemImage:"bubble.left") {
                            askPi(String(localized:"Here is the console output from the canvas (.pocketpi/canvas/index.html). Please look into any problems.") + "\n" + String(transcript.suffix(6000)))
                        }
                        Button("Clear",systemImage:"trash",role:.destructive,action:clear)
                    } label: { Label("Console Actions",systemImage:"ellipsis.circle") }
                    .disabled(entries.isEmpty)
                }
                ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } }
            }
        }
    }
}

/// The system share sheet for exported files.
private struct ActivitySheet: UIViewControllerRepresentable {
    let items:[Any]
    func makeUIViewController(context:Context) -> UIActivityViewController { UIActivityViewController(activityItems:items,applicationActivities:nil) }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
}

private struct CanvasSource: View {
    let directory: URL
    let paths: [String]
    @State private var path = "index.html"
    @State private var source = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                Picker("File",selection:$path) { ForEach(paths,id:\.self) { Text(verbatim:$0).tag($0) } }.pickerStyle(.menu)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal)
                Divider()
                ScrollView([.horizontal,.vertical]) { Text(verbatim:source).font(.system(.footnote,design:.monospaced)).textSelection(.enabled).padding() }
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }.navigationTitle("Canvas Source").navigationBarTitleDisplayMode(.inline)
             .toolbar {
                 ToolbarItem(placement:.topBarLeading) {
                     CopyAction(title:String(localized:"Copy source")) { UIPasteboard.general.string = source }.disabled(source.isEmpty)
                 }
                 ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } }
             }
                .task(id:path) {
                    let selected = path
                    let value = await Task.detached(priority:.userInitiated) {
                        do {
                            let data = try CanvasFiles(directory:directory).read(selected)
                            guard let text = String(data:data.prefix(256 * 1024),encoding:.utf8) else { return String(localized:"This is a binary file.") }
                            return text + (data.count > 256 * 1024 ? String(localized:"\n… Source preview limited to 256 KiB.") : "")
                        } catch { return error.localizedDescription }
                    }.value
                    if !Task.isCancelled { source = value }
                }
        }
    }
}
