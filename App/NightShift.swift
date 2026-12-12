import SwiftUI
import BackgroundTasks
import UserNotifications

/// A task queued for Night Shift, and what happened when it ran.
struct NightTask: Codable, Identifiable, Equatable {
    enum State: String, Codable { case queued, running, done, failed, stopped }
    var id = UUID()
    var prompt: String
    var folder: UUID?
    var folderName: String
    var created = Date()
    var state = State.queued
    var started: Date?
    var finished: Date?
    var session: String?
    var branch: String?
    var baseBranch: String?
    var filesChanged = 0
    var summary = ""
    var problem: String?
    enum Repeat: String, Codable, CaseIterable { case nightly, weekly }
    /// A repeating task queues a fresh copy for the next night (or week) each time it runs.
    var repeats: Repeat?
    /// A repeating task's next copy waits until this time.
    var notBefore: Date?
    var isDue: Bool { (notBefore ?? .distantPast) <= Date() }
    var title: String { String(prompt.split(whereSeparator:\.isNewline).first ?? "").trimmingCharacters(in:.whitespaces) }
}

/// Night Shift: tasks queued during the day run one after another while the phone charges at night, each in a
/// new chat and, in a Git repository, on its own branch, so the morning starts with reviewable results.
/// It needs PocketPi to be running (in the foreground, or in the background on a build that may stay running).
@MainActor @Observable final class NightShift {
    static let shared = NightShift()
    static let taskID = "com.j0shua.PocketPi.nightshift"
    private(set) var tasks: [NightTask] = []
    private var runner:Task<Void,Never>?
    private var ownedSubmission:String?
    private var ownedComposer:UUID?
    private(set) var current: UUID?
    private(set) var status: String?
    var enabled: Bool { didSet { UserDefaults.standard.set(enabled,forKey:"nightShiftEnabled"); schedule() } }
    /// Hours (0–23) the night window starts and ends.
    var startHour: Int { didSet { UserDefaults.standard.set(startHour,forKey:"nightShiftStart"); schedule() } }
    var endHour: Int { didSet { UserDefaults.standard.set(endHour,forKey:"nightShiftEnd"); schedule() } }
    @ObservationIgnored private weak var book: Notebook?
    @ObservationIgnored private var loop: Task<Void,Never>?
    @ObservationIgnored private var runNow = false
    @ObservationIgnored private var backgroundTask: BGTask?
    @ObservationIgnored private var registered = false
    private static var file: URL { Workspace().support.appendingPathComponent("NightShift.json") }

    private init() {
        enabled = UserDefaults.standard.bool(forKey:"nightShiftEnabled")
        startHour = UserDefaults.standard.object(forKey:"nightShiftStart") as? Int ?? 23
        endHour = UserDefaults.standard.object(forKey:"nightShiftEnd") as? Int ?? 6
        tasks = (try? JSONDecoder().decode([NightTask].self,from:Data(contentsOf:Self.file))) ?? []
        // A task that was running when PocketPi stopped didn't finish.
        for index in tasks.indices where tasks[index].state == .running {
            tasks[index].state = .stopped; tasks[index].problem = String(localized:"PocketPi stopped before this task finished.")
        }
    }

    var queued: [NightTask] { tasks.filter { $0.state == .queued } }
    /// Queued tasks that may run now; a repeating task's next copy waits for its night.
    var due: [NightTask] { queued.filter(\.isDue) }
    var reports: [NightTask] { tasks.filter { $0.state != .queued }.sorted { ($0.finished ?? $0.created) > ($1.finished ?? $1.created) } }

    // MARK: Queue

    func add(_ prompt:String,folder:UUID?,folderName:String,repeats:NightTask.Repeat? = nil) {
        let text = prompt.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var task = NightTask(prompt:text,folder:folder,folderName:folderName)
        task.repeats = repeats
        tasks.append(task)
        save(); schedule()
    }
    /// After a repeating task runs, its next copy waits at least half a day (or most of a week), so it runs
    /// once per night window.
    private func scheduleRepeat(_ id:UUID) {
        guard let task = tasks.first(where:{ $0.id == id }), let repeats = task.repeats else { return }
        var next = NightTask(prompt:task.prompt,folder:task.folder,folderName:task.folderName)
        next.repeats = repeats
        next.notBefore = Date().addingTimeInterval(repeats == .weekly ? 6.5 * 86400 : 12 * 3600)
        tasks.append(next)
        save(); schedule()
    }
    func remove(_ id:UUID) {
        guard id != current else { return }
        tasks.removeAll { $0.id == id }; save()
    }
    func moveQueued(from source:IndexSet,to destination:Int) {
        var queue = queued
        queue.move(fromOffsets:source,toOffset:destination)
        tasks = queue + tasks.filter { $0.state != .queued }
        save()
    }
    func requeue(_ id:UUID) {
        guard let index = tasks.firstIndex(where:{ $0.id == id }) else { return }
        guard id != current else { return }
        tasks[index].session = nil; tasks[index].branch = nil; tasks[index].baseBranch = nil
        tasks[index].summary = ""; tasks[index].filesChanged = 0
        tasks[index].state = .queued; tasks[index].problem = nil; tasks[index].started = nil; tasks[index].finished = nil
        // Trying a repeating task again is a one-off; its next copy is already queued.
        tasks[index].repeats = nil; tasks[index].notBefore = nil
        save(); schedule()
    }
    func clearReports() { tasks.removeAll { $0.state != .queued && $0.id != current }; save() }
    private func save() {
        guard let data = try? JSONEncoder().encode(tasks) else { return }
        try? FileManager.default.createDirectory(at:Self.file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try? data.write(to:Self.file,options:.atomic)
    }

    // MARK: When to run

    /// Starts the queue now, whatever the time or battery.
    func startNow() { runNow = true; tick() }

    private var charging: Bool {
        UIDevice.current.isBatteryMonitoringEnabled = true
        return [.charging,.full].contains(UIDevice.current.batteryState)
    }
    private var inWindow: Bool {
        let hour = Calendar.current.component(.hour,from:Date())
        return startHour <= endHour ? (hour >= startHour && hour < endHour) : (hour >= startHour || hour < endHour)
    }

    func attach(_ book:Notebook) {
        self.book = book
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for:.seconds(60))
            }
        }
    }

    private func tick() {
        guard current == nil, runner == nil else { return }
        guard let book, !due.isEmpty else {
            if due.isEmpty { runNow = false; finishBackground(success:true) }
            return
        }
        // A background wake only runs tasks inside the night window. Outside it (iOS can wake PocketPi late, or the
        // window ended), hand the time back; finishing reschedules for the next window.
        if backgroundTask != nil && !runNow && !inWindow { finishBackground(success:true); return }
        let time = runNow || (enabled && charging && inWindow) || (backgroundTask != nil && inWindow)
        guard time, book.workspaceReady, book.ready, book.canStartSession, book.dialog == nil else { return }
        guard let next = due.first else { return }
        runner = Task {
            await run(next.id)
            runner = nil
            if !Task.isCancelled { tick() }
        }
    }

    // MARK: Running a task

    private func update(_ id:UUID,_ change:(inout NightTask) -> Void) {
        guard let index = tasks.firstIndex(where:{ $0.id == id }) else { return }
        change(&tasks[index]); save()
    }

    /// Adds a problem to a task, after any it already has (such as a timeout).
    private func addProblem(_ id:UUID,_ text:String) {
        update(id) { item in
            if let earlier = item.problem, !earlier.isEmpty { item.problem = earlier + "\n" + text } else { item.problem = text }
        }
    }

    /// Git for Night Shift's own commits: never prompts, and commits as Pi (author and committer), so it works
    /// even when no Git identity is set.
    private static let gitEnvironment:[String:String] = [
        "GIT_TERMINAL_PROMPT":"0","GIT_PAGER":"cat","GIT_EDITOR":"true",
        "GIT_AUTHOR_NAME":"Pi","GIT_AUTHOR_EMAIL":"pi@localhost",
        "GIT_COMMITTER_NAME":"Pi","GIT_COMMITTER_EMAIL":"pi@localhost"
    ]
    /// Runs a git command in the task's folder. Returns nil when it worked, or the end of its output when it didn't.
    private func git(_ command:String,in folder:UUID?) async -> String? {
        guard let book else { return String(localized:"PocketPi isn’t ready.") }
        do {
            let result = try await book.rpc.run(command,in:folder,environment:Self.gitEnvironment,timeout:120)
            if result.succeeded { return nil }
            return String(result.output.trimmingCharacters(in:.whitespacesAndNewlines).suffix(600))
        } catch {
            return error.localizedDescription
        }
    }
    private func wait(timeout:TimeInterval,until condition:@escaping () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            do { try await Task.sleep(for:.seconds(2)) } catch { return false }
        }
        return condition()
    }

    private func run(_ id:UUID) async {
        guard !Task.isCancelled, let book, current == nil, book.canStartSession, book.dialog == nil,
              let task = due.first(where:{ $0.id == id }) else { return }
        current = id
        defer { current = nil; status = nil; ownedSubmission = nil; ownedComposer = nil }
        defer { scheduleRepeat(id) }
        update(id) { $0.state = .running; $0.started = Date(); $0.problem = nil }
        func fail(_ message:String) { update(id) { $0.state = .failed; $0.finished = Date(); $0.problem = message } }

        // The task's folder becomes the working folder; Pi restarts there.
        if book.currentFolder != task.folder {
            status = String(localized:"Opening \(task.folderName)…")
            book.rpc.editFolders { try $0.select(task.folder) }
            guard await wait(timeout:240,until:{ book.currentFolder == task.folder && book.ready && book.canStartSession }) else {
                fail(String(localized:"\(task.folderName) couldn’t be opened. Reconnect it in Folders.")); return
            }
        }

        // In a clean Git repository the work goes on its own branch.
        let slug = String(task.title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(32)).trimmingCharacters(in:CharacterSet(charactersIn:"-"))
        let stamp = Date().formatted(.iso8601.year().month().day())
        let branch = "night/" + stamp + "-" + (slug.isEmpty ? "task" : slug) + "-" + String(id.uuidString.prefix(4)).lowercased()
        var base: String?
        let origin = book.composerID
        func available() -> Bool {
            !Task.isCancelled && book.currentFolder == task.folder && book.canStartSession && book.dialog == nil
        }
        let changed = String(localized:"The active folder or chat changed, or the task was interrupted. Review any work before retrying.")
        guard available() else { fail(changed); return }
        let probe = "git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 3; h=$(git branch --show-current) || exit 2; changes=$(git status --porcelain) || exit 2; test -z \"$changes\" && test -n \"$h\" || exit 2; echo \"$h\""
        guard let check = try? await book.rpc.run(probe,in:task.folder,environment:Self.gitEnvironment,timeout:30),
              available(), origin == book.composerID else { fail(changed); return }
        if check.status != 3 {
            guard check.succeeded, let head = check.output.split(whereSeparator:\.isNewline).last.map(String.init) else {
                fail(String(localized:"Commit pending changes and select a branch before starting Night Shift."))
                return
            }
            let create = "test \"$(git branch --show-current)\" = " + Shell.quote(head)
                + " && changes=$(git status --porcelain) && test -z \"$changes\" && git switch -c " + Shell.quote(branch)
            if let error = await git(create,in:task.folder) {
                fail(String(localized:"Couldn’t create a separate branch for this task.") + "\n" + error)
                return
            }
            base = head
            update(id) { $0.branch = branch; $0.baseBranch = head }
        }
        guard available(), book.composerID == origin else { fail(changed); return }

        // A new chat, the prompt, and Pi works until it settles.
        status = String(localized:"Starting a new chat…")
        let needsChat = !book.currentChatIsEmpty
        if needsChat { book.newSession() }
        guard await wait(timeout:120,until:{ !book.changingSession && !book.selectingModel }),
              available(), book.currentChatIsEmpty, !needsChat || origin != book.composerID else {
            fail(String(localized:"A new chat couldn’t be started."))
            return
        }
        status = String(localized:"Pi is working on “\(task.title)”")
        let prompt = task.prompt + "\n\n(This is a Night Shift task: the person is away, so work it through without asking questions, run the tests if there are any, and finish with a short summary of what you changed and anything they should check.)"
        guard book.submit(prompt) else {
            fail(String(localized:"Pi couldn’t take the task."))
            return
        }
        let composer = book.composerID
        let submission = book.submissionID
        ownedComposer = composer
        ownedSubmission = submission
        func ownsTurn() -> Bool {
            book.composerID == composer && book.currentFolder == task.folder && book.submissionID == submission
        }
        let settled = await wait(timeout:5400,until:{ !ownsTurn() || !book.busy || book.dialog != nil })
        guard ownsTurn(), !Task.isCancelled else { fail(changed); return }
        if book.dialog != nil || !settled {
            book.stop()
            fail(settled ? String(localized:"Pi stopped to ask for approval. Review permissions before retrying.")
                         : String(localized:"The task ran for more than 90 minutes, so Night Shift stopped it."))
            return
        }
        guard available(), !book.interrupted, book.runtimeFailure == nil, book.pending.isEmpty,
              book.lines.last(where:{ $0.kind == .assistant || $0.kind == .failure })?.kind == .assistant else {
            fail(String(localized:"Pi didn’t finish successfully. Any work is left in place for review."))
            return
        }
        let session = book.sessionPath
        let reply = book.lines.last { $0.kind == .assistant }?.text ?? ""
        let changes = FileChangeSet.load(session:session).reduce(0) { $0 + $1.files.count }

        // Commit the branch and go back, so the next task starts from where the day ended. If the commit fails,
        // stay on the night branch so the work isn't carried onto the base branch, and say so on the task.
        if let base {
            status = String(localized:"Committing the work to \(branch)…")
            let message:String = Shell.quote("Night Shift: " + String(task.title.prefix(60)))
            let verify = "test \"$(git branch --show-current)\" = " + Shell.quote(branch) + " && "
            let commit:String = verify + "git add -A && (git diff --cached --quiet || git commit -q -m " + message + ")"
            let committed:String? = await git(commit,in:task.folder)
            if let committed {
                let problem:String = String(localized:"Pi’s work couldn’t be committed, so it’s left uncommitted on \(branch). Review it in Source Control.")
                addProblem(id,committed.isEmpty ? problem : problem + "\n" + committed)
            } else if !ownsTurn() || !available() {
                fail(changed)
            } else if let switched = await git(verify + "changes=$(git status --porcelain) && test -z \"$changes\" && git switch " + Shell.quote(base),in:task.folder) {
                let problem:String = String(localized:"Pi’s work was committed to \(branch), but PocketPi couldn’t switch back to \(base).")
                addProblem(id,switched.isEmpty ? problem : problem + "\n" + switched)
            }
        }
        update(id) { item in
            item.session = session
            item.filesChanged = changes
            item.summary = String(reply.prefix(1200))
            if item.state == .running { item.state = item.problem == nil ? .done : .failed; item.finished = Date() }
        }
        if due.isEmpty { await announce() }
    }

    private func announce() async {
        let finished = tasks.filter { $0.finished.map { Date().timeIntervalSince($0) < 86400 } == true }
        guard !finished.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized:"Night Shift finished")
        let done = finished.filter { $0.state == .done }.count
        content.body = done == finished.count
            ? String(localized:"\(done) tasks are ready to review.")
            : String(localized:"\(done) of \(finished.count) tasks finished. Open PocketPi to review them.")
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"night-shift",content:content,trigger:nil))
    }

    // MARK: Background

    /// Registered at launch: when iOS wakes PocketPi on power at night, the queue continues.
    func registerBackgroundTask() {
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier:Self.taskID,using:.main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, self.book != nil, !self.due.isEmpty else {
                    task.setTaskCompleted(success:false)
                    if let self, !self.due.isEmpty { Task { await self.remindToOpen() } }
                    else { self?.schedule() }
                    return
                }
                // Woken outside the From–Until hours (or with Night Shift turned off): wait for the next window.
                guard self.runNow || (self.enabled && self.inWindow) else {
                    task.setTaskCompleted(success:true)
                    self.schedule()
                    return
                }
                self.backgroundTask = task
                task.expirationHandler = { [weak self] in
                    Task { @MainActor in
                    guard let self, self.backgroundTask === task else { return }
                    self.runner?.cancel()
                    self.runNow = false
                    if let book = self.book, let owned = self.ownedSubmission, book.submissionID == owned,
                       book.composerID == self.ownedComposer { book.stop() }
                    self.finishBackground(success:false)
                    }
                }
                self.tick()
            }
        }
        schedule()
    }
    private func finishBackground(success:Bool) {
        guard let task = backgroundTask else { return }
        task.expirationHandler = nil
        backgroundTask = nil
        task.expirationHandler = nil
        task.setTaskCompleted(success:success)
        schedule()
    }
    /// Asks iOS to wake PocketPi while it's charging, from the start of the next night window.
    func schedule() {
        guard registered else { return }
        guard enabled, !queued.isEmpty else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:Self.taskID); return }
        let request = BGProcessingTaskRequest(identifier:Self.taskID)
        request.requiresExternalPower = true
        request.requiresNetworkConnectivity = true
        let calendar = Calendar.current
        let tonight = calendar.nextDate(after:Date(),matching:DateComponents(hour:startHour,minute:0),matchingPolicy:.nextTime) ?? Date()
        var begin = inWindow ? Date() : tonight
        // Only repeating tasks waiting for a later night: wake for the first night window after the next one is due.
        if due.isEmpty, let next = queued.compactMap(\.notBefore).min(), next > begin {
            begin = calendar.nextDate(after:next,matching:DateComponents(hour:startHour,minute:0),matchingPolicy:.nextTime) ?? next
        }
        request.earliestBeginDate = begin
        try? BGTaskScheduler.shared.submit(request)
    }
    private func remindToOpen() async {
        let content = UNMutableNotificationContent()
        content.title = String(localized:"Night Shift is waiting")
        content.body = String(localized:"Open PocketPi while it charges to run your queued tasks.")
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:"night-shift-waiting",content:content,trigger:nil))
    }
}

/// The Night Shift screen: the queue, when it runs, and the morning's reports.
struct NightShiftView: View {
    @Bindable var book: Notebook
    var openSourceControl: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var shift = NightShift.shared
    @State private var draft = ""
    @State private var repeats: NightTask.Repeat?
    @State private var confirmClear = false
    @FocusState private var writing: Bool
    private var folderName: String { book.folders.first { $0.id == book.currentFolder }?.name ?? String(localized:"PocketPi Files") }

    var body: some View {
        List {
            Section {
                TextField("What should Pi do tonight?",text:$draft,axis:.vertical).lineLimit(2...8).focused($writing)
                    .accessibilityIdentifier("night-task")
                Picker("Repeat",selection:$repeats) {
                    Text("Never").tag(NightTask.Repeat?.none)
                    Text("Every Night").tag(NightTask.Repeat?.some(.nightly))
                    Text("Every Week").tag(NightTask.Repeat?.some(.weekly))
                }
                Button("Add to Night Shift",systemImage:"moon.zzz") {
                    shift.add(draft,folder:book.currentFolder,folderName:folderName,repeats:repeats); draft = ""; repeats = nil; writing = false
                }.disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            } header: { Text("New Task") } footer: { Text("Runs in \(folderName), in a new chat. In a Git repository with no uncommitted changes, each task gets its own branch.") }

            if !shift.queued.isEmpty {
                Section("Queued") {
                    ForEach(shift.queued) { task in
                        VStack(alignment:.leading,spacing:2) {
                            Text(verbatim:task.title).lineLimit(2)
                            Text(verbatim:queuedDetail(task)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { shift.queued[$0].id }
                        for id in ids { shift.remove(id) }
                    }
                    .onMove { shift.moveQueued(from:$0,to:$1) }
                    Button("Start Now",systemImage:"play.fill") { shift.startNow() }
                        .disabled(shift.current != nil || !book.ready || shift.due.isEmpty)
                }
            }

            Section {
                Toggle("Run at Night While Charging",isOn:$shift.enabled)
                if shift.enabled {
                    Picker("From",selection:$shift.startHour) { ForEach(0..<24,id:\.self) { Text(hour($0)).tag($0) } }
                    Picker("Until",selection:$shift.endHour) { ForEach(0..<24,id:\.self) { Text(hour($0)).tag($0) } }
                }
            } footer: {
                if BackgroundActivity.supportsLocation {
                    Text("PocketPi has to be running: leave it open on the charger, or set Settings > Background Activity > Background Location to Always, Including Idle so it keeps running in the background. Pi works without asking, so Night Shift needs Full Access in Settings > Permissions.")
                } else {
                    Text("PocketPi has to be running, so leave it open on the charger. Pi works without asking, so Night Shift needs Full Access in Settings > Permissions.")
                }
            }
            .onChange(of:shift.enabled) { _,on in if on { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]) } } }

            if let running = shift.tasks.first(where:{ $0.id == shift.current }) {
                Section("Running") {
                    HStack(spacing:PocketSpacing.small) {
                        ProgressView()
                        VStack(alignment:.leading,spacing:2) {
                            Text(verbatim:running.title).lineLimit(2)
                            if let status = shift.status { Text(verbatim:status).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }

            if !shift.reports.filter({ $0.id != shift.current }).isEmpty {
                Section {
                    ForEach(shift.reports.filter { $0.id != shift.current }) { task in report(task) }
                } header: {
                    HStack { Text("Results"); Spacer(); Button("Clear") { confirmClear = true }.font(.footnote) }
                }
            }
        }
        .navigationTitle("Night Shift").navigationBarTitleDisplayMode(.inline)
        .toolbar { if !shift.queued.isEmpty { EditButton() } }
        .confirmationDialog("Clear all results?",isPresented:$confirmClear,titleVisibility:.visible) {
            Button("Clear Results",role:.destructive) { shift.clearReports() }
        } message: { Text("Their chats and branches are kept.") }
    }

    /// The folder, and for a repeating task how often it runs and when it next can.
    private func queuedDetail(_ task:NightTask) -> String {
        var parts = [task.folderName]
        switch task.repeats {
        case .nightly?: parts.append(String(localized:"Every night"))
        case .weekly?: parts.append(String(localized:"Every week"))
        case nil: break
        }
        if let next = task.notBefore, next > Date() {
            parts.append(String(localized:"Next after \(next.formatted(.dateTime.weekday(.abbreviated).hour().minute()))"))
        }
        return parts.joined(separator:" · ")
    }
    private func hour(_ value:Int) -> String {
        Calendar.current.date(bySettingHour:value,minute:0,second:0,of:Date())?.formatted(date:.omitted,time:.shortened) ?? "\(value):00"
    }

    private func report(_ task:NightTask) -> some View {
        VStack(alignment:.leading,spacing:PocketSpacing.small) {
            HStack(alignment:.firstTextBaseline) {
                StatusIcon(task.state == .done && task.problem == nil ? .success : .warning)
                Text(verbatim:task.title).font(.headline).lineLimit(2)
            }
            Text(verbatim:[task.folderName,task.finished?.formatted(date:.abbreviated,time:.shortened),
                           task.filesChanged > 0 ? String(localized:"\(task.filesChanged) file changes") : nil,
                           task.branch].compactMap { $0 }.joined(separator:" · "))
                .font(.caption).foregroundStyle(.secondary)
            if let problem = task.problem { IssueLabel(problem,warning:true).font(.footnote) }
            if !task.summary.isEmpty { Text(verbatim:task.summary).font(.footnote).lineLimit(6) }
            HStack {
                if let session = task.session, task.folder == book.currentFolder,
                   let row = book.sessions.first(where:{ $0.id == session }) {
                    Button("Open Chat") { book.openSession(row); dismiss() }.buttonStyle(.bordered)
                }
                if task.branch != nil, let openSourceControl { Button("Review Branch") { openSourceControl() }.buttonStyle(.bordered) }
                if task.state != .done { Button("Try Again") { shift.requeue(task.id) }.buttonStyle(.bordered) }
            }.font(.footnote)
        }
        .swipeActions { Button("Delete",systemImage:"trash") { shift.remove(task.id) }.tint(.red) }
    }
}
