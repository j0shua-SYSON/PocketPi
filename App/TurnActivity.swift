import Foundation
import ActivityKit
import AppIntents

struct TurnActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String
        var steps: Int
        var completed: Int? = nil
        var failed: Int? = nil
        var detail: String? = nil
        var recent: [String]? = nil
        var symbol: String? = nil
    }
    let started: Date
    var identifier: String? = nil
}

@MainActor enum TurnControl {
    static var stop: ((String) -> Void)?
}

struct StopPiTurn: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Pi task"
    static var isDiscoverable = false
    @Parameter(title:"Turn") var turnID: String
    init() {}
    init(_ id: String) { turnID = id }

    @MainActor func perform() async throws -> some IntentResult {
        TurnControl.stop?(turnID)
        return .result()
    }
}
