import SwiftUI

enum SearchEngine:String,Codable,CaseIterable {
    case wiby,brave,searxng,off
    var title:String {
        switch self { case .wiby:"Wiby"; case .brave:"Brave Search"; case .searxng:"SearXNG"; case .off:String(localized:"Off") }
    }
    init(from decoder:Decoder) throws {
        let box = try decoder.singleValueContainer(), value = try box.decode(String.self)
        let legacy = ["Wiby":Self.wiby,"Brave Search":.brave,"SearXNG":.searxng,"Off":.off]
        guard let engine = Self(rawValue:value) ?? legacy[value] else { throw DecodingError.dataCorruptedError(in:box,debugDescription:"Unknown search provider.") }
        self = engine
    }
}

struct SearchConfiguration:Codable,Equatable {
    var engine:SearchEngine = .off
    var server = ""
    var key = ""
    static var chosen:Bool { FileManager.default.fileExists(atPath:file.path) }
    private static var file:URL { Workspace().support.appendingPathComponent("WebSearch.json") }
    static func load() throws -> Self {
        guard FileManager.default.fileExists(atPath:file.path) else { return Self() }
        var value = try JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
        if let bytes = try DeviceSecret.get("web-search.brave") { value.key = String(decoding:bytes,as:UTF8.self) }
        else if !value.key.isEmpty { try value.save() }
        return value
    }
    func save() throws {
        if engine == .brave && key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { throw PocketError(String(localized:"Enter your Brave Search API key.")) }
        if engine == .searxng { _ = try instance() }
        try FileManager.default.createDirectory(at:Self.file.deletingLastPathComponent(),withIntermediateDirectories:true)
        var stored = self
        try DeviceSecret.set(key.isEmpty ? nil : Data(key.utf8),account:"web-search.brave")
        stored.key = ""
        try JSONEncoder().encode(stored).write(to:Self.file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        try AgentControls.update { $0.webSearch = engine != .off }
        NotificationCenter.default.post(name:.webSearchChanged,object:nil)
    }
    func resultsURL(for query:String) throws -> URL {
        let base:URL
        switch engine {
        case .off: throw PocketError(String(localized:"Choose a search service in Settings to search from the address bar."))
        case .wiby: base = URL(string:"https://wiby.me/")!
        case .brave: base = URL(string:"https://search.brave.com/search")!
        case .searxng: base = try instance()
        }
        var parts = URLComponents(url:base,resolvingAgainstBaseURL:false)
        parts?.queryItems = [URLQueryItem(name:"q",value:query)]
        guard let url = parts?.url else { throw PocketError(String(localized:"The search address could not be created.")) }
        return url
    }
    func instance() throws -> URL {
        guard let url = try? BrowserAddress.resolve(server), ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw PocketError(String(localized:"Enter the HTTP or HTTPS address of your SearXNG instance."))
        }
        if url.scheme == "http", let host = url.host, !BrowserAddress.isLocal(host) {
            throw PocketError(String(localized:"Use HTTPS for a public search server."))
        }
        return url.lastPathComponent == "search" ? url : url.appendingPathComponent("search")
    }
}

private final class SearchRedirects:NSObject,URLSessionDownloadDelegate,@unchecked Sendable {
    static let maximum: Int64 = 2 * 1024 * 1024
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > Self.maximum || totalBytesExpectedToWrite > Self.maximum { downloadTask.cancel() }
    }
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
    static func plain(_ input:String) -> String {
        let named: [String:String] = ["amp":"&","lt":"<","gt":">","quot":"\"","apos":"'","nbsp":" ","ndash":"–","mdash":"—","hellip":"…","rsquo":"’","lsquo":"‘","rdquo":"”","ldquo":"“"]
        var result = input.replacingOccurrences(of:"</?(?:strong|b|em|mark)>",with:"",options:[.regularExpression,.caseInsensitive])
        guard let re = try? NSRegularExpression(pattern:"&(#(?:x[0-9a-fA-F]+|[0-9]+)|[a-zA-Z]+);") else { return result }
        let source = result as NSString
        for match in re.matches(in:result,range:NSRange(location:0,length:source.length)).reversed() {
            let key = source.substring(with:match.range(at:1))
            var replacement = named[key]
            if key.hasPrefix("#") {
                let hex = key.hasPrefix("#x")
                if let code = UInt32(key.dropFirst(hex ? 2 : 1),radix:hex ? 16 : 10), let scalar = UnicodeScalar(code) { replacement = String(scalar) }
            }
            if let replacement, let range = Range(match.range,in:result) { result.replaceSubrange(range,with:replacement) }
        }
        return result
    }
    struct Page:Decodable {
        let provider:String
        let query:String
        let results:[Hit]
        var record:[String:Any] {
            ["provider":provider,"query":query,"results":results.map { ["title":$0.title,"url":$0.url,"snippet":$0.snippet] }]
        }
    }
    private static let session: URLSession = {
        let options = URLSessionConfiguration.ephemeral
        options.httpShouldSetCookies = false
        options.httpCookieStorage = nil
        options.urlCredentialStorage = nil
        options.urlCache = nil
        options.timeoutIntervalForResource = 24
        return URLSession(configuration: options)
    }()
    static func lookup(_ input:String,limit requested:Int = 5,page:Int = 0,configuration:SearchConfiguration? = nil) async throws -> Page {
        let query = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 600 else { throw PocketError(String(localized:"Enter a search query of 1–600 characters.")) }
        let count = max(1,min(20,requested))
        let config = try configuration ?? SearchConfiguration.load()
        let endpoint:URL
        var parameters = [URLQueryItem(name:"q",value:query)]
        switch config.engine {
        case .off: throw PocketError(String(localized:"Web search is turned off in Settings."))
        case .wiby: endpoint = URL(string:"https://wiby.me/json/")!; parameters.append(.init(name:"p",value:String(page+1)))
        case .brave:
            endpoint = URL(string:"https://api.search.brave.com/res/v1/web/search")!
            parameters += [.init(name:"count",value:String(count)),.init(name:"text_decorations",value:"false"),.init(name:"offset",value:String(min(9,page)))]
        case .searxng:
            endpoint = try config.instance()
            parameters += [.init(name:"format",value:"json"),.init(name:"pageno",value:String(page+1))]
        }
        guard var components = URLComponents(url:endpoint,resolvingAgainstBaseURL:false) else { throw PocketError(String(localized:"Invalid search endpoint.")) }
        components.queryItems = parameters
        guard let url = components.url else { throw PocketError(String(localized:"Invalid search query.")) }
        var request = URLRequest(url:url,timeoutInterval:20)
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        if config.engine == .brave { request.setValue(config.key,forHTTPHeaderField:"X-Subscription-Token") }
        let (file,response) = try await session.download(for:request,delegate:SearchRedirects())
        defer { try? FileManager.default.removeItem(at:file) }
        guard let http = response as? HTTPURLResponse else { throw PocketError(String(localized:"The search service did not respond.")) }
        switch http.statusCode {
        case 200..<300: break
        case 401,403: throw PocketError(config.engine == .brave ? "Brave rejected the API key. Check the saved key in search settings." : "\(config.engine.title) denied the request. Check access and JSON support.")
        case 429: throw PocketError(String(localized:"\(config.engine.title) reached its search limit. Try again later."))
        default: throw PocketError(String(localized:"\(config.engine.title) returned HTTP \(http.statusCode). Try again or change service."))
        }
        let bytes = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard bytes <= Int(SearchRedirects.maximum) else { throw PocketError(String(localized:"The search response is too large.")) }
        let data = try Data(contentsOf:file,options:.mappedIfSafe)
        let json = try JSONSerialization.jsonObject(with:data)
        let root = json as? [String:Any]
        let array: [[String:Any]]?
        switch config.engine {
        case .wiby: array = json as? [[String:Any]]
        case .brave: array = (root?["web"] as? [String:Any])?["results"] as? [[String:Any]] ?? (root?["query"] != nil ? [] : nil)
        case .searxng: array = root?["results"] as? [[String:Any]]
        case .off: array = nil
        }
        guard let array else { throw PocketError(config.engine == .searxng ? "The SearXNG server must allow JSON output." : "\(config.engine.title) returned an unreadable response. Try again.") }
        var seen = Set<String>()
        var results = [Hit]()
        for item in array {
            guard let address = (item["url"] ?? item["URL"]) as? String, let link = URL(string:address),
                  ["http","https"].contains(link.scheme?.lowercased() ?? ""), link.host != nil, seen.insert(address).inserted else { continue }
            let title = (item["title"] ?? item["Title"]) as? String ?? address
            let snippet = (item["description"] ?? item["content"] ?? item["Snippet"] ?? item["Description"]) as? String ?? ""
            results.append(Hit(title:plain(String(title.prefix(480))),url:address,snippet:plain(String(snippet.prefix(1400)))))
            if results.count == count { break }
        }
        return Page(provider:config.engine.title,query:query,results:results)
    }
}

struct WebSearchPanel:View {
    let open: (URL) -> Void
    let insert:(URL) -> Void
    var popover = false
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var submission: UUID?
    @State private var submitted = ""
    @State private var page = 0
    @State private var results: [WebSearch.Hit] = []
    @State private var provider = ""
    @State private var inserted: Set<String> = []
    @State private var searching = false
    @State private var more = false
    @State private var issue = ""
    @State private var settings = false
    @State private var dirty = false
    var body: some View {
        NavigationStack {
            List {
                if !results.isEmpty {
                    Section {
                        ForEach(results) { hit in
                            if let link = URL(string:hit.url) {
                                HStack {
                                    SourceButton(hit:hit,open:{ _ in open(link) })
                                     .contextMenu {
                                         Button("Open",systemImage:"safari") { open(link) }
                                         Button("Add to Message",systemImage:"plus") { add(link) }
                                         Button("Copy Link",systemImage:"link") { UIPasteboard.general.url = link }
                                     } preview: { Text(hit.title).padding() }
                                    Spacer(minLength:0)
                                    Button { add(link) } label: {
                                        Image(systemName:inserted.contains(hit.url) ? "checkmark.circle.fill" : "plus.circle")
                                            .font(.title3).contentTransition(.symbolEffect(.replace)).frame(width:44,height:44).contentShape(Rectangle())
                                    }.buttonStyle(.borderless).disabled(inserted.contains(hit.url))
                                     .accessibilityLabel(inserted.contains(hit.url) ? String(localized:"Added to message") : String(localized:"Add \(hit.title) to message"))
                                     .accessibilityHint("Adds the link to your message.")
                                }
                            }
                        }
                    } header: { Text(verbatim:provider).textCase(nil) } footer: {
                        Text("Tap a result to read it, or + to add its link to your message.")
                    }
                    if provider == "Wiby" { Link("Results from Wiby", destination:URL(string:"https://wiby.me/")!) }
                    if more && issue.isEmpty {
                        Section {
                            if searching && page > 0 { ProgressView().frame(maxWidth:.infinity) }
                            else { Button("More Results") { start(next:true) } }
                        }
                    }
                }
                if !issue.isEmpty { Section { IssueLabel(issue); Button("Try Again") { start(next:page > 0) } } }
                Section { Button("Change Search Service…") { settings = true } }
            }
            // Loading and empty states sit over the list instead of posing as rows.
            .overlay {
                if searching && results.isEmpty { DelayedProgress("Searching…") }
                else if !submitted.isEmpty && results.isEmpty && !searching && issue.isEmpty { ContentUnavailableView.search(text:submitted) }
                else if submitted.isEmpty && results.isEmpty && issue.isEmpty {
                    ContentUnavailableView("Search the Web",systemImage:"globe",description:Text("Find a page and add its link to your message."))
                }
            }
            .navigationTitle("Web Search").navigationBarTitleDisplayMode(.inline)
            .pickerSearch("Search the web",text:$query).onSubmit(of:.search) { start(next:false) }
            .navigationDestination(isPresented:$settings) { SearchSettingsView(hasUnsavedChanges:$dirty) }
            .toolbar { if !popover { ToolbarItem(placement:.confirmationAction) { SheetClose { dismiss() } } } }
            .task(id:submission) {
                guard submission != nil else { return }
                do {
                    let found = try await WebSearch.lookup(submitted,limit:10,page:page)
                    try Task.checkCancellation()
                    var seen = Set(results.map(\.id))
                    let new = found.results.filter { seen.insert($0.id).inserted }
                    results += new; provider = found.provider
                    more = !new.isEmpty && (provider != "Brave Search" || page < 9)
                    searching = false
                    UIAccessibility.post(notification:.announcement,argument:"\(results.count) search results")
                } catch { if !Task.isCancelled { issue = error.localizedDescription; searching = false } }
            }
        }
    }
    private func add(_ url:URL) { if inserted.insert(url.absoluteString).inserted { insert(url) } }
    private func start(next:Bool) {
        if !next {
            submitted = query.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !submitted.isEmpty else { return }
            page = 0; results = []; inserted = []
        } else if issue.isEmpty { page += 1 }
        issue = ""; more = false; searching = true; submission = UUID()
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
    @State private var checking = false
    @State private var tested: SearchConfiguration?
    private var modified:Bool {
        guard let original else { return false }
        return config != original || !typedKey.isEmpty
    }
    var body:some View {
        Form {
            Section {
                Picker("Service",selection:$config.engine) { ForEach(SearchEngine.allCases,id:\.self) { Text($0.title).tag($0) } }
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
            if original != nil && config.engine != .off {
                Section {
                    Button {
                        let value = candidate
                        checking = true
                        Task {
                            defer { checking = false }
                            do {
                                _ = try await WebSearch.lookup("PocketPi",limit:1,configuration:value)
                                if value == candidate { try apply(value); tested = value }
                            } catch { if value == candidate { issue = error.localizedDescription } }
                        }
                    } label: {
                        if checking { DelayedProgress("Testing…") }
                        else { Label(tested == candidate ? "Connection verified" : "Check and apply",systemImage:tested == candidate ? "checkmark.circle" : "network") }
                    }.disabled(checking || (config.engine == .brave && candidate.key.isEmpty))
                } footer: { Text("Test sends the search term “PocketPi” to the selected service.") }
            }
            if !issue.isEmpty { IssueLabel(issue) }
            if config.engine == .brave && !config.key.isEmpty {
                Button("Remove Saved Key",role:.destructive) { config.key = ""; typedKey = ""; config.engine = .off }
            }
            if original == nil && !issue.isEmpty {
                Button("Try Again",action:load)
                Button("Reset Search Settings") { do { let restored = SearchConfiguration(); try restored.save(); load() } catch { issue = error.localizedDescription } }
            }
        }.autocorrectionDisabled().textInputAutocapitalization(.never)
         .navigationTitle("Web Search").navigationBarTitleDisplayMode(.inline)
         .navigationBarBackButtonHidden(modified)
         .onAppear { if original == nil { load() } }
         .onChange(of:candidate) { _,value in
             tested = nil; issue = ""
             if original != nil && value != original && value.engine == .off {
                 do { try apply(value) } catch { issue = error.localizedDescription }
             }
         }
         .onSheetDismissAttempt(while:modified) { confirmDiscard = true }
         .onChange(of:modified,initial:true) { hasUnsavedChanges = modified }
         .onDisappear { hasUnsavedChanges = false }
         .toolbar {
             if modified {
                 ToolbarItem(placement:.cancellationAction) {
                     Button("Cancel") { confirmDiscard = true }
                 }
             }
         }
         .confirmationDialog("Discard your web search changes?",isPresented:$confirmDiscard,titleVisibility:.visible) {
             Button("Discard Changes",role:.destructive) { dismiss() }
             Button("Keep Editing",role:.cancel) {}
         }
    }
    private func load() {
        do {
            config = try .load()
            original = config
            issue = ""
        } catch { issue = error.localizedDescription }
    }
    private var candidate: SearchConfiguration {
        var value = config
        if !typedKey.isEmpty { value.key = typedKey.trimmingCharacters(in:.whitespacesAndNewlines) }
        return value
    }
    private func apply(_ value:SearchConfiguration) throws {
        try value.save()
        config = value
        original = value
        typedKey = ""
        issue = ""
    }
}
