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
            guard id == expectedID else { return false }
        } else if !acceptsStartup { return false }
        invalidate()
        error = message
        return true
    }
}
