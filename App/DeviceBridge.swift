import CryptoKit
import Darwin
import SwiftUI
import UIKit

enum DeviceBridge {
    enum Access: String, CaseIterable {
        case off, read, edit
        var title: String {
            switch self { case .off: "Off"; case .read: "Read Only"; case .edit: "Read and Write" }
        }
    }
    private static let limit = 64 * 1024
    private static func failure() -> PocketError { PocketError(String(cString:strerror(errno))) }
    private static func sha(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }

    @MainActor static func run(_ args: [String:Any], folders: [MountedFolder]) async throws -> [String:Any] {
        let access = Access(rawValue:UserDefaults.standard.string(forKey:"deviceBridgeAccess") ?? "read") ?? .off
        guard access != .off else { throw PocketError("Device Files is set to Off in Settings > Permissions > Device Files.") }
        guard let action = args["action"] as? String else { throw PocketError("Choose a device action.") }
        if action == "info" {
            return ["system":UIDevice.current.systemName,"version":UIDevice.current.systemVersion,
                    "deviceClass":UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone","access":access.rawValue]
        }
        let roots = [("workspace","PocketPi",Workspace().documents)] + folders.compactMap { folder in
            folder.resolvedURL.map { (folder.id.uuidString,folder.name,$0) }
        }
        if action == "roots" { return ["folders":roots.map { ["id":$0.0,"name":$0.1] }] }
        guard let root = roots.first(where:{ $0.0 == (args["root"] as? String ?? "workspace") }) else { throw PocketError("Reconnect this folder in Files.") }
        let path = args["path"] as? String ?? ""
        let parts = path.isEmpty ? [] : path.components(separatedBy:"/")
        guard parts.count <= 128, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) && $0.utf8.count <= 255 }) else { throw PocketError("Use a relative path inside the selected folder.") }
        guard ["list","read","write"].contains(action), action == "list" || !parts.isEmpty else { throw PocketError("Invalid device file action.") }
        guard action != "write" || access == .edit else { throw PocketError("Saving files is off. Choose Read and Write in Settings > Permissions > Device Files.") }
        // Pi's permission gate (Browser/pi.mjs) asks first or blocks writes; Never Allow also holds here.
        guard action != "write" || AgentControls.load().fileChanges != "deny" else {
            throw PocketError("File Changes is set to Never Allow in Settings > Permissions, so Pi can’t save files.")
        }
        let grant = PickedDocument(root.2,inPlace:true)
        return try await Task.detached(priority:.userInitiated) {
            try withExtendedLifetime(grant) {
                var reply: [String:Any] = [:]
                try WorkstationBackups.coordinate(grant.url,write:action == "write") { folder in
                    reply = try perform(action,folder:folder,parts:parts,args:args)
                }
                return reply
            }
        }.value
    }

    private static func perform(_ action: String, folder: URL, parts: [String], args: [String:Any]) throws -> [String:Any] {
        var dir = Darwin.open(folder.resolvingSymlinksInPath().path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dir >= 0 else { throw failure() }
        defer { close(dir) }
        for name in action == "list" ? parts[...] : parts.dropLast() {
            let next = openat(dir,name,O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { throw failure() }
            close(dir); dir = next
        }
        if action == "list" {
            let copy = dup(dir)
            guard copy >= 0 else { throw failure() }
            guard let stream = fdopendir(copy) else { close(copy); throw failure() }
            defer { closedir(stream) }
            let after = args["after"] as? String ?? ""
            var names = [String]()
            while true {
                errno = 0
                guard let entry = readdir(stream) else { if errno != 0 { throw failure() }; break }
                let name = withUnsafeBytes(of:&entry.pointee.d_name) { String(decoding:$0.prefix(while:{ $0 != 0 }),as:UTF8.self) }
                guard name != ".", name != "..", name > after else { continue }
                names.append(name)
                if names.count >= 256 { names = Array(names.sorted().prefix(101)) }
            }
            let sorted = names.sorted()
            var result: [String:Any] = ["names":Array(sorted.prefix(100))]
            if sorted.count > 100 { result["after"] = sorted[99] }
            return result
        }
        guard let leaf = parts.last else { throw PocketError("Choose a file.") }
        func read() throws -> Data {
            let fd = openat(dir,leaf,O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else { throw failure() }
            let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            var st = stat()
            guard fstat(fd,&st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= limit else { throw PocketError("Choose a regular file of up to 64 KiB.") }
            var data = Data()
            while data.count <= limit, let chunk = try handle.read(upToCount:limit+1-data.count), !chunk.isEmpty { data.append(chunk) }
            guard data.count <= limit else { throw PocketError("The file grew beyond 64 KiB.") }
            return data
        }
        if action == "read" {
            let data = try read()
            guard let text = String(data:data,encoding:.utf8) else { throw PocketError("Choose a UTF-8 text file.") }
            return ["text":text,"sha256":sha(data)]
        }
        guard let text = args["text"] as? String, text.utf8.count <= limit else { throw PocketError("Supply up to 64 KiB of UTF-8 text.") }
        let data = Data(text.utf8), temp = ".pocketpi-device-" + UUID().uuidString
        let fd = openat(dir,temp,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw failure() }
        defer { unlinkat(dir,temp,0) }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        try handle.write(contentsOf:data); try handle.synchronize(); try handle.close()
        if let expected = args["sha256"] as? String {
            guard sha(try read()) == expected else { throw PocketError("The file changed. Read it again before saving.") }
            guard renameat(dir,temp,dir,leaf) == 0 else { throw failure() }
        } else {
            // Atomic creation without overwriting a file created by another writer.
            guard renameatx_np(dir,temp,dir,leaf,UInt32(RENAME_EXCL)) == 0 else { throw failure() }
        }
        return ["sha256":sha(data),"bytes":data.count]
    }
}

struct DeviceBridgeSettings: View {
    @AppStorage("deviceBridgeAccess") private var access = "read"
    var body: some View {
        Form {
            Section {
                Picker("Device Access",selection:$access) {
                    ForEach(DeviceBridge.Access.allCases,id:\.rawValue) { mode in Text(mode.title).tag(mode.rawValue) }
                }.pickerStyle(.inline)
            } footer: { Text("This is for Pi’s iOS device tool. Read Only lets it check the iOS version, list your connected folders and read text files in PocketPi and those folders. Read and Write also lets it create files and update files it has read, following File Changes in Permissions. Photos are under iPhone Data and Shortcuts in Permissions. Changes take effect immediately.") }
        }.navigationTitle("Device Files").navigationBarTitleDisplayMode(.inline)
    }
}
