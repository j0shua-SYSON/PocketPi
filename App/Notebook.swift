import SwiftUI

struct Line: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    var code = false

    init?(_ message: [String:Any]) {
        let role = message["role"] as? String ?? ""
        let blocks = message["content"] as? [[String:Any]] ?? []
        let body = message["content"] as? String ?? blocks.compactMap { block -> String? in
            if let text = block["text"] as? String { return text }
            if block["type"] as? String == "image" { return "Photo attachment" }
            if block["type"] as? String == "toolCall", let name = block["name"] as? String {
                let args = block["arguments"] as? [String:Any] ?? [:]
                return name + " " + ((args["command"] ?? args["path"]) as? String ?? "")
            }
            return nil
        }.joined(separator:"\n")
        switch role {
        case "user": title = "You"
        case "assistant": title = "Pi"
        case "toolResult": title = message["toolName"] as? String ?? "Tool"; code = true
        case "bashExecution": title = "Shell"; code = true
        default: return nil
        }
        text = message["errorMessage"] as? String ?? message["output"] as? String ?? body
        if text.isEmpty { return nil }
    }
}
struct ModelChoice: Identifiable, Hashable {
    let provider: String
    let model: String
    let name: String
    let acceptsImages: Bool
    var id: String { provider + "/" + model }
    init?(_ json: [String:Any]) {
        guard let p = json["provider"] as? String, let m = json["id"] as? String else { return nil }
        provider = p; model = m; name = json["name"] as? String ?? m
        acceptsImages = (json["input"] as? [String])?.contains("image") == true
    }
}
struct SavedSession: Identifiable {
    let id: String
    let name: String
    let date: Date
}
struct Dialog: Identifiable {
    let id: String
    let method: String
    let title: String
    let message: String
    let options: [String]
    let prefill: String
    let placeholder: String
}

@MainActor
final class Notebook: ObservableObject {
    @Published var lines = [Line]()
    @Published var models = [ModelChoice]()
    @Published var model: ModelChoice?
    @Published var sessions = [SavedSession]()
    @Published var sessionPath: String?
    @Published var canConfigure = false
    @Published var ready = false
    @Published var busy = false
    @Published var draftReply = ""
    @Published var problem: String?
    @Published var dialog: Dialog?
    @Published var status = "Starting Pi…"
    let rpc = RPC()
    let browser = PocketBrowser()
    @Published var folders: [MountedFolder] = []
    @Published var currentFolder: UUID?
    @Published var effort = "off"
    @Published var effortLevels: [String] = []
    @Published var commands: [PiCommand] = []
    private var started = false
    private var restoreModel = true
    private var scanGeneration = 0
    private let sessionQueue = DispatchQueue(label:"PocketPi.SessionList",qos:.utility)

    func start() {
        guard !started else { return }
        started = true
        do { try browser.start() } catch { problem = error.localizedDescription }
        rpc.folderList = { [weak self] rows, id in DispatchQueue.main.async {
            guard let self else { return }
            if self.currentFolder != id {
                self.ready = false
                self.canConfigure = false
                self.sessions = []
                self.lines = []
                self.draftReply = ""
                self.scanGeneration += 1
            }
            self.folders = rows
            self.currentFolder = id
        } }
        rpc.notice = { [weak self] message in DispatchQueue.main.async { self?.problem = message } }
        rpc.status = { [weak self] phase in DispatchQueue.main.async { self?.status = phase } }
        rpc.configurable = { [weak self] in DispatchQueue.main.async { self?.canConfigure = true } }
        rpc.record = { [weak self] item in DispatchQueue.main.async { self?.receive(item) } }
        rpc.failed = { [weak self] error in DispatchQueue.main.async {
            self?.ready = false; self?.busy = false; self?.status = "Pi stopped"; self?.problem = error
        } }
        rpc.launch()
    }
    func send(_ kind: String, _ values: [String:Any] = [:]) {
        var message = values
        message["type"] = kind
        message["id"] = UUID().uuidString
        rpc.send(message)
    }
    func select(_ choice: ModelChoice) {
        send("set_model", ["provider":choice.provider, "modelId":choice.model])
    }
    func submit(_ text: String, photo: Data? = nil) {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photo == nil { return }
        var args: [String:Any] = ["message":text, "streamingBehavior":"steer"]
        if let photo { args["images"] = [["type":"image","mimeType":"image/jpeg","data":photo.base64EncodedString()]] }
        send("prompt", args)
        busy = true
    }
    func saveCredential(provider: String, key: String) throws {
        let url = rpc.workspace.state.appendingPathComponent("auth.json")
        let files = FileManager.default
        var auth: [String:Any] = [:]
        if files.fileExists(atPath: url.path) {
            guard let parsed = try JSONSerialization.jsonObject(with: Data(contentsOf:url)) as? [String:Any] else {
                throw PocketError("Pi’s credential file could not be read.")
            }
            auth = parsed
        }
        auth[provider] = ["type":"api_key", "key":key]
        try JSONSerialization.data(withJSONObject:auth).write(to:url, options:[.atomic,.completeFileProtection])
        reloadConfiguration()
    }
    func reloadConfiguration() {
        ready = false
        canConfigure = false
        restoreModel = true
        problem = nil
        status = "Loading Pi providers…"
        rpc.reload()
    }
    func refreshSessions() {
        let dir = rpc.workspace.state.appendingPathComponent("sessions")
        let cwd = folders.first { $0.id == currentFolder }?.point ?? "/workspace"
        scanGeneration += 1
        let generation = scanGeneration
        sessionQueue.async {
            let found = Self.readSessions(dir,cwd:cwd)
            DispatchQueue.main.async {
                if self.scanGeneration == generation { self.sessions = found }
            }
        }
    }
    private nonisolated static func readSessions(_ dir:URL,cwd:String) -> [SavedSession] {
        let enumerator = FileManager.default.enumerator(at:dir, includingPropertiesForKeys:[.contentModificationDateKey])
        var found: [SavedSession] = []
        while let file = enumerator?.nextObject() as? URL {
            guard file.pathExtension == "jsonl", let handle = try? FileHandle(forReadingFrom:file) else { continue }
            let prefix = (try? handle.read(upToCount:32768)) ?? Data()
            try? handle.close()
            var title = "Conversation"
            let records = prefix.split(separator:10)
            guard let first = records.first,
                  let header = try? JSONSerialization.jsonObject(with:first) as? [String:Any],
                  header["type"] as? String == "session", (header["cwd"] as? String ?? "/workspace") == cwd else { continue }
            for record in records.dropFirst() {
                guard let obj = try? JSONSerialization.jsonObject(with:record) as? [String:Any] else { continue }
                if let message = obj["message"] as? [String:Any], message["role"] as? String == "user",
                   let first = Line(message) { title = String(first.text.prefix(70)); break }
            }
            let date = (try? file.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            found.append(SavedSession(id:"/state/sessions" + file.path.dropFirst(dir.path.count), name:title, date:date))
        }
        return found.sorted { $0.date > $1.date }
    }
    private func receive(_ item: [String:Any]) {
        let type = item["type"] as? String
        let data = item["data"] as? [String:Any] ?? [:]
        switch type {
        case "response":
            if item["success"] as? Bool == false { problem = item["error"] as? String; busy = false; return }
            switch item["command"] as? String {
            case "get_state":
                #if DEBUG && targetEnvironment(simulator)
                if !ready { FileHandle.standardError.write(Data("PocketPi received Pi RPC state\n".utf8)) }
                #endif
                ready = true
                canConfigure = true
                effort = data["thinkingLevel"] as? String ?? "off"
                model = (data["model"] as? [String:Any]).flatMap(ModelChoice.init)
                busy = data["isStreaming"] as? Bool ?? false
                sessionPath = data["sessionFile"] as? String
                refreshSessions()
            case "get_messages": lines = (data["messages"] as? [[String:Any]] ?? []).compactMap(Line.init)
            case "get_available_models":
                models = (data["models"] as? [[String:Any]] ?? []).compactMap(ModelChoice.init)
                if restoreModel {
                    restoreModel = false
                    if let found = models.first(where: { $0.id == UserDefaults.standard.string(forKey:"model") }) { select(found) }
                }
            case "set_model":
                model = ModelChoice(data)
                UserDefaults.standard.set(model?.id, forKey:"model")
                send("get_available_thinking_levels")
                send("get_state")
            case "get_available_thinking_levels": effortLevels = data["levels"] as? [String] ?? []
            case "set_thinking_level": send("get_state")
            case "get_commands": commands = (data["commands"] as? [[String:Any]] ?? []).compactMap(PiCommand.init)
            case "bash": send("get_messages")
            case "switch_session", "new_session":
                draftReply = ""; lines = []; send("get_state"); send("get_messages")
            case "prompt":
                if data["disposition"] as? String == "handled" { busy = false; send("get_available_models"); send("get_state") }
            default: break
            }
        case "agent_start": busy = true
        case "agent_settled": busy = false; draftReply = ""; send("get_state")
        case "message_update":
            if let event = item["assistantMessageEvent"] as? [String:Any], event["type"] as? String == "text_delta" {
                draftReply += event["delta"] as? String ?? ""
            }
        case "message_end":
            draftReply = ""
            if let m = item["message"] as? [String:Any], let line = Line(m) { lines.append(line) }
        case "extension_ui_request":
            guard let id = item["id"] as? String, let method = item["method"] as? String else { return }
            if ["select","input","confirm","editor"].contains(method) {
                dialog = Dialog(id:id, method:method, title:item["title"] as? String ?? "Pi",
                                message:item["message"] as? String ?? "", options:item["options"] as? [String] ?? [],
                                prefill:item["prefill"] as? String ?? "", placeholder:item["placeholder"] as? String ?? "Response")
            } else if method == "notify" { problem = item["message"] as? String }
        default: break
        }
    }
    func reply(_ dialog: Dialog, _ values: [String:Any]) {
        var answer = values
        answer["type"] = "extension_ui_response"; answer["id"] = dialog.id
        rpc.send(answer)
        self.dialog = nil
    }
}
