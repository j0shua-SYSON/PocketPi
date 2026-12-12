import Darwin
import Foundation
import SwiftUI

struct DraftAttachment: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let path: String?
    var isPhoto: Bool { path == nil }
    static let media = Workspace().support.appendingPathComponent("DraftMedia", isDirectory: true)
    var photoURL: URL { Self.media.appendingPathComponent(id.uuidString).appendingPathExtension("jpg") }

    // Only external copies created by this importer have a receipt. Existing workspace
    // and mounted files can be detached, but their originals never belong to the draft.
    var receipt: URL { Self.media.appendingPathComponent(id.uuidString).appendingPathExtension("copy") }
    func discard() {
        let fm = FileManager.default
        if isPhoto { try? fm.removeItem(at: photoURL); return }
        guard let path, let copy = Self.ownedCopy(id: id, path: path),
              (try? Data(contentsOf:receipt)) == Data(path.utf8),
              Folders.workspacePath(copy,root:Workspace().documents) == String(path.dropFirst("/workspace/".count)),
              let info = try? copy.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink != true else { return }
        do { try fm.removeItem(at:copy) } catch { return }
        // rmdir only removes an empty directory. Preserve any files the user added.
        _ = copy.deletingLastPathComponent().withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.rmdir($0) }
        }
        try? fm.removeItem(at: receipt)
    }
    static func ownedCopy(id: UUID, path: String) -> URL? {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 5, components[0].isEmpty, components[1] == "workspace",
              components[2] == "Attachments", String(components[3]) == id.uuidString,
              !components[4].isEmpty, ![".", ".."].contains(String(components[4])) else { return nil }
        return Workspace().documents.appendingPathComponent("Attachments").appendingPathComponent(id.uuidString).appendingPathComponent(String(components[4]))
    }
    func keepSentFile() { if path != nil { try? FileManager.default.removeItem(at: receipt) } }
}

struct SavedDraft: Codable, Equatable, Sendable {
    var text = ""
    var attachments: [DraftAttachment] = []
    private var shareReceipts:Set<String>?
    var receivedShares:Set<String> {
        get { shareReceipts ?? [] }
        set { shareReceipts = newValue.isEmpty ? nil : newValue }
    }
    init(text:String = "",attachments:[DraftAttachment] = []) { self.text = text; self.attachments = attachments }
    var wireText: String {
        ([text.trimmingCharacters(in: .whitespacesAndNewlines)] + attachments.compactMap { $0.path.map { "Attached file: " + $0 } })
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

@MainActor @Observable final class DraftStore {
    private var cache: [UUID: SavedDraft] = [:]
    @ObservationIgnored private var loaded: [UUID: SavedDraft] = [:]
    private let directory = Workspace().support.appendingPathComponent("Drafts", isDirectory: true)
    private let queue = DispatchQueue(label: "PocketPi.DraftFiles", qos: .utility)
    private var writes: [UUID: DispatchWorkItem] = [:]
    private var debounce: [UUID: Task<Void, Never>] = [:]
    var onError: ((Error) -> Void)?

    init() {
        let directory = self.directory
        queue.async { Self.collectUnusedAttachments(directory: directory) }
    }
    func persist(_ id:UUID) throws {
        let value = self[id], directory = self.directory
        try queue.sync {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            try JSONEncoder().encode(value).write(to:directory.appendingPathComponent(id.uuidString).appendingPathExtension("json"),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        }
    }
    subscript(id: UUID) -> SavedDraft {
        get {
            if let draft = cache[id] ?? loaded[id] { return draft }
            let directory = self.directory
            let result = queue.sync { () -> SavedDraft in
                let base = directory.appendingPathComponent(id.uuidString)
                if let data = try? Data(contentsOf: base.appendingPathExtension("json")),
                   let draft = try? JSONDecoder().decode(SavedDraft.self, from: data) { return draft }
                let text = (try? String(contentsOf: base.appendingPathExtension("txt"), encoding: .utf8)) ?? ""
                var draft = SavedDraft(text: text)
                let legacy = base.appendingPathExtension("jpg")
                if FileManager.default.fileExists(atPath: legacy.path) {
                    let item = DraftAttachment(id: id, name: "Photo", path: nil)
                    do {
                        try FileManager.default.createDirectory(at: DraftAttachment.media, withIntermediateDirectories: true)
                        if !FileManager.default.fileExists(atPath: item.photoURL.path) {
                            try FileManager.default.copyItem(at: legacy, to: item.photoURL)
                        }
                        draft.attachments = [item]
                    } catch { DispatchQueue.main.async { self.onError?(error) } }
                }
                return draft
            }
            loaded[id] = result
            return result
        }
        set {
            guard self[id] != newValue else { return }
            cache[id] = newValue
            let directory = self.directory
            debounce[id]?.cancel()
            let work = DispatchWorkItem { [weak self] in
                do {
                    let fm = FileManager.default
                    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
                    let base = directory.appendingPathComponent(id.uuidString)
                    let file = base.appendingPathExtension("json")
                    if newValue == SavedDraft() {
                        if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
                    } else {
                        try JSONEncoder().encode(newValue).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    }
                    for ext in ["txt", "jpg"] { try? fm.removeItem(at: base.appendingPathExtension(ext)) }
                } catch { DispatchQueue.main.async { self?.onError?(error) } }
            }
            writes[id] = work
            debounce[id] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, let next = self.writes.removeValue(forKey: id) else { return }
                self.debounce.removeValue(forKey: id)
                self.queue.async(execute: next)
            }
        }
    }

    func remove(_ attachment: DraftAttachment, from id: UUID) {
        self[id].attachments.removeAll { $0.id == attachment.id }
        flush()
        queue.async { attachment.discard() }
    }
    func discard(_ id: UUID) {
        let attachments = self[id].attachments
        self[id] = SavedDraft()
        flush()
        queue.async { attachments.forEach { $0.discard() } }
    }
    func flush() {
        debounce.values.forEach { $0.cancel() }; debounce.removeAll()
        let pending = Array(writes.values)
        writes.removeAll()
        queue.sync { for work in pending where !work.isCancelled { work.perform() } }
    }
    func releaseCachedDrafts() { flush(); cache.removeAll(); loaded.removeAll() }

    nonisolated private static func collectUnusedAttachments(directory: URL) {
        let fm = FileManager.default
        guard let assets = try? fm.contentsOfDirectory(at: DraftAttachment.media, includingPropertiesForKeys: nil) else { return }
        do {
            let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            var referenced = Set<UUID>()
            for file in files where file.pathExtension == "json" {
                let draft = try JSONDecoder().decode(SavedDraft.self, from: Data(contentsOf: file))
                referenced.formUnion(draft.attachments.map(\.id))
            }
            for asset in assets {
                guard let id = UUID(uuidString: asset.deletingPathExtension().lastPathComponent), !referenced.contains(id) else { continue }
                if asset.pathExtension == "jpg" { try? fm.removeItem(at: asset) }
                if asset.pathExtension == "copy", let path = try? String(contentsOf: asset, encoding: .utf8) {
                    DraftAttachment(id: id, name: "", path: path).discard()
                }
            }
        } catch { /* Keep media whenever the complete reference set is unavailable. */ }
    }
}
