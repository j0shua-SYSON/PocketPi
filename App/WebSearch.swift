import SwiftUI

enum SearchEngine:String,Codable,CaseIterable {
    case wiby = "Wiby", brave = "Brave Search", searxng = "SearXNG", off = "Off"
}

struct SearchConfiguration:Codable,Equatable {
    var engine:SearchEngine = .wiby
    var server = ""
    var key = ""
    private static var file:URL { Workspace().support.appendingPathComponent("WebSearch.json") }
    static func load() throws -> Self {
        guard FileManager.default.fileExists(atPath:file.path) else { return Self() }
        return try JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
    }
    func save() throws {
        if engine == .brave && key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { throw PocketError("Enter your Brave Search API key.") }
        if engine == .searxng { _ = try instance() }
        try FileManager.default.createDirectory(at:Self.file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(self).write(to:Self.file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
    func instance() throws -> URL {
        guard let url = URL(string:server.trimmingCharacters(in:.whitespacesAndNewlines)), ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw PocketError("Enter the HTTP or HTTPS address of your SearXNG instance.")
        }
        return url.lastPathComponent == "search" ? url : url.appendingPathComponent("search")
    }
}

private final class SearchRedirects:NSObject,URLSessionTaskDelegate,@unchecked Sendable {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,
                    newRequest request:URLRequest,completionHandler:@escaping (URLRequest?) -> Void) {
        guard let source = task.originalRequest?.url, let target = request.url,
              source.scheme == target.scheme, source.host == target.host, source.port == target.port else { completionHandler(nil); return }
        completionHandler(request)
    }
}

enum WebSearch {
    struct Hit:Identifiable,Decodable {
        let title:String
        let url:String
        let snippet:String
        var id:String { url }
    }
    struct Page:Decodable {
        let provider:String
        let query:String
        let results:[Hit]
        var record:[String:Any] {
            ["provider":provider,"query":query,"results":results.map { ["title":$0.title,"url":$0.url,"snippet":$0.snippet] }]
        }
    }
    static func lookup(_ input:String,limit requested:Int = 5) async throws -> Page {
        let query = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 600 else { throw PocketError("Enter a search query of 1–600 characters.") }
        let count = max(1,min(10,requested))
        let config = try SearchConfiguration.load()
        let endpoint:URL
        var parameters = [URLQueryItem(name:"q",value:query)]
        switch config.engine {
        case .off: throw PocketError("Web search is turned off in Settings.")
        case .wiby: endpoint = URL(string:"https://wiby.me/json/")!
        case .brave:
            endpoint = URL(string:"https://api.search.brave.com/res/v1/web/search")!
            parameters += [.init(name:"count",value:String(count)),.init(name:"text_decorations",value:"false")]
        case .searxng:
            endpoint = try config.instance()
            parameters.append(.init(name:"format",value:"json"))
        }
        guard var components = URLComponents(url:endpoint,resolvingAgainstBaseURL:false) else { throw PocketError("Invalid search endpoint.") }
        components.queryItems = parameters
        guard let url = components.url else { throw PocketError("Invalid search query.") }
        var request = URLRequest(url:url,timeoutInterval:20)
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        if config.engine == .brave { request.setValue(config.key,forHTTPHeaderField:"X-Subscription-Token") }
        let options = URLSessionConfiguration.ephemeral
        options.httpShouldSetCookies = false; options.httpCookieStorage = nil
        options.urlCredentialStorage = nil; options.urlCache = nil
        options.timeoutIntervalForResource = 24
        let session = URLSession(configuration:options,delegate:SearchRedirects(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(for:request)
        guard let http = response as? HTTPURLResponse else { throw PocketError("The search service did not respond.") }
        guard (200..<300).contains(http.statusCode) else { throw PocketError("\(config.engine.rawValue) returned HTTP \(http.statusCode). Check the service and its settings.") }
        let limit = 2 * 1024 * 1024
        guard response.expectedContentLength <= Int64(limit) else { throw PocketError("The search response is too large.") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw PocketError("The search response is too large.") }
            data.append(byte)
        }
        let json = try JSONSerialization.jsonObject(with:data)
        let root = json as? [String:Any]
        let array: [[String:Any]]?
        switch config.engine {
        case .wiby: array = json as? [[String:Any]]
        case .brave: array = (root?["web"] as? [String:Any])?["results"] as? [[String:Any]] ?? (root?["query"] != nil ? [] : nil)
        case .searxng: array = root?["results"] as? [[String:Any]]
        case .off: array = nil
        }
        guard let array else { throw PocketError("The search service returned an unexpected response. SearXNG instances must allow JSON output.") }
        var seen = Set<String>()
        var results = [Hit]()
        for item in array {
            guard let address = (item["url"] ?? item["URL"]) as? String, let link = URL(string:address),
                  ["http","https"].contains(link.scheme?.lowercased() ?? ""), link.host != nil, seen.insert(address).inserted else { continue }
            let title = (item["title"] ?? item["Title"]) as? String ?? address
            let snippet = (item["description"] ?? item["content"] ?? item["Snippet"] ?? item["Description"]) as? String ?? ""
            results.append(Hit(title:String(title.prefix(240)),url:address,snippet:String(snippet.prefix(700))))
            if results.count == count { break }
        }
        return Page(provider:config.engine.rawValue,query:query,results:results)
    }
}

struct WebSearchPanel:View {
    let insert:(URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var submission:UUID?
    @State private var page:WebSearch.Page?
    @State private var searching = false
    @State private var issue = ""
    @FocusState private var focused:Bool
    var body:some View {
        NavigationStack {
            List {
                HStack {
                    Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search the web",text:$query).focused($focused).submitLabel(.search).onSubmit(start)
                    Button("Search",systemImage:"arrow.right.circle.fill",action:start).labelStyle(.iconOnly)
                        .buttonStyle(.borderless).disabled(query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
                if searching { ProgressView("Searching…") }
                else if !issue.isEmpty { Text(issue).foregroundStyle(.secondary) }
                else if let page {
                    if page.results.isEmpty { ContentUnavailableView.search(text:page.query) }
                    else {
                        Section(page.provider) {
                            ForEach(page.results) { hit in
                                if let link = URL(string:hit.url) {
                                    Button { insert(link) } label: {
                                        VStack(alignment:.leading,spacing:4) {
                                            Text(link.host ?? hit.url).font(.caption).foregroundStyle(.secondary)
                                            Text(hit.title).font(.headline).foregroundStyle(.primary)
                                            if !hit.snippet.isEmpty { Text(hit.snippet).font(.footnote).foregroundStyle(.secondary).lineLimit(3) }
                                        }
                                    }.accessibilityHint("Adds the link to your draft")
                                     .accessibilityLabel(hit.title)
                                     .contextMenu { Button("Copy link",systemImage:"link") { UIPasteboard.general.url = link } }
                                }
                            }
                        }
                    }
                }
            }.navigationTitle("Web search").navigationBarTitleDisplayMode(.inline)
             .toolbar { Button("Done") { dismiss() } }
             .onAppear { focused = true }
             .task(id:submission) {
                 guard submission != nil else { return }
                 do {
                     let result = try await WebSearch.lookup(query)
                     try Task.checkCancellation()
                     page = result; searching = false
                 } catch { if !Task.isCancelled { issue = error.localizedDescription; searching = false } }
             }
        }
    }
    private func start() {
        guard !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        focused = false; issue = ""; searching = true; submission = UUID()
    }
}

struct SearchSettingsView:View {
    @Binding var hasUnsavedChanges:Bool
    @Environment(\.dismiss) private var dismiss
    @State private var config = SearchConfiguration()
    @State private var original:SearchConfiguration?
    @State private var typedKey = ""
    @State private var issue = ""
    @State private var confirmDiscard = false
    private var modified:Bool {
        guard let original else { return false }
        return config != original || !typedKey.isEmpty
    }
    var body:some View {
        Form {
            Section {
                Picker("Service",selection:$config.engine) { ForEach(SearchEngine.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
                if config.engine == .searxng { TextField("Instance address",text:$config.server).keyboardType(.URL) }
                if config.engine == .brave { SecureField(config.key.isEmpty ? "API key" : "Replacement API key",text:$typedKey) }
            } footer: {
                switch config.engine {
                case .wiby: Text("Pi sends search terms to Wiby’s independent-web index. No API key is required.")
                case .brave: Text("Brave receives the query and uses your Search API subscription.")
                case .searxng: Text("Queries go to your SearXNG instance. Enable JSON results on that server.")
                case .off: Text("Pi cannot send web search queries while this is off.")
                }
            }.disabled(original == nil)
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
            if original == nil && !issue.isEmpty { Button("Retry",action:load) }
        }.autocorrectionDisabled().textInputAutocapitalization(.never)
         .navigationTitle("Web search").navigationBarTitleDisplayMode(.inline)
         .navigationBarBackButtonHidden(modified)
         .onAppear { if original == nil { load() } }
         .onChange(of:modified,initial:true) { hasUnsavedChanges = modified }
         .onDisappear { hasUnsavedChanges = false }
         .toolbar {
             if modified {
                 ToolbarItem(placement:.cancellationAction) {
                     Button("Cancel") { confirmDiscard = true }
                 }
                 ToolbarItem(placement:.confirmationAction) { Button("Save",action:save) }
             }
         }
         .alert("Discard your web search changes?",isPresented:$confirmDiscard) {
             Button("Discard changes",role:.destructive) { dismiss() }
             Button("Keep editing",role:.cancel) {}
         }
    }
    private func load() {
        do {
            config = try .load()
            original = config
            issue = ""
        } catch { issue = error.localizedDescription }
    }
    private func save() {
        do {
            var updated = config
            if !typedKey.isEmpty { updated.key = typedKey.trimmingCharacters(in:.whitespacesAndNewlines) }
            try updated.save()
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
