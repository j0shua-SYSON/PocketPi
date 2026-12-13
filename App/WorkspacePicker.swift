import SwiftUI
import UniformTypeIdentifiers
import QuickLook

enum WorkspaceSelectionKind {
    case attachment, folder, models, browse, reconnect, archive
    /// The backup destination: a folder outside PocketPi, such as one in iCloud Drive.
    case backupFolder

    var title: String {
        switch self {
        case .attachment: "Attach File"
        case .folder: "Add Folder…"
        case .reconnect: "Reconnect Folder"
        case .browse: "Files"
        case .models: "Import Provider File"
        case .archive: "Choose Backup Archive"
        case .backupFolder: "Choose Backup Folder"
        }
    }
    var selectsFolder:Bool { self == .folder || self == .reconnect || self == .backupFolder }
    /// Opens the Files app's picker straight away, without the PocketPi Files list: backups must go to a folder
    /// outside PocketPi, so nothing in that list, a copied folder or a pasted one could be used.
    var opensFilesDirectly:Bool { self == .backupFolder }
    var type: UTType {
        switch self {
        case .attachment,.browse: .item
        case .folder,.reconnect,.backupFolder: .folder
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
    @State private var copyAfterDismiss = false
    @State private var request:UUID?
    @State private var copying = false
    @State private var importError:String?
    @StateObject private var selection = FilesSelection()

    func body(content:Content) -> some View {
        content.background {
            FilesPresenter(selection:selection,request:request,copy:copying,kind:kind,root:root) { documents in
                request = nil
                // Cancelling Files returns to the PocketPi list, unless Files was opened directly.
                guard let documents else {
                    if kind.opensFilesDirectly { onDismiss() } else { showWorkspace = true }
                    return
                }
                do {
                    // A folder Files copied in becomes a folder in PocketPi Files, then it's used like any other.
                    var results = documents
                    if copying && kind.selectsFolder { results = try documents.map { try FilesImport.installFolder($0,in:root) } }
                    results.forEach(picked)
                    onDismiss()
                } catch {
                    importError = error.localizedDescription
                    if !kind.opensFilesDirectly { showWorkspace = true }
                }
            }.frame(width:0,height:0)
        }
        .onChange(of:showWorkspace,initial:true) { _,show in
            // Open the Files picker in place of the sheet, and turn the binding off so the button works again.
            guard show, kind.opensFilesDirectly else { return }
            showWorkspace = false
            copying = false
            request = UUID()
        }
        .sheet(isPresented:Binding(get:{ showWorkspace && !kind.opensFilesDirectly },set:{ showWorkspace = $0 }),onDismiss:{
            if browseAfterDismiss || copyAfterDismiss {
                copying = copyAfterDismiss
                browseAfterDismiss = false; copyAfterDismiss = false
                request = UUID()
            } else { onDismiss() }
        }) {
            WorkspacePicker(kind:kind,root:root,openFiles:{
                browseAfterDismiss = true
                showWorkspace = false
            },copyFiles:kind == .folder ? {
                copyAfterDismiss = true
                showWorkspace = false
            } : nil,picked:picked)
        }
        .alert("Couldn’t import from Files",isPresented:Binding(get:{ importError != nil },set:{ if !$0 { importError = nil } })) {
            Button("OK",role:.cancel) {}
        } message: { Text(verbatim:importError ?? "") }
    }
}

private struct FilesPresenter:UIViewControllerRepresentable {
    let selection:FilesSelection
    let request:UUID?
    let copy:Bool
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
            owner.selection.present(id,from:self,kind:owner.kind,copy:owner.copy,finished:owner.finished)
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

    func present(_ id:UUID,from host:UIViewController,kind:WorkspaceSelectionKind,copy:Bool,finished:@escaping ([PickedDocument]?) -> Void) {
        guard canPresent(id) else { return }
        // UIKit can defer attaching its presentingViewController until after present() returns.
        lastRequest = id
        // Only a folder Pi works in has to be opened in place. Files are copied in: opening in place needs Files to
        // grant this app lasting access, which re-signed builds (enterprise, ad hoc, sideloaded) can be refused,
        // leaving Open and taps in the picker doing nothing.
        inPlace = kind.selectsFolder && !copy
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:[kind.type],asCopy:!inPlace)
        self.finished = finished
        active = picker
        picker.delegate = self
        picker.allowsMultipleSelection = kind == .attachment
        picker.shouldShowFileExtensions = true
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
    let copyFiles:(() -> Void)?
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
        WorkspaceDirectory(kind: kind, url: url, root: root, copying:copying,openFiles:openFiles,copyFiles:copyFiles,paste:paste,selectedFiles: selectingFiles ? Set(selectedFiles) : nil,select: { url in
            if selectingFiles {
                if selectedFiles.contains(url) { selectedFiles.removeAll { $0 == url } } else { selectedFiles.append(url) }
            } else { finish(PickedDocument(url)) }
        })
        .disabled(copying)
        .safeAreaInset(edge:.bottom,spacing:0) {
            if let progress {
                HStack(spacing:PocketSpacing.control) {
                    ProgressView(progress).frame(maxWidth:.infinity)
                    Button("Cancel Import",role:.cancel) { cancelCopy() }.buttonStyle(.bordered)
                }.noticeBanner()
            }
        }
        .navigationTitle(selectingFiles && !selectedFiles.isEmpty ? String(localized:"\(selectedFiles.count) Selected") : url == root ? kind.title : url.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if kind == .attachment {
                ToolbarItem(placement:.confirmationAction) {
                    if selectingFiles {
                        Button("Attach") { selectedFiles.forEach { record($0); picked(PickedDocument($0)) }; dismiss() }
                            .disabled(selectedFiles.isEmpty)
                    } else { Button("Select") { selectingFiles = true } }
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                // In selection mode Cancel leaves selection first, like the Files app.
                Button("Cancel") {
                    if selectingFiles { selectingFiles = false; selectedFiles = [] } else { cancelCopy(); dismiss() }
                }.keyboardShortcut(.cancelAction)
            }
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
    /// Folders only: Files copies the folder in, for when it won't open one in place.
    var copyFiles: (() -> Void)? = nil
    let paste:([NSItemProvider]) -> Void
    var selectedFiles: Set<URL>?
    let select: (URL) -> Void
    /// Browsing only: the folder's path in the Linux guest, and where Ask Pi About This sends its draft.
    var piRoot: String? = nil
    var ask: ((String) -> Void)? = nil
    @State private var editing: URL?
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

    private var rootName:String { root == Workspace().documents ? String(localized:"PocketPi Files") : root.lastPathComponent }
    private var showsSources:Bool { url == root && kind != .browse && query.isEmpty }
    private var visible:[Entry] { shown(query.isEmpty ? (entries ?? []) : matches) }

    var body: some View {
        List {
            if showsSources { sources }
            if query.isEmpty && url == root && !kind.selectsFolder && !recentFiles.isEmpty {
                Section("Recent") { ForEach(recentFiles) { row($0,recent:true) } }
            }
            if let error {
                Section {
                    IssueLabel(error)
                    Button("Try Again") { Task { await load() } }
                }
            } else if !visible.isEmpty {
                Section {
                    ForEach(visible) { row($0,recent:!query.isEmpty) }
                } header: {
                    if !query.isEmpty { Text("Results in \(url == root ? rootName : url.lastPathComponent)") }
                    else if showsSources { Text(rootName) }
                }
            } else if showsSources, entries?.isEmpty == true {
                Section(rootName) { Text(kind.selectsFolder ? "No folders here yet." : "No files here yet.").foregroundStyle(.secondary) }
            }
        }
        // Loading, empty and no-result states sit over the list instead of posing as rows.
        .overlay { if !showsSources || entries == nil { emptyState } }
        .toolbar {
            if kind.selectsFolder && url != root {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use This Folder") { select(url) }.disabled(entries == nil || error != nil)
                }
            }
            ToolbarItem(placement:.secondaryAction) {
                Picker("Sort By",selection:$sort) {
                    Label("Name",systemImage:"textformat").tag("name")
                    Label("Date Modified",systemImage:"calendar").tag("recent")
                    Label("Size",systemImage:"arrow.up.arrow.down").tag("size")
                }
            }
        }
        .searchable(text:$query,prompt:Text(String(localized:"Search \(url == root ? rootName : url.lastPathComponent)")))
        .quickLookPreview($preview)
        .workspaceSheet(isPresented:Binding(get:{ editing != nil },set:{ if !$0 { editing = nil } })) {
            if let editing {
                NavigationStack { CodeEditor(url:editing,piPath:piPath(for:editing),ask:ask) }
            }
        }
        .task(id:query) { await search() }
        .task(id: url) { await load() }
        .refreshable { await load() }
    }

    private var sources:some View {
        Section {
            Button(action:openFiles) {
                sourceLabel(String(localized:"Browse Files App…"),detail:String(localized:"iCloud Drive, local files and other locations"),symbol:"folder")
            }.buttonStyle(.plain).accessibilityIdentifier("browse-in-files")
            if let copyFiles {
                Button(action:copyFiles) {
                    sourceLabel(String(localized:"Copy a Folder from Files…"),detail:String(localized:"If Open does nothing in Files, bring in a copy instead. Pi works on the copy in PocketPi Files."),symbol:"folder.badge.plus")
                }.buttonStyle(.plain).accessibilityIdentifier("copy-from-files")
            }
            if copying { DelayedProgress("Copying from Files…",inline:true) }
            else {
                HStack(spacing:PocketSpacing.small) {
                    sourceLabel(kind.selectsFolder ? String(localized:"Paste a Copied Folder") : String(localized:"Paste a Copied File"),
                                detail:String(localized:"If Files won’t open an item, copy it there and paste it here."),symbol:"doc.on.clipboard")
                    PasteButton(supportedContentTypes:[.fileURL,kind.type],payloadAction:paste)
                        .labelStyle(.iconOnly).buttonBorderShape(.capsule)
                        .accessibilityIdentifier("paste-from-files")
                }
            }
        } header: { Text("Other Locations") } footer: {
            if kind.selectsFolder { Text("A pasted folder becomes a separate copy in PocketPi. Browse Files to work on the original.") }
        }
    }
    private func sourceLabel(_ title:String,detail:String,symbol:String) -> some View {
        HStack(spacing:PocketSpacing.control) {
            Image(systemName:symbol).font(.title3).foregroundStyle(.tint).frame(width:28)
            VStack(alignment:.leading,spacing:2) {
                Text(verbatim:title).foregroundStyle(Color.primary)
                Text(verbatim:detail).font(.caption).foregroundStyle(Color.secondary)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
    }
    @ViewBuilder private var emptyState:some View {
        if error == nil {
            if entries == nil { DelayedProgress("Loading…") }
            else if !query.isEmpty {
                if searching && matches.isEmpty { DelayedProgress("Searching…") }
                else if !searching && matches.isEmpty { ContentUnavailableView.search(text:query) }
            } else if entries?.isEmpty == true {
                ContentUnavailableView {
                    Label(kind.selectsFolder ? "No Subfolders" : "Empty Folder",systemImage:"folder")
                } description: {
                    Text(kind.selectsFolder ? "You can use this folder as it is." : kind == .models ? "There are no JSON files here." : "There’s nothing in this folder yet.")
                }
            }
        }
    }
    @ViewBuilder private func row(_ entry:Entry,recent:Bool = false) -> some View {
        if entry.folder {
            NavigationLink(value: entry.url) { entryLabel(entry,recent:recent) }
                .accessibilityValue(String(localized:"Folder")).accessibilityIdentifier("workspace-item-" + entry.url.lastPathComponent)
        } else {
            let chosen = selectedFiles?.contains(entry.url) == true
            Button {
                if kind == .browse { if CodeEditor.isText(entry.url) { editing = entry.url } else { preview = entry.url } }
                else { select(entry.url) }
            } label: {
                HStack(spacing:PocketSpacing.small) {
                    entryLabel(entry,recent:recent)
                    if selectedFiles != nil {
                        Image(systemName:chosen ? "checkmark.circle.fill" : "circle").font(.title3)
                            .foregroundStyle(chosen ? Color.accentColor : Color(uiColor:.tertiaryLabel)).accessibilityHidden(true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(String(localized:"File"))
            .contextMenu {
                if kind == .browse && CodeEditor.isText(entry.url) { Button("Edit",systemImage:"pencil") { editing = entry.url } }
                Button("Quick Look",systemImage:"eye") { preview = entry.url }
                ShareLink(item:entry.url)
            }
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityIdentifier("workspace-item-" + entry.url.lastPathComponent)
        }
    }
    /// The path Pi uses for a file, such as /workspace/app/main.py.
    private func piPath(for file:URL) -> String {
        let relative = Folders.workspacePath(file,root:root) ?? file.lastPathComponent
        return (piRoot ?? "/workspace") + (relative.isEmpty ? "" : "/" + relative)
    }
    private func entryLabel(_ entry:Entry,recent:Bool) -> some View {
        HStack(spacing:PocketSpacing.control) {
            Image(systemName:Self.symbol(for:entry)).font(.title3).foregroundStyle(entry.folder ? Color.accentColor : Color.secondary)
                .frame(width:28).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:2) {
                Text(verbatim:entry.url.lastPathComponent).foregroundStyle(Color.primary).lineLimit(2).truncationMode(.middle)
                if let detail = detail(for:entry,recent:recent) {
                    Text(verbatim:detail).font(.caption).foregroundStyle(Color.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
    /// Search results and recents come from other folders, so they show where they live; others show size and date.
    private func detail(for entry:Entry,recent:Bool) -> String? {
        if recent, let path = Folders.workspacePath(entry.url.deletingLastPathComponent(),root:root) {
            return path.isEmpty ? rootName : rootName + "/" + path
        }
        let date = entry.modified.map { $0.formatted(date:.abbreviated,time:.omitted) }
        if entry.folder { return date }
        return ([ByteCountFormatter.string(fromByteCount:Int64(entry.size),countStyle:.file)] + [date].compactMap { $0 }).joined(separator:" · ")
    }
    static func symbol(for entry:Entry) -> String {
        if entry.folder { return "folder.fill" }
        guard let type = UTType(filenameExtension:entry.url.pathExtension) else { return "doc" }
        if type.conforms(to:.image) { return "photo" }
        if type.conforms(to:.movie) { return "film" }
        if type.conforms(to:.audio) { return "waveform" }
        if type.conforms(to:.pdf) { return "doc.richtext" }
        if type.conforms(to:.archive) { return "doc.zipper" }
        if type.conforms(to:.sourceCode) || type.conforms(to:.script) || type.conforms(to:.json) || type.conforms(to:.xml) { return "chevron.left.forwardslash.chevron.right" }
        if type.conforms(to:.text) { return "doc.text" }
        return "doc"
    }

    private func search() async {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        // Keep the previous results on screen while the next keystroke's search runs.
        guard !term.isEmpty else { matches = []; searching = false; return }
        searching = true
        do { try await Task.sleep(for:.milliseconds(200)) } catch { return }
        let base = url, kind = kind
        let attachments = Workspace().documents.appendingPathComponent("Attachments",isDirectory:true)
        let scan = Task.detached(priority:.utility) { () -> [Entry] in
            let keys:Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]
            let iterator = FileManager.default.enumerator(at:base,includingPropertiesForKeys:Array(keys),options:[.skipsHiddenFiles,.skipsPackageDescendants])
            var result:[Entry] = []
            while !Task.isCancelled,let item = iterator?.nextObject() as? URL {
                guard let value = try? item.resourceValues(forKeys:keys),value.isSymbolicLink != true,
                      item != attachments else { iterator?.skipDescendants(); continue }
                guard item.lastPathComponent.localizedStandardContains(term) else { continue }
                let folder = value.isDirectory == true
                if !folder && (kind.selectsFolder || value.isRegularFile != true || (kind == .models && item.pathExtension.lowercased() != "json")) { continue }
                result.append(Entry(url:item,folder:folder,size:value.fileSize ?? 0,modified:value.contentModificationDate))
                if result.count >= 500 { break }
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
