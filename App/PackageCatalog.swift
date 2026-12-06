import Foundation
import Combine

@MainActor
final class PackageCatalog: ObservableObject {
    @Published private(set) var packages: [GalleryPackage] = []
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    @Published private(set) var canLoadMore = false
    private var query = "", offset = 0
    private var requestID = UUID()

    private struct Page: Decodable {
        struct Match: Decodable {
            let package: Record?
            private enum CodingKeys: CodingKey { case package }
            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy:CodingKeys.self)
                package = try? fields.decode(Record.self,forKey:.package)
            }
        }
        struct Record: Decodable {
            let name: String, version: String
            let description: String?
            let links: [String:String]?
            let keywords: [String]?
        }
        let objects: [Match]
        let total: Int
    }

    func search(_ text: String) async {
        query = text.trimmingCharacters(in:.whitespacesAndNewlines)
        packages = []
        offset = 0
        canLoadMore = false
        await fetch()
    }
    func loadMore() async {
        guard canLoadMore, !loading else { return }
        await fetch()
    }
    private func fetch() async {
        let id = UUID()
        requestID = id
        loading = true
        error = nil
        defer { if requestID == id { loading = false } }
        var registry = URL(string:"https://registry.npmjs.org")!
        #if DEBUG && targetEnvironment(simulator)
        let fixture = Workspace().state.appendingPathComponent("test-package-registry")
        if let value = try? String(contentsOf:fixture,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines),
           let server = URL(string:value), server.host == "127.0.0.1", server.scheme == "http" { registry = server }
        #endif
        var address = URLComponents(url:registry.appendingPathComponent("-/v1/search"),resolvingAgainstBaseURL:false)
        address?.queryItems = [
            URLQueryItem(name:"text",value:"keywords:pi-package " + query),
            URLQueryItem(name:"from",value:String(offset)), URLQueryItem(name:"size",value:"30")
        ]
        do {
            guard let url = address?.url else { throw PocketError("This search could not be sent.") }
            var request = URLRequest(url:url,timeoutInterval:25)
            request.setValue("application/json",forHTTPHeaderField:"Accept")
            let (data, response) = try await URLSession.shared.data(for:request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw PocketError("The package registry is unavailable. Try again in a moment.")
            }
            let page = try JSONDecoder().decode(Page.self,from:data)
            guard id == requestID, !Task.isCancelled else { return }
            var seen = Set(packages.map(\.id))
            packages += page.objects.compactMap { match in
                guard let record = match.package, record.keywords?.contains("pi-package") == true,
                      GalleryPackage.valid(name:record.name,version:record.version), seen.insert(record.name).inserted else { return nil }
                return GalleryPackage(id:record.name,version:record.version,summary:record.description ?? "",
                                      homepage:Self.webURL(record.links?["homepage"]),repository:Self.webURL(record.links?["repository"]))
            }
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
