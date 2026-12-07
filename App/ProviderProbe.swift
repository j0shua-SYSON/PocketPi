import Foundation

/// Model discovery never forwards a credential to a redirect or another endpoint.
enum ProviderProbe {
    private final class RedirectPolicy:NSObject,URLSessionTaskDelegate {
        func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    struct Result {
        let ids:[String]
        let message:String
    }
    static func endpoint(_ base:String) -> URL? {
        guard let url = URL(string:base.trimmingCharacters(in:.whitespacesAndNewlines)),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.scheme == "https" || (url.scheme == "http" && BrowserAddress.isLocal(host)) else { return nil }
        return url
    }
    static func models(base:URL,api:String,key:String,provider:String?) async throws -> Result {
        let google = provider == "google" || api == "google-generative-ai"
        let anthropic = api == "anthropic-messages"
        var root = base
        if google && root.path.trimmingCharacters(in:CharacterSet(charactersIn:"/")).isEmpty { root.appendPathComponent("v1beta") }
        // Pi's Anthropic client always sends {base}/v1/messages, so check {base}/v1/models whatever the path.
        if anthropic { root.appendPathComponent("v1") }
        let isOfficialRouter = provider == "openrouter" && base.host == "openrouter.ai"
        let address = root.appendingPathComponent(isOfficialRouter ? "key" : "models")
        var request = URLRequest(url:address,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        if anthropic { request.setValue("2023-06-01",forHTTPHeaderField:"anthropic-version") }
        if !key.isEmpty {
            if google { request.setValue(key,forHTTPHeaderField:"x-goog-api-key") }
            else if anthropic { request.setValue(key,forHTTPHeaderField:"x-api-key") }
            else { request.setValue("Bearer " + key,forHTTPHeaderField:"Authorization") }
        }
        let session = URLSession(configuration:.ephemeral,delegate:RedirectPolicy(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let (stream,response) = try await session.bytes(for:request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw PocketError(String(localized:"The server didn’t return a response.")) }
        switch status {
        case 200..<300: break
        case 401,403: throw PocketError(String(localized:"The provider declined these credentials. Check the key and its permissions."))
        case 429: throw PocketError(String(localized:"The provider is rate limiting requests. Try again later."))
        default: throw PocketError("The server returned HTTP " + String(status) + " while checking the connection.")
        }
        var data = Data()
        for try await byte in stream {
            guard data.count < 4_194_304 else { throw PocketError(String(localized:"The model list exceeds the download limit.")) }
            data.append(byte)
        }
        guard let json = try JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw PocketError(String(localized:"The provider returned an unreadable model list.")) }
        if isOfficialRouter, json["data"] is [String:Any] { return Result(ids:[],message:"Key accepted") }
        guard let list = (json[google ? "models" : "data"] as? [[String:Any]]) else { throw PocketError(String(localized:"The server did not return a model list.")) }
        let ids = list.compactMap { item -> String? in
            if google, let name = item["name"] as? String { return name.hasPrefix("models/") ? String(name.dropFirst(7)) : name }
            return item["id"] as? String
        }
        return Result(ids:Array(Set(ids)).sorted(),message:key.isEmpty ? "Connected to the server" : "Connected with this key")
    }
}
