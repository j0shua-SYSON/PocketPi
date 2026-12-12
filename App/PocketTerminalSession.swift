import Foundation
import Darwin
import SwiftUI
import SwiftTerm

@MainActor
final class WindowTerminals:ObservableObject {
    private var sessions:[UUID?:PocketTerminalSession] = [:]
    func session(in folder:UUID?,rpc:RPC,background:BackgroundActivity) -> PocketTerminalSession {
        if let session = sessions[folder] { return session }
        let session = PocketTerminalSession(rpc:rpc,folder:folder,background:background)
        sessions[folder] = session
        return session
    }
    func close(_ id:UUID,completion:@escaping () -> Void) {
        guard let session = sessions.removeValue(forKey:id) else { completion(); return }
        session.close { withExtendedLifetime(session) { completion() } }
    }
    func keepFolders(_ mounted:Set<UUID>) {
        sessions = sessions.filter { $0.key.map(mounted.contains) ?? true }
    }
}

@MainActor
final class PocketTerminalSession: ObservableObject {
    enum Phase: Equatable { case idle, starting, running, stopped(String) }
    @Published private(set) var phase = Phase.idle
    /// A program other than the shell (vim, htop, pi, a build) is in the foreground.
    @Published private(set) var programRunning = false
    lazy var display = PocketTerminalDisplay(session:self)
    private let rpc:RPC
    private let folder:UUID?
    private var columns = 80, rows = 24
    private var connection:TerminalConnection?

    private let background: BackgroundActivity
    private let activityReason = "terminal." + UUID().uuidString
    init(rpc:RPC,folder:UUID?,background:BackgroundActivity) { self.rpc = rpc; self.folder = folder; self.background = background }
    deinit { connection?.end() }
    private var afterClose:(() -> Void)?
    func end() { connection?.end() }
    func close(_ completion:@escaping () -> Void) {
        if phase == .starting || phase == .running { afterClose = completion; end() }
        else { completion() }
    }
    func start() {
        guard phase != .starting && phase != .running else { return }
        if case .stopped = phase {
            // DECSTR alone leaves a crashed program's alternate screen, mouse reporting, bracketed paste,
            // focus events and keyboard protocol on, so the new shell would inherit them. Turn each off first.
            display.feed(text:"\u{1b}[?1049l\u{1b}[?1000l\u{1b}[?1002l\u{1b}[?1003l\u{1b}[?1006l\u{1b}[?1004l\u{1b}[?2004l\u{1b}[<99u\u{1b}[!p")
            display.feed(text:"\r\n── New shell ──\r\n")
        }
        phase = .starting
        rpc.startTerminal(in:folder,columns:columns,rows:rows) { result in
            switch result {
            case .failure(let error): self.phase = .stopped(error.localizedDescription); self.afterClose?(); self.afterClose = nil
            case .success(let (handle,reader)):
                let connection = TerminalConnection(handle:handle)
                self.connection = connection
                self.phase = .running
                connection.resize(columns:self.columns,rows:self.rows)
                let sender = self.display.feedSender
                let reason = self.activityReason, background = self.background
                connection.run(reader:reader,activity:{ [weak self] running in
                    background.set(reason,active:running)
                    self?.programRunning = running
                },output:{ bytes in
                    sender.feed(byteArray:bytes[...])
                },finished:{ [weak self] status in
                    self?.connection = nil
                    let message = status == 0 ? "Shell ended." : "Shell ended with status \(status)."
                    self?.phase = .stopped(message)
                    self?.afterClose?(); self?.afterClose = nil
                    UIAccessibility.post(notification:.announcement,argument:message)
                })
                if self.afterClose != nil { connection.end() }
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
    private var closing = false
    private var foregroundJob = false
    private var foregroundChanged:(@MainActor (Bool)->Void)?
    private func updateForeground() {
        guard let handle else { return }
        let job = pp_pty_foreground_job(handle) != 0
        if job != foregroundJob {
            foregroundJob = job
            let changed = foregroundChanged
            DispatchQueue.main.async { changed?(job) }
        }
    }
    init(handle:OpaquePointer) { self.handle = handle }

    func run(reader:FileHandle,activity:@escaping @MainActor (Bool)->Void,output:@escaping ([UInt8]) -> Void,finished:@escaping @MainActor (Int32) -> Void) {
        queue.async {
            guard let handle = self.handle else { return }
            self.foregroundChanged = activity
            let changes = DispatchSource.makeUserDataOrSource(queue:self.queue)
            changes.setEventHandler { [weak self] in self?.updateForeground() }
            changes.resume()
            let observer = NotificationCenter.default.addObserver(forName:Notification.Name("PocketPiGuestActivityChanged"),object:nil,queue:nil) { _ in
                changes.or(data:1)
            }
            let drained = DispatchGroup()
            drained.enter()
            let displayQueue = DispatchQueue(label:"PocketPi.Terminal.Display",qos:.userInitiated)
            PipeReader.drain(reader,on:displayQueue) { bytes in
                output(Array(bytes))
                changes.or(data:1)
            } finished: { drained.leave() }
            let waiter = Thread {
                let code = pp_pty_wait(handle)
                self.queue.async {
                    NotificationCenter.default.removeObserver(observer)
                    changes.cancel()
                    if self.closing { pp_pty_end(handle,1) }
                    self.handle = nil
                    self.pending.removeAll()
                    pp_pty_release(handle)
                    drained.notify(queue:.main) { activity(false); finished(code) }
                }
            }
            waiter.name = "PocketPi.Terminal.Wait"
            waiter.start()
        }
    }
    func resize(columns:Int,rows:Int) {
        queue.async { if let handle = self.handle { pp_pty_resize(handle,Int32(columns),Int32(rows)) } }
    }
    func end() {
        queue.async {
            guard !self.closing, let handle = self.handle else { return }
            self.closing = true
            self.pending.removeAll()
            pp_pty_end(handle,0)
            self.queue.asyncAfter(deadline:.now()+2) {
                if let handle = self.handle { pp_pty_end(handle,1) }
            }
        }
    }
    func send(_ bytes:[UInt8]) {
        guard !bytes.isEmpty else { return }
        queue.async {
            guard !self.closing, self.handle != nil else { return }
            self.pending.append(contentsOf:bytes)
            if bytes.contains(13) || bytes.contains(10) || bytes.contains(3) {
                self.queue.asyncAfter(deadline:.now()+0.12) { self.updateForeground() }
            }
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
