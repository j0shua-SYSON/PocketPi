import Foundation

/// Searches inside chats, not just their titles: the first message of yours or Pi's that contains the words,
/// with a short excerpt around them. Runs off the main thread over Pi's session files.
enum ChatSearch {
    static func find(_ query:String,in files:[(id:String,url:URL)]) -> [String:String] {
        let needle = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard needle.count >= 2 else { return [:] }
        let options: String.CompareOptions = [.caseInsensitive,.diacriticInsensitive]
        var found:[String:String] = [:]
        for (id,url) in files {
            if Task.isCancelled { break }
            let size = (try? url.resourceValues(forKeys:[.fileSizeKey]))?.fileSize ?? 0
            guard size < 30_000_000, let data = try? Data(contentsOf:url,options:.mappedIfSafe) else { continue }
            let text = String(decoding:data,as:UTF8.self)
            // Cheap check on the raw file first; most chats don't match at all.
            guard text.range(of:needle,options:options) != nil else { continue }
            for line in text.split(separator:"\n",omittingEmptySubsequences:true) {
                guard line.range(of:needle,options:options) != nil,
                      let entry = try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:Any],
                      let message = entry["message"] as? [String:Any],
                      let role = message["role"] as? String, role == "user" || role == "assistant" else { continue }
                let body = words(message["content"])
                if let excerpt = excerpt(body,needle:needle,options:options) { found[id] = excerpt; break }
            }
        }
        return found
    }

    /// The text parts of a message's content.
    private static func words(_ content:Any?) -> String {
        if let text = content as? String { return text }
        let parts = content as? [[String:Any]] ?? []
        return parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator:" ")
    }

    static func excerpt(_ body:String,needle:String,options:String.CompareOptions) -> String? {
        guard let range = body.range(of:needle,options:options) else { return nil }
        let start = body.index(range.lowerBound,offsetBy:-50,limitedBy:body.startIndex) ?? body.startIndex
        let end = body.index(range.upperBound,offsetBy:90,limitedBy:body.endIndex) ?? body.endIndex
        var piece = String(body[start..<end]).replacingOccurrences(of:"\\s+",with:" ",options:.regularExpression)
            .trimmingCharacters(in:.whitespaces)
        if start > body.startIndex { piece = "…" + piece }
        if end < body.endIndex { piece += "…" }
        return piece
    }
}
