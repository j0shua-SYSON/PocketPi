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
    var running: Bool { attempts.contains { $0.state == .running || $0.state == .waiting } && problem == nil && !base.isEmpty }
    private static let git = ["GIT_TERMINAL_PROMPT":"0","GIT_PAGER":"cat","GIT_AUTHOR_NAME":"Pi","GIT_AUTHOR_EMAIL":"pi@localhost",
                              "GIT_COMMITTER_NAME":"Pi","GIT_COMMITTER_EMAIL":"pi@localhost"]

    init(prompt:String,models:[ModelChoice],folder:UUID?) {
        self.prompt = prompt; self.folder = folder
        attempts = models.map { Attempt(id:String(UUID().uuidString.prefix(8)).lowercased(),model:$0) }
    }

    func start(_ book:Notebook) async {
        // Every attempt starts from the last commit, in a worktree Git ignores locally.
        let setup = "git rev-parse --verify -q HEAD >/dev/null || { echo NOCOMMIT; exit 3; }; "
            + "mkdir -p .pocketpi/attempts && (grep -qx '.pocketpi/attempts/' \"$(git rev-parse --git-path info/exclude)\" 2>/dev/null || echo '.pocketpi/attempts/' >> \"$(git rev-parse --git-path info/exclude)\"); "
            + "git rev-parse HEAD"
        guard let result = try? await book.rpc.run(setup,in:folder,environment:Self.git,timeout:60) else {
            problem = String(localized:"The workstation isn’t ready."); return
        }
        guard result.succeeded else {
            problem = result.output.contains("NOCOMMIT") ? String(localized:"Commit at least once in Source Control first: attempts start from the last commit.")
                : String(localized:"This folder isn’t a Git repository. Initialize one in Source Control first.")
            return
        }
        base = result.output.trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:"\n").last ?? ""
        await withTaskGroup(of:Void.self) { group in
            for attempt in attempts { group.addTask { await self.run(attempt.id,book:book) } }
        }
    }

    private func update(_ id:String,_ change:(inout Attempt) -> Void) {
        guard let index = attempts.firstIndex(where:{ $0.id == id }) else { return }
        change(&attempts[index])
    }

    private func run(_ id:String,book:Notebook) async {
        guard let attempt = attempts.first(where:{ $0.id == id }) else { return }
        update(id) { $0.state = .running; $0.started = Date() }
        let path = Shell.quote(attempt.path)
        let task = prompt + "\n\n(Work in this folder and finish the task without asking questions. End with a short summary of what you changed.)"
        let command = ["git worktree add -q -b",Shell.quote(attempt.branch),path,Shell.quote(base),"&& cd",path,
                       "&& pi --print --no-session --provider",Shell.quote(attempt.model.provider),
                       "--model",Shell.quote(attempt.model.model),Shell.quote(task)].joined(separator:" ")
        let outcome = try? await book.rpc.run(command,in:folder,environment:Self.git,timeout:3600)
        // Commit whatever the attempt changed, so it can be compared and merged.
        let commit = ["cd",path,"&& git add -A && (git diff --cached --quiet || git commit -q -m",Shell.quote("Attempt by " + attempt.model.name) + ")"].joined(separator:" ")
        _ = try? await book.rpc.run(commit,in:folder,environment:Self.git,timeout:120)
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
            if outcome?.succeeded == true { item.state = .done }
            else {
                item.state = .failed
                item.problem = outcome == nil ? String(localized:"The attempt couldn’t start.") : String(localized:"Pi stopped with status \(outcome?.status ?? -1).")
            }
        }
    }

    /// Squash-merges one attempt into the working tree (staged, not committed) and removes every attempt.
    func use(_ id:String,book:Notebook) async {
        guard let attempt = attempts.first(where:{ $0.id == id }) else { return }
        let result = try? await book.rpc.run("git merge --squash " + Shell.quote(attempt.branch),in:folder,environment:Self.git,timeout:120)
        guard result?.succeeded == true else {
            problem = String(localized:"The attempt couldn’t be merged: ") + (result?.output.trimmingCharacters(in:.whitespacesAndNewlines) ?? "")
            return
        }
        merged = id
        await cleanUp(book)
    }

    /// Removes the attempts' worktrees and branches.
    func cleanUp(_ book:Notebook) async {
        cleaning = true
        defer { cleaning = false }
        var script = ""
        for attempt in attempts {
            script += "git worktree remove --force " + Shell.quote(attempt.path) + " 2>/dev/null; git branch -D " + Shell.quote(attempt.branch) + " 2>/dev/null; "
        }
        script += "git worktree prune; rmdir .pocketpi/attempts 2>/dev/null; true"
        _ = try? await book.rpc.run(script,in:folder,environment:Self.git,timeout:120)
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
    private var candidates: [ModelChoice] {
        let recent = book.recentModels.compactMap { id in book.models.first { $0.id == id } }
        let others = book.models.filter { model in !recent.contains { $0.id == model.id } }
        return recent + others
    }

    var body: some View {
        NavigationStack {
            Group {
                if let run { results(run) } else { setup }
            }
            .navigationTitle("Parallel Pi").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button(run?.running == true ? "Stop" : "Close") {
                        if let run, run.running { task?.cancel(); book.rpc.stopParallelAttempts() }
                        dismiss()
                    }
                }
            }
            .interactiveDismissDisabled(run?.running == true)
        }
        .onAppear {
            guard chosen.isEmpty else { return }
            // The current model plus the most recent other one.
            var picks:[String] = []
            if let current = book.displayedModel?.id { picks.append(current) }
            for model in candidates where picks.count < 2 && !picks.contains(model.id) { picks.append(model.id) }
            chosen = picks
        }
    }

    private var setup: some View {
        Form {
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
                Text("Each model works in its own copy of the repository, starting from your last commit, so uncommitted changes aren’t included. Every attempt is a separate Pi on this iPhone; three at once can be slow.")
            }
            Section {
                Button("Start \(chosen.count) Attempts",systemImage:"square.split.2x1") { start() }
                    .disabled(chosen.count < 2 || prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !book.workspaceReady)
            }
        }
    }

    private func start() {
        let models = chosen.compactMap { id in book.models.first { $0.id == id } }
        let next = ParallelRun(prompt:prompt.trimmingCharacters(in:.whitespacesAndNewlines),models:models,folder:book.currentFolder)
        run = next
        task = Task { await next.start(book) }
    }

    private func results(_ run:ParallelRun) -> some View {
        List {
            if let problem = run.problem { Section { IssueLabel(problem) } }
            if let merged = run.merged, let attempt = run.attempts.first(where:{ $0.id == merged }) {
                Section {
                    Label("\(attempt.model.name)’s changes are in your working tree, ready to review and commit in Source Control.",systemImage:"checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            Section("Task") { Text(verbatim:run.prompt).font(.callout) }
            ForEach(run.attempts) { attempt in
                Section {
                    HStack {
                        switch attempt.state {
                        case .waiting, .running: ProgressView()
                        case .done: Image(systemName:"checkmark.circle.fill").foregroundStyle(.green)
                        case .failed: Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Text(verbatim:attempt.model.name).font(.headline)
                        Spacer()
                        if attempt.state == .done || attempt.state == .failed {
                            Text(verbatim:"+\(attempt.added) −\(attempt.removed)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    if let problem = attempt.problem { Text(verbatim:problem).font(.footnote).foregroundStyle(.orange) }
                    if !attempt.output.isEmpty { Text(verbatim:attempt.output).font(.footnote).lineLimit(8).textSelection(.enabled) }
                    ForEach(attempt.files,id:\.self) { file in
                        NavigationLink {
                            AttemptDiffView(book:book,folder:run.folder,base:run.base,branch:attempt.branch,path:file.path)
                        } label: {
                            Label { Text(verbatim:file.path).font(.footnote.monospaced()).lineLimit(1).truncationMode(.middle) } icon: {
                                Text(verbatim:file.status.prefix(1).description).font(.caption.monospaced().weight(.bold)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if attempt.state == .done && run.merged == nil && !run.running {
                        Button("Use This Attempt",systemImage:"checkmark") { Task { await run.use(attempt.id,book:book) } }
                            .disabled(run.cleaning)
                    }
                }
            }
            if !run.running && run.merged == nil && !run.base.isEmpty {
                Section {
                    Button("Discard All Attempts",systemImage:"trash",role:.destructive) { Task { await run.cleanUp(book); dismiss() } }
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
        .overlay { if !loaded { ProgressView() } else if rows.isEmpty { Text("No line changes to show.").foregroundStyle(.secondary) } }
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
    /// Ends the Pi processes of a parallel run that is closed early (its attempts run `pi --print`).
    func stopParallelAttempts() {
        Task { _ = try? await run("pkill -f 'pi --print --no-session' 2>/dev/null; true",in:nil,timeout:20) }
    }
}
