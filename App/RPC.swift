import Foundation
import OSLog

final class RPC {
    let workspace = Workspace()
    private let control = DispatchQueue(label: "PocketPi.Session", qos: .userInitiated)
    private var booted = false
    private var running = false
    private var restart = false
    private var beforeStart: (() throws -> Void)?
    private var input: FileHandle?
    private let folders = Folders()
    var folderList: ([MountedFolder], UUID?) -> Void = { _,_ in }
    var notice: (String) -> Void = { _ in }
    var record: ([String: Any]) -> Void = { _ in }
    var failed: (String) -> Void = { _ in }
    var status: (String) -> Void = { _ in }
    var configurable: () -> Void = {}
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.j0shua.PocketPi", category: "Startup")

    func launch() { control.async { self.startIfConfigured() } }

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

    func reload(beforeStart: (() throws -> Void)? = nil) {
        control.async {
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

    private func startIfConfigured() {
        guard !running else { return }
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
            guard workspace.hasConfiguration else {
                status("Connect a Pi provider")
                configurable()
                return
            }
            status("Loading Pi…")
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            let pid = pp_start(stdin.fileHandleForReading.fileDescriptor, stdout.fileHandleForWriting.fileDescriptor,
                               stderr.fileHandleForWriting.fileDescriptor, folders.cwd)
            guard pid > 0 else { throw PocketError("Pi failed to launch (\(pid)).") }
            running = true
            try? stdin.fileHandleForReading.close()
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
            input = stdin.fileHandleForWriting
            readOutput(stdout.fileHandleForReading)
            let diagnostics = stderr.fileHandleForReading
            DispatchQueue.global().async {
                var tail = Data()
                while true {
                    let bytes = diagnostics.availableData
                    if bytes.isEmpty { break }
                    tail.append(bytes)
                    tail = Data(tail.suffix(3000))
                }
                let waitStatus = pp_wait(pid)
                let reason = "Pi exited (wait status \(waitStatus)). " + String(decoding: tail, as: UTF8.self)
                self.control.async {
                    self.running = false
                    self.input = nil
                    if self.restart {
                        self.restart = false
                        self.startIfConfigured()
                    } else {
                        self.reportFailure(reason)
                    }
                }
            }
            for type in ["get_state","get_messages","get_available_models","get_available_thinking_levels","get_commands"] { send(["type":type]) }
        } catch {
            reportFailure(error.localizedDescription)
        }
    }

    private func reportFailure(_ reason: String) {
        #if DEBUG && targetEnvironment(simulator)
        FileHandle.standardError.write(Data((reason + "\n").utf8))
        #endif
        failed(reason)
        if booted { configurable() }
    }

    private func readOutput(_ pipe: FileHandle) {
        DispatchQueue.global(qos: .userInitiated).async {
            var pending = Data()
            while true {
                let chunk = pipe.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                var cursor = pending.startIndex
                while let end = pending[cursor...].firstIndex(of: 10) {
                    if let value = try? JSONSerialization.jsonObject(with: pending[cursor..<end]) as? [String:Any] {
                        self.record(value)
                    }
                    cursor = pending.index(after: end)
                }
                if cursor != pending.startIndex { pending.removeSubrange(..<cursor) }
            }
        }
    }
    func send(_ value: [String: Any]) {
        control.async {
            do {
                guard let handle = self.input else { throw PocketError("Pi is still starting.") }
                var data = try JSONSerialization.data(withJSONObject: value)
                data.append(10)
                try handle.write(contentsOf: data)
            } catch { self.failed(error.localizedDescription) }
        }
    }
}
