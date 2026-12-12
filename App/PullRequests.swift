import SwiftUI

/// A repository on GitHub, from a remote URL such as https://github.com/owner/repo.git or git@github.com:owner/repo.git.
struct GitHubRepository: Hashable {
    let owner: String
    let name: String
    static func parse(_ remote:String) -> GitHubRepository? {
        var text = remote.trimmingCharacters(in:.whitespacesAndNewlines)
        for prefix in ["git@github.com:","ssh://git@github.com/","git://github.com/"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
            return fromPath(text)
        }
        guard let url = URLComponents(string:text), url.scheme == "https" || url.scheme == "http",
              url.host?.lowercased() == "github.com" else { return nil }
        return fromPath(String(url.path.drop { $0 == "/" }))
    }
    private static func fromPath(_ path:String) -> GitHubRepository? {
        var parts = path.split(separator:"/").map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[1].hasSuffix(".git") { parts[1] = String(parts[1].dropLast(4)) }
        guard parts.allSatisfy({ name in
            !name.isEmpty && name != "." && name != ".." && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
        }) else { return nil }
        return GitHubRepository(owner:parts[0],name:parts[1])
    }
}

struct PullRequest: Decodable, Identifiable, Hashable {
    struct Ref: Decodable, Hashable {
        let repo: Repository?
        struct Repository:Decodable,Hashable { let fullName:String }
        let ref: String
        let sha: String
    }
    struct User: Decodable, Hashable { let login: String }
    let number: Int
    let title: String
    let htmlUrl: URL
    let state: String
    let draft: Bool?
    let user: User?
    let head: Ref
    let base: Ref
    let body: String?
    let mergeable: Bool?
    let mergeableState: String?
    let merged: Bool?
    var id: Int { number }
}

/// The checks on a commit, counted by outcome.
struct CheckSummary: Equatable {
    var passed = 0
    var failed: [String] = []
    var running = 0
    var total: Int { passed + failed.count + running }
}

/// GitHub's REST API, signed in with the project's GITHUB_TOKEN secret.
struct GitHubClient {
    let token: String
    let repository: GitHubRepository

    /// The GITHUB_TOKEN (or GH_TOKEN) secret for this folder, or for every project.
    static func token(for folder:UUID?) -> String? {
        let own = ProjectSecrets.load(folder,everyProject:false), shared = ProjectSecrets.load(nil,everyProject:true)
        for name in ["GITHUB_TOKEN","GH_TOKEN"] {
            if let value = own[name] ?? shared[name], !value.isEmpty { return value }
        }
        return nil
    }

    private struct Failure: Decodable { let message: String }
    private var base: String { "https://api.github.com/repos/" + repository.owner + "/" + repository.name }

    private func send(_ method:String,_ path:String,body:[String:Any]? = nil) async throws -> Data {
        guard let url = URL(string:base + path) else { throw PocketError(String(localized:"That repository address isn’t valid.")) }
        var request = URLRequest(url:url,timeoutInterval:30)
        request.httpMethod = method
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        request.setValue("application/vnd.github+json",forHTTPHeaderField:"Accept")
        request.setValue("2022-11-28",forHTTPHeaderField:"X-GitHub-Api-Version")
        request.setValue("PocketPi",forHTTPHeaderField:"User-Agent")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject:body)
            request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let (data,response) = try await URLSession.shared.data(for:request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(Failure.self,from:data))?.message ?? HTTPURLResponse.localizedString(forStatusCode:status)
            if status == 401 { throw PocketError(String(localized:"GitHub didn’t accept the GITHUB_TOKEN secret. Check that it hasn’t expired.")) }
            if status == 404 { throw PocketError(String(localized:"GitHub couldn’t find this repository with the GITHUB_TOKEN secret. The token needs access to it.")) }
            throw PocketError(message)
        }
        return data
    }
    private func decode<T:Decodable>(_ type:T.Type,_ data:Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type,from:data)
    }

    func openPullRequests() async throws -> [PullRequest] {
        try decode([PullRequest].self,try await send("GET","/pulls?state=open&per_page=50"))
    }
    func pullRequest(_ number:Int) async throws -> PullRequest {
        try decode(PullRequest.self,try await send("GET","/pulls/" + String(number)))
    }
    func defaultBranch() async throws -> String {
        let data = try await send("GET","")
        return ((try? JSONSerialization.jsonObject(with:data)) as? [String:Any])?["default_branch"] as? String ?? "main"
    }
    func create(title:String,body:String,head:String,base:String,draft:Bool) async throws -> PullRequest {
        try decode(PullRequest.self,try await send("POST","/pulls",body:["title":title,"body":body,"head":head,"base":base,"draft":draft]))
    }
    func merge(_ number:Int,method:String,sha:String) async throws {
        let data = try await send("PUT","/pulls/" + String(number) + "/merge",body:["merge_method":method,"sha":sha])
        let response = try JSONSerialization.jsonObject(with:data) as? [String:Any]
        guard response?["merged"] as? Bool == true else {
            throw PocketError(response?["message"] as? String ?? "GitHub didn’t merge this pull request.")
        }
    }
    func checks(_ sha:String) async throws -> CheckSummary {
        let data = try await send("GET","/commits/" + sha + "/check-runs?per_page=100")
        let runs = ((try? JSONSerialization.jsonObject(with:data)) as? [String:Any])?["check_runs"] as? [[String:Any]] ?? []
        var summary = CheckSummary()
        for run in runs {
            let name = run["name"] as? String ?? ""
            if run["status"] as? String != "completed" { summary.running += 1; continue }
            switch run["conclusion"] as? String ?? "" {
            case "success", "neutral", "skipped": summary.passed += 1
            default: summary.failed.append(name)
            }
        }
        return summary
    }
    /// Each reviewer's latest decision: APPROVED or CHANGES_REQUESTED.
    func reviews(_ number:Int) async throws -> [String:String] {
        let data = try await send("GET","/pulls/" + String(number) + "/reviews?per_page=100")
        let list = (try? JSONSerialization.jsonObject(with:data)) as? [[String:Any]] ?? []
        var latest:[String:String] = [:]
        for review in list {
            guard let login = (review["user"] as? [String:Any])?["login"] as? String, let state = review["state"] as? String,
                  ["APPROVED","CHANGES_REQUESTED"].contains(state) else { continue }
            latest[login] = state
        }
        return latest
    }
}

/// Source Control → Pull Requests: this branch's pull request, the repository's open ones, and creating one.
struct PullRequestsView: View {
    @Bindable var book: Notebook
    let folder: UUID?
    let branch: String
    /// Pushes the current branch; true when it worked.
    let publish: () async -> Bool
    @State private var repository: GitHubRepository?
    @State private var client: GitHubClient?
    @State private var pulls: [PullRequest] = []
    @State private var defaultBranch = "main"
    @State private var loading = true
    @State private var problem: String?
    @State private var creating = false

    @State private var loadID = UUID()
    private var mine: PullRequest? {
        guard let repository else { return nil }
        let origin = (repository.owner + "/" + repository.name).lowercased()
        return pulls.first { $0.head.ref == branch && $0.head.repo?.fullName.lowercased() == origin }
    }

    var body: some View {
        List {
            if loading {
                LoadingRow("Loading pull requests…")
            } else if let problem {
                Section { IssueLabel(problem); Button("Try Again") { Task { await load() } } }
            } else if let client {
                Section {
                    if let mine {
                        NavigationLink { PullRequestDetail(book:book,pull:mine,client:client,changed:{ Task { await load() } }) } label: { row(mine) }
                    } else if branch == defaultBranch {
                        Text("You’re on \(defaultBranch). Switch to or create another branch to open a pull request from it.").foregroundStyle(.secondary)
                    } else {
                        Button("Create Pull Request…",systemImage:"arrow.triangle.pull") { creating = true }
                    }
                } header: { Text(verbatim:branch) }
                Section("Open Pull Requests") {
                    if pulls.isEmpty { PlaceholderRow("No open pull requests.") }
                    ForEach(pulls) { pull in
                        NavigationLink { PullRequestDetail(book:book,pull:pull,client:client,changed:{ Task { await load() } }) } label: { row(pull) }
                    }
                }
            }
        }
        .navigationTitle(repository.map { $0.owner + "/" + $0.name } ?? String(localized:"Pull Requests"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented:$creating) {
            if let client {
                CreatePullRequestView(book:book,folder:folder,branch:branch,base:defaultBranch,client:client,publish:publish) { created in
                    pulls.insert(created,at:0)
                }
            }
        }
    }

    private func row(_ pull:PullRequest) -> some View {
        VStack(alignment:.leading,spacing:2) {
            HStack(alignment:.firstTextBaseline) {
                Text(verbatim:"#\(pull.number)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Text(verbatim:pull.title).lineLimit(2)
            }
            Text(verbatim:[pull.user?.login,pull.head.ref + " → " + pull.base.ref,pull.draft == true ? String(localized:"Draft") : nil]
                .compactMap { $0 }.joined(separator:" · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func load() async {
        let id = UUID()
        loadID = id
        loading = pulls.isEmpty; problem = nil
        defer { if loadID == id { loading = false } }
        let remote = try? await book.rpc.run("git remote get-url origin",in:folder,environment:["GIT_PAGER":"cat"],timeout:30)
        guard loadID == id, !Task.isCancelled else { return }
        guard remote?.succeeded == true, let url = remote?.output.trimmingCharacters(in:.whitespacesAndNewlines), let found = GitHubRepository.parse(url) else {
            problem = String(localized:"This repository’s origin isn’t on GitHub."); return
        }
        if repository != found { pulls = []; client = nil; loading = true }
        repository = found
        guard let token = GitHubClient.token(for:folder) else {
            problem = String(localized:"Add a GITHUB_TOKEN secret (in Folders → Secrets) with access to this repository’s pull requests."); return
        }
        let next = GitHubClient(token:token,repository:found)
        client = next
        do {
            async let list = next.openPullRequests()
            async let main = next.defaultBranch()
            let rows = try await list
            let target = (try? await main) ?? "main"
            guard id == loadID, !Task.isCancelled else { return }
            pulls = rows
            defaultBranch = target
        } catch { if id == loadID { problem = error.localizedDescription } }
    }
}

private struct CreatePullRequestView: View {
    @Bindable var book: Notebook
    let folder: UUID?
    let branch: String
    @State var base: String
    let client: GitHubClient
    let publish: () async -> Bool
    let created: (PullRequest) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var title = ""
    @State private var details = ""
    @State private var draft = false
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Title",text:$title,axis:.vertical) }
                Section("Description") { TextEditor(text:$details).frame(minHeight:120) }
                Section {
                    LabeledContent("From") { Text(verbatim:branch).font(.callout.monospaced()) }
                    LabeledContent("Into") {
                        TextField("Base branch",text:$base).multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().font(.callout.monospaced())
                    }
                    Toggle("Draft",isOn:$draft)
                } footer: { Text("PocketPi pushes \(branch) first, then opens the pull request on GitHub.") }
                if let problem { Section { IssueLabel(problem) } }
            }
            .navigationTitle("New Pull Request").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Create") { Task { await create() } }
                            .disabled(title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || base.isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(working)
            .task {
                // The latest commit's subject and body make a good start.
                guard title.isEmpty, let log = try? await book.rpc.run("git log -1 --format=%s%x1f%b",in:folder,environment:["GIT_PAGER":"cat"],timeout:30) else { return }
                let parts = log.output.components(separatedBy:"\u{1F}")
                title = parts.first?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
                if parts.count > 1 { details = parts[1].trimmingCharacters(in:.whitespacesAndNewlines) }
            }
        }
    }

    private func create() async {
        working = true; problem = nil
        defer { working = false }
        guard await publish() else { problem = String(localized:"The branch couldn’t be pushed. Check the GITHUB_TOKEN secret and try again."); return }
        do {
            let pull = try await client.create(title:title.trimmingCharacters(in:.whitespacesAndNewlines),body:details,head:branch,base:base,draft:draft)
            created(pull)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

private struct PullRequestDetail: View {
    @Bindable var book: Notebook
    @State var pull: PullRequest
    let client: GitHubClient
    let changed: () -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var checks: CheckSummary?
    @State private var reviews: [String:String] = [:]
    @State private var problem: String?
    @State private var method = "squash"
    @State private var confirmMerge = false
    @State private var merging = false
    @State private var merged = 0

    var body: some View {
        List {
            Section {
                Text(verbatim:pull.title).font(.headline)
                Text(verbatim:"#\(pull.number) · " + pull.head.ref + " → " + pull.base.ref).font(.caption.monospaced()).foregroundStyle(.secondary)
                if let body = pull.body, !body.isEmpty { Text(verbatim:body).font(.callout).lineLimit(12) }
            }
            Section("Checks") {
                if let checks {
                    if checks.total == 0 { PlaceholderRow("No checks on the latest commit.") }
                    if checks.passed > 0 { StatusLabel(String(localized:"\(checks.passed) Passed"),status:.success) }
                    if checks.running > 0 { StatusLabel(String(localized:"\(checks.running) Running"),status:.running) }
                    ForEach(checks.failed,id:\.self) { name in StatusLabel(name,status:.failure) }
                    if !checks.failed.isEmpty {
                        Button("Ask Pi to Fix the Failing Checks",systemImage:"bubble.left") {
                            AppRoutes.shared.append(.draft(String(localized:"Pull request #\(pull.number) (\(pull.title)) on branch \(pull.head.ref) has failing checks: \(checks.failed.joined(separator:", ")). Find out why they fail, fix the problems on that branch, run what you can locally, and commit.")))
                            dismiss()
                        }
                    }
                } else { StatusLabel(String(localized:"Checking…"),status:.running) }
            }
            Section("Reviews") {
                if reviews.isEmpty { PlaceholderRow("No reviews yet.") }
                ForEach(reviews.keys.sorted(),id:\.self) { login in
                    let approved = reviews[login] == "APPROVED"
                    StatusLabel(approved ? String(localized:"\(login) approved") : String(localized:"\(login) requested changes"),
                                status:approved ? .success : .warning)
                }
                Button("Ask Pi to Review",systemImage:"text.magnifyingglass") {
                    AppRoutes.shared.append(.draft(String(localized:"Review pull request #\(pull.number) (\(pull.title)): fetch it with git fetch origin pull/\(pull.number)/head, compare it with \(pull.base.ref), and point out bugs, risky changes and anything missing, most important first.")))
                    dismiss()
                }
            }
            if let problem { Section { IssueLabel(problem) } }
            Section {
                if pull.merged == true {
                    StatusLabel(String(localized:"Merged"),status:.success)
                } else {
                    Picker("Merge Method",selection:$method) {
                        Text("Squash and Merge").tag("squash")
                        Text("Merge Commit").tag("merge")
                        Text("Rebase and Merge").tag("rebase")
                    }
                    Button("Merge Pull Request",systemImage:"arrow.triangle.merge") { reviewedSHA = pull.head.sha; confirmMerge = true }
                        .disabled(merging || pull.draft == true || pull.mergeable == false)
                    if pull.mergeable == false { Text("GitHub says this branch has conflicts with \(pull.base.ref).").font(.footnote).foregroundStyle(.secondary) }
                }
                Button("Open on GitHub",systemImage:"safari") { openURL(pull.htmlUrl) }
            }
        }
        .navigationTitle("#\(pull.number)").navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog("Merge #\(pull.number) into \(pull.base.ref)?",isPresented:$confirmMerge,titleVisibility:.visible) {
            Button("Merge") { Task { await merge() } }
        }
        .haptic(.success,trigger:merged)
    }

    @State private var refreshID = UUID()
    @State private var reviewedSHA = ""
    private func refresh() async {
        let id = UUID()
        refreshID = id
        problem = nil
        let client = client
        do {
            let fresh = try await client.pullRequest(pull.number)
            guard refreshID == id, !Task.isCancelled else { return }
            pull = fresh
            let sha = pull.head.sha, number = pull.number
            async let summary = client.checks(sha)
            async let latest = client.reviews(number)
            let results = try await summary
            let feedback = (try? await latest) ?? [:]
            guard refreshID == id, !Task.isCancelled else { return }
            checks = results
            reviews = feedback
        } catch { if refreshID == id { problem = error.localizedDescription } }
    }

    private func merge() async {
        guard !merging, reviewedSHA == pull.head.sha else { problem = "Check the updated pull request before merging."; return }
        merging = true; problem = nil
        defer { merging = false }
        do {
            try await client.merge(pull.number,method:method,sha:reviewedSHA)
            merged += 1
            await refresh()
            changed()
        } catch { problem = error.localizedDescription }
    }
}
