import Foundation
import ActivityKit

struct TurnActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var status: String
        var steps: Int
    }
    let started: Date
}
