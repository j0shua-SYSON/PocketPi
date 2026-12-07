import Foundation
import OSLog
import Network

final class RPC {
    let workspace = Workspace()
    private let control = DispatchQueue(label: "PocketPi.Session", qos: .userInitiated)
    private var attemptedInitialResume = false
    private var booted = false
    private var running = false
    final class Generation {
        private let lock = NSLock()
        private var valid = true
        var isCurrent:Bool { lock.lock(); defer { lock.unlock() }; return valid }
        func invalidate() { lock.lock(); valid = false; lock.unlock() }
    }
    private var generation = Generation()
    private var child:(pid:Int32,launch:UInt64)?
    private var freshSession = false
    private let network = NWPathMonitor()
    var networkChanged:(Bool) -> Void = { _ in }
    private var restart = false
    private var queuedLogin:(id:String,provider:String)?
    private var activeLogin:String?
    private var resumeSession:(path:String,folder:UUID?)?
    private var input: FileHandle?
    private let folders = Folders()
    var folderList: ([MountedFolder], UUID?) -> Void = { _,_ in }
    var notice: (String) -> Void = { _ in }
    var record: ([String: Any], UUID?, Generation) -> Void = { _,_,_ in }
    var loginRecord: ([String:Any]) -> Void = { _ in }
    var failed: (String,Bool) -> Void = { _,_ in }
    var status: (RuntimePhase) -> Void = { _ in }
    var configurable: () -> Void = {}
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.j0shua.PocketPi", category: "Startup")

    func launch() {
        network.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            self.networkChanged(path.status == .satisfied)
            if self.booted && path.status == .satisfied { pp_refresh_dns() }
        }
        network.start(queue:control)
        control.async { self.startIfConfigured() }
    }
    deinit { network.cancel() }

    private func stopForRestart() {
        generation.invalidate()
        restart = true
        try? input?.close()
        input = nil
        guard let child else { return }
        control.asyncAfter(deadline:.now()+5) {
            guard self.restart, self.child?.pid == child.pid, self.child?.launch == child.launch else { return }
            self.status(.stopping)
            pp_end_process(child.pid,child.launch)
        }
    }

    func startTerminal(in folder:UUID?, columns:Int, rows:Int, completion:@escaping (Result<(OpaquePointer,FileHandle),Error>) -> Void) {
        control.async {
            let result = Result { () -> (OpaquePointer,FileHandle) in
                guard self.booted else { throw PocketError(String(localized:"The workspace is still opening. Try again in a moment.")) }
                var cwd = "/workspace"
                if let folder {
                    guard let entry = self.folders.entries.first(where: { $0.id == folder && !$0.needsAccess }) else {
                        throw PocketError(String(localized:"Reconnect this working folder before starting a shell."))
                    }
                    cwd = entry.point
                }
                var handle:OpaquePointer?, reader:Int32 = -1
                let status = pp_pty_start(cwd,Int32(columns),Int32(rows),&handle,&reader)
                guard status == 0, let handle else {
                    self.log.error("Terminal launch failed with status \(status)")
                    throw PocketError(String(localized:"The terminal couldn’t start. Reconnect the working folder and try again."))
                }
                return (handle,FileHandle(fileDescriptor:reader,closeOnDealloc:true))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func beginLogin(_ id:String, provider:String, session:String?, folder:UUID?) {
        control.async {
            self.resumeSession = session.map { ($0,folder) }
            self.queuedLogin = (id,provider)
            if self.running {
                self.stopForRestart()
            } else { self.startIfConfigured() }
        }
    }

    func answerLogin(_ id:String, prompt:String, value:String) {
        control.async {
            guard self.activeLogin == id else { return }
            try? self.write(["type":"answer","attempt":id,"id":prompt,"value":value])
        }
    }

    func cancelLogin(_ id:String) {
        control.async {
            if self.queuedLogin?.id == id { self.queuedLogin = nil }
            guard self.activeLogin == id else { return }
            try? self.write(["type":"cancel","attempt":id])
            try? self.input?.close()
            self.input = nil
        }
    }

    var folderIssue:(String?) -> Void = { _ in }
    func retryFolders() {
        control.async {
            guard self.booted else { return }
            for row in self.folders.entries where row.needsAccess && !row.connecting { self.restoreFolder(row.id) }
        }
    }
    private func restoreFolder(_ id:UUID) {
        folders.connect(id,on:control) {
            self.folderList(self.folders.entries,self.folders.active)
            if self.folders.active == id && self.folders.activeReady && !self.running { self.startIfConfigured() }
        }
    }
    func editFolders(_ operation: @escaping (Folders) throws -> Void) {
        control.async {
            guard self.booted else { self.notice("The workspace is still starting."); return }
            do {
                let old = self.folders.active, wasReady = self.folders.activeReady
                self.folderIssue(nil)
                try operation(self.folders)
                self.folderList(self.folders.entries,self.folders.active)
                if old != self.folders.active || !wasReady && self.folders.activeReady { self.reload() }
            } catch { self.folderIssue(error.localizedDescription) }
        }
    }

    func reload(continuing session:String? = nil,in folder:UUID? = nil,fresh:Bool = false) {
        control.async {
            self.resumeSession = session.map { ($0,folder) }
            self.freshSession = fresh
            if self.running {
                self.stopForRestart()
            } else {
                self.startIfConfigured()
            }
        }
    }

    private final class PackageJob {
        let source: String
        let install: Bool
        let progress: (String) -> Void
        let completion: (Result<Void, Error>) -> Void
        // Mutable fields are confined to control.
        var pid: Int32?
        var launch:UInt64 = 0
        var running = false
        var cancellation: String?
        init(_ source: String, install: Bool, progress: @escaping (String) -> Void, completion: @escaping (Result<Void,Error>) -> Void) {
            self.source = source; self.install = install; self.progress = progress; self.completion = completion
        }
    }
    private var packageJob: PackageJob?
    private let packages = DispatchQueue(label:"PocketPi.Packages",qos:.utility)

    func changePackage(_ source:String, install:Bool, session:String?, folder:UUID?, progress:@escaping (String) -> Void,
                       completion:@escaping (Result<Void,Error>) -> Void) {
        control.async {
            guard self.packageJob == nil else { DispatchQueue.main.async { completion(.failure(PocketError(String(localized:"Another package change is running.")))) }; return }
            let job = PackageJob(source,install:install,progress:progress,completion:completion)
            self.packageJob = job
            self.resumeSession = session.map { ($0,folder) }
            self.control.asyncAfter(deadline:.now()+180) { [weak self,weak job] in
                guard let self, let job, self.packageJob === job else { return }
                self.cancel(job,reason:"The package change timed out. Check the connection and try again.")
            }
            if self.running {
                self.stopForRestart()
            } else { self.startIfConfigured() }
        }
    }
    func cancelPackage() {
        control.async { if let job = self.packageJob { self.cancel(job,reason:"Package change cancelled.") } }
    }
    private func cancel(_ job:PackageJob,reason:String) {
        job.cancellation = reason
        if let pid = job.pid { pp_end_process(pid,job.launch) }
    }
    private func performPackage(_ job:PackageJob) {
        guard !job.running else { return }
        job.running = true
        let complete:(Result<Void,Error>) -> Void = { result in
            self.control.async {
                guard self.packageJob === job else { return }
                let final:Result<Void,Error> = job.cancellation.map { .failure(PocketError($0)) } ?? result
                job.pid = nil
                self.packageJob = nil
                DispatchQueue.main.async { job.completion(final) }
                self.startIfConfigured()
            }
        }
        do {
            let input = try FileHandle(forReadingFrom:URL(fileURLWithPath:"/dev/null"))
            defer { try? input.close() }
            let output = Pipe()
            let pid = pp_package(input.fileDescriptor,output.fileHandleForWriting.fileDescriptor,job.install ? 1 : 0,job.source)
            try? output.fileHandleForWriting.close()
            guard pid > 0 else {
                try? output.fileHandleForReading.close()
                throw PocketError(String(localized:"Pi couldn’t open its package manager. Try again after the workspace opens."))
            }
            job.pid = pid
            job.launch = pp_launch_id(pid)
            var tail = Data()
            let drained = DispatchGroup()
            drained.enter()
            PipeReader.drain(output.fileHandleForReading,on:packages) { chunk in
                tail.append(chunk); tail = Data(tail.suffix(4096))
                if let last = String(decoding:tail,as:UTF8.self).split(whereSeparator:\.isNewline).last {
                    let caption = String(last.prefix(180))
                    DispatchQueue.main.async { job.progress(caption) }
                }
            } finished: { drained.leave() }
            let waiter = Thread {
                let status = pp_wait(pid)
                drained.notify(queue:self.packages) {
                    if status == 0 {
                        complete(Result { })
                        return
                    }
                    let detail = String(decoding:tail,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
                    complete(.failure(PocketError(detail.isEmpty ? "Pi exited with status \(status)." : detail)))
                }
            }
            waiter.name = "PocketPi.Packages.Wait"
            waiter.start()
        } catch { complete(.failure(error)) }
    }

    private func startIfConfigured() {
        guard !running else { return }
        if let job = packageJob { performPackage(job); return }
        let login = queuedLogin
        queuedLogin = nil
        do {
            if !booted {
                try workspace.boot(notice:notice) { phase in
                    self.log.notice("\(phase.title, privacy: .public)")
                    self.status(phase)
                }
                booted = true
                folders.restoreSelection()
                folderList(folders.entries,folders.active)
                if let active = folders.active { restoreFolder(active) }
                control.async { for entry in self.folders.entries where entry.id != self.folders.active { self.restoreFolder(entry.id) } }
            }
            try PiSettingsFile(url:workspace.state.appendingPathComponent("settings.json")).commitPending()
            guard folders.activeReady else {
                if let login { queuedLogin = login }
                configurable()
                return
            }
            guard login != nil || workspace.hasConfiguration else {
                status(.providerNeeded)
                configurable()
                return
            }
            status(login == nil ? .loading : .signingIn)
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            if !attemptedInitialResume && login == nil {
                attemptedInitialResume = true
                let key = "lastSession." + (folders.active?.uuidString ?? "workspace")
                if resumeSession == nil, let path = UserDefaults.standard.string(forKey:key),
                   SessionIndex.url(for:path,in:workspace.state.appendingPathComponent("sessions")) != nil {
                    resumeSession = (path,folders.active)
                }
            }
            let session = resumeSession.flatMap { $0.folder == folders.active ? $0.path : nil }
            if login == nil { resumeSession = nil }
            let pid = pp_start(stdin.fileHandleForReading.fileDescriptor, stdout.fileHandleForWriting.fileDescriptor,
                               stderr.fileHandleForWriting.fileDescriptor, folders.cwd, login == nil ? (freshSession ? 2 : 0) : 1, session ?? "")
            guard pid > 0 else { throw PocketError(String(localized:"Pi failed to launch (\(pid)).")) }
            if login == nil { freshSession = false }
            generation.invalidate(); generation = Generation()
            child = (pid,pp_launch_id(pid))
            running = true
            activeLogin = login?.id
            try? stdin.fileHandleForReading.close()
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
            input = stdin.fileHandleForWriting
            let output = readOutput(stdout.fileHandleForReading, login:login?.id,folder:folders.active,generation:generation)
            let diagnostics = stderr.fileHandleForReading
            let logQueue = DispatchQueue(label:"PocketPi.Runtime.Diagnostics",qos:.utility)
            var tail = Data()
            PipeReader.drain(diagnostics,on:logQueue) { bytes in
                if login == nil { tail.append(bytes); tail = Data(tail.suffix(3000)) }
            } finished: {
                let diagnosticTail = String(decoding:tail,as:UTF8.self)
                let waiter = Thread {
                    let waitStatus = pp_wait(pid)
                    let reason = "Pi exited (wait status \(waitStatus)). " + diagnosticTail
                    output.notify(queue:self.control) {
                    self.child = nil
                    self.running = false
                    self.input = nil
                    self.activeLogin = nil
                    if let login {
                        // Only reaches the UI if no terminal record arrived before EOF.
                        self.loginRecord(["attempt":login.id,"outcome":"failed"])
                    }
                    if self.restart || login != nil {
                        self.restart = false
                        self.startIfConfigured()
                    } else {
                        self.reportFailure(reason)
                    }
                    }
                }
                waiter.name = "PocketPi.Runtime.Wait"
                waiter.start()
            }
            if let login {
                do { try write(["type":"begin","attempt":login.id,"provider":login.provider]) }
                catch { try? input?.close() }
            } else {
                for type in ["get_state","get_entries","get_available_models","get_available_thinking_levels","get_commands"] { send(["type":type,"id":"startup." + UUID().uuidString]) }
            }
        } catch {
            if let login {
                loginRecord(["attempt":login.id,"outcome":"failed"])
                startIfConfigured()
                return
            }
            reportFailure(error.localizedDescription,canRetry:!(error is Workspace.ReopenRequired))
        }
    }

    private func reportFailure(_ reason: String,canRetry:Bool = true) {
        #if DEBUG && targetEnvironment(simulator)
        FileHandle.standardError.write(Data((reason + "\n").utf8))
        #endif
        let stage = booted ? "Agent process" : "Workspace setup"
        let status = reason.range(of:"(?:wait status |launch \\()-?[0-9]+",options:.regularExpression).map { String(reason[$0]) } ?? "unavailable"
        let details = ["Component: " + stage, "Status: " + status,
                       "System: " + ProcessInfo.processInfo.operatingSystemVersionString,
                       "Build: " + (Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "?")]
        try? Data(details.joined(separator:"\n").utf8).write(to:workspace.support.appendingPathComponent("Runtime diagnostics.txt"),options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        failed(booted ? "Pi stopped before it finished. Reopen this chat or start a new one." : reason,canRetry)
        if booted { configurable() }
    }

    private func readOutput(_ pipe: FileHandle, login:String?,folder:UUID?,generation:Generation) -> DispatchGroup {
        let finished = DispatchGroup()
        finished.enter()
        let decoder = DispatchQueue(label:"PocketPi.Runtime.Events",qos:.userInitiated)
        var pending = Data()
        var searched = 0
        PipeReader.drain(pipe,on:decoder) { chunk in
                pending.append(chunk)
                var cursor = pending.startIndex
                var searchFrom = cursor + searched
                while let end = pending[searchFrom...].firstIndex(of: 10) {
                    if let value = try? JSONSerialization.jsonObject(with: pending[cursor..<end]) as? [String:Any] {
                        if let login {
                            if value["type"] as? String == "pocketpi_login", value["attempt"] as? String == login { self.loginRecord(value) }
                        } else if generation.isCurrent { self.record(value,folder,generation) }
                    }
                    cursor = pending.index(after: end)
                    searchFrom = cursor
                }
                if cursor != pending.startIndex { pending.removeSubrange(..<cursor) }
                searched = pending.count
        } finished: { finished.leave() }
        return finished
    }
    func send(_ value: [String: Any]) {
        control.async {
            do {
                guard !self.restart, self.input != nil, self.activeLogin == nil && self.queuedLogin == nil else { throw PocketError(String(localized:"Pi is restarting. Try this action again in a moment.")) }
                try self.write(value)
            } catch {
                guard let type = value["type"] as? String else { return }
                var reply:[String:Any] = ["type":"response","success":false,"command":type,"error":error.localizedDescription]
                reply["id"] = value["id"]
                self.record(reply,self.folders.active,self.generation)
            }
        }
    }
    private func write(_ value:[String:Any]) throws {
        guard let handle = input else { throw PocketError(String(localized:"Pi is still starting.")) }
        var data = try JSONSerialization.data(withJSONObject:value)
        data.append(10)
        try handle.write(contentsOf:data)
    }
}
