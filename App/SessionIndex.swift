import Foundation

// Called on the notebook's serial session queue. Pi appends one JSON record per line.
final class SessionIndex {
    private struct Entry {
        var sessionID: String
        var cwd: String
        var date = Date.distantPast
        var messageDate:Date?
        var size = 0
        var offset: Int
        var firstPrompt: String?
        var firstWasPhoto = false
        var name: String?
    }
    private let nameKind = Data("session_info".utf8)
    private var cache: [URL:Entry] = [:]

    static func url(for guestPath:String,in directory:URL) -> URL? {
        let prefix = "/state/sessions/"
        guard guestPath.hasPrefix(prefix), guestPath.hasSuffix(".jsonl") else { return nil }
        let relative = String(guestPath.dropFirst(prefix.count))
        let file = directory.appendingPathComponent(relative)
        guard Folders.workspacePath(file,root:directory) == relative,
              (try? file.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    func sessions(in directory:URL,cwd:String?) -> [SavedSession] {
        let keys: Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey]
        let files = FileManager.default.enumerator(at:directory,includingPropertiesForKeys:Array(keys))
        var found: [SavedSession] = []
        var current: [URL:Entry] = [:]
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "jsonl", let values = try? file.resourceValues(forKeys:keys),
                  let size = values.fileSize, let date = values.contentModificationDate else { continue }
            let previous = cache[file]
            let entry: Entry?
            if let previous, previous.date == date, previous.size == size { entry = previous }
            else { entry = read(file,previous:previous,date:date) }
            guard let entry else { continue }
            current[file] = entry
            if cwd == nil || entry.cwd == cwd {
                let path = "/state/sessions" + file.path.dropFirst(directory.path.count)
                let name = entry.name ?? entry.firstPrompt ?? (entry.firstWasPhoto ? String(localized:"Attached photo") : String(localized:"Chat"))
                found.append(SavedSession(id:path,name:name,date:entry.messageDate ?? date,cwd:entry.cwd))
            }
        }
        cache = current
        return found.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
    }

    private func read(_ file:URL,previous:Entry?,date:Date) -> Entry? {
        guard let data = try? Data(contentsOf:file,options:.mappedIfSafe),
              let headerEnd = data.firstIndex(of:10),
              let header = try? JSONSerialization.jsonObject(with:data[..<headerEnd]) as? [String:Any],
              header["type"] as? String == "session", let id = header["id"] as? String else { return nil }
        var entry = Entry(sessionID:id,cwd:header["cwd"] as? String ?? "/workspace",offset:headerEnd+1)
        if let previous, previous.sessionID == id, previous.size < data.count { entry = previous }
        while entry.offset < data.count, let end = data[entry.offset...].firstIndex(of:10) {
            let line = data[entry.offset..<end]
            entry.offset = end+1
            // Read timestamps for each message, including later ones after the title was found.
            if let header = String(data:line.prefix(240),encoding:.utf8),
               header.contains("\"type\":\"message\""), let start = header.range(of:"\"timestamp\":\""),
               let end = header[start.upperBound...].firstIndex(of:"\""),
               let date = try? Date(String(header[start.upperBound..<end]),strategy:.iso8601.year().month().day().time(includingFractionalSeconds:true).timeZone(separator:.omitted)) {
                entry.messageDate = date
            }
            let possiblePrompt = entry.firstPrompt == nil && !entry.firstWasPhoto && line.prefix(2048).range(of:Data("\"user\"".utf8)) != nil
            guard (line.count <= 262144 || (possiblePrompt && line.count <= 16*1024*1024)),
                  possiblePrompt || line.prefix(1024).range(of:nameKind) != nil,
                  let record = try? JSONSerialization.jsonObject(with:line) as? [String:Any] else { continue }
            if record["type"] as? String == "session_info" {
                entry.name = record["name"] as? String
            } else if let message = record["message"] as? [String:Any], message["role"] as? String == "user" {
                let blocks = message["content"] as? [[String:Any]] ?? []
                let prompt = message["content"] as? String ?? blocks.compactMap { $0["text"] as? String }.joined(separator:" ")
                let title = String(prompt.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ").prefix(80))
                if title.isEmpty, entry.firstPrompt == nil, blocks.contains(where:{ $0["type"] as? String == "image" }) { entry.firstWasPhoto = true }
                guard !title.isEmpty else { continue }
                if entry.firstPrompt == nil && !entry.firstWasPhoto { entry.firstPrompt = title }
            }
        }
        entry.size = data.count
        entry.date = date
        return entry
    }
}
