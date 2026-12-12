import SwiftUI

/// Settings or Folders → Secrets: environment variables for Pi and the terminal, kept in the Keychain.
struct SecretsView: View {
    @Bindable var book: Notebook
    @State private var project: [String:String] = [:]
    @State private var shared: [String:String] = [:]
    @State private var editing: SecretDraft?
    @State private var importing = false
    @State private var revealed = Set<String>()
    @State private var problem: String?
    @AppStorage(ProjectSecrets.reviewKey) private var reviewRequired = false
    @State private var loaded = false
    @State private var loadedFolder:UUID?
    @State private var changed = false
    @State private var copied = 0
    /// A secret waiting for confirmation before it's deleted; its value can't be recovered.
    @State private var deleting: (name:String,everyProject:Bool)?
    private var folderName: String { book.folders.first { $0.id == book.currentFolder }?.name ?? String(localized:"PocketPi Files") }

    struct SecretDraft: Identifiable {
        var id = UUID()
        var everyProject: Bool
        var original: String?
        var name = ""
        var value = ""
    }

    var body: some View {
        List {
            if !loaded {
                Section {
                    Text("Unlock the device to read saved secrets.")
                    Button("Try Again") { load() }
                }
            } else {
                if reviewRequired {
                    Section {
                        Button("Enable Saved Secrets") {
                            reviewRequired = false
                            changed = true
                        }
                    } header: { Text("Paused after restore") } footer: {
                        Text("Review restored projects and extensions first. Enabling gives new shells and Pi access to this device’s saved environment variables.")
                    }
                }
                Section {
                    ForEach(project.keys.sorted(),id:\.self) { name in row(name,value:project[name] ?? "",everyProject:false) }
                    Button("Add Secret",systemImage:"plus") { editing = SecretDraft(everyProject:false) }
                        .accessibilityIdentifier("add-secret")
                } header: { Text(verbatim:folderName) } footer: {
                    Text("Pi, the commands it runs, and terminals in this folder see these as environment variables.")
                }
                Section {
                    ForEach(shared.keys.sorted(),id:\.self) { name in row(name,value:shared[name] ?? "",everyProject:true) }
                    Button("Add Secret for All Projects",systemImage:"plus") { editing = SecretDraft(everyProject:true) }
                } header: { Text("All Projects") } footer: {
                    Text("A folder’s own secret replaces one with the same name here.")
                }
                Section {
                    Button("Paste from a .env File…",systemImage:"doc.on.clipboard") { importing = true }
                } footer: {
                    Text("Secrets stay in this device’s Keychain. They aren’t saved in your workspace, chats or backups, so add them again on another device. For HTTPS GitHub remotes, a GITHUB_TOKEN secret is used to sign in.")
                }
                if changed && !reviewRequired {
                    Section {
                        Button("Restart Pi to Use Changes",systemImage:"arrow.clockwise") {
                            book.rpc.reload(continuing:book.sessionPath,in:book.currentFolder)
                            changed = false
                        }
                        .disabled(book.busy)
                    } footer: {
                        Text(book.busy ? "You can restart Pi when the current task finishes." : "Pi reads its environment when it starts. Open terminals keep their old values until you restart the shell.")
                    }
                }
            }
        }
        .navigationTitle("Secrets").navigationBarTitleDisplayMode(.inline)
        .onAppear(perform:load)
        .onChange(of:book.currentFolder) { load() }
        .sheet(item:$editing) { draft in
            SecretEditor(draft:draft,existing:Set((draft.everyProject ? shared : project).keys)) { name,value in
                save(draft,name:name,value:value)
            }
        }
        .sheet(isPresented:$importing) {
            SecretImport { pairs,everyProject in importPairs(pairs,everyProject:everyProject) }
        }
        .confirmationDialog("Delete this secret?",isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting = nil } }),titleVisibility:.visible) {
            Button("Delete Secret",role:.destructive) { if let deleting { remove(deleting.name,everyProject:deleting.everyProject) } }
        } message: { Text("“\(deleting?.name ?? "")” is removed from this device’s Keychain. Its value can’t be recovered.") }
        .alert("Couldn’t save the secret",isPresented:Binding(get:{ problem != nil },set:{ if !$0 { problem = nil } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(verbatim:problem ?? "") }
        .haptic(.success,trigger:copied)
    }

    private func row(_ name:String,value:String,everyProject:Bool) -> some View {
        let key = (everyProject ? "all." : "folder.") + name
        let shown = revealed.contains(key)
        return Button { revealed.formSymmetricDifference([key]) } label: {
            VStack(alignment:.leading,spacing:2) {
                Text(verbatim:name).font(.body.monospaced()).foregroundStyle(Color.primary)
                Text(verbatim:shown ? value : Self.masked(value)).font(.caption.monospaced()).foregroundStyle(Color.secondary)
                    .lineLimit(shown ? 4 : 1).privacySensitive()
            }
            .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(shown ? "Hides the value" : "Shows the value")
        .contextMenu {
            Button("Copy Value",systemImage:"doc.on.doc") { UIPasteboard.general.setItems([["public.utf8-plain-text":value]],options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(120)]); copied += 1 }
            Button("Edit…",systemImage:"pencil") { editing = SecretDraft(everyProject:everyProject,original:name,name:name,value:value) }
            Button("Delete",systemImage:"trash",role:.destructive) { deleting = (name,everyProject) }
        }
        .swipeActions(edge:.trailing) {
            Button("Delete",systemImage:"trash") { deleting = (name,everyProject) }.tint(.red)
            Button("Edit",systemImage:"pencil") { editing = SecretDraft(everyProject:everyProject,original:name,name:name,value:value) }
        }
    }

    /// Dots with the last four characters, enough to tell tokens apart without showing them.
    nonisolated static func masked(_ value:String) -> String {
        value.count >= 12 ? String(repeating:"•",count:8) + value.suffix(4) : String(repeating:"•",count:max(4,min(8,value.count)))
    }

    private func load() {
        changed = false
        loaded = false
        revealed.removeAll()
        editing = nil; importing = false; deleting = nil
        project = [:]; shared = [:]
        let folder = book.currentFolder
        do {
            let local = try ProjectSecrets.read(folder,everyProject:false)
            shared = try ProjectSecrets.read(nil,everyProject:true)
            project = local
            loadedFolder = folder
            loaded = true
        } catch { problem = error.localizedDescription }
    }
    private func write(_ values:[String:String],everyProject:Bool) -> Bool {
        do {
            guard loaded, loadedFolder == book.currentFolder,
                  try ProjectSecrets.read(loadedFolder,everyProject:everyProject) == (everyProject ? shared : project) else {
                throw PocketError("Secrets changed. Reopen Secrets before editing.")
            }
            try ProjectSecrets.save(values,folder:loadedFolder,everyProject:everyProject)
            if everyProject { shared = values } else { project = values }
            changed = true
            return true
        } catch { problem = error.localizedDescription; return false }
    }
    private func save(_ draft:SecretDraft,name:String,value:String) -> Bool {
        var values = draft.everyProject ? shared : project
        if let original = draft.original, original != name { values.removeValue(forKey:original) }
        values[name] = value
        return write(values,everyProject:draft.everyProject)
    }
    private func remove(_ name:String,everyProject:Bool) {
        var values = everyProject ? shared : project
        values.removeValue(forKey:name)
        _ = write(values,everyProject:everyProject)
    }
    private func importPairs(_ pairs:[(String,String)],everyProject:Bool) -> Bool {
        var values = everyProject ? shared : project
        for (name,value) in pairs { values[name] = value }
        return write(values,everyProject:everyProject)
    }
}

private struct SecretEditor: View {
    let draft: SecretsView.SecretDraft
    let existing: Set<String>
    let save: (String,String) -> Bool
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var value = ""
    @State private var reveal = false
    @FocusState private var focus: Field?
    private enum Field { case name, value }
    private var trimmedName: String { name.trimmingCharacters(in:.whitespaces) }
    private var issue: String? {
        if trimmedName.isEmpty { return nil }
        if trimmedName != draft.original && existing.contains(trimmedName) { return String(localized:"A secret with this name already exists.") }
        return ProjectSecrets.problem(name:trimmedName,value:value)
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("NAME",text:$name).font(.body.monospaced())
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .focused($focus,equals:.name).submitLabel(.next).onSubmit { focus = .value }
                        .accessibilityLabel("Name")
                    Group {
                        if reveal { TextField("Value",text:$value,axis:.vertical) } else { SecureField("Value",text:$value) }
                    }
                    .font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus,equals:.value)
                    Toggle("Show Value",isOn:$reveal)
                    PasteButton(payloadType:String.self) { if let pasted = $0.first { value = pasted.trimmingCharacters(in:.whitespacesAndNewlines) } }
                } footer: {
                    if let issue { IssueLabel(issue) }
                    else { Text(draft.everyProject ? "Available in every project." : "Available in this folder only.") }
                }
            }
            .alert("Couldn’t save changes",isPresented:$saveFailed) {
                Button("OK",role:.cancel) {}
            } message: { Text("Check that this device is unlocked and the secrets haven’t changed.") }
            .navigationTitle(draft.original == nil ? "New Secret" : "Edit Secret").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Save") { if save(trimmedName,value) { dismiss() } else { saveFailed = true } }
                        .disabled(trimmedName.isEmpty || issue != nil)
                }
            }
            .onAppear {
                name = draft.name; value = draft.value
                focus = draft.original == nil ? .name : .value
            }
        }
    }
}

private struct SecretImport: View {
    let apply: ([(String,String)],Bool) -> Bool
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var everyProject = false
    private var parsed: [(String,String)] { ProjectSecrets.parse(text) }
    private var valid: [(String,String)] { parsed.filter { ProjectSecrets.problem(name:$0.0,value:$0.1) == nil } }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text:$text).font(.callout.monospaced()).frame(minHeight:160)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityLabel("Lines like NAME=value")
                    PasteButton(payloadType:String.self) { if let pasted = $0.first { text = pasted } }
                } footer: { Text("One NAME=value per line. Comments and export prefixes are ignored.") }
                Section {
                    Picker("Add To",selection:$everyProject) {
                        Text("This Folder").tag(false)
                        Text("All Projects").tag(true)
                    }.pickerStyle(.segmented)
                }
                if !parsed.isEmpty {
                    Section("Found") {
                        ForEach(Array(parsed.enumerated()),id:\.offset) { _,pair in
                            let issue = ProjectSecrets.problem(name:pair.0,value:pair.1)
                            HStack {
                                Text(verbatim:pair.0).font(.body.monospaced())
                                Spacer()
                                if let issue { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(Color(uiColor:.systemOrange)).accessibilityLabel(issue) }
                                else { Text(verbatim:SecretsView.masked(pair.1)).font(.caption.monospaced()).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
            .alert("Couldn’t save changes",isPresented:$saveFailed) {
                Button("OK",role:.cancel) {}
            } message: { Text("Check that this device is unlocked and the secrets haven’t changed.") }
            .navigationTitle("Paste Secrets").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button(valid.isEmpty ? "Add" : "Add \(valid.count)") { if apply(valid,everyProject) { dismiss() } else { saveFailed = true } }.disabled(valid.isEmpty)
                }
            }
        }
    }
}
