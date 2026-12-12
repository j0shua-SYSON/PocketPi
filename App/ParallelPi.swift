import SwiftUI

/// Parallel Pi: the same task tried by two or three models at once, each in its own Git worktree and branch,
/// compared side by side. The chosen attempt is squash-merged into the working tree for review.
@MainActor @Observable final class ParallelRun {
    enum State: Equatable { case waiting, running, done, failed }
    struct ChangedFile: Hashable {
        let status: String
        let path: String
    }
    struct Attempt: Identifiable {
        let id: String
        let model: ModelChoice
        var state = State.waiting
        var output = ""
        var started: Date?
        var finished: Date?
        var files: [ChangedFile] = []
        var added = 0
        var removed = 0
        var problem: String?
        var revision: String?
        var branch: String { "attempt/" + id }
        var path: String { ".pocketpi/attempts/" + id }
    }
    let prompt: String
    let folder: UUID?
    private(set) var attempts: [Attempt]
    private(set) var base = ""
    private(set) var problem: String?
    private(set) var merged: String?
    private(set) var cleaning = false
    /// The attempts' worktrees (and, unless kept, their branches) have been removed.
    private(set) var cleaned = false
    /// Stop was pressed: nothing more starts or is committed.
    private(set) var stopped = false
    var running: Bool { problem == nil && !stopped && attempts.contains { $0.state == .running || $0.state == .waiting } }
    /// Worktrees and branches exist that closing has to deal with.
    var needsCleanUp: Bool { !base.isEmpty && !cleaned }
    private static let git = ["GIT_TERMINAL_PROMPT":"0","GIT_PAGER":"cat","GIT_AUTHOR_NAME":"Pi","GIT_AUTHOR_EMAIL":"pi@localhost",
                              "GIT_COMMITTER_NAME":"Pi","GIT_COMMITTER_EMAIL":"pi@localhost"]
    /// How every attempt's Pi starts: with PocketPi's extension, so the permission settings apply and file changes
    /// are recorded, and with its chats in their own folder (UsageLedger.parallelFolder), so Usage and the daily
    /// limit count them while the chat list doesn't show them. Attempts can't show approval cards, so anything
    /// that needs approval is blocked.
    private static let piArguments = "--print -e /opt/pi/browser/pi.mjs --session-dir /state/sessions/parallel --tools +grep,+find,+ls"
    /// Matches `piArguments` in the command lines of the attempts' processes, and only theirs: the shell running an
    /// attempt, the guest's pi wrapper and the bun process running Pi's cli.js. The brackets keep the pattern from
    /// matching the command line of the shell that runs pkill.
    nonisolated static let processPattern = "[-]-print -e /opt/pi/browser/pi[.]mjs [-]-session-dir /state/sessions/paralle[l]"

    init(prompt:String,models:[ModelChoice],folder:UUID?) {
        self.prompt = prompt; self.folder = folder
        attempts = models.map { Attempt(id:String(UUID().uuidString.prefix(8)).lowercased(),model:$0) }
    }

    func start(_ book:Notebook) async {
        if SpendingGuard.shared.blocksNewTasks {
            problem = SpendingGuard.shared.message + " " + String(localized:"Raise it in Settings → Usage to keep going.")
            return
        }
        // Every attempt starts from the last commit, in a worktree Git ignores locally.
        let checks:String = "command -v git >/dev/null 2>&1 || { echo NOGIT; exit 3; }; "
            + "git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo NOREPO; exit 3; }; "
            + "git rev-parse --verify -q HEAD >/dev/null || { echo NOCOMMIT; exit 3; }; "
        let prepare:String = "mkdir -p .pocketpi/attempts /state/sessions/parallel && (grep -qx '.pocketpi/attempts/' \"$(git rev-parse --git-path info/exclude)\" 2>/dev/null || echo '.pocketpi/attempts/' >> \"$(git rev-parse --git-path info/exclude)\") && "
            + "git rev-parse HEAD"
        guard let result = try? await book.rpc.run(checks + prepare,in:folder,environment:Self.git,timeout:60) else {
            problem = String(localized:"The workstation isn’t ready."); return
        }
        guard !stopped else { return }
        guard result.succeeded else { problem = Self.setupProblem(result.output); return }
        base = result.output.trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:"\n").last ?? ""
        await withTaskGroup(of:Void.self) { group in
            for attempt in attempts { group.addTask { await self.run(attempt.id,book:book) } }
        }
    }

    /// Why the attempts couldn't be set up, checking Git, then the repository, then a first commit.
    private static func setupProblem(_ output:String) -> String {
        if output.contains("NOGIT") { return String(localized:"Git isn’t installed in the Linux workstation. Install it in Source Control first.") }
        if output.contains("NOREPO") { return String(localized:"This folder isn’t a Git repository. Initialize one in Source Control first.") }
        if output.contains("NOCOMMIT") { return String(localized:"Commit at least once in Source Control first: attempts start from the last commit.") }
        let detail = output.trimmingCharacters(in:.whitespacesAndNewlines)
        if detail.isEmpty { return String(localized:"The attempts couldn’t be set up.") }
        return String(localized:"The attempts couldn’t be set up: \(detail)")
    }

    private func update(_ id:String,_ change:(inout Attempt) -> Void) {
        guard let index = attempts.firstIndex(where:{ $0.id == id }) else { return }
        change(&attempts[index])
    }

    private func run(_ id:String,book:Notebook) async {
        guard !stopped, let attempt = attempts.first(where:{ $0.id == id }) else { return }
        update(id) { $0.state = .running; $0.started = Date() }
        let path:String = Shell.quote(attempt.path)
        // A task starting with "-" or "@" would be read as an option or a file; a leading space keeps it a message.
        let lead:String = prompt.hasPrefix("-") || prompt.hasPrefix("@") ? " " : ""
        let task:String = lead + prompt + "\n\n(Work in this folder and finish the task without asking questions. End with a short summary of what you changed.)"
        let parts:[String] = ["git worktree add -q -b",Shell.quote(attempt.branch),path,Shell.quote(base),"&& cd",path,
                              "&& pi",Self.piArguments,"--provider",Shell.quote(attempt.model.provider),
                              "--model",Shell.quote(attempt.model.model),Shell.quote(task)]
        let outcome = try? await book.rpc.run(parts.joined(separator:" "),in:folder,environment:Self.git,timeout:3600)
        // The attempt's chat is in the parallel sessions folder; count what it spent toward today's limit.
        let sessions:URL = book.rpc.workspace.state.appendingPathComponent("sessions")
        await SpendingGuard.shared.refresh(sessions:sessions)
        // Stopped: nothing is committed; Stop removes the worktree and branch.
        if stopped {
            update(id) { item in
                item.finished = Date(); item.state = .failed
                item.problem = String(localized:"Stopped before it finished.")
            }
            return
        }
        // Commit whatever the attempt changed, so it can be compared and merged.
        let commit = ["cd",path,"&& test \"$(git branch --show-current)\" =",Shell.quote(attempt.branch),
                      "&& git add -A && (git diff --cached --quiet || git commit -q -m",Shell.quote("Attempt by " + attempt.model.name) + ")",
                      "&& git rev-parse HEAD"].joined(separator:" ")
        guard let saved = try? await book.rpc.run(commit,in:folder,environment:Self.git,timeout:120),
              saved.succeeded, let revision = saved.output.split(whereSeparator:\.isNewline).last,
              [40,64].contains(revision.count), revision.allSatisfy({ $0.isHexDigit }) else {
            update(id) {
                $0.finished = Date(); $0.state = .failed
                $0.problem = String(localized:"Couldn’t commit this attempt. Review the working copy at \(attempt.path).")
            }
            return
        }
        update(id) { $0.revision = String(revision) }
        let range = Shell.quote(base) + " " + Shell.quote(attempt.branch)
        let summary = ["git diff --numstat",range,"&& echo '\u{1C}' && git diff --name-status",range].joined(separator:" ")
        let stats = try? await book.rpc.run(summary,in:folder,environment:Self.git,timeout:60)
        var added = 0, removed = 0, files:[ChangedFile] = []
        if let text = stats?.output {
            let parts = text.components(separatedBy:"\u{1C}")
            for line in parts.first?.split(separator:"\n") ?? [] {
                let columns = line.split(separator:"\t")
                if columns.count >= 3 { added += Int(columns[0]) ?? 0; removed += Int(columns[1]) ?? 0 }
            }
            for line in (parts.count > 1 ? parts[1] : "").split(separator:"\n") {
                let columns = line.split(separator:"\t").map(String.init)
                if columns.count >= 2 { files.append(ChangedFile(status:columns[0],path:columns.last ?? "")) }
            }
        }
        update(id) { item in
            item.finished = Date()
            item.output = String((outcome?.output ?? "").suffix(6000)).trimmingCharacters(in:.whitespacesAndNewlines)
            item.added = added; item.removed = removed; item.files = files
            if stopped || stats?.succeeded != true {
                item.state = .failed
                item.problem = String(localized:"Couldn’t finish comparing this attempt. Its branch is available in Source Control.")
            } else if outcome?.succeeded == true { item.state = .done }
            else {
                item.state = .failed
                item.problem = outcome == nil ? String(localized:"The attempt couldn’t start.") : String(localized:"Pi stopped with status \(outcome?.status ?? -1).")
            }
        }
    }

    /// Stops every attempt: nothing more starts or is committed, their Pi processes end, then their worktrees and
    /// branches are removed.
    func stop(_ book:Notebook) async {
        guard !stopped, !cleaning, running else { return }
        stopped = true
        cleaning = true
        await book.rpc.stopParallelAttempts()
        // An attempt that was still starting can begin after the first pkill, so keep ending them until each one's
        // command has returned (at most 30 seconds).
        let end = Date().addingTimeInterval(30)
        while attempts.contains(where:{ $0.state == .running }) && Date() < end {
            do { try await Task.sleep(for:.seconds(1)) } catch { break }
            await book.rpc.stopParallelAttempts()
        }
        for attempt in attempts where attempt.state == .waiting {
            update(attempt.id) { $0.state = .failed; $0.problem = String(localized:"Stopped before it started.") }
        }
        cleaning = false
        await cleanUp(book,keepBranches:true)
    }

    /// Squash-merges one attempt into the working tree (staged, not committed) and removes every attempt.
    func use(_ id:String,book:Notebook) async {
        guard !cleaning, !running, !cleaned, !stopped, merged == nil, book.currentFolder == folder, !book.busy,
              let attempt = attempts.first(where:{ $0.id == id && $0.state == .done }), let revision = attempt.revision else { return }
        cleaning = true
        problem = nil
        let checks = "test \"$(git rev-parse HEAD)\" = " + Shell.quote(base)
            + " && changes=$(git status --porcelain) && test -z \"$changes\""
            + " && test \"$(git rev-parse " + Shell.quote(attempt.branch) + ")\" = " + Shell.quote(revision)
        let command = checks + " || { echo 'The working tree or branch changed. Review it in Source Control.'; exit 2; }; git merge --squash " + Shell.quote(revision)
        let result = try? await book.rpc.run(command,in:folder,environment:Self.git,timeout:120)
        cleaning = false
        guard result?.succeeded == true else {
            problem = String(localized:"The attempt couldn’t be merged: ") + (result?.output.trimmingCharacters(in:.whitespacesAndNewlines) ?? "")
            return
        }
        merged = id
        await cleanUp(book)
    }

    /// Removes the attempts' worktrees and, unless `keepBranches`, their attempt/ branches.
    func cleanUp(_ book:Notebook,keepBranches:Bool = false) async {
        guard !cleaning, !cleaned, !base.isEmpty else { return }
        guard !attempts.contains(where:{ $0.state == .running || $0.state == .waiting }) else {
            problem = String(localized:"Some attempts are still stopping. Wait for them to finish, then try again.")
            return
        }
        cleaning = true
        defer { cleaning = false }
        var script = ""
        for attempt in attempts {
            let path = Shell.quote(attempt.path), branch = Shell.quote(attempt.branch)
            script += "if test -e \(path); then test \"$(git -C \(path) branch --show-current)\" = \(branch) && git worktree remove \(path) || exit 1; fi; "
            if !keepBranches, let revision = attempt.revision {
                script += "if git show-ref --verify --quiet refs/heads/\(branch); then git update-ref -d refs/heads/\(branch) \(Shell.quote(revision)) || exit 1; fi; "
            }
        }
        guard let result = try? await book.rpc.run(script,in:folder,environment:Self.git,timeout:120), result.succeeded else {
            problem = String(localized:"Some working copies changed or couldn’t be removed. Review .pocketpi/attempts in Terminal before closing.")
            return
        }
        problem = nil
        cleaned = true
    }
}

/// From the composer's + menu or the palette: set up and watch a parallel run.
struct ParallelView: View {
    @Bindable var book: Notebook
    @Environment(\.dismiss) private var dismiss
    @State var prompt: String
    @State private var chosen: [String] = []
    @State private var run: ParallelRun?
    @State private var task: Task<Void,Never>?
    @State private var guardrail = SpendingGuard.shared
    /// Permissions isn't Full Access, so whatever needs approval is blocked in the attempts.
    @State private var approvalsBlocked = false
    @State private var confirmClose = false
    private var candidates: [ModelChoice] {
        let recent = book.recentModels.compactMap { id in book.models.first { $0.id == id } }
        let others = book.models.filter { model in !recent.contains { $0.id == model.id } }
        return recent + others
    }
    private var canStart: Bool {
        chosen.count >= 2 && !prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && book.workspaceReady && !guardrail.blocksNewTasks
    }
    /// Closing now would leave something behind: running attempts, or worktrees and branches.
    private var closingNeedsAnswer: Bool {
        guard let run else { return false }
        return run.running || run.cleaning || run.needsCleanUp
    }

    var body: some View {
        NavigationStack {
            Group {
                if let run { results(run) } else { setup }
            }
            .navigationTitle("Parallel Pi").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { leading }
                if run == nil {
                    ToolbarItem(placement:.confirmationAction) {
                        Button("Start") { start() }.disabled(!canStart)
                    }
                }
            }
            .confirmationDialog("Discard these attempts?",isPresented:$confirmClose,titleVisibility:.visible) {
                Button("Discard Attempts",role:.destructive) { close(keepBranches:false) }
                Button("Keep Branches") { close(keepBranches:true) }
                if let run, run.problem != nil, !run.attempts.contains(where:{ $0.state == .running }) { Button("Leave Working Copies in Place") { dismiss() } }
            } message: {
                Text("Their working copies are removed either way. Keep the branches to review them later in Source Control.")
            }
        }
        .onSheetDismissAttempt(while:closingNeedsAnswer) {
            // While attempts run, Stop ends them; afterwards, ask what to do with them.
            if let run, !run.running, !run.cleaning { confirmClose = true }
        }
        .onAppear {
            approvalsBlocked = AgentControls.load().level != .full
            guard chosen.isEmpty else { return }
            // The current model plus the most recent other one.
            var picks:[String] = []
            if let current = book.displayedModel?.id { picks.append(current) }
            for model in candidates where picks.count < 2 && !picks.contains(model.id) { picks.append(model.id) }
            chosen = picks
        }
    }

    @ViewBuilder private var leading: some View {
        if let run {
            if run.cleaning { ProgressView() }
            else if run.running {
                Button("Stop",role:.destructive) { stop(run) }
            } else {
                SheetClose { if run.needsCleanUp { confirmClose = true } else { dismiss() } }
            }
        } else {
            Button("Cancel") { dismiss() }
        }
    }

    private var setup: some View {
        Form {
            if guardrail.blocksNewTasks {
                Section { IssueLabel(guardrail.message + " " + String(localized:"Raise it in Settings → Usage to keep going.")) }
            }
            if approvalsBlocked {
                Section {
                    IssueLabel(String(localized:"Attempts can’t ask for your approval, so any command, file change or other action that needs it will be blocked. To let them work, choose Full Access in Settings → Permissions."),warning:true)
                }
            }
            Section {
                TextField("What should each model do?",text:$prompt,axis:.vertical).lineLimit(3...10)
            } header: { Text("Task") }
            Section {
                ForEach(candidates.prefix(30)) { model in
                    Button {
                        if let index = chosen.firstIndex(of:model.id) { chosen.remove(at:index) }
                        else if chosen.count < 3 { chosen.append(model.id) }
                    } label: {
                        HStack {
                            VStack(alignment:.leading,spacing:2) {
                                Text(verbatim:model.name).foregroundStyle(Color.primary)
                                Text(verbatim:book.providers.name(model.provider)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if chosen.contains(model.id) { Image(systemName:"checkmark").fontWeight(.semibold).foregroundStyle(.tint) }
                        }.contentShape(Rectangle())
                    }
                    .disabled(!chosen.contains(model.id) && chosen.count >= 3)
                    .accessibilityAddTraits(chosen.contains(model.id) ? .isSelected : [])
                }
            } header: { Text("Models (\(chosen.count) of 3)") } footer: {
                Text("Each model works in its own copy of the repository, starting from your last commit, so uncommitted changes aren’t included. Every attempt is a separate Pi on this iPhone; three at once can be slow. Their spending counts toward Usage and your daily limit.")
            }
        }
    }

    private func start() {
        guard canStart else { return }
        let models = chosen.compactMap { id in book.models.first { $0.id == id } }
        let next = ParallelRun(prompt:prompt.trimmingCharacters(in:.whitespacesAndNewlines),models:models,folder:book.currentFolder)
        run = next
        task = Task { await next.start(book) }
    }

    /// Ends the attempts and leaves any unsaved work in place for review.
    private func stop(_ run:ParallelRun) {
        task?.cancel()
        Task {
            await run.stop(book)
            if !run.needsCleanUp { dismiss() }
        }
    }

    private func close(keepBranches:Bool) {
        guard let run else { dismiss(); return }
        Task {
            await run.cleanUp(book,keepBranches:keepBranches)
            if run.cleaned { dismiss() }
        }
    }

    private func results(_ run:ParallelRun) -> some View {
        List {
            if let problem = run.problem { Section { IssueLabel(problem) } }
            if let merged = run.merged, let attempt = run.attempts.first(where:{ $0.id == merged }) {
                Section {
                    StatusLabel(String(localized:"\(attempt.model.name)’s changes are in your working tree, ready to review and commit in Source Control."),status:.success)
                }
            }
            Section("Task") { Text(verbatim:run.prompt).font(.callout) }
            ForEach(run.attempts) { attempt in
                Section {
                    HStack {
                        StatusIcon(attempt.state == .done ? .success : attempt.state == .failed ? .warning : .running)
                        Text(verbatim:attempt.model.name).font(.headline)
                        Spacer()
                        if attempt.state == .done || attempt.state == .failed {
                            DiffCounts(added:attempt.added,removed:attempt.removed)
                        }
                    }
                    if let problem = attempt.problem { IssueLabel(problem,warning:true).font(.footnote) }
                    if !attempt.output.isEmpty { Text(verbatim:attempt.output).font(.footnote).lineLimit(8).textSelection(.enabled) }
                    ForEach(attempt.files,id:\.self) { file in
                        NavigationLink {
                            AttemptDiffView(book:book,folder:run.folder,base:run.base,branch:attempt.branch,path:file.path)
                        } label: {
                            ChangedFileLabel(change:GitRepository.Change(path:file.path,original:nil,index:file.status.first ?? "M",worktree:" "),staged:true)
                        }
                    }
                    if attempt.state == .done && run.merged == nil && !run.running && !run.cleaned && !run.stopped {
                        Button("Use This Attempt",systemImage:"checkmark") { Task { await run.use(attempt.id,book:book) } }
                            .disabled(run.cleaning)
                    }
                }
            }
            if !run.running && run.merged == nil && run.needsCleanUp {
                Section {
                    Button("Discard All Attempts",systemImage:"trash",role:.destructive) { Task { await run.cleanUp(book); if run.cleaned { dismiss() } } }
                        .disabled(run.cleaning)
                }
            }
        }
    }
}

private struct AttemptDiffView: View {
    @Bindable var book: Notebook
    let folder: UUID?
    let base: String
    let branch: String
    let path: String
    @State private var rows: [LineDiff.Row] = []
    @State private var loaded = false
    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:0) { ForEach(rows.prefix(3000)) { DiffRow(row:$0) } }.padding(.vertical)
        }
        .overlay { if !loaded { DelayedProgress("Loading Changes…") } else if rows.isEmpty { PlaceholderRow("No line changes to show.") } }
        .navigationTitle((path as NSString).lastPathComponent).navigationBarTitleDisplayMode(.inline)
        .task {
            let result = try? await book.rpc.run("git diff --no-color " + Shell.quote(base) + " " + Shell.quote(branch) + " -- " + Shell.quote(path),
                                                 in:folder,environment:["GIT_PAGER":"cat"],timeout:60)
            rows = GitRepository.diffRows(result?.output ?? "").rows
            loaded = true
        }
    }
}

extension RPC {
    /// Ends the processes of Parallel Pi attempts: each attempt's shell, the guest's pi wrapper and the bun process
    /// running Pi's cli.js. Only command lines with the attempts' own Pi arguments match.
    func stopParallelAttempts() async {
        _ = try? await run("pkill -f " + Shell.quote(ParallelRun.processPattern) + " 2>/dev/null; true",in:nil,timeout:20)
    }
}
