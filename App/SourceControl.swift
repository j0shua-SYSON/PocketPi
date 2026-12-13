import SwiftUI

/// A changed file, shown the same way in Source Control and Parallel Pi: its name, what changed and where,
/// and the change's symbol.
struct ChangedFileLabel: View {
    let change: GitRepository.Change
    let staged: Bool
    var body: some View {
        Label {
            VStack(alignment:.leading,spacing:2) {
                Text(verbatim:change.name).foregroundStyle(Color.primary).lineLimit(1)
                Text(verbatim:change.kind(staged:staged) + (change.folder.isEmpty ? "" : " · " + change.folder))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        } icon: { Image(systemName:change.symbol(staged:staged)).foregroundStyle(change.tint(staged:staged)) }
    }
}

/// The working folder's Git repository, using real git in the Linux guest.
struct GitRepository: Equatable {
    struct Change: Identifiable, Equatable {
        let path: String
        let original: String?
        var unstagePaths:String {
            var paths = [path]
            if index == "R", let original { paths.append(original) }
            return paths.map { Shell.quote($0) }.joined(separator:" ")
        }
        let index: Character
        let worktree: Character
        var id: String { path }
        var untracked: Bool { index == "?" }
        var staged: Bool { !untracked && index != " " }
        var unstaged: Bool { untracked || worktree != " " }
        var conflicted: Bool { index == "U" || worktree == "U" || (index == "A" && worktree == "A") || (index == "D" && worktree == "D") }
        var name: String { (path as NSString).lastPathComponent }
        var folder: String { (path as NSString).deletingLastPathComponent }
        func kind(staged:Bool) -> String {
            switch untracked ? "?" : (staged ? index : worktree) {
            case "?": String(localized:"New")
            case "A": String(localized:"Added")
            case "D": String(localized:"Deleted")
            case "R": String(localized:"Renamed")
            case "C": String(localized:"Copied")
            case "U": String(localized:"Conflict")
            default: String(localized:"Modified")
            }
        }
        func symbol(staged:Bool) -> String {
            switch untracked ? "?" : (staged ? index : worktree) {
            case "?","A": "plus.circle.fill"
            case "D": "minus.circle.fill"
            case "R","C": "arrow.right.circle.fill"
            case "U": "exclamationmark.triangle.fill"
            default: "pencil.circle.fill"
            }
        }
        func tint(staged:Bool) -> Color {
            switch untracked ? "?" : (staged ? index : worktree) {
            case "?","A": .green
            case "D": .red
            case "U": .orange
            default: .blue
            }
        }
    }
    struct Commit: Identifiable, Equatable {
        let hash: String
        let subject: String
        let author: String
        let when: String
        var id: String { hash }
    }
    var branch = ""
    var upstream: String?
    var ahead = 0
    var behind = 0
    var changes: [Change] = []
    var history: [Commit] = []
    var branches: [String] = []
    var userName = ""
    var userEmail = ""
    var remote: String?

    /// Parses `git status --porcelain=v1 -z --branch`.
    static func parseStatus(_ text:String) -> (branch:String,upstream:String?,ahead:Int,behind:Int,changes:[Change]) {
        var tokens = text.split(separator:"\0",omittingEmptySubsequences:false).map(String.init)
        var branch = "", upstream:String?, ahead = 0, behind = 0, changes:[Change] = []
        if let first = tokens.first, first.hasPrefix("## ") {
            tokens.removeFirst()
            var line = String(first.dropFirst(3))
            if let bracket = line.range(of:" [") {
                let counts = line[bracket.upperBound...].dropLast()
                for part in counts.split(separator:",") {
                    let words = part.trimmingCharacters(in:.whitespaces).split(separator:" ")
                    if words.count == 2, let value = Int(words[1]) { if words[0] == "ahead" { ahead = value } else if words[0] == "behind" { behind = value } }
                }
                line = String(line[..<bracket.lowerBound])
            }
            if line.hasPrefix("No commits yet on ") { line = String(line.dropFirst("No commits yet on ".count)) }
            if let dots = line.range(of:"...") { upstream = String(line[dots.upperBound...]); line = String(line[..<dots.lowerBound]) }
            branch = line
        }
        var index = 0
        while index < tokens.count {
            let entry = tokens[index]; index += 1
            guard entry.count > 3 else { continue }
            let characters = Array(entry)
            let x = characters[0], y = characters[1]
            let path = String(entry.dropFirst(3))
            var original:String?
            if x == "R" || x == "C" || y == "R" || y == "C", index < tokens.count { original = tokens[index]; index += 1 }
            changes.append(Change(path:path,original:original,index:x,worktree:y))
        }
        return (branch,upstream,ahead,behind,changes)
    }

    /// Git options that sign HTTPS remotes in with the GITHUB_TOKEN (or GH_TOKEN) secret: used to clone, push and pull.
    /// The first `credential.helper=` clears any helper the guest's Git configuration already has.
    static let credentialOptions: String = {
        let helper:String = #"!f() { test "$1" = get || return 0; protocol= host=; while IFS= read -r field && test -n "$field"; do case "$field" in protocol=*) protocol=${field#*=};; host=*) host=${field#*=};; esac; done; test "$protocol" = https && test "$host" = github.com || return 0; t="${GITHUB_TOKEN:-$GH_TOKEN}"; test -n "$t" && printf 'username=x-access-token\npassword=%s\n' "$t"; }; f"#
        return "-c credential.helper= -c credential.https://github.com.helper=" + Shell.quote(helper)
    }()

    /// Turns `git diff` output into rows for DiffRow, with old and new line numbers.
    static func diffRows(_ text:String) -> (rows:[LineDiff.Row],added:Int,removed:Int,binary:Bool) {
        var rows:[LineDiff.Row] = [], added = 0, removed = 0, binary = false
        var old = 0, new = 0, inHunk = false
        let hunk = try? NSRegularExpression(pattern:#"^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@"#)
        for line in text.components(separatedBy:"\n") {
            if line.hasPrefix("Binary files") { binary = true; continue }
            if line.hasPrefix("@@"), let hunk, let match = hunk.firstMatch(in:line,range:NSRange(line.startIndex...,in:line)),
               let a = Range(match.range(at:1),in:line), let b = Range(match.range(at:2),in:line) {
                if !rows.isEmpty { rows.append(LineDiff.Row(id:rows.count,kind:.gap,text:"",old:nil,new:nil)) }
                old = Int(line[a]) ?? 0; new = Int(line[b]) ?? 0; inHunk = true
                continue
            }
            guard inHunk, let first = line.first else { continue }
            switch first {
            case "+": rows.append(LineDiff.Row(id:rows.count,kind:.added,text:String(line.dropFirst()),old:nil,new:new)); new += 1; added += 1
            case "-": rows.append(LineDiff.Row(id:rows.count,kind:.removed,text:String(line.dropFirst()),old:old,new:nil)); old += 1; removed += 1
            case " ": rows.append(LineDiff.Row(id:rows.count,kind:.context,text:String(line.dropFirst()),old:old,new:new)); old += 1; new += 1
            default: continue
            }
        }
        return (rows,added,removed,binary)
    }
}

/// Folders → Source Control.
struct SourceControlView: View {
    @Bindable var book: Notebook
    enum Phase: Equatable { case loading, noGit, notRepository, ready, failed(String) }
    @State private var state = Phase.loading
    @State private var repository = GitRepository()
    private var message:String { book.commitDrafts[folder] ?? "" }
    private var messageBinding:Binding<String> {
        let id = folder
        return Binding(get:{ book.commitDrafts[id] ?? "" },set:{ book.commitDrafts[id] = $0.isEmpty ? nil : $0 })
    }
    @State private var working: String?
    @State private var output: String?
    @State private var outputTitle = ""
    @State private var discarding: GitRepository.Change?
    @State private var identity = false
    @State private var newBranch = false
    @State private var branchName = ""
    @State private var cloning = false
    @State private var done = 0
    @FocusState private var writingMessage: Bool
    private var folder: UUID? { book.currentFolder }
    private var folderName: String { book.folders.first { $0.id == folder }?.name ?? String(localized:"PocketPi Files") }
    private var staged: [GitRepository.Change] { repository.changes.filter(\.staged) }
    private var unstaged: [GitRepository.Change] { repository.changes.filter(\.unstaged) }

    var body: some View {
        List { content }
            .navigationTitle("Source Control").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.primaryAction) {
                    if working != nil { ProgressView() }
                    else if state == .ready { branchMenu }
                }
            }
            .refreshable { await load() }
            .task(id:folder) { await load() }
            .sheet(isPresented:Binding(get:{ output != nil },set:{ if !$0 { output = nil } })) {
                CommandOutputView(title:outputTitle,text:output ?? "")
            }
            .sheet(isPresented:$identity) { GitIdentityView(name:repository.userName,email:repository.userEmail) { name,email in
                Task { await run(String(localized:"Saving your Git identity"),"git config --global user.name \(Shell.quote(name)) && git config --global user.email \(Shell.quote(email))") }
            } }
            .sheet(isPresented:$cloning) { GitCloneView { url,name in Task { await clone(url,name:name) } } }
            .alert("New Branch",isPresented:$newBranch) {
                TextField("Branch name",text:$branchName).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Cancel",role:.cancel) {}
                Button("Create") { let name = branchName; Task { await run(String(localized:"Creating the branch"),"git switch -c \(Shell.quote(name))") } }
                    .disabled(branchName.trimmingCharacters(in:.whitespaces).isEmpty)
            }
            .confirmationDialog("Discard the changes to this file?",isPresented:Binding(get:{ discarding != nil },set:{ if !$0 { discarding = nil } }),titleVisibility:.visible,presenting:discarding) { change in
                Button(change.untracked ? "Delete File" : "Discard Changes",role:.destructive) {
                    let command = change.untracked ? "git clean -f -- \(Shell.quote(change.path))" : "git restore --worktree -- \(Shell.quote(change.path))"
                    Task { await run(String(localized:"Discarding changes"),command) }
                }
            } message: { change in Text(change.untracked ? "“\(change.name)” isn’t in Git yet, so it will be deleted." : "“\(change.name)” goes back to its staged version. This can’t be undone.") }
            .haptic(.success,trigger:done)
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .loading:
            LoadingRow("Reading the repository…")
        case .failed(let problem):
            Section {
                IssueLabel(problem)
                Button("Try Again") { Task { await load() } }
            }
        case .noGit:
            Section {
                Label("Git isn’t installed in the Linux workstation yet.",systemImage:"shippingbox")
                Button("Install Git",systemImage:"arrow.down.circle") {
                    Task { await run(String(localized:"Installing Git"),"apk add --no-cache git git-lfs 2>&1 || apk add --no-cache git",timeout:900,showOutput:true) }
                }.disabled(working != nil)
            } footer: { Text("Uses Alpine’s package manager and needs an internet connection. Pi can use Git once it’s installed.") }
        case .notRepository:
            Section {
                Label("\(folderName) isn’t a Git repository.",systemImage:"folder")
                Button("Initialize Repository",systemImage:"plus.circle") { Task { await run(String(localized:"Creating the repository"),"git init -b main") } }
                Button("Clone a Repository…",systemImage:"square.and.arrow.down") { cloning = true }
            } footer: { Text("Cloning creates a new project in PocketPi Files and opens it as the working folder.") }
        case .ready:
            ready
        }
    }

    @ViewBuilder private var ready: some View {
        Section {
            TextField(staged.isEmpty ? "Stage changes to commit" : "Commit message",text:messageBinding,axis:.vertical)
                .lineLimit(1...6).focused($writingMessage).disabled(staged.isEmpty)
                .accessibilityIdentifier("commit-message")
            Button {
                if repository.userName.isEmpty || repository.userEmail.isEmpty { identity = true; return }
                let text = message, id = folder
                Task {
                    guard folder == id else { return }
                    if await run(String(localized:"Committing"),"git commit -m " + Shell.quote(text)),
                       book.commitDrafts[id] == text { book.commitDrafts[id] = nil }
                }
            } label: { Label(staged.isEmpty ? "Commit" : "Commit \(staged.count) \(staged.count == 1 ? String(localized:"File") : String(localized:"Files"))",systemImage:"checkmark.circle") }
                .disabled(staged.isEmpty || message.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || working != nil)
            Button("Ask Pi to Commit",systemImage:"bubble.left") {
                AppRoutes.shared.append(.draft(String(localized:"Review the changes in this repository with git status and git diff, then stage and commit them with a clear, conventional commit message. Tell me what you committed.")))
            }
        } header: {
            HStack {
                Label { Text(verbatim:repository.branch.isEmpty ? String(localized:"No branch") : repository.branch) } icon: { Image(systemName:"arrow.triangle.branch") }
                Spacer()
                if repository.ahead > 0 { Text("↑\(repository.ahead)").monospacedDigit() }
                if repository.behind > 0 { Text("↓\(repository.behind)").monospacedDigit() }
            }.textCase(nil)
        } footer: {
            if !repository.userEmail.isEmpty { Text("Commits as \(repository.userName) <\(repository.userEmail)>") }
        }
        if repository.upstream != nil || repository.remote != nil {
            Section {
                Button("Pull",systemImage:"arrow.down.circle") { Task { await remote("pull --ff-only",title:String(localized:"Pulling")) } }
                Button(repository.upstream == nil ? "Publish Branch" : "Push",systemImage:"arrow.up.circle") {
                    Task { await remote(repository.upstream == nil ? "push -u origin HEAD" : "push",title:String(localized:"Pushing")) }
                }
            } footer: { Text("HTTPS remotes sign in with this project’s GITHUB_TOKEN or GH_TOKEN secret, if you’ve added one.") }
            .disabled(working != nil)
            Section {
                NavigationLink {
                    PullRequestsView(book:book,folder:folder,branch:repository.branch) {
                        await remote(repository.upstream == nil ? "push -u origin HEAD" : "push",title:String(localized:"Pushing"))
                    }
                } label: { Label("Pull Requests",systemImage:"arrow.triangle.pull") }
            } footer: { Text("For GitHub repositories: create, review and merge pull requests with the GITHUB_TOKEN secret.") }
        }
        if !staged.isEmpty {
            Section {
                ForEach(staged) { change in changeRow(change,staged:true) }
            } header: {
                HStack { Text("Staged"); Spacer(); Button("Unstage All") { Task { await run(String(localized:"Unstaging"),"git restore --staged -- .") } }.font(.footnote) }
            }
        }
        if !unstaged.isEmpty {
            Section {
                ForEach(unstaged) { change in changeRow(change,staged:false) }
            } header: {
                HStack { Text("Changes"); Spacer(); Button("Stage All") { Task { await run(String(localized:"Staging"),"git add -A") } }.font(.footnote) }
            }
        }
        if repository.changes.isEmpty {
            Section { Label("No changes since the last commit.",systemImage:"checkmark.seal").foregroundStyle(.secondary) }
        }
        if !repository.history.isEmpty {
            Section("History") {
                ForEach(repository.history) { commit in
                    VStack(alignment:.leading,spacing:2) {
                        Text(verbatim:commit.subject).lineLimit(2)
                        Text(verbatim:commit.hash + " · " + commit.author + " · " + commit.when).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .contextMenu { Button("Copy Hash",systemImage:"doc.on.doc") { UIPasteboard.general.string = commit.hash } }
                }
            }
        }
    }

    private var branchMenu: some View {
        Menu {
            Section("Switch Branch") {
                ForEach(repository.branches,id:\.self) { name in
                    Button { Task { await run(String(localized:"Switching branch"),"git switch \(Shell.quote(name))") } } label: {
                        Label(name,systemImage:name == repository.branch ? "checkmark" : "arrow.triangle.branch")
                    }.disabled(name == repository.branch)
                }
            }
            Button("New Branch…",systemImage:"plus") { branchName = ""; newBranch = true }
            Button("Git Identity…",systemImage:"person.crop.circle") { identity = true }
        } label: { Label("Branches",systemImage:"arrow.triangle.branch") }
    }

    private func changeRow(_ change:GitRepository.Change,staged:Bool) -> some View {
        NavigationLink {
            GitDiffView(book:book,change:change,staged:staged)
        } label: { ChangedFileLabel(change:change,staged:staged) }
        .swipeActions(edge:.leading,allowsFullSwipe:true) {
            if staged { Button("Unstage",systemImage:"minus") { Task { await run(String(localized:"Unstaging"),"git restore --staged -- \(change.unstagePaths)") } }.tint(.orange) }
            else { Button("Stage",systemImage:"plus") { Task { await run(String(localized:"Staging"),"git add -- \(Shell.quote(change.path))") } }.tint(.green) }
        }
        .swipeActions(edge:.trailing) {
            if !staged { Button("Discard",systemImage:"arrow.uturn.backward") { discarding = change }.tint(.red) }
        }
        .contextMenu {
            if staged { Button("Unstage",systemImage:"minus.circle") { Task { await run(String(localized:"Unstaging"),"git restore --staged -- \(change.unstagePaths)") } } }
            else { Button("Stage",systemImage:"plus.circle") { Task { await run(String(localized:"Staging"),"git add -- \(Shell.quote(change.path))") } } }
            Button("Copy Path",systemImage:"doc.on.doc") { UIPasteboard.general.string = change.path }
            if !staged { Button("Discard Changes…",systemImage:"arrow.uturn.backward",role:.destructive) { discarding = change } }
        }
    }

    // MARK: Commands

    private static let gitEnvironment = ["GIT_LITERAL_PATHSPECS":"1","GIT_TERMINAL_PROMPT":"0","GIT_PAGER":"cat","PAGER":"cat","GIT_EDITOR":"true"]

    private func load() async {
        if repository == GitRepository() { state = .loading }
        let script = """
        command -v git >/dev/null 2>&1 || { printf NOGIT; exit 0; }
        git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { printf NOREPO; exit 0; }
        printf 'READY\\034'
        git status --porcelain=v1 -z --branch --untracked-files=all; printf '\\034'
        git log -n 40 --pretty=format:'%h%x1f%s%x1f%an%x1f%cr%x1d' 2>/dev/null; printf '\\034'
        git branch --format='%(refname:short)' 2>/dev/null; printf '\\034'
        git config user.name; printf '\\034'
        git config user.email; printf '\\034'
        git remote 2>/dev/null | head -n 1
        """
        do {
            let result = try await book.rpc.run(script,in:folder,environment:Self.gitEnvironment,timeout:60)
            let text = result.output
            if text.hasPrefix("NOGIT") { state = .noGit; return }
            if text.hasPrefix("NOREPO") { state = .notRepository; return }
            guard text.hasPrefix("READY") else {
                state = .failed(text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? String(localized:"Git didn’t answer.") : text)
                return
            }
            let parts = text.dropFirst("READY\u{1C}".count).components(separatedBy:"\u{1C}")
            func part(_ index:Int) -> String { index < parts.count ? parts[index] : "" }
            let status = GitRepository.parseStatus(part(0))
            var next = GitRepository()
            next.branch = status.branch; next.upstream = status.upstream; next.ahead = status.ahead; next.behind = status.behind
            next.changes = status.changes
            next.history = part(1).components(separatedBy:"\u{1D}").compactMap { record in
                let fields = record.trimmingCharacters(in:.newlines).components(separatedBy:"\u{1F}")
                return fields.count == 4 ? GitRepository.Commit(hash:fields[0],subject:fields[1],author:fields[2],when:fields[3]) : nil
            }
            next.branches = part(2).split(separator:"\n").map(String.init).filter { !$0.isEmpty }
            next.userName = part(3).trimmingCharacters(in:.whitespacesAndNewlines)
            next.userEmail = part(4).trimmingCharacters(in:.whitespacesAndNewlines)
            let remote = part(5).trimmingCharacters(in:.whitespacesAndNewlines)
            next.remote = remote.isEmpty ? nil : remote
            repository = next
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Runs a git command in the working folder, then reloads. Shows the output when it fails, or when asked.
    @discardableResult
    private func run(_ title:String,_ command:String,timeout:TimeInterval = 120,showOutput:Bool = false) async -> Bool {
        working = title
        defer { working = nil }
        do {
            let result = try await book.rpc.run(command,in:folder,environment:Self.gitEnvironment,timeout:timeout)
            if !result.succeeded || showOutput {
                outputTitle = result.succeeded ? title : String(localized:"\(title) Didn’t Work")
                output = result.output.isEmpty ? String(localized:"Exit status \(result.status)") : result.output
            }
            if result.succeeded { done += 1 }
            await load()
            return result.succeeded
        } catch {
            outputTitle = String(localized:"\(title) Didn’t Work"); output = error.localizedDescription
            return false
        }
    }

    /// Push and pull: HTTPS remotes get a credential helper that answers with the project's GITHUB_TOKEN secret.
    @discardableResult
    private func remote(_ arguments:String,title:String) async -> Bool {
        await run(title,"git " + GitRepository.credentialOptions + " " + arguments,timeout:300)
    }

    private func clone(_ url:String,name:String) async {
        working = String(localized:"Cloning")
        defer { working = nil }
        do {
            // Private HTTPS repositories sign in with the same helper as push and pull (All Projects secrets).
            let command:String = "git " + GitRepository.credentialOptions + " clone --progress -- " + Shell.quote(url) + " " + Shell.quote(name)
            let result = try await book.rpc.run(command,in:nil,environment:Self.gitEnvironment,timeout:900)
            guard result.succeeded else {
                outputTitle = String(localized:"Cloning Didn’t Work"); output = result.output
                return
            }
            done += 1
            let folder = book.rpc.workspace.documents.appendingPathComponent(name,isDirectory:true)
            book.rpc.editFolders { try $0.add(folder) }
        } catch {
            outputTitle = String(localized:"Cloning Didn’t Work"); output = error.localizedDescription
        }
    }
}

/// A changed file's diff, from git.
private struct GitDiffView: View {
    @Bindable var book: Notebook
    let change: GitRepository.Change
    let staged: Bool
    @State private var rows: [LineDiff.Row] = []
    @State private var counts = (added:0,removed:0)
    @State private var note: String?
    @State private var loaded = false
    var body: some View {
        ScrollView([.vertical]) {
            VStack(alignment:.leading,spacing:8) {
                if loaded && rows.isEmpty {
                    Text(verbatim:note ?? String(localized:"No line changes to show.")).foregroundStyle(.secondary).padding()
                } else if !rows.isEmpty {
                    HStack(spacing:PocketSpacing.small) {
                        DiffCounts(added:counts.added,removed:counts.removed)
                    }.padding(.horizontal)
                    LazyVStack(alignment:.leading,spacing:0) { ForEach(rows.prefix(3000)) { DiffRow(row:$0) } }
                }
            }.padding(.vertical)
        }
        .overlay { if !loaded { ProgressView() } }
        .navigationTitle(change.name).navigationBarTitleDisplayMode(.inline)
        .task {
            let path = Shell.quote(change.path)
            let command = change.untracked ? "git diff --no-color --no-ext-diff --no-index -- /dev/null \(path)"
                : "git diff --no-color --no-ext-diff \(staged ? "--cached " : "")-- \(path)"
            do {
                let result = try await book.rpc.run(command,in:book.currentFolder,environment:["GIT_PAGER":"cat","GIT_LITERAL_PATHSPECS":"1"],timeout:60)
                let parsed = GitRepository.diffRows(result.output)
                rows = parsed.rows; counts = (parsed.added,parsed.removed)
                if parsed.binary { note = String(localized:"This is a binary file, so there’s no line-by-line view.") }
            } catch { note = error.localizedDescription }
            loaded = true
        }
    }
}

private struct CommandOutputView: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView([.vertical,.horizontal]) {
                Text(verbatim:text).font(.footnote.monospaced()).textSelection(.enabled).padding()
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.topBarTrailing) { SheetClose { dismiss() } }
                ToolbarItem(placement:.secondaryAction) { Button("Copy",systemImage:"doc.on.doc") { UIPasteboard.general.string = text } }
            }
        }
        .presentationDetents([.medium,.large])
    }
}

private struct GitIdentityView: View {
    @State var name: String
    @State var email: String
    let save: (String,String) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name",text:$name).textContentType(.name)
                    TextField("Email",text:$email).textContentType(.emailAddress).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: {
                    Text("Recorded in every commit you make here. To keep your address private on GitHub, use the noreply address from GitHub’s email settings.")
                }
            }
            .navigationTitle("Git Identity").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Save") { save(name.trimmingCharacters(in:.whitespaces),email.trimmingCharacters(in:.whitespaces)); dismiss() }
                        .disabled(name.trimmingCharacters(in:.whitespaces).isEmpty || !email.contains("@"))
                }
            }
        }
    }
}

private struct GitCloneView: View {
    let clone: (String,String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var name = ""
    @State private var edited = false
    private var suggested: String {
        let last = url.trimmingCharacters(in:.whitespaces).split(separator:"/").last.map(String.init) ?? ""
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }
    private var valid: Bool {
        let folder = name.trimmingCharacters(in:.whitespaces)
        return url.contains("://") || url.contains("@") ? !folder.isEmpty && !folder.contains("/") && !folder.hasPrefix(".") : false
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://github.com/owner/repository.git",text:$url).keyboardType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onChange(of:url) { if !edited { name = suggested } }
                    TextField("Folder Name",text:$name).autocorrectionDisabled()
                        .onChange(of:name) { if name != suggested { edited = true } }
                } footer: { Text("Private HTTPS repositories sign in with a GITHUB_TOKEN or GH_TOKEN secret set for All Projects.") }
            }
            .navigationTitle("Clone Repository").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Clone") { clone(url.trimmingCharacters(in:.whitespaces),name.trimmingCharacters(in:.whitespaces)); dismiss() }.disabled(!valid)
                }
            }
        }
    }
}
