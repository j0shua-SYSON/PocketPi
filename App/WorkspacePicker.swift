import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceSelectionKind {
    case attachment, folder, models

    var title: String {
        switch self {
        case .attachment: "Attach file"
        case .folder: "Mount folder"
        case .models: "Import models.json"
        }
    }
    var type: UTType {
        switch self {
        case .attachment: .item
        case .folder: .folder
        case .models: .json
        }
    }
}

extension View {
    func workspacePicker(isPresented:Binding<Bool>,kind:WorkspaceSelectionKind,root:URL,picked:@escaping (PickedDocument) -> Void) -> some View {
        modifier(WorkspacePickerPresentation(showWorkspace:isPresented,kind:kind,root:root,picked:picked))
    }
}

private struct WorkspacePickerPresentation:ViewModifier {
    @Binding var showWorkspace:Bool
    let kind:WorkspaceSelectionKind
    let root:URL
    let picked:(PickedDocument) -> Void
    @State private var browseAfterDismiss = false
    @State private var request:UUID?
    @StateObject private var selection = FilesSelection()

    func body(content:Content) -> some View {
        content.background {
            FilesPresenter(selection:selection,request:request,kind:kind) { document in
                request = nil
                if let document { picked(document) }
            }.frame(width:0,height:0)
        }
        .sheet(isPresented:$showWorkspace,onDismiss:{
            if browseAfterDismiss {
                browseAfterDismiss = false
                request = UUID()
            }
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
    let finished:(PickedDocument?) -> Void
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
            owner.selection.present(id,from:self,kind:owner.kind,finished:owner.finished)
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
    private var finished:((PickedDocument?) -> Void)?

    func canPresent(_ id:UUID) -> Bool { id != lastRequest && active == nil }

    func present(_ id:UUID,from host:UIViewController,kind:WorkspaceSelectionKind,finished:@escaping (PickedDocument?) -> Void) {
        guard canPresent(id) else { return }
        // UIKit can defer attaching its presentingViewController until after present() returns.
        lastRequest = id
        inPlace = kind == .folder
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:[kind.type],asCopy:!inPlace)
        self.finished = finished
        active = picker
        picker.delegate = self
        picker.modalPresentationStyle = host.traitCollection.userInterfaceIdiom == .pad ? .formSheet : .fullScreen
        picker.presentationController?.delegate = self
        host.present(picker,animated:true)
    }
    func documentPicker(_ picker:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]) {
        guard picker === active else { return }
        // Acquire the grant while the system is delivering the selection.
        complete(urls.first.map { PickedDocument($0,inPlace:inPlace) })
    }
    func documentPickerWasCancelled(_ picker:UIDocumentPickerViewController) {
        if picker === active { complete(nil) }
    }
    func presentationControllerDidDismiss(_ controller:UIPresentationController) {
        if controller.presentedViewController === active { complete(nil) }
    }
    private func complete(_ document:PickedDocument?) {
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
    private var copying:Bool { copyID != nil }
    @State private var importError:String?

    var body: some View {
        NavigationStack(path: $path) {
            directory(root)
                .navigationDestination(for: URL.self) { directory($0) }
        }
        .onDisappear { cancelCopy() }
        .alert("Couldn’t import from Files",isPresented:Binding(get:{ importError != nil },set:{ if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
    }

    private func directory(_ url: URL) -> some View {
        WorkspaceDirectory(kind: kind, url: url, root: root, copying:copying,openFiles:openFiles,paste:paste,select: {
            finish(PickedDocument($0))
        })
        .disabled(copying)
        .navigationTitle(url == root ? kind.title : url.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { cancelCopy(); dismiss() } }
        }
    }
    private func finish(_ document: PickedDocument) {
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
        progress = FilesImport.load(provider,type:kind.type) { result in
            DispatchQueue.main.async {
                guard copyID == id else { return }
                copyID = nil
                progress = nil
                do {
                    let document = try result.get()
                    finish(kind == .folder ? try FilesImport.installFolder(document,in:root) : document)
                } catch { importError = error.localizedDescription }
            }
        }
    }
    private func cancelCopy() {
        copyID = nil
        progress?.cancel()
        progress = nil
    }
}

private struct WorkspaceDirectory: View {
    struct Entry: Identifiable {
        let url: URL
        let folder: Bool
        var id: URL { url }
    }
    let kind: WorkspaceSelectionKind
    let url: URL
    let root: URL
    let copying:Bool
    let openFiles: () -> Void
    let paste:([NSItemProvider]) -> Void
    let select: (URL) -> Void
    @State private var entries: [Entry]?
    @State private var error: String?

    var body: some View {
        List {
            if url == root {
                Section {
                    Button("Browse in Files", systemImage: "folder", action: openFiles)
                } footer: {
                    Text("For iCloud Drive and other locations. Files you move into PocketPi appear below.")
                }
                Section {
                    if copying { ProgressView("Copying from Files…") }
                    else {
                        PasteButton(supportedContentTypes:[.fileURL,kind.type],payloadAction:paste)
                            .accessibilityIdentifier("paste-from-files")
                    }
                } header: {
                    Text("Import a copy")
                } footer: {
                    Text(kind == .folder ? "Copy a folder in the Files app, then paste it here. Pi will work in a separate copy saved in PocketPi." : "Copy a file in the Files app, then paste it here.")
                }
            }
            Section(url == root ? "PocketPi workspace" : url.lastPathComponent) {
                if let error {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try again") { Task { await load() } }
                } else if let entries {
                    if entries.isEmpty { Text("No matching items").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        if entry.folder {
                            NavigationLink(value: entry.url) { Label(entry.url.lastPathComponent, systemImage: "folder") }
                                .accessibilityIdentifier("workspace-item-" + entry.url.lastPathComponent)
                        } else {
                            Button { select(entry.url) } label: { Label(entry.url.lastPathComponent, systemImage: "doc") }
                                .accessibilityIdentifier("workspace-item-" + entry.url.lastPathComponent)
                        }
                    }
                } else { ProgressView("Loading workspace") }
            }
        }
        .toolbar {
            if kind == .folder && url != root {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use this folder") { select(url) }.disabled(entries == nil || error != nil)
                }
            }
        }
        .task(id: url) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        let directory = url, base = root, selection = kind
        do {
            let result = try await Task.detached(priority: .userInitiated) { () -> [Entry] in
                guard Folders.workspacePath(directory, root: base) != nil else {
                    throw PocketError("This folder has moved outside the PocketPi workspace.")
                }
                let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentTypeKey]
                let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
                let rows = urls.compactMap { item -> Entry? in
                    guard let values = try? item.resourceValues(forKeys: keys), values.isSymbolicLink != true else { return nil }
                    if values.isDirectory == true { return Entry(url: item, folder: true) }
                    guard selection != .folder, values.isRegularFile == true else { return nil }
                    if selection == .models && values.contentType?.conforms(to: .json) != true && item.pathExtension.lowercased() != "json" { return nil }
                    return Entry(url: item, folder: false)
                }
                return rows.sorted { left, right in
                    if left.folder != right.folder { return left.folder }
                    return left.url.lastPathComponent.localizedStandardCompare(right.url.lastPathComponent) == .orderedAscending
                }
            }.value
            guard !Task.isCancelled else { return }
            entries = result
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }
}
