import SwiftUI
import UniformTypeIdentifiers

struct FolderView: View {
    @ObservedObject var book: Notebook
    @State private var picking = false
    var body: some View {
        NavigationStack {
            List {
                Section("Working folder") {
                    folderRow("PocketPi", icon:"internaldrive", id:nil)
                    ForEach(book.folders) { entry in
                        folderRow(entry.name,icon:"folder",id:entry.id)
                            .swipeActions {
                                if book.currentFolder != entry.id {
                                    Button("Unmount",role:.destructive) { book.rpc.editFolders { try $0.remove(entry.id) } }
                                }
                            }
                    }
                    Button("Mount folder",systemImage:"folder.badge.plus") { picking = true }
                }
                Section {
                    Text("Pi opens sessions and runs tools in the selected folder. Mounted folders remain available under /mnt until you unmount them.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .disabled(!book.canConfigure || book.busy || book.shellRunning)
            .navigationTitle("Folders")
            .fileImporter(isPresented:$picking, allowedContentTypes:[.folder]) { result in
                do { let url = try result.get(); book.rpc.editFolders { try $0.add(url) } }
                catch { if (error as NSError).code != NSUserCancelledError { book.problem = error.localizedDescription } }
            }
            .fileDialogDefaultDirectory(book.rpc.workspace.documents)
        }
    }
    private func folderRow(_ name:String, icon:String, id:UUID?) -> some View {
        Button { book.rpc.editFolders { try $0.select(id) } } label: {
            HStack {
                Label(name,systemImage:icon).foregroundStyle(.primary)
                Spacer()
                if book.currentFolder == id { Image(systemName:"checkmark").accessibilityLabel("Selected") }
            }
        }
        .accessibilityAddTraits(book.currentFolder == id ? .isSelected : [])
    }
}
