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

// Hold an external folder's grant through the handoff to the Linux control queue.
final class PickedDocument {
    let url: URL
    private let scoped: Bool
    init(_ url: URL, inPlace: Bool = false) {
        self.url = url
        scoped = inPlace && url.startAccessingSecurityScopedResource()
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

private struct FilesPicker: UIViewControllerRepresentable {
    let kind: WorkspaceSelectionKind
    let directory: URL
    let picked: (PickedDocument?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(kind: kind, picked: picked) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [kind.type], asCopy: kind != .folder)
        picker.directoryURL = directory
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let kind: WorkspaceSelectionKind
        let picked: (PickedDocument?) -> Void
        init(kind: WorkspaceSelectionKind, picked: @escaping (PickedDocument?) -> Void) {
            self.kind = kind
            self.picked = picked
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            picked(urls.first.map { PickedDocument($0, inPlace: kind == .folder) })
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { picked(nil) }
    }
}

struct WorkspacePicker: View {
    let kind: WorkspaceSelectionKind
    let root: URL
    let picked: (PickedDocument) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [URL] = []
    @State private var browseFiles = false
    @State private var external: PickedDocument?

    var body: some View {
        NavigationStack(path: $path) {
            directory(root)
                .navigationDestination(for: URL.self) { directory($0) }
        }
        .accessibilityHidden(browseFiles)
        .sheet(isPresented: $browseFiles, onDismiss: {
            if let document = external {
                external = nil
                finish(document)
            }
        }) {
            FilesPicker(kind: kind, directory: root) { document in
                external = document
                browseFiles = false
            }.ignoresSafeArea()
        }
    }

    private func directory(_ url: URL) -> some View {
        WorkspaceDirectory(kind: kind, url: url, root: root, openFiles: { browseFiles = true }, select: {
            finish(PickedDocument($0))
        })
        .navigationTitle(url == root ? kind.title : url.lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        }
    }
    private func finish(_ document: PickedDocument) {
        picked(document)
        dismiss()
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
    let openFiles: () -> Void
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
