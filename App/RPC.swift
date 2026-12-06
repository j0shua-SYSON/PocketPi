import Foundation
import OSLog

final class RPC {
    let workspace = Workspace()
    private let control = DispatchQueue(label: "PocketPi.Session", qos: .userInitiated)
    private var booted = false
    private var running = false
    private var restart = false
    private var queuedLogin:(id:String,provider:String)?
    private var activeLogin:String?
    private var beforeStart: (() throws -> Void)?
    private var resumeSession:(path:String,folder:UUID?)?
    private var input: FileHandle?
    private let folders = Folders()
    var folderList: ([MountedFolder], UUID?) -> Void = { _,_ in }
    var notice: (String) -> Void = { _ in }
    var record: ([String: Any], UUID?) -> Void = { _,_ in }
    var loginRecord: ([String:Any]) -> Void = { _ in }
    var failed: (String,Bool) -> Void = { _,_ in }
    var status: (String) -> Void = { _ in }
    var configurable: () -> Void = {}
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.j0shua.PocketPi", category: "Startup")

    func launch() { control.async { self.startIfConfigured() } }

    func startTerminal(in folder:UUID?, columns:Int, rows:Int, completion:@escaping (Result<(OpaquePointer,FileHandle),Error>) -> Void) {
        control.async {
            let result = Result { () -> (OpaquePointer,FileHandle) in
                guard self.booted else { throw PocketError("The Linux workspace is still starting.") }
                var cwd = "/workspace"
                if let folder {
                    guard let entry = self.folders.entries.first(where: { $0.id == folder && !$0.needsAccess }) else {
                        throw PocketError("Reconnect this working folder before starting a shell.")
                    }
                    cwd = entry.point
                }
                var handle:OpaquePointer?, reader:Int32 = -1
                let status = pp_pty_start(cwd,Int32(columns),Int32(rows),&handle,&reader)
                guard status == 0, let handle else { throw PocketError("Linux could not open a terminal (\(status)).") }
                return (handle,FileHandle(fileDescriptor:reader,closeOnDealloc:true))
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func beginLogin(_ id:String, provider:String) {
        control.async {
            self.queuedLogin = (id,provider)
            if self.running {
                self.restart = true
                try? self.input?.close()
                self.input = nil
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

    func editFolders(_ operation: @escaping (Folders) throws -> Void) {
        control.async {
            guard self.booted else { self.notice("The workspace is still starting."); return }
            do {
                let old = self.folders.active
                try operation(self.folders)
                self.folderList(self.folders.entries,self.folders.active)
                if old != self.folders.active { self.reload() }
            } catch { self.notice(error.localizedDescription) }
        }
    }

    func reload(continuing session:String? = nil,in folder:UUID? = nil,beforeStart: (() throws -> Void)? = nil) {
        control.async {
            self.resumeSession = session.map { ($0,folder) }
            if let beforeStart { self.beforeStart = beforeStart }
            if self.running {
                self.restart = true
                // EOF asks upstream Pi to flush the session and exit its RPC loop.
                try? self.input?.close()
                self.input = nil
            } else {
                self.startIfConfigured()
            }
        }
    }

    // Stop the interactive Pi process before its CLI updates the same settings.
    // Both the CLI and the subsequently resumed session use the same /state mount.
    func changePackage(_ source:String, install:Bool, session:String?, folder:UUID?, completion:@escaping (Result<Void,Error>) -> Void) {
        reload(continuing:session,in:folder) {
            let result = Result {
                let input = try FileHandle(forReadingFrom:URL(fileURLWithPath:"/dev/null"))
                defer { try? input.close() }
                let output = Pipe()
                let pid = pp_package(input.fileDescriptor,output.fileHandleForWriting.fileDescriptor,install ? 1 : 0,source)
                try? output.fileHandleForWriting.close()
                defer { try? output.fileHandleForReading.close() }
                guard pid > 0 else { throw PocketError("Pi could not start its package manager (\(pid)).") }
                var tail = Data()
                while true {
                    let chunk = output.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    tail.append(chunk)
                    if tail.count > 2048 { tail = Data(tail.suffix(2048)) }
                }
                let status = pp_wait(pid)
                guard status == 0 else {
                    let message = String(decoding:tail,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
                    throw PocketError(message.isEmpty ? "Pi’s package command exited with status \(status)." : message)
                }
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func startIfConfigured() {
        guard !running else { return }
        let login = queuedLogin
        queuedLogin = nil
        do {
            if !booted {
                try workspace.boot { phase in
                    self.log.notice("\(phase, privacy: .public)")
                    self.status(phase)
                }
                booted = true
                let unavailable = folders.restore()
                folderList(folders.entries,folders.active)
                if !unavailable.isEmpty { notice("Renew access in Files for " + unavailable.joined(separator:", ")) }
            }
            if let prepare = beforeStart {
                beforeStart = nil
                do { try prepare() } catch { notice(error.localizedDescription) }
            }
            guard login != nil || workspace.hasConfiguration else {
                status("Connect a Pi provider")
                configurable()
                return
            }
            status(login == nil ? "Loading Pi…" : "Starting sign-in…")
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            let session = resumeSession.flatMap { $0.folder == folders.active ? $0.path : nil }
            if login == nil { resumeSession = nil }
            let pid = pp_start(stdin.fileHandleForReading.fileDescriptor, stdout.fileHandleForWriting.fileDescriptor,
                               stderr.fileHandleForWriting.fileDescriptor, folders.cwd, login == nil ? 0 : 1, session ?? "")
            guard pid > 0 else { throw PocketError("Pi failed to launch (\(pid)).") }
            running = true
            activeLogin = login?.id
            try? stdin.fileHandleForReading.close()
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
            input = stdin.fileHandleForWriting
            let output = readOutput(stdout.fileHandleForReading, login:login?.id,folder:folders.active)
            let diagnostics = stderr.fileHandleForReading
            DispatchQueue.global().async {
                var tail = Data()
                while true {
                    let bytes = diagnostics.availableData
                    if bytes.isEmpty { break }
                    if login == nil {
                        tail.append(bytes)
                        tail = Data(tail.suffix(3000))
                    }
                }
                let waitStatus = pp_wait(pid)
                output.wait()
                let reason = "Pi exited (wait status \(waitStatus)). " + String(decoding: tail, as: UTF8.self)
                self.control.async {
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
            if let login {
                do { try write(["type":"begin","attempt":login.id,"provider":login.provider]) }
                catch { try? input?.close() }
            } else {
                for type in ["get_state","get_messages","get_available_models","get_available_thinking_levels","get_commands"] { send(["type":type]) }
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
        failed(reason,canRetry)
        if booted { configurable() }
    }

    private func readOutput(_ pipe: FileHandle, login:String?,folder:UUID?) -> DispatchGroup {
        let finished = DispatchGroup()
        finished.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { finished.leave() }
            var pending = Data()
            while true {
                let chunk = pipe.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                var cursor = pending.startIndex
                while let end = pending[cursor...].firstIndex(of: 10) {
                    if let value = try? JSONSerialization.jsonObject(with: pending[cursor..<end]) as? [String:Any] {
                        if let login {
                            if value["type"] as? String == "pocketpi_login", value["attempt"] as? String == login { self.loginRecord(value) }
                        } else { self.record(value,folder) }
                    }
                    cursor = pending.index(after: end)
                }
                if cursor != pending.startIndex { pending.removeSubrange(..<cursor) }
            }
        }
        return finished
    }
    func send(_ value: [String: Any]) {
        control.async {
            guard self.activeLogin == nil && self.queuedLogin == nil else { return }
            do { try self.write(value) } catch { self.failed(error.localizedDescription,true) }
        }
    }
    private func write(_ value:[String:Any]) throws {
        guard let handle = input else { throw PocketError("Pi is still starting.") }
        var data = try JSONSerialization.data(withJSONObject:value)
        data.append(10)
        try handle.write(contentsOf:data)
    }
}
