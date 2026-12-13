import SwiftUI
import Network
import Darwin

/// Pocket Server: other devices on the same Wi-Fi can use this device's workstation. A browser pairs with a
/// code and drives Pi through a web version of the chat; a computer can SSH into the Linux workstation; and
/// servers started in the workstation can be opened from other devices. Off by default, Wi-Fi only, and it
/// only works while PocketPi is running.
@MainActor @Observable final class PocketServer {
    static let shared = PocketServer()
    static let webPort: UInt16 = 8765
    static let sshPort = 2222

    enum SSHState: Equatable { case unknown, notInstalled, installing, stopped, starting, running, failed(String) }

    private(set) var running = false
    private(set) var address: String?
    private(set) var pairingCode = PocketServer.newCode()
    private(set) var browsers = 0
    var workspaceAccess = false {
        didSet { if !workspaceAccess { chatKeys.removeAll() } }
    }
    @ObservationIgnored private var chatKeys:[String:String] = [:]
    @ObservationIgnored private var subscriberTokens:[ObjectIdentifier:String] = [:]
    private(set) var problem: String?
    private(set) var ssh = SSHState.unknown
    private(set) var keys: [String] = []
    var enabled = false { didSet { if enabled != oldValue { enabled ? start() : stop() } } }

    @ObservationIgnored private weak var book: Notebook?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var connections:[ObjectIdentifier:NWConnection] = [:]
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var subscribers: [ObjectIdentifier:NWConnection] = [:]
    @ObservationIgnored private var sessions = Set<String>()
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var lockedUntil = Date.distantPast
    @ObservationIgnored private var lastSent = ""
    @ObservationIgnored private var writing = Set<ObjectIdentifier>()
    @ObservationIgnored private var waiting = Set<ObjectIdentifier>()
    @ObservationIgnored private var nextHeartbeat = Date.distantPast
    @ObservationIgnored private var pump: Task<Void,Never>?
    @ObservationIgnored private var service: RPC.GuestService?
    @ObservationIgnored private var bonjour: NetService?
    /// Counts SSH starts and stops, so a server that ended (or was replaced) can't change the state of a newer one.
    @ObservationIgnored private var sshGeneration = 0
    @ObservationIgnored private var addressWatch: Task<Void,Never>?

    func attach(_ book:Notebook) { self.book = book }

    private static func newCode() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<8).map { _ in letters.randomElement()! })
    }
    /// A new code also signs out every browser that paired with the old one.
    func newPairingCode() {
        pairingCode = Self.newCode()
        sessions.removeAll()
        for connection in subscribers.values { connection.cancel() }
        subscribers.removeAll(); subscriberTokens.removeAll(); browsers = 0; workspaceAccess = false
        writing.removeAll(); waiting.removeAll(); lastSent = ""
    }

    /// This device's Wi-Fi address.
    static func wifiAddress() -> String? {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }
        for entry in sequence(first:first,next:{ $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  String(cString:entry.pointee.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating:0,count:Int(NI_MAXHOST))
            if getnameinfo(address,socklen_t(address.pointee.sa_len),&host,socklen_t(host.count),nil,0,NI_NUMERICHOST) == 0 {
                return String(cString:host)
            }
        }
        return nil
    }
    var webAddress: String? { address.map { "http://" + $0 + ":" + String(Self.webPort) } }
    var pairingLink: String? { webAddress.map { $0 + "/?pair=" + pairingCode } }

    // MARK: Web listener

    private func start() {
        problem = nil
        address = Self.wifiAddress()
        guard address != nil else { problem = String(localized:"Connect this device to Wi-Fi to use Pocket Server."); enabled = false; return }
        do {
            let parameters = NWParameters.tcp
            parameters.requiredInterfaceType = .wifi
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using:parameters,on:NWEndpoint.Port(rawValue:Self.webPort)!)
            listener.service = NWListener.Service(name:"PocketPi on " + UIDevice.current.name,type:"_http._tcp")
            let epoch = generation
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated {
                    guard let self, self.enabled, self.generation == epoch else { connection.cancel(); return }
                    self.accept(connection)
                }
            }
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    guard self?.generation == epoch else { return }
                    switch state {
                    case .ready: self?.running = true
                    case .failed(let error):
                        self?.problem = error.localizedDescription
                        self?.running = false
                    case .cancelled: self?.running = false
                    default: break
                    }
                }
            }
            listener.start(queue:.main)
            self.listener = listener
            pump = Task { [weak self] in
                while !Task.isCancelled {
                    self?.publish()
                    try? await Task.sleep(for:.milliseconds(400))
                }
            }
            addressWatch = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for:.seconds(3))
                    await self?.checkAddress()
                }
            }
        } catch {
            problem = error.localizedDescription
            enabled = false
        }
    }

    private func stop() {
        pump?.cancel(); pump = nil
        addressWatch?.cancel(); addressWatch = nil
        // SSH (and its Bonjour advert) belongs to the server: it stops with it.
        if service != nil || ssh == .starting { stopSSH() }
        generation = UUID()
        listener?.cancel(); listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        newPairingCode()
        running = false; browsers = 0
    }

    private func accept(_ connection:NWConnection) {
        guard connections.count < 64 else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .cancelled, .failed:
                    self?.connections.removeValue(forKey:id)
                    self?.subscribers.removeValue(forKey:id)
                    self?.subscriberTokens.removeValue(forKey:id)
                    self?.writing.remove(id); self?.waiting.remove(id)
                    self?.browsers = self?.subscribers.count ?? 0
                default: break
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now() + 90) { [weak self, weak connection] in
            if self?.subscribers[id] == nil { connection?.cancel() }
        }
        connection.start(queue:.main)
        receive(on:connection,buffer:Data())
    }

    struct Request {
        let method: String
        let path: String
        let query: [String:String]
        let headers: [String:String]
        let body: Data
        var cookie: String? {
            headers["cookie"]?.split(separator:";").map { $0.trimmingCharacters(in:.whitespaces) }
                .first { $0.hasPrefix("pocketpi=") }.map { String($0.dropFirst(9)) }
        }
    }

    private func receive(on connection:NWConnection,buffer:Data) {
        connection.receive(minimumIncompleteLength:1,maximumLength:65536) { [weak self] data,_,complete,error in
            MainActor.assumeIsolated {
                guard let self, self.enabled, self.connections[ObjectIdentifier(connection)] != nil else { connection.cancel(); return }
                var buffer = buffer
                if let data { buffer.append(data) }
                guard buffer.count < 1_048_576 else { connection.cancel(); return }
                let request:Request?
                do { request = try Self.parse(buffer) }
                catch {
                    self.respond(connection,status:"400 Bad Request",type:"text/plain",body:Data())
                    return
                }
                if let request {
                    self.handle(request,on:connection)
                } else if complete || error != nil {
                    connection.cancel()
                } else {
                    self.receive(on:connection,buffer:buffer)
                }
            }
        }
    }

    /// A whole HTTP/1.1 request, or nil while more bytes are needed.
    static func parse(_ data:Data) throws -> Request? {
        let invalid = PocketError("Invalid request.")
        guard let end = data.range(of:Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding:data[data.startIndex..<end.lowerBound],as:UTF8.self)
        var lines = head.components(separatedBy:"\r\n")
        guard !lines.isEmpty else { return nil }
        let parts = lines.removeFirst().split(separator:" ")
        guard parts.count == 3 else { throw invalid }
        var headers:[String:String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of:":") else { throw invalid }
            let key = line[..<colon].lowercased()
            guard !key.isEmpty, !key.contains(where:{ $0.isWhitespace }), key != "transfer-encoding",
                  headers[key] == nil else { throw invalid }
            headers[key] = line[line.index(after:colon)...].trimmingCharacters(in:.whitespaces)
        }
        let raw = headers["content-length"] ?? "0"
        guard raw.utf8.allSatisfy({ (48...57).contains($0) }), let length = Int(raw),
              length < 1_048_576 - end.upperBound else { throw invalid }
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        let target = URLComponents(string:String(parts[1]))
        var query:[String:String] = [:]
        for item in target?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return Request(method:String(parts[0]),path:target?.path ?? "/",query:query,headers:headers,body:Data(body.prefix(length)))
    }

    private func respond(_ connection:NWConnection,status:String = "200 OK",type:String = "text/html; charset=utf-8",
                         body:Data,headers:[String:String] = [:]) {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n"
        if type.hasPrefix("text/html") {
            head += "Content-Security-Policy: default-src 'none'; style-src 'self'; script-src 'self'; img-src 'self'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'\r\n"
        }
        for (name,value) in headers { head += name + ": " + value + "\r\n" }
        connection.send(content:Data((head + "\r\n").utf8) + body,completion:.contentProcessed { _ in connection.cancel() })
    }
    private func json(_ connection:NWConnection,_ object:[String:Any],status:String = "200 OK") {
        let data = (try? JSONSerialization.data(withJSONObject:object)) ?? Data("{}".utf8)
        respond(connection,status:status,type:"application/json",body:data)
    }

    private func handle(_ request:Request,on connection:NWConnection) {
        // Desktop agents use their own bearer token, never the browser's pairing cookie.
        if request.path == "/mcp" { handleMCP(request,on:connection); return }
        if request.method == "GET", let type = Self.assets[request.path] {
            respond(connection,type:type,body:Self.resource(String(request.path.dropFirst())))
            return
        }
        // Pairing: the code from the QR link or the form gives this browser a session cookie.
        if let code = request.query["pair"] ?? (request.path == "/pair" ? Self.formValue(request.body,"code") : nil) {
            guard Date() >= lockedUntil else {
                respond(connection,status:"429 Too Many Requests",body:Data(Self.pairingPage(String(localized:"Too many wrong codes. Wait a minute and try again.")).utf8)); return
            }
            let typed = code.uppercased().filter { $0.isLetter || $0.isNumber }
            if Self.matches(typed,pairingCode) {
                failures = 0
                let token = UUID().uuidString + UUID().uuidString
                sessions.insert(token)
                respond(connection,status:"303 See Other",body:Data(),headers:["Location":"/","Set-Cookie":"pocketpi=" + token + "; HttpOnly; SameSite=Strict; Path=/"])
            } else {
                failures += 1
                if failures >= 5 { lockedUntil = Date().addingTimeInterval(60); failures = 0 }
                respond(connection,status:"403 Forbidden",body:Data(Self.pairingPage(String(localized:"That code didn’t match. Check the code shown in PocketPi.")).utf8))
            }
            return
        }
        guard let token = request.cookie, sessions.contains(token) else {
            if request.path.hasPrefix("/api") { json(connection,["error":"Pair this browser first."],status:"401 Unauthorized") }
            else { respond(connection,body:Data(Self.pairingPage(nil).utf8)) }
            return
        }
        switch (request.method,request.path) {
        case ("GET","/"): respond(connection,body:Self.resource("workspace.html"))
        case ("GET","/api/events"): subscribe(connection,token:token)
        case ("GET","/api/state"):
            guard let snapshot = snapshot() else { json(connection,["error":"Pi is starting."],status:"503 Service Unavailable"); return }
            respond(connection,type:"application/json",body:Data(snapshot.utf8))
        case ("GET","/api/models"):
            guard workspaceAccess, let book else { json(connection,["error":"Workspace controls are off."],status:"403 Forbidden"); return }
            json(connection,["models":book.models.map { ["id":$0.id,"name":$0.name,"provider":$0.provider] }])
        case ("POST",_) where request.headers["x-pocketpi"] == "1":
            if request.path == "/api/logout" {
                sessions.remove(token)
                for (id,owner) in subscriberTokens where owner == token { subscribers[id]?.cancel() }
                respond(connection,type:"application/json",body:Data("{}".utf8),
                        headers:["Set-Cookie":"pocketpi=; Max-Age=0; HttpOnly; SameSite=Strict; Path=/"])
                return
            }
            guard let book, let input = (try? JSONSerialization.jsonObject(with:request.body)) as? [String:String] else {
                json(connection,["error":"Invalid request."],status:"400 Bad Request"); return
            }
            if let error = desktopAction(request.path,input,book) {
                json(connection,["error":error],status:"409 Conflict")
            } else {
                json(connection,["ok":true])
                publish()
            }
        default:
            respond(connection,status:"404 Not Found",type:"text/plain",body:Data("Not found".utf8))
        }
    }

    private func chats(_ book:Notebook) -> [SavedSession] {
        guard workspaceAccess else { return [] }
        let cwd = book.folders.first { $0.id == book.currentFolder }?.point ?? "/workspace"
        return Array(book.sessions.lazy.filter { $0.cwd == cwd }.prefix(200))
    }
    private func canSend(_ book:Notebook) -> Bool {
        book.ready && !book.history.awaitingStartup && book.history.error == nil && !book.selectingModel &&
        !book.changingSession && !book.stopping && book.model != nil && book.dialog == nil
    }
    private func canSwitch(_ book:Notebook) -> Bool {
        workspaceAccess && book.canStartSession && !book.selectingModel && book.canChangeConfiguration && book.dialog == nil
    }
    // Validate again at the instant the request runs. A different browser or
    // the device may have changed the conversation since the last snapshot.
    func desktopAction(_ path:String,_ input:[String:String],_ book:Notebook) -> String? {
        let changed = "The active chat or turn changed. Review it and try again."
        guard input["session"] == book.composerID.uuidString else { return changed }
        switch path {
        case "/api/send":
            guard canSend(book), input["submission"] == (book.submissionID ?? ""),
                  input["model"] == book.model?.id, input["busy"] == String(book.busy) else { return changed }
            guard let text = input["text"], !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  let mode = input["mode"], ["steer","followUp"].contains(mode) else { return "Check your message." }
            return book.submit(SavedDraft(text:text),photos:[],mode:mode) ? nil : "Pi couldn't accept the message. Check PocketPi on your device."
        case "/api/stop":
            guard book.busy, !book.stopping, input["submission"] == (book.submissionID ?? "") else { return changed }
            book.stop()
        default:
            guard canSwitch(book) else { return "Enable Workspace Controls and wait for Pi to finish." }
            switch path {
            case "/api/new": book.newSession()
            case "/api/open":
                guard let id = input["id"], let row = chats(book).first(where:{ chatKeys[$0.id] == id }) else { return changed }
                book.openSession(row)
            case "/api/model":
                guard let choice = book.models.first(where:{ $0.id == input["id"] }) else { return "Model unavailable." }
                book.select(choice)
            case "/api/effort":
                guard let level = input["level"], book.effortLevels.contains(level) else { return "Thinking level unavailable." }
                book.changeEffort(level)
            default: return "Unknown action."
            }
        }
        return nil
    }

    // MARK: MCP

    private func respondJSON(_ connection:NWConnection,_ object:Any,status:String = "200 OK") {
        let data = (try? JSONSerialization.data(withJSONObject:object)) ?? Data("{}".utf8)
        respond(connection,status:status,type:"application/json",body:data)
    }

    /// Streamable HTTP for MCP: POST a JSON-RPC message (or a batch) and get the reply as JSON.
    private func handleMCP(_ request:Request,on connection:NWConnection) {
        let mcp = PocketMCP.shared
        guard mcp.enabled else { respond(connection,status:"404 Not Found",type:"text/plain",body:Data("Not found".utf8)); return }
        let header = request.headers["authorization"] ?? ""
        let presented = header.lowercased().hasPrefix("bearer ") ? String(header.dropFirst(7)).trimmingCharacters(in:.whitespaces) : ""
        guard Date() >= lockedUntil else {
            respond(connection,status:"429 Too Many Requests",type:"text/plain",body:Data("Too many wrong tokens. Wait a minute.".utf8)); return
        }
        guard !presented.isEmpty, Self.matches(presented,mcp.token) else {
            failures += 1
            if failures >= 5 { lockedUntil = Date().addingTimeInterval(60); failures = 0 }
            respondJSON(connection,["error":"Missing or wrong token. Copy it from PocketPi, Settings, Pocket Server."],status:"401 Unauthorized")
            return
        }
        // Browsers send an Origin; only this device's own address and localhost are accepted (no DNS rebinding).
        if let origin = request.headers["origin"] {
            let allowed: Set<String> = [address ?? "","localhost","127.0.0.1"]
            guard let host = URL(string:origin)?.host, allowed.contains(host) else { respond(connection,status:"403 Forbidden",type:"text/plain",body:Data("Origin not allowed".utf8)); return }
        }
        switch request.method {
        case "POST": break
        case "DELETE": respond(connection,status:"204 No Content",type:"text/plain",body:Data()); return
        default: respond(connection,status:"405 Method Not Allowed",type:"text/plain",body:Data(),headers:["Allow":"POST, DELETE"]); return
        }
        guard let parsed = try? JSONSerialization.jsonObject(with:request.body) else {
            let error:[String:Any] = ["code":-32700,"message":"Parse error"]
            respondJSON(connection,["jsonrpc":"2.0","id":NSNull(),"error":error],status:"400 Bad Request")
            return
        }
        let messages:[[String:Any]] = (parsed as? [[String:Any]]) ?? [(parsed as? [String:Any]) ?? [:]]
        let batch = parsed is [Any], epoch = generation
        Task { [weak self] in
            var replies:[[String:Any]] = []
            for message in messages {
                guard let self, self.generation == epoch, self.enabled, mcp.enabled, Self.matches(presented,mcp.token),
                      self.connections[ObjectIdentifier(connection)] != nil else { connection.cancel(); return }
                if let reply = await mcp.handle(message,book:self.book,client:nil) { replies.append(reply) }
            }
            guard let self, self.generation == epoch, self.enabled, mcp.enabled, Self.matches(presented,mcp.token) else { connection.cancel(); return }
            if replies.isEmpty { self.respond(connection,status:"202 Accepted",type:"text/plain",body:Data()) }
            else if batch { self.respondJSON(connection,replies) }
            else { self.respondJSON(connection,replies[0]) }
        }
    }

    private static func formValue(_ body:Data,_ name:String) -> String? {
        let text = String(decoding:body,as:UTF8.self)
        return URLComponents(string:"?" + text)?.queryItems?.first { $0.name == name }?.value
    }
    /// Compares every character, so timing doesn't reveal how much of a guess was right.
    private static func matches(_ a:String,_ b:String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x,y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: Live updates (server-sent events)

    private func subscribe(_ connection:NWConnection,token:String) {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: keep-alive\r\nX-Accel-Buffering: no\r\n\r\n"
        connection.send(content:Data(head.utf8),completion:.contentProcessed { _ in })
        let id = ObjectIdentifier(connection)
        subscriberTokens[id] = token
        subscribers[id] = connection
        browsers = subscribers.count
        if let snapshot = snapshot() {
            send(snapshot,to:connection)
            // A just-connected browser may see a change before the periodic poll.
            if snapshot != lastSent { publish() }
        }
    }
    // Slow Wi-Fi clients keep just the latest pending frame, never a backlog of transcripts.
    private func send(_ snapshot:String?,to connection:NWConnection) {
        let id = ObjectIdentifier(connection)
        guard let token = subscriberTokens[id], sessions.contains(token) else { return }
        guard writing.insert(id).inserted else {
            if snapshot != nil { waiting.insert(id) }
            return
        }
        let event = snapshot.map { "data: " + $0 + "\n\n" } ?? ": keepalive\n\n"
        connection.send(content:Data(event.utf8),completion:.contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.writing.remove(id)
                if error != nil { connection.cancel(); return }
                if self.waiting.remove(id) != nil { self.send(self.lastSent,to:connection) }
            }
        })
    }
    private func publish() {
        guard !subscribers.isEmpty, let snapshot = snapshot() else { return }
        let changed = snapshot != lastSent
        guard changed || Date() >= nextHeartbeat else { return }
        nextHeartbeat = Date().addingTimeInterval(15)
        lastSent = snapshot
        for connection in subscribers.values { send(changed ? snapshot : nil,to:connection) }
    }

    /// The chat as the web page shows it: the last 80 rows, the reply as it streams, and Pi's state.
    func snapshot() -> String? {
        guard let book else { return nil }
        let rows:[[String:Any]] = book.lines.suffix(80).map { line in
            var row:[String:Any] = ["id":line.id,"text":String(line.text.prefix(30000))]
            switch line.kind {
            case .user: row["kind"] = "user"
            case .assistant: row["kind"] = "assistant"
            case .activity:
                row["kind"] = "activity"
                row["steps"] = line.steps.suffix(40).map { step -> [String:Any] in
                    ["label":step.label,"detail":String(step.summary.prefix(200)),"failed":step.failed]
                }
            case .summary: row["kind"] = "summary"
            case .failure: row["kind"] = "failure"
            case .notice: row["kind"] = "notice"
            }
            return row
        }
        let live = book.stream.hasText ? (book.stream.finished + [book.stream.tail]).joined(separator:"\n\n") : ""
        let folder = book.folders.first { $0.id == book.currentFolder }?.name ?? String(localized:"PocketPi Files")
        var state:[String:Any] = ["title":book.activeTitle.isEmpty ? String(localized:"New Chat") : book.activeTitle,
                                  "folder":folder,"model":book.displayedModel?.name ?? book.modelName,
                                  "busy":book.busy,"ready":book.ready,"waiting":book.dialog != nil,
                                  "status":book.turnStatus ?? "","live":String(live.suffix(60000)),"lines":rows]
        state["session"] = book.composerID.uuidString
        state["submission"] = book.submissionID ?? ""
        state["modelID"] = book.displayedModel?.id ?? ""
        state["access"] = workspaceAccess
        state["canSend"] = canSend(book)
        state["canSwitch"] = canSwitch(book)
        state["stopping"] = book.stopping
        state["switching"] = book.changingSession || book.selectingModel
        state["effort"] = book.effort
        state["levels"] = book.effortLevels
        state["queued"] = book.pending.filter { $0.queue != nil && $0.error == nil }.count
        state["earlier"] = max(0,book.lines.count - rows.count)
        let stats = book.sessionStats
        if let percent = (stats["contextUsage"] as? [String:Any])?["percent"] as? Double, percent.isFinite { state["percent"] = percent }
        if let tokens = stats["tokens"] as? [String:Int] {
            state["input"] = tokens["input"]
            state["output"] = tokens["output"]
        }
        if workspaceAccess {
            let recent = chats(book)
            var keys:[String:String] = [:]
            state["chats"] = recent.map { chat -> [String:Any] in
                let key = chatKeys[chat.id] ?? UUID().uuidString
                keys[chat.id] = key
                return ["id":key,"title":String(chat.name.prefix(200)),"active":book.sessionPath == chat.id,
                        "pinned":book.pinnedSessions.contains(chat.id),"date":chat.date.timeIntervalSince1970]
            }
            chatKeys = keys
            var seen = Set<String>()
            state["files"] = Array(book.fileChanges.prefix(40).flatMap { $0.files.map(\.path) }.filter { seen.insert($0).inserted }.prefix(100))
        }
        guard let data = try? JSONSerialization.data(withJSONObject:state,options:.sortedKeys) else { return nil }
        return String(decoding:data,as:UTF8.self)
    }

    // MARK: SSH

    func refreshSSH() async {
        guard let book, service == nil else { return }
        guard let result = try? await book.rpc.run("command -v dropbear >/dev/null 2>&1 && echo yes || echo no",in:nil,timeout:30) else { return }
        ssh = result.output.contains("yes") ? .stopped : .notInstalled
        await loadKeys()
    }
    func installSSH() async {
        guard let book else { return }
        ssh = .installing
        let result = try? await book.rpc.run("apk add --no-cache dropbear",in:nil,timeout:600)
        ssh = result?.succeeded == true ? .stopped : .failed(result?.output.trimmingCharacters(in:.whitespacesAndNewlines).suffix(300).description
            ?? String(localized:"Dropbear couldn’t be installed. Check the internet connection."))
    }
    func startSSH() async {
        guard let book, service == nil else { return }
        guard enabled, let address else { ssh = .failed(String(localized:"Turn on Open to My Network first.")); return }
        guard !keys.isEmpty else { ssh = .failed(String(localized:"Add your computer’s public key first; passwords are turned off.")); return }
        ssh = .starting
        sshGeneration += 1
        let generation = sshGeneration
        do {
            // -F foreground, -E log to stderr, -R make host keys when missing, -s no passwords, -p the Wi-Fi
            // address and port, so SSH listens only on Wi-Fi (not cellular, VPN or other interfaces).
            let command:String = "mkdir -p /etc/dropbear && exec dropbear -F -E -R -s -p " + address + ":" + String(Self.sshPort)
            let started = try await book.rpc.startService(command,in:nil) { status,log in
                Task { @MainActor in PocketServer.shared.sshEnded(generation:generation,status:status,log:log) }
            }
            // Stopped, restarted or already ended while it was starting.
            guard generation == sshGeneration, enabled else { started.stop(); return }
            service = started
            ssh = .running
            let advert = NetService(domain:"local.",type:"_ssh._tcp.",name:"PocketPi on " + UIDevice.current.name,port:Int32(Self.sshPort))
            advert.publish()
            bonjour = advert
        } catch {
            if generation == sshGeneration { ssh = .failed(error.localizedDescription) }
        }
    }
    private func sshEnded(generation:Int,status:Int32,log:String) {
        guard generation == sshGeneration else { return }
        sshGeneration += 1
        service = nil
        bonjour?.stop(); bonjour = nil
        if case .running = ssh, status != 0 { ssh = .failed(log.isEmpty ? String(localized:"SSH stopped (\(status)).") : String(log.suffix(300))) }
        else if case .starting = ssh { ssh = .failed(log.isEmpty ? String(localized:"SSH didn’t start.") : String(log.suffix(300))) }
        else if case .running = ssh { ssh = .stopped }
    }
    func stopSSH() {
        let running = service
        service = nil
        sshGeneration += 1
        ssh = .stopped
        running?.stop()
        bonjour?.stop(); bonjour = nil
    }
    /// The Wi-Fi address can change (another network, a new lease). SSH listens only on that address, so it
    /// restarts on the new one, and stops when Wi-Fi goes away.
    private func checkAddress() async {
        guard enabled else { return }
        let current = Self.wifiAddress()
        guard current != address else { return }
        address = current
        // A start in progress is bound to the old address too: stopping it makes it end as soon as it's running.
        guard service != nil || ssh == .starting else { return }
        stopSSH()
        if current == nil {
            ssh = .failed(String(localized:"SSH stopped because this device left Wi-Fi. Turn it on again when it’s back on Wi-Fi."))
        } else {
            await startSSH()
        }
    }

    // MARK: Authorized keys

    static func validKey(_ key:String) -> Bool {
        key.range(of:#"^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-(ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com) [A-Za-z0-9+/]+={0,3}( [^\n]*)?$"#,options:.regularExpression) != nil
    }
    func loadKeys() async {
        guard let book, let result = try? await book.rpc.run("cat /root/.ssh/authorized_keys 2>/dev/null",in:nil,timeout:30) else { return }
        keys = result.output.split(separator:"\n").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }
    @discardableResult func saveKeys(_ list:[String]) async -> Bool {
        guard let book else { return false }
        let body = list.map(Shell.quote).joined(separator:" ")
        let command = "mkdir -p /root/.ssh && chmod 700 /root/.ssh && printf '%s\\n' " + (body.isEmpty ? "''" : body)
            + " > /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys"
        let ok = (try? await book.rpc.run(command,in:nil,timeout:30))?.succeeded == true
        await loadKeys()
        return ok
    }

    // MARK: Pages

    private static let assets = ["/desktop.css":"text/css; charset=utf-8",
                                 "/desktop.js":"text/javascript; charset=utf-8","/mark.svg":"image/svg+xml"]
    static func resource(_ name:String) -> Data {
        guard let url = Bundle.main.url(forResource:name,withExtension:nil,subdirectory:"Desktop") else { return Data() }
        return (try? Data(contentsOf:url)) ?? Data()
    }
    private static func pairingPage(_ message:String?) -> String {
        let note = message.map { "<p class=warn role=alert>" + escape($0) + "</p>" } ?? ""
        return String(decoding:resource("pair.html"),as:UTF8.self).replacingOccurrences(of:"<!--error-->",with:note)
    }
    private static func escape(_ text:String) -> String {
        text.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
    }
}
