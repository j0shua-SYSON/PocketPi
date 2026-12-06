import SwiftUI
import UniformTypeIdentifiers

struct FolderView: View {
    @ObservedObject var book: Notebook
    @State private var picking = false
    @State private var renewing: UUID?
    var body: some View {
            List {
                Section("Working folder") {
                    folderRow("PocketPi", icon:"internaldrive", id:nil)
                    ForEach(book.folders) { entry in
                        folderRow(entry.name,icon:entry.needsAccess ? "folder.badge.questionmark" : "folder",id:entry.id, needsAccess:entry.needsAccess)
                            .swipeActions {
                                if book.currentFolder != entry.id {
                                    Button("Unmount",role:.destructive) { book.rpc.editFolders { try $0.remove(entry.id) } }
                                }
                            }
                    }
                    Button("Mount folder",systemImage:"folder.badge.plus") { renewing = nil; picking = true }
                }
                Section {
                    Text("Pi opens sessions and runs tools in the selected folder. Mounted folders remain available under /mnt until you unmount them.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .disabled(!book.canConfigure || book.busy || book.shellRunning || book.changingSession)
            .navigationTitle("Folders")
            .sheet(isPresented:$picking) {
                WorkspacePicker(kind:.folder, root:book.rpc.workspace.documents) { document in
                    let id = renewing
                    book.rpc.editFolders { folders in
                        try withExtendedLifetime(document) { try folders.add(document.url, renewing:id) }
                    }
                }
            }
    }
    private func folderRow(_ name:String, icon:String, id:UUID?, needsAccess:Bool = false) -> some View {
        Button {
            if needsAccess { renewing = id; picking = true }
            else { book.rpc.editFolders { try $0.select(id) } }
        } label: {
            HStack {
                Label(name,systemImage:icon).foregroundStyle(.primary)
                Spacer()
                if needsAccess { Text("Reconnect").font(.subheadline).foregroundStyle(.secondary) }
                if book.currentFolder == id { Image(systemName:"checkmark").accessibilityLabel("Selected") }
            }
        }
        .accessibilityAddTraits(book.currentFolder == id ? .isSelected : [])
    }
}
