import Foundation
import Darwin
import SwiftUI
import SwiftTerm

@MainActor
final class PocketTerminalSession: ObservableObject {
    enum Phase: Equatable { case idle, starting, running, stopped(String) }
    @Published private(set) var phase = Phase.idle
    lazy var display = PocketTerminalDisplay(session:self)
    private let rpc:RPC
    private let folder:UUID?
    private var columns = 80, rows = 24
    private var connection:TerminalConnection?

    init(rpc:RPC,folder:UUID?) { self.rpc = rpc; self.folder = folder }
    func start() {
        guard phase != .starting && phase != .running else { return }
        phase = .starting
        rpc.startTerminal(in:folder,columns:columns,rows:rows) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error): self.phase = .stopped(error.localizedDescription)
            case .success(let (handle,reader)):
                let connection = TerminalConnection(handle:handle)
                self.connection = connection
                self.phase = .running
                connection.resize(columns:self.columns,rows:self.rows)
                connection.run(reader:reader,output:{ [weak self] bytes in
                    self?.display.feed(byteArray:bytes[...])
                },finished:{ [weak self] status in
                    self?.connection = nil
                    self?.phase = .stopped(status == 0 ? "Shell exited." : "Shell exited with status \(status).")
                })
            }
        }
    }
    func send(_ bytes:ArraySlice<UInt8>) { connection?.send(Array(bytes)) }
    func resize(cols:Int,rows:Int) {
        guard cols > 0, rows > 0, cols <= Int(UInt16.max), rows <= Int(UInt16.max) else { return }
        self.columns = cols; self.rows = rows
        connection?.resize(columns:cols,rows:rows)
    }
}

// Keep the PTY handle and queued input on one serial queue. The display reader
// drains independently, including when the guest echoes a large paste.
private final class TerminalConnection {
    private let queue = DispatchQueue(label:"PocketPi.Terminal.IO",qos:.userInitiated)
    private var handle:OpaquePointer?
    private var pending = Data()
    private var writing = false
    private var timer:DispatchSourceTimer?
    init(handle:OpaquePointer) { self.handle = handle }

    func run(reader:FileHandle,output:@escaping @MainActor ([UInt8]) -> Void,finished:@escaping @MainActor (Int32) -> Void) {
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos:.userInitiated).async {
            defer { try? reader.close(); drained.leave() }
            var buffer = [UInt8](repeating:0,count:16384)
            while true {
                let count = buffer.withUnsafeMutableBytes { Darwin.read(reader.fileDescriptor,$0.baseAddress,$0.count) }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return }
                let chunk = Array(buffer.prefix(count))
                DispatchQueue.main.sync { output(chunk) }
            }
        }
        queue.async {
            let timer = DispatchSource.makeTimerSource(queue:self.queue)
            self.timer = timer
            timer.schedule(deadline:.now()+1,repeating:1,leeway:.milliseconds(250))
            timer.setEventHandler {
                guard let handle = self.handle else { return }
                var status:Int32 = 0
                let ended = pp_pty_status(handle,&status)
                guard ended != 0 else { return }
                self.handle = nil
                self.pending.removeAll()
                timer.cancel()
                self.timer = nil
                pp_pty_release(handle)
                let code = ended < 0 ? ended : status
                drained.notify(queue:.main) { finished(code) }
            }
            timer.resume()
        }
    }
    func resize(columns:Int,rows:Int) {
        queue.async { if let handle = self.handle { pp_pty_resize(handle,Int32(columns),Int32(rows)) } }
    }
    func send(_ bytes:[UInt8]) {
        guard !bytes.isEmpty else { return }
        queue.async {
            guard self.handle != nil else { return }
            self.pending.append(contentsOf:bytes)
            if !self.writing { self.writing = true; self.drainInput() }
        }
    }
    private func drainInput() {
        guard let handle, !pending.isEmpty else { writing = false; return }
        let count = pending.withUnsafeBytes {
            pp_pty_input(handle,$0.bindMemory(to:UInt8.self).baseAddress,Int32(min(1024,$0.count)))
        }
        if count < 0 { pending.removeAll(); writing = false; return }
        if count > 0 { pending.removeFirst(Int(count)) }
        if pending.isEmpty { writing = false }
        else if count == 0 { queue.asyncAfter(deadline:.now()+0.02) { self.drainInput() } }
        else { queue.async { self.drainInput() } }
    }
}
