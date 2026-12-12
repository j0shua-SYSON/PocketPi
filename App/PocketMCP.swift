import SwiftUI
import Security

/// Pocket Server's MCP endpoint (http://<iPhone>:8765/mcp): AI tools on a computer on the same Wi-Fi, such as
/// Claude Code or Cursor, can use this iPhone's calendar, reminders, contacts, photos, location and
/// notifications, files in PocketPi Files, and Pi itself. Streamable HTTP with JSON responses; every request
/// needs the bearer token shown in Pocket Server.
@MainActor @Observable final class PocketMCP {
    static let shared = PocketMCP()
    static let versions = ["2025-06-18","2025-03-26","2024-11-05"]
    private static let tokenAccount = "pocketserver.mcp.token"

    var enabled = UserDefaults.standard.bool(forKey:"mcp.enabled") { didSet { UserDefaults.standard.set(enabled,forKey:"mcp.enabled") } }
    var phone = UserDefaults.standard.object(forKey:"mcp.phone") as? Bool ?? true { didSet { UserDefaults.standard.set(phone,forKey:"mcp.phone") } }
    var readFiles = UserDefaults.standard.object(forKey:"mcp.readFiles") as? Bool ?? true { didSet { UserDefaults.standard.set(readFiles,forKey:"mcp.readFiles") } }
    var writeFiles = UserDefaults.standard.bool(forKey:"mcp.writeFiles") { didSet { UserDefaults.standard.set(writeFiles,forKey:"mcp.writeFiles") } }
    var tasks = UserDefaults.standard.bool(forKey:"mcp.tasks") { didSet { UserDefaults.standard.set(tasks,forKey:"mcp.tasks") } }
    private(set) var calls = 0
    private(set) var lastClient: String?

    /// The bearer token, made on first use and kept in the Keychain.
    var token: String {
        if let data = try? DeviceSecret.get(Self.tokenAccount), let saved = String(data:data,encoding:.utf8), !saved.isEmpty { return saved }
        return newToken()
    }
    @discardableResult func newToken() -> String {
        var bytes = [UInt8](repeating:0,count:24)
        _ = SecRandomCopyBytes(kSecRandomDefault,bytes.count,&bytes)
        let value = "ppi_" + Data(bytes).base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
        try? DeviceSecret.set(Data(value.utf8),account:Self.tokenAccount)
        return value
    }

    // MARK: JSON-RPC

    /// The reply to one JSON-RPC message, or nil for a notification.
    func handle(_ message:[String:Any],book:Notebook?,client:String?) async -> [String:Any]? {
        let id = message["id"]
        guard let method = message["method"] as? String else {
            return id == nil ? nil : Self.failure(id,-32600,"Invalid request")
        }
        guard let id, !(id is NSNull) else { return nil }
        switch method {
        case "initialize":
            let asked = (message["params"] as? [String:Any])?["protocolVersion"] as? String
            let version = asked.flatMap { Self.versions.contains($0) ? $0 : nil } ?? Self.versions[0]
            if let info = (message["params"] as? [String:Any])?["clientInfo"] as? [String:Any] { lastClient = info["name"] as? String }
            let release = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.0"
            let result:[String:Any] = [
                "protocolVersion":version,
                "capabilities":["tools":["listChanged":false]],
                "serverInfo":["name":"pocketpi","title":"PocketPi on iPhone","version":release],
                "instructions":"Tools on the user's iPhone, through the PocketPi app: calendar, reminders, contacts, recent photos, location and notifications; files in PocketPi Files; and Pi, the coding agent on the phone, when allowed. Dates are ISO 8601; a time without a zone is the phone's local time. Ask before adding events or reminders the user didn't request.",
            ]
            return Self.success(id,result)
        case "ping":
            return Self.success(id,[String:Any]())
        case "tools/list":
            return Self.success(id,["tools":tools()])
        case "tools/call":
            let params = message["params"] as? [String:Any] ?? [:]
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String:Any] ?? [:]
            calls += 1
            if let client { lastClient = client }
            do {
                let content = try await call(name,args,book:book)
                return Self.success(id,["content":content,"isError":false])
            } catch {
                return Self.success(id,["content":[Self.text(error.localizedDescription)],"isError":true])
            }
        default:
            return Self.failure(id,-32601,"Method not found: " + method)
        }
    }

    private static func success(_ id:Any,_ result:[String:Any]) -> [String:Any] { ["jsonrpc":"2.0","id":id,"result":result] }
    private static func failure(_ id:Any?,_ code:Int,_ message:String) -> [String:Any] {
        ["jsonrpc":"2.0","id":id ?? NSNull(),"error":["code":code,"message":message] as [String:Any]]
    }
    private static func text(_ value:String) -> [String:Any] { ["type":"text","text":value] }
    private static func json(_ value:Any?) -> String {
        if let string = value as? String { return string }
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject:value,options:[.sortedKeys]) else { return "null" }
        return String(decoding:data,as:UTF8.self)
    }

    // MARK: Tools

    private static func schema(_ properties:[String:[String:Any]],required:[String] = []) -> [String:Any] {
        ["type":"object","properties":properties,"required":required,"additionalProperties":false]
    }
    private static func tool(_ name:String,_ title:String,_ description:String,_ input:[String:Any],readOnly:Bool) -> [String:Any] {
        ["name":name,"title":title,"description":description,"inputSchema":input,
         "annotations":["readOnlyHint":readOnly,"openWorldHint":false]]
    }
    private static let iso:[String:Any] = ["type":"string","description":"ISO 8601 date or time; without a zone it's the phone's local time"]
    private static let string:[String:Any] = ["type":"string"]
    private static let flag:[String:Any] = ["type":"boolean"]

    func tools() -> [[String:Any]] {
        var list:[[String:Any]] = []
        if phone {
            list.append(Self.tool("calendar_events","Calendar Events","Events on the iPhone's calendars from a start date.",
                                  Self.schema(["from":Self.iso,"days":["type":"integer","minimum":1,"maximum":62,"description":"How many days to list (default 7)"]]),readOnly:true))
            list.append(Self.tool("calendar_create","Add Calendar Event","Adds an event to the iPhone's default calendar.",
                                  Self.schema(["title":Self.string,"start":Self.iso,"end":Self.iso,"allDay":Self.flag,
                                               "notes":Self.string,"location":Self.string],required:["title","start"]),readOnly:false))
            list.append(Self.tool("reminders","Reminders","Incomplete reminders, optionally from one list.",
                                  Self.schema(["list":["type":"string","description":"Reminder list name"]]),readOnly:true))
            list.append(Self.tool("reminder_create","Add Reminder","Adds a reminder, optionally with a due date.",
                                  Self.schema(["title":Self.string,"due":Self.iso,"notes":Self.string,"list":Self.string],required:["title"]),readOnly:false))
            list.append(Self.tool("reminder_complete","Complete Reminder","Marks a reminder (by the id from reminders) as completed.",
                                  Self.schema(["id":Self.string],required:["id"]),readOnly:false))
            list.append(Self.tool("contacts_search","Search Contacts","Finds contacts by name, with their phone numbers and email addresses.",
                                  Self.schema(["query":Self.string],required:["query"]),readOnly:true))
            list.append(Self.tool("recent_photos","Recent Photos","The most recent photos from the iPhone's library, as small images.",
                                  Self.schema(["count":["type":"integer","minimum":1,"maximum":6],"from":Self.iso]),readOnly:true))
            list.append(Self.tool("location","Current Location","The iPhone's current approximate location and place name.",Self.schema([:]),readOnly:true))
            list.append(Self.tool("notify","Notify the iPhone","Shows a notification on the iPhone now, at a time, or after some seconds.",
                                  Self.schema(["title":Self.string,"body":Self.string,"at":Self.iso,
                                               "seconds":["type":"integer","minimum":1,"maximum":2592000]],required:["body"]),readOnly:false))
        }
        if readFiles {
            list.append(Self.tool("list_files","List PocketPi Files","Lists a folder in PocketPi Files on the iPhone. Paths are relative to PocketPi Files.",
                                  Self.schema(["path":["type":"string","description":"Folder path; empty for the top level"]]),readOnly:true))
            list.append(Self.tool("read_file","Read a File","Reads a UTF-8 text file from PocketPi Files (up to 1 MB).",
                                  Self.schema(["path":Self.string],required:["path"]),readOnly:true))
        }
        if writeFiles {
            list.append(Self.tool("write_file","Write a File","Creates or replaces a text file in PocketPi Files, making folders as needed.",
                                  Self.schema(["path":Self.string,"content":Self.string],required:["path","content"]),readOnly:false))
        }
        if tasks {
            list.append(Self.tool("ask_pi","Ask Pi on the iPhone","Sends a message to Pi, the coding agent in PocketPi, in its current chat and working folder, and waits up to 50 seconds for the reply. If Pi is still working, call pi_status later.",
                                  Self.schema(["prompt":Self.string],required:["prompt"]),readOnly:false))
            list.append(Self.tool("pi_status","Pi's Status","Whether Pi is working, its current chat and folder, and its latest reply.",Self.schema([:]),readOnly:true))
        }
        return list
    }

    private static let phoneActions = ["calendar_events":"calendar_events","calendar_create":"calendar_create","reminders":"reminders",
                                       "reminder_create":"reminder_create","reminder_complete":"reminder_complete","contacts_search":"contacts",
                                       "recent_photos":"photos","location":"location","notify":"notify"]

    private func call(_ name:String,_ args:[String:Any],book:Notebook?) async throws -> [[String:Any]] {
        if let action = Self.phoneActions[name] {
            guard phone else { throw PocketError(String(localized:"iPhone data is turned off for MCP in PocketPi.")) }
            var input = args
            input["action"] = action
            if action == "notify" && input["at"] == nil && input["seconds"] == nil { input["seconds"] = 1 }
            let output = try await PhoneTools.run(input,deadline:Date().addingTimeInterval(50))
            var content:[[String:Any]] = []
            for image in output["images"] as? [String] ?? [] { content.append(["type":"image","data":image,"mimeType":"image/jpeg"]) }
            content.append(Self.text(Self.json(output["result"])))
            return content
        }
        switch name {
        case "list_files":
            guard readFiles else { throw PocketError(String(localized:"Reading PocketPi Files is turned off for MCP.")) }
            return [Self.text(Self.json(try Self.list(args["path"] as? String ?? "")))]
        case "read_file":
            guard readFiles else { throw PocketError(String(localized:"Reading PocketPi Files is turned off for MCP.")) }
            return [Self.text(try Self.read(args["path"] as? String ?? ""))]
        case "write_file":
            guard writeFiles else { throw PocketError(String(localized:"Changing PocketPi Files is turned off for MCP.")) }
            guard let path = args["path"] as? String, !path.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                  let content = args["content"] as? String else { throw PocketError("A file path and text content are required.") }
            let target = try Self.file(path)
            try FileManager.default.createDirectory(at:target.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(content.utf8).write(to:target,options:.atomic)
            return [Self.text("Wrote " + (args["path"] as? String ?? ""))]
        case "ask_pi":
            guard tasks else { throw PocketError(String(localized:"Sending tasks to Pi is turned off for MCP.")) }
            guard let book else { throw PocketError(String(localized:"PocketPi isn’t ready yet.")) }
            guard !book.busy else { throw PocketError(String(localized:"Pi is busy with another task. Call pi_status and try again when it’s idle.")) }
            let prompt = (args["prompt"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
            guard !prompt.isEmpty else { throw PocketError(String(localized:"Write a prompt first.")) }
            let start = book.lines.count
            guard book.submit(prompt) else {
                throw PocketError(String(localized:"Pi couldn’t take the message. It may be starting, have no model chosen, or have reached the daily spending limit."))
            }
            let deadline = Date().addingTimeInterval(50)
            let composer = book.composerID, submission = book.submissionID
            while book.busy && Date() < deadline && book.composerID == composer && book.submissionID == submission {
                try await Task.sleep(for:.seconds(1))
            }
            guard book.composerID == composer, book.submissionID == submission, tasks else {
                throw PocketError("The task or active chat changed.")
            }
            if book.busy { return [Self.text("Pi is still working. Call pi_status to get the reply when it's done.")] }
            let reply = book.lines.suffix(from:min(start,book.lines.count)).last { $0.kind == .assistant || $0.kind == .failure }
            return [Self.text(reply?.text ?? "Pi finished without a reply.")]
        case "pi_status":
            guard tasks else { throw PocketError(String(localized:"Sending tasks to Pi is turned off for MCP.")) }
            guard let book else { throw PocketError(String(localized:"PocketPi isn’t ready yet.")) }
            let folder = book.folders.first { $0.id == book.currentFolder }?.name ?? "PocketPi Files"
            let status:[String:Any] = ["busy":book.busy,"ready":book.ready,"chat":book.activeTitle,"folder":folder,
                                       "model":book.displayedModel?.name ?? book.modelName,"status":book.turnStatus ?? "",
                                       "latestReply":String((book.lines.last { $0.kind == .assistant }?.text ?? "").suffix(20000))]
            return [Self.text(Self.json(status))]
        default:
            throw PocketError("Unknown tool: " + name)
        }
    }

    // MARK: PocketPi Files

    /// A path inside PocketPi Files; anything that leaves it is refused.
    nonisolated static func file(_ path:String) throws -> URL {
        var relative = path.trimmingCharacters(in:.whitespacesAndNewlines)
        if relative.hasPrefix("/workspace") { relative = String(relative.dropFirst("/workspace".count)) }
        relative = String(relative.drop { $0 == "/" })
        if relative.isEmpty { return Workspace().documents }
        guard let url = WorkspacePath.url("/workspace/" + relative,folders:[],cwd:"/workspace") else {
            throw PocketError(String(localized:"That path is outside PocketPi Files."))
        }
        return url
    }
    private static func list(_ path:String) throws -> [[String:Any]] {
        let folder = try file(path)
        let keys:[URLResourceKey] = [.isDirectoryKey,.fileSizeKey,.contentModificationDateKey]
        let items = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:keys,options:[.skipsHiddenFiles])
        let stamp = ISO8601DateFormatter()
        return items.prefix(500).map { item in
            let values = try? item.resourceValues(forKeys:Set(keys))
            var entry:[String:Any] = ["name":item.lastPathComponent,"type":values?.isDirectory == true ? "folder" : "file"]
            if values?.isDirectory != true { entry["size"] = values?.fileSize ?? 0 }
            if let date = values?.contentModificationDate { entry["modified"] = stamp.string(from:date) }
            return entry
        }
    }
    private static func read(_ path:String) throws -> String {
        let target = try file(path)
        let size = (try? target.resourceValues(forKeys:[.fileSizeKey]))?.fileSize ?? 0
        guard size <= 1_048_576 else { throw PocketError(String(localized:"That file is larger than 1 MB.")) }
        let data = try Data(contentsOf:target)
        guard let text = String(data:data,encoding:.utf8) else { throw PocketError(String(localized:"That file isn’t UTF-8 text.")) }
        return text
    }
}

/// Pocket Server → MCP for Desktop Agents.
struct PocketMCPSection: View {
    let address: String?
    @State private var mcp = PocketMCP.shared
    @State private var reveal = false
    @State private var token = ""
    @State private var copied = 0

    private var endpoint: String? { address.map { "http://" + $0 + ":" + String(PocketServer.webPort) + "/mcp" } }
    private var claudeCode: String {
        "claude mcp add --transport http pocketpi " + (endpoint ?? "") + " --header \"Authorization: Bearer " + token + "\""
    }
    private var json: String {
        "{\n  \"mcpServers\": {\n    \"pocketpi\": {\n      \"type\": \"http\",\n      \"url\": \"" + (endpoint ?? "")
            + "\",\n      \"headers\": { \"Authorization\": \"Bearer " + token + "\" }\n    }\n  }\n}"
    }

    var body: some View {
        Section {
            Toggle("MCP Server",isOn:$mcp.enabled)
            if mcp.enabled {
                if let endpoint {
                    LabeledContent("Address") { Text(verbatim:endpoint).font(.callout.monospaced()).textSelection(.enabled) }
                }
                LabeledContent("Token") {
                    Text(verbatim:reveal ? token : String(repeating:"•",count:12)).font(.callout.monospaced()).textSelection(.enabled)
                }
                .onTapGesture { reveal.toggle() }
                .accessibilityHint("Shows or hides the token")
                Menu("Copy Setup",systemImage:"doc.on.doc") {
                    Button("Claude Code Command") { copy(claudeCode) }
                    Button("JSON for Cursor and Other Clients") { copy(json) }
                    Button("Token Only") { copy(token) }
                }
                Button("New Token",systemImage:"arrow.clockwise") { token = mcp.newToken(); reveal = false }
                Toggle("iPhone Data",isOn:$mcp.phone)
                Toggle("Read PocketPi Files",isOn:$mcp.readFiles)
                Toggle("Change PocketPi Files",isOn:$mcp.writeFiles)
                Toggle("Send Tasks to Pi",isOn:$mcp.tasks)
                if mcp.calls > 0 {
                    VStack(alignment:.leading,spacing:2) {
                        Text("^[\(mcp.calls) tool call](inflect: true) since PocketPi opened.")
                        if let client = mcp.lastClient { Text("Latest from \(client).") }
                    }
                    .font(.footnote).foregroundStyle(.secondary)
                }
            }
        } header: { Text("MCP for Desktop Agents") } footer: {
            Text("Lets AI tools on your computer, such as Claude Code or Cursor, use this iPhone’s calendar, reminders, contacts, photos, location and notifications, PocketPi Files, and Pi. They need the token; a new token disconnects them. iPhone Data uses the same iOS permissions as Pi.")
        }
        .task(id:mcp.enabled) { if mcp.enabled { token = mcp.token } }
        .haptic(.success,trigger:copied)
    }
    private func copy(_ text:String) { UIPasteboard.general.string = text; copied += 1 }
}
