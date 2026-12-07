import SwiftUI
import UniformTypeIdentifiers
import QuickLook

enum WorkspaceSelectionKind {
    case attachment, folder, models, browse, reconnect, archive

    var title: String {
        switch self {
        case .attachment: "Attach File"
        case .folder: "Add Folder…"
        case .reconnect: "Reconnect Folder"
        case .browse: "Files"
        case .models: "Import Provider File"
        case .archive: "Choose Backup Archive"
        }
    }
    var selectsFolder:Bool { self == .folder || self == .reconnect }
    var type: UTType {
        switch self {
        case .attachment,.browse: .item
        case .folder,.reconnect: .folder
        case .models: .json
        case .archive: .data
        }
    }
}

extension View {
    func workspacePicker(isPresented:Binding<Bool>,kind:WorkspaceSelectionKind,root:URL,onDismiss:@escaping () -> Void = {},picked:@escaping (PickedDocument) -> Void) -> some View {
        modifier(WorkspacePickerPresentation(showWorkspace:isPresented,kind:kind,root:root,onDismiss:onDismiss,picked:picked))
    }
}

private struct WorkspacePickerPresentation:ViewModifier {
    @Binding var showWorkspace:Bool
    let kind:WorkspaceSelectionKind
    let root:URL
    let onDismiss:() -> Void
    let picked:(PickedDocument) -> Void
    @State private var browseAfterDismiss = false
    @State private var request:UUID?
    @StateObject private var selection = FilesSelection()

    func body(content:Content) -> some View {
        content.background {
            FilesPresenter(selection:selection,request:request,kind:kind,root:root) { document in
                request = nil
                if let document { document.forEach(picked); onDismiss() } else { showWorkspace = true }
            }.frame(width:0,height:0)
        }
        .sheet(isPresented:$showWorkspace,onDismiss:{
            if browseAfterDismiss {
                browseAfterDismiss = false
                request = UUID()
            } else { onDismiss() }
        }) {
            WorkspacePicker(kind:kind,root:root,openFiles:{
                browseAfterDismiss = true
                showWorkspace = false
            },picked:picked)
        }
    }
}

private struct FilesPresenter:UIViewControllerRepresentable {
    let selection:FilesSelection
    let request:UUID?
    let kind:WorkspaceSelectionKind
    let root:URL
    let finished:([PickedDocument]?) -> Void
    func makeUIViewController(context:Context) -> Host { Host() }
    func updateUIViewController(_ host:Host,context:Context) {
        host.owner = self
        guard request != nil else { return }
        DispatchQueue.main.async { [weak host] in host?.showRequestedPicker() }
    }
    final class Host:UIViewController {
        var owner:FilesPresenter?
        private var retryPending = false
        override func viewDidAppear(_ animated:Bool) {
            super.viewDidAppear(animated)
            showRequestedPicker()
        }
        func showRequestedPicker() {
            guard let owner, let id = owner.request, owner.selection.canPresent(id),
                  isViewLoaded, view.window != nil else { return }
            var ancestor:UIViewController? = self
            while let controller = ancestor {
                if controller.presentedViewController != nil || controller.isBeingDismissed || controller.isBeingPresented {
                    retryWhenAvailable()
                    return
                }
                ancestor = controller.parent
            }
            owner.selection.present(id,from:self,kind:owner.kind,root:owner.root,finished:owner.finished)
        }
        private func retryWhenAvailable() {
            guard !retryPending else { return }
            retryPending = true
            DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self] in
                self?.retryPending = false
                self?.showRequestedPicker()
            }
        }
    }
}

@MainActor private final class FilesSelection:NSObject,ObservableObject,UIDocumentPickerDelegate,UIAdaptivePresentationControllerDelegate {
    private var lastRequest:UUID?
    private var active:UIDocumentPickerViewController?
    private var inPlace = false
    private var finished:(([PickedDocument]?) -> Void)?

    func canPresent(_ id:UUID) -> Bool { id != lastRequest && active == nil }

    func present(_ id:UUID,from host:UIViewController,kind:WorkspaceSelectionKind,root:URL,finished:@escaping ([PickedDocument]?) -> Void) {
        guard canPresent(id) else { return }
        // UIKit can defer attaching its presentingViewController until after present() returns.
        lastRequest = id
        inPlace = true
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:[kind.type],asCopy:!inPlace)
        self.finished = finished
        active = picker
        picker.delegate = self
        picker.allowsMultipleSelection = kind == .attachment
        picker.shouldShowFileExtensions = true
        picker.directoryURL = root
        picker.presentationController?.delegate = self
        host.present(picker,animated:true)
    }
    func documentPicker(_ picker:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
        guard picker === active else { return }
        // Acquire the grant while the system is delivering the selection.
        complete(urls.map { PickedDocument($0,inPlace:inPlace) })
    }
    func documentPickerWasCancelled(_ picker:UIDocumentPickerViewController) {
        if picker === active { complete(nil) }
    }
    func presentationControllerDidDismiss(_ controller:UIPresentationController) {
        if controller.presentedViewController === active { complete(nil) }
    }
    private func complete(_ document:[PickedDocument]?) {
        let callback = finished
        active = nil
        finished = nil
        callback?(document)
    }
}

private struct WorkspacePicker: View {
    let kind: WorkspaceSelectionKind
    let root: URL
    let openFiles:() -> Void
    let picked: (PickedDocument) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [URL] = []
    @State private var copyID:UUID?
    @State private var progress:Progress?
    @State private var copyTask = UIBackgroundTaskIdentifier.invalid
    private var copying:Bool { copyID != nil }
    @State private var importError:String?
    @State private var selectingFiles = false
    @State private var selectedFiles: [URL] = []

    var body: some View {
        NavigationStack(path: $path) {
            directory(root)
                .navigationDestination(for: URL.self) { directory($0) }
        }
        .interactiveDismissDisabled(copying)
        .onDisappear { cancelCopy() }
        .alert("Couldn’t import from Files",isPresented:Binding(get:{ importError != nil },set:{ if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
    }

    private func directory(_ url: URL) -> some View {
        WorkspaceDirectory(kind: kind, url: url, root: root, copying:copying,openFiles:openFiles,paste:paste,selectedFiles: selectingFiles ? Set(selectedFiles) : nil,select: { url in
            if selectingFiles {
                if selectedFiles.contains(url) { selectedFiles.removeAll { $0 == url } } else { selectedFiles.append(url) }
            } else { finish(PickedDocument(url)) }
        })
        .disabled(copying)
        .safeAreaInset(edge:.bottom) {
            if let progress { HStack { ProgressView(progress); Button("Cancel Import") { cancelCopy() } }.padding().background(.bar) }
        }
        .navigationTitle(url == root ? kind.title : url.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if kind == .attachment {
                ToolbarItem(placement:.confirmationAction) {
                    if selectingFiles {
                        Button("Attach (\(selectedFiles.count))") { selectedFiles.forEach { record($0); picked(PickedDocument($0)) }; dismiss() }
                            .disabled(selectedFiles.isEmpty)
                    } else { Button("Select") { selectingFiles = true } }
                }
            }
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancelCopy(); dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }
    private func record(_ url:URL) {
        guard !kind.selectsFolder,let part = Folders.workspacePath(url,root:root) else { return }
        let key = "recentFiles." + root.path
        let old = UserDefaults.standard.stringArray(forKey:key) ?? []
        UserDefaults.standard.set(Array(([part]+old.filter { $0 != part }).prefix(6)),forKey:key)
    }
    private func finish(_ document: PickedDocument) {
        record(document.url)
        picked(document)
        dismiss()
    }
    private func paste(_ providers:[NSItemProvider]) {
        guard !copying else { return }
        guard providers.count == 1, let provider = providers.first else {
            importError = "Copy one item at a time in Files."
            return
        }
        let id = UUID()
        copyID = id
        copyTask = UIApplication.shared.beginBackgroundTask(withName:"Import from Files") { cancelCopy() }
        progress = FilesImport.load(provider,type:kind.type) { result in
            DispatchQueue.main.async {
                guard copyID == id else { return }
                copyID = nil
                progress = nil
                endCopyTask()
                do {
                    let document = try result.get()
                    finish(kind.selectsFolder ? try FilesImport.installFolder(document,in:root) : document)
                } catch { importError = error.localizedDescription }
            }
        }
    }
    private func endCopyTask() {
        if copyTask != .invalid { UIApplication.shared.endBackgroundTask(copyTask); copyTask = .invalid }
    }
    private func cancelCopy() {
        endCopyTask()
        copyID = nil
        progress?.cancel()
        progress = nil
    }
}

struct WorkspaceDirectory: View {
    struct Entry: Identifiable {
        let url: URL
        let folder: Bool
        let size:Int
        let modified:Date?
        var id: URL { url }
    }
    let kind: WorkspaceSelectionKind
    let url: URL
    let root: URL
    let copying:Bool
    let openFiles: () -> Void
    let paste:([NSItemProvider]) -> Void
    var selectedFiles: Set<URL>?
    let select: (URL) -> Void
    @State private var query = ""
    @AppStorage("workspaceFileSort") private var sort = "name"
    @State private var preview:URL?
    @State private var entries: [Entry]?
    @State private var matches:[Entry] = []
    @State private var recentFiles:[Entry] = []
    @State private var searching = false
    private func shown(_ all:[Entry]) -> [Entry] {
        all.filter { query.isEmpty || $0.url.lastPathComponent.localizedStandardContains(query) }.sorted { lhs,rhs in
            if lhs.folder != rhs.folder { return lhs.folder }
            if sort == "recent" && lhs.modified != rhs.modified { return (lhs.modified ?? .distantPast) > (rhs.modified ?? .distantPast) }
            if sort == "size" && lhs.size != rhs.size { return lhs.size > rhs.size }
            return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
        }
    }
    @State private var error: String?

    var body: some View {
        List {
            if url == root && kind != .browse {
                Section {
                    Button("Browse in Files", systemImage: "folder", action: openFiles)
                } footer: {
                    Text("For iCloud Drive and other locations. Files you move into PocketPi appear below.")
                }
                Section {
                    if copying { DelayedProgress("Copying from Files…") }
                    else {
                        PasteButton(supportedContentTypes:[.fileURL,kind.type],payloadAction:paste)
                            .accessibilityIdentifier("paste-from-files")
                    }
                } header: {
                    Text("Import a copy")
                } footer: {
                    Text(kind.selectsFolder ? "Copy a folder in the Files app, then paste it here. Pi will work in a separate copy saved in PocketPi." : "Copy a file in the Files app, then paste it here.")
                }
            }
            if query.isEmpty && url == root && !kind.selectsFolder && !recentFiles.isEmpty {
                Section("Recently opened") {
                    ForEach(recentFiles) { entry in
                        Button { if kind == .browse { preview = entry.url } else { select(entry.url) } } label: { Label(entry.url.lastPathComponent,systemImage:"clock") }
                        .buttonStyle(.plain)
                    }
                }
            }
            Section(url == root ? (root == Workspace().documents ? "PocketPi Files" : root.lastPathComponent) : "") {
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await load() } }
                } else if let entries {
                    if entries.isEmpty { Text(kind.selectsFolder ? "No subfolders. You can use this folder." : kind == .models ? "No JSON files or folders here." : "This folder is empty.").foregroundStyle(.secondary) }
                    if !query.isEmpty && searching { DelayedProgress("Searching files…") }
                    if !query.isEmpty && !searching && matches.isEmpty { ContentUnavailableView.search(text:query) }
                    ForEach(shown(query.isEmpty ? entries : matches)) { entry in
                        if entry.folder {
                            NavigationLink(value: entry.url) { Label(entry.url.lastPathComponent, systemImage: "folder") }
                                .accessibilityValue(String(localized:"Folder")).accessibilityIdentifier("workspace-item-" + entry.url.lastPathComponent)
                        } else {
                            Button { if kind == .browse { preview = entry.url } else { select(entry.url) } } label: {
                                HStack {
                                    VStack(alignment:.leading,spacing:2) {
                                        Label(entry.url.lastPathComponent,systemImage:"doc").foregroundStyle(.primary)
                                        Text(ByteCountFormatter.string(fromByteCount:Int64(entry.size),countStyle:.file) + (entry.modified.map { " · " + $0.formatted(date:.abbreviated,time:.omitted) } ?? "")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let selectedFiles { Spacer(); Image(systemName:selectedFiles.contains(entry.url) ? "checkmark.circle.fill" : "circle").accessibilityHidden(true) }
                                }
                            }.buttonStyle(.plain).accessibilityValue(String(localized:"File")).contextMenu {
                                Button("Preview",systemImage:"eye") { preview = entry.url }
                                ShareLink(item:entry.url)
                            }.accessibilityAddTraits(selectedFiles?.contains(entry.url) == true ? .isSelected : [])
                                .accessibilityIdentifier("workspace-item-" + entry.url.lastPathComponent)
                        }
                    }
                } else { DelayedProgress("Loading workspace…") }
            }
        }
        .toolbar {
            if kind.selectsFolder && (url != root || kind == .reconnect) {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use This Folder") { select(url) }.disabled(entries == nil || error != nil)
                }
            }
        }
        .searchable(text:$query,prompt:"Search files")
        .quickLookPreview($preview)
        .toolbar { ToolbarItem(placement:.secondaryAction) { Picker("Sort files",selection:$sort) { Text("Name").tag("name"); Text("Recently modified").tag("recent"); Text("Size").tag("size") } } }
        .task(id:query) { await search() }
        .task(id: url) { await load() }
        .refreshable { await load() }
    }

    private func search() async {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        matches = []
        guard !term.isEmpty else { searching = false; return }
        searching = true
        do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        let base = url, kind = kind
        let scan = Task.detached(priority:.utility) { () -> [Entry] in
            let keys:Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]
            let iterator = FileManager.default.enumerator(at:base,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles,.skipsPackageDescendants])
            var result:[Entry] = []
            while !Task.isCancelled,let item = iterator?.nextObject() as? URL {
                guard let value = try? item.resourceValues(forKeys:keys),value.isSymbolicLink != true,
                      item != Workspace().documents.appendingPathComponent("Attachments",isDirectory:true) else { iterator?.skipDescendants(); continue }
                guard item.lastPathComponent.localizedStandardContains(term) else { continue }
                let folder = value.isDirectory == true
                if !folder && (kind.selectsFolder || value.isRegularFile != true || (kind == .models && item.pathExtension.lowercased() != "json")) { continue }
                result.append(Entry(url:item,folder:folder,size:value.fileSize ?? 0,modified:value.contentModificationDate))
            }
            return result
        }
        let result = await withTaskCancellationHandler(operation:{ await scan.value },onCancel:{ scan.cancel() })
        guard !Task.isCancelled,term == query.trimmingCharacters(in:.whitespacesAndNewlines) else { return }
        matches = result; searching = false
    }

    private func load() async {
        let directory = url, base = root, selection = kind
        do {
            let result = try await Task.detached(priority: .userInitiated) { () -> [Entry] in
                guard Folders.workspacePath(directory, root: base) != nil else {
                    throw PocketError(String(localized:"This folder has moved outside the PocketPi workspace."))
                }
                let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey,.fileSizeKey,.contentModificationDateKey]
                let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),options:[.skipsHiddenFiles])
                let rows = urls.compactMap { item -> Entry? in
                    if directory == Workspace().documents && item.lastPathComponent == "Attachments" { return nil }
                    guard let values = try? item.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
                    if values.isDirectory == true { return Entry(url:item,folder:true,size:0,modified:values.contentModificationDate) }
                    guard !selection.selectsFolder, values.isRegularFile == true else { return nil }
                    if selection == .models && values.contentType?.conforms(to: .json) != true && item.pathExtension.lowercased() != "json" { return nil }
                    return Entry(url:item,folder:false,size:values.fileSize ?? 0,modified:values.contentModificationDate)
                }
                return rows.sorted { left, right in
                    if left.folder != right.folder { return left.folder }
                    return left.url.lastPathComponent.localizedStandardCompare(right.url.lastPathComponent) == .orderedAscending
                }
            }.value
            guard !Task.isCancelled else { return }
            entries = result
            let selections = UserDefaults.standard.stringArray(forKey:"recentFiles." + base.path) ?? []
            recentFiles = selections.compactMap { part in
                let file = base.appendingPathComponent(part)
                guard Folders.workspacePath(file,root:base) == part,
                      (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true,
                      selection != .models || file.pathExtension.lowercased() == "json" else { return nil }
                return Entry(url:file,folder:false,size:0,modified:nil)
            }
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}
