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

private enum Destination: String, CaseIterable {
    case chat = "Chat", browser = "Browser", folders = "Folders"

    var symbol: String {
        switch self {
        case .chat: return "bubble.left.and.bubble.right"
        case .browser: return "safari"
        case .folders: return "folder"
        }
    }
}

private struct ConversationView: View {
    @ObservedObject var book: Notebook
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var windowSize = CGSize(width:768,height:900)
    @State private var destination = Destination.chat
    @State private var visibility: NavigationSplitViewVisibility = .all
    @ScaledMetric(relativeTo:.body) private var readingWidth: CGFloat = 680
    @State private var draft = ""
    @State private var search = ""
    @State private var showModels = false
    @State private var shell = false
    @State private var column: NavigationSplitViewColumn = .detail
    @State private var dialogText = ""
    @State private var showCommands = false
    @State private var showPhoto = false
    @State private var showFile = false
    @State private var photoItem: PhotosPickerItem?
    @State private var photoData: Data?
    @FocusState private var writing: Bool
    private var activeFolder: String { book.folders.first(where: { $0.id == book.currentFolder })?.name ?? "PocketPi" }
    private var usePopover: Bool { widthClass == .regular && !typeSize.isAccessibilitySize }
    private var pickerWidth: CGFloat { min(392,max(260,windowSize.width-48)) }
    private var shortRequest: Dialog? {
        book.dialog.flatMap { ["confirm","input"].contains($0.method) ? $0 : nil }
    }
    var body: some View {
        Group {
            if widthClass == .regular {
                NavigationSplitView(columnVisibility:$visibility,preferredCompactColumn:$column) {
                    sidebar.navigationSplitViewColumnWidth(min:220,ideal:270,max:335)
                } detail: {
                    switch destination {
                    case .chat: conversation
                    case .browser: BrowserView(browser:book.browser)
                    case .folders: FolderView(book:book)
                    }
                }.navigationSplitViewStyle(.balanced)
            } else {
                TabView(selection:$destination) {
                    NavigationSplitView(preferredCompactColumn:$column) { sidebar } detail: { conversation }
                        .tabItem { Label("Chat",systemImage:Destination.chat.symbol) }.tag(Destination.chat)
                    BrowserView(browser:book.browser)
                        .tabItem { Label("Browser",systemImage:Destination.browser.symbol) }.tag(Destination.browser)
                    FolderView(book:book)
                        .tabItem { Label("Folders",systemImage:Destination.folders.symbol) }.tag(Destination.folders)
                }
            }
        }
        .background {
            GeometryReader { geometry in
                Color.clear.onChange(of:geometry.size,initial:true) { windowSize = geometry.size }
            }
        }
        .photosPicker(isPresented:$showPhoto, selection:$photoItem, matching:.images)
        .task(id:photoItem) {
            guard let photoItem else { return }
            do {
                guard let data = try await photoItem.loadTransferable(type:Data.self) else { throw PocketError("The photo could not be loaded.") }
                let resized = try await Task.detached { try ComposerInputs.photo(data) }.value
                try Task.checkCancellation()
                photoData = resized
            } catch { if !Task.isCancelled { book.problem=error.localizedDescription } }
        }
        .fileImporter(isPresented:$showFile,allowedContentTypes:[.item]) { result in
            Task {
                do {
                    let url = try result.get()
                    let path = try await Task.detached { try ComposerInputs.importFile(url) }.value
                    draft += (draft.isEmpty ? "" : "\n") + path
                } catch { if (error as NSError).code != NSUserCancelledError { book.problem = error.localizedDescription } }
            }
        }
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
            } else { Button("OK") { book.problem = nil } }
        } message: { Text(shortRequest?.message ?? book.problem ?? "") }
    }
    private var sidebar: some View {
        List {
            if widthClass == .regular {
                Section {
                    ForEach(Destination.allCases,id:\.self) { item in
                        Button {
                            destination = item
                            writing = false
                        } label: {
                            Label(item.rawValue,systemImage:item.symbol)
                                .foregroundStyle(item == destination ? Color.accentColor : .primary)
                        }
                        .accessibilityAddTraits(item == destination ? .isSelected : [])
                    }
                }
            }
            Section("Recents") {
                ForEach(book.sessions.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { session in
                    Button {
                        book.send("switch_session",["sessionPath":session.id]); destination = .chat; column = .detail
                    } label: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(session.name).lineLimit(2).foregroundStyle(.primary)
                            Text(session.date,style:.date).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if book.sessions.isEmpty { Text("No conversations yet").foregroundStyle(.secondary) }
            }
        }.listStyle(.sidebar).navigationTitle("PocketPi")
        .searchable(text:$search,prompt:"Find a conversation")
        .toolbar { Button("New chat",systemImage:"square.and.pencil") { newChat() }.keyboardShortcut("n",modifiers:.command).disabled(!book.ready || book.busy) }
    }
    private var conversation: some View {
        ZStack {
            if book.lines.isEmpty && book.draftReply.isEmpty {
                VStack(spacing:16) {
                    PiMark().frame(width:43,height:43)
                    Text(book.ready ? "What are we building?" : book.status)
                        .font(.system(.title,design:.serif).weight(.semibold)).multilineTextAlignment(.center)
                    if !book.ready && book.canConfigure {
                        Button("Connect a provider") { showModels = true }.buttonStyle(.bordered)
                    } else if !book.ready { ProgressView().controlSize(.small) }
                }.padding().frame(maxWidth:420)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:22) {
                            ForEach(book.lines) { line in TranscriptLine(line:line) }
                            if !book.draftReply.isEmpty { Text(verbatim:book.draftReply).textSelection(.enabled) }
                            if book.busy { ProgressView().accessibilityLabel("Pi is working") }
                            Color.clear.frame(height:1).id("bottom")
                        }.frame(maxWidth:min(readingWidth,800)).padding(20).frame(maxWidth:.infinity)
                    }.scrollDismissesKeyboard(.interactively)
                    .onChange(of:book.lines.count) {
                        withAnimation(reduceMotion ? nil : .easeOut(duration:0.2)) { proxy.scrollTo("bottom",anchor:.bottom) }
                    }
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(Color(uiColor:.systemBackground))
        .navigationTitle(activeFolder).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement:.primaryAction) { actions } }
        .safeAreaInset(edge:.bottom) { composer }
        .toolbar(writing ? .hidden : .visible, for:.tabBar)
    }
    private func newChat() {
        book.send("new_session"); destination = .chat; column = .detail; draft = ""; shell = false
    }
    private var actions: some View {
        Menu {
            Button(shell ? "Message Pi" : "Shell command",systemImage:"terminal") { shell.toggle() }
            Button("Models",systemImage:"cpu") { showModels = true }
            Button("New chat",systemImage:"square.and.pencil") { newChat() }.disabled(!book.ready || book.busy)
        } label: { Image(systemName:"ellipsis.circle") }.accessibilityLabel("Conversation actions")
    }
    private var composer: some View {
        VStack(alignment:.leading,spacing:5) {
            if let photoData, let image = UIImage(data:photoData) {
                HStack {
                    Image(uiImage:image).resizable().scaledToFill().frame(width:42,height:42).clipShape(RoundedRectangle(cornerRadius:8))
                    Button("Remove photo",systemImage:"xmark.circle.fill") { self.photoData=nil; photoItem=nil }.labelStyle(.iconOnly)
                }.padding(.horizontal,8)
                    .transition(reduceMotion ? .identity : .opacity.combined(with:.move(edge:.bottom)))
            }
            TextField(shell ? "Shell command" : (book.busy ? "Steer Pi" : "Ask Pi"),text:$draft,axis:.vertical)
                .focused($writing).lineLimit(1...7).font(.body).padding(.horizontal,8).padding(.top,5)
                .autocorrectionDisabled(shell).textInputAutocapitalization(shell ? .never : .sentences)
                .accessibilityIdentifier("composer")
            HStack(spacing:6) {
                Menu {
                    Button("Photo",systemImage:"photo") { showPhoto=true }.disabled(book.model?.acceptsImages != true || shell)
                    Button("File",systemImage:"doc") { showFile=true }.disabled(shell)
                    Button("Skills and commands",systemImage:"command") { showCommands=true }.disabled(shell)
                } label: { Image(systemName:"plus.circle").font(.title2).frame(minWidth:44,minHeight:44) }
                .accessibilityLabel("Add to message")
                .composerPicker(isPresented:$showCommands,anchored:usePopover,largeText:typeSize.isAccessibilitySize,width:pickerWidth,
                                height:min(book.commands.isEmpty ? 300 : 420,max(240,windowSize.height-80))) {
                    CommandsView(commands:book.commands) { command in
                        draft = "/" + command.name + " "; showCommands = false; writing = true
                    }
                }
                Button { showModels = true } label: {
                    HStack(spacing:5) { Text(book.model?.name ?? "Models").lineLimit(1); Image(systemName:"chevron.down").font(.caption2) }
                }.buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityLabel("Choose model")
                .composerPicker(isPresented:$showModels,anchored:usePopover,largeText:typeSize.isAccessibilitySize,width:pickerWidth,
                                height:min(460,max(240,windowSize.height-80))) { ModelsView(book:book) }
                if shell { Label("Shell",systemImage:"terminal").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if book.busy { Button("Stop",systemImage:"stop.fill") { book.send("abort") }.labelStyle(.iconOnly).frame(minWidth:44,minHeight:44) }
                Button {
                    if shell { book.send("bash",["command":draft]) } else { book.submit(draft,photo:photoData); photoData=nil; photoItem=nil }
                    draft = ""; writing = false
                } label: { Image(systemName:"arrow.up.circle.fill").font(.title).frame(minWidth:44,minHeight:44) }
                    .accessibilityLabel("Send message")
                    .keyboardShortcut(.return,modifiers:.command)
                    .disabled(!book.ready || (draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && (photoData == nil || shell))
                              || (photoData != nil && !shell && book.model?.acceptsImages != true))
            }
        }.padding(.horizontal,9).padding(.vertical,5)
        .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:23,style:.continuous))
        .overlay { RoundedRectangle(cornerRadius:23,style:.continuous).strokeBorder(.quaternary) }
        .frame(maxWidth:min(readingWidth,800)).padding(.horizontal,12).padding(.bottom,6)
        .animation(reduceMotion ? nil : .spring(response:0.26,dampingFraction:0.9),value:photoData != nil)
        .animation(reduceMotion ? nil : .easeOut(duration:0.2),value:book.busy)
    }
}

private struct TranscriptLine: View {
    let line: Line
    var body: some View {
        if line.title == "You" {
            HStack { Spacer(minLength:28)
                Text(verbatim:line.text).textSelection(.enabled).padding(.horizontal,14).padding(.vertical,10)
                    .background(.quaternary,in:RoundedRectangle(cornerRadius:17,style:.continuous))
            }
        } else if line.code {
            VStack(alignment:.leading,spacing:7) {
                Label(line.title,systemImage:"terminal").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(verbatim:line.text).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
            }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:14))
        } else {
            let body = (try? AttributedString(markdown:line.text,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(line.text)
            Text(body).lineSpacing(3).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
}

private extension View {
    @ViewBuilder
    func composerPicker<Panel:View>(isPresented:Binding<Bool>,anchored:Bool,largeText:Bool,width:CGFloat,height:CGFloat,
                                    @ViewBuilder panel:@escaping () -> Panel) -> some View {
        if anchored {
            popover(isPresented:isPresented,attachmentAnchor:.rect(.bounds),arrowEdge:.bottom) {
                panel().frame(width:width,height:height)
            }
        } else {
            sheet(isPresented:isPresented) {
                panel().presentationDetents(largeText ? [.large] : [.medium,.large]).presentationDragIndicator(.visible)
            }
        }
    }
}

private struct ModelsView: View {
    @ObservedObject var book: Notebook
    @Environment(\.dismiss) var dismiss
    @State private var search = ""
    var body: some View {
        NavigationStack {
            List {
                if book.effortLevels.count > 1 {
                    Section {
                        Picker("Thinking effort",selection:Binding(get:{book.effort},set:{book.send("set_thinking_level",["level":$0])})) {
                            ForEach(book.effortLevels,id:\.self) { Text($0.capitalized).tag($0) }
                        }.pickerStyle(.navigationLink).disabled(book.busy)
                    }
                }
                if !book.models.isEmpty {
                    Section("Available models") {
                        ForEach(book.models.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) }) { choice in
                            Button {
                                book.select(choice); dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment:.leading) {
                                        Text(choice.name)
                                        Text(choice.provider).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if book.model == choice { Image(systemName:"checkmark").accessibilityLabel("Selected") }
                                }
                            }.disabled(book.busy).accessibilityIdentifier("model-" + choice.id)
                        }
                    }
                }
                NavigationLink {
                    ProviderSettingsView(book:book)
                } label: {
                    Label(book.models.isEmpty ? "Connect a provider" : "Manage providers",systemImage:"key")
                }
            }.navigationTitle("Models").navigationBarTitleDisplayMode(.inline)
                .searchable(text:$search,prompt:"Search models")
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}

private struct ProviderSettingsView: View {
    @ObservedObject var book: Notebook
    @State private var provider = "anthropic"
    @State private var key = ""
    @State private var feedback = ""
    @State private var importing = false
    var body: some View {
        Form {
            Section {
                TextField("Pi provider ID",text:$provider).autocorrectionDisabled().textInputAutocapitalization(.never)
                SecureField("API key",text:$key).textInputAutocapitalization(.never)
                Button("Save API key") {
                    do { try book.saveCredential(provider:provider.trimmingCharacters(in:.whitespaces),key:key); key = ""; feedback = "Pi is reloading its models." }
                    catch { feedback = error.localizedDescription }
                }.disabled(!book.canConfigure || book.busy || provider.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || key.isEmpty)
                if !feedback.isEmpty { Text(feedback).foregroundStyle(.secondary) }
            } header: { Text("Connect an API provider") } footer: {
                Text("Use a Pi provider ID such as anthropic, openai, google, or openrouter. The selected provider receives the conversation and tool results.")
            }
            Section {
                Button("Import models.json",systemImage:"square.and.arrow.down") { importing = true }
                    .disabled(!book.canConfigure || book.busy)
            } footer: { Text("Use Pi’s models.json format for custom providers and compatible endpoints.") }
        }.navigationTitle("Providers").navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented:$importing, allowedContentTypes:[.json]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let config = try Data(contentsOf:url)
                    let json = try JSONSerialization.jsonObject(with:config) as? [String:Any]
                    guard json?["providers"] is [String:Any] else { throw PocketError("Choose a Pi models.json file with a providers object.") }
                    try config.write(to:book.rpc.workspace.state.appendingPathComponent("models.json"),options:[.atomic,.completeFileProtection])
                    book.reloadConfiguration()
                    feedback = "Pi is reloading its models."
                } catch { if (error as NSError).code != NSUserCancelledError { feedback = error.localizedDescription } }
            }
    }
}
