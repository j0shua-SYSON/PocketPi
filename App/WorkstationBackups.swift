import BackgroundTasks
import Foundation
import SwiftUI

@MainActor @Observable final class WorkstationBackups {
    static let shared = WorkstationBackups()
    private let store = WorkstationArchive(workspace:Workspace())
    private let defaults = UserDefaults.standard
    private static let taskID = "com.j0shua.PocketPi.backup"
    private var registered = false
    var workstationBusy: () -> Bool = { false }
    private let bookmarkKey = "backupDirectoryBookmark"
    private(set) var working = false
    private(set) var message: String?
    private(set) var folderName = UserDefaults.standard.string(forKey:"backupDirectoryName")
    private(set) var lastBackup = UserDefaults.standard.object(forKey:"backupWritten") as? Date
    struct Snapshot: Identifiable {
        let url: URL
        let source: String
        let date: Date
        var id: URL { url }
    }
    private(set) var snapshots = [Snapshot]()
    private(set) var included = Set(UserDefaults.standard.stringArray(forKey:"backupIncludedFolderIDs") ?? [])
    func include(_ id:String,_ value:Bool) {
        if value { included.insert(id) } else { included.remove(id) }
        defaults.set(included.sorted(),forKey:"backupIncludedFolderIDs")
        defaults.removeObject(forKey:"backupSnapshot"); defaults.removeObject(forKey:"backupChecksum"); lastAttempt = .distantPast
    }
    private func resolveFolder() throws -> PickedDocument {
        guard let data = defaults.data(forKey:bookmarkKey) else { throw PocketError("Choose your backup folder first.") }
        var stale = false
        let url = try URL(resolvingBookmarkData:data,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
        let grant = PickedDocument(url,inPlace:true)
        if stale { try connect(url) }
        return grant
    }
    func loadSnapshots() async {
        guard folderName != nil else { snapshots = []; return }
        do {
            let grant = try resolveFolder()
            let rows: [Snapshot] = try await Task.detached(priority:.utility) {
                try withExtendedLifetime(grant) {
                    var rows = [Snapshot]()
                    try Self.coordinate(grant.url,write:false) { folder in
                        let child = folder.appendingPathComponent("PocketPi Backups")
                        guard FileManager.default.fileExists(atPath:child.path) else { return }
                        for url in try FileManager.default.contentsOfDirectory(at:child,includingPropertiesForKeys:nil) {
                            let name = url.lastPathComponent
                            guard name.hasPrefix("PocketPi-"), name.hasSuffix(".tar.gz") else { continue }
                            let parts = name.dropFirst("PocketPi-".count).dropLast(7)
                            guard let split = parts.lastIndex(of:"-"), let device = UUID(uuidString:String(parts[..<split])),
                                  let stamp = UInt64(parts[parts.index(after:split)...]) else { continue }
                            rows.append(Snapshot(url:url,source:device.uuidString,date:Date(timeIntervalSince1970:Double(stamp)/1000)))
                        }
                    }
                    return rows.sorted { $0.date > $1.date }
                }
            }.value
            snapshots = rows
        } catch { message = error.localizedDescription }
    }
    func restoreSnapshot(_ snapshot:Snapshot) async {
        do {
            let grant = try resolveFolder()
            guard Folders.workspacePath(snapshot.url,root:grant.url)?.hasPrefix("PocketPi Backups/") == true else { throw PocketError("Choose the backup folder again.") }
            await restore(PickedDocument(snapshot.url,inPlace:true))
            withExtendedLifetime(grant) {}
        } catch { message = error.localizedDescription }
    }
    func sourceName(_ snapshot: Snapshot) -> String {
        snapshot.source == defaults.string(forKey:"backupSourceID") ? "This device" : "Device " + String(snapshot.source.prefix(6))
    }
    private var lastAttempt = Date.distantPast
    private(set) var pending = false
    private(set) var hasExport = false
    private(set) var canUndo = false
    var exportURL: URL { store.exported }

    func registerBackgroundDelivery() {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier:Self.taskID,using:.main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self else { task.setTaskCompleted(success:false); return }
                self.schedule()
                self.refresh()
                var finished = false
                let finish: @MainActor (Bool) -> Void = { success in
                    guard !finished else { return }
                    finished = true; task.expirationHandler = nil
                    task.setTaskCompleted(success:success)
                }
                let operation = Task { @MainActor in
                    guard !self.pending, !self.working, !self.workstationBusy() else { finish(false); return }
                    await self.backup()
                    if !Task.isCancelled { finish(self.message == nil) }
                }
                task.expirationHandler = {
                    Task { @MainActor in operation.cancel(); finish(false) }
                }
            }
        }
        schedule()
    }
    private func schedule() {
        guard registered, defaults.data(forKey:bookmarkKey) != nil else { return }
        let request = BGProcessingTaskRequest(identifier:Self.taskID)
        request.requiresExternalPower = true
        request.earliestBeginDate = Date().addingTimeInterval(6 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }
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
        defaults.removeObject(forKey:"backupSnapshot"); defaults.removeObject(forKey:"backupChecksum")
        message = nil
        lastAttempt = .distantPast
        schedule()
    }
    func disconnect() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:Self.taskID)
        defaults.removeObject(forKey:bookmarkKey)
        defaults.removeObject(forKey:"backupDirectoryName")
        defaults.removeObject(forKey:"backupSnapshot"); defaults.removeObject(forKey:"backupChecksum")
        defaults.removeObject(forKey:"backupWritten")
        folderName = nil; lastBackup = nil; snapshots = []; message = nil
    }
    func backup(force: Bool = false) async {
        guard !workstationBusy() else {
            if force { message = String(localized:"Wait for Pi to finish before backing up.") }
            return
        }
        guard !working, !pending, let data = defaults.data(forKey:bookmarkKey),
              force || Date().timeIntervalSince(lastAttempt) >= 15 * 60 else { return }
        working = true; lastAttempt = Date()
        defer { working = false }
        let snapshot = defaults.dictionary(forKey:"backupSnapshot") as? [String:String]
        let previous = snapshot?["checksum"]
        let id = defaults.string(forKey:"backupSourceID") ?? UUID().uuidString
        defaults.set(id,forKey:"backupSourceID")
        do {
            var stale = false
            let folder = try URL(resolvingBookmarkData:data,options:.withoutUI,relativeTo:nil,bookmarkDataIsStale:&stale)
            let grant = PickedDocument(folder,inPlace:true)
            if stale { try connect(folder) }
            let store = self.store
            let destination = defaults.data(forKey:bookmarkKey)
            let operation = Task.detached(priority:.utility) { () throws -> (String,String?) in
                try withExtendedLifetime(grant) {
                    try store.prepare()
                    let fm = FileManager.default
                    let temp = store.directory.appendingPathComponent(UUID().uuidString)
                    defer { try? fm.removeItem(at:temp) }
                    let prefix = "PocketPi-" + id + "-"
                    var stillPresent = false
                    if !force, previous != nil, let saved = snapshot?["file"], saved.hasPrefix(prefix), !saved.contains("/") {
                        try Self.coordinate(folder,write:false) { accessible in
                            let dir = accessible.appendingPathComponent("PocketPi Backups")
                            if fm.fileExists(atPath:dir.path) {
                                let file = dir.appendingPathComponent(saved)
                                let info = try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                                stillPresent = info?.isRegularFile == true && info?.isSymbolicLink != true && (info?.fileSize ?? 0) > 0
                            }
                        }
                    }
                    let checksum = try store.create(at:temp,linux:false,skipChecksum:stillPresent ? previous : nil,backupFolder:folder)
                    try Task.checkCancellation()
                    guard fm.fileExists(atPath:temp.path) else { return (checksum,nil) }
                    let name = prefix + String(UInt64(Date().timeIntervalSince1970 * 1000)) + ".tar.gz"
                    try Self.coordinate(folder,write:true) { accessible in
                        let backupFolder = accessible.appendingPathComponent("PocketPi Backups")
                        try fm.createDirectory(at:backupFolder,withIntermediateDirectories:true)
                        let staging = backupFolder.appendingPathComponent("." + UUID().uuidString + ".partial")
                        defer { try? fm.removeItem(at:staging) }
                        try fm.copyItem(at:temp,to:staging)
                        let file = backupFolder.appendingPathComponent(name)
                        try Task.checkCancellation()
                        try fm.moveItem(at:staging,to:file)
                        let snapshots = try fm.contentsOfDirectory(at:backupFolder,includingPropertiesForKeys:nil).filter {
                            let name = $0.lastPathComponent
                            let info = try? $0.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                            guard info?.isRegularFile == true, info?.isSymbolicLink != true, name != file.lastPathComponent,
                                  name.hasPrefix(prefix), name.hasSuffix(".tar.gz") else { return false }
                            return UInt64(name.dropFirst(prefix.count).dropLast(7)) != nil
                        }.sorted { $0.lastPathComponent > $1.lastPathComponent }
                        for old in snapshots.dropFirst(2) { try? fm.removeItem(at:old) }
                    }
                    return (checksum,name)
                }
            }
            let (checksum,written) = try await withTaskCancellationHandler(operation:{ try await operation.value },onCancel:{ operation.cancel() })
            guard defaults.data(forKey:bookmarkKey) == destination else { return }
            if let written {
                defaults.set(["checksum":checksum,"file":written],forKey:"backupSnapshot")
                lastBackup = Date(); defaults.set(lastBackup,forKey:"backupWritten")
            }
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
            try store.requestUndo()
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
    @State private var selectedSnapshot: WorkstationBackups.Snapshot?
    @State private var error: String?
    var body: some View {
        List {
            Section {
                if let folder = backups.folderName {
                    LabeledContent("Backup Folder",value:folder)
                    if let date = backups.lastBackup { LabeledContent("Last Saved") { Text(date,format:.dateTime.month().day().hour().minute()) } }
                    Button("Back Up Now") { Task { await backups.backup(force:true) } }
                    Button("Turn Off Automatic Backups",role:.destructive) { backups.disconnect() }
                } else { Button("Choose iCloud Drive Folder") { chooseFolder = true } }
            } header: { Text("Automatic workstation backups") } footer: {
                Text("Choose a folder in iCloud Drive to share backups across your devices. PocketPi saves changed projects, chats, memory and configuration while open and when iOS grants background time on power. Each device keeps its three most recent snapshots.")
            }
            let external = Folders.savedEntries().filter { $0.workspacePath == nil }
            if !external.isEmpty {
                Section {
                    ForEach(external) { row in
                        Toggle(row.name,isOn:Binding(get:{ backups.included.contains(row.id.uuidString) },set:{ backups.include(row.id.uuidString,$0) }))
                    }
                } header: { Text("Include connected folders") } footer: {
                    Text("Selected folders are copied into your backup and restored as local projects. Other external folders can be reconnected in Files.")
                }
            }
            if backups.folderName != nil {
                Section("Available Snapshots") {
                    Button("Refresh Snapshots") { Task { await backups.loadSnapshots() } }
                    ForEach(backups.snapshots) { snapshot in
                        Button { chosen = nil; selectedSnapshot = snapshot; confirmRestore = true } label: {
                            LabeledContent(backups.sourceName(snapshot)) { Text(snapshot.date,format:.dateTime.month().day().hour().minute()) }
                        }.disabled(backups.pending)
                    }
                }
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
        .navigationTitle("Backup and Restore").navigationBarTitleDisplayMode(.inline)
        .onAppear { backups.refresh() }
        .task(id:backups.lastBackup) { await backups.loadSnapshots() }
        // Opens the Files app directly: the backup folder has to be outside PocketPi.
        .workspacePicker(isPresented:$chooseFolder,kind:.backupFolder,root:Workspace().documents) { item in
            do { try backups.connect(item.url); error = nil; Task { await backups.backup(force:true) } }
            catch { self.error = error.localizedDescription }
        }
        .workspacePicker(isPresented:$chooseArchive,kind:.archive,root:Workspace().documents) { item in
            selectedSnapshot = nil; chosen = item; confirmRestore = true
        }
        .confirmationDialog("Replace the workstation on this device?",isPresented:$confirmRestore,titleVisibility:.visible) {
            Button("Restore Workstation",role:.destructive) {
                if let selectedSnapshot { Task { await backups.restoreSnapshot(selectedSnapshot) } }
                else if let chosen { Task { await backups.restore(chosen) } }
            }
            Button("Cancel",role:.cancel) { chosen = nil }
        } message: { Text("This replaces local projects, settings and chats on the next launch. A full system archive also replaces Linux. Only restore files from a source you trust. Local project secrets will be paused until you enable them again in Secrets.") }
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
                        WelcomeSetup(book:notebook,firstLaunch:true) {
                            UserDefaults.standard.removeObject(forKey:"welcomePending")
                            UserDefaults.standard.set(true,forKey:"completedWelcome")
                            showWelcome = false
                        }
                    }
            }
            else if let issue {
                ContentUnavailableView {
                    Label("Workstation Transfer Paused",systemImage:"externaldrive.badge.exclamationmark")
                } description: { Text(issue) } actions: {
                    Button("Try Again") { self.issue = nil; attempt += 1 }
                    if FileManager.default.fileExists(atPath:WorkstationArchive(workspace:Workspace()).pending.path) {
                        Button("Return to Previous Workstation") {
                            let archive = WorkstationArchive(workspace:Workspace())
                            do { try archive.requestUndo(); self.issue = nil; attempt += 1 }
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
            } else {
                // Usually instant; a spinner only appears if opening actually takes a moment, so launch doesn't flash.
                DelayedProgress("Opening PocketPi…").frame(maxWidth:.infinity,maxHeight:.infinity).background(Color(uiColor:.systemBackground))
            }
        }
        .modifier(AppLockCover())
        .task(id:attempt) {
            guard notebook == nil else { return }
            do {
                try await Task.detached { try WorkstationArchive(workspace:Workspace()).performPending() }.value
                let workspace = Workspace()
                let configured = workspace.hasConfiguration
                let existing = configured || ["Linux-1.8.0-v1","Linux-1.0.2-v3"].contains {
                    FileManager.default.fileExists(atPath:workspace.support.appendingPathComponent($0).path)
                }
                showWelcome = !UserDefaults.standard.bool(forKey:"completedWelcome") && (!existing || UserDefaults.standard.bool(forKey:"welcomePending"))
                if showWelcome { UserDefaults.standard.set(true,forKey:"welcomePending") }
                notebook = Notebook(); WorkstationBackups.shared.refresh()
            } catch { issue = error.localizedDescription }
        }
    }
}
