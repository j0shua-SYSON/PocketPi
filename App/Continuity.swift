import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

/// Packs files into a .zip with the system's own archiver (Files' "compressed folder").
enum ZipPacker {
    static func zip(_ folder:URL,as name:String) throws -> URL {
        var problem:NSError?
        var result:Result<URL,Error>?
        NSFileCoordinator().coordinate(readingItemAt:folder,options:.forUploading,error:&problem) { archive in
            result = Result {
                let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
                try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
                let file = target.appendingPathComponent(name + ".zip")
                try FileManager.default.copyItem(at:archive,to:file)
                return file
            }
        }
        if let problem { throw problem }
        guard let result else { throw PocketError(String(localized:"The archive couldn’t be created.")) }
        return try result.get()
    }

    /// Copies a folder, skipping dependency folders, caches and Git data, and returns the bytes copied.
    /// Throws if the copy would pass `limit`.
    @discardableResult
    static func copyProject(_ source:URL,to target:URL,limit:Int64) throws -> Int64 {
        let manager = FileManager.default
        let skipped:Set<String> = ["node_modules",".git",".venv","venv","__pycache__",".build","DerivedData",".gradle",".next",".cache","Pods"]
        try manager.createDirectory(at:target,withIntermediateDirectories:true)
        var failure:Error?
        guard let items = manager.enumerator(at:source,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey],
            errorHandler:{ _,error in failure = error; return false }) else { throw CocoaError(.fileReadUnknown) }
        var total:Int64 = 0
        for case let item as URL in items {
            let values = try item.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey])
            let leaf = item.lastPathComponent.lowercased()
            if [".ssh",".aws",".gnupg",".npmrc",".netrc",".env","credentials","auth.json","id_rsa","id_ed25519"].contains(leaf)
                || leaf.hasPrefix(".env.") || ["pem","key","p12","pfx"].contains(item.pathExtension.lowercased()) {
                if values.isDirectory == true { items.skipDescendants() }
                continue
            }
            if skipped.contains(item.lastPathComponent) && values.isDirectory == true { items.skipDescendants(); continue }
            guard values.isSymbolicLink != true, let relative = Folders.workspacePath(item,root:source), !relative.isEmpty else { continue }
            let destination = target.appendingPathComponent(relative)
            if values.isDirectory == true {
                try manager.createDirectory(at:destination,withIntermediateDirectories:true)
            } else {
                total += Int64(values.fileSize ?? 0)
                guard total <= limit else { throw PocketError(String(localized:"The project is too large to include.")) }
                try manager.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                try manager.copyItem(at:item,to:destination)
            }
        }
        if let failure { throw failure }
        return total
    }
}

/// "Continue on a Computer": the chat's session file, instructions for Pi on a computer and, for a project
/// folder, a copy of its files, as one .zip. Pi on a computer reads PocketPi's session files as they are.
struct ContinueExport: Transferable {
    let title: String
    let session: URL
    /// The chat's working folder on this device, or nil for PocketPi Files (which holds every project).
    let project: URL?
    let folderName: String
    let cwd: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType:.zip) { export in SentTransferredFile(try await export.write()) }
    }

    private func write() async throws -> URL {
        let title = self.title, session = self.session, project = self.project, cwd = self.cwd
        return try await Task.detached(priority:.userInitiated) {
            let name = ChatExport.filename(title)
            let stage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            let root = stage.appendingPathComponent(name,isDirectory:true)
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:stage) }
            try FileManager.default.copyItem(at:session,to:root.appendingPathComponent("chat.jsonl"))
            let included = project != nil
            if let project {
                try ZipPacker.copyProject(project,to:root.appendingPathComponent("Project",isDirectory:true),limit:500_000_000)
            }
            let folderLine = included
                ? "2. Open a terminal in the `Project` folder included here (or your own copy of the project)."
                : "2. Open a terminal in your copy of the project. This chat ran in `\(cwd)` on the original device."
            let readme = """
            # Continue “\(title)” with Pi

            This chat was started in PocketPi. Pi on a computer can pick it up where it left off.

            1. Install Pi if you haven’t: `npm install -g @earendil-works/pi-coding-agent`
            \(folderLine)
            3. Run `pi --fork ../chat.jsonl` (adjust the path to where chat.jsonl is). Pi starts a new session in this folder that keeps the whole conversation.

            `pi --session chat.jsonl` reopens the same file instead; Pi will ask how to handle the folder it was recorded in.

            Review chat and project files for sensitive information before sharing. Sign in to your provider in Pi on the computer.
            """
            try Data(readme.utf8).write(to:root.appendingPathComponent("README.md"))
            return try ZipPacker.zip(root,as:name)
        }.value
    }
}

/// Settings → Pi Setup: your skills, prompt templates, extensions and settings, to use the same setup in
/// Pi on a computer or bring one from there. Credentials and provider keys never leave the device.
struct PiSetupView: View {
    @Bindable var book: Notebook
    @State private var importing = false
    @State private var message: String?
    @State private var failed = false
    private var state: URL { book.rpc.workspace.state }
    private static let folders = ["skills","prompts","extensions"]
    private static let files = ["settings.json","AGENTS.md","SOUL.md"]
    /// The largest persona (SOUL.md) PocketPi accepts, as in Settings → Memory.
    private static let personaLimit = 16384

    var body: some View {
        List {
            Section {
                ShareLink(item:PiSetupExport(state:state),preview:SharePreview("Pi Setup")) {
                    Label("Export Pi Setup…",systemImage:"square.and.arrow.up")
                }
            } footer: {
                Text("Includes skills, prompt templates, extensions, settings, standing instructions and persona. Check those files for secrets before sharing. On a computer, unzip it and copy what’s inside the Pi Setup folder into ~/.pi/agent.")
            }
            Section {
                Button("Import From a Folder…",systemImage:"square.and.arrow.down") { importing = true }
                    .disabled(book.busy)
            } footer: {
                Text("Choose a folder like ~/.pi/agent from a computer (copied to Files) or an exported Pi Setup. Skills, prompt templates and extensions with the same names are replaced, as are standing instructions (AGENTS.md) and persona (SOUL.md); settings are merged. Pi restarts afterwards.")
            }
            if let message {
                Section { Label(message,systemImage:failed ? "exclamationmark.triangle" : "checkmark.circle").foregroundStyle(failed ? Color.orange : Color.green) }
            }
        }
        .navigationTitle("Pi Setup").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented:$importing,allowedContentTypes:[.folder]) { result in
            switch result {
            case .success(let folder): importSetup(from:folder)
            case .failure(let error): message = error.localizedDescription; failed = true
            }
        }
    }

    static func installSetup(from folder:URL,state:URL) throws -> Int {
        let fm = FileManager.default
        let stage = state.deletingLastPathComponent().appendingPathComponent("Setup-" + UUID().uuidString)
        try fm.createDirectory(at:stage,withIntermediateDirectories:true)
        var keepBackup = false
        defer { if !keepBackup { try? fm.removeItem(at:stage) } }
        var plan:[(URL,URL)] = []
        func check(_ url:URL,folder:Bool? = nil) throws {
            let info = try url.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey,.isRegularFileKey])
            guard info.isSymbolicLink == false, info.isDirectory == true || info.isRegularFile == true,
                  folder == nil || folder == info.isDirectory else { throw CocoaError(.fileReadInvalidFileName) }
        }
        func copy(_ source:URL,_ target:URL) throws {
            try check(source)
            if try source.resourceValues(forKeys:[.isDirectoryKey]).isDirectory == true {
                try fm.createDirectory(at:target,withIntermediateDirectories:false)
                for item in try fm.contentsOfDirectory(at:source,includingPropertiesForKeys:nil) {
                    try copy(item,target.appendingPathComponent(item.lastPathComponent))
                }
            } else { try fm.copyItem(at:source,to:target) }
        }
        let available = try fm.contentsOfDirectory(atPath:folder.path)
        for name in folders where available.contains(name) {
            let src = folder.appendingPathComponent(name), dst = state.appendingPathComponent(name)
            try check(src,folder:true)
            if fm.fileExists(atPath:dst.path) { try check(dst,folder:true) }
            for item in try fm.contentsOfDirectory(at:src,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) {
                let staged = stage.appendingPathComponent(UUID().uuidString)
                try copy(item,staged)
                plan.append((staged,dst.appendingPathComponent(item.lastPathComponent)))
            }
        }
        for name in files where available.contains(name) {
            let src = folder.appendingPathComponent(name), dst = state.appendingPathComponent(name)
            try check(src,folder:false)
            let staged = stage.appendingPathComponent(UUID().uuidString)
            if name == "settings.json" {
                guard var changes = try JSONSerialization.jsonObject(with:Data(contentsOf:src)) as? [String:Any] else {
                    throw PocketError("Invalid Pi settings.")
                }
                for key in ["npmCommand","sessionDir"] { changes.removeValue(forKey:key) }
                if changes.isEmpty { continue }
                if fm.fileExists(atPath:dst.path) { try check(dst,folder:false); try fm.copyItem(at:dst,to:staged) }
                try PiSettingsFile(url:staged).apply(changes)
            } else {
                try copy(src,staged)
                let bytes = try Data(contentsOf:staged)
                guard String(data:bytes,encoding:.utf8) != nil else { throw CocoaError(.fileReadCorruptFile) }
                if name == "SOUL.md", bytes.count > personaLimit { throw PocketError("Keep SOUL.md under 16 KiB.") }
            }
            plan.append((staged,dst))
        }
        var rollback:[(URL,URL?)] = []
        do {
            for (source,target) in plan {
                try fm.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
                let old = fm.fileExists(atPath:target.path) ? stage.appendingPathComponent(UUID().uuidString) : nil
                if let old { try fm.moveItem(at:target,to:old) }
                rollback.append((target,old))
                try fm.moveItem(at:source,to:target)
            }
        } catch {
            for (target,old) in rollback.reversed() {
                do {
                    if fm.fileExists(atPath:target.path) { try fm.removeItem(at:target) }
                    if let old { try fm.moveItem(at:old,to:target) }
                } catch { keepBackup = true }
            }
            if keepBackup { throw PocketError("Recovery files were kept in \(stage.lastPathComponent).") }
            throw error
        }
        return plan.count
    }

    private func importSetup(from folder:URL) {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        do {
            guard book.canChangeConfiguration else { throw PocketError("Wait for Pi to finish before importing.") }
            var error:NSError?
            var result:Result<Int,Error>?
            NSFileCoordinator().coordinate(readingItemAt:folder,options:[],error:&error) { source in
                result = Result { try Self.installSetup(from:source,state:state) }
            }
            if let error { throw error }
            guard let result else { throw CocoaError(.fileReadUnknown) }
            let count = try result.get()
            guard count > 0 else {
                message = String(localized:"That folder doesn’t contain skills, prompt templates, extensions, settings, standing instructions (AGENTS.md) or a persona (SOUL.md)."); failed = true
                return
            }
            message = String(localized:"Imported \(count) items. Pi restarts to load them."); failed = false
            book.rpc.reload(continuing:book.sessionPath,in:book.currentFolder)
        } catch {
            message = error.localizedDescription; failed = true
        }
    }
}

/// The Pi Setup archive: copied from /state at the moment of sharing.
struct PiSetupExport: Transferable {
    let state: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType:.zip) { export in SentTransferredFile(try await export.write()) }
    }
    private func write() async throws -> URL {
        let state = self.state
        return try await Task.detached(priority:.userInitiated) {
            let manager = FileManager.default
            let stage = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            let root = stage.appendingPathComponent("Pi Setup",isDirectory:true)
            try manager.createDirectory(at:root,withIntermediateDirectories:true)
            defer { try? manager.removeItem(at:stage) }
            for name in ["skills","prompts","extensions"] {
                let source = state.appendingPathComponent(name,isDirectory:true)
                if manager.fileExists(atPath:source.path) { try manager.copyItem(at:source,to:root.appendingPathComponent(name)) }
            }
            for name in ["AGENTS.md","SOUL.md"] {
                let source = state.appendingPathComponent(name)
                if manager.fileExists(atPath:source.path) { try manager.copyItem(at:source,to:root.appendingPathComponent(name)) }
            }
            // Settings without paths and commands that only make sense on the phone.
            if let data = try? Data(contentsOf:state.appendingPathComponent("settings.json")),
               var settings = try JSONSerialization.jsonObject(with:data) as? [String:Any] {
                for key in ["npmCommand","sessionDir"] { settings.removeValue(forKey:key) }
                let clean = try JSONSerialization.data(withJSONObject:settings,options:[.prettyPrinted,.sortedKeys])
                try clean.write(to:root.appendingPathComponent("settings.json"))
            }
            return try ZipPacker.zip(root,as:"Pi Setup")
        }.value
    }
}
