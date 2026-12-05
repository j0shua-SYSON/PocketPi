import SwiftUI
import UniformTypeIdentifiers

struct PocketView: View {
    @EnvironmentObject var book: Notebook
    @State private var draft = ""
    @State private var showModels = false
    @State private var shell = false
    @State private var column: NavigationSplitViewColumn = .detail
    @State private var dialogText = ""
    @FocusState private var writing: Bool
    var body: some View {
        NavigationSplitView(preferredCompactColumn:$column) {
            List {
                ForEach(book.sessions) { session in
                    Button {
                        book.send("switch_session", ["sessionPath":session.id]); column = .detail
                    } label: {
                        VStack(alignment:.leading) {
                            Text(session.name).lineLimit(2)
                            Text(session.date, style:.date).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay { if book.sessions.isEmpty { ContentUnavailableView("No saved sessions",systemImage:"text.bubble") } }
            .navigationTitle("Sessions")
            .disabled(!book.ready || book.busy)
            .toolbar { Button("New session",systemImage:"square.and.pencil") { book.send("new_session"); column = .detail }.disabled(!book.ready || book.busy) }
        } detail: {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment:.leading, spacing:20) {
                        if book.lines.isEmpty && book.draftReply.isEmpty {
                            ContentUnavailableView {
                                Label(book.ready ? "Ask Pi" : book.status, systemImage:"terminal")
                            } description: {
                                Text(book.ready ? "Work with files in On My iPhone or On My iPad → PocketPi." : (book.canConfigure ? "Open Models to add a Pi provider or import models.json." : "Opening your local Linux workspace."))
                            }
                        }
                        ForEach(book.lines) { line in
                            VStack(alignment:.leading,spacing:5) {
                                Text(line.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Text(verbatim:line.text).font(line.code ? .system(.body,design:.monospaced) : .body)
                                    .textSelection(.enabled)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }
                        if !book.draftReply.isEmpty { Text(verbatim:book.draftReply).textSelection(.enabled) }
                        if book.busy { ProgressView().accessibilityLabel("Pi is working") }
                        Color.clear.frame(height:1).id("bottom")
                    }.frame(maxWidth:780).padding().frame(maxWidth:.infinity)
                }
                .onChange(of:book.lines.count) { proxy.scrollTo("bottom",anchor:.bottom) }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("PocketPi").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.primaryAction) {
                    Button { showModels = true } label: { Label(book.model?.name ?? "Models",systemImage:"cpu") }
                        .accessibilityLabel("Choose model")
                }
                ToolbarItem(placement:.topBarTrailing) {
                    Menu {
                        Button(shell ? "Message Pi" : "Shell command", systemImage:"terminal") { shell.toggle() }
                        Button("New session",systemImage:"square.and.pencil") { book.send("new_session") }
                            .keyboardShortcut("n")
                    } label: { Label("Conversation actions",systemImage:"ellipsis.circle") }
                    .disabled(!book.ready || book.busy)
                }
            }
            .safeAreaInset(edge:.bottom) {
                HStack(alignment:.bottom) {
                    TextField(shell ? "Shell command…" : (book.busy ? "Steer Pi…" : "Message Pi…"), text:$draft, axis:.vertical)
                        .lineLimit(1...7).textFieldStyle(.roundedBorder).focused($writing)
                        .autocorrectionDisabled(shell).textInputAutocapitalization(shell ? .never : .sentences)
                        .accessibilityIdentifier("composer")
                    if book.busy {
                        Button("Stop",systemImage:"stop.circle") { book.send("abort") }
                            .labelStyle(.iconOnly).frame(minWidth:44,minHeight:44)
                    }
                    Button {
                        if shell { book.send("bash", ["command":draft]) } else { book.submit(draft) }
                        draft = ""; writing = false
                    } label: { Image(systemName:"arrow.up.circle.fill").font(.title) }
                        .frame(minWidth:44,minHeight:44).accessibilityLabel("Send message")
                        .disabled(!book.ready || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(.return,modifiers:.command)
                }.frame(maxWidth:780).padding(.horizontal).padding(.vertical,6).frame(maxWidth:.infinity).background(.bar)
            }
        }
        .task { book.start() }
        .sheet(isPresented:$showModels) { ModelsView(book:book) }
        .sheet(item:$book.dialog) { dialog in
            NavigationStack {
                Form {
                    if !dialog.message.isEmpty { Text(dialog.message) }
                    if dialog.method == "select" {
                        ForEach(dialog.options,id:\.self) { choice in Button(choice) { book.reply(dialog, ["value":choice]) } }
                    } else if dialog.method == "confirm" {
                        Button("Confirm") { book.reply(dialog, ["confirmed":true]) }
                    } else {
                        TextField("Response",text:$dialogText,axis:.vertical)
                        Button("Submit") { book.reply(dialog, ["value":dialogText]); dialogText = "" }
                    }
                }.navigationTitle(dialog.title).toolbar { Button("Cancel") { book.reply(dialog, ["cancelled":true]) } }
            }.interactiveDismissDisabled()
        }
        .alert("PocketPi",isPresented:Binding(get:{ book.problem != nil },set:{ if !$0 {book.problem = nil} })) {
            Button("OK") { book.problem = nil }
        } message: { Text(book.problem ?? "") }
    }
}

private struct ModelsView: View {
    @ObservedObject var book: Notebook
    @Environment(\.dismiss) var dismiss
    @State private var provider = "anthropic"
    @State private var key = ""
    @State private var search = ""
    @State private var feedback = ""
    @State private var importing = false
    var body: some View {
        NavigationStack {
            List {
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
            }.navigationTitle("Models").searchable(text:$search)
                .toolbar { Button("Done") { dismiss() } }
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
                    } catch { feedback = error.localizedDescription }
                }
        }
    }
}
