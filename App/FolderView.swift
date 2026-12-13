import SwiftUI
import UniformTypeIdentifiers

/// A value path lets the window unwind the entire folder hierarchy when the
/// user changes sections, including view-based pushes above Source Control.
enum FolderRoute: Hashable {
    case instructions(URL), sourceControl, secrets
}

struct FolderView: View {
    let instructionDrafts: InstructionDrafts
    @Bindable var book:Notebook
    @ObservedObject var terminals:WindowTerminals
    @State private var picking = false
    @State private var selectionPending:String?
    @State private var browsing = false
    @State private var renewing: UUID?
    @State private var removing:MountedFolder?
    @State private var creatingProject = false
    @State private var setupScript:URL?
    /// The open folder's files, or nil while it can't be reached (so Browse and Instructions never fall back to another folder).
    private var currentRoot:URL? {
        guard book.unavailableFolder == nil else { return nil }
        return book.currentFolder == nil ? book.rpc.workspace.documents : book.folders.first { $0.id == book.currentFolder }?.resolvedURL
    }
    /// The open folder's path in the Linux guest.
    private var piRoot:String { book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace" }
    /// From the editor: close the browser and put the question in the chat's composer.
    private func askPi(_ text:String) {
        browsing = false
        AppRoutes.shared.append(.draft(text))
    }
    private var currentName:String { book.folders.first { $0.id == book.currentFolder }?.name ?? String(localized:"PocketPi Files") }

    var body: some View {
        List {
            Section {
                folderRow(String(localized:"PocketPi Files"),detail:String(localized:"On this device"),icon:"internaldrive",id:nil)
                ForEach(book.folders) { entry in
                    folderRow(entry.name,detail:entry.accessIssue ?? location(of:entry),connecting:entry.connecting,
                              icon:entry.needsAccess ? "folder.badge.questionmark" : "folder",id:entry.id,needsAccess:entry.needsAccess)
                        .contextMenu {
                            if entry.needsAccess { Button("Reconnect…",systemImage:"arrow.triangle.2.circlepath") { renewing = entry.id; picking = true } }
                            Button("Copy Linux Path",systemImage:"doc.on.doc") { UIPasteboard.general.string = entry.point }
                            Divider()
                            Button("Remove…",systemImage:"minus.circle",role:.destructive) { removing = entry }
                                .disabled(book.currentFolder == entry.id)
                        }
                        .swipeActions(edge:.trailing,allowsFullSwipe:false) {
                            if book.currentFolder != entry.id {
                                Button("Remove",systemImage:"minus.circle") { removing = entry }.tint(.red)
                            }
                        }
                }
                Button { creatingProject = true } label: {
                    Label { Text("New Project…").foregroundStyle(Color.primary) } icon: { Image(systemName:"plus.rectangle.on.folder") }
                        .contentShape(Rectangle())
                }
                .disabled(!book.canChangeConfiguration || selectionPending != nil)
                .accessibilityIdentifier("new-project")
            } header: { Text("Working Folder") } footer: {
                Text("Pi reads and edits files in the folder you choose, and each folder keeps its own chats.")
            }
            Section {
                Button { browsing = true } label: { actionLabel("Browse Files",symbol:"doc.text.magnifyingglass") }
                    .disabled(currentRoot == nil)
                NavigationLink(value:currentRoot.map(FolderRoute.instructions)) {
                    actionLabel("Folder Instructions",symbol:"doc.badge.gearshape")
                }.disabled(currentRoot == nil).accessibilityIdentifier("folder-instructions")
                if let root = currentRoot, let script = ProjectSetup.script(in:root) {
                    Button { setupScript = script } label: {
                        actionLabel(ProjectSetup.isCurrent(script,folder:book.currentFolder) ? "Run Setup Script Again" : "Run Setup Script",symbol:"wrench.and.screwdriver")
                    }.accessibilityIdentifier("run-setup")
                }
                NavigationLink(value:FolderRoute.sourceControl) { actionLabel("Source Control",symbol:"arrow.triangle.branch") }
                    .disabled(currentRoot == nil).accessibilityIdentifier("source-control")
                NavigationLink(value:FolderRoute.secrets) { actionLabel("Secrets",symbol:"key.horizontal") }
                    .accessibilityIdentifier("folder-secrets")
            } header: { Text(currentName) }
        }
        .navigationDestination(for:FolderRoute.self) { route in
            switch route {
            case .instructions(let root): InstructionsEditor(directory:root,drafts:instructionDrafts)
            case .sourceControl: SourceControlView(book:book)
            case .secrets: SecretsView(book:book)
            }
        }
        .refreshable {
            book.rpc.retryFolders()
            let end = Date().addingTimeInterval(10)
            repeat { try? await Task.sleep(for:.milliseconds(250)) } while book.folders.contains(where:\.connecting) && Date() < end
        }
        // The checkmark moves when the folder does, whether or not Pi itself can start there.
        .onChange(of:book.currentFolder) { _,_ in selectionPending = nil }
        .onChange(of:book.folderError) { _,error in if error != nil { selectionPending = nil } }
        .sheet(isPresented:$browsing) {
            if let root = currentRoot {
                let title = root == book.rpc.workspace.documents ? String(localized:"PocketPi Files") : currentName
                NavigationStack {
                    WorkspaceDirectory(kind:.browse,url:root,root:root,copying:false,openFiles:{},paste:{ _ in },select:{ _ in },piRoot:piRoot,ask:askPi).navigationTitle(title)
                        .navigationBarTitleDisplayMode(.inline)
                        .navigationDestination(for:URL.self) { url in
                            WorkspaceDirectory(kind:.browse,url:url,root:root,copying:false,openFiles:{},paste:{ _ in },select:{ _ in },piRoot:piRoot,ask:askPi)
                                .navigationTitle(url.lastPathComponent).navigationBarTitleDisplayMode(.inline)
                        }
                        .toolbar { ToolbarItem(placement:.topBarTrailing) { SheetClose { browsing = false } } }
                }
            }
        }
        .sheet(isPresented:Binding(get:{ setupScript != nil },set:{ if !$0 { setupScript = nil } })) {
            if let setupScript { ProjectSetupView(book:book,script:setupScript) }
        }
        .sheet(isPresented:$creatingProject) {
            NewProjectView(root:book.rpc.workspace.documents) { folder in
                // A project in PocketPi Files becomes the working folder right away.
                selectionPending = folder.lastPathComponent
                book.rpc.editFolders { folders in
                    try folders.add(folder)
                    DispatchQueue.main.async { selectionPending = nil }
                }
            }
        }
        .safeAreaInset(edge:.top,spacing:0) { status }
        .navigationTitle("Folders").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement:.primaryAction) {
                Button("Add Folder",systemImage:"plus") { renewing = nil; picking = true }
                    .disabled(!book.canChangeConfiguration).accessibilityIdentifier("add-folder")
            }
        }
        .confirmationDialog("Remove this folder?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { entry in
            Button("Remove Folder",role:.destructive) { terminals.close(entry.id) { book.rpc.editFolders { try $0.remove(entry.id) } } }
            Button("Cancel",role:.cancel) {}
        } message: { entry in Text("Files in “\(entry.name)” stay where they are. Connect the same folder again to reopen its chats.") }
        .workspacePicker(isPresented:$picking,kind:renewing == nil ? .folder : .reconnect,root:book.rpc.workspace.documents) { document in
            selectionPending = document.url.lastPathComponent
            let id = renewing
            book.rpc.editFolders { folders in
                try withExtendedLifetime(document) { try folders.add(document.url, renewing:id) }
                DispatchQueue.main.async { selectionPending = nil }
            }
        }
    }

    /// One banner at a time, in order of importance, with a real background so rows never show through.
    @ViewBuilder private var status:some View {
        if let failure = book.runtimeFailure, !book.workspaceReady {
            VStack(alignment:.leading,spacing:PocketSpacing.small) {
                IssueLabel(failure.message)
                if failure.canRetry { Button("Try Again",action:book.retryRuntime).buttonStyle(.borderedProminent) }
            }.font(.callout).noticeBanner()
        } else if let error = book.folderError {
            HStack(spacing:PocketSpacing.small) {
                IssueLabel(error)
                Spacer(minLength:0)
                Button("Dismiss",systemImage:"xmark") { book.folderError = nil }.labelStyle(.iconOnly).foregroundStyle(.secondary).frame(width:44,height:44)
            }.font(.callout).noticeBanner(vertical:0)
        } else if let name = selectionPending {
            HStack(spacing:PocketSpacing.small) { ProgressView().controlSize(.small); Text("Opening “\(name)”…") }
                .font(.callout).foregroundStyle(.secondary).noticeBanner()
        } else if !book.workspaceReady {
            DelayedProgress("Opening folders…",inline:true).font(.callout).foregroundStyle(.secondary).noticeBanner()
        } else if !book.canChangeConfiguration && book.busy {
            Label("You can change folders when Pi finishes this task.",systemImage:"clock").font(.callout).foregroundStyle(.secondary).noticeBanner()
        }
    }

    /// Where a connected folder lives, in the words the Files app uses.
    private func location(of entry:MountedFolder) -> String? {
        guard let parent = entry.resolvedURL?.deletingLastPathComponent() else { return nil }
        let name = parent.lastPathComponent
        switch name {
        case "com~apple~CloudDocs","Mobile Documents": return String(localized:"iCloud Drive")
        case "File Provider Storage","Documents","": return nil
        default: return name
        }
    }
    private func actionLabel(_ title:LocalizedStringKey,symbol:String) -> some View {
        Label { Text(title).foregroundStyle(Color.primary) } icon: { Image(systemName:symbol) }
    }
    private func folderRow(_ name:String,detail:String? = nil,connecting:Bool = false, icon:String, id:UUID?, needsAccess:Bool = false) -> some View {
        let selected = book.currentFolder == id
        return Button {
            if needsAccess { renewing = id; picking = true }
            else if !selected { selectionPending = name; book.rpc.editFolders { try $0.select(id) } }
        } label: {
            HStack(spacing:PocketSpacing.control) {
                Label {
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:name).foregroundStyle(Color.primary)
                        if let detail { Text(verbatim:detail).font(.caption).foregroundStyle(Color.secondary).lineLimit(2) }
                    }
                } icon: { Image(systemName:icon).foregroundStyle(needsAccess ? Color.orange : Color.accentColor) }
                Spacer(minLength:PocketSpacing.small)
                if connecting { ProgressView().controlSize(.small) }
                else if needsAccess { Text("Reconnect").font(.subheadline.weight(.medium)).foregroundStyle(.tint) }
                else if selected { Image(systemName:"checkmark").fontWeight(.semibold).foregroundStyle(.tint).accessibilityHidden(true) }
            }.contentShape(Rectangle())
        }
        .disabled(!book.canChangeConfiguration || connecting || selectionPending != nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(needsAccess ? String(localized:"Choose the folder again in Files to reconnect it.") : selected ? "" : String(localized:"Makes this the working folder. Pi restarts there."))
        .accessibilityIdentifier("working-folder-" + (id?.uuidString ?? "workspace"))
    }
}
