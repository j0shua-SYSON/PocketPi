import SwiftUI
import UniformTypeIdentifiers

struct FolderView: View {
    @Bindable var book:Notebook
    @ObservedObject var terminals:WindowTerminals
    @State private var picking = false
    @State private var selectionPending:String?
    @State private var browsing = false
    @State private var renewing: UUID?
    @State private var removing:MountedFolder?
    var body: some View {
            List {
                Section {
                    folderRow("PocketPi Files", icon:"internaldrive", id:nil)
                    ForEach(book.folders) { entry in
                        folderRow(entry.name,detail:entry.accessIssue ?? entry.resolvedURL?.deletingLastPathComponent().lastPathComponent,connecting:entry.connecting,icon:entry.needsAccess ? "folder.badge.questionmark" : "folder",id:entry.id, needsAccess:entry.needsAccess)
                            .contextMenu {
                                Text(entry.point)
                                Button("Copy Folder Path",systemImage:"doc.on.doc") { UIPasteboard.general.string = entry.point }
                                if book.currentFolder != entry.id { Button("Remove",role:.destructive) { removing = entry } }
                            }
                            .swipeActions(edge:.trailing,allowsFullSwipe:false) {
                                if book.currentFolder != entry.id {
                                    Button("Remove",role:.destructive) { removing = entry }
                                }
                            }
                    }
                    Button("Add Folder…",systemImage:"folder.badge.plus") { renewing = nil; picking = true }.disabled(!book.canChangeConfiguration)
                } header: { Text("Working folder") } footer: {
                    Text("Pi reads and edits files in the selected folder. You can reconnect a folder later to reopen its chats.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button("Browse Files",systemImage:"folder") { browsing = true }.disabled(book.unavailableFolder != nil)
                    NavigationLink("Folder Instructions") {
                        InstructionsEditor(directory:book.folders.first { $0.id == book.currentFolder }?.resolvedURL ?? book.rpc.workspace.documents)
                    }
                }
            }
            .refreshable { book.rpc.retryFolders() }
            .onChange(of:book.ready) { _,ready in if ready { selectionPending = nil } }
            .onChange(of:book.folderError) { _,error in if error != nil { selectionPending = nil } }
            .sheet(isPresented:$browsing) {
                let root = book.folders.first { $0.id == book.currentFolder }?.resolvedURL ?? book.rpc.workspace.documents
                NavigationStack {
                    WorkspaceDirectory(kind:.browse,url:root,root:root,copying:false,openFiles:{},paste:{ _ in },select:{ _ in }).navigationTitle(root.lastPathComponent)
                        .navigationDestination(for:URL.self) { url in WorkspaceDirectory(kind:.browse,url:url,root:root,copying:false,openFiles:{},paste:{ _ in },select:{ _ in }).navigationTitle(url.lastPathComponent) }
                        .toolbar { SheetClose { browsing = false } }
                }
            }
            .safeAreaInset(edge:.top) {
                if let failure = book.runtimeFailure, !book.workspaceReady { ContentUnavailableView { Label("Couldn’t open folders",systemImage:"folder.badge.questionmark") } description: { Text(failure.message) } actions: { if failure.canRetry { Button("Restart Pi",action:book.retryRuntime) } } }
                else if let error = book.folderError { IssueLabel(error) }
                else if let name = selectionPending { ProgressView("Opening " + name + "…") }
                else if !book.workspaceReady { DelayedProgress("Opening folders…") }
                else if !book.canChangeConfiguration { Text(book.busy ? "Folder changes are available after this task." : book.status).font(.callout) }
            }
            .navigationTitle("Folders").navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Remove this folder?",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { entry in
                Button("Remove",role:.destructive) { terminals.close(entry.id) { book.rpc.editFolders { try $0.remove(entry.id) } } }
                Button("Cancel",role:.cancel) {}
            } message: { entry in Text("Files in " + entry.name + " stay in place. Connect the same folder again to reopen its chats.") }
            .workspacePicker(isPresented:$picking,kind:renewing == nil ? .folder : .reconnect,root:book.rpc.workspace.documents) { document in
                selectionPending = document.url.lastPathComponent
                let id = renewing
                book.rpc.editFolders { folders in
                    try withExtendedLifetime(document) { try folders.add(document.url, renewing:id) }
                    DispatchQueue.main.async { selectionPending = nil }
                }
            }
    }
    private func folderRow(_ name:String,detail:String? = nil,connecting:Bool = false, icon:String, id:UUID?, needsAccess:Bool = false) -> some View {
        Button {
            if needsAccess { renewing = id; picking = true }
            else if book.currentFolder != id { selectionPending = name; book.rpc.editFolders { try $0.select(id) } }
        } label: {
            HStack {
                VStack(alignment:.leading) { Label(name,systemImage:icon).foregroundStyle(.primary); if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) } }
                if connecting { ProgressView().controlSize(.small) }
                Spacer()
                if needsAccess { Text("Reconnect").font(.subheadline).foregroundStyle(.secondary) }
                if book.currentFolder == id { Image(systemName:"checkmark").accessibilityHidden(true) }
            }
        }
        .buttonStyle(.plain).contentShape(Rectangle())
        .disabled(!book.canChangeConfiguration || connecting || selectionPending != nil)
        .accessibilityAddTraits(book.currentFolder == id ? .isSelected : [])
        .accessibilityIdentifier("working-folder-" + (id?.uuidString ?? "workspace"))
    }
}
