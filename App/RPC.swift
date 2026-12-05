import Foundation
import OSLog

// Pi owns the agent session. Read complete UTF-8 JSONL records off the UI thread.
final class RPC {
    let workspace = Workspace()
    private let writer = DispatchQueue(label: "PocketPi.Input")
    private var input: FileHandle?
    private var watch: DispatchSourceFileSystemObject?
    private var active = Set<URL>()
    private let modelQueue = DispatchQueue(label: "PocketPi.Models")
    var record: ([String: Any]) -> Void = { _ in }
    var failed: (String) -> Void = { _ in }
    var status: (String) -> Void = { _ in }
    private let log = Logger(subsystem:"io.github.j0shua-SYSON.PocketPi", category:"Startup")

    func launch() {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try self.workspace.boot { phase in
                    self.log.notice("\(phase, privacy:.public)")
                    #if DEBUG && targetEnvironment(simulator)
                    FileHandle.standardError.write(Data((phase + "\n").utf8))
                    #endif
                    self.status(phase)
                }
                try self.watchModelRequests()
                self.status("Loading Pi…")
                let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
                let pid = pp_start(stdin.fileHandleForReading.fileDescriptor, stdout.fileHandleForWriting.fileDescriptor,
                                   stderr.fileHandleForWriting.fileDescriptor)
                guard pid > 0 else { throw PocketError("Pi failed to launch (\(pid)).") }
                self.log.notice("Started Pi guest process \(pid)")
                #if DEBUG && targetEnvironment(simulator)
                FileHandle.standardError.write(Data("Started guest PID \(pid)\n".utf8))
                #endif
                try stdin.fileHandleForReading.close()
                try stdout.fileHandleForWriting.close()
                try stderr.fileHandleForWriting.close()
                self.writer.sync { self.input = stdin.fileHandleForWriting }
                self.readOutput(stdout.fileHandleForReading)
                let diagnostics = stderr.fileHandleForReading
                DispatchQueue.global().async {
                    var tail = Data()
                    while true {
                        let chunk = diagnostics.availableData
                        if chunk.isEmpty { break }
                        tail.append(chunk)
                        tail = Data(tail.suffix(3000))
                    }
                    let status = pp_wait(pid)
                    self.writer.async { self.input = nil }
                    let reason = "Pi exited (wait status \(status)). " + String(decoding: tail, as: UTF8.self)
                    #if DEBUG && targetEnvironment(simulator)
                    FileHandle.standardError.write(Data(reason.utf8))
                    #endif
                    self.failed(reason)
                }
                self.send(["type":"get_state"])
                self.send(["type":"get_messages"])
                self.send(["type":"get_available_models"])
            } catch {
                self.log.error("Pi startup failed: \(error.localizedDescription, privacy:.public)")
                #if DEBUG && targetEnvironment(simulator)
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                #endif
                self.failed(error.localizedDescription)
            }
        }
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
        writer.async {
            do {
                guard let handle = self.input else { throw PocketError("Pi is still starting.") }
                var data = try JSONSerialization.data(withJSONObject: value)
                data.append(10)
                try handle.write(contentsOf: data)
            } catch { self.failed(error.localizedDescription) }
        }
    }
    private func watchModelRequests() throws {
        let dir = workspace.bridge
        for path in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            where UUID(uuidString: path.deletingPathExtension().lastPathComponent) != nil {
            try FileManager.default.removeItem(at: path)
        }
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { throw PocketError("The on-device model bridge could not open.") }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: modelQueue)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in self?.scanRequests() }
        watch = source
        source.resume()
    }
    private func scanRequests() {
        let files = (try? FileManager.default.contentsOfDirectory(at: workspace.bridge, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "request" && !active.contains(file) {
            let base = file.deletingPathExtension()
            guard UUID(uuidString: base.lastPathComponent) != nil else { continue }
            let reply = base.appendingPathExtension("reply")
            guard !FileManager.default.fileExists(atPath: reply.path), let payload = try? Data(contentsOf: file) else { continue }
            active.insert(file)
            Task {
                let answer = await LocalModel.respond(payload)
                self.modelQueue.async {
                    defer { self.active.remove(file) }
                    guard FileManager.default.fileExists(atPath: file.path) else { return }
                    do { try JSONEncoder().encode(answer).write(to: reply, options: .atomic) }
                    catch { self.failed(error.localizedDescription) }
                }
            }
        }
    }
}
