import Foundation
import SwiftUI

@MainActor @Observable final class WorkstationBackups {
    static let shared = WorkstationBackups()
    private let store = WorkstationArchive(workspace:Workspace())
    private let defaults = UserDefaults.standard
    private let bookmarkKey = "backupDirectoryBookmark"
    private(set) var working = false
    private(set) var message: String?
    private(set) var folderName = UserDefaults.standard.string(forKey:"backupDirectoryName")
    private(set) var lastBackup = UserDefaults.standard.object(forKey:"backupWritten") as? Date
    private var lastAttempt = Date.distantPast
    private(set) var pending = false
    private(set) var hasExport = false
    private(set) var canUndo = false
    var exportURL: URL { store.exported }

    func refresh() {
        pending = FileManager.default.fileExists(atPath:store.pending.path) || FileManager.default.fileExists(atPath:store.exportRequest.path)
        pending = pending || FileManager.default.fileExists(atPath:store.undoRequest.path)
        canUndo = FileManager.default.fileExists(atPath:store.recovery.path)
        hasExport = FileManager.default.fileExists(atPath:store.exported.path)
    }

    func connect(_ folder: URL) throws {
        let path = folder.resolvingSymlinksInPath().standardizedFileURL.path
        guard ![store.workspace.documents,store.workspace.support].contains(where:{
            let base = $0.resolvingSymlinksInPath().standardizedFileURL.path
            return path == base || path.hasPrefix(base + "/")
        }) else { throw PocketError("Choose a folder outside PocketPi, such as a folder in iCloud Drive.") }
        let data = try folder.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
        defaults.set(data,forKey:bookmarkKey)
        folderName = folder.lastPathComponent
        defaults.set(folderName,forKey:"backupDirectoryName")
        defaults.removeObject(forKey:"backupChecksum")
        message = nil
        lastAttempt = .distantPast
    }
    func disconnect() {
        defaults.removeObject(forKey:bookmarkKey)
        defaults.removeObject(forKey:"backupDirectoryName")
        defaults.removeObject(forKey:"backupChecksum")
        defaults.removeObject(forKey:"backupWritten")
        folderName = nil; lastBackup = nil; message = nil
    }
    func backup(force: Bool = false) async {
        guard !working, !pending, let data = defaults.data(forKey:bookmarkKey),
              force || Date().timeIntervalSince(lastAttempt) >= 15 * 60 else { return }
        working = true; lastAttempt = Date()
        defer { working = false }
        let previous = defaults.string(forKey:"backupChecksum")
        let id = defaults.string(forKey:"backupSourceID") ?? UUID().uuidString
        defaults.set(id,forKey:"backupSourceID")
        do {
            var stale = false
            let folder = try URL(resolvingBookmarkData:data,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
            let grant = PickedDocument(folder,inPlace:true)
            if stale { try connect(folder) }
            let store = self.store
            let checksum = try await Task.detached(priority:.utility) {
                try withExtendedLifetime(grant) {
                    try store.prepare()
                    let fm = FileManager.default
                    let temp = store.directory.appendingPathComponent(UUID().uuidString)
                    defer { try? fm.removeItem(at:temp) }
                    let prefix = "PocketPi-" + id + "-"
                    let checksum = try store.create(at:temp,linux:false,skipChecksum:force ? nil : previous)
                    guard fm.fileExists(atPath:temp.path) else { return checksum }
                    try Self.coordinate(folder,write:true) { accessible in
                        let backupFolder = accessible.appendingPathComponent("PocketPi Backups")
                        try fm.createDirectory(at:backupFolder,withIntermediateDirectories:true)
                        let staging = backupFolder.appendingPathComponent("." + UUID().uuidString + ".partial")
                        defer { try? fm.removeItem(at:staging) }
                        try fm.copyItem(at:temp,to:staging)
                        let stamp = UInt64(Date().timeIntervalSince1970 * 1000)
                        let file = backupFolder.appendingPathComponent(prefix + String(stamp) + ".tar.gz")
                        try fm.moveItem(at:staging,to:file)
                        let snapshots = try fm.contentsOfDirectory(at:backupFolder,includingPropertiesForKeys:nil).filter {
                            let name = $0.lastPathComponent
                            guard name.hasPrefix(prefix), name.hasSuffix(".tar.gz") else { return false }
                            return UInt64(name.dropFirst(prefix.count).dropLast(7)) != nil
                        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
                        for old in snapshots.dropFirst(3) { try? fm.removeItem(at:old) }
                    }
                    return checksum
                }
            }.value
            if checksum != previous || force || lastBackup == nil {
                lastBackup = Date(); defaults.set(lastBackup,forKey:"backupWritten")
            }
            defaults.set(checksum,forKey:"backupChecksum")
            message = nil
        } catch { message = error.localizedDescription }
    }

    nonisolated static func coordinate(_ url: URL, write: Bool, _ action: (URL) throws -> Void) throws {
        var error: NSError?
        var result: Result<Void, Error>?
        if write { NSFileCoordinator().coordinate(writingItemAt:url,options:.forMerging,error:&error) { loc in result = Result { try action(loc) } } }
        else { NSFileCoordinator().coordinate(readingItemAt:url,options:[],error:&error) { loc in result = Result { try action(loc) } } }
        if let error { throw error }
        guard let result else { throw PocketError("Files did not provide access to the backup.") }
        try result.get()
    }

    func requestUndo() {
        do {
            try Data().write(to:store.undoRequest,options:.atomic)
            message = "Close PocketPi and reopen it to return to your previous workstation."
            refresh()
        } catch { message = error.localizedDescription }
    }
    func requestExport() {
        do {
            try store.prepare()
            try Data().write(to:store.exportRequest,options:.atomic)
            message = "Close PocketPi in the App Switcher and reopen it. The archive will be available here."
            refresh()
        } catch { message = error.localizedDescription }
    }
    func restore(_ document: PickedDocument) async {
        guard !working && !pending else { return }
        working = true
        defer { working = false; refresh() }
        do {
            let store = self.store
            try await Task.detached(priority:.userInitiated) {
                try Self.coordinate(document.url,write:false) { try store.stageRestore(from:$0) }
            }.value
            message = "Backup verified. Close PocketPi in the App Switcher and reopen it to finish restoring."
        } catch { message = error.localizedDescription }
    }
}

struct BackupSettings: View {
    @State private var backups = WorkstationBackups.shared
    @State private var chooseFolder = false
    @State private var chooseArchive = false
    @State private var confirmRestore = false
    @State private var undo = false
    @State private var chosen: PickedDocument?
    @State private var error: String?
    var body: some View {
        List {
            Section {
                if let folder = backups.folderName {
                    LabeledContent("Backup folder",value:folder)
                    if let date = backups.lastBackup { LabeledContent("Last saved") { Text(date,format:.dateTime.month().day().hour().minute()) } }
                    Button("Back Up Now") { Task { await backups.backup(force:true) } }
                    Button("Turn Off Automatic Backups",role:.destructive) { backups.disconnect() }
                } else { Button("Choose iCloud Drive Folder") { chooseFolder = true } }
            } header: { Text("Automatic workstation backups") } footer: {
                Text("Choose a folder in iCloud Drive to share backups across your devices. PocketPi saves changed projects, chats, memory and configuration while open. Each device keeps its three most recent snapshots.")
            }
            Section {
                Button("Prepare Full System Archive") { backups.requestExport() }.disabled(backups.pending)
                if backups.hasExport { ShareLink(item:backups.exportURL) { Label("Save System Archive",systemImage:"square.and.arrow.up") } }
                Button("Restore from Backup…") { chooseArchive = true }.disabled(backups.pending)
                if backups.canUndo {
                    Button("Undo Last Restore",role:.destructive) { undo = true }.disabled(backups.pending)
                        .confirmationDialog("Return to the previous workstation?",isPresented:$undo,titleVisibility:.visible) {
                            Button("Undo Restore",role:.destructive) { backups.requestUndo() }
                        } message: { Text("Files changed since the restore will be replaced. Save a backup first if you want to keep them.") }
                }
            } header: { Text("Transfer workstation") } footer: {
                Text("A full archive also includes installed Linux software and your Linux home. Exports and restores run before Linux starts. Reconnect provider accounts and external folders after restoring.")
            }
            if backups.working { ProgressView("Transferring workstation…") }
            if let message = error ?? backups.message { Text(message).font(.callout) }
        }
        .disabled(backups.working)
        .navigationTitle("Backup and Restore")
        .onAppear { backups.refresh() }
        .workspacePicker(isPresented:$chooseFolder,kind:.folder,root:Workspace().documents) { item in
            do { try backups.connect(item.url); error = nil; Task { await backups.backup(force:true) } }
            catch { self.error = error.localizedDescription }
        }
        .workspacePicker(isPresented:$chooseArchive,kind:.archive,root:Workspace().documents) { item in
            chosen = item; confirmRestore = true
        }
        .confirmationDialog("Replace the workstation on this device?",isPresented:$confirmRestore,titleVisibility:.visible) {
            Button("Restore Workstation",role:.destructive) {
                if let chosen { Task { await backups.restore(chosen) } }
            }
            Button("Cancel",role:.cancel) { chosen = nil }
        } message: { Text("This replaces local projects, settings and chats on the next launch. A full system archive also replaces Linux. Only restore files from a source you trust.") }
    }
}

struct WorkstationLaunch: View {
    @State private var notebook: Notebook?
    @State private var issue: String?
    @State private var attempt = 0
    @State private var showWelcome = false
    var body: some View {
        Group {
            if let notebook {
                PocketView().environment(notebook)
                    .fullScreenCover(isPresented:$showWelcome) {
                        WelcomeSetup(book:notebook) {
                            UserDefaults.standard.removeObject(forKey:"welcomePending")
                            UserDefaults.standard.set(true,forKey:"completedWelcome")
                            showWelcome = false
                        }
                    }
            }
            else if let issue {
                ContentUnavailableView {
                    Label("Workstation transfer paused",systemImage:"externaldrive.badge.exclamationmark")
                } description: { Text(issue) } actions: {
                    Button("Try Again") { self.issue = nil; attempt += 1 }
                    if FileManager.default.fileExists(atPath:WorkstationArchive(workspace:Workspace()).pending.path) {
                        Button("Return to Previous Workstation") {
                            let archive = WorkstationArchive(workspace:Workspace())
                            do { try Data().write(to:archive.undoRequest,options:.atomic); self.issue = nil; attempt += 1 }
                            catch { self.issue = error.localizedDescription }
                        }
                    }
                    if FileManager.default.fileExists(atPath:WorkstationArchive(workspace:Workspace()).exportRequest.path) {
                        Button("Cancel Export and Open") {
                            do { try FileManager.default.removeItem(at:WorkstationArchive(workspace:Workspace()).exportRequest); self.issue = nil; attempt += 1 }
                            catch { self.issue = error.localizedDescription }
                        }
                    }
                }
            } else { ProgressView("Opening workstation…") }
        }.task(id:attempt) {
            guard notebook == nil else { return }
            do {
                try await Task.detached { try WorkstationArchive(workspace:Workspace()).performPending() }.value
                let workspace = Workspace()
                let existing = workspace.hasConfiguration || ["Linux-1.8.0-v1","Linux-1.0.2-v3"].contains {
                    FileManager.default.fileExists(atPath:workspace.support.appendingPathComponent($0).path)
                }
                showWelcome = !UserDefaults.standard.bool(forKey:"completedWelcome") && (!existing || UserDefaults.standard.bool(forKey:"welcomePending") && !workspace.hasConfiguration)
                if showWelcome { UserDefaults.standard.set(true,forKey:"welcomePending") }
                notebook = Notebook(); WorkstationBackups.shared.refresh()
            } catch { issue = error.localizedDescription }
        }
    }
}
