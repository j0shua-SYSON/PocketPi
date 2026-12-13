import SwiftUI
import Observation
import OSLog

struct ModelChoice: Identifiable, Hashable {
    let provider: String
    let model: String
    let name: String
    let acceptsImages: Bool
    let contextWindow:Int
    let supportsReasoning:Bool
    let inputPrice:Double
    let photoSide:Int
    let photoBytes:Int
    var id: String { provider + "/" + model }
    init?(_ json: [String:Any]) {
        guard let p = json["provider"] as? String, let m = json["id"] as? String else { return nil }
        provider = p; model = m; name = json["name"] as? String ?? m
        inputPrice = (json["cost"] as? [String:Any])?["input"] as? Double ?? 0
        contextWindow = json["contextWindow"] as? Int ?? 0
        supportsReasoning = json["reasoning"] as? Bool ?? false
        acceptsImages = (json["input"] as? [String])?.contains("image") == true
        let limits = ((json["inputLimits"] as? [String:Any])?["images"] as? [String:Any])?["resize"] as? [String:Int] ?? [:]
        photoSide = max(1,min(1600,limits["maxWidth"] ?? 1600,limits["maxHeight"] ?? 1600))
        photoBytes = max(1,min(4000000,limits["maxBytes"] ?? 4000000))
    }
}
struct SavedSession: Identifiable,Equatable {
    let id: String
    let name: String
    let date: Date
    var cwd:String = "/workspace"
}
struct PendingPrompt:Identifiable {
    let id = UUID().uuidString
    let draft: SavedDraft
    let photos: [Data]
    var position = 0
    var text: String { draft.wireText }
    var accepted = false
    var queuedText: String?
    var queue: String? = nil
    var error:String?
    var detail:String?
}
struct Dialog: Identifiable {
    let id: String
    let method: String
    let title: String
    let message: String
    let options: [String]
    let prefill: String
    let placeholder: String
    let isFileApproval:Bool
    /// What an approval request would do, from Pi's permission gate.
    var approval: ApprovalDetail? = nil
}

@MainActor @Observable
final class Notebook {
    var lines = [Line]()
    var canvasDirectory: URL? {
        let root: URL?
        if let currentFolder { root = folders.first { $0.id == currentFolder }?.resolvedURL }
        else { root = rpc.workspace.documents }
        return root?.appendingPathComponent(".pocketpi/canvas",isDirectory:true)
    }
    func sendCanvasEvent(_ event: CanvasEvent) -> Bool {
        guard event.session == composerID, event.folder == currentFolder else { return false }
        let text = event.isPrompt ? event.payload : "Canvas event " + event.name + "\n" + event.payload
        return submit(text)
    }
    private(set) var history = ConversationHistory()
    var transcriptIdentity = UUID()
    var models = [ModelChoice]()
    var model: ModelChoice?
    var sessions = [SavedSession]()
    private(set) var listingSessions = true
    var browseAllFolders = false { didSet { refreshSessions() } }
    private var deleteAfterSwitch:String?
    private var sessionNames:[String:String] = UserDefaults.standard.dictionary(forKey:"sessionTitles") as? [String:String] ?? [:]
    var activeTitle:String {
        if let openingSession { return openingSession.name }
        if let saved = sessions.first(where:{ $0.id == sessionPath }) { return saved.name }
        guard let first = pending.first else { return "" }
        return Self.title(for:first.draft)
    }
    /// A chat's provisional title: its first line of text, or the first attachment's name.
    static func title(for draft:SavedDraft) -> String {
        let text = draft.text.trimmingCharacters(in:.whitespacesAndNewlines)
        if let line = text.split(whereSeparator:\.isNewline).first { return String(line.prefix(80)) }
        return draft.attachments.first.map { $0.isPhoto ? String(localized:"Attached photo") : $0.name } ?? ""
    }
    func sessionFile(_ id:String) -> URL? {
        SessionIndex.url(for:id,in:rpc.workspace.state.appendingPathComponent("sessions"))
    }
    func renameSession(_ session:SavedSession,to title:String) {
        let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if session.id == sessionPath && ready { send("set_session_name",["name":name]) }
        sessionNames[session.id] = name
        UserDefaults.standard.set(sessionNames,forKey:"sessionTitles")
        refreshSessions()
    }
    func removeSession(_ session:SavedSession) {
        if session.id == sessionPath {
            guard canStartSession else { problem = "Stop the current task before deleting this chat."; return }
            deleteAfterSwitch = session.id
            newSession()
        } else { removeClosedSession(session.id) }
    }
    private func removeClosedSession(_ id:String) {
        guard let file = sessionFile(id), id != sessionPath else { return }
        do {
            try FileManager.default.removeItem(at:file); ChatSpotlight.remove(id)
            if pinnedSessions.contains(id) { togglePin(id) }
            let locations = composerIDs.filter { $0.key.path == id }
            for (key,draftID) in locations {
                composerIDs.removeValue(forKey:key)
                if !composerIDs.values.contains(draftID) { drafts.discard(draftID) }
            }
            sessionNames.removeValue(forKey:id)
            UserDefaults.standard.set(sessionNames,forKey:"sessionTitles")
            refreshSessions()
        } catch { problem = "This chat could not be deleted. " + error.localizedDescription }
    }
    private(set) var sessionPath: String?
    let drafts = DraftStore()
    private(set) var composerID:UUID = UUID()
    private struct DraftLocation: Hashable,Codable {
        let folder:UUID?
        let path:String?
    }
    private static var draftLocationsKey:String {
        #if DEBUG && targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["POCKETPI_TEST_DRAFT_STORE"], let id = UUID(uuidString:value) {
            return "draftLocations.ui." + id.uuidString
        }
        #endif
        return "draftLocations"
    }
    @ObservationIgnored private var composerIDs:[DraftLocation:UUID] {
        didSet {
            if let data = try? JSONEncoder().encode(composerIDs) { UserDefaults.standard.set(data,forKey:Self.draftLocationsKey) }
        }
    }
    init() {
        let saved = UserDefaults.standard.data(forKey:Self.draftLocationsKey).flatMap { try? JSONDecoder().decode([DraftLocation:UUID].self,from:$0) } ?? [:]
        let folder = UserDefaults.standard.string(forKey:"currentFolder").flatMap(UUID.init(uuidString:))
        let key = DraftLocation(folder:folder,path:nil)
        let id = saved[key] ?? UUID()
        composerIDs = saved
        currentFolder = folder
        composerID = id
        composerIDs[key] = id
        // Know about saved providers before the first frame, so returning users never see the welcome screen flash.
        refreshProviders()
        // Pi takes a while to start in the guest; show the models it reported last time until it answers.
        models = cachedModels()
    }
    private static var catalogCache: URL { Workspace().support.appendingPathComponent("ModelCatalog.json") }
    /// The last catalog Pi reported, limited to providers that are still connected. Only for display:
    /// nothing is chosen or flagged as unavailable until Pi's own list arrives.
    private func cachedModels() -> [ModelChoice] {
        guard let data = try? Data(contentsOf:Self.catalogCache),
              let list = try? JSONSerialization.jsonObject(with:data) as? [[String:Any]] else { return [] }
        let connected = Set(configuredProviders)
        let downloads = Set(LocalLibrary.shared.enabled.map(\.id))
        return list.compactMap(ModelChoice.init).filter {
            connected.contains($0.provider) && ($0.provider != LocalModel.provider || downloads.contains($0.model))
        }
    }
    private var resumingEmptyDraft = false
    private(set) var openingSession:SavedSession?
    private(set) var creatingSession = false
    private var createRequest:String?
    private var createdStateRequest:String?
    private var createdHistoryRequest:String?
    var changingSession:Bool { creatingSession || openingSession != nil }
    var canStartSession:Bool { ready && !history.awaitingStartup && !busy && !changingSession }
    /// The open chat has nothing in it yet, so "New Chat" only needs to show it.
    var currentChatIsEmpty:Bool { lines.isEmpty && pending.isEmpty && !busy && !changingSession && !stream.hasText && history.error == nil }
    var canOpenNewChat:Bool { currentChatIsEmpty || canStartSession }
    private var switchRequest:String?
    private var switchingTo:String?
    private var transcriptRequest:String?
    var canConfigure = false
    private var signingIn:ProviderSignIn?
    var ready = false
    private(set) var workStart = 0
    private(set) var stopping = false
    private(set) var submissionID:String?
    private(set) var interrupted = false
    private var agentRunning = false
    var busy = false { didSet {
        // A crash reports itself; announcing "finished" first would be wrong.
        if busy != oldValue && runtimeFailure == nil { PocketFeedback.announce(busy ? String(localized:"Pi is working.") : String(localized:"Pi finished.")) }
        if busy && !oldValue { workStart = lines.count }
        background.set("turn",active:busy)
    } }
    let background = BackgroundActivity.shared
    let stream = ReplyStream()
    private var userEntryIDs:[String:[String]] = [:]
    private(set) var fileChanges: [FileChangeSet] = []
    func refreshChanges() {
        let path = sessionPath
        Task {
            let reports = await Task.detached(priority:.utility) { FileChangeSet.load(session:path) }.value
            if sessionPath == path { fileChanges = reports }
        }
    }
    var liveThinking = ""
    var turnStatus: String?
    private var forkDraft: String?
    private var forkOriginal: [Data] = []
    private var branchRequest:String?
    private func resetBranch() {
        branchRequest = nil
        forkDraft = nil
        forkOriginal = []
        regenerateBranch = false
    }
    func duplicateSession() {
        guard canStartSession else { return }
        startBranch(nil)
    }
    private func startBranch(_ entry:String?) {
        let id = UUID().uuidString
        branchRequest = id
        creatingSession = true
        history.invalidate()
        var request = ["id":id,"type":entry == nil ? "clone" : "fork"]
        request["entryId"] = entry
        rpc.send(request)
    }
    private var regenerateBranch = false
    func branch(from line:Line,regenerate:Bool = false) {
        guard canStartSession, let entry = line.entryID else { return }
        regenerateBranch = regenerate
        forkDraft = line.wireText ?? line.text; forkOriginal = line.photos
        startBranch(entry)
    }
    private func completeFork() {
        guard let text = forkDraft, let path = sessionPath else { return }
        let id = composerID
        var saved = drafts[id]
        saved.text = text
        let photos = forkOriginal
        for (index,data) in photos.enumerated() {
            let photo = DraftAttachment(id:UUID(),name:"Photo \(index+1)",path:nil)
            do {
                try FileManager.default.createDirectory(at:DraftAttachment.media,withIntermediateDirectories:true)
                try data.write(to:photo.photoURL,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication]); saved.attachments.append(photo)
            } catch { problem = "Couldn’t restore a photo to this branch." }
        }
        drafts[id] = saved
        if regenerateBranch && submit(saved,photos:photos,mode:nil) { drafts[id] = SavedDraft(); noticeText = "Retrying in a new branch." }
        else { noticeText = path.isEmpty ? nil : "Branch ready to edit." }
        regenerateBranch = false
    }
    var pending:[PendingPrompt] = []
    struct Issue:Identifiable {
        let id = UUID()
        let message:String
        var detail:String? = nil
        var title:String = String(localized:"Action couldn’t finish")
    }
    private var issues:[Issue] = []
    var currentIssue:Issue? { issues.first }
    var problem:String? {
        get { currentIssue?.message }
        set {
            if let message = newValue {
                if !issues.contains(where:{ $0.message == message }) { issues.append(Issue(message:message)) }
            } else if !issues.isEmpty { issues.removeFirst() }
        }
    }
    /// A plain-language reading of a provider or runtime error, or nil when it isn't one of the common cases.
    static func describeFailure(_ detail:String?,online:Bool = true) -> String? {
        let raw = detail?.lowercased() ?? ""
        if raw.contains("401") || raw.contains("403") || raw.contains("api key") || raw.contains("unauthorized") {
            return String(localized:"The provider didn’t accept these credentials. Open Providers to check your key or sign in again.")
        }
        if raw.contains("429") || raw.contains("rate limit") || raw.contains("quota") {
            return String(localized:"The provider reached its usage limit. Try again later or choose a different model.")
        }
        if raw.contains("context") && (raw.contains("length") || raw.contains("too long") || raw.contains("exceed")) {
            return String(localized:"This chat is longer than the model can read. Compact it from Chat Info or start a new chat.")
        }
        if raw.contains("overloaded") || raw.contains(" 503") || raw.contains(" 529") {
            return String(localized:"The provider is busy right now. Try again in a moment.")
        }
        if !online || raw.contains("network") || raw.contains("timed out") || raw.contains("fetch failed") {
            return String(localized:"PocketPi couldn’t reach the provider. Check your connection and try again.")
        }
        return nil
    }
    private func rpcFailure(_ detail:String?,fallback:String) -> String {
        Self.describeFailure(detail,online:networkAvailable) ?? fallback
    }
    private func reportRPC(_ command:String?,detail:String?) {
        if let detail { Logger(subsystem:"com.j0shua.PocketPi",category:"Pi").error("Request \(command ?? "unknown",privacy:.public) failed: \(detail,privacy:.private)") }
        let message = rpcFailure(detail,fallback:String(localized:"Pi couldn’t complete this request. Try again from this chat."))
        if !issues.contains(where:{ $0.message == message && $0.detail == detail }) {
            issues.append(Issue(message:message,detail:detail,title:String(localized:"Request Failed")))
        }
    }
    struct RuntimeFailure {
        let message:String
        let canRetry:Bool
    }
    private(set) var runtimeFailure:RuntimeFailure?
    var dialog: Dialog?
    var networkAvailable = true
    var retriedRuntime = false
    private(set) var phase = RuntimePhase.starting
    var status:String { phase.title }
    let rpc = RPC()
    private(set) var workspaceReady = false
    let providers = ProviderLibrary(state:Workspace().state,deviceCredentials:true)
    var settings:PiSettingsFile { PiSettingsFile(url:rpc.workspace.state.appendingPathComponent("settings.json")) }
    var providerError:String?
    var customProviderIDs = Set<String>()
    var providerStatus:[String:String] = [:]
    private var pendingProviderReload = false
    private var pendingLocalReload = false
    var canEditProviders:Bool { !busy && !changingSession && signingIn == nil && packageOperation == nil }
    var configuredProviders: [String] = []
    private(set) var installedPackages: [String] = []
    private(set) var packageOperation: String? { didSet { background.set("package",active:packageOperation != nil) } }
    private(set) var packageProgress = ""
    private(set) var installedPackagesLoaded = false
    private(set) var packageDetails = ""
    private(set) var packageReadError: String?
    private(set) var packageInstalling = false
    private var lastPackageChange: (String,Bool)?
    func retryPackage() { if let (source,install) = lastPackageChange { changePackage(source,install:install) } }
    var packageCaption: String? { packageOperation.map { (packageInstalling ? "Installing " : "Removing ") + (GalleryPackage.npmIdentity($0)?.name ?? $0) + "…" } }
    var noticeIsError = false
    var noticeText: String? { didSet { noticeIsError = false } }
    var extensionStatus: [String:String] = [:]
    var extensionWidgets: [String:[String]] = [:]
    private var queuedDialogs:[Dialog] = []
    private func enqueue(_ request:Dialog,timeout:Double?) {
        if dialog == nil { dialog = request } else { queuedDialogs.append(request) }
        if let timeout, timeout.isFinite && timeout >= 0 {
            DispatchQueue.main.asyncAfter(deadline:.now()+min(timeout/1000,2_147_483_647)) { [weak self] in
                guard let self else { return }
                if self.dialog?.id == request.id { self.reply(request,["cancelled":true]) }
                else if let i = self.queuedDialogs.firstIndex(where:{ $0.id == request.id }) {
                    self.queuedDialogs.remove(at:i); self.rpc.send(["type":"extension_ui_response","id":request.id,"cancelled":true])
                }
            }
        }
    }
    private(set) var packageError: String?
    var canChangeConfiguration:Bool { canConfigure && !busy && !changingSession && signingIn == nil && packageOperation == nil }
    let browser = PocketBrowser()
    let personalBrowser = PocketBrowser(profile:.personal)
    let privateBrowser = PocketBrowser(profile:.privatePage)
    var browserProfile = PocketBrowser.Profile.agent
    var selectedBrowser: PocketBrowser {
        switch browserProfile { case .agent:browser; case .personal:personalBrowser; case .privatePage:privateBrowser }
    }
    func openSource(_ url:URL) throws {
        try personalBrowser.navigate(url.absoluteString)
        browserProfile = .personal
    }
    var folderError:String?
    var folders: [MountedFolder] = Folders.savedEntries()
    var unavailableFolder:MountedFolder? { folders.first { $0.id == currentFolder && ($0.needsAccess || $0.connecting) } }
    // Transient text, scoped to this workstation window and project. Never export it with settings.
    var commitDrafts:[UUID?:String] = [:]
    var currentFolder: UUID?
    private var effortRequest:(id:String,previous:String,level:String)?
    /// The thinking effort new chats start with: the last level chosen in the picker.
    private var defaultEffort = UserDefaults.standard.string(forKey:"defaultThinkingLevel")
    func changeEffort(_ level:String) {
        guard ready, !busy, effortLevels.contains(level), effort != level else { return }
        let id = UUID().uuidString
        effortRequest = (id,effortRequest?.previous ?? effort,level)
        effort = level
        rpc.send(["id":id,"type":"set_thinking_level","level":level])
    }
    private func saveDefaultEffort(_ level:String) {
        defaultEffort = level
        UserDefaults.standard.set(level,forKey:"defaultThinkingLevel")
        // Pi reads its default when it starts, so a chat it opens at launch uses the level too.
        // Staged rather than written, so Pi never overwrites it; it isn't worth a restart on its own.
        try? settings.stage("defaultThinkingLevel",value:level)
    }
    var effort = "off"
    var effortLevels: [String] = []
    var commands: [PiCommand] = []
    private(set) var commandsLoaded = false
    private static let skillCommandsKey = "enableSkillCommands"
    /// Settings → Chat → Show Skill Commands, read the way the Settings screen reads it (including unapplied changes).
    private var showsSkillCommands:Bool {
        guard let values = try? settings.effective() else { return true }
        return PiSettingsFile.value(Self.skillCommandsKey,in:values) as? Bool ?? true
    }
    private var started = false
    private var preferredModel = UserDefaults.standard.string(forKey:"model")
    private var reportedModel:ModelChoice?
    private var modelRequest:String?
    private var requestedModel:ModelChoice?
    /// Why the pending model request was sent: the person's choice, their saved model, a stand-in while the saved
    /// model is unavailable, or a first pick when nothing is saved yet. A stand-in never becomes the saved preference.
    private enum ModelRequestKind { case chosen, preferred, fallback, initial }
    private var modelRequestKind = ModelRequestKind.chosen
    /// Models PocketPi chose automatically and Pi refused; none is requested again until Pi restarts, so a
    /// refused saved model and a refused stand-in can't take turns failing.
    private var rejectedModels = Set<String>()
    private var useSessionModel = false
    private(set) var recentModels = UserDefaults.standard.stringArray(forKey:"recentModelIDs") ?? []
    private(set) var sessionStats:[String:Any] = [:]
    private(set) var modelName = UserDefaults.standard.string(forKey:"lastModelName") ?? "Models"
    var displayedModel:ModelChoice? { requestedModel ?? model }
    var selectingModel:Bool { modelRequest != nil }
    private var catalogLoaded = false
    private(set) var modelCatalogDetail:String?
    var modelCatalogError:String?
    var loadingProviders:Bool { !catalogLoaded && modelCatalogError == nil && (!canConfigure || !configuredProviders.isEmpty) && runtimeFailure == nil }
    private(set) var unavailableModel:String?
    private(set) var featuredModels:[String:[String]] = [:]
    private(set) var pinnedSessions = Set(UserDefaults.standard.stringArray(forKey:"pinnedSessions") ?? [])
    private let sessionIndex = SessionIndex()
    @ObservationIgnored private var scanGeneration = 0
    private let sessionQueue = DispatchQueue(label:"PocketPi.SessionList",qos:.utility)

    func start() {
        guard !started else { return }
        started = true
        WorkstationBackups.shared.workstationBusy = { [weak self] in self?.busy == true || self?.packageOperation != nil }
        let sessionsFolder = rpc.workspace.state.appendingPathComponent("sessions")
        Task { await SpendingGuard.shared.refresh(sessions:sessionsFolder) }
        background.describeFinish = { [weak self] in self?.finishSummary() ?? (title:"PocketPi",body:String(localized:"Your chat is ready."),session:nil) }
        let restoredFolder = currentFolder
        if let path = UserDefaults.standard.string(forKey:"lastSession." + (restoredFolder?.uuidString ?? "workspace")), let file = sessionFile(path) {
            Task {
                let cached = await Task.detached(priority:.userInitiated) { try? SavedTranscript.lines(file) }.value
                if let cached, !cached.isEmpty, currentFolder == restoredFolder, !ready, lines.isEmpty && !changingSession {
                    selectComposer(for:path,continuing:false); lines = cached
                }
            }
        }
        background.onExpire = { [weak self] in self?.stop() }
        background.onInterruption = { [weak self] in
            guard let self else { return }
            self.lines.append(Line(id:self.lines.count,kind:.notice,text:"Open this chat to continue the task.",heading:"Paused in the background"))
        }
        background.set("install",active:true)
        drafts.onError = { [weak self] _ in self?.problem = "Your draft is still open, but could not be saved on this device. Check available storage." }
        refreshSessions()
        refreshProviders()
        // Pi reads its permissions file directly, so bring an older one up to date before Pi starts.
        AgentControls.migrate()
        for page in [browser,personalBrowser,privateBrowser] {
            page.downloadDirectory = { [weak self] in
                self?.folders.first(where:{ $0.id == self?.currentFolder })?.resolvedURL ?? Workspace().documents
            }
        }
        browser.deviceFolders = { [weak self] in self?.folders ?? [] }
        browser.canvasDirectory = { [weak self] in self?.canvasDirectory }
        do { try browser.start() } catch { problem = error.localizedDescription }
        rpc.folderList = { [weak self] rows, id in DispatchQueue.main.async {
            guard let self else { return }
            self.workspaceReady = true
            self.background.set("install",active:false)
            if self.currentFolder != id {
                self.ready = false
                self.canConfigure = false
                self.dialog = nil; self.queuedDialogs.removeAll()
                self.resetModelState()
                self.sessions = []
                self.endSessionSwitch()
                self.endSessionCreation()
                if self.lines.isEmpty && self.pending.isEmpty {
                    // Pi assigns a path before persisting its first assistant message. A
                    // workspace reopened at an empty chat may therefore have a new path.
                    self.composerIDs[DraftLocation(folder:self.currentFolder,path:nil)] = self.composerID
                }
                let emptyDraft = self.composerIDs[DraftLocation(folder:id,path:nil)]
                self.resumingEmptyDraft = emptyDraft != nil
                self.composerID = emptyDraft ?? UUID()
                self.sessionPath = nil
                self.sessionStats = [:]
                self.lines = []
                self.transcriptIdentity = UUID()
                self.stream.reset(); self.liveThinking = ""; self.turnStatus = nil; self.noticeText = nil
                self.pending = []
                self.scanGeneration += 1
            }
            let changedFolder = self.currentFolder != id
            self.folders = rows
            self.currentFolder = id
            // List the new folder's chats now rather than waiting for Pi, which may not start without a provider.
            if changedFolder { self.listingSessions = true; self.refreshSessions() }
        } }
        rpc.folderIssue = { [weak self] issue in DispatchQueue.main.async { self?.folderError = issue } }
        rpc.notice = { [weak self] message in DispatchQueue.main.async { self?.problem = message } }
        rpc.status = { [weak self] phase in DispatchQueue.main.async {
            self?.phase = phase
            self?.runtimeFailure = nil
        } }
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
        rpc.networkChanged = { [weak self] online in DispatchQueue.main.async { self?.networkAvailable = online } }
        rpc.record = { [weak self] item,folder,generation in
            // Pi delivers records in order on its reader queue. Decode saved photos and
            // pair tool calls here so opening a long chat leaves the main thread free.
            let data = item["data"] as? [String:Any]
            let history = data.flatMap(SessionBranch.entries(from:))?.reduce(into:[Line]()) { Line.addEntry($1,to:&$0) }
            DispatchQueue.main.async {
                guard generation.isCurrent, let self, self.signingIn == nil, self.packageOperation == nil, self.currentFolder == folder else { return }
                self.receive(item,history:history)
            }
        }
        rpc.failed = { [weak self] error,canRetry in DispatchQueue.main.async {
            guard let self else { return }
            self.runtimeFailure = RuntimeFailure(message:error,canRetry:canRetry)
            self.ready = false; self.agentRunning = false; self.busy = false; self.phase = .stopped; self.stream.reset(); self.stopping = false
            self.liveThinking = ""; self.turnStatus = nil
            self.background.set("install",active:false)
            UIAccessibility.post(notification:.announcement,argument:error)
            self.deleteAfterSwitch = nil
            self.endSessionSwitch()
            self.endSessionCreation()
            self.dialog = nil; self.queuedDialogs.removeAll()
            self.history.invalidate()
            for index in self.pending.indices where self.pending[index].error == nil { self.pending[index].error = "Message interrupted. You can edit it and try again." }
        } }
        rpc.launch()
    }
    func retryRuntime() {
        guard let failure = runtimeFailure, failure.canRetry else { return }
        if problem == failure.message { problem = nil }
        runtimeFailure = nil
        retriedRuntime = true
        phase = .restarting
        canConfigure = false
        resetModelState()
        rpc.reload(continuing:sessionPath,in:currentFolder)
    }
    func recoverInNewChat() {
        guard runtimeFailure?.canRetry == true else { return }
        runtimeFailure = nil; phase = .newChat
        canConfigure = false; resetModelState(); lines = []; pending = []
        selectComposer(for:nil,continuing:false)
        rpc.reload(in:currentFolder,fresh:true)
    }
    func send(_ kind: String, _ values: [String:Any] = [:]) {
        if kind == "get_available_models" { modelCatalogError = nil; modelCatalogDetail = nil }
        var message = values
        message["type"] = kind
        message["id"] = UUID().uuidString
        if kind == "get_entries", let id = message["id"] as? String { history.expect(id) }
        rpc.send(message)
    }
    func retryHistory() {
        guard ready, !changingSession, history.error != nil, !history.isRetrying else { return }
        send("get_entries")
    }
    func select(_ choice: ModelChoice) {
        guard ready, !busy else { return }
        useSessionModel = false
        requestModel(choice,kind:.chosen)
    }
    private func requestModel(_ choice:ModelChoice,kind:ModelRequestKind) {
        requestedModel = choice
        modelRequestKind = kind
        // A fallback keeps the notice that the saved model is unavailable.
        if kind != .fallback { unavailableModel = nil }
        let id = UUID().uuidString
        modelRequest = id
        rpc.send(["id":id,"type":"set_model","provider":choice.provider,"modelId":choice.model])
    }
    private func resetModelState() {
        extensionWidgets = [:]; extensionStatus = [:]; queuedDialogs = []
        commandsLoaded = false
        commands = []
        history = ConversationHistory()
        catalogLoaded = false; modelCatalogError = nil; modelCatalogDetail = nil; modelRequest = nil; requestedModel = nil; effortRequest = nil; reportedModel = nil
        model = nil; models = cachedModels(); effortLevels = []; unavailableModel = nil; rejectedModels = []
    }
    func retryModelCatalog() {
        guard ready else { return }
        send("get_available_models")
    }
    private func matchModel() {
        guard modelRequest == nil else { return }
        let localOnly = preferredModel?.hasPrefix(LocalModel.provider + "/") == true
        if let reportedModel, !localOnly || reportedModel.provider == LocalModel.provider {
            model = reportedModel
            modelName = reportedModel.name
        }
        guard catalogLoaded else { return }
        if useSessionModel, let reportedModel, !localOnly || reportedModel.provider == LocalModel.provider {
            model = reportedModel
            return
        }
        if let preferredModel, let saved = models.first(where:{ $0.id == preferredModel }),
           reportedModel?.id == saved.id || !rejectedModels.contains(saved.id) {
            unavailableModel = nil
            if reportedModel?.id == saved.id { model = saved }
            else { requestModel(saved,kind:.preferred) }
            return
        }
        // The saved model stays saved, so it's chosen again once its provider is back; until then, say so.
        if let preferredModel {
            // rememberModel saves the name alongside the ID.
            unavailableModel = UserDefaults.standard.string(forKey:"lastModelName") ?? preferredModel
        }
        // Deleting a local model must never silently route the next prompt to a network provider.
        if localOnly { model = nil; return }
        if let reportedModel, models.contains(where:{ $0.id == reportedModel.id }) { model = reportedModel }
        else if let first = models.first(where:{ !rejectedModels.contains($0.id) }) { requestModel(first,kind:preferredModel == nil ? .initial : .fallback) }
        else { model = nil }
    }

    private func rememberModel(_ choice:ModelChoice) {
        preferredModel = choice.id
        model = choice
        modelName = choice.name
        recentModels = Array(([choice.id] + recentModels.filter { $0 != choice.id }).prefix(6))
        UserDefaults.standard.set(choice.id,forKey:"model")
        UserDefaults.standard.set(choice.name,forKey:"lastModelName")
        UserDefaults.standard.set(recentModels,forKey:"recentModelIDs")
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
            let recent = recentModels.compactMap { chosen in items.first { $0.id == chosen }?.model }
            let standard = providers.presets.first(where:{ $0.id == provider })?.defaultModel
            // Aggregators publish many experimental releases. Include the newest available
            // entry in each of the major coding-model families before the release list.
            let families = ["anthropic/claude-sonnet","anthropic/claude-opus","openai/gpt-","google/gemini-"]
            let popular = provider == "openrouter" ? families.compactMap { family in releases.first { $0.hasPrefix(family) } } : []
            var candidates = recent + [standard].compactMap { $0 }.filter(available.contains) + popular + newImports + releases
            if releases.isEmpty { candidates += orderedImports }
            candidates = candidates.filter(available.contains)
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
        do {
            configuredProviders = try providers.configured().filter { $0 != LocalModel.provider }
            if !LocalLibrary.shared.enabled.isEmpty { configuredProviders.insert(LocalModel.provider,at:0) }
            let configuration = try providers.configurations()
            // A built-in provider with model IDs added to it is still that provider; only a server address makes an endpoint.
            customProviderIDs = Set(configuredProviders.filter { id in
                (configuration[id] as? ProviderLibrary.Object)?["baseUrl"] != nil || !providers.presets.contains(where:{ $0.id == id })
            })
            var status:[String:String] = [:]
            var connected = Set<String>()
            for id in configuredProviders {
                if id == LocalModel.provider { status[id] = String(localized:"Runs on this device"); continue }
                let kind = try providers.credential(id)["type"] as? String
                if kind != nil { connected.insert(id) }
                if kind == "oauth" { status[id] = "Signed in" }
                else if kind == "api_key" { status[id] = "API key saved" }
                else { status[id] = customProviderIDs.contains(id) ? "Custom endpoint" : "No credentials saved" }
            }
            providerStatus = status
            updateReconnectList(connected:connected)
            providerError = nil
        } catch { providerError = String(localized:"PocketPi couldn’t read your saved providers. Check device storage or restore the provider settings.") }
        refreshPackages()
    }
    /// Built-in providers that were connected before a restore and still need their credentials.
    private(set) var providersToReconnect:[String] = []
    private static let restoreListKey = "restoreProviderIDs"
    private func updateReconnectList(connected:Set<String>) {
        let saved = UserDefaults.standard.stringArray(forKey:Self.restoreListKey) ?? []
        // A provider leaves the list once it's connected again.
        let remaining = saved.filter { !connected.contains($0) }
        if remaining.count != saved.count { storeReconnectList(remaining) }
        providersToReconnect = remaining.filter { id in providers.presets.contains { $0.id == id } }
    }
    private func storeReconnectList(_ ids:[String]) {
        if ids.isEmpty { UserDefaults.standard.removeObject(forKey:Self.restoreListKey) }
        else { UserDefaults.standard.set(ids,forKey:Self.restoreListKey) }
    }
    /// Takes a provider off the list of providers to reconnect after a restore.
    func forgetRestoredProvider(_ id:String) {
        let saved = UserDefaults.standard.stringArray(forKey:Self.restoreListKey) ?? []
        if saved.contains(id) { storeReconnectList(saved.filter { $0 != id }) }
        providersToReconnect.removeAll { $0 == id }
    }
    /// Removes a provider's credentials and configuration.
    func removeProvider(_ id:String) throws {
        try changeProviders { try $0.remove(id) }
        forgetRestoredProvider(id)
    }
    /// Asks a custom endpoint's server for its models and returns the IDs Pi doesn't have yet.
    func newEndpointModels(_ provider:String) async throws -> [String] {
        guard let config = try providers.custom(provider), let raw = config["baseUrl"] as? String,
              let base = ProviderProbe.endpoint(raw) else {
            throw PocketError(String(localized:"PocketPi can only check servers with an HTTPS address, or an HTTP address on this network."))
        }
        let api = config["api"] as? String ?? "openai-completions"
        let saved = try providers.credential(provider)["key"] as? String ?? ""
        // An imported provider may name its key inline; never send an environment variable name or a command.
        let inline = config["apiKey"] as? String ?? ""
        let literal = inline != "local" && !inline.hasPrefix("!") && inline.range(of:"^[A-Z_][A-Z0-9_]*$",options:.regularExpression) == nil
        let key = saved.isEmpty && literal ? inline : saved
        let result = try await ProviderProbe.models(base:base,api:api,key:key,provider:nil)
        // Read again: the list may have changed while the server answered.
        let latest = try providers.custom(provider) ?? config
        let entries = latest["models"] as? [ProviderLibrary.Object] ?? []
        let known = Set(entries.compactMap { $0["id"] as? String })
        return result.ids.filter { !known.contains($0) }
    }
    /// Adds model IDs to a provider and restarts Pi to load them.
    func addModels(_ ids:[String],provider:String) throws {
        try changeProviders { try $0.addModels(ids,provider:provider) }
        applyProviderChanges()
    }
    func refreshPackages() {
        defer { installedPackagesLoaded = true }
        packageReadError = nil
        do {
            let sources = (try settings.read()["packages"] as? [Any] ?? []).compactMap { entry -> String? in
                if let source = entry as? String { return source }
                return (entry as? [String:Any])?["source"] as? String
            }
            installedPackages = Array(Set(sources)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        } catch { packageReadError = error.localizedDescription }
    }
    func clearPackageError() { packageError = nil }
    func installPackage(_ item:GalleryPackage) {
        guard GalleryPackage.valid(name:item.id,version:item.version) else { packageError = "The registry returned an invalid package name or version."; return }
        changePackage(item.source,install:true)
    }
    func removePackage(_ source:String) {
        guard installedPackages.contains(source), !source.hasPrefix("-"), !source.utf8.contains(0) else {
            packageError = "The package source could not be removed."
            return
        }
        changePackage(source,install:false)
    }
    private func changePackage(_ source:String,install:Bool) {
        guard canChangeConfiguration else { packageError = "Wait for Pi to finish its current work."; return }
        packageError = nil
        packageInstalling = install
        lastPackageChange = (source,install)
        packageOperation = source
        ready = false
        canConfigure = false
        packageProgress = ""; packageDetails = ""; noticeText = nil
        resetModelState()
        phase = install ? .installing : .removing
        rpc.changePackage(source,install:install,session:sessionPath,folder:currentFolder,progress:{ [weak self] in self?.packageProgress = $0 }) { [weak self] result in
            guard let self else { return }
            self.packageOperation = nil
            self.refreshPackages()
            switch result {
            case .success: self.noticeText = install ? "Package installed." : "Package removed."
            case .failure(let error):
                self.packageDetails = error.localizedDescription
                let log = self.packageDetails.lowercased()
                if log.contains("enospc") || log.contains("no space") { self.packageError = "Free some device storage, then try again." }
                else if log.contains("404") { self.packageError = "The registry couldn’t find this package or version." }
                else if log.contains("eacces") || log.contains("permission denied") { self.packageError = "Pi couldn’t write the package files." }
                else if log.contains("network") || log.contains("timed out") || log.contains("resolve") { self.packageError = "Check the connection to the package registry and try again." }
                else if log.contains("cancelled") { self.packageError = self.packageDetails }
                else { self.packageError = install ? "Couldn’t install the package." : "Couldn’t remove the package." }
                self.noticeText = self.packageError
                self.noticeIsError = true
            }
        }
    }
    func startSignIn(_ preset:ProviderPreset) throws -> ProviderSignIn {
        guard preset.oauth != nil, canChangeConfiguration else { throw PocketError(String(localized:"Wait for Pi to finish its current work.")) }
        let flow = ProviderSignIn(preset)
        signingIn = flow
        ready = false
        canConfigure = false
        resetModelState()
        phase = .signingIn
        rpc.beginLogin(flow.id,provider:preset.id,session:sessionPath,folder:currentFolder)
        return flow
    }
    func cancelSignIn(_ flow:ProviderSignIn) {
        flow.endBrowserTask()
        guard signingIn?.id == flow.id else { return }
        signingIn = nil
        rpc.cancelLogin(flow.id)
    }
    func changeProviders(_ action:(ProviderLibrary) throws -> Void) throws {
        guard canEditProviders else { throw PocketError(String(localized:"Wait for Pi to finish its current work.")) }
        let previous = try providers.snapshot()
        try action(providers)
        refreshProviders()
        if try previous != providers.snapshot() { pendingProviderReload = true }
    }
    func localModelsChanged() {
        refreshProviders()
        pendingLocalReload = true
        pendingProviderReload = true
        applyProviderChanges()
    }

    func applyProviderChanges() {
        guard pendingProviderReload, canChangeConfiguration else { return }
        pendingProviderReload = false
        pendingLocalReload = false
        ready = false
        canConfigure = false
        resetModelState()
        phase = .providers
        rpc.reload(continuing:sessionPath,in:currentFolder)
    }
    private(set) var settingsNeedRestart = false
    private var settingsClosed = true
    func beginSettings() { settingsClosed = false }
    func searchServiceChanged() { settingsNeedRestart = true; applyClosedSettings() }
    /// A reset rewrites the settings file; Pi restarts through the normal path when Settings closes and Pi is idle,
    /// rather than a direct reload that left chat state believing Pi was still ready.
    func settingsWereReset() { settingsNeedRestart = true; applyClosedSettings() }
    func setPreference(_ key:String,value:Any) throws {
        try settings.stage(key,value:value)
        // Pi only uses this setting in its terminal interface, so PocketPi applies it to the command list itself.
        if key == Self.skillCommandsKey {
            if ready { send("get_commands") }
            return
        }
        let live:[String:(String,String)] = ["steeringMode":("set_steering_mode","mode"),"followUpMode":("set_follow_up_mode","mode"),
                                             "compaction.enabled":("set_auto_compaction","enabled"),"retry.enabled":("set_auto_retry","enabled")]
        if ready,let (command,parameter) = live[key] {
            send(command,[parameter:value])
        } else { settingsNeedRestart = true }
    }
    func finishSettings() {
        settingsClosed = true
        applyClosedSettings()
    }
    func applyClosedSettings() {
        guard settingsClosed, settingsNeedRestart, canChangeConfiguration else { return }
        settingsNeedRestart = false
        pendingProviderReload = false
        pendingLocalReload = false
        ready = false; canConfigure = false; resetModelState()
        phase = .settings
        rpc.reload(continuing:sessionPath,in:currentFolder)
    }
    private func cancelDialogs() {
        let pending = [dialog].compactMap { $0 } + queuedDialogs
        dialog = nil; queuedDialogs.removeAll()
        for request in pending { rpc.send(["type":"extension_ui_response","id":request.id,"cancelled":true]) }
    }
    /// Today's spending against the daily limit, after each reply.
    private func checkSpending(_ cost:Double) {
        let guardrail = SpendingGuard.shared
        switch guardrail.add(cost) {
        case .none: return
        case .warn:
            noticeText = guardrail.message
        case .stop:
            if busy && !stopping { stop() }
            noticeText = guardrail.message + " " + String(localized:"Pi stopped.")
        }
        noticeIsError = true
        background.notify(noticeText ?? guardrail.message)
    }
    /// Re-reads today's spending from the chats, which includes summaries Pi wrote when it compacted a chat.
    private func recountSpending() {
        let folder = rpc.workspace.state.appendingPathComponent("sessions")
        Task { [weak self] in
            let guardrail = SpendingGuard.shared
            await guardrail.refresh(sessions:folder)
            guard let self, guardrail.reached, guardrail.stopsAtLimit, self.busy, !self.stopping else { return }
            self.stop()
            self.noticeText = guardrail.message + " " + String(localized:"Pi stopped.")
            self.noticeIsError = true
            self.background.notify(guardrail.message)
        }
    }
    /// The notification when a task ends in the background: the chat's title and the start of Pi's reply.
    private func finishSummary() -> (title:String,body:String,session:String?) {
        let title = activeTitle.isEmpty ? String(localized:"Pi finished") : activeTitle
        let recent = lines.suffix(from:min(workStart,lines.count))
        var body = String(localized:"Your chat is ready.")
        if let failure = recent.last(where:{ $0.kind == .failure }), recent.last?.kind == .failure {
            body = String(localized:"Pi stopped: ") + failure.text
        } else if let reply = recent.last(where:{ $0.kind == .assistant }) {
            body = NotificationRouter.preview(reply.text)
        }
        body = body.trimmingCharacters(in:.whitespacesAndNewlines)
        if body.count > 220 { body = String(body.prefix(220)) + "…" }
        return (title,body.isEmpty ? String(localized:"Your chat is ready.") : body,sessionPath)
    }
    func stop() {
        guard busy, !stopping else { return }
        stopping = true
        interrupted = true
        cancelDialogs()
        // Drain the queues before abort can settle the current turn and start another.
        send("clear_queue")
        send("abort")
    }

    @discardableResult
    func submit(_ text: String) -> Bool { submit(SavedDraft(text: text), photos: [], mode: nil) }
    @discardableResult
    func submit(_ draft: SavedDraft, photos: [Data], mode override: String?) -> Bool {
        guard history.error == nil, !history.awaitingStartup, !changingSession, !selectingModel, ready, !stopping, let model,
              photos.isEmpty || model.acceptsImages else { return false }
        guard preferredModel?.hasPrefix(LocalModel.provider + "/") != true || model.provider == LocalModel.provider else { return false }
        if SpendingGuard.shared.blocksNewTasks {
            noticeText = SpendingGuard.shared.message + " " + String(localized:"Raise it in Settings → Usage to keep going.")
            noticeIsError = true
            return false
        }
        let text = draft.wireText
        guard !text.isEmpty || !photos.isEmpty else { return false }
        let mode = override ?? (UserDefaults.standard.string(forKey: "duringTurn") == "followUp" ? "followUp" : "steer")
        var args: [String: Any] = ["message": text, "streamingBehavior": mode]
        if !photos.isEmpty {
            args["images"] = photos.map { ["type": "image", "mimeType": "image/jpeg", "data": $0.base64EncodedString()] }
        }
        let prompt = PendingPrompt(draft: draft, photos: photos, position:lines.count, queue: busy ? mode : nil)
        submissionID = prompt.id
        interrupted = false
        pending.append(prompt)
        if let path = sessionPath, !sessions.contains(where:{ $0.id == path }) {
            let name = Self.title(for:draft)
            sessions.insert(SavedSession(id:path,name:name.isEmpty ? String(localized:"Attached photo") : name,date:Date(),cwd:folders.first { $0.id == currentFolder }?.point ?? "/workspace"),at:0)
        }
        args["type"] = "prompt"; args["id"] = prompt.id
        rpc.send(args)
        busy = true
        return true
    }
    func refreshSessions() {
        let dir = rpc.workspace.state.appendingPathComponent("sessions")
        let cwd = folders.first { $0.id == currentFolder }?.point ?? "/workspace"
        scanGeneration += 1
        let generation = scanGeneration
        let index = sessionIndex
        let names = sessionNames
        let all = browseAllFolders
        sessionQueue.async {
            let found = index.sessions(in:dir,cwd:all ? nil : cwd).map { SavedSession(id:$0.id,name:names[$0.id] ?? $0.name,date:$0.date,cwd:$0.cwd) }
            DispatchQueue.main.async {
                if self.scanGeneration == generation {
                    let previous = Dictionary(self.sessions.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a })
                    let changed = found.filter { row in previous[row.id]?.name != row.name || previous[row.id]?.date != row.date }
                    var rows = found
                    // Pi writes a new chat's file after its first reply; keep the open chat listed until then.
                    if let path = self.sessionPath, let open = previous[path], !rows.contains(where:{ $0.id == path }),
                       self.sessionFile(path) == nil, !self.pending.isEmpty || !self.lines.isEmpty { rows.insert(open,at:0) }
                    self.sessions = rows; self.listingSessions = false
                    if !changed.isEmpty { self.sessionQueue.async { ChatSpotlight.update(changed) } }
                }
            }
        }
    }
    func togglePin(_ id:String) {
        if !pinnedSessions.insert(id).inserted { pinnedSessions.remove(id) }
        UserDefaults.standard.set(pinnedSessions.sorted(),forKey:"pinnedSessions")
    }
    func openSession(_ session:SavedSession) {
        guard ready, !busy, !creatingSession else { return }
        guard session.id != (openingSession?.id ?? sessionPath) else { return }
        useSessionModel = true
        openingSession = session
        if switchRequest == nil { requestSwitch(session) }
    }
    private func requestSwitch(_ session:SavedSession) {
        let id = UUID().uuidString
        history.invalidate()
        switchingTo = session.id; switchRequest = id; transcriptRequest = nil
        rpc.send(["type":"switch_session","id":id,"sessionPath":session.id])
    }
    private func endSessionSwitch() {
        openingSession = nil; switchRequest = nil; transcriptRequest = nil; switchingTo = nil
    }
    func newSession() {
        guard canStartSession else { return }
        if deleteAfterSwitch == nil && lines.isEmpty && pending.isEmpty && history.error == nil { return }
        let id = UUID().uuidString
        history.invalidate()
        createRequest = id
        creatingSession = true
        rpc.send(["type":"new_session","id":id])
    }
    private func endSessionCreation() {
        resetBranch()
        createRequest = nil
        createdStateRequest = nil
        createdHistoryRequest = nil
        creatingSession = false
    }
    // Before the first message Pi may assign a temporary path, while the folder's
    // empty slot keeps the unsent draft alive. A populated chat owns its draft alone.
    private func claimSessionDraft() {
        let blank = DraftLocation(folder:currentFolder,path:nil)
        if composerIDs[blank] == composerID { composerIDs.removeValue(forKey:blank) }
    }
    private func selectComposer(for path:String?,continuing:Bool = true) {
        if sessionPath != nil && sessionPath != path && lines.isEmpty && pending.isEmpty && drafts[composerID] != SavedDraft() {
            composerIDs[DraftLocation(folder:currentFolder,path:nil)] = composerID
        }
        guard sessionPath != path else { return }
        let location = DraftLocation(folder:currentFolder,path:path)
        // The first state reply assigns a path to the already-visible local draft.
        composerID = composerIDs[location] ?? (sessionPath == nil && continuing ? composerID : UUID())
        composerIDs[location] = composerID
        sessionPath = path
        refreshChanges()
        if let path { UserDefaults.standard.set(path,forKey:"lastSession." + (currentFolder?.uuidString ?? "workspace")) }
    }
    private func receive(_ item: [String:Any],history linesFromRPC:[Line]?) {
        let type = item["type"] as? String
        let data = item["data"] as? [String:Any] ?? [:]
        switch type {
        case "response":
            if let command = item["command"] as? String, command == "fork" || command == "clone" {
                guard let id = item["id"] as? String, id == branchRequest, createdStateRequest == nil, createdHistoryRequest == nil else { return }
                guard item["success"] as? Bool == true, data["cancelled"] as? Bool != true else {
                    endSessionCreation()
                    if item["success"] as? Bool != true { reportRPC(command,detail:item["error"] as? String) }
                    send("get_entries")
                    return
                }
                useSessionModel = true
                sessionStats = [:]
                let stateID = UUID().uuidString
                createdStateRequest = stateID
                rpc.send(["type":"get_state","id":stateID])
                refreshSessions()
                return
            }
            if item["command"] as? String == "new_session" {
                guard let id = item["id"] as? String, id == createRequest else { return }
                guard item["success"] as? Bool == true, data["cancelled"] as? Bool != true else {
                    deleteAfterSwitch = nil
                    endSessionCreation()
                    // A veto leaves the session untouched. Replaying only saved entries
                    // here drops local command notices and makes the next New Chat a no-op.
                    if item["success"] as? Bool != true {
                        problem = item["error"] as? String ?? "Pi could not create the chat."
                        send("get_entries")
                    }
                    return
                }
                useSessionModel = false
                createRequest = nil
                claimSessionDraft()
                sessionPath = nil
                if let removed = deleteAfterSwitch { deleteAfterSwitch = nil; removeClosedSession(removed) }
                composerID = composerIDs.removeValue(forKey:DraftLocation(folder:currentFolder,path:nil)) ?? UUID()
                transcriptIdentity = UUID()
                stream.reset(); lines = []; pending = []; sessionStats = [:]
                // Pi starts each chat at its launch default; apply the level last chosen in the picker. Sent before
                // get_state, so the state reply already shows it.
                if let defaultEffort { send("set_thinking_level",["level":defaultEffort]) }
                let stateID = UUID().uuidString
                createdStateRequest = stateID
                rpc.send(["type":"get_state","id":stateID])
                return
            }
            if item["command"] as? String == "get_state", creatingSession {
                guard let id = item["id"] as? String, id == createdStateRequest else { return }
                if item["success"] as? Bool != true {
                    endSessionCreation()
                    reportRPC("get_state",detail:item["error"] as? String)
                    send("get_state")
                    send("get_entries")
                    return
                }
                createdStateRequest = nil
                let historyID = UUID().uuidString
                createdHistoryRequest = historyID
                history.expect(historyID)
                rpc.send(["type":"get_entries","id":historyID])
            }
            if item["command"] as? String == "get_entries", creatingSession {
                guard let id = item["id"] as? String, id == createdHistoryRequest else { return }
                if branchRequest == nil { endSessionCreation() }
            }
            if item["command"] as? String == "switch_session" {
                guard let target = openingSession, let id = item["id"] as? String, id == switchRequest else { return }
                if switchingTo != target.id { requestSwitch(target); return }
                if item["success"] as? Bool != true || data["cancelled"] as? Bool == true {
                    endSessionSwitch()
                    problem = item["error"] as? String ?? "Pi canceled the chat switch."
                    send("get_state"); send("get_entries"); return
                }
                let messagesID = UUID().uuidString
                transcriptRequest = messagesID
                history.expect(messagesID)
                rpc.send(["type":"get_entries","id":messagesID])
                return
            }
            if item["command"] as? String == "get_entries", let target = openingSession {
                guard let id = item["id"] as? String, id == transcriptRequest else { return }
                if target.id != switchingTo { requestSwitch(target); return }
                selectComposer(for:target.id,continuing:false)
                transcriptIdentity = UUID()
                lines = []; stream.reset(); pending = []; sessionStats = [:]
                endSessionSwitch()
                // The saved chat may use another model, with other thinking levels and another context size.
                send("get_state"); send("get_available_thinking_levels"); send("get_session_stats")
            }
            if item["command"] as? String == "get_entries" {
                let valid = item["success"] as? Bool == true && linesFromRPC != nil
                let error = valid ? nil : (item["error"] as? String ?? "Pi did not return the chat history.")
                let finishingBranch = branchRequest != nil && createdHistoryRequest != nil
                defer { if finishingBranch { endSessionCreation() } }
                guard history.receive(id:item["id"] as? String,error:error) else { return }
                if valid, let linesFromRPC {
                    lines = linesFromRPC; userEntryIDs = [:]
                    if !lines.isEmpty { claimSessionDraft() }
                    if finishingBranch {
                        creatingSession = false
                        transcriptIdentity = UUID()
                        completeFork()
                    }
                }
                return
            }
            if item["success"] as? Bool == false {
                if item["command"] as? String == "get_available_models" {
                    modelCatalogDetail = item["error"] as? String
                    modelCatalogError = rpcFailure(modelCatalogDetail,fallback:String(localized:"PocketPi couldn’t load the models. Check your provider connection and try again."))
                    return
                }
                if item["command"] as? String == "set_model" {
                    guard let id = item["id"] as? String, modelRequest == id else { return }
                    let refused = requestedModel
                    modelRequest = nil
                    requestedModel = nil
                    model = reportedModel
                    if let reportedModel { modelName = reportedModel.name }
                    // The saved preference is kept. A model PocketPi chose automatically and Pi refused
                    // isn't requested again until Pi restarts.
                    if modelRequestKind != .chosen, let refused { rejectedModels.insert(refused.id) }
                    if modelRequestKind == .preferred, let refused { unavailableModel = refused.name }
                    // The picker has already closed, so say so in the chat rather than inside it.
                    noticeText = rpcFailure(item["error"] as? String,fallback:String(localized:"Pi couldn’t switch models. Choose an available model and try again."))
                    noticeIsError = true
                    return
                }
                if item["command"] as? String == "set_thinking_level", let request = effortRequest, request.id == item["id"] as? String {
                    effort = request.previous; effortRequest = nil
                    modelCatalogDetail = item["error"] as? String
                    modelCatalogError = rpcFailure(modelCatalogDetail,fallback:String(localized:"This model couldn’t change its thinking effort. Choose a supported level."))
                    return
                }
                // Applying the default level to a new chat; the chat keeps Pi's level instead.
                if item["command"] as? String == "set_thinking_level" { return }
                if ["abort","clear_queue"].contains(item["command"] as? String ?? "") { stopping = false }
                if item["command"] as? String == "prompt" {
                    if !agentRunning { send("get_state") }
                    if let index = pending.firstIndex(where:{ $0.id == item["id"] as? String }) {
                        let detail = item["error"] as? String
                        pending[index].error = rpcFailure(detail,fallback:String(localized:"Pi couldn’t send this message. Edit it or try again."))
                        pending[index].detail = detail
                    }
                } else { reportRPC(item["command"] as? String,detail:item["error"] as? String) }
                return
            }
            switch item["command"] as? String {
            case "get_state":
                let previousPath = sessionPath
                #if DEBUG && targetEnvironment(simulator)
                if !ready { FileHandle.standardError.write(Data("PocketPi received Pi RPC state\n".utf8)) }
                #endif
                let wasReady = ready
                ready = true
                phase = .ready
                canConfigure = true
                retriedRuntime = false
                if !wasReady { refreshProviders(); if pendingProviderReload { applyProviderChanges(); return } }
                if effortRequest == nil { effort = data["thinkingLevel"] as? String ?? "off" }
                let previousModel = reportedModel?.id
                reportedModel = (data["model"] as? [String:Any]).flatMap(ModelChoice.init)
                // Thinking levels depend on the model; a saved chat can bring its own. Pi's startup requests cover a restart.
                if wasReady, let current = reportedModel?.id, current != previousModel { send("get_available_thinking_levels") }
                matchModel()
                agentRunning = data["isStreaming"] as? Bool ?? false
                if !agentRunning, data["pendingMessageCount"] as? Int == 0 {
                    pending.removeAll { $0.accepted && $0.error == nil }
                }
                busy = agentRunning || pending.contains { $0.error == nil }
                if !busy { stopping = false }
                if openingSession == nil {
                    let empty = (data["messageCount"] as? Int) == 0
                    selectComposer(for:data["sessionFile"] as? String,continuing:!resumingEmptyDraft || empty)
                    if empty && lines.isEmpty { composerIDs[DraftLocation(folder:currentFolder,path:nil)] = composerID }
                    else if !lines.isEmpty || (data["messageCount"] as? Int ?? 0) > 0 { claimSessionDraft() }
                    resumingEmptyDraft = false
                }
                // The context ring belongs to the open chat: clear it when the chat changes, then ask for the new one's.
                if previousPath != sessionPath { sessionStats = [:] }
                if previousPath != sessionPath || !wasReady { refreshSessions(); send("get_session_stats") }
            case "get_available_models":
                modelCatalogError = nil; modelCatalogDetail = nil
                models = (data["models"] as? [[String:Any]] ?? []).compactMap(ModelChoice.init)
                catalogLoaded = true
                if let list = data["models"] as? [[String:Any]], let json = try? JSONSerialization.data(withJSONObject:list) {
                    let file = Self.catalogCache
                    DispatchQueue.global(qos:.utility).async { try? json.write(to:file,options:.atomic) }
                }
                updateModelMenus()
                matchModel()
            case "set_model":
                guard let id = item["id"] as? String, modelRequest == id else { return }
                modelRequest = nil
                reportedModel = ModelChoice(data) ?? requestedModel
                requestedModel = nil
                if let reportedModel {
                    // A stand-in for an unavailable saved model is used, not saved.
                    if modelRequestKind == .fallback { model = reportedModel; modelName = reportedModel.name }
                    else { rememberModel(reportedModel) }
                }
                send("get_available_thinking_levels")
                send("get_state")
            case "get_available_thinking_levels": effortLevels = data["levels"] as? [String] ?? []
            case "set_thinking_level":
                if let request = effortRequest, item["id"] as? String == request.id {
                    effortRequest = nil
                    // The level chosen in the picker is also where new chats start.
                    saveDefaultEffort(request.level)
                    send("get_state")
                }
            case "get_session_stats": sessionStats = data
            case "get_commands":
                commandsLoaded = true
                let listed = (data["commands"] as? [[String:Any]] ?? []).compactMap(PiCommand.init)
                // Settings → Chat → Show Skill Commands. Pi's RPC mode lists skills whatever the setting says.
                let skills = showsSkillCommands
                commands = skills ? listed : listed.filter { $0.source != "skill" }
            case "set_session_name": refreshSessions()
            case "bash": send("get_entries")
            case "clear_queue":
                var removed = (data["steering"] as? [String] ?? []) + (data["followUp"] as? [String] ?? [])
                let drained = pending.filter { prompt in
                    guard prompt.error == nil, let i = removed.firstIndex(of: prompt.queuedText ?? prompt.text) else { return false }
                    removed.remove(at: i)
                    return true
                }
                let ids = Set(drained.map(\.id))
                pending.removeAll { ids.contains($0.id) }
                var recovered = drafts[composerID]
                recovered.text = (drained.map { $0.draft.text } + removed + [recovered.text]).filter { !$0.isEmpty }.joined(separator: "\n")
                recovered.attachments = drained.flatMap { $0.draft.attachments } + recovered.attachments
                drafts[composerID] = recovered
            case "prompt":
                if let disposition = data["disposition"] as? String, disposition == "started" || disposition == "queued",
                   let index = pending.firstIndex(where:{ $0.id == item["id"] as? String }) {
                    pending[index].accepted = true
                    if disposition == "started" { pending[index].queue = nil }
                }
                if data["disposition"] as? String == "handled" {
                    if let command = pending.first(where:{ $0.id == item["id"] as? String }) {
                        lines.append(Line(id:lines.count,kind:.notice,text:command.text,heading:"Command"))
                    }
                    pending.removeAll { $0.id == item["id"] as? String }; send("get_available_models"); send("get_state") }
            default: break
            }
        case "agent_start": agentRunning = true; busy = true
        case "agent_settled":
            cancelDialogs()
            refreshSessions(); refreshChanges()
            pending.removeAll { $0.accepted && $0.error == nil && $0.queue == nil }
            agentRunning = false; stopping = false; busy = pending.contains { $0.error == nil }; stream.reset(); liveThinking = ""; turnStatus = nil
            applyClosedSettings()
            // A model can finish downloading while a remote turn is still running.
            if pendingLocalReload { applyProviderChanges() }
            if ready { send("get_state"); send("get_session_stats") }
        case "queue_update":
            var steering = item["steering"] as? [String] ?? [], follow = item["followUp"] as? [String] ?? []
            // Pi may expand templates, skills or image hints before queuing.
            // First reserve exact matches, then associate transformed entries by queue order.
            var unmatched:[Int] = []
            for i in pending.indices where pending[i].error == nil {
                let text = pending[i].queuedText ?? pending[i].text
                if let n = steering.firstIndex(of:text) { steering.remove(at:n); pending[i].queue = "steer" }
                else if let n = follow.firstIndex(of:text) { follow.remove(at:n); pending[i].queue = "followUp" }
                else { unmatched.append(i) }
            }
            for i in unmatched {
                if pending[i].queue == "steer", !steering.isEmpty { pending[i].queuedText = steering.removeFirst() }
                else if pending[i].queue == "followUp", !follow.isEmpty { pending[i].queuedText = follow.removeFirst() }
                else if pending[i].accepted { pending[i].queue = nil }
            }
        case "tool_execution_start","tool_execution_update","tool_execution_end":
            if type != "tool_execution_update", let id = item["toolCallId"] as? String {
                background.tool(item["toolName"] as? String ?? "tool",id:id,args:item["args"] as? [String:Any] ?? [:],ended:type == "tool_execution_end",failed:item["isError"] as? Bool ?? false)
            }
            if type == "tool_execution_start", let id = item["toolCallId"] as? String,let name = item["toolName"] as? String,
               !lines.suffix(4).contains(where:{ $0.steps.contains { $0.id == id } }) {
                Line.appendStep(ToolCall(id:id,name:name,arguments:item["args"] as? [String:Any] ?? [:]),to:&lines)
            }
            if let id = item["toolCallId"] as? String, let group = lines.lastIndex(where:{ $0.steps.contains(where:{ $0.id == id }) }),
               let step = lines[group].steps.firstIndex(where:{ $0.id == id }) {
                let result = item["partialResult"] as? [String:Any] ?? item["result"] as? [String:Any]
                let message = result.map(Line.text(of:))
                lines[group].steps[step].progress = message.map { String($0.suffix(500)) }
                if type == "tool_execution_end" { lines[group].steps[step].failed = item["isError"] as? Bool ?? false }
            }
        case "compaction_start": turnStatus = "Summarizing earlier messages…"; background.phase("Summarizing the chat",symbol:"text.badge.minus")
        case "compaction_end":
            turnStatus = nil
            send("get_entries")
            // The summary changes how much of the context window is in use, and it costs money too.
            send("get_session_stats")
            recountSpending()
        case "auto_retry_start","summarization_retry_scheduled":
            if lines.last?.kind == .failure { lines.removeLast() }
            let attempt = item["attempt"] as? Int ?? 1, max = item["maxAttempts"] as? Int ?? 1
            background.phase("Retrying the connection",symbol:"arrow.clockwise",detail:"Attempt \(attempt) of \(max)")
            turnStatus = "Retrying, attempt \(attempt) of \(max)…"
        case "auto_retry_end": turnStatus = nil
        case "message_update":
            if let event = item["assistantMessageEvent"] as? [String:Any] {
                if event["type"] as? String == "thinking_start" { background.phase("Thinking",symbol:"sparkles") }
                if event["type"] as? String == "text_delta" { background.phase("Writing the reply",symbol:"text.cursor"); stream.append(event["delta"] as? String ?? "",index:event["contentIndex"] as? Int) }
                if event["type"] as? String == "thinking_delta" { liveThinking += event["delta"] as? String ?? "" }
            }
        case "entry_appended":
            if let entry = item["entry"] as? [String:Any], let id = entry["id"] as? String,
               let message = entry["message"] as? [String:Any], message["role"] as? String == "user" {
                let caption = Line.userText(message)
                if let i = lines.lastIndex(where:{ $0.kind == .user && $0.entryID == nil && $0.wireText == caption }) { lines[i].entryID = id }
                else { userEntryIDs[caption,default:[]].append(id) }
            }
        case "message_end":
            stream.reset()
            if let m = item["message"] as? [String:Any] {
                if m["role"] as? String == "assistant",
                   let cost = (((m["usage"] as? [String:Any])?["cost"] as? [String:Any])?["total"] as? NSNumber)?.doubleValue {
                    checkSpending(cost)
                }
                let user = m["role"] as? String == "user"
                let caption = user ? Line.userText(m) : ""
                var deliveryID:String?
                if user {
                    let count = (m["content"] as? [[String:Any]] ?? []).filter { $0["type"] as? String == "image" }.count
                    let exact = pending.firstIndex { $0.error == nil && ($0.text == caption || $0.queuedText == caption) && $0.photos.count == count }
                    let started = pending.firstIndex { $0.accepted && $0.error == nil && $0.queue == nil }
                    if let index = exact ?? started { deliveryID = pending.remove(at:index).id }
                }
                if user { claimSessionDraft() }
                Line.add(m,to:&lines)
                if let deliveryID,let i = lines.indices.last { lines[i].deliveryID = deliveryID }
                if user, var ids = userEntryIDs[caption], !ids.isEmpty, let i = lines.indices.last { lines[i].entryID = ids.removeFirst(); userEntryIDs[caption] = ids }
                liveThinking = ""
            }
        case "session_info_changed": refreshSessions()
        case "extension_error":
            // Pi keeps running after an extension throws; a dismissible notice, not a blocking sheet every turn.
            let detail = item["error"] as? String
            if let detail { Logger(subsystem:"com.j0shua.PocketPi",category:"Pi").error("Extension failed: \(detail,privacy:.private)") }
            let name = ((item["extensionPath"] as? String).map { ($0 as NSString).lastPathComponent }).flatMap { $0.isEmpty ? nil : $0 }
            noticeText = name.map { String(localized:"\($0) ran into a problem. Pi is still working.") } ?? String(localized:"An extension ran into a problem. Pi is still working.")
            noticeIsError = true
        case "extension_ui_request":
            guard let id = item["id"] as? String, let method = item["method"] as? String else { return }
            if ["select","input","confirm","editor"].contains(method) {
                background.phase("Waiting for your response",symbol:"hand.raised")
                background.notify("Pi is waiting for your response.")
                let message = item["message"] as? String ?? ""
                let approval = method == "confirm" ? ApprovalDetail.parse(message) : nil
                enqueue(Dialog(id:id, method:method, title:item["title"] as? String ?? item["extensionName"] as? String ?? String(localized:"Extension request"),
                                message:approval?.target ?? message, options:item["options"] as? [String] ?? [],
                                prefill:item["prefill"] as? String ?? "", placeholder:item["placeholder"] as? String ?? "",
                                isFileApproval:approval != nil,approval:approval),timeout:item["timeout"] as? Double)
            } else if method == "notify" {
                noticeText = item["message"] as? String
                noticeIsError = item["notifyType"] as? String == "error"
                if let noticeText { UIAccessibility.post(notification:.announcement,argument:noticeText) }
            } else if method == "setTitle" { refreshSessions()
            } else if method == "setStatus", let key = item["statusKey"] as? String {
                extensionStatus[key] = item["statusText"] as? String
            } else if method == "setWidget", let key = item["widgetKey"] as? String {
                extensionWidgets[key] = item["widgetLines"] as? [String]
            } else if method == "set_editor_text", let text = item["text"] as? String {
                if drafts[composerID].text.isEmpty { drafts[composerID].text = text }
                else { drafts[composerID].text += "\n" + text }
            }
        default: break
        }
    }
    func reply(_ dialog: Dialog, _ values: [String:Any]) {
        guard self.dialog?.id == dialog.id else { return }
        var answer = values
        answer["type"] = "extension_ui_response"; answer["id"] = dialog.id
        rpc.send(answer)
        self.dialog = queuedDialogs.isEmpty ? nil : queuedDialogs.removeFirst()
    }
}
