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
        guard let items = manager.enumerator(at:source,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey],options:[]) else { return 0 }
        var total:Int64 = 0
        for case let item as URL in items {
            let values = try? item.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.fileSizeKey])
            if skipped.contains(item.lastPathComponent) && values?.isDirectory == true { items.skipDescendants(); continue }
            guard values?.isSymbolicLink != true, let relative = Folders.workspacePath(item,root:source), !relative.isEmpty else { continue }
            let destination = target.appendingPathComponent(relative)
            if values?.isDirectory == true {
                try manager.createDirectory(at:destination,withIntermediateDirectories:true)
            } else {
                total += Int64(values?.fileSize ?? 0)
                guard total <= limit else { throw PocketError(String(localized:"The project is too large to include.")) }
                try manager.createDirectory(at:destination.deletingLastPathComponent(),withIntermediateDirectories:true)
                try manager.copyItem(at:item,to:destination)
            }
        }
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
        let title = self.title, session = self.session, project = self.project, folderName = self.folderName, cwd = self.cwd
        return try await Task.detached(priority:.userInitiated) {
            let name = ChatExport.filename(title)
            let stage = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
            let root = stage.appendingPathComponent(name,isDirectory:true)
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:stage) }
            try FileManager.default.copyItem(at:session,to:root.appendingPathComponent("chat.jsonl"))
            var included = false
            if let project {
                do {
                    try ZipPacker.copyProject(project,to:root.appendingPathComponent(ChatExport.filename(folderName),isDirectory:true),limit:500_000_000)
                    included = true
                } catch { try? FileManager.default.removeItem(at:root.appendingPathComponent(ChatExport.filename(folderName))) }
            }
            let folderLine = included
                ? "2. Open a terminal in the `\(ChatExport.filename(folderName))` folder included here (or your own copy of the project)."
                : "2. Open a terminal in your copy of the project. This chat ran in `\(cwd)` on the phone."
            let readme = """
            # Continue “\(title)” with Pi

            This chat was started in PocketPi. Pi on a computer can pick it up where it left off.

            1. Install Pi if you haven’t: `npm install -g @earendil-works/pi-coding-agent`
            \(folderLine)
            3. Run `pi --fork ../chat.jsonl` (adjust the path to where chat.jsonl is). Pi starts a new session in this folder that keeps the whole conversation.

            `pi --session chat.jsonl` reopens the same file instead; Pi will ask how to handle the folder it was recorded in.

            Secrets and sign-ins aren’t included. Sign in to your provider in Pi on the computer.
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
                Text("Includes skills, prompt templates, extensions, settings, standing instructions and persona; never API keys, sign-ins or chats. On a computer, unzip it and copy what’s inside the Pi Setup folder into ~/.pi/agent.")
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

    private func importSetup(from folder:URL) {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        do {
            let manager = FileManager.default
            // The persona has the same limit as in Settings → Memory; check it before changing anything.
            let soul = folder.appendingPathComponent("SOUL.md")
            if manager.fileExists(atPath:soul.path) {
                let attributes:[FileAttributeKey:Any] = try manager.attributesOfItem(atPath:soul.path)
                let size:Int = (attributes[.size] as? NSNumber)?.intValue ?? 0
                if size > Self.personaLimit {
                    throw PocketError(String(localized:"SOUL.md in that folder is over 16 KiB. Keep the persona under 16 KiB, then import again."))
                }
            }
            var count = 0
            for name in Self.folders {
                let source = folder.appendingPathComponent(name,isDirectory:true)
                guard manager.fileExists(atPath:source.path) else { continue }
                let target = state.appendingPathComponent(name,isDirectory:true)
                try manager.createDirectory(at:target,withIntermediateDirectories:true)
                for item in try manager.contentsOfDirectory(at:source,includingPropertiesForKeys:nil,options:.skipsHiddenFiles) {
                    let destination = target.appendingPathComponent(item.lastPathComponent)
                    if manager.fileExists(atPath:destination.path) { try manager.removeItem(at:destination) }
                    try manager.copyItem(at:item,to:destination)
                    count += 1
                }
            }
            for name in ["AGENTS.md","SOUL.md"] {
                let source = folder.appendingPathComponent(name)
                guard manager.fileExists(atPath:source.path) else { continue }
                let destination = state.appendingPathComponent(name)
                if manager.fileExists(atPath:destination.path) { try manager.removeItem(at:destination) }
                try manager.copyItem(at:source,to:destination)
                count += 1
            }
            // Settings merge key by key, so device-specific values such as npmCommand survive.
            let settings = folder.appendingPathComponent("settings.json")
            if let data = try? Data(contentsOf:settings), let incoming = try JSONSerialization.jsonObject(with:data) as? [String:Any] {
                var values = PiSettingsFile.Values()
                for (key,value) in incoming where !["npmCommand","sessionDir"].contains(key) { values[key] = value }
                if !values.isEmpty { try book.settings.apply(values); count += 1 }
            }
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
