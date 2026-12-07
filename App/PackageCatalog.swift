import Foundation
import Combine

@MainActor
final class PackageCatalog: ObservableObject {
    @Published private(set) var packages: [GalleryPackage] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var canLoadMore = false
    @Published private(set) var metadata: [String:GalleryPackage] = [:]
    private var pendingMetadata = Set<String>()
    private var query = "", offset = 0
    private var requestID = UUID()

    private struct Page: Decodable {
        struct Match: Decodable {
            let package: Record?
            let downloads: [String:Int]?
            private enum CodingKeys: CodingKey { case package, downloads }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy:CodingKeys.self)
                downloads = try? fields.decode([String:Int].self,forKey:.downloads)
                package = try? fields.decode(Record.self,forKey:.package)
            }
        }
        struct Record: Decodable {
            let name: String, version: String
            let description: String?
            let links: [String:String]?
            let keywords: [String]?
            let publisher: [String:String]?
            let date: String?
        }
        let objects: [Match]
        let total: Int
    }

    func search(_ text: String) async {
        query = text.trimmingCharacters(in:.whitespacesAndNewlines)
        offset = 0
        canLoadMore = false
        await fetch()
    }
    func loadMore() async {
        guard canLoadMore, !loading else { return }
        await fetch()
    }
    private var registry: URL {
        var registry = URL(string:"https://registry.npmjs.org")!
        #if DEBUG && targetEnvironment(simulator)
        let fixture = Workspace().state.appendingPathComponent("test-package-registry")
        if let value = try? String(contentsOf:fixture,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines),
           let server = URL(string:value), server.host == "127.0.0.1", server.scheme == "http" { registry = server }
        #endif
        return registry
    }
    func readMetadata(_ source:String) async {
        guard let name = GalleryPackage.npmIdentity(source)?.name, metadata[name] == nil,
              pendingMetadata.insert(name).inserted else { return }
        defer { pendingMetadata.remove(name) }
        var components = URLComponents(url:registry,resolvingAgainstBaseURL:false)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"@-._"))
        guard let path = name.addingPercentEncoding(withAllowedCharacters:allowed) else { return }
        components?.percentEncodedPath = "/" + path
        guard let url = components?.url else { return }
        do {
            let (data,response) = try await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:20))
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with:data) as? [String:Any],
                  let latest = (root["dist-tags"] as? [String:String])?["latest"], GalleryPackage.valid(name:name,version:latest),
                  let record = (root["versions"] as? [String:[String:Any]])?[latest] else { return }
            let author = (record["_npmUser"] as? [String:Any])?["name"] as? String ?? (root["maintainers"] as? [[String:String]])?.first?["name"]
            metadata[name] = GalleryPackage(id:name,version:latest,summary:record["description"] as? String ?? "",
                homepage:Self.webURL(record["homepage"] as? String),repository:Self.webURL((record["repository"] as? [String:String])?["url"]),
                publisher:author,published:(root["time"] as? [String:String])?[latest])
        } catch { /* Installed source and removal remain available offline. */ }
    }
    private func fetch() async {
        let id = UUID()
        requestID = id
        loading = true
        error = nil
        defer { if requestID == id { loading = false } }
        var address = URLComponents(url:registry.appendingPathComponent("-/v1/search"),resolvingAgainstBaseURL:false)
        address?.queryItems = [
            URLQueryItem(name:"text",value:"keywords:pi-package " + query),
            URLQueryItem(name:"from",value:String(offset)), URLQueryItem(name:"size",value:"30")
        ]
        do {
            guard let url = address?.url else { throw PocketError(String(localized:"This search could not be sent.")) }
            var request = URLRequest(url:url,timeoutInterval:25)
            request.setValue("application/json",forHTTPHeaderField:"Accept")
            let (data, response) = try await URLSession.shared.data(for:request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw PocketError(String(localized:"The package registry is unavailable. Try again in a moment."))
            }
            let page = try JSONDecoder().decode(Page.self,from:data)
            guard id == requestID, !Task.isCancelled else { return }
            var seen = offset == 0 ? Set<String>() : Set(packages.map(\.id))
            let newRows: [GalleryPackage] = page.objects.compactMap { match in
                guard let record = match.package, record.keywords?.contains("pi-package") == true,
                      GalleryPackage.valid(name:record.name,version:record.version), seen.insert(record.name).inserted else { return nil }
                return GalleryPackage(id:record.name,version:record.version,summary:record.description ?? "",
                                      homepage:Self.webURL(record.links?["homepage"]),repository:Self.webURL(record.links?["repository"]),publisher:record.publisher?["username"],published:record.date,downloads:match.downloads?["weekly"])
            }
            packages = offset == 0 ? newRows : packages + newRows
            for row in newRows { metadata[row.id] = row }
            offset += page.objects.count
            canLoadMore = !page.objects.isEmpty && offset < page.total
        } catch {
            if id == requestID && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
    private static func webURL(_ value: String?) -> URL? {
        guard var value else { return nil }
        if value.hasPrefix("git+https://") { value.removeFirst(4) }
        guard let url = URL(string:value), ["https","http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }
}
