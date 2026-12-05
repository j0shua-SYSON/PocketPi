import SwiftUI

enum SearchEngine:String,Codable,CaseIterable {
    case wiby = "Wiby", brave = "Brave Search", searxng = "SearXNG", off = "Off"
}

struct SearchConfiguration:Codable {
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
    static func run(_ args:[String:Any]) async throws -> [String:Any] {
        let query = (args["query"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 600 else { throw PocketError("Enter a search query of 1–600 characters.") }
        let count = max(1,min(10,args["count"] as? Int ?? 5))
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
        var results = [[String:String]]()
        for item in array {
            guard let address = (item["url"] ?? item["URL"]) as? String, let link = URL(string:address),
                  ["http","https"].contains(link.scheme?.lowercased() ?? ""), link.host != nil, seen.insert(address).inserted else { continue }
            let title = (item["title"] ?? item["Title"]) as? String ?? address
            let snippet = (item["description"] ?? item["content"] ?? item["Snippet"] ?? item["Description"]) as? String ?? ""
            results.append(["title":String(title.prefix(240)),"url":address,"snippet":String(snippet.prefix(700))])
            if results.count == count { break }
        }
        return ["provider":config.engine.rawValue,"query":query,"results":results]
    }
}

struct SearchSettingsView:View {
    @Environment(\.dismiss) private var dismiss
    @State private var config = SearchConfiguration()
    @State private var typedKey = ""
    @State private var issue = ""
    var body:some View {
        Form {
            Section {
                Picker("Service",selection:$config.engine) { ForEach(SearchEngine.allCases,id:\.self) { Text($0.rawValue).tag($0) } }
                if config.engine == .searxng { TextField("Instance address",text:$config.server).keyboardType(.URL) }
                if config.engine == .brave { SecureField(config.key.isEmpty ? "API key" : "Replacement API key",text:$typedKey) }
            } footer: {
                switch config.engine {
                case .wiby: Text("Wiby searches its independent-web index without an API key. Only the search query goes to Wiby.")
                case .brave: Text("Brave receives the query and uses your Search API subscription.")
                case .searxng: Text("Queries go to your SearXNG instance. Enable JSON results on that server.")
                case .off: Text("Pi cannot send web search queries while this is off.")
                }
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
        }.autocorrectionDisabled().textInputAutocapitalization(.never)
         .navigationTitle("Web search").navigationBarTitleDisplayMode(.inline)
         .onAppear { do { config = try .load() } catch { issue = error.localizedDescription } }
         .toolbar { Button("Save") {
             do {
                 if !typedKey.isEmpty { config.key = typedKey.trimmingCharacters(in:.whitespacesAndNewlines) }
                 try config.save(); dismiss()
             } catch { issue = error.localizedDescription }
         } }
    }
}
