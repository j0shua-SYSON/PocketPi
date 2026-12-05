import SwiftUI

struct ModelChoice: Identifiable, Hashable {
    let provider: String
    let model: String
    let name: String
    let acceptsImages: Bool
    let photoSide:Int
    let photoBytes:Int
    var id: String { provider + "/" + model }
    init?(_ json: [String:Any]) {
        guard let p = json["provider"] as? String, let m = json["id"] as? String else { return nil }
        provider = p; model = m; name = json["name"] as? String ?? m
        acceptsImages = (json["input"] as? [String])?.contains("image") == true
        let limits = ((json["inputLimits"] as? [String:Any])?["images"] as? [String:Any])?["resize"] as? [String:Int] ?? [:]
        photoSide = max(1,min(1600,limits["maxWidth"] ?? 1600,limits["maxHeight"] ?? 1600))
        photoBytes = max(1,min(4000000,limits["maxBytes"] ?? 4000000))
    }
}
struct SavedSession: Identifiable {
    let id: String
    let name: String
    let date: Date
}
struct PendingPrompt:Identifiable {
    let id = UUID().uuidString
    let text:String
    let photo:Data?
    var error:String?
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
    @Published var transcriptIdentity = UUID()
    @Published var models = [ModelChoice]()
    @Published var model: ModelChoice?
    @Published var sessions = [SavedSession]()
    @Published var sessionPath: String?
    @Published private(set) var openingSession:SavedSession?
    private var switchRequest:String?
    private var switchingTo:String?
    private var transcriptRequest:String?
    @Published var canConfigure = false
    private var signingIn:ProviderSignIn?
    @Published var ready = false
    @Published var busy = false { didSet { background.update(workInProgress:busy || shellRunning) } }
    @Published var shellRunning = false { didSet { background.update(workInProgress:busy || shellRunning) } }
    let background = BackgroundActivity()
    @Published var draftReply = ""
    @Published var pending:[PendingPrompt] = []
    @Published var problem: String?
    @Published var dialog: Dialog?
    @Published var status = "Starting Pi…"
    let rpc = RPC()
    let providers = ProviderLibrary(state:Workspace().state)
    var settings:PiSettingsFile { PiSettingsFile(url:rpc.workspace.state.appendingPathComponent("settings.json")) }
    @Published var configuredProviders: [String] = []
    let browser = PocketBrowser()
    @Published var folders: [MountedFolder] = []
    @Published var currentFolder: UUID?
    @Published var effort = "off"
    @Published var effortLevels: [String] = []
    @Published var commands: [PiCommand] = []
    private var started = false
    private var preferredModel = UserDefaults.standard.string(forKey:"model")
    private var reportedModel:ModelChoice?
    private var modelRequest:String?
    private var catalogLoaded = false
    var loadingProviders:Bool { !catalogLoaded && (!canConfigure || !configuredProviders.isEmpty) && status != "Pi stopped" }
    @Published private(set) var unavailableModel:String?
    @Published private(set) var featuredModels:[String:[String]] = [:]
    @Published private(set) var pinnedSessions = Set(UserDefaults.standard.stringArray(forKey:"pinnedSessions") ?? [])
    private let sessionIndex = SessionIndex()
    private var scanGeneration = 0
    private let sessionQueue = DispatchQueue(label:"PocketPi.SessionList",qos:.utility)

    func start() {
        guard !started else { return }
        started = true
        refreshProviders()
        do { try browser.start() } catch { problem = error.localizedDescription }
        rpc.folderList = { [weak self] rows, id in DispatchQueue.main.async {
            guard let self else { return }
            if self.currentFolder != id {
                self.ready = false
                self.canConfigure = false
                self.resetModelState()
                self.sessions = []
                self.endSessionSwitch()
                self.sessionPath = nil
                self.lines = []
                self.transcriptIdentity = UUID()
                self.draftReply = ""
                self.pending = []
                self.scanGeneration += 1
            }
            self.folders = rows
            self.currentFolder = id
        } }
        rpc.notice = { [weak self] message in DispatchQueue.main.async { self?.problem = message } }
        rpc.status = { [weak self] phase in DispatchQueue.main.async { self?.status = phase } }
        rpc.configurable = { [weak self] in DispatchQueue.main.async {
            guard let self, self.signingIn == nil else { return }
            self.canConfigure = true
            self.refreshProviders()
        } }
        rpc.loginRecord = { [weak self] item in DispatchQueue.main.async {
            guard let self, let flow = self.signingIn, item["attempt"] as? String == flow.id else { return }
            flow.receive(item)
            if flow.outcome != nil {
                self.signingIn = nil
                self.refreshProviders()
            }
        } }
        rpc.record = { [weak self] item in
            // Pi delivers records in order on its reader queue. Decode saved photos and
            // pair tool calls here so opening a long chat leaves the main thread free.
            let data = item["data"] as? [String:Any]
            let history = (data?["messages"] as? [[String:Any]])?.reduce(into:[Line]()) { Line.add($1,to:&$0) }
            DispatchQueue.main.async {
                guard let self, self.signingIn == nil else { return }
                self.receive(item,history:history)
            }
        }
        rpc.failed = { [weak self] error in DispatchQueue.main.async {
            self?.ready = false; self?.busy = false; self?.shellRunning = false; self?.status = "Pi stopped"; self?.problem = error
            guard let self else { return }
            self.endSessionSwitch()
            for index in self.pending.indices where self.pending[index].error == nil { self.pending[index].error = error }
        } }
        rpc.launch()
    }
    func send(_ kind: String, _ values: [String:Any] = [:]) {
        if kind == "bash" { guard !shellRunning else { return }; shellRunning = true }
        var message = values
        message["type"] = kind
        message["id"] = UUID().uuidString
        rpc.send(message)
    }
    func select(_ choice: ModelChoice) {
        preferredModel = choice.id
        UserDefaults.standard.set(choice.id,forKey:"model")
        requestModel(choice)
    }
    private func requestModel(_ choice:ModelChoice) {
        model = nil; unavailableModel = nil
        let id = UUID().uuidString
        modelRequest = id
        rpc.send(["id":id,"type":"set_model","provider":choice.provider,"modelId":choice.model])
    }
    private func resetModelState() {
        catalogLoaded = false; modelRequest = nil; reportedModel = nil
        model = nil; models = []; effortLevels = []; unavailableModel = nil
    }
    private func matchModel() {
        guard catalogLoaded, modelRequest == nil else { return }
        if let preferredModel {
            guard let saved = models.first(where:{ $0.id == preferredModel }) else {
                model = nil; unavailableModel = preferredModel; return
            }
            if reportedModel?.id == preferredModel { model = saved; unavailableModel = nil }
            else { requestModel(saved) }
        } else if let reportedModel, models.contains(where:{ $0.id == reportedModel.id }) { model = reportedModel }
        else if let first = models.first { requestModel(first) } else { model = nil }
    }
    private func updateModelMenus() {
        let defaults = UserDefaults.standard
        var seen = defaults.dictionary(forKey:"knownProviderModels") as? [String:[String]] ?? [:]
        var additions = defaults.dictionary(forKey:"latestProviderModels") as? [String:[String]] ?? [:]
        let custom = (try? providers.configurations()) ?? [:]
        var featured:[String:[String]] = [:]
        for (provider,items) in Dictionary(grouping:models,by:\.provider) {
            let keys = items.map(\.model)
            if let previous = seen[provider] {
                let known = Set(previous)
                let new = keys.filter { !known.contains($0) }
                if !new.isEmpty { additions[provider] = new }
            }
            seen[provider] = keys
            let imported = ((custom[provider] as? ProviderLibrary.Object)?["models"] as? [ProviderLibrary.Object])?.compactMap { $0["id"] as? String } ?? []
            let available = Set(keys)
            let releases = (ProviderLibrary.releases[provider] ?? []).map(\.id).filter { available.contains($0) }
            let orderedImports = imported.filter { available.contains($0) }
            let newlyImported = Set(additions[provider] ?? [])
            let newImports = orderedImports.filter { newlyImported.contains($0) }
            var candidates = newImports + releases
            if releases.isEmpty { candidates += orderedImports }
            if candidates.isEmpty {
                if let upstream = providers.presets.first(where:{ $0.id == provider })?.defaultModel { candidates.append(upstream) }
                candidates += keys
            }
            var distinct = Set<String>()
            featured[provider] = Array(candidates.filter { distinct.insert($0).inserted }.prefix(releases.isEmpty ? 3 : 5))
        }
        defaults.set(seen,forKey:"knownProviderModels")
        defaults.set(additions,forKey:"latestProviderModels")
        featuredModels = featured
    }
    func refreshProviders() {
        do { configuredProviders = try providers.configured() } catch { problem = error.localizedDescription }
    }
    func startSignIn(_ preset:ProviderPreset) throws -> ProviderSignIn {
        guard preset.oauth != nil, canConfigure, !busy, !shellRunning, signingIn == nil else { throw PocketError("Wait for Pi to finish its current work.") }
        let flow = ProviderSignIn(preset)
        signingIn = flow
        ready = false
        canConfigure = false
        resetModelState()
        status = "Starting sign-in…"
        rpc.beginLogin(flow.id,provider:preset.id)
        return flow
    }
    func cancelSignIn(_ flow:ProviderSignIn) {
        flow.endBrowserTask()
        guard signingIn?.id == flow.id else { return }
        signingIn = nil
        rpc.cancelLogin(flow.id)
    }
    func changeProviders(_ action:(ProviderLibrary) throws -> Void) throws {
        guard canConfigure && !busy && !shellRunning else { throw PocketError("Wait for Pi to finish its current work.") }
        try action(providers)
        refreshProviders()
        ready = false
        canConfigure = false
        resetModelState()
        status = "Loading Pi providers…"
        rpc.reload()
    }
    func applySettings(_ changes:PiSettingsFile.Values) {
        guard canConfigure && !busy && !shellRunning else { problem = "Wait for Pi to finish before saving settings."; return }
        let file = settings
        ready = false; canConfigure = false
        resetModelState()
        status = "Applying Pi settings…"
        rpc.reload { try file.apply(changes) }
    }
    func submit(_ text: String, photo: Data? = nil) {
        guard openingSession == nil, ready, let model, photo == nil || model.acceptsImages else { problem = "Choose an available model for this message."; return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && photo == nil { return }
        let mode = UserDefaults.standard.string(forKey:"duringTurn") == "followUp" ? "followUp" : "steer"
        var args: [String:Any] = ["message":text, "streamingBehavior":mode]
        if let photo { args["images"] = [["type":"image","mimeType":"image/jpeg","data":photo.base64EncodedString()]] }
        let prompt = PendingPrompt(text:text,photo:photo)
        pending.append(prompt)
        args["type"] = "prompt"; args["id"] = prompt.id
        rpc.send(args)
        busy = true
    }
    func refreshSessions() {
        let dir = rpc.workspace.state.appendingPathComponent("sessions")
        let cwd = folders.first { $0.id == currentFolder }?.point ?? "/workspace"
        scanGeneration += 1
        let generation = scanGeneration
        let index = sessionIndex
        sessionQueue.async {
            let found = index.sessions(in:dir,cwd:cwd)
            DispatchQueue.main.async {
                if self.scanGeneration == generation { self.sessions = found }
            }
        }
    }
    func togglePin(_ id:String) {
        if !pinnedSessions.insert(id).inserted { pinnedSessions.remove(id) }
        UserDefaults.standard.set(pinnedSessions.sorted(),forKey:"pinnedSessions")
    }
    func openSession(_ session:SavedSession) {
        guard ready, !busy, !shellRunning else { return }
        guard session.id != (openingSession?.id ?? sessionPath) else { return }
        openingSession = session
        if switchRequest == nil { requestSwitch(session) }
    }
    private func requestSwitch(_ session:SavedSession) {
        let id = UUID().uuidString
        switchingTo = session.id; switchRequest = id; transcriptRequest = nil
        rpc.send(["type":"switch_session","id":id,"sessionPath":session.id])
    }
    private func endSessionSwitch() {
        openingSession = nil; switchRequest = nil; transcriptRequest = nil; switchingTo = nil
    }
    private func receive(_ item: [String:Any],history:[Line]?) {
        let type = item["type"] as? String
        let data = item["data"] as? [String:Any] ?? [:]
        switch type {
        case "response":
            if item["command"] as? String == "switch_session" {
                guard let target = openingSession, let id = item["id"] as? String, id == switchRequest else { return }
                if switchingTo != target.id { requestSwitch(target); return }
                if item["success"] as? Bool != true || data["cancelled"] as? Bool == true {
                    endSessionSwitch()
                    problem = item["error"] as? String ?? "Pi canceled the conversation switch."
                    send("get_state"); send("get_messages"); return
                }
                let messagesID = UUID().uuidString
                transcriptRequest = messagesID
                rpc.send(["type":"get_messages","id":messagesID])
                return
            }
            if item["command"] as? String == "get_messages", let target = openingSession {
                guard let id = item["id"] as? String, id == transcriptRequest else { return }
                if target.id != switchingTo { requestSwitch(target); return }
                sessionPath = target.id
                transcriptIdentity = UUID()
                lines = []; draftReply = ""; pending = []
                endSessionSwitch()
                send("get_state")
            }
            if item["command"] as? String == "bash" { shellRunning = false }
            if item["success"] as? Bool == false {
                if item["command"] as? String == "set_model" {
                    guard let id = item["id"] as? String, modelRequest == id else { return }
                    modelRequest = nil
                    unavailableModel = preferredModel
                }
                problem = item["error"] as? String
                if item["command"] as? String == "prompt" {
                    busy = false
                    if let index = pending.firstIndex(where:{ $0.id == item["id"] as? String }) {
                        pending[index].error = problem ?? "Pi could not send the message."
                    }
                }
                return
            }
            switch item["command"] as? String {
            case "get_state":
                #if DEBUG && targetEnvironment(simulator)
                if !ready { FileHandle.standardError.write(Data("PocketPi received Pi RPC state\n".utf8)) }
                #endif
                ready = true
                canConfigure = true
                refreshProviders()
                effort = data["thinkingLevel"] as? String ?? "off"
                reportedModel = (data["model"] as? [String:Any]).flatMap(ModelChoice.init)
                matchModel()
                busy = data["isStreaming"] as? Bool ?? false
                if openingSession == nil { sessionPath = data["sessionFile"] as? String }
                refreshSessions()
            case "get_messages": lines = history ?? []
            case "get_available_models":
                models = (data["models"] as? [[String:Any]] ?? []).compactMap(ModelChoice.init)
                catalogLoaded = true
                updateModelMenus()
                matchModel()
            case "set_model":
                guard let id = item["id"] as? String, modelRequest == id else { return }
                modelRequest = nil
                reportedModel = ModelChoice(data)
                matchModel()
                send("get_available_thinking_levels")
                send("get_state")
            case "get_available_thinking_levels": effortLevels = data["levels"] as? [String] ?? []
            case "set_thinking_level": send("get_state")
            case "get_commands": commands = (data["commands"] as? [[String:Any]] ?? []).compactMap(PiCommand.init)
            case "set_session_name": refreshSessions()
            case "bash": send("get_messages")
            case "new_session":
                transcriptIdentity = UUID()
                draftReply = ""; lines = []; pending = []; send("get_state"); send("get_messages")
            case "prompt":
                if data["disposition"] as? String == "handled" { pending.removeAll { $0.id == item["id"] as? String }; busy = false; send("get_available_models"); send("get_state") }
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
            if let m = item["message"] as? [String:Any] {
                if m["role"] as? String == "user", let index = pending.firstIndex(where:{ $0.error == nil }) { pending.remove(at:index) }
                Line.add(m,to:&lines)
            }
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
