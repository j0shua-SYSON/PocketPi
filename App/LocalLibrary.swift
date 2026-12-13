import SwiftUI

/// One foreground Metal task at a time, including requests from Parallel Pi's sessions.
@MainActor @Observable final class LocalLibrary {
    static let shared = LocalLibrary()
    private(set) var installed:[LocalModel] = []
    private(set) var downloading:LocalModel?
    private(set) var progress:Double = 0
    private(set) var running:String?
    private(set) var capacity = LocalCapacity.current()
    var issue:String?
    @ObservationIgnored private var transfer:Task<Void,Error>?
    @ObservationIgnored private var inference:Task<Void,Never>?
    private var active:URL?
    private let files = FileManager.default

    private init() {
        let root = LocalModel.root
        let contents = (try? files.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        for file in contents where file.lastPathComponent.hasPrefix(".download-")
            && UUID(uuidString:String(file.lastPathComponent.dropFirst(10))) != nil {
            try? files.removeItem(at:file)
        }
        refresh()
    }

    func refresh() {
        capacity = .current()
        installed = LocalModel.all.filter { $0.installed }
    }
    var enabled:[LocalModel] { installed.filter { capacity.fits($0) } }

    func publish(in directory:URL) throws {
        let entries = enabled.map(\.manifestEntry)
        try JSONSerialization.data(withJSONObject:entries).write(to:directory.appendingPathComponent("local.json"),options:.atomic)
    }

    private func changed(_ book:Notebook) {
        refresh()
        do {
            try publish(in:book.rpc.workspace.state.appendingPathComponent("browser-ipc",isDirectory:true))
            book.localModelsChanged()
        } catch { issue = error.localizedDescription }
    }

    func install(_ entry:LocalModel,book:Notebook) {
        guard transfer == nil, !entry.installed else { return }
        capacity = .current()
        guard capacity.canRun(entry) else {
            issue = String(localized:"There isn’t enough available memory. Try a smaller model.")
            return
        }
        issue = nil
        progress = 0
        downloading = entry
        let task = Task.detached(priority:.utility) {
            try await LocalModelDownload.install(entry) { fraction in
                Task { @MainActor in
                    let library = LocalLibrary.shared
                    if library.downloading?.id == entry.id, fraction > library.progress { library.progress = fraction }
                }
            }
        }
        transfer = task
        Task {
            defer { downloading = nil; transfer = nil }
            do {
                try await task.value
                changed(book)
            } catch {
                if !task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
    func cancel() { transfer?.cancel() }

    func remove(_ entry:LocalModel,book:Notebook) async {
        guard book.canEditProviders, transfer == nil, active == nil else {
            issue = String(localized:"Wait for the current task or download to finish.")
            return
        }
        do {
            try files.removeItem(at:entry.directory)
            changed(book)
            await LocalInference.shared.release()
        } catch { issue = error.localizedDescription }
    }

    func interrupt() {
        inference?.cancel()
        Task { await LocalInference.shared.release() }
    }

    func scan(_ contents:[URL],epoch:String) {
        if let active {
            if !files.fileExists(atPath:active.path) { inference?.cancel() }
            return
        }
        guard let file = contents.first(where:{ url in
            url.pathExtension == "inference" && UUID(uuidString:url.deletingPathExtension().lastPathComponent) != nil
                && !files.fileExists(atPath:url.deletingPathExtension().appendingPathExtension("reply").path)
        }) else { return }
        active = file
        let reply = file.deletingPathExtension().appendingPathExtension("reply")
        inference = Task {
            defer {
                running = nil
                active = nil
                inference = nil
                // File notifications can coalesce while a generation runs.
                if let pending = try? files.contentsOfDirectory(at:file.deletingLastPathComponent(),includingPropertiesForKeys:nil) {
                    scan(pending,epoch:epoch)
                }
            }
            do {
                let meta = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                guard meta.isRegularFile == true, meta.isSymbolicLink == false, let size = meta.fileSize, size <= 1048576,
                      let request = try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as? [String:Any],
                      request["epoch"] as? String == epoch, request["tool"] as? String == "local_inference",
                      let expires = request["deadline"] as? Double, let args = request["args"] as? [String:Any],
                      let id = args["id"] as? String, enabled.contains(where:{ $0.id == id }) else {
                    throw PocketError(String(localized:"Select an installed model that fits this device."))
                }
                running = id
                let deadline = min(Date(timeIntervalSince1970:expires/1000),Date().addingTimeInterval(600))
                let result = try await LocalInference.shared.generate(JSONSerialization.data(withJSONObject:args),request:file,deadline:deadline)
                try Task.checkCancellation()
                if files.fileExists(atPath:file.path) { try result.write(to:reply,options:.atomic) }
            } catch {
                guard files.fileExists(atPath:file.path) else { return }
                let reason = Task.isCancelled ? String(localized:"On-device generation stopped. Keep PocketPi open and check free memory.") : error.localizedDescription
                do { try JSONEncoder().encode(["error":reason]).write(to:reply,options:.atomic) }
                catch { try? files.removeItem(at:file) }
            }
        }
    }
}
