import Foundation

struct ConversationHistory {
    private var expectedID:String?
    private var acceptsStartup = true
    var awaitingStartup:Bool { acceptsStartup }
    private(set) var error:String?
    var isRetrying:Bool { error != nil && expectedID != nil }

    mutating func expect(_ id:String) {
        acceptsStartup = false
        expectedID = id
    }

    mutating func invalidate() {
        acceptsStartup = false
        expectedID = nil
    }

    mutating func receive(id:String?,error message:String?) -> Bool {
        if let id {
            guard id == expectedID || acceptsStartup && id.hasPrefix("startup.") else { return false }
        } else if !acceptsStartup { return false }
        invalidate()
        error = message
        return true
    }
}

// Pi returns entries from every branch. Only the ancestors of leafId belong to
// the conversation on screen, including entries preceding a compaction.
enum SessionBranch {
    typealias Record = [String:Any]
    static func entries(from data:Record) -> [Record]? {
        guard let entries = data["entries"] as? [Record] else { return nil }
        guard let leaf = data["leafId"] as? String else { return entries.isEmpty ? [] : nil }
        var byID = [String:Record]()
        for entry in entries {
            guard let id = entry["id"] as? String, byID.updateValue(entry,forKey:id) == nil else { return nil }
        }
        var branch = [Record]()
        var cursor:String? = leaf
        while let id = cursor {
            guard let entry = byID.removeValue(forKey:id) else { return nil }
            branch.append(entry)
            cursor = entry["parentId"] as? String
        }
        return Array(branch.reversed())
    }
}
